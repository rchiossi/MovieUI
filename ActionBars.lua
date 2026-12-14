local ADDON, ns = ...

-- Owns every action bar frame.
--  * Bars 1 (MainActionBar) and 2 (MultiBarBottomLeft): alpha 0 while idle, fade
--    to 1 while active, minimal "icons only" skin, no mouse while invisible.
--  * Every other action bar (bars 3-8, and optionally stance and pet bar) is
--    hidden for good by reparenting it to ns.hiddenParent.
--  * Override/vehicle bar, possess bar, extra action button and zone ability
--    are left alone.
--
-- Element names below come from the Blizzard_ActionBar source of the "forever"
-- branch of Gethe/wow-ui-source (Mainline templates + Camelot overrides).
-- Everything is nil-checked: a missing frame or region is a silent no-op.

local M = {}

ns.defaults.showCount = false
ns.defaults.hideStanceBar = true
ns.defaults.hidePetBar = true

local VISIBLE_BARS = {
	{ bar = "MainActionBar", buttonPrefix = "ActionButton" },
	{ bar = "MultiBarBottomLeft", buttonPrefix = "MultiBarBottomLeftButton" },
}
local NUM_BUTTONS = 12

local ALWAYS_HIDDEN_BARS = {
	"MultiBarBottomRight", "MultiBarRight", "MultiBarLeft",
	"MultiBar5", "MultiBar6", "MultiBar7",
	"MultiCastActionBarFrame", -- shaman totem bar (loaded on camelot, Edit Mode "Totem Action Bar")
}

local bars = {}          -- visible-set bar frames that exist, in order
local buttons = {}       -- their action buttons
local ourButton = {}     -- [button] = true
local mouseDefault = {}  -- [frame] = mouse state to restore when shown
local hiddenBars = {}    -- [frame] = true, frames kept under ns.hiddenParent
local hookedParent = {}  -- [frame] = true, SetParent already hooked
local forceShow = {}     -- [reason] = true (edit mode, dragging, quick keybind)
local initialized = false

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------
local function HideRegion(region)
	if region and region.SetAlpha then
		region:SetAlpha(0)
	end
end

local function TryHook(object, method, hook)
	if object and type(object[method]) == "function" then
		hooksecurefunc(object, method, hook)
		return true
	end
	return false
end

local function ShouldShow()
	return ns:IsActive() or next(forceShow) ~= nil
end

-------------------------------------------------------------------------------
-- Minimal skin
-------------------------------------------------------------------------------
local function SkinCount(button)
	local count = button.Count or _G[(button:GetName() or "") .. "Count"]
	if count and count.SetAlpha then
		count:SetAlpha((ns.db and ns.db.showCount) and 1 or 0)
	end
end

local function HideHotKey(button)
	HideRegion(button.HotKey or _G[(button:GetName() or "") .. "HotKey"])
end

local function SkinButton(button)
	local name = button:GetName() or ""
	-- Icon frame / border art. Kept: icon, cooldowns, proc glow (SpellActivationAlert),
	-- pushed/highlight/checked feedback, flyout arrow.
	HideRegion(button.NormalTexture or _G[name .. "NormalTexture"])
	if button.GetNormalTexture then
		HideRegion(button:GetNormalTexture())
	end
	HideRegion(button.SlotArt)
	HideRegion(button.SlotBackground)          -- empty slot background
	HideRegion(_G[name .. "FloatingBG"])       -- older template name, if any
	HideRegion(button.Border or _G[name .. "Border"]) -- equipped item border
	HideRegion(button.Name or _G[name .. "Name"])     -- macro name
	HideHotKey(button)
	SkinCount(button)
end

local function SkinDividers(bar)
	for _, key in ipairs({ "HorizontalDividersPool", "VerticalDividersPool" }) do
		local pool = bar[key]
		if pool and type(pool.EnumerateActive) == "function" then
			-- Pools enumerate as (object, true); accept (index, object) too.
			for a, b in pool:EnumerateActive() do
				local divider = (type(a) == "table" and a) or (type(b) == "table" and b) or nil
				HideRegion(divider)
			end
		end
	end
end

local function SkinBar(bar)
	HideRegion(bar.BorderArt)            -- main bar frame art
	HideRegion(bar.EndCaps)              -- gryphons / wyverns (frame holding both caps)
	if bar.EndCaps then
		HideRegion(bar.EndCaps.LeftEndCap)
		HideRegion(bar.EndCaps.RightEndCap)
	end
	HideRegion(bar.ActionBarPageNumber)  -- page number and up/down arrows
	SkinDividers(bar)
end

local function SetupSkin()
	for _, button in ipairs(buttons) do
		SkinButton(button)
		-- Blizzard re-shows / re-atlases some of these on updates; regions are
		-- hidden with alpha so Show() does not bring them back, and these hooks
		-- re-apply the alpha after anything that may reset them.
		TryHook(button, "UpdateButtonArt", SkinButton)
		TryHook(button, "UpdateHotkeys", HideHotKey)
		TryHook(button, "Update", SkinButton)
		TryHook(button, "UpdateCount", SkinCount)
	end
	if type(ActionButton_UpdateRangeIndicator) == "function" then
		hooksecurefunc("ActionButton_UpdateRangeIndicator", function(button)
			if ourButton[button] then
				HideHotKey(button)
			end
		end)
	end
	for _, bar in ipairs(bars) do
		SkinBar(bar)
		TryHook(bar, "UpdateDividers", SkinDividers)
		TryHook(bar, "UpdateEndCaps", SkinBar)
		TryHook(bar, "UpdateSystemSettingHideBarArt", SkinBar)
		TryHook(bar, "UpdateSystemSettingHideBarScrolling", SkinBar)
	end
end

-------------------------------------------------------------------------------
-- Mouse handling (protected: only ever out of combat)
-------------------------------------------------------------------------------
-- Reads the wanted state when it runs, so a call queued during combat applies
-- the state that is current when combat ends, not a stale one.
local function ApplyMouse()
	local show = ShouldShow()
	for frame, default in pairs(mouseDefault) do
		local want = show and default or false
		if not frame.IsMouseEnabled or frame:IsMouseEnabled() ~= want then
			frame:EnableMouse(want)
		end
	end
end

local function DisablePageArrows()
	local main = MainActionBar
	local page = main and main.ActionBarPageNumber
	if not page then
		return
	end
	for _, key in ipairs({ "UpButton", "DownButton" }) do
		local arrow = page[key]
		if arrow and arrow.EnableMouse then
			arrow:EnableMouse(false)
		end
	end
end

-------------------------------------------------------------------------------
-- Visibility of bars 1 and 2
-------------------------------------------------------------------------------
local function Refresh(duration)
	local show = ShouldShow()
	for _, bar in ipairs(bars) do
		ns:FadeTo(bar, show and 1 or 0, duration)
	end
	-- Showing: mouse on now. On PLAYER_REGEN_DISABLED this runs synchronously
	-- before lockdown begins; if lockdown already started it is queued.
	-- Hiding: mouse off (also only out of combat).
	ns:RunOutOfCombat(ApplyMouse)
end

local function SetForce(reason, on)
	on = on and true or nil
	if forceShow[reason] == on then
		return
	end
	forceShow[reason] = on
	if initialized then
		Refresh()
	end
end

-------------------------------------------------------------------------------
-- Hiding the other bars
-- Technique: reparent to ns.hiddenParent, out of combat.
-- Why not Hide() or a "hide" visibility state driver: these are Edit Mode
-- action bars whose Show/Hide/SetShown are overridden by Edit Mode and driven
-- by settings, combat events and the managed frame containers, so Blizzard
-- shows them again on its own; and Hide() on an Edit Mode layout frame also
-- breaks the anchors of frames snapped to it. Under a hidden parent the bar
-- keeps its own shown state, position and Edit Mode data, whatever Blizzard
-- does to it stays invisible, its OnShow never fires (so the managed frame
-- container never re-adopts it), and its key bindings keep working.
-------------------------------------------------------------------------------
local function ReparentHiddenBars()
	for frame in pairs(hiddenBars) do
		if frame:GetParent() ~= ns.hiddenParent then
			frame:SetParent(ns.hiddenParent)
		end
	end
end

local function OnHiddenBarReparented(frame, parent)
	if parent ~= ns.hiddenParent and hiddenBars[frame] then
		ns:RunOutOfCombat(ReparentHiddenBars)
	end
end

local function AddHiddenBar(name)
	local frame = _G[name]
	if not frame or not frame.SetParent or not frame.GetParent then
		return
	end
	hiddenBars[frame] = true
	if not hookedParent[frame] then
		hookedParent[frame] = true
		-- Safety net if Blizzard ever moves it back to UIParent or a container.
		hooksecurefunc(frame, "SetParent", OnHiddenBarReparented)
	end
end

-------------------------------------------------------------------------------
-- Enable
-------------------------------------------------------------------------------
local function CollectBars()
	for _, info in ipairs(VISIBLE_BARS) do
		local bar = _G[info.bar]
		if bar and bar.SetAlpha then
			bars[#bars + 1] = bar
			if bar.EnableMouse and bar.IsMouseEnabled then
				-- MainActionBar is mouse-enabled in its template; restore whatever it had.
				mouseDefault[bar] = bar:IsMouseEnabled() and true or false
			end
			for i = 1, NUM_BUTTONS do
				local button = _G[info.buttonPrefix .. i]
				if not button and type(bar.actionButtons) == "table" then
					button = bar.actionButtons[i]
				end
				if button and not ourButton[button] then
					ourButton[button] = true
					buttons[#buttons + 1] = button
					if button.EnableMouse then
						mouseDefault[button] = true
					end
				end
			end
		end
	end
end

local function WatchForceShowReasons()
	-- Dragging a spell/item/macro: show the bars so it can be dropped on them.
	ns:RegisterEvent("ACTIONBAR_SHOWGRID", function() SetForce("grid", true) end)
	ns:RegisterEvent("ACTIONBAR_HIDEGRID", function() SetForce("grid", false) end)

	-- Edit Mode: show the bars so they can be placed.
	if EventRegistry and type(EventRegistry.RegisterCallback) == "function" then
		EventRegistry:RegisterCallback("EditMode.Enter", function() SetForce("editmode", true) end, M)
		EventRegistry:RegisterCallback("EditMode.Exit", function()
			SetForce("editmode", false)
			ns:RunOutOfCombat(ReparentHiddenBars)
		end, M)
	end
	if EditModeManagerFrame and type(EditModeManagerFrame.IsEditModeActive) == "function"
		and EditModeManagerFrame:IsEditModeActive() then
		forceShow.editmode = true
	end

	-- Quick keybind mode: show the bars so their buttons can be bound.
	local quick = QuickKeybindFrame
	if quick and quick.HookScript then
		quick:HookScript("OnShow", function() SetForce("keybind", true) end)
		quick:HookScript("OnHide", function() SetForce("keybind", false) end)
		if quick:IsShown() then
			forceShow.keybind = true
		end
	end
end

function M:OnEnable()
	CollectBars()
	SetupSkin()

	for _, name in ipairs(ALWAYS_HIDDEN_BARS) do
		AddHiddenBar(name)
	end
	if ns.db.hideStanceBar then
		AddHiddenBar("StanceBar")
	end
	if ns.db.hidePetBar then
		AddHiddenBar("PetActionBar")
	end

	ns:RunOutOfCombat(ReparentHiddenBars)
	ns:RunOutOfCombat(DisablePageArrows)
	ns:RegisterEvent("PLAYER_ENTERING_WORLD", function()
		ns:RunOutOfCombat(ReparentHiddenBars)
		for _, button in ipairs(buttons) do
			SkinButton(button)
		end
		for _, bar in ipairs(bars) do
			SkinBar(bar)
		end
	end)

	WatchForceShowReasons()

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

ns:RegisterSlash("count", function()
	ns.db.showCount = not ns.db.showCount
	for _, button in ipairs(buttons) do
		SkinCount(button)
	end
	ns:Print("stack/charge counts " .. (ns.db.showCount and "shown" or "hidden"))
end, "toggle stack/charge count text on action bars 1 and 2")

ns:RegisterModule("ActionBars", M)
