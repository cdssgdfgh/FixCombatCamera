-- FixCombatCamera 0.7.3 Beta, UE4SS 4.0.0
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

local function valid(obj)
    return obj and obj:IsValid()
end

-- A local player can survive map travel. Resolve its current controller
-- every tick and never trust a reference belonging to a previous world.
local player,worldId,backoff=nil,nil,0
local knownBase,knownCombat
local function resetPlayer()
    knownBase,knownCombat=nil,nil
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
                return pc
            end
        end
        player=nil
    end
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
local function showToggleStatus()
    clearPopup()
    local ok,err=pcall(function()
        local pc=controller()
        if not valid(pc) or not pc:IsLocalPlayerController() then return end
        local viewport=FindFirstOf("GameViewportSubsystem")
        local class=StaticFindObject("/Script/UMG.TextBlock")
        assert(valid(viewport) and valid(class),"UMG unavailable")
        local widget=StaticConstructObject(class,pc)
        assert(valid(widget),"TextBlock unavailable")
        widget:SetText(FText(enabled and "FixCombatCamera Enabled" or "FixCombatCamera Disabled"))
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

-- Only the two-entry stack recorded in the ground combat test is supported.
local function candidate()
    local pc = controller()
    local pawn = valid(pc) and pc.Pawn
    if not valid(pawn) or not pawn:IsA("/Script/Dawnwalker.DawnwalkerPlayerCharacter") then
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
    -- Cache only the verified UClass identities during continuous combat.
    -- Stack entries and live movement/gravity/state checks still run every tick.
    local baseId,combatId=base:GetClass():GetAddress(),mode:GetClass():GetAddress()
    if not active or baseId~=knownBase or combatId~=knownCombat then
        local bn,cn=className(base),className(mode)
        if bn~=baseName or cn~=combatName or not mode:IsA("/Script/DogwoodCombat.CombatCameraMode") then
            return nil,"different camera mode "..bn.."/"..cn
        end
        knownBase,knownCombat=baseId,combatId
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
        if not upright then return nil,"nonvertical" end
    return mode, pc, pawn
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

local function monitor()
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
    local mode, pc, pawn = candidate()
    if not mode then
        if active then
            leave(pc)
        end
        return
    end
    if active and (active.address ~= mode:GetAddress() or active.pcId~=pc:GetAddress()
        or active.pawnId~=pawn:GetAddress() or active.world~=worldId) then leave("new instance") end
    if not active then
        local original = mode.bDisablePenetrationPrevention
        if original ~= false then
            return
        end
        active = {mode=mode, address=mode:GetAddress(), original=original, pc=pc, pawn=pawn,
            pcId=pc:GetAddress(),pawnId=pawn:GetAddress(),world=worldId}
    end
    local called,ok,reason=pcall(scan,pc,pawn)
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
local function toggle()
    ExecuteInGameThread(function()
        guarded(function()
            if active or enabled then
                enabled = false
                leave("manual")
            else
                enabled = true
                monitor()
            end
            showToggleStatus()
        end)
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

local watcher = assert(LoopInGameThreadWithDelay(50, function()
    guarded(monitor)
end))
ModRef.OnUnload = function()
    resetPlayer()
    enabled = false
    clearPopup()
    pcall(CancelDelayedAction, watcher)
    local ok, why = pcall(leave, "unload")
    near.reset()
    reveal.retry(true)
    if not ok then notice("UNLOAD ERROR " .. tostring(why)) end
end


