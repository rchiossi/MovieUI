local ADDON, ns = ...

--[[ Hud.lua : permanently hides the HUD elements Movie UI never shows.

Technique: reparent each frame to ns.hiddenParent. Do it out of combat. Re-assert when Blizzard
reparents the frame back.

Why this technique, checked against the wow-ui-source "forever" branch (1.60.1 / game type camelot):
 * Blizzard drives visibility in Lua on these frames. TargetFrame/FocusFrame call
   self:Show()/Hide() on PLAYER_TARGET_CHANGED/PLAYER_FOCUS_CHANGED (no unit watch).
   PetFrame/TotemFrame/class bars are shown by their own updates. A Hide() from us would be undone
   on the next target change. A frame whose parent is hidden can be "shown" as often as Blizzard
   likes and still never becomes visible or takes mouse input. So it leaves no invisible click
   target, and Blizzard keybinds (bags, character panel, spellbook) still work, because they call
   Toggle* functions, not these frames.
 * We never call Hide()/SetShown() on Edit Mode system frames. EditModeSystemMixin replaces those
   with Lua overrides that break frame snaps. Calling them from addon code would run Edit Mode logic
   tainted. We also never move, scale or re-anchor anything: the frames keep their Edit Mode
   anchors, so Edit Mode can still compute positions and save layouts.
 * Blizzard does reparent some of these frames itself. ManagedFrameContainerMixin:UpdateFrame does
   SetParent(container) for PetFrame/TotemFrame/class bars. EditModeSystemMixin:BreakFromFrameManager
   does SetParent(UIParent). MicroMenu goes to UIParent / the override bar / back to
   MicroMenuContainer. We hooksecurefunc each frame's SetParent and put it back on the next frame.
   We also re-check on PLAYER_ENTERING_WORLD, EDIT_MODE_LAYOUTS_UPDATED, vehicle exit and Edit Mode
   exit.
 * No UnregisterAllEvents (the oUF habit). On this client TargetFrame's OnEvent also drives the boss
   frames (INSTANCE_ENCOUNTER_ENGAGE_UNIT) and the target-select sounds. BuffFrame follows
   PlayerFrame.unit through vehicles. Silencing events would break things we must leave alone, and a
   reparented frame is already invisible.
 * Protected frames (PlayerFrame, TargetFrame, FocusFrame, PetFrame and anything anchored to them)
   are only reparented outside combat lockdown. If Blizzard reparents one in combat, we set its
   alpha to 0 through ns:FadeTo (always allowed) until PLAYER_REGEN_ENABLED, then reparent it and
   restore the alpha.

Master switch off (M:OnDisable): every frame we moved goes back under the parent it had when we took
it (Blizzard's last choice), with its strata and frame level, and any combat alpha stopgap is undone.
Protected frames wait for the end of combat. What Blizzard's code does with a restored frame (forever
branch, Blizzard_ManagedFrameSystem/Shared/ManagedFrameSystem.lua, Blizzard_EditMode/Shared):
 * Managed frames (PetFrame, TotemFrame, class bars: PlayerBottomManagedFrameTemplate) dropped out of
   their container when they went under the hidden parent (OnHide -> RemoveManagedFrame). Once they are
   visible again their OnShow runs ManagedFrameMixin:OnShow -> AddManagedFrame, which reparents them to
   the container (or keeps them where Edit Mode put them when not in default position) and lays it out.
   A frame Blizzard hid meanwhile stays hidden and is added the next time Blizzard shows it.
 * The other Edit Mode systems kept their anchors, and Edit Mode lays out by IsShown(), which a hidden
   parent does not change, so they come back in place without a layout refresh.
 * Limit: Edit Mode computes PetFrame's scale from its parent (UpdatePetFrameScale). If the layout was
   applied while PetFrame was under the hidden parent and the player frame size is not 100%, the pet
   frame keeps a slightly wrong scale until Edit Mode applies the layout again (opening and closing
   Edit Mode, or /reload). We do not call Edit Mode code ourselves.

Settings: ns.db.hide.<key> = true/false. Changes apply after /reload (`/movieui hud`).
]]

local M = {}

ns.defaults.hide = {
	player = true,      -- PlayerFrame + pet frame, totems, class resource bars
	target = true,      -- TargetFrame + target-of-target (+ the Forever combo points on its portrait)
	focus = true,       -- FocusFrame + focus target-of-target
	buffs = true,       -- BuffFrame
	debuffs = true,     -- DebuffFrame
	defensives = true,  -- ExternalDefensivesFrame (buff display for external defensives)
	microMenu = true,   -- MicroMenuContainer / MicroMenu
	bags = true,        -- BagsBar
	statusBars = true,  -- XP / reputation tracking bars
}

-- Display order for `/movieui hud`.
local KEYS = { "player", "target", "focus", "buffs", "debuffs", "defensives", "microMenu", "bags", "statusBars" }

-- Global frame names per setting. Every one is optional; missing globals are skipped silently.
local GROUPS = {
	player = {
		"PlayerFrame", "PetFrame", "TotemFrame",
		-- Class resource bars. Most are mainline-only and nil on this client, kept for safety.
		"RuneFrame", "PaladinPowerBarFrame", "WarlockPowerFrame", "MonkHarmonyBarFrame",
		"MonkStaggerBar", "MageArcaneChargesFrame", "RogueComboPointBarFrame",
		"DruidComboPointBarFrame", "EssencePlayerFrame", "InsanityBarFrame",
		"EvokerEbonMightBar", "DemonHunterSoulFragmentsBar", "DevourerFuryBar",
	},
	target = { "TargetFrame", "TargetFrameToT" },
	focus = { "FocusFrame", "FocusFrameToT" },
	buffs = { "BuffFrame" },
	debuffs = { "DebuffFrame" },
	defensives = { "ExternalDefensivesFrame" },
	microMenu = { "MicroMenuContainer", "MicroMenu" },
	bags = { "BagsBar" },
	statusBars = { "StatusTrackingBarManager", "MainStatusTrackingBarContainer", "SecondaryStatusTrackingBarContainer" },
}

-- Frames found only through fields of other frames. We only read these fields, never write them.
local function ExtraFrames(key, out)
	if key == "player" then
		local pf = _G.PlayerFrame
		if pf and pf.classPowerBar then out[#out + 1] = pf.classPowerBar end
	elseif key == "target" then
		local tf = _G.TargetFrame
		if tf and tf.totFrame then out[#out + 1] = tf.totFrame end
	elseif key == "focus" then
		local ff = _G.FocusFrame
		if ff and ff.totFrame then out[#out + 1] = ff.totFrame end
	end
end

local hiddenParent
local hooked = {}      -- [frame] = true once the SetParent hook is installed
local stopgap = {}     -- [frame] = alpha it had before we zeroed it in combat
local taken = {}       -- [frame] = { parent, strata, level } it had when we moved it to hiddenParent
local selfCall = false -- true while we are the caller of SetParent
local oocQueued = false
local castBarWarned = false
local installed = false -- events and hooks are installed once

local function IsEnabled(key)
	local db = ns.db and ns.db.hide
	local v = db and db[key]
	if v == nil then v = ns.defaults.hide[key] end
	return v and true or false
end

local function Defer(fn)
	if C_Timer and C_Timer.After then
		C_Timer.After(0, fn)
	else
		fn()
	end
end

local function IsProtectedFrame(frame)
	if not frame.IsProtected then return false end
	local ok, protected = pcall(frame.IsProtected, frame)
	return ok and protected and true or false
end

-- Does this frame need to be moved to the hidden parent right now?
local function NeedsReparent(frame)
	local parent = frame:GetParent()
	if parent == hiddenParent then return false end
	if frame == _G.MicroMenu then
		-- MicroMenu normally lives in MicroMenuContainer, which we hide. Blizzard moves it onto the
		-- override/vehicle bar and full-screen frames, and that is vehicle/override UI, so leave it
		-- there. It is only visible on its own when Blizzard drops it onto UIParent
		-- (MicroMenuBar_ClearFullScreenFrame).
		return parent == nil or parent == UIParent
	end
	return true
end

local Sync -- forward

-- The queued step reads the switch when it runs (Sync), so flipping twice in one fight never
-- applies a stale state.
local function QueueOutOfCombat()
	if oocQueued then return end
	oocQueued = true
	ns:RunOutOfCombat(function()
		oocQueued = false
		Sync()
	end)
end

local function Reparent(frame)
	if not ns:IsEnabled() then return end -- e.g. a deferred call that runs after a switch-off
	if not frame or not frame.GetParent or not NeedsReparent(frame) then return end

	if InCombatLockdown() and IsProtectedFrame(frame) then
		-- SetParent is blocked now. Hide it visually until combat ends (SetAlpha is always allowed).
		if stopgap[frame] == nil then
			stopgap[frame] = frame:GetAlpha() or 1
			ns:FadeTo(frame, 0, 0)
		end
		QueueOutOfCombat()
		return
	end

	-- What to put back when switched off: the parent Blizzard gave it last, and the strata and
	-- level, because SetParent may change those.
	local info = {
		parent = frame:GetParent(),
		strata = frame.GetFrameStrata and frame:GetFrameStrata() or nil,
		level = frame.GetFrameLevel and frame:GetFrameLevel() or nil,
	}

	selfCall = true
	local ok = pcall(frame.SetParent, frame, hiddenParent)
	selfCall = false

	if ok then
		taken[frame] = info
	end
	if ok and stopgap[frame] ~= nil then
		ns:FadeTo(frame, stopgap[frame], 0)
		stopgap[frame] = nil
	end
end

-- Undoes Reparent for one frame. Returns false if it has to wait for the end of combat.
local function Restore(frame)
	if stopgap[frame] ~= nil then
		-- Blizzard moved it out in combat and we only zeroed its alpha: give the alpha back now.
		ns:FadeTo(frame, stopgap[frame], 0)
		stopgap[frame] = nil
	end
	if frame:GetParent() ~= hiddenParent then
		taken[frame] = nil -- Blizzard already moved it elsewhere; nothing of ours left to undo
		return true
	end
	if InCombatLockdown() and IsProtectedFrame(frame) then
		return false
	end

	local info = taken[frame]
	-- A managed frame's OnShow (AddManagedFrame) runs inside this call and moves it into its
	-- container; selfCall keeps our SetParent hook out of it.
	selfCall = true
	local ok = pcall(frame.SetParent, frame, (info and info.parent) or UIParent)
	selfCall = false
	if ok and info then
		if info.strata and frame.SetFrameStrata and frame:GetFrameStrata() ~= info.strata then
			pcall(frame.SetFrameStrata, frame, info.strata)
		end
		if info.level and frame.SetFrameLevel and frame:GetFrameLevel() ~= info.level then
			pcall(frame.SetFrameLevel, frame, info.level)
		end
	end
	taken[frame] = nil
	return true
end

local function RestoreAll()
	local list = {}
	for frame in pairs(taken) do list[#list + 1] = frame end
	for frame in pairs(stopgap) do
		if not taken[frame] then list[#list + 1] = frame end
	end
	local waiting = false
	for i = 1, #list do
		if not Restore(list[i]) then waiting = true end
	end
	if waiting then
		QueueOutOfCombat()
	end
end

local function OnBlizzardSetParent(frame)
	if selfCall or not ns:IsEnabled() then return end
	if InCombatLockdown() and IsProtectedFrame(frame) then
		Reparent(frame) -- applies the alpha stopgap now and queues the real fix
	else
		-- Let the Blizzard function that reparented it finish first, then put it back.
		Defer(function() Reparent(frame) end)
	end
end

local function HookFrame(frame)
	if hooked[frame] or not frame.SetParent then return end
	hooked[frame] = true
	hooksecurefunc(frame, "SetParent", OnBlizzardSetParent)
end

local function CheckCastBar()
	-- If Edit Mode's "Lock to Player Frame" is on, PlayerCastingBarFrame is a child of PlayerFrame.
	-- It is then hidden with it. Users must unlock it themselves; we do not touch the cast bar.
	if castBarWarned or not IsEnabled("player") then return end
	local castBar, pf = _G.PlayerCastingBarFrame, _G.PlayerFrame
	if castBar and pf and castBar.GetParent and castBar:GetParent() == pf then
		castBarWarned = true
		ns:Print("Your cast bar is locked to the hidden player frame. To see it, open Edit Mode, select the Cast Bar, and turn off \"Lock to Player Frame\".")
	end
end

local function ReassertAll()
	if not hiddenParent or not ns:IsEnabled() then return end
	for _, key in ipairs(KEYS) do
		if IsEnabled(key) then
			local frames = {}
			for _, name in ipairs(GROUPS[key]) do
				local f = _G[name]
				if type(f) == "table" and f.GetParent then frames[#frames + 1] = f end
			end
			ExtraFrames(key, frames)
			for _, f in ipairs(frames) do
				HookFrame(f)
				Reparent(f)
			end
		end
	end
	CheckCastBar()
end

-- Applies whatever the switch says now: hide while on, restore while off.
Sync = function()
	if ns:IsEnabled() then
		ReassertAll()
	else
		RestoreAll()
	end
end

local function DeferredReassert()
	if not ns:IsEnabled() then return end
	Defer(ReassertAll) -- ReassertAll checks the switch again when it runs
end

local function SlashHud(...)
	local arg
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if type(v) == "string" then arg = v break end
	end
	arg = arg and arg:match("^%s*(%S+)") or nil

	if arg then
		for _, key in ipairs(KEYS) do
			if key:lower() == arg:lower() then
				ns.db.hide = ns.db.hide or {}
				ns.db.hide[key] = not IsEnabled(key)
				ns:Print(("HUD %s: %s. Type /reload to apply."):format(key, ns.db.hide[key] and "hidden" or "shown"))
				return
			end
		end
		ns:Print("Unknown HUD element: " .. arg)
	end

	local parts = {}
	for _, key in ipairs(KEYS) do
		parts[#parts + 1] = key .. "=" .. (IsEnabled(key) and "hidden" or "shown")
	end
	ns:Print("HUD: " .. table.concat(parts, ", "))
	ns:Print("Use /movieui hud <element> to switch one. Changes apply after /reload.")
end

-- Called at login and on every switch-on; events and hooks are installed once.
function M:OnEnable()
	if not hiddenParent then
		hiddenParent = ns.hiddenParent
		if not hiddenParent then
			hiddenParent = CreateFrame("Frame", nil, UIParent)
			hiddenParent:Hide()
		end
	end

	ReassertAll()

	if installed then return end
	installed = true

	ns:RegisterEvent("PLAYER_ENTERING_WORLD", DeferredReassert)
	ns:RegisterEvent("EDIT_MODE_LAYOUTS_UPDATED", DeferredReassert)
	ns:RegisterEvent("PLAYER_TALENT_UPDATE", DeferredReassert) -- class bars are set up again on talent change
	ns:RegisterEvent("UNIT_EXITED_VEHICLE", function(_, unit)
		if unit == "player" then DeferredReassert() end
	end)
	ns:RegisterEvent("ADDON_LOADED", function(_, name)
		if type(name) == "string" and name:find("^Blizzard_") then DeferredReassert() end
	end)

	local emm = _G.EditModeManagerFrame
	if emm and emm.HookScript then
		emm:HookScript("OnHide", DeferredReassert) -- leaving Edit Mode re-applies system anchors
	end
end

-- Master switch off: every frame back under its own parent. Non-protected frames (and all of them
-- out of combat) right away; protected ones at the end of combat through Sync.
function M:OnDisable()
	if not hiddenParent then return end
	RestoreAll()
end

ns:RegisterModule("Hud", M)
ns:RegisterSlash("hud", SlashHud, "list or switch the hidden HUD elements (applies after /reload)")
