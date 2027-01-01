-- Native view only. Keep original collision, lights or HUD layers.
local M = {}
local config=require("FCCConfig")
local perf=require("FCCPerf")
local climbers=require("DWClimbers")
local probe=config.MaterialProbe and require("FCCProbe")
local geometry=require("FCCGeometry")
local focusRepeat
local staticParts,emptyLayers={},{}
function M.mark(active)
    focusRepeat=nil
    staticParts,emptyLayers={},{}
    geometry.reset()
    if probe then probe.mark(active) end
end
local floorTest=require("FCCCutout")
local near=require("FCCNear")
local guard,lastHit,lastSource=0,nil,nil
local wallDepth,wallSource
local knownParts,epoch={},0
local previous
local still=0
-- Bounds are valid for one scan only. Cache numeric snapshots, not components.
local bounds,ownerFlags={},{}
local function getBounds(lib,c)
    local id=c:GetAddress()
    local item=bounds[id]
    if item then perf.count("boundsHit") return item.p,item.e end
    local p,e={},{}
    perf.count("bounds")
    lib:GetComponentBounds(c,p,e,{})
    bounds[id]={p=p,e=e}
    return p,e
end
local hidden = {}
local black = {R=0,G=0,B=0,A=0}
local function warn(s) print("[DWReveal] " .. s .. "\n") end
local function log(s) if config.DebugLogging then warn(s) end end
local function valid(o) return o and o:IsValid() end
local volume, weight, noVignette = nil, 0, false

local function clearVignette()
    if valid(volume) then
        volume.bEnabled=false
        volume.BlendWeight=0
        volume:K2_DestroyActor()
    end
    volume,weight=nil,0
end

-- A dedicated volume overrides only the native vignette, before the HUD.
local function vignette(pc,manager,visible)
    if noVignette or config.VignetteIntensity==0 then return end
    if not valid(volume) then
        if not visible then return end
        local class=StaticFindObject("/Script/Engine.PostProcessVolume")
        assert(valid(class),"no PostProcessVolume class")
        volume=pc:GetWorld():SpawnActor(class,manager:GetCameraLocation(),manager:GetCameraRotation())
        assert(valid(volume),"volume unavailable")
        volume.bEnabled=false
        volume:SetActorEnableCollision(false)
        volume.bUnbound=true
        volume.Priority=1000
        volume.BlendWeight=0
        volume.Settings.bOverride_VignetteIntensity=true
        volume.Settings.VignetteIntensity=config.VignetteIntensity
        assert(volume.Settings.bOverride_VignetteIntensity and
            math.abs(volume.Settings.VignetteIntensity-config.VignetteIntensity)<.001,"vignette readback")
        weight=0
        log("native vignette ready")
    end
    local nextWeight=visible and math.min(1,weight+.25) or math.max(0,weight-.25)
    if nextWeight~=weight then
        weight=nextWeight
        volume.BlendWeight=weight
        volume.bEnabled=weight>0
    end
end

local pending,excluded={},{}
local function restoreFlag(id,rec)
    local c = rec.component
    if valid(c) and c:GetAddress()==id and c:GetFullName()==rec.name then
        if c.bVisibleInSceneCaptureOnly==true then
    perf.count("restore")
            c:SetVisibleInSceneCaptureOnly(false)
            assert(c.bVisibleInSceneCaptureOnly==false,"restore failed: "..rec.name)
        end
    end
end

-- A failed readback belongs to this component, never to the camera mode.
local function restore(id)
    local rec=hidden[id] or pending[id]
    hidden[id]=nil
    local ok,err=pcall(restoreFlag,id,rec)
    if ok then
        pending[id]=nil
        log("restored "..rec.name)
        return
    end
    excluded[id]=rec.name
    pending[id]=rec
    rec.attempts=(rec.attempts or 0)+1
    rec.wait=math.min(100,2^math.min(7,rec.attempts))
    if rec.attempts==1 or rec.attempts==7 then warn("restore deferred "..tostring(err)) end
end

function M.retry(force)
    for id,rec in pairs(pending) do
        rec.wait=rec.wait-1
        if force or rec.wait<=0 then restore(id) end
        if force and pending[id] then warn("restore unresolved on unload "..rec.name) end
    end
end

local foliageClass="/Script/Foliage.FoliageInstancedStaticMeshComponent"
local plants={}
local function grass(c)
    if c:IsA("/Script/Foliage.GrassInstancedStaticMeshComponent") then return true end
    local mesh=c.StaticMesh
    if not valid(mesh) then return true end
    local asset=mesh:GetFullName():lower()
    return asset:find("grass",1,true)~=nil or asset:find("turf",1,true)~=nil
end

local function hide(c)
    perf.count("hide")
    c:SetVisibleInSceneCaptureOnly(true)
    assert(c.bVisibleInSceneCaptureOnly==true,"hide readback failed")
end

function M.close()
    focusRepeat=nil
    staticParts,emptyLayers={},{}
    if epoch>0 then knownParts,epoch={},0 end
    still,bounds,ownerFlags=0,{},{}
    guard,lastHit,lastSource=0,nil,nil
    geometry.reset()
    wallDepth,wallSource=nil,nil
    near.reset()
    previous=nil
    plants={}
    local errors={}
    local cleared,why=pcall(clearVignette)
    if not cleared then errors[#errors+1]=tostring(why) end
    for id in pairs(hidden) do
        local ok,err=pcall(restore,id)
        if not ok then errors[#errors+1]=tostring(err) end
    end
    if #errors>0 then error(table.concat(errors," / ")) end
end

local function checkOwner(owner)
    if owner:IsA("/Script/Engine.Pawn") then return false end
    local parent=owner:GetAttachParentActor()
    if valid(parent) and parent:IsA("/Script/Engine.Pawn") then return false end
    local outer=owner:GetOwner()
    return not valid(outer) or not outer:IsA("/Script/Engine.Pawn")
end
local function environment(owner)
    if not valid(owner) then return false end
    local key=owner:GetAddress()
    local flag=ownerFlags[key]
    if flag~=nil then perf.count("ownerHit") return flag end
    flag=checkOwner(owner)
    ownerFlags[key]=flag
    return flag
end

-- Clip a finite sight segment to world-space component bounds.
local axes={"X","Y","Z"}
local function intersects(a,b,p,e,pad)
    local near,far=0,.98
    for _,axis in ipairs(axes) do
        local d=b[axis]-a[axis]
        local delta=p[axis]-a[axis]
        local radius=e[axis]+pad
        if math.abs(d)<.001 then
            if math.abs(delta)>radius then return false end
        else
            local u,v=(delta-radius)/d,(delta+radius)/d
            near=math.max(near,math.min(u,v))
            far=math.min(far,math.max(u,v))
            if far<near then return false end
        end
    end
    return true,far
end

-- Check collisionless foliage in batches, retaining only nearby compact clusters.
local function indexPlant(c,world,lib,view)
    if not valid(c) then return "invalid" end
    if not valid(c.StaticMesh) then return "noMesh" end
    if grass(c) then return "grass" end
    local owner=c:GetOwner()
    if not valid(owner) then return "owner" end
    local w=owner:GetWorld()
    if not valid(w) or w:GetAddress()~=world then return end
    local p,e=getBounds(lib,c)
    if e.Z<12 or e.Z>130 or math.max(e.X,e.Y)>160 then return end
    local id=c:GetAddress()
    if math.abs(p.X-view.a.X)<1400 and math.abs(p.Y-view.a.Y)<1400 and math.abs(p.Z-view.a.Z)<600 then
        plants.near[id]={c=c,p=p,e=e}
        return "near"
    else
        plants.near[id]=nil
        return "far"
    end
end

local function vegetation(pc,lib,view,seen)
    if plants.delay and plants.delay>0 then plants.delay=plants.delay-1 return end
    local world=pc:GetWorld():GetAddress()
    if plants.world~=world or (plants.age>=200 and plants.cursor==1) then
        local list=FindAllOf("FoliageInstancedStaticMeshComponent") or {}
        local near=plants.world==world and plants.near or {}
        plants={world=world,all=list,cursor=1,age=0,near=near}
        log("foliage candidates="..#list)
    end
    plants.age=plants.age+1
    if plants.age%10==1 or plants.cursor>1 then
        local last=math.min(#plants.all,plants.cursor+31)
        for i=plants.cursor,last do
            local ok,err=pcall(indexPlant,plants.all[i],world,lib,view)
            if not ok and not plants.warned then
                plants.warned=true log("foliage index skipped "..tostring(err))
            end
        end
        plants.cursor=last>=#plants.all and 1 or last+1
    end
    for id,item in pairs(plants.near) do
        if not valid(item.c) or item.c:GetAddress()~=id then plants.near[id]=nil
        elseif intersects(view.a,view.body,item.p,item.e,20) or intersects(view.a,view.focus,item.p,item.e,28) then
            seen[id]=item.c
        end
    end
end

local architecture={"wall","tower","gate","house","building","bridge","pillar","railing","door","window","archway","facade","ladder","panel"}
local function eligible(c,lib,view,plant,body)
    if not c:IsA("/Script/Engine.StaticMeshComponent") then return false,"not static mesh" end
    if c.bHiddenInGame or not c.bVisible or c.bVisibleInSceneCaptureOnly~=false then
        return false,"already hidden"
    end
    local mesh=c.StaticMesh
    if not valid(mesh) then return false,"no mesh" end
    local meshName=mesh:GetFullName()
    local asset=meshName:lower()
    if c:IsA("/Script/Foliage.GrassInstancedStaticMeshComponent") or asset:find("grass",1,true)
        or asset:find("turf",1,true) then return false,"grass" end
    local id=c:GetAddress()
    if not environment(view.owners[id] or c:GetOwner()) then return false,"protected owner" end
    local p,e=getBounds(lib,c)
    local span=math.max(e.X,e.Y)
    local info=meshName
    if config.DebugLogging or view.marked then
        info=meshName..(" %.0fx%.0fx%.0f"):format(2*e.X,2*e.Y,2*e.Z)
    end
    if not plant and not c:IsA(foliageClass) then
        local kind=floorTest.classify(meshName,view.feet,p.Z,e.Z,view.samples[id])
        if kind=="structure" then return false,"structure" end
        if kind then return false,"floor-protected "..kind.." "..info end
        if span>90 or e.Z>90 then return false,"structure" end
        local leaf=asset:match("[^./]+$") or asset
        for _,name in ipairs(architecture) do
            if leaf:find(name,1,true) then return false,"structure" end
        end
        if c:IsA("/Script/Engine.InstancedStaticMeshComponent") and c:GetInstanceCount()>1 then
            return false,"structure"
        end
        return true,info,span<view.reach*.45 and e.Z<view.reach*.5
    end
    if plant then
        if e.Z<8 or e.Z>750 or span>400 or p.Z+e.Z<view.waist-25 then return false,"plant bounds "..info end
        if not intersects(view.a,view.body,p,e,45) and not intersects(view.a,view.focus,p,e,62) then
            return false,"plant outside "..info
        end
        if c:IsA("/Script/Engine.InstancedStaticMeshComponent") then
            local n=c:GetInstanceCount()
            if n<1 or n>32 then return false,"plant batch "..info end
        end
        return true,"foliage facade "..info,false
    end
    if c:IsA(foliageClass) then
        if e.Z<12 or e.Z>130 or span>160 then return false,"foliage size "..info end
        if not intersects(view.a,view.body,p,e,20) and not intersects(view.a,view.focus,p,e,28) then
            return false,"foliage outside "..info
        end
        return true,"foliage "..info,false
    end
    return false,"unknown"
end

local phase,meshClass,detailDelay=0,nil,0
local reportDelay=0
local function safeMargin(pawn,feet,z,slope,confirmed,close)
    local ok,r=pcall(function() return pawn.CapsuleComponent:GetScaledCapsuleRadius() end)
    if not ok or type(r)~="number" or r<15 or r>100 then return config.HeroMarginCm end
    -- Project the capsule onto the camera axis; keep a small animation buffer.
    local tilt=math.max(0,z-feet-r)*math.abs(slope)
    local normal=math.max(35,math.ceil(r+(confirmed and 2 or 6)+tilt))
    -- Keep the torso clear even when the box extends past the visible wall.
    -- Never trim more than six cm from the capsule radius.
    if close and config.CloseMarginCm then
        local blend=math.min(1,math.max(0,(math.abs(slope)-.25)/.35))
        local tight=math.max(config.CloseMarginCm,r-6)+tilt
        normal=math.max(normal,tight)
        return math.ceil(tight+(normal-tight)*blend)
    end
    return normal
end
local turn=0
-- Match compact upper pieces on the same actor even outside the camera rays.
-- Compare group footprints and counts so a floor or a neighbouring stack stays put.
-- The array is local to M.scan, including on early returns and failures.
local function components(owner,cache)
    local key=owner:GetAddress()
    if cache[key] then perf.count("partsHit") return cache[key] end
    perf.parts=true perf.count("parts")
    local parts=owner:K2_GetComponentsByClass(meshClass)
    cache[key]=parts
    return parts
end
local function upperParts(lib,body,links,cache)
    if not valid(meshClass) then meshClass=StaticFindObject("/Script/Engine.StaticMeshComponent") end
    if not valid(meshClass) then return end
    local c=body.component
    local instanced="/Script/Engine.InstancedStaticMeshComponent"
    local count=c:IsA(instanced) and c:GetInstanceCount() or 1
    local p,e=getBounds(lib,c)
    if e.Z<15 or e.Z>150 or math.max(e.X,e.Y)>180 then return end
    local parts=components(c:GetOwner(),cache)
    for i=1,math.min(#parts,32) do
        local part=parts[i]:get()
        if valid(part) and part:GetAddress()~=c:GetAddress()
            and (part:IsA(instanced) and part:GetInstanceCount() or 1)==count then
            local q,r=getBounds(lib,part)
            local function matches(axis)
                return r[axis]>=e[axis]*.55 and r[axis]<=e[axis]*1.12
                    and math.abs(q[axis]-p[axis])<=e[axis]*.22+5
            end
            if matches("X") and matches("Y") and r.Z<e.Z*.65
                and q.Z>p.Z+e.Z*.25 and math.abs(q.Z+r.Z-p.Z-e.Z)<=18 then
                links[part:GetAddress()]={component=part,body=body}
            end
        end
    end
end
-- Trace ignores a whole actor after one hit. Also inspect its other meshes,
-- including decorative components that have no query collision.
-- Reuse only static sibling bounds. Test the current view every scan and
-- let direct hits and the actual hide decision use fresh bounds as before.
local function siblingInView(lib,view,c,id,key)
    local old=staticParts[id]
    local p,e,batch
    local mesh
    if not view.marked and c.Mobility==0 then mesh=c.StaticMesh end
    if old and old.owner==key and epoch-old.at<9 and valid(mesh) and mesh:GetAddress()==old.mesh then
        perf.count("staticReuse")
        p,e,batch=old.p,old.e,old.batch
    else
        p,e=getBounds(lib,c)
        batch=c:IsA("/Script/Engine.InstancedStaticMeshComponent") and c:GetInstanceCount()>1
        staticParts[id]=nil
        if valid(mesh) then
            staticParts[id]={at=epoch,owner=key,mesh=mesh:GetAddress(),batch=batch,
                p={X=p.X,Y=p.Y,Z=p.Z},e={X=e.X,Y=e.Y,Z=e.Z}}
        end
    end
    return intersects(view.a,view.body,p,e,batch and 27 or 18)
        or intersects(view.a,view.focus,p,e,batch and 42 or 32)
end

-- Recheck numeric bounds against the current view. Never retain UE objects.
-- Any missing, moving or potentially visible part forces a fresh enumeration.
local function outsideView(stamp,key,view,seen)
    if stamp.skipped or epoch-stamp.at>3 then return false end
    for i=1,stamp.n do
        local id=stamp.ids[i]
        if not seen[id] then
            local old=staticParts[id]
            if not old or old.owner~=key or epoch-old.at>=9
                or intersects(view.a,view.body,old.p,old.e,old.batch and 27 or 18)
                or intersects(view.a,view.focus,old.p,old.e,old.batch and 42 or 32) then
                return false
            end
        end
    end
    return true
end
local function details(lib,view,seen,cache)
    if not valid(meshClass) then meshClass=StaticFindObject("/Script/Engine.StaticMeshComponent") end
    if not valid(meshClass) then return end
    local owners,extra={},{}
    local budget,lookups=view.limited and 6 or 16,view.limited and 1 or 3
    for hitId,hit in pairs(seen) do
        if budget<=0 or lookups<=0 then break end
        local owner=view.owners[hitId] or hit:GetOwner()
        local key=valid(owner) and owner:GetAddress()
        if key then view.owners[hitId]=owner end
        if key and not owners[key] and not hit:IsA(foliageClass) and environment(owner) then
            owners[key]=true
            -- Skip enumeration only while all known parts are already present.
            local stamp=knownParts[key]
            if not view.marked and stamp and epoch-stamp.at<stamp.ttl
                and stamp[hitId] and stamp.n<=budget then
                local all=true
                for i=1,stamp.n do
                    if not seen[stamp.ids[i]] then all=false break end
                end
                if all and not stamp.partial then
                    perf.reused=(perf.reused or 0)+1
                    goto continue
                end
                if (not stamp.partial or stamp.n==budget) and outsideView(stamp,key,view,seen) then
                    stamp.skipped=true
                    budget,lookups=budget-stamp.n,lookups-1
                    perf.count("detailSaved")
                    goto continue
                end
            end
            lookups=lookups-1
            local parts=components(owner,cache)
            local n=#parts
            local memo=n>0 and {ids={},at=epoch,n=math.min(n,budget),partial=n>budget,ttl=n==1 and 18 or 6}
            knownParts[key]=nil
            for i=1,math.min(n,budget) do
                budget=budget-1
                local c=parts[i]:get()
                if valid(c) then
                    local id=c:GetAddress()
                    if memo then memo.ids[i],memo[id]=id,true end
                    if not seen[id] and siblingInView(lib,view,c,id,key) then extra[id]=c end
                else memo=nil end
            end
            if memo then knownParts[key]=memo end
        end
        ::continue::
    end
    for id,c in pairs(extra) do seen[id]=c end
end

-- Reverse trace from the hero side. Prefer scalar hit fields.
local function surface(hit,start,finish,camera,axis)
    if hit.bStartPenetrating then return end
    local function project(p)
        return (p.X-camera.X)*axis.X+(p.Y-camera.Y)*axis.Y+(p.Z-camera.Z)*axis.Z
    end
    local s,f=project(start),project(finish)
    if s<=f then return end
    local t=hit.Time
    if type(t)=="number" and t>0 and t<1 then return s+(f-s)*t,"time" end
    local d=hit.Distance
    if type(d)=="number" and d>0 then
        local len=math.sqrt((start.X-finish.X)^2+(start.Y-finish.Y)^2+(start.Z-finish.Z)^2)
        if d<len then return s+(f-s)*d/len,"distance" end
    end
    local p=hit.ImpactPoint
    if p and type(p.X)=="number" and type(p.Y)=="number" and type(p.Z)=="number" then
        local v=project(p)
        if v>0 and v<=s+1 then return v,"impact" end
    end
end

local function cast(camera,contact,lib,pawn,start,finish,channel,seen,central,primary,radius,complex,far,bodyRay,shoulder)
    local ignore,first={},nil
    -- Reserve a second layer only for hero-to-camera rays and the near
    -- sphere. Keep both layers for complex reverse hits too.
    local layers=((bodyRay and far) or radius==6) and 2 or 1
    local slot,firstItem
    if layers==2 then slot=radius and 1 or (complex and 4 or 2)+channel end
    for layer=1,layers do
        local hit={}
        if perf.on and perf.traces then
            perf.traces=perf.traces+1
            if radius then perf.sweeps=perf.sweeps+1
            elseif complex then perf.complex=perf.complex+1 end
        end
        local found
        if radius then
            found=lib:SphereTraceSingle(pawn,start,finish,radius,channel,false,ignore,0,hit,true,black,black,0)
        else found=lib:LineTraceSingle(pawn,start,finish,channel,complex==true,ignore,0,hit,true,black,black,0) end
        if not found then
            if slot then
                emptyLayers[slot]=layer==2 and {id=first,item=firstItem,at=epoch} or nil
                if layer==2 then perf.count("emptyLayer") end
            end
            return
        end
        if layer==2 then
            contact.second=true
            if next(emptyLayers) then emptyLayers={} end
        end
        local ref=hit.Component
        local c=ref and ref:Get()
        if not valid(c) then return end
        local id=c:GetAddress()
        if first==id then return end
        first=id
        local rawItem=(primary or shoulder or slot) and hit.Item
        if seen[id] or c:IsA("/Script/Engine.StaticMeshComponent") then
            local item=type(rawItem)=="number" and rawItem>=0 and rawItem or nil
            -- A focus ray that supplied unique coverage must run again.
            if contact.focusActive then
                if not central[id] or hit.bStartPenetrating or contact.item[id]~=item or c.Mobility~=0 then
                    contact.focusUnique=true
                else
                    contact.focusHits[id]=item or -1
                end
            end
            if primary and not radius and contact.samples then
                local ok,err=pcall(floorTest.sample,contact.samples,id,hit,start,finish,contact.feet)
                if not ok and probe and probe.marked() then probe.error(err) end
            end
            if shoulder then
                -- A shoulder alone must not promote a floor or a broad sweep.
                local d,method=surface(hit,start,finish,camera,far.axis)
                local prev=contact.side[id]
                contact.side[id]={d=d,side=shoulder,origin=start,item=rawItem,other=prev,
                    method=method or (hit.bStartPenetrating and "overlap" or "missing-depth")}
            elseif far then
                local d,method=surface(hit,start,finish,camera,far.axis)
                if contact.focusActive and d and d>(far[id] or 0) then contact.focusUnique=true end
                if d and d>(far[id] or 0) then far[id],far.method[id]=d,method end
                if bodyRay and d and d>(contact.exit[id] or 0) then
                    contact.exit[id],contact.method[id]=d,method
                end
            end
            if primary and contact.item and item then
                local old=contact.item[id]
                contact.item[id]=(old==nil or old==item) and item or -2
            end
            if bodyRay and not far then
                contact.direct[id]=true
            end
            if start.X==camera.X and start.Y==camera.Y and start.Z==camera.Z
                and (not radius or radius<=6) then
                if hit.bStartPenetrating then
                    contact[id]=radius and "camera-sphere" or (complex and "complex" or "line")
                elseif not contact[id] and not radius and type(hit.Distance)=="number"
                    and hit.Distance>=0 and hit.Distance<=10 then
                    contact[id]="near-plane"
                end
            end
            seen[id]=c
            if primary then central[id]=true end
        end
        if layer==layers then return end
        -- Never skip the first hit. Allow only one skipped empty layer
        -- per lane, with a forced refresh on surveys, turns and F10.
        local prior=emptyLayers[slot]
        emptyLayers[slot]=nil
        firstItem=rawItem
        -- Complex channels alternate, so the same channel was last sampled
        -- two scans ago. Motion, surveys and positive second hits force refresh.
        if contact.steady and not contact.second and prior
            and (prior.at==epoch-1 or (complex and prior.at==epoch-2)) and prior.id==id
            and prior.item==firstItem and c.Mobility==0 then
            if complex then perf.count("complexSaved") end
            perf.count("layerSaved")
            return
        end
        local owner=contact.owners[id]
        if not owner then
            owner=c:GetOwner()
            if not valid(owner) then return end
            contact.owners[id]=owner
        else
            perf.count("ownerReuse")
        end
        ignore[#ignore+1]=owner
    end
end

-- Keep a previously hit prop hidden while its bounds still overlap the view.
-- Limit the hold to the depth of the player so objects behind them reappear.
local function overlaps(lib,c,a,b,fx,fy,depth,focusZ)
    local p,e=getBounds(lib,c)
    local dx,dy=p.X-a.X,p.Y-a.Y
    local along=dx*fx+dy*fy
    local lateral=dy*fx-dx*fy
    local pad=math.min(80,math.abs(fy)*e.X+math.abs(fx)*e.Y)
    if depth<50 or along < -pad or along>depth+pad*.35 then return false end
    local t=math.max(0,math.min(1,along/depth))
    local shoulder=((b.Y-a.Y)*fx-(b.X-a.X)*fy)*t
    local half=38+110*t+pad
    if math.abs(lateral)>half and math.abs(lateral-shoulder)>half then return false end
    return math.abs(p.Z-(a.Z+(focusZ-a.Z)*t))<=e.Z+45+65*t
end

-- Predict only a short continuous movement. Copy vectors: UE may reuse its storage.
local function forecast(manager,a,b,rot,skip)
    local last=previous
    previous={x=a.X,y=a.Y,z=a.Z,bx=b.X,by=b.Y,bz=b.Z,yaw=rot.Yaw,pitch=rot.Pitch}
    if skip or not last or config.LookAheadScans==0 then return end
    local x,y,z=a.X-last.x,a.Y-last.y,a.Z-last.z
    local dx,dy,dz=b.X-last.bx,b.Y-last.by,b.Z-last.bz
    local turn=(rot.Yaw-last.yaw+180)%360-180
    local speed=math.sqrt(x*x+y*y+z*z)
    if speed>125 or dx*dx+dy*dy+dz*dz>10000 or math.abs(turn)>35
        or math.abs(rot.Pitch-last.pitch)>30 or (speed<1 and math.abs(turn)<.5) then return end
    local n=math.min(config.LookAheadScans,100/math.max(speed,1),30/math.max(math.abs(turn),1))
    local start={X=a.X+n*x,Y=a.Y+n*y,Z=a.Z+n*z}
    local yaw=math.rad(rot.Yaw+n*turn)
    local fx,fy=math.cos(yaw),math.sin(yaw)
    local target={X=b.X+n*dx,Y=b.Y+n*dy,Z=b.Z+35+n*dz}
    local depth=(target.X-start.X)*fx+(target.Y-start.Y)*fy
    if depth<90 then return end
    local fov=manager:GetFOVAngle()
    if not fov or fov<20 or fov>155 then return end
    return {a=start,body=target,focus={X=start.X+depth*fx,Y=start.Y+depth*fy,Z=target.Z},
        fx=fx,fy=fy,limit=depth-24,tan=math.tan(math.rad(fov*.5+4))}
end

-- Reject a speculative hide if any part of the component's bounds may already
-- be visible. Use the camera pitch and both horizontal frustum planes.
local function approaching(lib,c,view,future,pitch)
    if not valid(c) or c:IsA(foliageClass) then return false end
    local p,e=getBounds(lib,c)
    local dx,dy,dz=p.X-view.a.X,p.Y-view.a.Y,p.Z-view.a.Z
    local fx,fy=view.fx,view.fy
    local function radius(x,y,z) return math.abs(x)*e.X+math.abs(y)*e.Y+math.abs(z)*e.Z end
    if dx*fx+dy*fy-radius(fx,fy,0)>=view.limit then return false end
    local cp,sp=math.cos(pitch),math.sin(pitch)
    local x,y,z=fx*cp,fy*cp,sp
    local function beyond(i,j,k) return dx*i+dy*j+dz*k+radius(i,j,k)<0 end
    local t=future.tan
    if not (beyond(x,y,z) or beyond(t*x+fy,t*y-fx,t*z) or beyond(t*x-fy,t*y+fx,t*z)) then return false end
    local d=(p.X-future.a.X)*future.fx+(p.Y-future.a.Y)*future.fy
    local w=radius(future.fx,future.fy,0)
    return d+w>0 and d-w<future.limit and
        (intersects(future.a,future.body,p,e,34) or intersects(future.a,future.focus,p,e,38))
end

local skipped,faults={},{}
function M.scan(pc,pawn,lib,nativeLocked)
    local manager=pc.PlayerCameraManager
    if not valid(manager) then return false,"no camera manager" end
    local a,b=manager:GetCameraLocation(),pawn:K2_GetActorLocation()
    local rot=manager:GetCameraRotation()
    local last=previous
    local marked=probe and probe.marked()
    if marked then perf.count("marked") end
    local quiet=guard==0 and not next(hidden) and not next(pending)
    local angle,travel=quiet and .55 or .08,quiet and 2.5 or .5
    if last and not near.pending and not nativeLocked and not marked and (guard==0 or guard==3)
        and math.abs(rot.Yaw-last.yaw)<angle and math.abs(rot.Pitch-last.pitch)<angle
        and math.abs(a.X-last.x)+math.abs(a.Y-last.y)+math.abs(a.Z-last.z)<travel
        and math.abs(b.X-last.bx)+math.abs(b.Y-last.by)+math.abs(b.Z-last.bz)<travel then
        still=still+1
        if still>=4 and still%2==0 then
            perf.held=true
            return true
        end
    else
        still=0
    end
    if epoch>=120 then knownParts,epoch,staticParts,emptyLayers,focusRepeat={},0,{},{},nil end
    epoch=epoch+1
    geometry.begin()
    -- Compare with the last actual scan. A hold never hides a sudden turn.
    local move2,angleDelta=math.huge,math.huge
    if last then
        move2=math.max((a.X-last.x)^2+(a.Y-last.y)^2+(a.Z-last.z)^2,
            (b.X-last.bx)^2+(b.Y-last.by)^2+(b.Z-last.bz)^2)
        angleDelta=math.max(math.abs((rot.Yaw-last.yaw+180)%360-180),math.abs(rot.Pitch-last.pitch))
    end
    local rapid=move2>=32*32 or angleDelta>=6
    local slow=move2<6*6 and angleDelta<1.2
    local force=marked or nativeLocked or near.pending or not quiet or rapid
    -- Periodic full coverage even at rest for moving doors, props and complex meshes.
    local survey=epoch%3==0
    bounds,ownerFlags={},{}
    local componentCache={}
    local seen,central,contact={},{},{}
    contact.steady=slow and guard==3 and not (marked or nativeLocked or near.pending or survey)
    if not slow or guard~=3 then
        if next(emptyLayers) then emptyLayers={} end
    end
    contact.samples,contact.feet,contact.item,contact.owners={},floorTest.feet(pawn,b.Z),{},{}
    contact.direct,contact.exit,contact.method,contact.side={},{},{},{}
    local successful,lastError=0,nil
    local function trace(...)
        local ok,err=pcall(cast,a,contact,...)
        if ok then successful=successful+1 else lastError=err end
    end
    local yaw=math.rad(rot.Yaw)
    local fx,fy=math.cos(yaw),math.sin(yaw)
    local depth=math.max(0,(b.X-a.X)*fx+(b.Y-a.Y)*fy)
    local pitch=math.rad(rot.Pitch)
    local axis={X=fx*math.cos(pitch),Y=fy*math.cos(pitch),Z=math.sin(pitch)}
    local far={axis=axis,method={}}
    local heroDepth=depth*math.cos(pitch)+(b.Z-a.Z)*axis.Z
    local limit=depth-12
    if limit<=0 then M.close() return true,nativeLocked and "structure" or nil end
    local function shorten(start,target,radius)
        local t=math.max(0,(limit-radius)/depth)
        return {X=start.X+(target.X-start.X)*t,Y=start.Y+(target.Y-start.Y)*t,
            Z=start.Z+(target.Z-start.Z)*t}
    end
    perf.stage("rays")
    if limit>20 then
        local tip={X=a.X+fx*10,Y=a.Y+fy*10,Z=a.Z}
        -- An optional near-plane sweep must not prevent complex traces.
        local ok,err=pcall(cast,a,contact,lib,pawn,a,tip,0,seen,central,true,6)
        if not ok and probe and probe.marked() then probe.error(err) end
    end
    local upper=shorten(a,{X=b.X,Y=b.Y,Z=b.Z+35},0)
    local lower=shorten(a,{X=b.X,Y=b.Y,Z=b.Z+5},0)
    trace(lib,pawn,upper,a,0,seen,central,true,nil,false,far,true)
    trace(lib,pawn,lower,a,1,seen,central,true,nil,false,far,true)
    -- Cover the focus point and both sides of the over-the-shoulder view.
    -- Stop at the player's depth, even when the target is much farther away.
    local focusZ=a.Z+depth*math.tan(math.rad(math.max(-60,math.min(60,rot.Pitch))))
    focusZ=math.max(b.Z-25,math.min(b.Z+85,focusZ))
    -- Both shoulders follow the pawn, including in an offset lock-on view.
    -- Use the former two peripheral rays. Wide sweeps still cover props.
    turn=turn%4+1
    for _,side in ipairs({-52,52}) do
        local origin=shorten(a,{X=b.X-fy*side,Y=b.Y+fx*side,Z=b.Z+35},0)
        local channel=side<0 and turn%2 or 1-turn%2
        trace(lib,pawn,origin,a,channel,seen,central,false,nil,false,far,false,side<0 and "left" or "right")
    end
    -- Thick sweeps between the original rays catch narrow poles and low desks.
    -- Offset the starts too, since the camera can be inside a wall.
    local function sweep(side)
        if limit>42 then
            local start={X=a.X-fy*side*.22,Y=a.Y+fx*side*.22,Z=a.Z-8}
            local target={X=a.X+fx*depth-fy*side,Y=a.Y+fy*depth+fx*side,Z=focusZ-38}
            target=shorten(start,target,42)
            -- Alternate direction independently for each side over four scans.
            if marked or (side==0 and turn%2==1) or (side~=0 and turn<=2) then
                trace(lib,pawn,start,target,0,seen,central,false,42)
            end
            if marked or (side==0 and turn%2==0) or (side~=0 and turn>2) then
                trace(lib,pawn,target,start,1,seen,central,false,42)
            end
        end
    end
    perf.stage("wide")
    sweep(0)
    perf.stage("complex")
    local reasons={}
    local channel=turn%2
    if config.ComplexFallback then
        trace(lib,pawn,upper,a,channel,seen,central,true,nil,true,far,true)
    end
    local expand=force or survey or not slow or next(seen)~=nil or lastError~=nil
    local priorFocus=focusRepeat
    focusRepeat=nil
    if expand then
        perf.stage("rays")
        trace(lib,pawn,a,upper,0,seen,central,true,nil,false,nil,true)
        trace(lib,pawn,a,lower,1,seen,central,true,nil,false,nil,true)
        -- Reuse once only when body rays still cover every static focus hit.
        local duplicate=contact.steady and priorFocus and not lastError
        if duplicate then
            for id,item in pairs(priorFocus) do
                if not central[id] or (contact.item[id] or -1)~=item or seen[id].Mobility~=0 then
                    duplicate=false
                    break
                end
            end
        end
        if duplicate then
            perf.count("focusSaved")
        else
            contact.focusActive,contact.focusHits=true,{}
            local focus=shorten(a,{X=a.X+fx*depth,Y=a.Y+fy*depth,Z=focusZ},0)
            trace(lib,pawn,a,focus,0,seen,central,true)
            trace(lib,pawn,focus,a,1,seen,central,true,nil,false,far)
            contact.focusActive=false
            if next(contact.focusHits) and not contact.focusUnique and not lastError and not marked then
                focusRepeat=contact.focusHits
            end
        end
        perf.stage("wide")
        sweep(turn%2==1 and -108 or 108)
    end
    local complete=force or survey or next(seen)~=nil or lastError~=nil
    local both=marked or nativeLocked or near.pending or (guard>0 and guard<3)
    perf.light=config.ComplexFallback and not both
    if complete and config.ComplexFallback then
        perf.stage("complex")
        trace(lib,pawn,a,upper,channel,seen,central,true,nil,true,nil,true)
        if both then
            trace(lib,pawn,a,upper,1-channel,seen,central,true,nil,true,nil,true)
            trace(lib,pawn,upper,a,1-channel,seen,central,true,nil,true,far,true)
        end
    end
    perf.count(complete and "full" or expand and "medium" or "clear")
    if not force and not survey and next(seen) then perf.count("escalate") end
    if survey then perf.count("survey") end
    if rapid then perf.count("rapid") end
    if successful==0 or (lastError and not next(seen)) then return false,lastError end
    local view={a=a,body={X=b.X,Y=b.Y,Z=b.Z+35},waist=b.Z,feet=contact.feet,samples=contact.samples,reach=math.max(200,depth),fx=fx,fy=fy,limit=limit,
        focus={X=a.X+fx*depth,Y=a.Y+fy*depth,Z=focusZ}}
    -- Predict after the normal owner search so speculative hits cannot
    -- pull already visible neighbours into the real view.
    view.marked,view.owners=marked,contact.owners
    perf.stage("details")
    if detailDelay>0 then detailDelay=detailDelay-1 end
    if phase==0 and next(seen) and detailDelay==0 then
        local ok,err=pcall(details,lib,view,seen,componentCache)
        if not ok then detailDelay=60 log("detail lookup unavailable: "..tostring(err)) end
    end
    phase=(phase+1)%3
    perf.stage("predict")
    local early={}
    -- Always update motion history, even when prediction would barely move.
    local throttle=not marked and slow
    if throttle then perf.count("skipForecast") end
    local good,future=pcall(forecast,manager,a,b,rot,throttle)
    if good and future then
        future.marked,future.owners=marked,contact.owners
        perf.count("forecast")
        local candidates={}
        local function ahead()
            local start=future.a
            local finish={X=future.body.X-66*future.fx,Y=future.body.Y-66*future.fy,Z=future.body.Z}
            cast(start,{},lib,pawn,start,finish,0,candidates,{},false,42)
            cast(start,{},lib,pawn,start,future.focus,1,candidates,{},false,nil,config.ComplexFallback)
        end
        local ok,err=pcall(ahead)
        if not ok and probe and probe.marked() then probe.error(err) end
        -- Budget only speculative siblings. Never truncate the active view,
        -- fast turns, or the two shoulder rays.
        local limited=phase==0 and not rapid and not marked and perf.overBudget()
        local covered=limited and guard==3 and next(candidates)~=nil
        if covered then
            for id in pairs(candidates) do
                if not seen[id] then covered=false break end
            end
        end
        if covered then
            perf.count("forecastLimited")
        elseif phase==0 and next(candidates) and detailDelay==0 then
            future.limited=limited
            if limited then perf.count("detailLimited") end
            local found=pcall(details,lib,future,candidates,componentCache)
            if not found then detailDelay=60 end
        end
        for id,c in pairs(candidates) do
            local checked,hit=pcall(approaching,lib,c,view,future,math.rad(rot.Pitch))
            if checked and hit then
                early[id]=true
                if not seen[id] then contact[id]="predicted" end
                seen[id]=c
            end
        end
    elseif not good and probe and probe.marked() then probe.error(future) end
    perf.stage("objects")
    if config.ScanFoliage then
        local checked,why=pcall(vegetation,pc,lib,view,seen)
        if not checked then plants={delay=100} log("foliage retry "..tostring(why)) end
    end
    local facade=config.ScanClimbers and climbers.update(pc,lib,view,seen,intersects) or {}
    local blocked,hitDepth,ground,source=false,nil,false,nil
    local shoulderDepth,shoulderSource,sideReason

    local links={}
    local function inRange(c)
        local p,e=getBounds(lib,c)
        local d=(p.X-a.X)*fx+(p.Y-a.Y)*fy
        local radius=math.abs(fx)*e.X+math.abs(fy)*e.Y
        return d+radius>0 and d-radius<limit,d+radius<=0
    end
    local function maintain(id,rec)
        if not valid(rec.component) then
            hidden[id]=nil
        elseif not early[id] and not inRange(rec.component) then
            -- Only bridge a pause behind the camera, never past the hero.
            local _,behind=inRange(rec.component)
            if behind and rec.lead and rec.lead>0 then rec.lead=rec.lead-1 else restore(id) end
        elseif rec.component.bVisibleInSceneCaptureOnly~=true then
            restore(id)
        elseif rec.body then
            return
        elseif seen[id] and seen[id]:GetFullName()==rec.name then
            rec.lead=early[id] and 2 or nil
            rec.misses=0
        elseif not seen[id] and rec.prop and overlaps(lib,rec.component,a,b,fx,fy,depth,focusZ) then
            if not rec.held then log("hold "..rec.name) rec.held=true end
            rec.misses=0
        else
            rec.misses=rec.misses+1
            if rec.misses>=5 or seen[id] then restore(id) end
        end
    end
    -- Only body rays may select a floor. A lateral or predicted hit, or
    -- a sphere brushing the floor, is insufficient to cut a whole viewport.
    local function floorDepth(id,c)
        if not config.FloorCutaway then return end
        if contact.exit[id] then return contact.exit[id],contact.method[id] end
        if not contact.direct[id] and contact[id]~="camera-sphere" then return end
        local center,extent=getBounds(lib,c)
        if not contact.direct[id] and (math.abs(a.X-center.X)>extent.X
            or math.abs(a.Y-center.Y)>extent.Y or math.abs(a.Z-center.Z)>extent.Z) then return end
        local best=0
        for _,z in ipairs({35,5}) do
            local target={X=b.X,Y=b.Y,Z=b.Z+z}
            local crossed,exit=intersects(a,target,center,extent,0)
            if crossed then best=math.max(best,exit*(heroDepth+z*axis.Z)) end
        end
        if best>0 then return best,"bounds" end
    end
    local function consider(id,c,body)
        perf.count("candidates")
        if not hidden[id] and not pending[id] and (not excluded[id] or excluded[id]~=c:GetFullName()) then
            local side=contact.side[id]
            if not early[id] and not inRange(c) then
                if side then sideReason=side.side.."-outside-depth" end
                reasons[id]="outside-depth" return
            end
            local ok,info,prop=eligible(c,lib,view,facade[id],body)
            while side and not body and info=="structure" do
                if not side.d and not nativeLocked then
                    local d,method=geometry.depth(c,id,side.item,a,side.origin,axis,heroDepth,marked)
                    if d then
                        side.d,side.method=d,method
                        perf.count("sideGeo")
                    else side.method=method end
                end
                if side.d and side.d>0 and side.d<heroDepth then
                    if side.d>(shoulderDepth or 0) then
                        shoulderDepth,shoulderSource=side.d,side.side.."-"..side.method
                    end
                else
                    sideReason=side.side.."-"..(side.d and "outside-depth" or side.method)
                end
                side=side.other
            end
            if not body and (central[id] or (contact[id] and contact[id]~="predicted")) then
                if info=="structure" then
                    blocked=true
                    local d,method=far[id],far.method[id]
                    if not d then
                        -- Estimate exit along the camera-to-hero segment.
                        local center,extent=getBounds(lib,c)
                        local crossed,exit=intersects(a,view.body,center,extent,0)
                        d=crossed and exit*(heroDepth+35*axis.Z) or heroDepth
                        method=crossed and "bounds" or "limit"
                        if not nativeLocked and contact.item[id]~=-2 then
                            local refined,kind=geometry.depth(c,id,contact.item[id],a,view.body,axis,heroDepth,marked)
                            if refined then
                                d,method=refined,kind
                                perf.count("centerGeo")
                            end
                        end
                    end
                    if d>(hitDepth or 0) then hitDepth,source=d,method end
                elseif info:find("^floor%-protected") then
                    local d,method=floorDepth(id,c)
                    if d then
                        blocked=true
                        info="floor-clip "..method.." "..info
                        if d>(hitDepth or 0) then hitDepth,source=d,"floor-"..method end
                    else
                        ground=true
                    end
                end
            end
            if not ok then reasons[id]=info end
            if ok then
                hidden[id]={component=c,name=c:GetFullName(),misses=0,lead=early[id] and 2 or nil,prop=prop,body=body,id=id}
                local applied,err=pcall(hide,c)
                if applied then
                    log("hidden "..hidden[id].name.." "..info)
                    if not body and not early[id] and not facade[id] and not c:IsA(foliageClass) then
                        local found,why=pcall(upperParts,lib,hidden[id],links,componentCache)
                        if not found then log("top lookup skipped "..tostring(why)) end
                    end
                else
                    reasons[id]="hide failed"
                    excluded[id]=hidden[id].name
                    log("hide skipped "..excluded[id].." "..tostring(err))
                    restore(id)
                end
            elseif config.DebugLogging and (not skipped[id] or (central[id] and skipped[id]=="side")) then
                log((central[id] and "skip central " or "skip ")..info.." "..c:GetFullName())
                skipped[id]=central[id] and "central" or "side"
            end
        end
    end
    local function isolate(fn,id,item)
        local ok,err=pcall(fn,id,item)
        if ok then return end
        if not faults[id] then log("component retry "..tostring(id).." "..tostring(err)) end
        faults[id]=true
        if hidden[id] then restore(id) end
    end
    for id,rec in pairs(hidden) do isolate(maintain,id,rec) end
    for id,rec in pairs(hidden) do
        if rec.body and hidden[rec.body.id]~=rec.body then restore(id) end
    end
    for id,c in pairs(seen) do isolate(consider,id,c) end
    local function link(id,item)
        if hidden[item.body.id]~=item.body then return end
        if hidden[id] then
            if not hidden[id].body then hidden[id].body=item.body end
        else
            consider(id,item.component,item.body)
        end
    end
    for id,item in pairs(links) do isolate(link,id,item) end
    if shoulderDepth and shoulderDepth>(hitDepth or 0) then
        blocked,hitDepth,source=true,shoulderDepth,shoulderSource
    end
    -- Alternate channels can return just the nearer layer on every other scan.
    -- Keep only the previous raw measurement, never feed a held depth back.
    local wall=blocked and not nativeLocked and hitDepth and source and source~="limit"
        and not source:find("^floor") and hitDepth>0 and hitDepth<heroDepth
    local rawDepth,rawSource=wallDepth,wallSource
    wallDepth,wallSource=nil,nil
    if wall then
        perf.count("wall")
        wallDepth,wallSource=hitDepth,source
        if slow and rawDepth and rawDepth<heroDepth and rawDepth>hitDepth+15 then
            hitDepth,source=rawDepth,rawSource
            still=0 -- confirm on the next scan even if the camera stops
            perf.count("wallHold")
        end
    end
    if blocked then
        guard,lastHit,lastSource=3,hitDepth,source
    elseif ground then
        guard,lastHit,lastSource=0,nil,nil
    else
        guard=math.max(0,guard-1)
    end
    local margin=config.HeroMarginCm
    if guard>0 and lastHit and lastHit+10>math.min(245,heroDepth-margin) and lastSource
        and not lastSource:find("^floor") then
        local confirmed=lastSource:find('obb',1,true)~=nil
        local close=lastHit+10>heroDepth-margin and (confirmed or lastSource:match("impact$")
            or lastSource:match("distance$") or lastSource:match("time$"))
        local projected=safeMargin(pawn,contact.feet,b.Z,axis.Z,confirmed,close)
        margin=lastSource=="limit" and math.max(margin,projected) or projected
    end
    if guard>0 and lastSource and not lastSource:find("^floor") then
        margin=math.max(margin,config.CloseMarginCm)
    end
    local cap,capReason=near.limit(heroDepth,margin,lastSource)
    perf.stage("near")
    local native=false
    local status="clear"
    if nativeLocked then
        near.reset()
        native,status=true,"native-locked"
    elseif guard>0 then
        if lastHit and lastHit>cap then perf.count("depthCap") end
        local accepted,why,plane=near.update(pc,manager,a,axis,heroDepth,lastHit,marked,lastSource,margin)
        if accepted and plane and plane>245 then perf.count("deepClip") end
        if shoulderDepth and shoulderDepth>=math.floor(cap) then perf.count("sideCap") end
        native=not accepted
        status=why
        if ground then status=status.." alongside-ground" end
    else
        near.reset()
        native=near.pending==true
        if ground then status="ground" end
    end
    perf.stage("tail")
    reportDelay=math.max(0,reportDelay-1)
    if perf.on and (marked or reportDelay==0) and (blocked or sideReason) then
        local reason=native and "native" or (hitDepth and hitDepth>=math.floor(cap)
            and capReason or "within-limit")
        print(("[FCCSide] hero=%.1f hit=%.1f source=%s side=%.1f ray=%s rejected=%s margin=%.1f cap=%.1f reason=%s status=%s\n")
            :format(heroDepth,hitDepth or -1,source or "-",shoulderDepth or -1,shoulderSource or "-",
                sideReason or "-",margin,cap,reason,status))
        reportDelay=16
    end
    if probe and probe.marked() then
        local sampled,why=pcall(probe.step,seen,central,hidden,reasons,contact,depth,early,native,status)
        if not sampled then probe.error(why) end
    end
    local ok,err=pcall(vignette,pc,manager,next(hidden)~=nil)
    if not ok then
        noVignette=true
        warn("vignette unavailable: "..tostring(err))
        clearVignette()
    end
    return true,native and "structure" or nil
end
return M
