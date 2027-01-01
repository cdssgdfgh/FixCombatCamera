-- FixCombatCamera 0.7.4 Trace Reuse Diagnostic, UE4SS 4.0.0
local perf=require("FCCPerf")
local config = require("FCCConfig")
local helpers = require("UEHelpers")
local baseName = "BP_CameraMode_Base_LongRange_C"
local combatName = "BP_CameraMode_CombatFromArm_VeryLongRange_C"
local reveal = require("DWReveal")
local near=require("FCCNear")
local enabled, active = config.StartEnabled, nil
local scanFailures, modeFailures = 0, 0

local function notice(s)
    print("[FixCombatCamera] " .. s .. "\n")
end
local function log(s)
    if config.DebugLogging then notice(s) end
end

local function valid(obj)
    return obj and obj:IsValid()
end

-- A local player can survive map travel. Resolve its current controller
-- every tick and never trust a reference belonging to a previous world.
local player,worldId,backoff=nil,nil,0
local function resetPlayer()
    player,worldId,backoff=nil,nil,0
end
local function localController()
    local v=helpers.GetGameViewportClient()
    if not valid(v) then resetPlayer() return end
    local w=v.World
    if not valid(w) then resetPlayer() return end
    local id=w:GetAddress()
    if id~=worldId then resetPlayer() worldId=id end
    if valid(player) then
        local pc=player.PlayerController
        if valid(pc) then
            local world=pc:GetWorld()
            if valid(world) and world:GetAddress()==id then
                perf.path="cached"
                return pc
            end
        end
        player=nil
    end
    perf.path="local"
    local pc=helpers.GetGameplayStatics():GetPlayerController(w,0)
    if valid(pc) and pc:IsLocalPlayerController() then
        player=pc.Player
        return pc
    end
end
local function controller()
    if backoff>0 then backoff=backoff-1 return end
    local ok,pc=pcall(localController)
    if ok then return pc end
    resetPlayer()
    perf.path="fallback"
    local fallback=helpers.GetPlayerController()
    if not valid(fallback) then backoff=5 end
    return fallback
end

-- A transient UMG overlay, independent of the game's quest notifications.
-- The existing 50 ms monitor also runs while the mod is paused.
local popup, ticksLeft
local function clearPopup()
    if not popup then return end
    local widget=popup
    local ok,err=pcall(function()
        if valid(widget) then widget:RemoveFromParent() end
    end)
    popup,ticksLeft=nil,nil
    if not ok then notice("HUD cleanup failed: "..tostring(err)) end
end
local function showToggleStatus(message)
    clearPopup()
    local ok,err=pcall(function()
        local pc=controller()
        if not valid(pc) or not pc:IsLocalPlayerController() then return end
        local viewport=FindFirstOf("GameViewportSubsystem")
        local class=StaticFindObject("/Script/UMG.TextBlock")
        assert(valid(viewport) and valid(class),"UMG unavailable")
        local widget=StaticConstructObject(class,pc)
        assert(valid(widget),"TextBlock unavailable")
        widget:SetText(FText(message or (enabled and "FixCombatCamera Enabled" or "FixCombatCamera Disabled")))
        widget:SetShadowColorAndOpacity({R=0,G=0,B=0,A=1})
        widget:SetShadowOffset({X=2,Y=2})
        widget:SetVisibility(3) -- HitTestInvisible
        local slot={
            Anchors={Minimum={X=.5,Y=.16},Maximum={X=.5,Y=.16}},
            Alignment={X=.5,Y=0},
            Offsets={Left=0,Top=0,Right=0,Bottom=0},
            ZOrder=100,bAutoRemoveOnWorldRemoved=true
        }
        popup,ticksLeft=widget,40
        assert(viewport:AddWidget(widget,slot),"viewport rejected TextBlock")
    end)
    if not ok then
        clearPopup()
        notice("HUD notification failed: "..tostring(err))
    end
end

local function className(obj)
    return obj:GetClass():GetFName():ToString()
end

local lastReason, groundState, lastUpright
local function waiting(reason)
    if reason ~= lastReason then log("WAIT " .. reason) end
    lastReason = reason
end
-- Only the two-entry stack recorded in the ground combat test is supported.
local function candidate()
    local t=perf.on and perf.time()
    local pc = controller()
    if t then perf.controller(t) end
    local pawn = valid(pc) and pc.Pawn
    if not valid(pawn) then return nil,"no player" end
    local pcId,pawnId=pc:GetAddress(),pawn:GetAddress()
    local same=active and worldId and active.world==worldId and active.pcId==pcId
        and active.pawnId==pawnId and valid(active.pc) and valid(active.pawn)
    if not same and not pawn:IsA("/Script/Dawnwalker.DawnwalkerPlayerCharacter") then
        return nil, "no player"
    end
    local g, cam = pawn.AntiGravComponent, pawn.FollowCamera
    if not valid(g) or not valid(cam) then return nil, "missing component" end
    local anti, status = g:GetAntiGravModeEnabled(), g:GetAntiGravModeStatus()
    if anti ~= false or (status ~= 0 and status ~= 1) then
        return nil, "antiGrav=" .. tostring(anti) .. " status=" .. tostring(status)
    end
    local stack = cam.CameraModeStack
    if #stack ~= 2 then return nil, "different camera stack size=" .. #stack end
    local base, mode = stack[1].CameraMode, stack[2].CameraMode
    if not valid(base) or not valid(mode) then return nil, "invalid camera mode" end
    -- Reuse class checks only for the same live stack in the same world.
    -- Mode state, gravity and traversal checks are never cached.
    local baseId,combatId=base:GetAddress(),mode:GetAddress()
    if same and active.baseId==baseId and active.address==combatId and valid(active.mode)
        and valid(active.base) then
        perf.count("stackReuse")
    else
        local bn,cn=className(base),className(mode)
        if bn~=baseName or cn~=combatName or not mode:IsA("/Script/DogwoodCombat.CombatCameraMode") then
            return nil,"different camera mode "..bn.."/"..cn
        end
    end
    local bs, ms = base:GetState(), mode:GetState()
    if bs ~= 1 or ms ~= 1 then return nil, "blending base=" .. tostring(bs) .. " mode=" .. tostring(ms) end
    -- Surface type can retain the previous wall/ceiling long after detaching.
    local surface=g:GetAntiGravSurfaceType()
    if surface~=0 and surface~=1 and surface~=2 then
        return nil,"unknown surface=" .. tostring(surface)
    end
    local movement=pawn.CharacterMovement
    if not valid(movement) then return nil,"no movement component" end
    local up=pawn:GetActorUpVector()
    local down=movement:GetGravityDirection()
    local upright=up.Z>=.95 and down.Z<=-.95
    if config.DebugLogging or not upright then
        local state="status="..status.." surface="..surface
        if state~=groundState or upright~=lastUpright then
            log(("ground check %s upZ=%.3f gravityZ=%.3f accepted=%s"):format(
                state,up.Z,down.Z,tostring(upright)))
        end
        groundState,lastUpright=state,upright
        if not upright then return nil,"nonvertical "..state end
    end
    return mode, pc, pawn, pcId, pawnId, base, baseId, combatId
end

local function restore()
    if not active then return end
    local mode = active.mode
    if valid(mode) and mode:GetAddress() == active.address and className(mode) == combatName then
        if mode.bDisablePenetrationPrevention == true then
            mode.bDisablePenetrationPrevention = active.original
        end
        assert(mode.bDisablePenetrationPrevention == active.original, "restore readback failed")
    end
    active = nil
end

local function leave(reason)
    scanFailures=0
    local ok, why = pcall(reveal.close)
    if active then
        restore()
        log("OFF " .. reason)
    end
    if not ok then error(why) end
end
local function guarded(fn)
    local ok, err = pcall(fn)
    if ok then modeFailures=0 return end
    -- If ground combat cannot be verified, release control and recheck next tick.
    modeFailures=modeFailures+1
    if modeFailures==1 then notice("mode check failed: " .. tostring(err)) end
    resetPlayer()
    local restored, why = pcall(leave, "fallback")
    if not restored then notice("RESTORE ERROR " .. tostring(why)) end
end

local function scan(pc,pawn)
    return reveal.scan(pc,pawn,helpers.GetKismetSystemLibrary(),active.native)
end

local probeEnabled=config.MaterialProbe and config.ToggleKey~="F10"
local down,debounce,pollFailed=false,0,false
local inputKey
local function capture(source)
    if debounce>0 then return end
    debounce=5
    local ok,err=pcall(reveal.mark,active~=nil)
    if not ok then notice("F10 failed: "..tostring(err)) return end
    notice("F10 capture via "..source.." active="..tostring(active~=nil))
    showToggleStatus(active and "Diagnostic captured" or "Diagnostic armed - enter combat")
end
local function pollF10(pc)
    if not inputKey then inputKey={KeyName=FName("F10")} end
    local pressed=pc:IsInputKeyDown(inputKey)
    if pressed and not down then capture("controller") end
    down=pressed
end
local function monitor()
    if debounce>0 then debounce=debounce-1 end
    if popup then
        ticksLeft=ticksLeft-1
        if ticksLeft<=0 then clearPopup() end
    end
    if near.pending and not near.reset() then
        if active then leave("near reset") end
        return
    end
    local retried,why=pcall(reveal.retry,false)
    if not retried then notice("restore retry failed: "..tostring(why)) end
    if not enabled then
        if active then leave("manual retry") end
        return
    end
    local mode, pc, pawn, pcId, pawnId, base, baseId, combatId = candidate()
    if mode and probeEnabled and not pollFailed then
        local ok,why=pcall(pollF10,pc)
        if not ok then
            pollFailed=true
            notice("F10 controller fallback unavailable: "..tostring(why))
        end
    end
    if not mode then
        if active then
            leave(pc)
            lastReason=pc
        else
            waiting(pc)
        end
        return
    end
    if active and (active.address~=combatId or active.pcId~=pcId
        or active.pawnId~=pawnId or active.world~=worldId) then leave("new instance") end
    if not active then
        local original = mode.bDisablePenetrationPrevention
        if original ~= false then
            waiting("initial disablePrevention=" .. tostring(original))
            return
        end
        active = {mode=mode, address=combatId, original=original, pc=pc, pawn=pawn,
            pcId=pcId,pawnId=pawnId,world=worldId}
        lastReason=nil
        if config.DebugLogging then log("ON automatic ground combat " .. groundState) end
    end
    active.base,active.baseId=base,baseId
    local t=perf.on and perf.time()
    local called,ok,reason=pcall(scan,pc,pawn)
    if t then perf.scanned(t) end
    if not called or not ok then near.reset() end
    -- A failed projection or scan must not repeatedly switch collision
    -- as the compressed camera loses sight of the same obstacle.
    if reason=="structure" or ((not called or not ok) and scanFailures>=2) then
        if not active.native then notice("Native collision until combat exit: "..tostring(called and reason or ok)) end
        active.native=true
    end
    local bypass=not active.native and ((called and ok==true) or mode.bDisablePenetrationPrevention)
    if mode.bDisablePenetrationPrevention~=bypass then
        mode.bDisablePenetrationPrevention=bypass
        assert(mode.bDisablePenetrationPrevention==bypass,"camera flag readback failed")
    end
    if called and ok then
        if scanFailures>0 then log("scan recovered") end
        scanFailures=0
    else
        scanFailures=scanFailures+1
        if scanFailures==1 then notice("scan retry: "..tostring(called and reason or ok)) end
        -- Avoid flicker on short failures. Never retain stale geometry indefinitely.
        if scanFailures==5 or scanFailures%100==0 then
            local cleared,err=pcall(reveal.close)
            if not cleared then notice("cleanup failed: "..tostring(err)) end
        end
    end
end
local function modeLabel()
    if not enabled then return "PAUSED" end
    if not active then return "IDLE" end
    return active.native and "NATIVE" or "COMBAT"
end
local function toggle()
    notice("KEY "..config.ToggleKey.." received")
    ExecuteInGameThread(function()
        if perf.on then perf.boundary() end
        local before=modeLabel()
        guarded(function()
            if active or enabled then
                enabled = false
                leave("manual")
                notice("Paused")
            else
                enabled = true
                lastReason=nil
                notice("Automatic mode enabled")
                monitor()
            end
            showToggleStatus()
        end)
        notice("KEY "..config.ToggleKey.." "..before.." -> "..modeLabel().." enabled="..tostring(enabled))
        if not enabled then resetPlayer() end
    end)
end
if config.ToggleKey ~= "None" then
    local bound, why = pcall(function()
        RegisterKeyBind(assert(Key[config.ToggleKey], "unknown key"), toggle)
    end)
    if not bound then
        notice("Shortcut unavailable, starting enabled: " .. tostring(why))
        enabled = true
    end
end

if probeEnabled then
    local ok,err=pcall(function()
        RegisterKeyBind(Key.F10 or 0x79,function()
            ExecuteInGameThread(function() capture("UE4SS") end)
        end)
    end)
    notice(ok and "F10 registered + controller fallback" or "F10 controller only: "..tostring(err))
end
local watcher = assert(LoopInGameThreadWithDelay(50, function()
    if perf.on then perf.begin() end
    guarded(monitor)
    if perf.on then perf.finish(modeLabel()) end
end))
ModRef.OnUnload = function()
    resetPlayer()
    if perf.on then perf.boundary() end
    enabled = false
    clearPopup()
    pcall(CancelDelayedAction, watcher)
    local ok, why = pcall(leave, "unload")
    near.reset()
    reveal.retry(true)
    if not ok then notice("UNLOAD ERROR " .. tostring(why)) end
end
notice("0.7.4 Trace Reuse Diagnostic | " .. (enabled and "AUTO" or "PAUSED") .. " | key=" .. config.ToggleKey
    .. " | ScanFoliage=" .. tostring(config.ScanFoliage) .. " | ScanClimbers=" .. tostring(config.ScanClimbers)
    .. " | FloorCutaway=" .. tostring(config.FloorCutaway)
    .. " | DynamicNear=true" .. " | ComplexFallback=" .. tostring(config.ComplexFallback))


