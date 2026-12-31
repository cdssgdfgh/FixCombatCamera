-- Local mesh box transformed into world space. Only numeric snapshots survive a scan.
local G={}
local cache,tick,budget={},0,0
function G.reset() cache,tick={},0 end
function G.begin()
    tick=tick+1
    budget=2
    if tick%32==0 then
        for id,items in pairs(cache) do
            for key,r in pairs(items) do if r.untilTick<tick then items[key]=nil end end
            if not next(items) then cache[id]=nil end
        end
    end
end

local function meshBox(mesh)
    local box=mesh:GetBoundingBox()
    return box.Min,box.Max
end
local function meshBounds(mesh,extended)
    local b=extended and mesh.ExtendedBounds or mesh:GetBounds()
    local o,e=b.Origin,b.BoxExtent
    return {X=o.X-e.X,Y=o.Y-e.Y,Z=o.Z-e.Z},{X=o.X+e.X,Y=o.Y+e.Y,Z=o.Z+e.Z}
end
local function build(c,item)
    local isGroup=c:IsA("/Script/Engine.InstancedStaticMeshComponent")
    local lo,hi,tr,kind
    if isGroup then
        local n=c:GetInstanceCount()
        if n==1 and (not item or item<0) then item=0 end
        if not item or item<0 or item>=n or item%1~=0 then return nil,"index" end
        local ok
        ok,lo,hi=pcall(meshBox,c.StaticMesh)
        if not ok or not lo or not hi then ok,lo,hi=pcall(meshBounds,c.StaticMesh) end
        if not ok or not lo or not hi then ok,lo,hi=pcall(meshBounds,c.StaticMesh,true) end
        if ok and lo and hi then
            tr={}
            if not c:GetInstanceTransform(item,tr,true) then return nil,"instance-transform" end
            kind="instance-obb"
        elseif n>1 then
            -- Component bounds for a batch cannot be assigned to a single instance.
            return nil,"mesh-box"
        end
    end
    if not tr then
        lo,hi={},{}
        c:GetLocalBounds(lo,hi)
        tr=c:K2_GetComponentToWorld()
        kind=isGroup and "single-obb" or "mesh-obb"
    end
    local q,s,p=tr.Rotation,tr.Scale3D,tr.Translation
    local x,y,z,w=q.X,q.Y,q.Z,q.W
    local norm=x*x+y*y+z*z+w*w
    if not (norm>.99 and norm<1.01) then return nil,"rotation" end
    local box={x=p.X,y=p.Y,z=p.Z,kind=kind}
    local function row(i,u,v,r,name)
        local k=s[name]
        local a,b=lo[name]*k,hi[name]*k
        if not (math.abs(k)>.00001 and math.abs(b-a)>.001 and math.abs(b-a)<100000) then return false end
        box[i]={u,v,r,math.min(a,b),math.max(a,b)}
        return true
    end
    -- Columns of the rotation matrix project a world vector onto local axes.
    if not row(1,1-2*(y*y+z*z),2*(x*y+w*z),2*(x*z-w*y),"X")
        or not row(2,2*(x*y-w*z),1-2*(x*x+z*z),2*(y*z+w*x),"Y")
        or not row(3,2*(x*z+w*y),2*(y*z-w*x),1-2*(x*x+y*y),"Z") then
        return nil,"extent"
    end
    return box,kind
end

local function lookup(c,id,item)
    local key=item or -1
    local items=cache[id]
    local prev=items and items[key]
    if prev and prev.untilTick>=tick and
        (prev.at==tick or prev.mesh==c.StaticMesh:GetAddress()) then
        return prev.box,prev.kind
    end
    if budget<=0 then return nil,"budget" end
    budget=budget-1
    local ok,box,kind=pcall(build,c,item)
    if not ok then
        box,kind=nil,"transform"
    end
    local ttl=c.Mobility==0 and 9 or 0
    if not items then items={} cache[id]=items end
    items[key]={at=tick,untilTick=tick+ttl,mesh=c.StaticMesh:GetAddress(),box=box,kind=kind}
    return box,kind
end

local function calculate(c,id,item,a,b,axis,heroDepth)
    local box,kind=lookup(c,id,item)
    if not box then return nil,kind end
    local x,y,z=a.X-box.x,a.Y-box.y,a.Z-box.z
    local dx,dy,dz=b.X-a.X,b.Y-a.Y,b.Z-a.Z
    local length=dx*axis.X+dy*axis.Y+dz*axis.Z
    if length<=0 then return nil,"behind" end
    local first,last=0,1
    for i=1,3 do
        local r=box[i]
        local start=x*r[1]+y*r[2]+z*r[3]
        local delta=dx*r[1]+dy*r[2]+dz*r[3]
        if math.abs(delta)<.0001 then
            if start<r[4] or start>r[5] then return nil,"outside" end
        else
            local u,v=(r[4]-start)/delta,(r[5]-start)/delta
            first=math.max(first,math.min(u,v))
            last=math.min(last,math.max(u,v))
            if first>last then return nil,"outside" end
        end
    end
    -- If the endpoint is inside, the actual exit is unknown. The hero cap
    -- remains mandatory even when both segment endpoints are inside a wall.
    local d=math.min(last*length,heroDepth-.01)
    if not (d>0 and first*length<heroDepth) then return nil,"outside" end
    return d,last==1 and kind.."-inside" or kind
end
function G.depth(...)
    local ok,d,kind=pcall(calculate,...)
    if not ok then return nil,"geo-error" end
    return d,kind
end
return G
