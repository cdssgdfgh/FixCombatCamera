-- Locate decorative meshes with no collision or attachment to the wall.
-- Only supply candidates. DWReveal retains ownership of all visibility changes.
local M={}
local state={}
local function valid(o) return o and o:IsValid() end
local debugLog=require("FCCConfig").DebugLogging
local function log(s) if debugLog then print("[DWClimbers] "..s.."\n") end end
local types={"ivy","vine","creeper","climber","climbingplant","wisteria","briar",
    "bramble","thorn","dogrose","shrub","bush","hedge","branch","leaves","leaf",
    "twigs","liana","grape","hopplant","wallplant","wallroot","hangingplant","fern"}
local function matches(mesh)
    local key=mesh:GetAddress()
    if state.names[key]~=nil then return state.names[key] end
    local path=mesh:GetFullName():lower()
    local yes=false
    if not path:find("grass",1,true) and not path:find("turf",1,true)
        and not path:find("wildweed",1,true) and not path:find("haypatch",1,true) then
        local asset=path:match("[^/]+$") or path
        yes=path:find("/vegetation/",1,true)~=nil or path:find("/foliage/",1,true)~=nil
        if not yes then
            for _,word in ipairs(types) do
                if asset:find(word,1,true) or path:find("/"..word,1,true) then yes=true break end
            end
        end
        if asset:find("tree",1,true) or asset:find("trunk",1,true) or path:find("/trees/",1,true) then yes=false end
    end
    state.names[key]=yes
    return yes
end
local function mapKey(world)
    local path=world:GetFullName():match("(/Game/[^:]+)")
    return path and path:gsub("/_Generated_/.*",""):gsub("%.[^/]+$","")
end
local function collect(c,lib)
    if not valid(c) then return end
    local mesh=c.StaticMesh
    if not valid(mesh) or not matches(mesh) or c:IsA("/Script/Foliage.GrassInstancedStaticMeshComponent") then return end
    local owner=c:GetOwner()
    if not valid(owner) then return end
    local w=owner:GetWorld()
    if not valid(w) or (w:GetAddress()~=state.world and
        (not state.map or mapKey(w)~=state.map)) then return end
    local p,e={},{}
    lib:GetComponentBounds(c,p,e,{})
    -- A scene-capture flag hides the whole component, so avoid landscape-wide batches.
    if math.max(e.X,e.Y)>400 or e.Z>750 or e.Z<8 then return end
    local key=math.floor(p.X/1000)..":"..math.floor(p.Y/1000)
    local cell=state.cells[key] or {}
    state.cells[key]=cell
    cell[#cell+1]={c=c,id=c:GetAddress(),mesh=mesh:GetAddress(),p=p,e=e}
    state.count=state.count+1
end
local function scan(pc,lib,view,seen,intersects,found)
    local world=pc:GetWorld()
    if not valid(world) then return end
    if state.world~=world:GetAddress() then
        state={world=world:GetAddress(),cells={},names={},count=0,age=0}
        if world.GetFullName then state.map=mapKey(world) end
    end
    state.age=state.age+1
    if not state.list and (state.age==1 or state.age>=900) then
        state.list=FindAllOf("StaticMeshComponent") or {}
        state.age,state.index,state.limit=0,#state.list,#state.list
        state.old,state.cells,state.names,state.count=state.cells,{},{},0
    end
    if state.list then
        for i=1,math.min(256,state.index) do
            local c=state.list[state.index]
            state.index=state.index-1
            local ok,err=pcall(collect,c,lib)
            if not ok and not state.warn then log("index skipped "..tostring(err)) state.warn=true end
        end
        if state.index==0 then
            log(("checked=%d candidates=%d"):format(state.limit,state.count))
            state.list,state.old=nil,nil
            state.age=2
        end
    end
    local function visit(cells)
        if not cells then return end
        local a=view.a
        local x,y=math.floor(a.X/1000),math.floor(a.Y/1000)
        for i=x-1,x+1 do
            for j=y-1,y+1 do
                local cell=cells[i..":"..j]
                if cell then
                    for _,item in ipairs(cell) do
                        local c,p,e=item.c,item.p,item.e
                        if (intersects(a,view.body,p,e,45) or intersects(a,view.focus,p,e,62))
                            and valid(c) and c:GetAddress()==item.id and valid(c.StaticMesh)
                            and c.StaticMesh:GetAddress()==item.mesh then
                            seen[item.id]=c
                            found[item.id]=true
                        end
                    end
                end
            end
        end
    end
    visit(state.cells)
    visit(state.old)
    -- Components already discovered through their wall need not wait for indexing.
    for id,c in pairs(seen) do
        if not found[id] and valid(c) and valid(c.StaticMesh) and matches(c.StaticMesh) then
            found[id]=true
        end
    end
end
function M.update(pc,lib,view,seen,intersects)
    local found={}
    if state.delay and state.delay>0 then state.delay=state.delay-1 return found end
    local ok,err=pcall(scan,pc,lib,view,seen,intersects,found)
    if not ok then log("retry "..tostring(err)) state={delay=100} end
    return found
end
return M
