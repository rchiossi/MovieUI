local ADDON, ns = ...

--[[ SwingTimer.lua : fades the game's built-in swing timer with the active/idle state.

Shown  = the swing timer bars at the alpha Blizzard gives them.
Hidden = faded to alpha 0 through ns:FadeTo, like action bars 1 and 2.

What the timer is, checked against the wow-ui-source "forever" branch (1.60.1 / game type camelot):
 * Blizzard_SwingTimer (AllowLoadGameType camelot, not load-on-demand) creates three bars:
   SwingTimerMainHandFrame, SwingTimerOffHandFrame and SwingTimerRangedFrame. Each one is an Edit
   Mode system (EditModeSwingTimerSystemTemplate) and a BottomManagedFrame, so it lives under
   BottomManagedFrameContainer (parent UIParent), or under UIParent once moved in Edit Mode. It is
   not inside PlayerFrame, so Hud.lua does not hide it, and it has no secure template.
 * Blizzard shows and hides each bar itself (SwingTimerMixin:UpdateShownState -> SetShown) from the
   "showSwingTimer" CVar, the equipped weapon and the Edit Mode "Visibility" setting (Always /
   In Combat / Hidden). We never call Show/Hide/SetShown/SetParent/SetPoint on it, so all of that
   keeps working: with "In Combat" it still only appears in combat.
 * Blizzard also owns the bars' own alpha: EditModeSwingTimerSystemMixin:UpdateSystemSettingOpacity
   sets the Edit Mode opacity, and ManagedFrameSystem sets 0/1 when the vehicle/override bar comes
   and goes (UpdateFrameAlphaState, AnimIn/AnimOutManagedFrames). Out-of-range dimming is done on
   the bars' children (Background, Border, StatusBar), not on the bar.

Technique: a hooksecurefunc on each bar's SetAlpha records the alpha Blizzard wants. The bar is
then shown at (Blizzard's alpha * our level), where our level goes 0..1. ns:FadeTo animates a
local proxy object that holds the level, so Blizzard's values are never lost, a vehicle still hides
the bar, and the opacity setting still applies. SetAlpha is allowed in combat and taints nothing.
While Edit Mode is open the bars are shown so they can be placed.

Master switch off (M:OnDisable): our level goes to 1 at once, so each bar shows exactly the alpha
Blizzard last set (the hook keeps recording it while switched off, so the value is current at the
next switch-on). Edit Mode is still tracked, nothing is applied.

Setting: ns.db.swingTimer (default true). false = this module does nothing at all (no hooks).
Read at login, so a change applies after /reload.
]]

local M = {}

ns.defaults.swingTimer = true

local FRAME_NAMES = { "SwingTimerMainHandFrame", "SwingTimerOffHandFrame", "SwingTimerRangedFrame" }

local frames = {}         -- swing timer bars we drive, in order
local tracked = {}        -- [frame] = true once hooked
local blizzardAlpha = {}  -- [frame] = the last alpha Blizzard set on it
local level = 1           -- our multiplier, 0 (idle) .. 1 (active)
local selfCall = false    -- true while we are the caller of SetAlpha (recursion guard for the hook)
local inEditMode = false
local initialized = false
local installed = false   -- events and the state callback are installed once

-- This client has secret values. A secret cannot be used in arithmetic, so treat it as unknown.
local function readable(v)
	if v ~= nil and issecretvalue and issecretvalue(v) then
		return nil
	end
	return v
end

local function ApplyFrame(frame)
	local base = blizzardAlpha[frame] or 1
	selfCall = true
	frame:SetAlpha(base * level)
	selfCall = false
end

local function ApplyAll()
	for i = 1, #frames do
		ApplyFrame(frames[i])
	end
end

-- What ns:FadeTo animates. It is our own table, so the fade driver never writes to Blizzard frames
-- directly and never overwrites the alpha Blizzard asked for.
local fader = {}

function fader:GetAlpha()
	return level
end

function fader:SetAlpha(alpha)
	level = tonumber(alpha) or 1
	ApplyAll()
end

-- Runs after every SetAlpha on a bar, including our own (those return through selfCall).
local function OnBarSetAlpha(frame, alpha)
	if selfCall then
		return
	end
	alpha = readable(alpha)
	if type(alpha) == "number" then
		blizzardAlpha[frame] = alpha
	end
	if level < 1 then
		-- Blizzard just set its own value; scale it down to where our fade is.
		ApplyFrame(frame)
	end
end

local function Attach()
	for _, name in ipairs(FRAME_NAMES) do
		local frame = _G[name]
		if type(frame) == "table" and not tracked[frame] and frame.SetAlpha and frame.GetAlpha then
			tracked[frame] = true
			frames[#frames + 1] = frame
			-- Read before we ever change it: this is Blizzard's value.
			blizzardAlpha[frame] = readable(frame:GetAlpha()) or 1
			hooksecurefunc(frame, "SetAlpha", OnBarSetAlpha)
			if initialized then
				ApplyFrame(frame)
			end
		end
	end
	return #frames > 0
end

local function Refresh(duration)
	if not ns:IsEnabled() then
		return
	end
	local show = ns:IsActive() or inEditMode
	ns:FadeTo(fader, show and 1 or 0, duration)
end

local function SetEditMode(on)
	on = on and true or false
	if inEditMode == on then
		return
	end
	inEditMode = on
	if initialized then
		Refresh(0)
	end
end

-- Called at login and on every switch-on. Events and the state callback are installed once;
-- Core fires the state callback after a switch-on, which fades to the current state.
function M:OnEnable()
	if not ns.db.swingTimer then
		return -- turned off: leave Blizzard's swing timer entirely alone
	end

	if installed then
		Attach() -- picks up bars that were not there before; a no-op otherwise
		return
	end
	installed = true

	if not Attach() then
		-- Not loaded yet (it normally loads before any addon). Pick it up when it does.
		ns:RegisterEvent("ADDON_LOADED", function(_, name)
			if name == "Blizzard_SwingTimer" then
				Attach()
			end
		end)
	end

	-- Edit Mode: show the bars so they can be placed.
	if EventRegistry and type(EventRegistry.RegisterCallback) == "function" then
		EventRegistry:RegisterCallback("EditMode.Enter", function() SetEditMode(true) end, M)
		EventRegistry:RegisterCallback("EditMode.Exit", function() SetEditMode(false) end, M)
	end
	if EditModeManagerFrame and type(EditModeManagerFrame.IsEditModeActive) == "function"
		and EditModeManagerFrame:IsEditModeActive() then
		inEditMode = true
	end

	-- Fires once right after all modules are enabled, then on every change.
	ns:RegisterStateCallback(function()
		if not initialized then
			initialized = true
			Refresh(0) -- first state: no fade
		else
			Refresh()
		end
	end)
end

-- Master switch off: Blizzard's own alpha on every bar, now (SetAlpha is allowed in combat).
function M:OnDisable()
	ns:FadeTo(fader, 1, 0) -- also stops a running fade; sets level 1 and re-applies every bar
end

ns:RegisterModule("SwingTimer", M)
