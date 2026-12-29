FixCombatCamera 0.6.9 Beta | The Blood of Dawnwalker | Windows
Requires UE4SS (developed with 4.0.0, build 30afe5ff). Install it separately.

In supported ground combat, the camera can move through walls. The mod
adjusts the near clipping plane and temporarily hides small obstructions
to keep the player in view. Press F7 to pause or resume automatic operation.

INSTALL
1. Close the game. Back up your settings and move older copies of
   FixCombatCamera or DawnwalkerCombatCamera outside ue4ss\Mods.
2. Copy the Mods folder into The Blood of Dawnwalker\Dawnwalker\Binaries\Win64\ue4ss
   Merge folders. Check for ue4ss\Mods\FixCombatCamera\Scripts\main.lua.
3. The included enabled.txt activates the mod. If you manage mods via
   ue4ss\Mods\mods.txt, remove FixCombatCamera\enabled.txt and set one
   entry to FixCombatCamera : 1 instead. Preserve other mods.
4. Launch the game and check UE4SS.log for [FixCombatCamera] 0.6.9 NearClip.
   Enter ground combat near a wall. Compare the view with F7.

SETTINGS
Edit Scripts\FCCSettings.lua in the mod folder and restart the game.
F10 marks 60 scans for diagnostics. Set MaterialProbe to false to disable
sampling and release F10. Try ComplexFallback = false if combat stutters.

BETA LIMITATIONS
Clipping affects the entire view. Nearby weapons or scenery may be cut
off, and some walls may still block the view, especially near floors.
Avoid other mods that change the near clip plane. After clipping activates,
the reset requests 1 cm instead of the original 0.5 cm. Restart the game
to restore the original value. No engine settings are saved to disk.

UNINSTALL
Close the game, remove ue4ss\Mods\FixCombatCamera and remove its entry
from mods.txt if present. Leave the loader and other mods in place.
