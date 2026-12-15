local ADDON, ns = ...

-- Owns every action bar frame.
--  * Bars 1 (MainActionBar) and 2 (MultiBarBottomLeft): alpha 0 while idle, fade
--    to 1 while active, minimal "icons only" skin, no mouse while invisible.
--    ns.db.actionBars ("active", "hidden" or "shown", see ns:ShouldShow) can keep
--    them hidden or shown instead. Edit Mode, dragging a spell and quick keybind
--    mode show them whatever the setting.
--  * The pet bar (PetActionBar) is treated like bars 1 and 2 (same skin, same fade)
--    while ns.db.showPetBar is on. Blizzard still shows and hides it with the pet.
--    Off, it is hidden for good like the bars below. Switching the option moves it
--    between the two at once, out of combat (M:SetPetBarShown).
--  * Every other action bar (bars 3-8, and optionally the stance bar) is
--    hidden for good by reparenting it to ns.hiddenParent.
--  * Override/vehicle bar, possess bar, extra action button and zone ability
--    are left alone.
--  * Where bars 1, 2 and the pet bar sit on screen, and the background behind
--    them, is BarPlacement.lua. Its background frames fade with the bars
--    (M:AddFollower), and it hears when the pet bar is hidden or given back.
--  * Switched off (master switch, M:OnDisable): bars 1, 2 and pet back at alpha 1 with
--    their mouse state, the skin undone, every other bar back under the parent
--    Blizzard gave it. Undoing the skin only needs the alpha back: Blizzard_ActionBar
--    never calls SetAlpha on the regions we skin (it shows/hides them with
--    Show/Hide/SetShown and changes atlases), so their shown state is still
--    Blizzard's own and no Blizzard update call is needed.
--
-- Element names below come from the Blizzard_ActionBar source of the "forever"
-- branch of Gethe/wow-ui-source (Mainline templates + Camelot overrides).
-- Everything is nil-checked: a missing frame or region is a silent no-op.

local M = {}
ns.ActionBars = M

ns.defaults.actionBars = ns.SHOW_ACTIVE -- bars 1 and 2
ns.defaults.showCount = false
ns.defaults.hideStanceBar = true
ns.defaults.showPetBar = true -- the pet bar with bars 1 and 2 (off: always hidden)

local VISIBLE_BARS = {
	{ bar = "MainActionBar", buttonPrefix = "ActionButton" },
	{ bar = "MultiBarBottomLeft", buttonPrefix = "MultiBarBottomLeftButton" },
	{ bar = "PetActionBar", buttonPrefix = "PetActionButton" }, -- 10 buttons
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
local installed = false  -- hooks, events and the state callback are installed once
local barKnown = {}      -- [bar] = true once collected
local regionAlpha = {}   -- [region] = alpha it had before the skin changed it
local arrowMouse = {}    -- [page arrow] = mouse state before we disabled it
local origParent = {}    -- [hidden bar] = { parent, strata, level } Blizzard gave it
local releasedBars = {}  -- [frame] = true, taken out of hiddenBars by an option: give it back
local followers = {}     -- our own frames that fade in and out with the bars

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------
-- A secret cannot be tested, so treat it as unknown (nil).
local function readable(v)
	if v ~= nil and issecretvalue and issecretvalue(v) then
		return nil
	end
	return v
end

-- Remembers the region's own alpha the first time the skin changes it.
local function RecordAlpha(region)
	if regionAlpha[region] == nil then
		regionAlpha[region] = (region.GetAlpha and readable(region:GetAlpha())) or 1
	end
end

local function HideRegion(region)
	if region and region.SetAlpha then
		RecordAlpha(region)
		region:SetAlpha(0)
	end
end

-- Puts back every alpha the skin changed. Clearing the records means the next
-- switch-on records Blizzard's values afresh.
local function Unskin()
	for region, alpha in pairs(regionAlpha) do
		pcall(region.SetAlpha, region, alpha)
		regionAlpha[region] = nil -- clearing an existing key during pairs is allowed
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
	return next(forceShow) ~= nil or ns:ShouldShow(ns.db.actionBars)
end

-------------------------------------------------------------------------------
-- Minimal skin
-------------------------------------------------------------------------------
-- Every skin function is also a hook target; while switched off they do nothing.
local function SkinCount(button)
	if not ns:IsEnabled() then
		return
	end
	local count = button.Count or _G[(button:GetName() or "") .. "Count"]
	if count and count.SetAlpha then
		RecordAlpha(count)
		count:SetAlpha((ns.db and ns.db.showCount) and 1 or 0)
	end
end

local function HideHotKey(button)
	if not ns:IsEnabled() then
		return
	end
	HideRegion(button.HotKey or _G[(button:GetName() or "") .. "HotKey"])
end

local function SkinButton(button)
	if not ns:IsEnabled() then
		return
	end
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
	if not ns:IsEnabled() then
		return
	end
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
	if not ns:IsEnabled() then
		return
	end
	HideRegion(bar.BorderArt)            -- main bar frame art
	HideRegion(bar.EndCaps)              -- gryphons / wyverns (frame holding both caps)
	if bar.EndCaps then
		HideRegion(bar.EndCaps.LeftEndCap)
		HideRegion(bar.EndCaps.RightEndCap)
	end
	HideRegion(bar.ActionBarPageNumber)  -- page number and up/down arrows
	if type(bar.BackgroundArtTextures) == "table" then -- pet bar art (shown with SetShown)
		for _, texture in ipairs(bar.BackgroundArtTextures) do
			HideRegion(texture)
		end
	end
	SkinDividers(bar)
end

local function SkinAll()
	for _, button in ipairs(buttons) do
		SkinButton(button)
	end
	for _, bar in ipairs(bars) do
		SkinBar(bar)
	end
end

local hookedSkin = {} -- [button or bar] = true once its skin hooks are installed

-- Safe to call again: each object is hooked once.
local function SetupSkin()
	for _, button in ipairs(buttons) do
		SkinButton(button)
		if not hookedSkin[button] then
			hookedSkin[button] = true
			-- Blizzard re-shows / re-atlases some of these on updates; regions are
			-- hidden with alpha so Show() does not bring them back, and these hooks
			-- re-apply the alpha after anything that may reset them.
			TryHook(button, "UpdateButtonArt", SkinButton)
			TryHook(button, "UpdateHotkeys", HideHotKey)
			TryHook(button, "SetHotkeys", HideHotKey) -- pet buttons
			TryHook(button, "Update", SkinButton)
			TryHook(button, "UpdateCount", SkinCount)
		end
	end
	if not hookedSkin.rangeIndicator and type(ActionButton_UpdateRangeIndicator) == "function" then
		hookedSkin.rangeIndicator = true
		hooksecurefunc("ActionButton_UpdateRangeIndicator", function(button)
			if ourButton[button] then
				HideHotKey(button)
			end
		end)
	end
	for _, bar in ipairs(bars) do
		SkinBar(bar)
		if not hookedSkin[bar] then
			hookedSkin[bar] = true
			TryHook(bar, "UpdateDividers", SkinDividers)
			TryHook(bar, "UpdateEndCaps", SkinBar)
			TryHook(bar, "UpdateSystemSettingHideBarArt", SkinBar)
			TryHook(bar, "UpdateSystemSettingHideBarScrolling", SkinBar)
		end
	end
end

-------------------------------------------------------------------------------
-- Mouse handling (protected: only ever out of combat)
-------------------------------------------------------------------------------
-- Reads the wanted state when it runs, so a call queued during combat applies
-- the state that is current when combat ends, not a stale one. Switched off:
-- every frame gets its own mouse state back.
local function ApplyMouse()
	local show = not ns:IsEnabled() or ShouldShow()
	for frame, default in pairs(mouseDefault) do
		local want = show and default or false
		if not frame.IsMouseEnabled or frame:IsMouseEnabled() ~= want then
			frame:EnableMouse(want)
		end
	end
end

-- Page arrows: no mouse while switched on, their own state back while off.
-- Out of combat only; reads the switch when it runs.
local function SyncPageArrows()
	local main = MainActionBar
	local page = main and main.ActionBarPageNumber
	if not page then
		return
	end
	local on = ns:IsEnabled()
	for _, key in ipairs({ "UpButton", "DownButton" }) do
		local arrow = page[key]
		if arrow and arrow.EnableMouse then
			if on then
				if arrowMouse[arrow] == nil then
					local mouse = true
					if arrow.IsMouseEnabled then
						mouse = arrow:IsMouseEnabled() and true or false
					end
					arrowMouse[arrow] = mouse
				end
				arrow:EnableMouse(false)
			elseif arrowMouse[arrow] ~= nil then
				arrow:EnableMouse(arrowMouse[arrow])
				arrowMouse[arrow] = nil
			end
		end
	end
end

-------------------------------------------------------------------------------
-- Visibility of bars 1, 2 and the pet bar
-------------------------------------------------------------------------------
local function Refresh(duration)
	if not ns:IsEnabled() then
		return
	end
	local show = ShouldShow()
	for _, bar in ipairs(bars) do
		ns:FadeTo(bar, show and 1 or 0, duration)
	end
	for _, frame in ipairs(followers) do
		ns:FadeTo(frame, show and 1 or 0, duration)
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

function M:GetMode()
	return ns.db.actionBars
end

-- Shows bars 1, 2 and the pet bar whatever the setting while reason is on (BarPlacement.lua: moving them).
function M:SetForceShow(reason, on)
	SetForce(reason, on)
end

-- frame (one of Movie UI's own, never a Blizzard frame) fades in and out with bars 1, 2 and
-- the pet bar while switched on. Switched off it is left alone: its owner hides it.
function M:AddFollower(frame)
	if not frame or not frame.SetAlpha then
		return
	end
	followers[#followers + 1] = frame
	frame:SetAlpha((initialized and ns:IsEnabled() and ShouldShow()) and 1 or 0)
end

function M:SetMode(mode)
	ns.db.actionBars = mode
	if initialized then
		Refresh() -- does nothing while switched off; the next switch-on applies it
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
-- Switched off, each bar goes back under the parent it had when we took it
-- (Blizzard's choice, also if Blizzard reparented it in between). Edit Mode lays
-- out bars by IsShown(), which a hidden parent does not change, so the bar's
-- position and the stack around it are still right and no layout refresh is
-- needed; the user's bar settings (enabled bars, visibility) apply again because
-- Blizzard kept driving the bar's own shown state the whole time.
-------------------------------------------------------------------------------
-- SetParent can move a frame to the new parent's strata and level; put back what it
-- had before we took it, as Blizzard's FrameUtil.SetParentMaintainRenderLayering does.
local function RestoreParent(frame, info)
	frame:SetParent((info and info.parent) or UIParent)
	if not info then
		return
	end
	if info.strata and frame.SetFrameStrata and frame:GetFrameStrata() ~= info.strata then
		frame:SetFrameStrata(info.strata)
	end
	if info.level and frame.SetFrameLevel and frame:GetFrameLevel() ~= info.level then
		frame:SetFrameLevel(info.level)
	end
end

-- Out of combat only. Reads the switch when it runs, so a step queued in combat
-- never applies a stale state.
local function SyncHiddenBars()
	local on = ns:IsEnabled()
	for frame in pairs(hiddenBars) do
		local parent = frame:GetParent()
		if on then
			if parent ~= ns.hiddenParent then
				origParent[frame] = {
					parent = parent,
					strata = frame.GetFrameStrata and frame:GetFrameStrata() or nil,
					level = frame.GetFrameLevel and frame:GetFrameLevel() or nil,
				}
				frame:SetParent(ns.hiddenParent)
			end
		elseif parent == ns.hiddenParent then
			RestoreParent(frame, origParent[frame])
			origParent[frame] = nil
		end
	end
	-- Bars an option took out of the hidden set (the pet bar): back under Blizzard's parent.
	for frame in pairs(releasedBars) do
		releasedBars[frame] = nil -- clearing an existing key during pairs is allowed
		if not hiddenBars[frame] and frame:GetParent() == ns.hiddenParent then
			RestoreParent(frame, origParent[frame])
			origParent[frame] = nil
		end
	end
	if ns.BarPlacement and ns.BarPlacement.OnBarsChanged then
		ns.BarPlacement:OnBarsChanged()
	end
end

local function OnHiddenBarReparented(frame, parent)
	if parent ~= ns.hiddenParent and hiddenBars[frame] and ns:IsEnabled() then
		ns:RunOutOfCombat(SyncHiddenBars)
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

-- The pet bar with bars 1 and 2 (true) or always hidden (false).
local function ApplyPetBarOption()
	local pet = PetActionBar
	if not pet then
		return
	end
	if ns.db.showPetBar then
		if hiddenBars[pet] then
			hiddenBars[pet] = nil
			releasedBars[pet] = true
		end
	else
		releasedBars[pet] = nil
		AddHiddenBar("PetActionBar")
	end
end

function M:IsPetBarShown()
	return ns.db.showPetBar and true or false
end

function M:SetPetBarShown(on)
	ns.db.showPetBar = on and true or false
	ApplyPetBarOption()
	if ns:IsEnabled() then
		ns:RunOutOfCombat(SyncHiddenBars)
	end
end

-------------------------------------------------------------------------------
-- Enable
-------------------------------------------------------------------------------
local function CollectBars()
	for _, info in ipairs(VISIBLE_BARS) do
		local bar = _G[info.bar]
		if bar and bar.SetAlpha and not barKnown[bar] then
			barKnown[bar] = true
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
	ns:RegisterEvent("PET_BAR_SHOWGRID", function() SetForce("petgrid", true) end)
	ns:RegisterEvent("PET_BAR_HIDEGRID", function() SetForce("petgrid", false) end)

	-- Edit Mode: show the bars so they can be placed.
	if EventRegistry and type(EventRegistry.RegisterCallback) == "function" then
		EventRegistry:RegisterCallback("EditMode.Enter", function() SetForce("editmode", true) end, M)
		EventRegistry:RegisterCallback("EditMode.Exit", function()
			SetForce("editmode", false)
			if ns:IsEnabled() then
				ns:RunOutOfCombat(SyncHiddenBars)
			end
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

-- Called at login and on every switch-on. Hooks, events and the state callback
-- are installed once; everything else is re-applied.
function M:OnEnable()
	CollectBars()
	SetupSkin()

	for _, name in ipairs(ALWAYS_HIDDEN_BARS) do
		AddHiddenBar(name)
	end
	if ns.db.hideStanceBar then
		AddHiddenBar("StanceBar")
	end
	ApplyPetBarOption()

	ns:RunOutOfCombat(SyncHiddenBars)
	ns:RunOutOfCombat(SyncPageArrows)

	if installed then
		-- Switched back on: Core fires the state callback next, which fades bars 1-2
		-- to the current state and sets their mouse state.
		return
	end
	installed = true

	ns:RegisterEvent("PLAYER_ENTERING_WORLD", function()
		if not ns:IsEnabled() then
			return
		end
		ns:RunOutOfCombat(SyncHiddenBars)
		SkinAll()
	end)

	WatchForceShowReasons()

	-- Fires once right after all modules are enabled, then on every change
	-- (Core does not fire it while switched off).
	ns:RegisterStateCallback(function()
		if not initialized then
			initialized = true
			Refresh(0) -- first state: no fade
		else
			Refresh()
		end
	end)
end

-- Master switch off: the default action bars, as if Movie UI were not installed.
-- Alpha now (allowed in combat); mouse and parents out of combat, each step reading
-- the switch when it runs.
function M:OnDisable()
	for _, bar in ipairs(bars) do
		ns:FadeTo(bar, 1, 0) -- also stops a running fade
	end
	Unskin()
	ns:RunOutOfCombat(ApplyMouse)
	ns:RunOutOfCombat(SyncPageArrows)
	ns:RunOutOfCombat(SyncHiddenBars)
end

ns:RegisterSlash("count", function()
	ns.db.showCount = not ns.db.showCount
	for _, button in ipairs(buttons) do
		SkinCount(button) -- no-op while switched off; applied on the next switch-on
	end
	ns:Print("stack/charge counts " .. (ns.db.showCount and "shown" or "hidden"))
end, "toggle stack/charge count text on action bars 1 and 2")

ns:RegisterModule("ActionBars", M)
