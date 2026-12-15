local ADDON, ns = ...

--[[ DamageMeter.lua : shows the game's built-in damage meter only when active, never, or always.

Setting: ns.db.damageMeter = "active" (default), "hidden" or "shown" (ns:ShouldShow in Core.lua).
"shown" leaves the meter to the game, including its own Edit Mode "Visibility" setting.

What the meter is, checked against the wow-ui-source "forever" branch (1.60.1 / game type camelot):
 * Blizzard_DamageMeter (AllowLoadGameType standard, camelot; not load-on-demand) creates the global
   frame DamageMeter, an Edit Mode system under UIParent. Its up to three session windows
   (DamageMeterSessionWindow1..3) are its children. Nothing in it inherits a secure template.
 * Blizzard shows and hides DamageMeter itself (DamageMeterMixin:UpdateShownState -> SetShown) from the
   "damageMeterEnabled" CVar and the Edit Mode "Visibility" setting. It sets an alpha on the session
   windows (Edit Mode transparency), never on DamageMeter.

Technique: alpha on DamageMeter, faded with ns:FadeTo. Not reparenting it to a hidden frame, the way
Hud.lua does: a session window reads its data in OnShow (Refresh), and C_DamageMeter returns secret
values in combat. An OnShow caused by addon code runs tainted, so the meter would raise errors and stay
tainted. SetAlpha runs none of its scripts, so the meter keeps collecting and drawing as usual.

Mouse: at alpha 0 the windows would still take clicks and the mouse wheel and show tooltips. While
hidden, every frame inside DamageMeter gets its mouse input switched off, and what was on is recorded
and put back. Blizzard switches the mouse on again for rows it sets up (SetupEntry), so the frames are
swept again shortly after each damage meter event and whenever the meter is shown.

While Edit Mode is open the meter is shown so it can be placed. Master switch off (M:OnDisable): its own
alpha and mouse state come back at once; the meter is not protected, so this works in combat too.
]]

local M = {}
ns.DamageMeter = M

ns.defaults.damageMeter = ns.SHOW_ACTIVE

local SWEEP_DELAY = 0.2 -- seconds after a meter event, so the rows it sets up exist

local meter               -- the DamageMeter frame, nil until found
local baseAlpha = 1       -- its own alpha, read before we change it
local mouseOff = false    -- true while we keep the mouse input off
local mouseWas = {}       -- [frame] = { [setter name] = true } for what we switched off
local sweepQueued = false
local inEditMode = false
local initialized = false -- the first state has been applied
local installed = false   -- events, hooks and the state callback are installed once

-- Getter -> setter for each kind of mouse input.
local MOUSE = {
	IsMouseClickEnabled = "SetMouseClickEnabled",
	IsMouseMotionEnabled = "SetMouseMotionEnabled",
	IsMouseWheelEnabled = "EnableMouseWheel",
}

-- This client has secret values. A secret cannot be tested, so treat it as unknown.
local function readable(v)
	if v ~= nil and issecretvalue and issecretvalue(v) then
		return nil
	end
	return v
end

-------------------------------------------------------------------------------
-- Mouse
-------------------------------------------------------------------------------
-- Nothing in the meter is protected today; if that changes, leave such a frame alone in combat.
local function CanChangeMouse(frame)
	return not (InCombatLockdown() and frame.IsProtected and readable(frame:IsProtected()) ~= false)
end

local function SweepFrame(frame)
	if CanChangeMouse(frame) then
		for getter, setter in pairs(MOUSE) do
			if frame[getter] and frame[setter] and readable(frame[getter](frame)) then
				local was = mouseWas[frame]
				if not was then
					was = {}
					mouseWas[frame] = was
				end
				was[setter] = true
				frame[setter](frame, false)
			end
		end
	end
	if frame.GetChildren then
		for _, child in ipairs({ frame:GetChildren() }) do
			SweepFrame(child)
		end
	end
end

local function SetMouseOff(off)
	mouseOff = off
	if off then
		SweepFrame(meter)
		return
	end
	for frame, was in pairs(mouseWas) do
		if CanChangeMouse(frame) then
			for setter in pairs(was) do
				frame[setter](frame, true)
			end
			mouseWas[frame] = nil -- clearing an existing key during pairs is allowed
		end
	end
end

-- Blizzard may have set up new rows: switch their mouse input off too. Reads the state when it runs.
local function QueueSweep()
	if not mouseOff or sweepQueued or not (C_Timer and C_Timer.After) then
		return
	end
	sweepQueued = true
	C_Timer.After(SWEEP_DELAY, function()
		sweepQueued = false
		if mouseOff then
			SweepFrame(meter)
		end
	end)
end

-------------------------------------------------------------------------------
-- Visibility
-------------------------------------------------------------------------------
local function Refresh(duration)
	if not meter or not initialized or not ns:IsEnabled() then
		return
	end
	local show = inEditMode or ns:ShouldShow(ns.db.damageMeter)
	SetMouseOff(not show)
	ns:FadeTo(meter, show and baseAlpha or 0, duration)
end

local function SetEditMode(on)
	if inEditMode ~= on then
		inEditMode = on
		Refresh(0)
	end
end

function M:GetMode()
	return ns.db.damageMeter
end

function M:SetMode(mode)
	ns.db.damageMeter = mode
	Refresh() -- does nothing while switched off; the next switch-on applies it
end

-- Called at login and on every switch-on. Core fires the state callback afterwards, which applies the
-- current state.
function M:OnEnable()
	if installed then
		return
	end
	local frame = _G.DamageMeter
	if type(frame) ~= "table" or not frame.SetAlpha or not frame.GetAlpha then
		return -- not on this client
	end
	installed = true
	meter = frame
	baseAlpha = readable(frame:GetAlpha()) or 1

	ns:RegisterEvent("DAMAGE_METER_COMBAT_SESSION_UPDATED", QueueSweep)
	ns:RegisterEvent("DAMAGE_METER_CURRENT_SESSION_UPDATED", QueueSweep)
	ns:RegisterEvent("DAMAGE_METER_RESET", QueueSweep)
	if frame.HookScript then
		frame:HookScript("OnShow", QueueSweep)
	end

	if EventRegistry and type(EventRegistry.RegisterCallback) == "function" then
		EventRegistry:RegisterCallback("EditMode.Enter", function() SetEditMode(true) end, M)
		EventRegistry:RegisterCallback("EditMode.Exit", function() SetEditMode(false) end, M)
	end
	if EditModeManagerFrame and type(EditModeManagerFrame.IsEditModeActive) == "function"
		and EditModeManagerFrame:IsEditModeActive() then
		inEditMode = true
	end

	ns:RegisterStateCallback(function()
		local first = not initialized
		initialized = true
		Refresh(first and 0 or nil) -- first state: no fade
	end)
end

function M:OnDisable()
	if not meter then
		return
	end
	SetMouseOff(false)
	ns:FadeTo(meter, baseAlpha, 0) -- also stops a running fade
end

ns:RegisterModule("DamageMeter", M)
