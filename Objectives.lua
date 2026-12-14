local ADDON, ns = ...

--[[ Objectives.lua : keybind / slash toggle for the objective tracker.

Shown  = ObjectiveTrackerFrame at alpha 1.
Hidden = faded to alpha 0 through ns:FadeTo, and click-through where that is safe.

Why alpha and not Hide/SetParent (checked against the wow-ui-source "forever" branch, 1.60.1):
 * ObjectiveTrackerFrame is a RightManagedFrame and an Edit Mode system. Its OnShow/OnHide run
   ManagedFrameMixin (Add/RemoveManagedFrame on RightManagedFrameContainer). That container also
   lays out the boss frames. Its own Update() calls self:Show()/Hide() whenever it gains or loses
   content. If we hid it, Blizzard would show it again, and our Hide/SetParent would run the
   container code tainted. The quest item buttons call UseQuestLogSpecialItem from a plain OnClick
   (no secure template), so they only work while that path stays untainted. SetAlpha is C-side,
   allowed in combat, and taints nothing.
 * Blizzard writes the tracker's alpha itself. ManagedFrameContainerMixin:AnimInManagedFrames and
   UpdateFrameAlphaState call SetAlpha(1). A hooksecurefunc on the tracker's SetAlpha puts it back to
   0 while the user has it toggled off.

Click-through (hidden state only):
 * Out of combat, we turn off mouse input on the tracker's NON-protected descendants and remember
   their exact click/motion/wheel state. We restore that state before the tracker is shown again.
   Protected frames are never touched, so neither applying nor undoing can raise "action blocked",
   in or out of combat. EnableMouse is a C-side widget call, so no Blizzard Lua state is tainted.
 * The tracker acquires block frames from pools at any time. While hidden, a 1 s ticker re-scans
   (only out of combat) and catches new blocks. Edit Mode's Selection frame is skipped.
 * Limit: a block that Blizzard turns mouse-off while the tracker is hidden gets its old (mouse-on)
   state back when shown (bonus-objective blocks do this). That only affects tooltips on hover. If
   the user hides the tracker in combat, click-through starts at PLAYER_REGEN_ENABLED. Until then
   it is alpha only.
 * While Edit Mode is open, the tracker is shown so it can be placed.

Master switch off (M:OnDisable): the tracker is shown and clickable (same path as toggling it on:
mouse state restored, ticker stopped, alpha 1), and every hook is inert. The saved toggle is not
changed, so switching on applies it again.
]]

local M = {}

ns.defaults.objectivesShown = false

local tracker            -- ObjectiveTrackerFrame once available
local hookedTracker = false
local inEditMode = false
local fadeToken = 0
local fadingOut = false  -- our own fade-out is running; its SetAlpha steps must not be "corrected"
local mouseState = {}    -- [frame] = { click, motion, wheel } as it was before we disabled it
local ticker
local installed = false  -- events and hooks are installed once

-- Switched off, the tracker is never hidden, so every hook and queued step that checks this
-- does nothing.
local function WantHidden()
	return ns:IsEnabled() and not (ns.db and ns.db.objectivesShown) and not inEditMode
end

local function IsProtectedFrame(f)
	if not f.IsProtected then return true end -- unknown: treat as protected, never touch
	local ok, protected = pcall(f.IsProtected, f)
	return (not ok) or (protected and true or false)
end

---------------------------------------------------------------------------
-- Click-through
---------------------------------------------------------------------------

local function ReadMouse(f)
	local click, motion
	if f.IsMouseClickEnabled and f.IsMouseMotionEnabled then
		click, motion = f:IsMouseClickEnabled(), f:IsMouseMotionEnabled()
	elseif f.IsMouseEnabled then
		click = f:IsMouseEnabled()
		motion = click
	end
	local wheel = f.IsMouseWheelEnabled and f:IsMouseWheelEnabled() or false
	return click and true or false, motion and true or false, wheel and true or false
end

local function DisableMouse(f)
	if mouseState[f] or IsProtectedFrame(f) then return end
	local click, motion, wheel = ReadMouse(f)
	if not (click or motion or wheel) then return end
	mouseState[f] = { click, motion, wheel }
	if click or motion then f:EnableMouse(false) end
	if wheel and f.EnableMouseWheel then f:EnableMouseWheel(false) end
end

local function Walk(f, skip)
	if f == skip then return end
	DisableMouse(f)
	local children = { f:GetChildren() }
	for i = 1, #children do
		local c = children[i]
		-- Hidden subtrees take no input. The ticker catches them once Blizzard shows them.
		if c and c.IsShown and c:IsShown() then
			Walk(c, skip)
		end
	end
end

local function ApplyClickThrough()
	if not tracker or not WantHidden() or InCombatLockdown() then return end
	if not tracker:IsShown() then return end
	Walk(tracker, tracker.Selection) -- reading a field only; Selection is Edit Mode's handle
end

local function RestoreMouse()
	for f, s in pairs(mouseState) do
		if not IsProtectedFrame(f) then
			if f.SetMouseClickEnabled and f.SetMouseMotionEnabled then
				f:SetMouseClickEnabled(s[1])
				f:SetMouseMotionEnabled(s[2])
			else
				f:EnableMouse(s[1] or s[2])
			end
			if s[3] and f.EnableMouseWheel then f:EnableMouseWheel(true) end
		end
		-- A frame that became protected later is dropped. We never write to protected frames.
		mouseState[f] = nil
	end
end

local function StopTicker()
	if ticker then
		ticker:Cancel()
		ticker = nil
	end
end

local function StartTicker()
	if ticker or not (C_Timer and C_Timer.NewTicker) then return end
	ticker = C_Timer.NewTicker(1, ApplyClickThrough)
end

---------------------------------------------------------------------------
-- Alpha
---------------------------------------------------------------------------

local function OnTrackerSetAlpha(self, alpha)
	if fadingOut or not WantHidden() then return end
	alpha = alpha or self:GetAlpha()
	if alpha and alpha > 0.001 then
		-- Blizzard (managed-frame animation / alpha state) brought it back while toggled off.
		ns:FadeTo(self, 0, 0)
	end
end

local function Apply(instant)
	if not tracker then return end
	local duration = instant and 0 or nil
	fadeToken = fadeToken + 1
	local token = fadeToken

	if WantHidden() then
		fadingOut = true
		ns:FadeTo(tracker, 0, duration, function()
			if token ~= fadeToken then return end
			fadingOut = false
			if WantHidden() and tracker:GetAlpha() > 0.001 then
				ns:FadeTo(tracker, 0, 0)
			end
		end)
		if instant then
			fadingOut = false
		elseif C_Timer and C_Timer.After then
			-- Safety net in case a fade is replaced without its onFinished being called.
			local wait = ((ns.db and tonumber(ns.db.fadeDuration)) or 0.5) + 1
			C_Timer.After(wait, function()
				if token == fadeToken and fadingOut then
					fadingOut = false
					if WantHidden() and tracker:GetAlpha() > 0.001 then ns:FadeTo(tracker, 0, 0) end
				end
			end)
		end
		-- Click-through only out of combat. In combat it is queued until combat ends.
		if InCombatLockdown() then
			ns:RunOutOfCombat(function()
				if WantHidden() then ApplyClickThrough() end
			end)
		else
			ApplyClickThrough()
		end
		StartTicker()
	else
		fadingOut = false
		StopTicker()
		RestoreMouse() -- undo click-through before it becomes visible
		ns:FadeTo(tracker, 1, duration)
	end
end

local function Attach()
	if tracker then return true end
	local t = _G.ObjectiveTrackerFrame
	if type(t) ~= "table" or not t.SetAlpha then return false end
	tracker = t
	if not hookedTracker then
		hookedTracker = true
		hooksecurefunc(tracker, "SetAlpha", OnTrackerSetAlpha)
		if tracker.HookScript then
			tracker:HookScript("OnShow", function()
				if WantHidden() then
					if tracker:GetAlpha() > 0.001 and not fadingOut then ns:FadeTo(tracker, 0, 0) end
					ApplyClickThrough()
				end
			end)
		end
	end
	if ns:IsEnabled() then
		Apply(true) -- while switched off the tracker keeps Blizzard's state; the switch-on applies ours
	end
	return true
end

---------------------------------------------------------------------------
-- Public toggle
---------------------------------------------------------------------------

local function SetShown(shown)
	if not ns.db then return end
	ns.db.objectivesShown = shown and true or false
	if not Attach() then return end -- tracker not loaded yet; state is applied when it is
	Apply(false)
end

local function NoticeSwitchedOff()
	ns:Print("is switched off, so Toggle Objectives does nothing (the tracker is always shown). /mui on switches Movie UI back on.")
end

function MovieUI_ToggleObjectives()
	if not ns.db then return end
	if not ns:IsEnabled() then
		NoticeSwitchedOff() -- the saved toggle is left alone
		return
	end
	SetShown(not ns.db.objectivesShown)
end

local function SlashObjectives(...)
	if not ns:IsEnabled() then
		NoticeSwitchedOff()
		return
	end
	local arg
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if type(v) == "string" then arg = v break end
	end
	arg = arg and arg:match("^%s*(%S+)") or ""
	arg = arg:lower()
	if arg == "show" or arg == "on" then
		SetShown(true)
	elseif arg == "hide" or arg == "off" then
		SetShown(false)
	else
		MovieUI_ToggleObjectives()
	end
	ns:Print("Objective tracker " .. ((ns.db and ns.db.objectivesShown) and "shown." or "hidden."))
end

-- Called at login and on every switch-on. Events and hooks are installed once.
function M:OnEnable()
	if installed then
		-- Switched back on: apply the saved toggle (Attach applies it if the tracker loaded since).
		if tracker then
			Apply(true)
		else
			Attach()
		end
		return
	end
	installed = true

	if not Attach() then
		ns:RegisterEvent("ADDON_LOADED", function(_, name)
			if not tracker and (name == "Blizzard_ObjectiveTracker" or _G.ObjectiveTrackerFrame) then
				Attach()
			end
		end)
	end

	-- Edit Mode: show the tracker while editing so it can be placed, then return to the user's state.
	-- Tracked while switched off too, but nothing is applied then.
	local emm = _G.EditModeManagerFrame
	if emm and emm.HookScript then
		emm:HookScript("OnShow", function()
			inEditMode = true
			if ns:IsEnabled() then Apply(true) end
		end)
		emm:HookScript("OnHide", function()
			inEditMode = false
			if ns:IsEnabled() then Apply(true) end
		end)
	end

	-- Loading screens and zone changes rebuild the tracker. Re-assert alpha and click-through.
	ns:RegisterEvent("PLAYER_ENTERING_WORLD", function()
		if tracker and WantHidden() then
			if tracker:GetAlpha() > 0.001 and not fadingOut then ns:FadeTo(tracker, 0, 0) end
			ApplyClickThrough()
		end
	end)
end

-- Master switch off: WantHidden() is false now, so Apply takes the "shown" path: ticker stopped,
-- click-through undone (non-protected frames only, so this is safe in combat), alpha 1.
function M:OnDisable()
	if tracker then
		Apply(true)
	end
end

ns:RegisterModule("Objectives", M)
ns:RegisterSlash("objectives", SlashObjectives, "toggle the objective tracker (or: show / hide)")
