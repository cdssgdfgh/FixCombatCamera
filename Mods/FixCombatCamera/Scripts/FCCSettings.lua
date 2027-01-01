-- FixCombatCamera 0.7.4 Trace Reuse Diagnostic
-- Use true or false without quotes. Keep the commas.
return {
    PerformanceLogging = true, -- aggregate timings in UE4SS.log, including F7 pause
    FloorCutaway = true,      -- clip floors between the camera and hero
    MaxNearCm = 400,           -- hard cap in centimetres (50-400)
    HeroMarginCm = 55,         -- fallback; projected capsule + 6 cm
    CloseMarginCm = 40,        -- tight wall clearance from hero axis, before tilt (40-55 cm)
    StartEnabled = true,       -- false starts paused
    LookAheadScans = 2,       -- 0 disables prediction, 1-3 scans ahead (max 100 cm)
    ToggleKey = "F7",          -- "F1" to "F12", or "None" to disable the shortcut
    VignetteIntensity = 0.68,  -- 0 disables the mod's edge shading, maximum 1
    ScanFoliage = false,       -- optional global foliage scan, may cause stutter
    ScanClimbers = false,      -- optional global ivy scan, may cause stutter
    MaterialProbe = true,     -- visibility diagnostics; F10 marks the next 60 scans
    ComplexFallback = true,   -- extra mesh traces; disable if frame time rises in combat
    DebugLogging = false,      -- detailed camera and obstruction events in UE4SS.log
}
