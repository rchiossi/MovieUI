local ADDON, ns = ...

--[[ BarPlacement.lua : where action bars 1, 2 and the pet bar sit while Movie UI is on, and the background
behind them.

 * Placement ("Place the action bars", ns.db.placeBars, on by default): bar 1 (MainActionBar) is centred
   horizontally with its bottom edge DEFAULT_HEIGHT of the screen height above the bottom; bar 2
   (MultiBarBottomLeft) sits on top of it, GAP apart, and the pet bar (PetActionBar) on top of bar 2. A bar
   that was never moved stacks on the nearest bar below it that is shown (the pet bar goes on bar 1 while
   bar 2 is switched off in the game's settings), and moves with it. Moved bars keep their own spot:
   ns.db.barPositions[bar name] = { x, y }, x from the screen's centre to the bar's centre, y from the
   screen's bottom to the bar's bottom, in UIParent units.
 * Moving: /mui move or "Move the action bars" on the settings page. Our own mover frames lie over the bars
   (DIALOG strata, so a click never reaches an action button); dragging one drags its bar, right click puts
   that bar back in its default spot. Not in combat; combat starting ends it and keeps what was dropped.
 * Background: one black frame of ours behind each bar, PAD bigger on every side (so stacked bars, GAP
   apart, get backgrounds that just touch). Its opacity is ns.db.barBackdrop (0 hides it); it fades in and out
   with the bars (ns.ActionBars:AddFollower) and is shown only while its bar is (the pet bar's only while
   you have a pet, and never while its option keeps it hidden: ActionBars.lua calls P:OnBarsChanged).

How the bars are moved, checked against the wow-ui-source "forever" branch (1.60.1 / game type camelot):
 * All three bars are Edit Mode systems. EditModeSystemMixin:OnSystemLoad replaces their SetPoint and
   ClearAllPoints with Lua overrides that also record frame snapping and call
   EditModeManagerFrame:OnEditModeSystemAnchorChanged. Calling those from addon code would run that Edit Mode
   code tainted, so we only ever call the frame type's own C methods (RawSetPoint / RawClearAllPoints, taken
   from a frame's metatable), which touch nothing but the anchors. Out of combat only: the bars hold
   protected action buttons.
 * Blizzard re-anchors the bars often: EditModeManagerFrame:UpdateBottomActionBarPositions (layout changes,
   other bars shown or hidden, the override bar, UI scale) and EditModeSystemMixin:ApplySystemAnchor.
   hooksecurefunc on the instance's SetPoint and ClearAllPoints (the overrides, which every one of those
   calls goes through) records what Blizzard asked for and puts our anchor back right after. In combat
   that waits until combat ends, so for that time the bar stands where Blizzard put it (seen only if
   Blizzard re-lays the bars out mid-fight, which it rarely does).
 * Outside Edit Mode the layout never reads our anchors back: EditModeManagerFrame:UpdateSystemAnchorInfo,
   the only code that stores a bar's current anchor in the layout, runs only after a bar is dragged in
   Edit Mode. While Edit Mode is open we give the bars back their Blizzard anchors, so Edit Mode shows and
   saves the game's own layout (the one used while Movie UI is off), and take them again when it closes.
 * Giving the anchors back (master switch off, the option off, Edit Mode): the points Blizzard last set,
   recorded by the hooks, or read with GetPoint when we took the bar. Blizzard's snapping state was never
   changed, since only its own calls touch it.
 * The background is not a child or region of the bar: ResizeLayoutFrame sizes the bar from its children and
   regions, and Blizzard reading a field of ours there would taint its layout code. It is a frame of ours
   under UIParent, anchored to the bar (anchoring to a protected frame is fine; only the reverse is
   restricted), one frame level below it in the same strata. Its shown state follows the bar's OnShow /
   OnHide (HookScript), which also restack the bars above.

Known limits: other frames that Edit Mode snapped to one of the bars move with it. The pet bar gets a handle only
while it is shown, so with a pet out. A bar that shows or hides in combat (the pet bar when a pet is
summoned) is restacked when combat ends; until then the bars above it keep their place. Spell flyouts
keep the direction Blizzard chose for the bar's Edit Mode position.
]]

local P = {}
ns.BarPlacement = P

ns.defaults.placeBars = true
ns.defaults.barBackdrop = 0.5 -- 0..1, 0 = no background
ns.defaults.barPositions = {}

local BARS = { "MainActionBar", "MultiBarBottomLeft", "PetActionBar" } -- bottom to top: each stacks on the one before
local LABELS = { "Action bar 1", "Action bar 2", "Pet bar" }
local DEFAULT_HEIGHT = 0.10 -- bar 1's bottom edge, as a share of the screen height
local PAD = 4               -- background margin around a bar
local GAP = 2 * PAD         -- between stacked bars, so their backgrounds just touch

local frameMethods = getmetatable(CreateFrame("Frame")).__index
local RawSetPoint = frameMethods.SetPoint
local RawClearAllPoints = frameMethods.ClearAllPoints

local entries = {}     -- { bar, key, slot, label, blizz, backdrop, mover }, in BARS order (slot = index here)
local byBar = {}       -- [bar] = entry
local editMode = false -- Edit Mode is open: the bars are Blizzard's
local unlocked = false -- the movers are shown
local dragging         -- the entry being dragged
local applying = false -- our own anchor calls are running (the hooks ignore them)
local queued = false   -- a Sync waits for combat to end
local installed = false
local panel            -- the "Done / Reset" panel shown while moving

-------------------------------------------------------------------------------
-- Helpers
-------------------------------------------------------------------------------
local function readable(v)
	if v ~= nil and issecretvalue and issecretvalue(v) then
		return nil
	end
	return v
end

local function pack(...)
	return { n = select("#", ...), ... }
end

local function Round(v)
	return math.floor(v + 0.5)
end

-- The bar's scale relative to UIParent: anchor offsets are in the bar's own units.
local function Ratio(frame)
	local own = frame.GetEffectiveScale and readable(frame:GetEffectiveScale())
	local base = readable(UIParent:GetEffectiveScale())
	if not own or not base or own <= 0 or base <= 0 then
		return 1
	end
	return own / base
end

local function Placing()
	return ns:IsEnabled() and ns.db ~= nil and ns.db.placeBars and not editMode
end

-- Shown, and not kept hidden for good by ActionBars.lua (the pet bar with its option off).
local function Shown(entry)
	local bar = entry.bar
	return readable(bar:IsShown()) ~= false and bar:GetParent() ~= ns.hiddenParent
end

-- The bar a never-moved entry stacks on: the nearest shown one below it, else the one right below.
local function Below(entry)
	for i = entry.slot - 1, 1, -1 do
		if Shown(entries[i]) then
			return entries[i]
		end
	end
	return entries[entry.slot - 1]
end

-- The saved spot of the entry, its default, or nil for an entry stacked on the bar below.
local function Position(entry)
	local saved = ns.db.barPositions and ns.db.barPositions[entry.key]
	if type(saved) == "table" and type(saved.x) == "number" and type(saved.y) == "number" then
		return saved
	end
	if entry.slot > 1 then
		return nil
	end
	local height = readable(UIParent:GetHeight()) or 768
	return { x = 0, y = Round(height * DEFAULT_HEIGHT) }
end

-------------------------------------------------------------------------------
-- Anchors (out of combat only)
-------------------------------------------------------------------------------
-- Records Blizzard's current anchors the first time we take the bar.
local function Snapshot(entry)
	if entry.blizz then
		return
	end
	local bar, list = entry.bar, {}
	local count = readable(bar:GetNumPoints()) or 0
	for i = 1, count do
		list[#list + 1] = pack(bar:GetPoint(i))
	end
	entry.blizz = list
end

local function Anchor(entry)
	local bar = entry.bar
	local ratio = Ratio(bar)
	applying = true
	local ok, err = pcall(function()
		RawClearAllPoints(bar)
		if dragging == entry and entry.mover then
			RawSetPoint(bar, "BOTTOM", entry.mover, "BOTTOM", 0, 0)
			return
		end
		local pos = Position(entry)
		if pos then
			RawSetPoint(bar, "BOTTOM", UIParent, "BOTTOM", pos.x / ratio, pos.y / ratio)
		else
			RawSetPoint(bar, "BOTTOM", Below(entry).bar, "TOP", 0, GAP / ratio)
		end
	end)
	applying = false
	if not ok and geterrorhandler then
		geterrorhandler()(err)
	end
end

-- Gives the bar back the anchors Blizzard last set.
local function Restore(entry)
	local list = entry.blizz
	if not list then
		return
	end
	entry.blizz = nil
	local bar = entry.bar
	applying = true
	local ok, err = pcall(function()
		RawClearAllPoints(bar)
		for _, args in ipairs(list) do
			RawSetPoint(bar, unpack(args, 1, args.n))
		end
	end)
	applying = false
	if not ok and geterrorhandler then
		geterrorhandler()(err)
	end
end

-- Reads the wanted state when it runs, so a call queued in combat applies the current one.
-- Bar 1 comes first, since bar 2 may be anchored to it.
local function Sync()
	queued = false
	local placing = Placing()
	for _, entry in ipairs(entries) do
		if placing then
			Snapshot(entry)
			Anchor(entry)
		else
			Restore(entry)
		end
	end
end

local function QueueSync()
	if queued then
		return
	end
	queued = true
	ns:RunOutOfCombat(Sync) -- runs now out of combat
end

-- Hooks on the bar's SetPoint / ClearAllPoints overrides: Blizzard (or another addon) moved the bar.
local function OnClearAllPoints(bar)
	local entry = byBar[bar]
	if applying or not entry then
		return
	end
	if entry.blizz then
		entry.blizz = {}
	end
	if Placing() then
		QueueSync()
	end
end

local function OnSetPoint(bar, point, ...)
	local entry = byBar[bar]
	if applying or not entry then
		return
	end
	local list = entry.blizz
	if list then
		-- A point given again replaces the earlier one, as SetPoint itself does.
		local name = type(point) == "string" and string.upper(point) or point
		for i = #list, 1, -1 do
			local old = list[i][1]
			if (type(old) == "string" and string.upper(old) or old) == name then
				table.remove(list, i)
			end
		end
		list[#list + 1] = pack(point, ...)
	end
	if Placing() then
		QueueSync()
	end
end

-------------------------------------------------------------------------------
-- Background
-------------------------------------------------------------------------------
local function UpdateBackdrops()
	local opacity = (ns.db and tonumber(ns.db.barBackdrop)) or 0
	for _, entry in ipairs(entries) do
		local frame, bar = entry.backdrop, entry.bar
		if frame then
			frame.texture:SetAlpha(opacity)
			local strata = readable(bar:GetFrameStrata())
			local level = readable(bar:GetFrameLevel())
			if strata then
				frame:SetFrameStrata(strata)
			end
			if level then
				frame:SetFrameLevel(math.max(0, level - 1))
			end
			frame:SetShown(ns:IsEnabled() and opacity > 0 and Shown(entry))
		end
	end
end

local function MakeBackdrop(entry)
	local frame = CreateFrame("Frame", nil, UIParent)
	frame:SetPoint("TOPLEFT", entry.bar, "TOPLEFT", -PAD, PAD)
	frame:SetPoint("BOTTOMRIGHT", entry.bar, "BOTTOMRIGHT", PAD, -PAD)
	frame:EnableMouse(false)
	local texture = frame:CreateTexture(nil, "BACKGROUND")
	texture:SetAllPoints()
	texture:SetColorTexture(0, 0, 0, 1)
	frame.texture = texture
	frame:Hide()
	return frame
end

-------------------------------------------------------------------------------
-- Moving
-------------------------------------------------------------------------------
local Lock -- defined below

local function PlaceMover(entry)
	local mover = entry.mover
	if mover then
		mover:ClearAllPoints()
		mover:SetAllPoints(entry.bar)
	end
end

local function StartDrag(entry)
	if dragging or InCombatLockdown() or not Placing() then
		return
	end
	local mover = entry.mover
	local left, bottom = readable(mover:GetLeft()), readable(mover:GetBottom())
	local width, height = readable(mover:GetWidth()), readable(mover:GetHeight())
	if not left or not bottom or not width or not height then
		return
	end
	-- Free the mover from the bar, then hang the bar on the mover.
	mover:ClearAllPoints()
	mover:SetSize(width, height)
	mover:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left, bottom)
	dragging = entry
	Snapshot(entry)
	Anchor(entry)
	mover:StartMoving()
end

local function StopDrag(entry)
	if dragging ~= entry then
		return
	end
	local mover = entry.mover
	mover:StopMovingOrSizing()
	dragging = nil
	local left, right = readable(mover:GetLeft()), readable(mover:GetRight())
	local bottom, width = readable(mover:GetBottom()), readable(UIParent:GetWidth())
	if left and right and bottom and width then
		ns.db.barPositions[entry.key] = { x = Round((left + right) / 2 - width / 2), y = Round(bottom) }
	end
	-- The bar back on UIParent before the mover goes back on the bar (no anchor loop). Combat start
	-- calls this before lockdown; should lockdown have begun anyway, the bar keeps hanging on the
	-- mover until combat ends, so the mover stays where it is (hidden by Lock).
	if InCombatLockdown() then
		QueueSync()
		return
	end
	Sync()
	PlaceMover(entry)
end

local function ResetEntry(entry)
	if dragging == entry or InCombatLockdown() then
		return
	end
	ns.db.barPositions[entry.key] = nil
	Sync()
end

local function MakeMover(entry)
	local mover = CreateFrame("Frame", nil, UIParent)
	mover:SetFrameStrata("DIALOG")
	mover:SetClampedToScreen(true)
	mover:SetMovable(true)
	mover:EnableMouse(true)
	mover:RegisterForDrag("LeftButton")
	local fill = mover:CreateTexture(nil, "BACKGROUND")
	fill:SetAllPoints()
	fill:SetColorTexture(0.25, 0.55, 1, 0.35)
	local label = mover:CreateFontString(nil, "OVERLAY")
	if GameFontHighlight then
		label:SetFontObject(GameFontHighlight)
	else
		label:SetFont(STANDARD_TEXT_FONT, 12, "")
	end
	label:SetPoint("CENTER")
	label:SetText(entry.label)
	mover:SetScript("OnDragStart", function()
		StartDrag(entry)
	end)
	mover:SetScript("OnDragStop", function()
		StopDrag(entry)
	end)
	mover:SetScript("OnMouseUp", function(_, button)
		if button == "RightButton" then
			ResetEntry(entry)
		end
	end)
	mover:Hide()
	if ns.Frames and ns.Frames.RegisterOwnFrame then
		ns.Frames:RegisterOwnFrame(mover)
	end
	return mover
end

local function MakeButton(parent, text, width)
	local ok, button = pcall(CreateFrame, "Button", nil, parent, "UIPanelButtonTemplate")
	if not ok or not button then
		button = CreateFrame("Button", nil, parent)
		local bg = button:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints()
		bg:SetColorTexture(0.25, 0.25, 0.25, 1)
		local label = button:CreateFontString(nil, "OVERLAY")
		if GameFontNormal then
			label:SetFontObject(GameFontNormal)
		else
			label:SetFont(STANDARD_TEXT_FONT, 12, "")
		end
		label:SetPoint("CENTER")
		button:SetFontString(label)
		local hl = button:CreateTexture(nil, "HIGHLIGHT")
		hl:SetAllPoints()
		hl:SetColorTexture(1, 1, 1, 0.15)
	end
	button:SetSize(width, 24)
	button:SetText(text)
	return button
end

local function BuildPanel()
	panel = CreateFrame("Frame", nil, UIParent)
	panel:SetFrameStrata("DIALOG")
	panel:SetSize(380, 74)
	panel:SetPoint("TOP", UIParent, "TOP", 0, -120)
	panel:EnableMouse(true)
	local bg = panel:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(0, 0, 0, 0.8)
	local text = panel:CreateFontString(nil, "OVERLAY")
	if GameFontHighlight then
		text:SetFontObject(GameFontHighlight)
	else
		text:SetFont(STANDARD_TEXT_FONT, 12, "")
	end
	text:SetPoint("TOP", 0, -12)
	text:SetText("Drag the bars to move them. Right click one to put it back.")
	local reset = MakeButton(panel, "Reset all", 120)
	reset:SetPoint("BOTTOMRIGHT", panel, "BOTTOM", -6, 12)
	reset:SetScript("OnClick", function()
		P:ResetPositions()
	end)
	local done = MakeButton(panel, "Done", 120)
	done:SetPoint("BOTTOMLEFT", panel, "BOTTOM", 6, 12)
	done:SetScript("OnClick", function()
		Lock()
	end)
	panel:Hide()
	if ns.Frames and ns.Frames.RegisterOwnFrame then
		ns.Frames:RegisterOwnFrame(panel)
	end
end

Lock = function()
	if dragging then
		StopDrag(dragging)
	end
	if not unlocked then
		return
	end
	unlocked = false
	for _, entry in ipairs(entries) do
		if entry.mover then
			entry.mover:Hide()
		end
	end
	if panel then
		panel:Hide()
	end
	if ns.ActionBars then
		ns.ActionBars:SetForceShow("move", false)
	end
end

-- Closes the game's Settings window. Returns false if it stayed open (unapplied changes prompt).
local function CloseSettings()
	local settings = SettingsPanel
	if not settings or not settings.IsShown or not settings:IsShown() then
		return true
	end
	if type(settings.Close) == "function" then
		pcall(settings.Close, settings, true)
	elseif type(HideUIPanel) == "function" then
		pcall(HideUIPanel, settings)
	end
	return not settings:IsShown()
end

function P:Unlock()
	if unlocked then
		return
	end
	if not ns:IsEnabled() then
		ns:Print("Movie UI is switched off: the action bars are where Edit Mode puts them.")
		return
	end
	if not ns.db.placeBars then
		ns:Print("Turn on \"Place the action bars\" on the settings page first.")
		return
	end
	if InCombatLockdown() then
		ns:Print("The action bars can't be moved in combat.")
		return
	end
	if editMode then
		ns:Print("Close Edit Mode first.")
		return
	end
	if #entries == 0 then
		ns:Print("No action bars found to move.")
		return
	end
	if not CloseSettings() then
		return
	end
	unlocked = true
	if ns.ActionBars then
		ns.ActionBars:SetForceShow("move", true)
	end
	Sync()
	for _, entry in ipairs(entries) do
		entry.mover = entry.mover or MakeMover(entry)
		PlaceMover(entry)
		entry.mover:SetShown(Shown(entry))
	end
	if not panel then
		BuildPanel()
	end
	panel:Show()
end

function P:Lock()
	Lock()
end

function P:IsUnlocked()
	return unlocked
end

function P:ResetPositions()
	if type(ns.db.barPositions) == "table" then
		wipe(ns.db.barPositions)
	else
		ns.db.barPositions = {}
	end
	if not dragging then
		QueueSync()
	end
end

-------------------------------------------------------------------------------
-- Options
-------------------------------------------------------------------------------
function P:IsPlacing()
	return ns.db.placeBars and true or false
end

function P:SetPlacing(on)
	ns.db.placeBars = on and true or false
	if not on then
		Lock()
	end
	QueueSync()
end

function P:GetBackdropOpacity()
	return tonumber(ns.db.barBackdrop) or 0
end

function P:SetBackdropOpacity(value)
	value = tonumber(value) or 0
	if value < 0 then value = 0 elseif value > 1 then value = 1 end
	ns.db.barBackdrop = value
	UpdateBackdrops()
end

-------------------------------------------------------------------------------
-- Enable / disable
-------------------------------------------------------------------------------
-- A bar was shown or hidden (by Blizzard, or by ActionBars.lua for the pet bar option): its background
-- follows, the bars above it restack, and while moving its handle follows.
local function OnBarsChanged()
	UpdateBackdrops()
	if not ns:IsEnabled() then
		return
	end
	if Placing() then
		QueueSync()
	end
	if unlocked and not InCombatLockdown() then
		for _, entry in ipairs(entries) do
			if entry.mover and dragging ~= entry then
				entry.mover:SetShown(Shown(entry))
			end
		end
	end
end

function P:OnBarsChanged()
	OnBarsChanged()
end

local function Collect()
	for i, name in ipairs(BARS) do
		local bar = _G[name]
		if bar and not byBar[bar] and bar.GetPoint and bar.GetNumPoints
			and type(bar.SetPoint) == "function" and type(bar.ClearAllPoints) == "function" then
			local entry = { bar = bar, key = name, slot = #entries + 1, label = LABELS[i] }
			entries[#entries + 1] = entry
			byBar[bar] = entry
			hooksecurefunc(bar, "SetPoint", OnSetPoint)
			hooksecurefunc(bar, "ClearAllPoints", OnClearAllPoints)
			if bar.HookScript then
				bar:HookScript("OnShow", OnBarsChanged)
				bar:HookScript("OnHide", OnBarsChanged)
			end
			entry.backdrop = MakeBackdrop(entry)
			if ns.Frames and ns.Frames.RegisterOwnFrame then
				ns.Frames:RegisterOwnFrame(entry.backdrop)
			end
			if ns.ActionBars then
				ns.ActionBars:AddFollower(entry.backdrop)
			end
		end
	end
end

local function IsEditModeOpen()
	return EditModeManagerFrame and type(EditModeManagerFrame.IsEditModeActive) == "function"
		and EditModeManagerFrame:IsEditModeActive() and true or false
end

-- Called at login and on every switch-on. Hooks and events are installed once.
function P:OnEnable()
	Collect()
	editMode = IsEditModeOpen()
	-- Start the background where the bar is, so the state callback that follows fades both alike.
	for _, entry in ipairs(entries) do
		entry.backdrop:SetAlpha(readable(entry.bar:GetAlpha()) or 0)
	end
	UpdateBackdrops()
	QueueSync()

	if installed then
		return
	end
	installed = true

	ns:RegisterEvent("PLAYER_ENTERING_WORLD", function()
		if ns:IsEnabled() then
			UpdateBackdrops()
			QueueSync()
		end
	end)
	-- The default spot depends on the screen height.
	local function OnScreenChanged()
		if Placing() then
			QueueSync()
		end
	end
	ns:RegisterEvent("UI_SCALE_CHANGED", OnScreenChanged)
	ns:RegisterEvent("DISPLAY_SIZE_CHANGED", OnScreenChanged)
	-- Runs inside PLAYER_REGEN_DISABLED, before lockdown: dropping a dragged bar still works.
	ns:RegisterEvent("PLAYER_REGEN_DISABLED", function()
		if unlocked then
			Lock()
			ns:Print("Moving the action bars stopped: you are in combat.")
		end
	end)

	if EventRegistry and type(EventRegistry.RegisterCallback) == "function" then
		EventRegistry:RegisterCallback("EditMode.Enter", function()
			Lock()
			editMode = true
			if ns:IsEnabled() then
				QueueSync() -- gives the bars back to Edit Mode
			end
		end, P)
		EventRegistry:RegisterCallback("EditMode.Exit", function()
			editMode = false
			if ns:IsEnabled() then
				QueueSync()
			end
		end, P)
	end
end

-- Master switch off: Blizzard's anchors back (out of combat), no background, no movers.
function P:OnDisable()
	Lock()
	UpdateBackdrops()
	QueueSync()
end

ns:RegisterSlash("move", function(rest)
	if string.lower(rest or "") == "reset" then
		P:ResetPositions()
		ns:Print("Action bars 1, 2 and the pet bar are back in their default spot.")
	elseif unlocked then
		Lock()
	else
		P:Unlock()
	end
end, "drag action bars 1, 2 and the pet bar to a new spot (again to finish); \"reset\" puts them back")

ns:RegisterModule("BarPlacement", P)
