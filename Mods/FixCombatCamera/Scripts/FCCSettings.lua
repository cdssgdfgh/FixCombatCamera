-- FixCombatCamera 0.7.3 Beta
-- Use true or false without quotes. Keep the commas.
return {
    FloorCutaway = true,      -- clip floors between the camera and hero
    MaxNearCm = 245,           -- hard cap in centimetres (50-270)
    HeroMarginCm = 55,         -- fallback; projected capsule + 6 cm
    StartEnabled = true,       -- false starts paused
    LookAheadScans = 2,       -- 0 disables prediction, 1-3 scans ahead (max 100 cm)
    ToggleKey = "F7",          -- "F1" to "F12", or "None" to disable the shortcut
    VignetteIntensity = 0.68,  -- 0 disables the mod's edge shading, maximum 1
    ScanFoliage = false,       -- optional global foliage scan, may cause stutter
    ScanClimbers = false,      -- optional global ivy scan, may cause stutter
    ComplexFallback = true,   -- extra mesh traces; disable if frame time rises in combat
}
