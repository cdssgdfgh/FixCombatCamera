-- Direct visibility readback. Never change scene state in the sampler.
local P={}
local serial,remaining,lines,tick=0,0,0,0
local done={}
local function log(s)
    if lines>=450 then return end
    lines=lines+1
    print("[FCCVisibility] "..serial.." "..s.."\n")
end
function P.mark(active)
    serial=serial+1
    remaining,lines,done=60,0,{}
    log("MARK active="..tostring(active))
end
function P.marked() return remaining>0 end
function P.error(err) log("read failed "..tostring(err):sub(1,160)) end
function P.step(seen,central,hidden,reasons,contact,depth,early,native,status)
    tick=tick+1
    if remaining==0 and tick%5~=1 then return end
    local total,confirmed,groups,missed,predicted=0,0,0,0,0
    local function inspect(id,c)
        local grouped=c:IsA("/Script/Engine.InstancedStaticMeshComponent")
        local flag=c.bVisibleInSceneCaptureOnly==true
        local state=reasons[id] or "skipped"
        if hidden[id] then
            total=total+1
            if grouped then groups=groups+1 end
            if early[id] then predicted=predicted+1 end
            if flag then confirmed=confirmed+1 end
            state=flag and "hidden" or "visibility-lost"
        elseif not flag then missed=missed+1 end
        local key=tostring(id).."/"..state.."/"..tostring(contact[id]).."/"..tostring(early[id])
        if done[key] then return end
        done[key]=true
        log("component="..c:GetFullName().." mesh="..c.StaticMesh:GetFullName()
            .." decision="..state.." flag="..tostring(flag).." instances="..(grouped and c:GetInstanceCount() or 1)
            .." early="..tostring(early[id]==true).." central="..tostring(central[id]==true).." camera="..(contact[id] or "none"))
    end
    local function sample(id,c)
        local ok,err=pcall(inspect,id,c)
        if not ok then P.error(err) end
    end
    for id,rec in pairs(hidden) do sample(id,rec.component) end
    for id,c in pairs(seen) do if not hidden[id] then sample(id,c) end end
    if remaining>0 then
        if remaining%6==0 or remaining==1 then
            log(("depth=%.1f selected=%d confirmed=%d groups=%d skipped=%d early=%d native=%s"):format(depth,total,confirmed,groups,missed,predicted,tostring(native)).." clip="..tostring(status))
        end
        remaining=remaining-1
        if remaining==0 then log("END") end
    end
end
return P
