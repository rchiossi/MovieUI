local ADDON, ns = ...

--[[ Picker.lua : click-to-pick another addon's frame, then choose its behaviour.

Started by "Pick a frame" on the settings page and by /mui pick. Not in combat, not while Movie UI is
switched off.

Why our own hit-testing: the bars we care about are often not mouse-enabled (WeaponSwingTimer's bars,
HunterUtilities' bar backgrounds), so mouse focus (GetMouseFoci) would never report them. Instead we
walk UIParent's descendants (visible ones, up to MAX_DEPTH levels, addons' frames first) and keep
every frame whose rectangle contains the cursor: frame:IsMouseOver() is a geometry test
(SimpleScriptRegionAPIDocumentation: SecretWhenAnchoringSecret, no mouse-enable requirement), so the
full-screen overlay that swallows the click does not disturb it. A secret answer counts as "no".
The game's own frames are left out of the list (they can never be managed). Candidates are an addon's
top-level frames first, smallest first; the mouse wheel cycles through them. The scan runs only while
picking, at most every SCAN_INTERVAL seconds and only when the cursor moved (or every RESCAN seconds,
for frames that move by themselves).

Left click chooses; the behaviour is then asked in a small Movie UI dialog (not a StaticPopup), and
when that closes (a choice, Cancel or Escape) picking goes on. Pick mode ends with Escape or a right
click, or when combat starts or Movie UI is switched off. The overlay is a plain full-screen frame in
FULLSCREEN_DIALOG strata with the mouse enabled, so the click never reaches what is underneath.
]]

local P = {}
ns.Picker = P

local Frames = ns.Frames

local SCAN_INTERVAL = 0.05
local RESCAN = 0.3
local MAX_DEPTH = 7
local ADDON_VISITS = 5000 -- frames looked at per scan under addons' top-level frames
local GAME_VISITS = 2000  -- and under the game's own (for addon frames attached to them)
local TIP_WIDTH = 420

local overlay, highlight, tip, tipTitle, tipBody, dialog
local candidates = {}
local index = 1
local infoCache = {}
local topIsGame = {}  -- UIParent child -> true (the game's) / false (an addon's), for one pick
local stats = { addon = 0, game = 0, addonFull = false }
local scanElapsed, sinceScan = 0, 0
local lastX, lastY
local picking = false
local lastNote        -- what the last choice did, shown in the tip (chat is usually hidden)
local Resume          -- forward: back to picking after the dialog

local Query = Frames and Frames.Query

local function IsEnabled()
	if type(ns.IsEnabled) == "function" then
		return ns:IsEnabled() and true or false
	end
	return true
end

local function FontObject(name, fallback)
	if _G[name] then
		return _G[name]
	end
	return _G[fallback]
end

local function Inspect(frame)
	local info = infoCache[frame]
	if not info then
		info = Frames:Inspect(frame)
		if info.fallback then
			info.fallbackInfo = Frames:Inspect(info.fallback)
		end
		infoCache[frame] = info
	end
	return info
end

-------------------------------------------------------------------------------
-- Scanning
-------------------------------------------------------------------------------
local function PackChildren(frame)
	return { frame:GetChildren() }
end

local skip = {} -- frames not to walk into (the picker itself)

local visits, limit
local function Visit(frame, depth, out)
	visits = visits + 1
	if visits > limit or skip[frame] then
		return
	end
	local forbidden, state = Query(frame, "IsForbidden")
	if forbidden or state ~= "ok" then
		return
	end
	if Query(frame, "IsVisible") ~= true then
		return
	end
	if Query(frame, "IsMouseOver") == true then
		out[#out + 1] = frame
	end
	if depth >= MAX_DEPTH then
		return
	end
	local count = Query(frame, "GetNumChildren")
	if type(count) ~= "number" or count == 0 then
		return
	end
	local ok, children = pcall(PackChildren, frame)
	if not ok or type(children) ~= "table" then
		return
	end
	for i = 1, #children do
		Visit(children[i], depth + 1, out)
	end
end

-- On-screen area, or nil when the rectangle can't be read.
local function Area(frame)
	local ok, _, _, width, height = pcall(frame.GetRect, frame)
	if not ok or type(width) ~= "number" or type(height) ~= "number" then
		return nil
	end
	if issecretvalue and (issecretvalue(width) or issecretvalue(height)) then
		return nil
	end
	local scale = Query(frame, "GetEffectiveScale")
	if type(scale) ~= "number" then
		scale = 1
	end
	return width * height * scale * scale
end

-- A frame its addon put straight on the screen (or one we already hold): usually the whole bar.
local function IsTopLevel(frame)
	return Query(frame, "GetParent") == UIParent or Frames:GetEntryForFrame(frame) ~= nil
end

-- Frames nobody can pick: the game's own, Movie UI's, the Settings window. Not shown at all.
local function IsNoise(info, frame)
	if info.internal or info.blizzard then
		return true
	end
	local fallback = info.fallbackInfo
	if fallback and (fallback.internal or fallback.blizzard) then
		return true
	end
	return Frames:IsBlizzardFrame(frame) and true or false
end

-- The game's own frames come first in UIParent's child list and there are thousands of them, so a
-- single budget ran out before any addon's frame was reached. Each of UIParent's visible children is
-- sorted once into "the game's" or "an addon's"; addon subtrees are walked first, with their own budget.
local function Scan()
	local previous = candidates[index]
	local found = {}
	local addonTop, gameTop = {}, {}
	local ok, children = pcall(PackChildren, UIParent)
	if ok and type(children) == "table" then
		for i = 1, #children do
			local child = children[i]
			if not skip[child] and Query(child, "IsVisible") == true then
				local game = topIsGame[child]
				if game == nil then
					game = Frames:IsBlizzardFrame(child) and true or false
					topIsGame[child] = game
				end
				if game then
					gameTop[#gameTop + 1] = child
				else
					addonTop[#addonTop + 1] = child
				end
			end
		end
	end
	visits, limit = 0, ADDON_VISITS
	for i = 1, #addonTop do
		Visit(addonTop[i], 1, found)
	end
	stats.addon, stats.addonFull = math.min(visits, limit), visits > limit
	visits, limit = 0, GAME_VISITS
	for i = 1, #gameTop do
		Visit(gameTop[i], 1, found)
	end
	stats.game = math.min(visits, limit)

	-- Rank 1: an addon's top-level frame. 2: a named frame deeper inside one. 3: an addon's frame
	-- that can't be managed (shown last, with the reason). A frame with no name of its own stands in
	-- for its nearest named parent. Smallest first within a rank.
	local list, areas, rank = {}, {}, {}
	local function Add(frame, r)
		if rank[frame] then
			return
		end
		local area = Area(frame)
		if not area then
			return
		end
		rank[frame], areas[frame] = r, area
		list[#list + 1] = frame
	end
	for i = 1, #found do
		local frame = found[i]
		if frame ~= UIParent and frame ~= WorldFrame and not Frames:IsOwnUI(frame) then
			local info = Inspect(frame)
			if info.ok then
				Add(frame, IsTopLevel(frame) and 1 or 2)
			elseif info.fallbackInfo and info.fallbackInfo.ok then
				Add(info.fallback, IsTopLevel(info.fallback) and 1 or 2)
			elseif not IsNoise(info, frame) then
				Add(frame, 3)
			end
		end
	end
	table.sort(list, function(a, b)
		if rank[a] ~= rank[b] then
			return rank[a] < rank[b]
		end
		return areas[a] < areas[b]
	end)
	candidates = list
	index = 1
	for i = 1, #list do
		if list[i] == previous then
			index = i
			break
		end
	end
end

-------------------------------------------------------------------------------
-- Display
-------------------------------------------------------------------------------
local function Colored(text, r, g, b)
	return string.format("|cff%02x%02x%02x%s|r", r * 255, g * 255, b * 255, text)
end

local function UpdateDisplay()
	local frame = candidates[index]
	local cx, cy = GetCursorPosition()
	local scale = overlay:GetEffectiveScale()
	tip:ClearAllPoints()
	tip:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", cx / scale + 18, cy / scale + 18)

	if not frame then
		highlight:Hide()
		tipTitle:SetText("Movie UI: pick a frame")
		tipBody:SetText((lastNote and (Colored(lastNote, 0.4, 0.8, 1) .. "\n") or "")
			.. "Nothing from another addon here. Point at an addon's bar or window.\n"
			.. Colored("Left click: choose   Wheel: cycle   Right click / Esc: done", 0.6, 0.6, 0.6) .. "\n"
			.. Colored(string.format("Searched %d addon frames%s and %d game frames.", stats.addon,
				stats.addonFull and " (limit reached)" or "", stats.game), 0.45, 0.45, 0.45))
	else
		local ok, l, b, w, h = pcall(frame.GetRect, frame)
		local fs = Query(frame, "GetEffectiveScale")
		if ok and type(l) == "number" and type(b) == "number" and type(fs) == "number"
			and not (issecretvalue and (issecretvalue(l) or issecretvalue(b) or issecretvalue(w) or issecretvalue(h))) then
			local k = fs / scale
			highlight:ClearAllPoints()
			highlight:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", l * k, b * k)
			highlight:SetSize(math.max(w * k, 2), math.max(h * k, 2))
			highlight:Show()
		else
			highlight:Hide()
		end

		local info = Inspect(frame)
		local name = info.id or Query(frame, "GetDebugName") or "(anonymous frame)"
		tipTitle:SetText(string.format("%s  %s", tostring(name), Colored(string.format("[%d/%d]", index, #candidates), 0.6, 0.6, 0.6)))
		local lines = {}
		if info.ok then
			local managedId, mode = Frames:GetEntryForFrame(frame)
			lines[#lines + 1] = "Addon: " .. tostring(info.addon)
			if managedId then
				lines[#lines + 1] = Colored("Managed: " .. tostring(Frames.MODE_LABELS[mode]), 0.4, 0.8, 1)
			end
			lines[#lines + 1] = Colored("Can be managed. Left click to choose.", 0.3, 1, 0.3)
		elseif info.fallbackInfo and info.fallbackInfo.ok then
			lines[#lines + 1] = Colored("Can't be remembered: " .. tostring(info.reason) .. ".", 1, 0.82, 0)
			lines[#lines + 1] = Colored("Left click uses its nearest named parent: " .. tostring(info.fallbackInfo.id), 1, 0.82, 0)
		else
			if info.addon then
				lines[#lines + 1] = "Addon: " .. tostring(info.addon)
			end
			lines[#lines + 1] = Colored("Can't be managed: " .. tostring(info.reason) .. ".", 1, 0.3, 0.3)
		end
		lines[#lines + 1] = Colored("Wheel: cycle   Right click / Esc: done", 0.6, 0.6, 0.6)
		tipBody:SetText(table.concat(lines, "\n"))
	end
	tip:SetHeight((tipTitle:GetStringHeight() or 14) + (tipBody:GetStringHeight() or 14) + 18)
end

-------------------------------------------------------------------------------
-- Dialog
-------------------------------------------------------------------------------
local function MakeButton(parent, text, width)
	local ok, button = pcall(CreateFrame, "Button", nil, parent, "UIPanelButtonTemplate")
	if not ok or not button then
		button = CreateFrame("Button", nil, parent)
		local bg = button:CreateTexture(nil, "BACKGROUND")
		bg:SetAllPoints()
		bg:SetColorTexture(0.25, 0.25, 0.25, 1)
		local label = button:CreateFontString(nil, "OVERLAY")
		label:SetFontObject(FontObject("GameFontNormal", "GameFontHighlight"))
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

local function BuildDialog()
	dialog = CreateFrame("Frame", nil, UIParent)
	Frames:RegisterOwnFrame(dialog)
	dialog:SetFrameStrata("DIALOG")
	dialog:SetSize(440, 132)
	dialog:SetPoint("CENTER", UIParent, "CENTER", 0, 120)
	dialog:EnableMouse(true)
	dialog:SetClampedToScreen(true)
	dialog:Hide()

	local bg = dialog:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetColorTexture(0.05, 0.05, 0.06, 0.94)
	local border = dialog:CreateTexture(nil, "BORDER")
	border:SetPoint("TOPLEFT", -1, 1)
	border:SetPoint("BOTTOMRIGHT", 1, -1)
	border:SetColorTexture(0.9, 0.76, 0.36, 0.6)
	border:SetDrawLayer("BACKGROUND", -1)

	local title = dialog:CreateFontString(nil, "OVERLAY")
	title:SetFontObject(FontObject("GameFontNormal", "GameFontHighlight"))
	title:SetPoint("TOP", 0, -12)
	title:SetText("Movie UI")

	local text = dialog:CreateFontString(nil, "OVERLAY")
	text:SetFontObject(FontObject("GameFontHighlight", "GameFontNormal"))
	text:SetPoint("TOPLEFT", 16, -34)
	text:SetPoint("TOPRIGHT", -16, -34)
	text:SetJustifyH("CENTER")
	dialog.text = text

	local function Choose(mode)
		local info = dialog.info
		dialog:Hide()
		if not info or not info.id then
			return
		end
		if mode == Frames.MODE_RELEASE then
			local result = Frames:Release(info.id)
			if result == "combat" then
				ns:Print(info.id .. " is no longer managed; it goes back to its addon when combat ends.")
			else
				ns:Print(info.id .. " is no longer managed.")
			end
			lastNote = info.id .. ": " .. tostring(Frames.MODE_LABELS[mode])
			Resume()
			return
		end
		local status, detail = Frames:Set(info.id, mode, info)
		Frames:PrintResult(info.id, mode, status, detail)
		lastNote = string.format("%s: %s (%s)", info.id, tostring(Frames.MODE_LABELS[mode]), tostring(Frames:GetStatusText(info.id)))
		Resume()
	end

	local activeButton = MakeButton(dialog, Frames.MODE_LABELS[Frames.MODE_ACTIVE], 128)
	local hiddenButton = MakeButton(dialog, Frames.MODE_LABELS[Frames.MODE_HIDDEN], 128)
	local releaseButton = MakeButton(dialog, Frames.MODE_LABELS[Frames.MODE_RELEASE], 110)
	local cancelButton = MakeButton(dialog, "Cancel", 80)
	activeButton:SetScript("OnClick", function() Choose(Frames.MODE_ACTIVE) end)
	hiddenButton:SetScript("OnClick", function() Choose(Frames.MODE_HIDDEN) end)
	releaseButton:SetScript("OnClick", function() Choose(Frames.MODE_RELEASE) end)
	cancelButton:SetScript("OnClick", function()
		dialog:Hide()
		Resume()
	end)
	dialog.activeButton, dialog.hiddenButton = activeButton, hiddenButton
	dialog.releaseButton, dialog.cancelButton = releaseButton, cancelButton

	dialog:EnableKeyboard(true)
	if dialog.SetPropagateKeyboardInput then
		dialog:SetPropagateKeyboardInput(true)
	end
	dialog:SetScript("OnKeyDown", function(self, key)
		local escape = key == "ESCAPE"
		if self.SetPropagateKeyboardInput and not InCombatLockdown() then
			self:SetPropagateKeyboardInput(not escape)
		end
		if escape then
			self:Hide()
			Resume()
		end
	end)
end

local function LayoutDialogButtons(showRelease)
	local buttons = { dialog.activeButton, dialog.hiddenButton }
	if showRelease then
		buttons[#buttons + 1] = dialog.releaseButton
		dialog.releaseButton:Show()
	else
		dialog.releaseButton:Hide()
	end
	buttons[#buttons + 1] = dialog.cancelButton
	local total = 0
	for i = 1, #buttons do
		total = total + buttons[i]:GetWidth() + (i > 1 and 6 or 0)
	end
	local x = -total / 2
	for i = 1, #buttons do
		local button = buttons[i]
		button:ClearAllPoints()
		button:SetPoint("BOTTOMLEFT", dialog, "BOTTOM", x, 14)
		x = x + button:GetWidth() + 6
	end
	dialog:SetWidth(math.max(440, total + 32))
end

local function ShowDialog(info)
	if not dialog then
		BuildDialog()
	end
	dialog.info = info
	local managedId, mode = Frames:GetEntryForFrame(info.frame)
	local current = ""
	if managedId then
		current = "\nNow: " .. tostring(Frames.MODE_LABELS[mode])
	end
	dialog.text:SetText(string.format("%s  (%s)%s\n\nShow it:", info.id, tostring(info.addon), current))
	LayoutDialogButtons(managedId ~= nil)
	-- An Escape that closed it last time left propagation off; in combat it could not be turned
	-- back on (HasRestrictions), and every key would be swallowed while the dialog is open.
	if dialog.SetPropagateKeyboardInput and not InCombatLockdown() then
		dialog:SetPropagateKeyboardInput(true)
	end
	dialog:Show()
end

-------------------------------------------------------------------------------
-- Overlay
-------------------------------------------------------------------------------
local function Stop()
	picking = false
	if overlay then
		overlay:Hide()
	end
	candidates = {}
	infoCache = {}
	topIsGame = {}
end

local function ChooseCurrent()
	local frame = candidates[index]
	if not frame then
		return
	end
	local info = Inspect(frame)
	if not info.ok then
		local fallback = info.fallbackInfo
		if fallback and fallback.ok then
			ns:Print(string.format("That frame has no name, so it can't be remembered; using its nearest named parent %s.", fallback.id))
			info = fallback
		else
			ns:Print("Can't manage that frame: " .. tostring(info.reason) .. ". Pick another one, or right click to cancel.")
			return
		end
	end
	Stop()
	ShowDialog(info)
end

local function BuildOverlay()
	overlay = CreateFrame("Frame", nil, UIParent)
	Frames:RegisterOwnFrame(overlay)
	skip[overlay] = true
	overlay:SetAllPoints(UIParent)
	overlay:SetFrameStrata("FULLSCREEN_DIALOG")
	overlay:EnableMouse(true)
	overlay:EnableMouseWheel(true)
	overlay:EnableKeyboard(true)
	if overlay.SetPropagateKeyboardInput then
		overlay:SetPropagateKeyboardInput(true)
	end
	overlay:Hide()

	local tint = overlay:CreateTexture(nil, "BACKGROUND")
	tint:SetAllPoints()
	tint:SetColorTexture(0, 0, 0, 0.12)

	highlight = CreateFrame("Frame", nil, overlay)
	highlight:SetFrameStrata("TOOLTIP")
	local fill = highlight:CreateTexture(nil, "BACKGROUND")
	fill:SetAllPoints()
	fill:SetColorTexture(0.2, 0.7, 1, 0.18)
	local edges = {
		{ "TOPLEFT", "TOPRIGHT", nil, 2 }, { "BOTTOMLEFT", "BOTTOMRIGHT", nil, 2 },
		{ "TOPLEFT", "BOTTOMLEFT", 2, nil }, { "TOPRIGHT", "BOTTOMRIGHT", 2, nil },
	}
	for _, e in ipairs(edges) do
		local t = highlight:CreateTexture(nil, "BORDER")
		t:SetColorTexture(0.3, 0.8, 1, 0.95)
		t:SetPoint(e[1])
		t:SetPoint(e[2])
		if e[3] then t:SetWidth(e[3]) end
		if e[4] then t:SetHeight(e[4]) end
	end
	highlight:Hide()

	tip = CreateFrame("Frame", nil, overlay)
	tip:SetFrameStrata("TOOLTIP")
	tip:SetClampedToScreen(true)
	local tipBg = tip:CreateTexture(nil, "BACKGROUND")
	tipBg:SetAllPoints()
	tipBg:SetColorTexture(0.03, 0.03, 0.04, 0.92)
	tipTitle = tip:CreateFontString(nil, "OVERLAY")
	tipTitle:SetFontObject(FontObject("GameFontNormal", "GameFontHighlight"))
	tipTitle:SetPoint("TOPLEFT", 10, -8)
	tipTitle:SetWidth(TIP_WIDTH - 20)
	tipTitle:SetJustifyH("LEFT")
	tipBody = tip:CreateFontString(nil, "OVERLAY")
	tipBody:SetFontObject(FontObject("GameFontHighlightSmall", "GameFontHighlight"))
	tipBody:SetPoint("TOPLEFT", tipTitle, "BOTTOMLEFT", 0, -4)
	tipBody:SetWidth(TIP_WIDTH - 20)
	tipBody:SetJustifyH("LEFT")
	tip:SetWidth(TIP_WIDTH)

	overlay:SetScript("OnUpdate", function(_, elapsed)
		scanElapsed = scanElapsed + elapsed
		sinceScan = sinceScan + elapsed
		if scanElapsed < SCAN_INTERVAL then
			return
		end
		scanElapsed = 0
		local x, y = GetCursorPosition()
		if x ~= lastX or y ~= lastY or sinceScan >= RESCAN then
			lastX, lastY = x, y
			sinceScan = 0
			Scan()
		end
		UpdateDisplay()
	end)

	overlay:SetScript("OnMouseWheel", function(_, delta)
		local n = #candidates
		if n == 0 then
			return
		end
		-- Wheel down = next (larger) frame, wheel up = previous (smaller).
		index = index - (delta > 0 and 1 or -1)
		if index < 1 then index = n elseif index > n then index = 1 end
		UpdateDisplay()
	end)

	overlay:SetScript("OnMouseUp", function(_, button)
		if button == "RightButton" then
			Stop()
			ns:Print("Picking finished.")
		elseif button == "LeftButton" then
			ChooseCurrent()
		end
	end)

	overlay:SetScript("OnKeyDown", function(self, key)
		local escape = key == "ESCAPE"
		if self.SetPropagateKeyboardInput and not InCombatLockdown() then
			self:SetPropagateKeyboardInput(not escape)
		end
		if escape then
			Stop()
			ns:Print("Picking finished.")
		end
	end)
end

-- Closes the game's Settings window. Returns false if it stayed open (unapplied changes prompt).
local function CloseSettings()
	local panel = SettingsPanel
	if not panel or not panel.IsShown or not panel:IsShown() then
		return true
	end
	if type(panel.Close) == "function" then
		-- What its close button does; true = do not reopen the game menu afterwards.
		pcall(panel.Close, panel, true)
	elseif type(HideUIPanel) == "function" then
		pcall(HideUIPanel, panel)
	end
	return not panel:IsShown()
end

-- Shows the overlay with a clean scan state. The caller checked combat and the master switch.
local function Begin()
	if not overlay then
		BuildOverlay()
	end
	picking = true
	infoCache = {}
	topIsGame = {}
	candidates = {}
	index = 1
	lastX, lastY = nil, nil
	scanElapsed, sinceScan = SCAN_INTERVAL, 0
	if overlay.SetPropagateKeyboardInput then
		overlay:SetPropagateKeyboardInput(true) -- an Escape that ended picking last time turned it off
	end
	overlay:Show()
end

-- After the behaviour dialog closed: pick the next frame. Not in combat (the overlay's keyboard
-- handling can't be set up there) and not while Movie UI is switched off.
Resume = function()
	if picking then
		return
	end
	if InCombatLockdown() then
		ns:Print("Picking stopped: you are in combat.")
		return
	end
	if not Frames or not IsEnabled() or not Frames:IsAvailable() then
		return
	end
	Begin()
end

function P:Start()
	if not Frames or not Query then
		return
	end
	if InCombatLockdown() then
		ns:Print("Frames can't be picked in combat. Try again after combat.")
		return
	end
	if not IsEnabled() or not Frames:IsAvailable() then
		ns:Print("Movie UI is switched off. Switch it on to pick frames.")
		return
	end
	if not CloseSettings() then
		ns:Print("Close the Settings window first (it may be asking about unapplied changes), then pick again.")
		return
	end
	if dialog then
		dialog:Hide()
	end
	lastNote = nil
	Begin()
	ns:Print("Point at another addon's frame. Left click: choose, mouse wheel: cycle overlapping frames. You keep picking until you press Escape or right click.")
end

function P:Stop()
	if picking then
		Stop()
	end
	if dialog then
		dialog:Hide()
	end
end

function P:IsPicking()
	return picking
end

ns:RegisterEvent("PLAYER_REGEN_DISABLED", function()
	if picking then
		Stop()
		ns:Print("Picking cancelled: combat started.")
	end
end)

-- Master switch: switching Movie UI off closes the picker and the dialog.
local module = {}
function module:OnEnable() end
function module:OnDisable()
	P:Stop()
end
ns:RegisterModule("Picker", module)

ns:RegisterSlash("pick", function()
	P:Start()
end, "pick another addon's frame to show only when active, or to hide")
