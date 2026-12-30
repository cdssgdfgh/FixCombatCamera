-- Native view only. Keep original collision, lights or HUD layers.
local M = {}
local config=require("FCCConfig")
local climbers=require("DWClimbers")
local probe=config.MaterialProbe and require("FCCProbe")
function M.mark(active) if probe then probe.mark(active) end end
local floorTest=require("FCCCutout")
local near=require("FCCNear")
local guard,lastHit,lastSource=0,nil,nil
local previous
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
    c:SetVisibleInSceneCaptureOnly(true)
    assert(c.bVisibleInSceneCaptureOnly==true,"hide readback failed")
end

function M.close()
    guard,lastHit,lastSource=0,nil,nil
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

local function environment(owner)
    if not valid(owner) or owner:IsA("/Script/Engine.Pawn") then return false end
    local parent=owner:GetAttachParentActor()
    if valid(parent) and parent:IsA("/Script/Engine.Pawn") then return false end
    local outer=owner:GetOwner()
    return not valid(outer) or not outer:IsA("/Script/Engine.Pawn")
end

-- Clip a finite sight segment to world-space component bounds.
local function intersects(a,b,p,e,pad)
    local near,far=0,.98
    for _,axis in ipairs({"X","Y","Z"}) do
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
    local p,e={},{}
    lib:GetComponentBounds(c,p,e,{})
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

local function eligible(c,lib,view,plant,body)
    if not c:IsA("/Script/Engine.StaticMeshComponent") then return false,"not static mesh" end
    if c.bHiddenInGame or not c.bVisible or c.bVisibleInSceneCaptureOnly~=false then
        return false,"already hidden"
    end
    local mesh=c.StaticMesh
    if not valid(mesh) then return false,"no mesh" end
    if grass(c) then return false,"grass" end
    if not environment(c:GetOwner()) then return false,"protected owner" end
    local p,e={},{}
    lib:GetComponentBounds(c,p,e,{})
    local span=math.max(e.X,e.Y)
    local size=(" %.0fx%.0fx%.0f"):format(2*e.X,2*e.Y,2*e.Z)
    local meshName=mesh:GetFullName()
    local info=meshName..size
    if not plant and not c:IsA(foliageClass) then
        local kind=floorTest.classify(meshName,view.feet,p.Z,e.Z,view.samples[c:GetAddress()])
        if kind=="structure" then return false,"structure" end
        if kind then return false,"floor-protected "..kind.." "..info end
        local leaf=(meshName:match("[^./]+$") or meshName):lower()
        if span>90 or e.Z>90 then return false,"structure" end
        for _,name in ipairs({"wall","tower","gate","house","building","bridge","pillar","railing","door","window","archway","facade","ladder","panel"}) do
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
-- Match compact upper pieces on the same actor even outside the camera rays.
-- Compare group footprints and counts so a floor or a neighbouring stack stays put.
local function upperParts(lib,body,links)
    if not valid(meshClass) then meshClass=StaticFindObject("/Script/Engine.StaticMeshComponent") end
    if not valid(meshClass) then return end
    local c=body.component
    local instanced="/Script/Engine.InstancedStaticMeshComponent"
    local count=c:IsA(instanced) and c:GetInstanceCount() or 1
    local p,e={},{}
    lib:GetComponentBounds(c,p,e,{})
    if e.Z<15 or e.Z>150 or math.max(e.X,e.Y)>180 then return end
    local parts=c:GetOwner():K2_GetComponentsByClass(meshClass)
    for i=1,#parts do
        local part=parts[i]:get()
        if valid(part) and part:GetAddress()~=c:GetAddress()
            and (part:IsA(instanced) and part:GetInstanceCount() or 1)==count then
            local q,r={},{}
            lib:GetComponentBounds(part,q,r,{})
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
local function details(lib,view,seen)
    if not valid(meshClass) then meshClass=StaticFindObject("/Script/Engine.StaticMeshComponent") end
    if not valid(meshClass) then return end
    local owners,extra={},{}
    for _,hit in pairs(seen) do
        local owner=hit:GetOwner()
        if not hit:IsA(foliageClass) and valid(owner) and not owners[owner:GetAddress()] and environment(owner) then
            owners[owner:GetAddress()]=true
            local parts=owner:K2_GetComponentsByClass(meshClass)
            for i=1,#parts do
                local c=parts[i]:get()
                if valid(c) and not seen[c:GetAddress()] then
                    local p,e={},{}
                    lib:GetComponentBounds(c,p,e,{})
                    local batch=c:IsA("/Script/Engine.InstancedStaticMeshComponent") and c:GetInstanceCount()>1
                    if intersects(view.a,view.body,p,e,batch and 27 or 18) or intersects(view.a,view.focus,p,e,batch and 42 or 32) then
                        extra[c:GetAddress()]=c
                    end
                end
            end
        end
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

local function cast(camera,contact,lib,pawn,start,finish,channel,seen,central,primary,radius,complex,far,bodyRay)
    local ignore,visited={},{}
    local layers=radius and 6 or 3
    for layer=1,layers do
        local hit={}
        if radius then
            if not lib:SphereTraceSingle(pawn,start,finish,radius,channel,false,ignore,0,hit,true,black,black,0) then return end
        elseif not lib:LineTraceSingle(pawn,start,finish,channel,complex==true,ignore,0,hit,true,black,black,0) then return end
        local c=hit.Component and hit.Component:Get()
        if not valid(c) then return end
        local id=c:GetAddress()
        if visited[id] then return end
        visited[id]=true
        if c:IsA("/Script/Engine.StaticMeshComponent") then
            if primary and not radius and contact.samples then
                local ok,err=pcall(floorTest.sample,contact.samples,id,hit,start,finish,contact.feet)
                if not ok and probe and probe.marked() then probe.error(err) end
            end
            if far then
                local d,method=surface(hit,start,finish,camera,far.axis)
                if d and d>(far[id] or 0) then far[id],far.method[id]=d,method end
                if bodyRay and d and d>(contact.exit[id] or 0) then
                    contact.exit[id],contact.method[id]=d,method
                end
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
        local owner=c:GetOwner()
        if not valid(owner) then return end
        ignore[#ignore+1]=owner
    end
end

-- Keep a previously hit prop hidden while its bounds still overlap the view.
-- Limit the hold to the depth of the player so objects behind them reappear.
local function overlaps(lib,c,a,b,fx,fy,depth,focusZ)
    local p,e={},{}
    lib:GetComponentBounds(c,p,e,{})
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
local function forecast(manager,a,b,rot)
    local last=previous
    previous={x=a.X,y=a.Y,z=a.Z,bx=b.X,by=b.Y,bz=b.Z,yaw=rot.Yaw,pitch=rot.Pitch}
    if not last or config.LookAheadScans==0 then return end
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
    local p,e={},{}
    lib:GetComponentBounds(c,p,e,{})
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
    local seen,central,contact={},{},{}
    contact.samples,contact.feet={},floorTest.feet(pawn,b.Z)
    contact.direct,contact.exit,contact.method={},{},{}
    local successful,lastError=0,nil
    local function trace(...)
        local ok,err=pcall(cast,a,contact,...)
        if ok then successful=successful+1 else lastError=err end
    end
    local rot=manager:GetCameraRotation()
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
    if limit>20 then
        local tip={X=a.X+fx*10,Y=a.Y+fy*10,Z=a.Z}
        -- An optional near-plane sweep must not prevent complex traces.
        local ok,err=pcall(cast,a,contact,lib,pawn,a,tip,0,seen,central,true,6)
        if not ok and probe and probe.marked() then probe.error(err) end
    end
    for _,z in ipairs({35,5}) do
        local target={X=b.X,Y=b.Y,Z=b.Z+z}
        target=shorten(a,target,0)
        local channel=z==35 and 0 or 1
        trace(lib,pawn,target,a,channel,seen,central,true,nil,false,far,true)
        trace(lib,pawn,a,target,channel,seen,central,true,nil,false,nil,true)
    end
    -- Cover the focus point and both sides of the over-the-shoulder view.
    -- Stop at the player's depth, even when the target is much farther away.
    local focusZ=a.Z+depth*math.tan(math.rad(math.max(-60,math.min(60,rot.Pitch))))
    focusZ=math.max(b.Z-25,math.min(b.Z+85,focusZ))
    for _,side in ipairs({0,-65,65,-125,125}) do
        local offset=side*.16
        local start={X=a.X-fy*offset,Y=a.Y+fx*offset,Z=a.Z}
        local target={X=a.X+fx*depth-fy*side,Y=a.Y+fy*depth+fx*side,Z=focusZ}
        target=shorten(start,target,0)
        trace(lib,pawn,start,target,0,seen,central,side==0)
        trace(lib,pawn,target,start,1,seen,central,side==0,nil,false,far)
    end
    -- Thick sweeps between the original rays catch narrow poles and low desks.
    -- Offset the starts too, since the camera can be inside a wall.
    if limit>42 then
        for _,side in ipairs({-108,0,108}) do
            local start={X=a.X-fy*side*.22,Y=a.Y+fx*side*.22,Z=a.Z-8}
            local target={X=a.X+fx*depth-fy*side,Y=a.Y+fy*depth+fx*side,Z=focusZ-38}
            target=shorten(start,target,42)
            trace(lib,pawn,start,target,0,seen,central,false,42)
            trace(lib,pawn,target,start,1,seen,central,false,42)
        end
    end
    if successful==0 or (lastError and not next(seen)) then return false,lastError end
    local extra,reasons={},{}
    if config.ComplexFallback then
        local center={}
        for _,side in ipairs({0,-65,65}) do
            local target=shorten(a,{X=b.X-fy*side,Y=b.Y+fx*side,Z=b.Z+35},0)
            for channel=0,1 do
                local ok,err=pcall(cast,a,contact,lib,pawn,a,target,channel,extra,center,side==0,nil,true,nil,side==0)
                if not ok and probe then probe.error(err) end
                if side==0 then trace(lib,pawn,target,a,channel,seen,central,true,nil,true,far,true) end
            end
        end
        for id,c in pairs(extra) do
            seen[id]=c
            if center[id] then central[id]=true end
        end
    end
    local view={a=a,body={X=b.X,Y=b.Y,Z=b.Z+35},waist=b.Z,feet=contact.feet,samples=contact.samples,reach=math.max(200,depth),fx=fx,fy=fy,limit=limit,
        focus={X=a.X+fx*depth,Y=a.Y+fy*depth,Z=focusZ}}
    -- Predict after the normal owner search so speculative hits cannot
    -- pull already visible neighbours into the real view.
    if detailDelay>0 then detailDelay=detailDelay-1 end
    if phase==0 and next(seen) and detailDelay==0 then
        local ok,err=pcall(details,lib,view,seen)
        if not ok then detailDelay=60 log("detail lookup unavailable: "..tostring(err)) end
    end
    phase=(phase+1)%3
    local early={}
    local good,future=pcall(forecast,manager,a,b,rot)
    if good and future then
        local candidates={}
        local function ahead()
            local start=future.a
            local finish={X=future.body.X-66*future.fx,Y=future.body.Y-66*future.fy,Z=future.body.Z}
            cast(start,{},lib,pawn,start,finish,0,candidates,{},false,42)
            cast(start,{},lib,pawn,start,future.focus,1,candidates,{},false,nil,config.ComplexFallback)
        end
        local ok,err=pcall(ahead)
        if not ok and probe and probe.marked() then probe.error(err) end
        if next(candidates) and detailDelay==0 then
            local found=pcall(details,lib,future,candidates)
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
    if config.ScanFoliage then
        local checked,why=pcall(vegetation,pc,lib,view,seen)
        if not checked then plants={delay=100} log("foliage retry "..tostring(why)) end
    end
    local facade=config.ScanClimbers and climbers.update(pc,lib,view,seen,intersects) or {}
    local blocked,hitDepth,ground,source=false,nil,false,nil
    local links={}
    local function inRange(c)
        local p,e={},{}
        lib:GetComponentBounds(c,p,e,{})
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
        local center,extent={},{}
        lib:GetComponentBounds(c,center,extent,{})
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
        if not hidden[id] and not pending[id] and (not excluded[id] or excluded[id]~=c:GetFullName()) then
            if not early[id] and not inRange(c) then reasons[id]="outside-depth" return end
            local ok,info,prop=eligible(c,lib,view,facade[id],body)
            if not body and (central[id] or (contact[id] and contact[id]~="predicted")) then
                if info=="structure" then
                    blocked=true
                    local d,method=far[id],far.method[id]
                    if not d then
                        -- Estimate exit along the camera-to-hero segment.
                        local center,extent={},{}
                        lib:GetComponentBounds(c,center,extent,{})
                        local crossed,exit=intersects(a,view.body,center,extent,0)
                        d=crossed and exit*(heroDepth+35*axis.Z) or heroDepth
                        method=crossed and "bounds" or "limit"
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
                        local found,why=pcall(upperParts,lib,hidden[id],links)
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
    if blocked then
        guard,lastHit,lastSource=3,hitDepth,source
    elseif ground then
        guard,lastHit,lastSource=0,nil,nil
    else
        guard=math.max(0,guard-1)
    end
    local native=false
    local status="clear"
    if nativeLocked then
        near.reset()
        native,status=true,"native-locked"
    elseif guard>0 then
        local accepted,why=near.update(pc,manager,a,axis,heroDepth,lastHit,probe and probe.marked(),lastSource)
        native=not accepted
        status=why
        if ground then status=status.." alongside-ground" end
    else
        near.reset()
        native=near.pending==true
        if ground then status="ground" end
    end
    if probe then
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
