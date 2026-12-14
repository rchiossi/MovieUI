local ADDON, ns = ...

--[[ Settings.lua : the "Movie UI" page on the AddOns tab of the game's Settings window.

The page holds the addon's keybindings (Bindings.xml) as real keybinding rows, then the managed frames.
It is registered at login whether Movie UI is switched on or off.

How it is built, checked against the wow-ui-source "forever" branch (1.60.1 / game type camelot):
 * Settings.RegisterVerticalLayoutCategory(name) returns (category, layout). Settings.RegisterAddOnCategory
   puts the category on the AddOns tab. Both go through SettingsInbound's attribute delegate, a plain
   frame (not protected), so Blizzard creates the category securely and this works in combat too.
 * Rows come from CreateKeybindingEntryInitializer(bindingIndex, true) (Blizzard_Keybindings.lua) added
   with layout:AddInitializer, with GetBindingName(action) as a search tag. That is exactly how
   Blizzard puts keybinding rows outside the Keybindings page (Controls.lua: INTERACTTARGET; ActionBars.lua).
   The row template (KeyBindingFrameBindingTemplate) only needs data.bindingIndex from
   C_KeyBindings.GetBindingIndex(action). Listening, the input blocker and the status text are handled by
   the global KeybindListener and SettingsPanel callbacks, for any category. Bindings are saved by
   SettingsPanel itself (Commit -> SaveBindings on Close/Apply, and SaveBindings in OnHide), so the rows
   save exactly like the ones on the Keybindings page.
 * Taint: the list initializes every row through securecallfunction, so Blizzard's own rows stay secure.
   Our rows run tainted (their data comes from addon code), so a rebind made on this page calls
   SetBinding from addon code. That is fine out of combat; rebind out of combat.

"Other addons' frames" section (Frames.lua / Picker.lua), same source:
 * Header: CreateSettingsListSectionHeaderInitializer(name, tooltip). Button: CreateSettingsButtonInitializer(
   name, buttonText, buttonClick, tooltip, addSearchTags) (Blizzard_SettingControls.lua; addSearchTags must
   not be nil). The click calls ns.Picker:Start(), which closes the Settings window first.
 * One row per managed frame: Settings.RegisterProxySetting(category, variable, "string", label, default,
   get, set) (Blizzard_Settings.lua -> SettingsInbound.CreateProxySetting) backed by Frames.lua, shown with
   Settings.CreateDropdownInitializer(setting, optionsFunc, tooltip) whose options come from
   Settings.CreateControlTextContainer(). A proxy setting has no commit flags, so SettingMixin:SetValue applies
   at once (no Apply button). Variables can be registered only once per session
   (SettingsPanelMixin:RegisterSetting errors on a repeat), so each identifier gets one row for the session.
 * Live rows: the vertical layout is a plain list (SettingsVerticalLayoutMixin:AddInitializer) that
   SettingsPanel re-reads every time the category is displayed, and SettingsListMixin:RepairDisplay re-checks
   each initializer's shown predicates (AddShownPredicate) and inserts newly shown ones. Rows for frames picked
   during the session are appended later, and each row is shown only while its frame is managed. Choosing
   "Leave alone" triggers the setting's value-changed path, which calls SettingsInbound.RepairDisplay, so the
   row disappears at once; changes from elsewhere call it too while the panel is open.

To add more controls later, add another AddSection(function(category, layout) ... end) below. Each
builder returns how many elements it added; the page is registered only if something was added.
If any part of the Settings API is missing, nothing is registered and nothing errors.
]]

local M = {}

local CATEGORY_NAME = "Movie UI"

-- Keybinding actions from Bindings.xml, in display order.
local BINDINGS = { "MOVIEUI_TOGGLE", "MOVIEUI_TOGGLECHAT", "MOVIEUI_TOGGLEOBJECTIVES" }

local category      -- the registered category, nil until registration worked
local sections = {} -- page builders, in display order

local function AddSection(builder)
	sections[#sections + 1] = builder
end

-------------------------------------------------------------------------------
-- Sections
-------------------------------------------------------------------------------
AddSection(function(_, layout)
	local getIndex = C_KeyBindings and C_KeyBindings.GetBindingIndex
	if type(getIndex) ~= "function" or type(CreateKeybindingEntryInitializer) ~= "function" then
		return 0
	end
	local added = 0
	for _, action in ipairs(BINDINGS) do
		local bindingIndex = getIndex(action) -- nil if Bindings.xml did not load
		if bindingIndex then
			local initializer = CreateKeybindingEntryInitializer(bindingIndex, true)
			if initializer then
				if type(initializer.AddSearchTags) == "function" and type(GetBindingName) == "function" then
					initializer:AddSearchTags(GetBindingName(action))
				end
				layout:AddInitializer(initializer)
				added = added + 1
			end
		end
	end
	return added
end)

-- Other addons' frames: the picker button and one dropdown row per managed frame.
AddSection(function(newCategory, layout)
	local Frames, Picker = ns.Frames, ns.Picker
	if not Frames or not Picker or type(Settings.RegisterProxySetting) ~= "function"
		or type(Settings.CreateDropdownInitializer) ~= "function"
		or type(Settings.CreateControlTextContainer) ~= "function" then
		return 0
	end
	local added = 0

	if type(CreateSettingsListSectionHeaderInitializer) == "function" then
		layout:AddInitializer(CreateSettingsListSectionHeaderInitializer("Other addons' frames",
			"Put frames of other addons under Movie UI's rule: shown only in combat or with a weapon drawn, or always hidden."))
		added = added + 1
	end
	if type(CreateSettingsButtonInitializer) == "function" then
		local button = CreateSettingsButtonInitializer("Add a frame", "Pick a frame", function()
			Picker:Start()
		end, "Closes this window, then click another addon's frame on screen (mouse wheel cycles overlapping frames). Also /mui pick.", true)
		layout:AddInitializer(button)
		added = added + 1
	end

	local function Options()
		local container = Settings.CreateControlTextContainer()
		container:Add(Frames.MODE_ACTIVE, Frames.MODE_LABELS[Frames.MODE_ACTIVE],
			"Fades in in combat or with a weapon drawn, and goes away when idle.")
		container:Add(Frames.MODE_HIDDEN, Frames.MODE_LABELS[Frames.MODE_HIDDEN], "Never shown.")
		container:Add(Frames.MODE_RELEASE, Frames.MODE_LABELS[Frames.MODE_RELEASE],
			"Stop managing it, give it back to its addon and remove it from this list.")
		return container:GetData()
	end

	local rows = {}         -- id -> setting, one per identifier for the whole session
	local inSetter = false

	local function AddRow(id)
		if rows[id] then
			return true
		end
		local function Get()
			return Frames:GetMode(id) or Frames.MODE_RELEASE
		end
		local function Set(value)
			-- "Defaults" (this page or All Settings) applies the default to every registered row,
			-- including rows of released frames: that is not a choice for this frame, so ignore it
			-- and let the row show the real value again.
			if SettingsPanel and type(SettingsPanel.CheckIsSettingDefaults) == "function"
				and SettingsPanel:CheckIsSettingDefaults() then
				if C_Timer and C_Timer.After then
					C_Timer.After(0, function()
						local row = rows[id]
						if row and type(row.NotifyUpdate) == "function" then
							pcall(row.NotifyUpdate, row)
						end
					end)
				end
				return
			end
			inSetter = true
			if value == Frames.MODE_RELEASE then
				Frames:Release(id)
			else
				local status, detail = Frames:Set(id, value)
				if status ~= "managed" then
					Frames:PrintResult(id, value, status, detail)
				end
			end
			inSetter = false
		end
		local ok, setting = pcall(Settings.RegisterProxySetting, newCategory, "MOVIEUI_FRAME_" .. id,
			Settings.VarType and Settings.VarType.String or "string", Frames:GetLabel(id), Frames.MODE_ACTIVE, Get, Set)
		if not ok or not setting then
			return false
		end
		local okInit, initializer = pcall(Settings.CreateDropdownInitializer, setting, Options, function()
			return "Frame: " .. id .. "\nStatus: " .. Frames:GetStatusText(id)
		end)
		if not okInit or not initializer then
			return false
		end
		if type(initializer.AddShownPredicate) == "function" then
			initializer:AddShownPredicate(function()
				return Frames:GetMode(id) ~= nil
			end)
		end
		if type(initializer.AddSearchTags) == "function" then
			initializer:AddSearchTags(id)
		end
		layout:AddInitializer(initializer)
		rows[id] = setting
		return true
	end

	for _, item in ipairs(Frames:List()) do
		if AddRow(item.id) then
			added = added + 1
		end
	end

	-- Frames picked or changed later in the session (picker, slash commands, status changes).
	Frames:RegisterCallback(function(id)
		if id and Frames:GetMode(id) then
			AddRow(id)
		end
		if not inSetter and id and rows[id] and type(rows[id].NotifyUpdate) == "function" then
			pcall(rows[id].NotifyUpdate, rows[id])
		end
		if SettingsPanel and SettingsPanel.IsShown and SettingsPanel:IsShown()
			and SettingsInbound and type(SettingsInbound.RepairDisplay) == "function" then
			pcall(SettingsInbound.RepairDisplay)
		end
	end)
	return added
end)

-------------------------------------------------------------------------------
-- Registration
-------------------------------------------------------------------------------
local function Register()
	if category or type(Settings) ~= "table"
		or type(Settings.RegisterVerticalLayoutCategory) ~= "function"
		or type(Settings.RegisterAddOnCategory) ~= "function" then
		return
	end

	local newCategory, layout = Settings.RegisterVerticalLayoutCategory(CATEGORY_NAME)
	if not newCategory or not layout or type(layout.AddInitializer) ~= "function" then
		return
	end

	local count = 0
	for i = 1, #sections do
		count = count + (tonumber(sections[i](newCategory, layout)) or 0)
	end
	if count == 0 then
		return -- nothing to show: leave the unregistered category unused
	end

	Settings.RegisterAddOnCategory(newCategory)
	category = newCategory
end

local function OpenPage()
	if not category or type(category.GetID) ~= "function"
		or type(Settings) ~= "table" or type(Settings.OpenToCategory) ~= "function" then
		ns:Print("The settings page is not available on this client.")
		return
	end
	-- Settings.OpenToCategory calls C_SettingsUtil.OpenSettingsPanel, which the API docs mark
	-- HasRestrictions without saying which. To be safe, addon code does not call it in combat.
	if InCombatLockdown() then
		ns:Print("The settings can't be opened from a command in combat. Try again after combat.")
		return
	end
	Settings.OpenToCategory(category:GetID())
end

function M:OnEnable()
	Register()
end

ns:RegisterModule("Settings", M)
-- Switched off at login, OnEnable does not run; the page (with the Toggle Movie UI binding row)
-- must exist anyway. Runs after Core's and Frames.lua's PLAYER_LOGIN handlers; no-op if registered.
ns:RegisterEvent("PLAYER_LOGIN", Register)
ns:RegisterSlash("config", OpenPage, "open the Movie UI page in the game's Settings")
