-- Validate a separate settings file so an editing error does not stop the mod.
local defaults = {
    PerformanceLogging=true,
    FloorCutaway=true,
    CloseMarginCm=40,
    MaxNearCm=400, HeroMarginCm=55, LookAheadScans=2, StartEnabled=true, ToggleKey="F7", VignetteIntensity=0.68,
    ScanFoliage=false, ScanClimbers=false, DebugLogging=false, MaterialProbe=true, ComplexFallback=true
}
local function warn(message)
    print("[FixCombatCamera] " .. message .. "\n")
end
local ok, values = pcall(require, "FCCSettings")
if not ok or type(values) ~= "table" then
    warn("Cannot load FCCSettings.lua. Using defaults.")
    values = {}
end
local config = {}
for key, default in pairs(defaults) do
    local v = values[key]
    local valid = type(v) == type(default)
    if key == "VignetteIntensity" then
        valid = valid and v >= 0 and v <= 1
    elseif key=="MaxNearCm" then
        valid=valid and v>=50 and v<=400
    elseif key=="CloseMarginCm" then
        valid=valid and v>=40 and v<=55
    elseif key=="HeroMarginCm" then
        valid=valid and v>=35 and v<=100
    elseif key == "LookAheadScans" then
        valid = valid and v >= 0 and v <= 3 and v%1==0
    elseif key == "ToggleKey" then
        valid = valid and (v == "None" or v:match("^F[1-9]$") or v:match("^F1[012]$"))
    end
    if not valid then
        if v ~= nil then warn("Invalid " .. key .. ". Using " .. tostring(default)) end
        v = default
    end
    config[key] = v
end
if not config.StartEnabled and config.ToggleKey == "None" then
    warn("Cannot resume without a key. Starting enabled.")
    config.StartEnabled = true
end
config.DynamicNear=true
config.StableNear=true
return config
