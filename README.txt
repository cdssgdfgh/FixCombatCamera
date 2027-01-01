FixCombatCamera 0.7.4 Trace Reuse Diagnostic | The Blood of Dawnwalker | Windows PC

Keep the hero in view when a wall, beam or floor gets between the combat
camera and the player. The mod uses the existing camera. It temporarily
clips nearby geometry and hides some small props. It leaves Nanite enabled
and does not replace materials. Wall and ceiling traversal are excluded.

DIAGNOSTIC BUILD
This GitHub build logs performance measurements to UE4SS.log by default.
The Nexus Mods 0.7.4 Beta package omits the diagnostic code.
F7 pauses or resumes the camera mod. F10 requests a visibility capture
for the next 60 scans. Look for FCCVisibility in the log to confirm it.
Compare FCCPerf entries for COMBAT and PAUSED. FCCStages reports time
spent in each stage. FCCSpike reports the slowest update in each interval
with updates over 5 ms. World delta samples cover only selected frames.
To disable measurements and F10, set PerformanceLogging and MaterialProbe
to false in FCCSettings.lua and restart the game.

REQUIREMENT
Install a working UE4SS setup for Dawnwalker first. Tested on the Steam
version with UE4SS 4.0.0 (30afe5ff). UE4SS is distributed separately.
https://github.com/UE4SS-RE/RE-UE4SS/releases
The test setup used engine override 5.5, HookEngineTick = 1 and
bUseUObjectArrayCache = false. Keep your working game-specific setup.

DOWNLOAD
https://github.com/cdssgdfgh/FixCombatCamera/raw/main/FixCombatCamera-0.7.4-Diagnostic.zip

MANUAL INSTALLATION
1. Close the game. If upgrading, back up FCCSettings.lua and move any
   previous FixCombatCamera or DawnwalkerCombatCamera folder outside Mods.
2. Locate Dawnwalker.exe in the game installation. Open the ue4ss folder
   next to it, usually The Blood of Dawnwalker\Dawnwalker\Binaries\Win64\ue4ss.
3. Extract the Mods folder from the ZIP into ue4ss. Merge with the existing
   Mods folder. Check that the following path exists:
   ue4ss\Mods\FixCombatCamera\Scripts\main.lua
4. The empty enabled.txt activates the mod. If managing mods with mods.txt,
   remove FixCombatCamera\enabled.txt and set one FixCombatCamera : 1 entry
   in ue4ss\Mods\mods.txt instead. Keep all other entries intact.
5. Launch the game and enter ground combat near a wall or staircase.
   Press F7 to compare the camera modes.

CONTROLS AND OPTIONS
Automatic by default in supported ground combat. F7 pauses or resumes
the mod. A brief English message under the compass confirms the change.
Edit Mods\FixCombatCamera\Scripts\FCCSettings.lua and restart the game.
  FloorCutaway = false   Restore the previous floor protection.
  ComplexFallback = false  Reduce extra traces if combat stutters.
  ToggleKey = "F7"       Change the toggle key if another mod uses it.

LIMITATIONS
The near plane affects the whole view. It can cut off weapons, steps or
nearby scenery. Thick or combined meshes can still block the view. Avoid
other mods that change the near plane or combat camera collision.
After clipping, the reset requests 1 cm because the engine command cannot
restore 0.5 cm. Restarting the game restores the original value.
If the engine rejects clipping, normal collision may return until the
next combat session. No persistent engine configuration is written.

UNINSTALL
Close the game. Remove only ue4ss\Mods\FixCombatCamera and its mods.txt
entry if present. Keep the loader and other mods.

Credits: UE4SS team for the Lua mod loader. The author designed and
playtested the mod. OpenAI Codex generated most Lua code and documentation.

