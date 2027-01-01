-- Only use the global plane when the local perspective camera inherits it.
-- Do not modify the projection cache, Nanite flags or materials.
local M={shoulders=true,reverse=false,geometry=true}
local helpers=require("UEHelpers")
local perf=require("FCCPerf")
local cfg=require("FCCConfig")
local saved,applied,owner,reported
local restoredBase
local function log(s) print("[FCCNear] "..s.."\n") end
local function valid(o) return o and o:IsValid() end
local function command(pc,n)
    perf.command=true perf.count("command")
    local lib=helpers.GetKismetSystemLibrary()
    if not valid(pc) then pc=helpers.GetPlayerController() end
    assert(valid(pc),"awaiting local controller")
    local text=("r.SetNearClipPlane %.4f"):format(n):gsub(",",".")
    lib:ExecuteConsoleCommand(pc,text,pc)
end
function M.reset()
    if not saved then return true end
    -- UE 5.5 clamps console writes to 1 cm. Never change Engine.ini.
    local restore=math.max(1,saved)
    local ok,err=true,nil
    if applied then ok,err=pcall(command,owner,restore) end
    if not ok then
        if not M.pending then log("restore pending "..tostring(err)) end
        M.pending=true
        return false
    end
    if applied then
        if restore~=saved and restoredBase~=restore then log(("restore requested=%.2f configured=%.2f (console minimum)"):format(restore,saved)) end
        restoredBase=restore
    end
    saved,applied,owner,M.pending=nil,nil,nil,nil
    return true
end
-- UE deprojects the near-plane point. Project that point on the view axis
-- so the measurement also works off-centre and with letterboxing.
local function measure(pc,a,axis)
    perf.count("projection")
    local p,dir={},{}
    assert(pc:DeprojectScreenPositionToWorld(1,1,p,dir),"deprojection unavailable")
    local d=(p.X-a.X)*axis.X+(p.Y-a.Y)*axis.Y+(p.Z-a.Z)*axis.Z
    assert(d>0 and d<5000,"invalid projection")
    return d
end
local function apply(pc,cam,a,axis,target)
    if not pc:IsLocalPlayerController() then M.reset() return false,"not-local" end
    local pov=cam.CameraCachePrivate.POV
    if pov.PerspectiveNearClipPlane>0 then
        M.reset()
        return false,"camera-override="..tostring(pov.PerspectiveNearClipPlane)
    end
    if not saved then
        local current=measure(pc,a,axis)
        local engine=helpers.GetEngine()
        assert(valid(engine),"no engine")
        local base=engine.NearClipPlane
        local match=math.abs(current-base)<.1
        local clamped=base<1 and restoredBase==1 and math.abs(current-1)<.1
        if not (base>=.5 and base<100 and (match or clamped)) then
            return false,("unexpected-base=%.2f configured=%s"):format(current,tostring(base))
        end
        saved,owner=base,pc
    end
    if target<=math.max(1,saved) then
        return M.reset(),"extend"
    end
    target=math.floor(target)
    if not applied or math.abs(target-applied)>=3 or target<applied then
        applied=target
        command(pc,target)
    end
    local actual=measure(pc,a,axis)
    if math.abs(actual-applied)>.25 then
        error(("projection rejected requested=%.1f measured=%.1f"):format(applied,actual))
    end
    return true,("requested=%.1f measured=%.1f base=%.1f"):format(applied,actual,saved)
end
function M.limit(heroDepth,margin,source)
    local floorOnly=source and source:find("^floor")
    local maxDepth=math.min(cfg.MaxNearCm,floorOnly and 245 or math.huge)
    local safe=math.max(0,heroDepth-(margin or cfg.HeroMarginCm))
    if safe<=maxDepth then return safe,"hero-margin" end
    return maxDepth,maxDepth<cfg.MaxNearCm and "floor-limit" or "max-near"
end
function M.update(pc,cam,a,axis,heroDepth,hitDepth,marked,source,margin)
    local limit=M.limit(heroDepth,margin,source)
    if M.pending then M.reset() return false,"unavailable" end
    -- Release a previously compressed camera at the original plane first.
    -- Once it extends, the next scan can clip the obstruction safely.
    local target=math.min(limit,hitDepth and hitDepth+10 or limit)
    local ok,accepted,detail=pcall(apply,pc,cam,a,axis,target)
    if not ok then
        log("native fallback: "..tostring(accepted))
        M.reset()
        return false,"failed"
    end
    if marked or reported~=accepted then
        log(("hero=%.1f hit=%.1f source=%s %s"):format(heroDepth,hitDepth or -1,source or "limit",detail))
        reported=accepted
    end
    return accepted,detail,applied
end
return M
