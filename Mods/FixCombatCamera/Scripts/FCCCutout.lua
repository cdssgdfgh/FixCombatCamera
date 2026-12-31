-- Pure floor classification. No rendering calls.
local M={}
local ground={"floor","pavement","paving","walkway","sidewalk","cobblestone","stairs","staircase","landing","platform","ground","road","ramp","steps","terrain"}
local architecture={"railing","handrail","banister","balustr","beam","wall","pillar","ceiling","roof","doorframe","windowframe"}
local function has(list,leaf)
    for _,word in ipairs(list) do
        if leaf:find(word,1,true) then return true end
    end
    return false
end
function M.feet(pawn,origin)
    local ok,h=pcall(function() return pawn.CapsuleComponent:GetScaledCapsuleHalfHeight() end)
    if ok and type(h)=="number" and h>10 and h<250 then return origin-h end
    return origin-90
end

-- Only retain numbers for this scan. Ignore initial overlaps: their
-- depenetration normal is not a reliable normal of the rendered surface.
function M.sample(samples,id,hit,a,b,feet)
    if hit.bStartPenetrating then return end
    local normal=hit.ImpactNormal
    local nz=normal and normal.Z
    if type(nz)~="number" then return end
    local t=hit.Time
    local z
    if type(t)=="number" and t>0 and t<=1 then
        z=a.Z+(b.Z-a.Z)*t
    elseif hit.ImpactPoint then
        z=hit.ImpactPoint.Z
    end
    if type(z)~="number" or z<math.min(a.Z,b.Z)-2 or z>math.max(a.Z,b.Z)+2 then return end
    local evidence=samples[id] or {}
    samples[id]=evidence
    if nz>=.65 and z<=feet+40 then evidence.support=true end
    if nz<-.65 and z>feet+115 then evidence.overhead=true end
    if math.abs(nz)<.5 and z>feet+55 then evidence.face=true end
end

-- Key only immutable asset traits by name, never cache a surface decision.
local traits,count={},0
local function trait(name)
    if traits[name] then return traits[name] end
    if count>=512 then traits,count={},0 end
    local leaf=(name:match("[^./]+$") or name):lower():gsub("underground",""):gsub("background","")
    local value=has(architecture,leaf) and "architecture" or has(ground,leaf) and "ground" or "other"
    traits[name],count=value,count+1
    return value
end
function M.classify(name,feet,centerZ,halfZ,evidence)
    if evidence and evidence.support then return "support" end
    if centerZ+halfZ<=feet+25 then return "below-feet" end
    local kind=trait(name)
    if kind=="architecture" then return "structure" end
    if evidence and evidence.overhead then return "structure" end
    if kind=="ground" then
        if centerZ-halfZ>feet+115 or (evidence and evidence.face and centerZ-halfZ>feet+40) then return "structure" end
        return "ground-name"
    end
    return nil
end
return M
