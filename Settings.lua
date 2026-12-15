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

"Health and mana bars" section (Overhead.lua), same source:
 * Checkbox: Settings.RegisterProxySetting with a boolean, shown with Settings.CreateCheckboxInitializer(setting,
   options, tooltip) (it asserts the variable type is "boolean"). Slider: a number proxy setting shown with
   Settings.CreateSliderInitializer(setting, options, tooltip), options from Settings.CreateSliderOptions(min, max,
   step) with options:SetLabelFormatter(MinimalSliderWithSteppersMixin.Label.Right, fn) for the value text.
   slider:SetParentInitializer(checkbox, predicate) greys the slider out while the checkbox is off.

"When to show" section (ActionBars.lua, DamageMeter.lua, FishingBar.lua): one dropdown per element, built like
the managed frame rows below, backed by the module's GetMode / SetMode.

"Action bar placement" section (BarPlacement.lua): the pet bar checkbox (ActionBars.lua), the placement checkbox,
two buttons that are its children (built like "Add a frame" below) and a percent slider for the background
opacity, built like the overhead height slider.

"Nameplates" section (Plates.lua): three checkboxes built the same way, the second and third children of the
first, then a dropdown for the font and two sliders for its size, on the target and on the others. Those are not
children: the font and the target's size also style the target's health text (Nameplates.lua), which is there with
minimal nameplates off too. The dropdown asks for its
options every time it is shown, so fonts registered by other addons after login are in the list.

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

-- When to show action bars 1 and 2, the damage meter and the fishing bar: one dropdown each.
AddSection(function(newCategory, layout)
	if type(Settings.RegisterProxySetting) ~= "function" or type(Settings.CreateDropdownInitializer) ~= "function"
		or type(Settings.CreateControlTextContainer) ~= "function" then
		return 0
	end
	local function Options()
		local container = Settings.CreateControlTextContainer()
		container:Add(ns.SHOW_ACTIVE, "Only when active", "Shown in combat or with a weapon drawn, hidden otherwise.")
		container:Add(ns.SHOW_NEVER, "Always hidden", "Never shown.")
		container:Add(ns.SHOW_ALWAYS, "Always shown", "Never hidden by Movie UI.")
		return container:GetData()
	end

	local initializers = {}
	local function AddRow(module, variable, label, tooltip, ...)
		if not module then
			return
		end
		local ok, setting = pcall(Settings.RegisterProxySetting, newCategory, variable,
			Settings.VarType and Settings.VarType.String or "string", label, ns.SHOW_ACTIVE,
			function()
				return module:GetMode()
			end,
			function(value)
				module:SetMode(value)
			end)
		if not ok or not setting then
			return
		end
		local okInit, initializer = pcall(Settings.CreateDropdownInitializer, setting, Options, tooltip)
		if not okInit or not initializer then
			return
		end
		if type(initializer.AddSearchTags) == "function" then
			initializer:AddSearchTags(...)
		end
		initializers[#initializers + 1] = initializer
	end

	AddRow(ns.ActionBars, "MOVIEUI_SHOW_ACTION_BARS", "Action bars 1 and 2",
		"When your skills are on screen, and the pet bar with them. Their key bindings work while they are hidden."
		.. "\n\nDragging a spell, Edit Mode and quick keybind mode always show them.", "action bar", "skill", "pet")
	AddRow(ns.DamageMeter, "MOVIEUI_SHOW_DAMAGE_METER", "Damage meter",
		"The game's built-in damage meter. It keeps counting while it is hidden."
		.. "\n\nThe meter's own options still apply: it has to be switched on in the game, and its visibility in Edit Mode can hide it too.",
		"damage", "dps")
	AddRow(ns.FishingBar, "MOVIEUI_SHOW_FISHING_BAR", "Fishing bar",
		"The cast bar while you are fishing. Other casts are not affected.", "fishing", "cast bar")

	if #initializers == 0 then
		return 0
	end
	local added = #initializers
	if type(CreateSettingsListSectionHeaderInitializer) == "function" then
		layout:AddInitializer(CreateSettingsListSectionHeaderInitializer("When to show",
			"Choose when each of these parts of the game's interface is on screen."))
		added = added + 1
	end
	for _, initializer in ipairs(initializers) do
		layout:AddInitializer(initializer)
	end
	return added
end)

-- Where action bars 1, 2 and the pet bar sit and the background behind them (BarPlacement.lua): the pet bar
-- checkbox (ActionBars.lua), the placement checkbox, the move and reset buttons (children of the placement
-- checkbox) and the background opacity slider, in percent.
AddSection(function(newCategory, layout)
	local Placement = ns.BarPlacement
	if not Placement or type(Settings.RegisterProxySetting) ~= "function"
		or type(Settings.CreateCheckboxInitializer) ~= "function" then
		return 0
	end
	local varType = Settings.VarType or {}

	local petCheckbox
	local ActionBars = ns.ActionBars
	if ActionBars then
		local okPet, petSetting = pcall(Settings.RegisterProxySetting, newCategory, "MOVIEUI_SHOW_PET_BAR",
			varType.Boolean or "boolean", "Pet bar", true,
			function()
				return ActionBars:IsPetBarShown()
			end,
			function(value)
				ActionBars:SetPetBarShown(value)
			end)
		if okPet and petSetting then
			local okPetInit, initializer = pcall(Settings.CreateCheckboxInitializer, petSetting, nil,
				"Shows the pet bar on top of action bar 2 while you have a pet, with the same look and the same rule as action bars 1 and 2."
				.. "\n\nSwitch this off to keep the pet bar hidden; its key bindings still work. In combat the change waits until combat ends.")
			if okPetInit and initializer then
				if type(initializer.AddSearchTags) == "function" then
					initializer:AddSearchTags("pet", "action bar")
				end
				petCheckbox = initializer
			end
		end
	end

	local ok, placeSetting = pcall(Settings.RegisterProxySetting, newCategory, "MOVIEUI_PLACE_BARS",
		varType.Boolean or "boolean", "Place the action bars", true,
		function()
			return Placement:IsPlacing()
		end,
		function(value)
			Placement:SetPlacing(value)
		end)
	if not ok or not placeSetting then
		return 0
	end
	local okInit, checkbox = pcall(Settings.CreateCheckboxInitializer, placeSetting, nil,
		"Movie UI puts action bars 1, 2 and the pet bar where you want them: by default centred, a tenth of the screen up from the bottom, with bar 2 on top of bar 1 and the pet bar on top of bar 2."
		.. "\n\nSwitch this off to leave them where Edit Mode puts them. Edit Mode always shows and saves the game's own layout, which is also used while Movie UI is switched off.")
	if not okInit or not checkbox then
		return 0
	end

	local added = 0
	if type(CreateSettingsListSectionHeaderInitializer) == "function" then
		layout:AddInitializer(CreateSettingsListSectionHeaderInitializer("Action bar placement",
			"Where action bars 1, 2 and the pet bar sit while Movie UI is on, and the background behind them."))
		added = added + 1
	end
	if petCheckbox then
		layout:AddInitializer(petCheckbox)
		added = added + 1
	end
	if type(checkbox.AddSearchTags) == "function" then
		checkbox:AddSearchTags("action bar", "move", "position")
	end
	layout:AddInitializer(checkbox)
	added = added + 1

	if type(CreateSettingsButtonInitializer) == "function" then
		local function AddButton(name, text, click, tooltip)
			local okButton, button = pcall(CreateSettingsButtonInitializer, name, text, click, tooltip, true)
			if not okButton or not button then
				return
			end
			if type(button.SetParentInitializer) == "function" then
				pcall(button.SetParentInitializer, button, checkbox, function()
					return Placement:IsPlacing()
				end)
			end
			layout:AddInitializer(button)
			added = added + 1
		end
		AddButton("Move the action bars", "Move", function()
			Placement:Unlock()
		end, "Closes this window and shows the bars with a handle on each: drag one to move it, right click it to put it back. Also /mui move."
			.. "\n\nA bar you haven't moved stays on top of the one below it and moves with it. The pet bar has a handle only while your pet is out.")
		AddButton("Default spot", "Reset", function()
			Placement:ResetPositions()
		end, "Puts all three bars back: centred, a tenth of the screen up from the bottom, stacked bar 1, bar 2, pet bar.")
	end

	if type(Settings.CreateSliderInitializer) == "function" and type(Settings.CreateSliderOptions) == "function" then
		local okSetting, opacitySetting = pcall(Settings.RegisterProxySetting, newCategory, "MOVIEUI_BAR_BACKGROUND",
			varType.Number or "number", "Background opacity", math.floor(ns.defaults.barBackdrop * 100 + 0.5),
			function()
				return math.floor(Placement:GetBackdropOpacity() * 100 + 0.5)
			end,
			function(value)
				Placement:SetBackdropOpacity((tonumber(value) or 0) / 100)
			end)
		if okSetting and opacitySetting then
			local okSlider, slider = pcall(function()
				local options = Settings.CreateSliderOptions(0, 100, 5)
				local labels = MinimalSliderWithSteppersMixin and MinimalSliderWithSteppersMixin.Label
				if labels and labels.Right and type(options.SetLabelFormatter) == "function" then
					options:SetLabelFormatter(labels.Right, function(value)
						return string.format("%d%%", math.floor((tonumber(value) or 0) + 0.5))
					end)
				end
				return Settings.CreateSliderInitializer(opacitySetting, options,
					"How dark the black background behind action bars 1, 2 and the pet bar is. It fades in and out with the bars. 0% shows no background.")
			end)
			if okSlider and slider then
				if type(slider.AddSearchTags) == "function" then
					slider:AddSearchTags("action bar", "background", "opacity")
				end
				layout:AddInitializer(slider)
				added = added + 1
			end
		end
	end
	return added
end)

-- Health and mana bars above the player and the pet (Overhead.lua): the on/off checkbox and the height
-- slider. This section comes before "Other addons' frames", because that one appends rows during the session.
AddSection(function(newCategory, layout)
	local Overhead = ns.Overhead
	if not Overhead or type(Settings.RegisterProxySetting) ~= "function"
		or type(Settings.CreateCheckboxInitializer) ~= "function" then
		return 0
	end
	local varType = Settings.VarType or {}
	local inSetter = false

	local ok, enabledSetting = pcall(Settings.RegisterProxySetting, newCategory, "MOVIEUI_OVERHEAD_ENABLED",
		varType.Boolean or "boolean", "Bars above your character and pet", true,
		function()
			return Overhead:IsOn()
		end,
		function(value)
			inSetter = true
			Overhead:SetOn(value)
			inSetter = false
		end)
	if not ok or not enabledSetting then
		return 0
	end
	local okInit, checkbox = pcall(Settings.CreateCheckboxInitializer, enabledSetting, nil,
		"Shows a health bar and a mana (or rage, energy, focus) bar above your character and above your pet, each only while it is not full."
		.. "\n\nThe game gives your own character no nameplate, so the spot above your head is estimated from the camera distance. Your pet's bars sit just above yours, unless the option below puts them on the pet.")
	if not okInit or not checkbox then
		return 0
	end

	local added = 0
	if type(CreateSettingsListSectionHeaderInitializer) == "function" then
		layout:AddInitializer(CreateSettingsListSectionHeaderInitializer("Health and mana bars",
			"Bars above your character and your pet, shown only while health or mana is not full."))
		added = added + 1
	end
	if type(checkbox.AddSearchTags) == "function" then
		checkbox:AddSearchTags("health", "mana", "pet")
	end
	layout:AddInitializer(checkbox)
	added = added + 1

	-- The pet's bars follow the pet: needs the game's friendly nameplates, which Overhead.lua turns on and puts back.
	local followSetting
	local okFollow, registered = pcall(Settings.RegisterProxySetting, newCategory, "MOVIEUI_OVERHEAD_FOLLOW_PET",
		varType.Boolean or "boolean", "Pet's bars follow your pet", false,
		function()
			return Overhead:IsFollowPet()
		end,
		function(value)
			inSetter = true
			Overhead:SetFollowPet(value)
			inSetter = false
		end)
	if okFollow and registered then
		local okFollowInit, followCheckbox = pcall(Settings.CreateCheckboxInitializer, registered, nil,
			"Puts your pet's bars on your pet instead of above your own bars."
			.. "\n\nThis turns on the game's friendly nameplates, the only way to know where your pet is on screen. Other friendly players and their pets get nameplates too, and your pet's nameplate shows its health all the time, so only the mana or focus bar is added under it."
			.. "\n\nSwitching this off puts the nameplate options back as they were. In combat the change waits until combat ends.")
		if okFollowInit and followCheckbox then
			followSetting = registered
			if type(followCheckbox.SetParentInitializer) == "function" then
				pcall(followCheckbox.SetParentInitializer, followCheckbox, checkbox, function()
					return Overhead:IsOn()
				end)
			end
			if type(followCheckbox.AddSearchTags) == "function" then
				followCheckbox:AddSearchTags("pet", "nameplate")
			end
			layout:AddInitializer(followCheckbox)
			added = added + 1
		end
	end

	-- /mui bars changed a setting: let the checkboxes show it.
	Overhead:SetChangedCallback(function()
		if inSetter then
			return
		end
		if type(enabledSetting.NotifyUpdate) == "function" then
			pcall(enabledSetting.NotifyUpdate, enabledSetting)
		end
		if followSetting and type(followSetting.NotifyUpdate) == "function" then
			pcall(followSetting.NotifyUpdate, followSetting)
		end
	end)

	-- The slider works in tenths of a yard, so its steps are whole numbers.
	if type(Settings.CreateSliderInitializer) == "function" and type(Settings.CreateSliderOptions) == "function" then
		local okSetting, heightSetting = pcall(Settings.RegisterProxySetting, newCategory, "MOVIEUI_OVERHEAD_HEIGHT",
			varType.Number or "number", "Height above your head", math.floor(Overhead.DEFAULT_HEIGHT * 10 + 0.5),
			function()
				return math.floor(Overhead:GetHeight() * 10 + 0.5)
			end,
			function(value)
				Overhead:SetHeight((tonumber(value) or 0) / 10)
			end)
		if okSetting and heightSetting then
			local okSlider, slider = pcall(function()
				local options = Settings.CreateSliderOptions(Overhead.MIN_HEIGHT * 10, Overhead.MAX_HEIGHT * 10, 1)
				local labels = MinimalSliderWithSteppersMixin and MinimalSliderWithSteppersMixin.Label
				if labels and labels.Right and type(options.SetLabelFormatter) == "function" then
					options:SetLabelFormatter(labels.Right, function(value)
						return string.format("%.1f", (tonumber(value) or 0) / 10)
					end)
				end
				return Settings.CreateSliderInitializer(heightSetting, options,
					"Moves your own bars up or down. Raise it if they cover your character (a tall race, a mount), lower it if they float too high.")
			end)
			if okSlider and slider then
				if type(slider.SetParentInitializer) == "function" then
					pcall(slider.SetParentInitializer, slider, checkbox, function()
						return Overhead:IsOn()
					end)
				end
				layout:AddInitializer(slider)
				added = added + 1
			end
		end
	end
	return added
end)

-- Minimal nameplates (Plates.lua): the on/off checkbox, its two options, and the font. Also before "Other addons'
-- frames", for the same reason.
AddSection(function(newCategory, layout)
	local Plates = ns.Plates
	if not Plates or type(Settings.RegisterProxySetting) ~= "function"
		or type(Settings.CreateCheckboxInitializer) ~= "function" then
		return 0
	end
	local varType = Settings.VarType or {}
	local inSetter = false

	local ok, enabledSetting = pcall(Settings.RegisterProxySetting, newCategory, "MOVIEUI_PLATES_ENABLED",
		varType.Boolean or "boolean", "Minimal nameplates", true,
		function()
			return Plates:IsOn()
		end,
		function(value)
			inSetter = true
			Plates:SetOn(value)
			inSetter = false
		end)
	if not ok or not enabledSetting then
		return 0
	end
	local okInit, checkbox = pcall(Settings.CreateCheckboxInitializer, enabledSetting, nil,
		"Replaces the look of the game's nameplates with a thin health bar and the name above it, like the bars above your character."
		.. "\n\nYour target's nameplate also shows its level and a faint outline. A cast shows as a thinner bar underneath, and a raid target marker beside the bar."
		.. "\n\nBuffs, debuffs and elite or quest icons are not shown on these nameplates (your target's buffs and your debuffs on it still are). Clicking a nameplate still targets. Switch this off to get the game's own nameplates back.")
	if not okInit or not checkbox then
		return 0
	end

	local added = 0
	if type(CreateSettingsListSectionHeaderInitializer) == "function" then
		layout:AddInitializer(CreateSettingsListSectionHeaderInitializer("Nameplates",
			"Thin, plain nameplates in the look of the bars above your character."))
		added = added + 1
	end
	if type(checkbox.AddSearchTags) == "function" then
		checkbox:AddSearchTags("nameplate", "health", "target")
	end
	layout:AddInitializer(checkbox)
	added = added + 1

	local hideFullSetting
	local okFull, registered = pcall(Settings.RegisterProxySetting, newCategory, "MOVIEUI_PLATES_HIDE_FULL",
		varType.Boolean or "boolean", "Hide health bars at full health", true,
		function()
			return Plates:IsHideFull()
		end,
		function(value)
			inSetter = true
			Plates:SetHideFull(value)
			inSetter = false
		end)
	if okFull and registered then
		local okFullInit, fullCheckbox = pcall(Settings.CreateCheckboxInitializer, registered, nil,
			"A nameplate at full health shows only the name; its health bar appears once it is hurt. Your target's bar always shows."
			.. "\n\nSwitch this off to show every health bar all the time.")
		if okFullInit and fullCheckbox then
			hideFullSetting = registered
			if type(fullCheckbox.SetParentInitializer) == "function" then
				pcall(fullCheckbox.SetParentInitializer, fullCheckbox, checkbox, function()
					return Plates:IsOn()
				end)
			end
			if type(fullCheckbox.AddSearchTags) == "function" then
				fullCheckbox:AddSearchTags("nameplate", "health")
			end
			layout:AddInitializer(fullCheckbox)
			added = added + 1
		end
	end

	local hideNamesSetting
	local okNames, registeredNames = pcall(Settings.RegisterProxySetting, newCategory, "MOVIEUI_PLATES_HIDE_NAMES",
		varType.Boolean or "boolean", "Hide the game's floating names", false,
		function()
			return Plates:IsHideNames()
		end,
		function(value)
			inSetter = true
			Plates:SetHideNames(value)
			inSetter = false
		end)
	if okNames and registeredNames then
		local okNamesInit, namesCheckbox = pcall(Settings.CreateCheckboxInitializer, registeredNames, nil,
			"Where a unit has no nameplate (too far away, or a kind of unit whose nameplates are off) the game draws its own name above it. That text is not a nameplate and cannot be restyled, so it stands out next to the minimal nameplates."
			.. "\n\nThis switches those names off while minimal nameplates are on, and puts them back as you had them when it is off. Units without a nameplate then show no name: to name friendly players or NPCs, turn on their nameplates in the game's Nameplates options."
			.. "\n\nYour own name is not changed.")
		if okNamesInit and namesCheckbox then
			hideNamesSetting = registeredNames
			if type(namesCheckbox.SetParentInitializer) == "function" then
				pcall(namesCheckbox.SetParentInitializer, namesCheckbox, checkbox, function()
					return Plates:IsOn()
				end)
			end
			if type(namesCheckbox.AddSearchTags) == "function" then
				namesCheckbox:AddSearchTags("nameplate", "name")
			end
			layout:AddInitializer(namesCheckbox)
			added = added + 1
		end
	end

	if type(Settings.CreateDropdownInitializer) == "function" and type(Settings.CreateControlTextContainer) == "function" then
		local okFont, fontSetting = pcall(Settings.RegisterProxySetting, newCategory, "MOVIEUI_PLATES_FONT",
			varType.String or "string", "Nameplate font", Plates.FONT_DEFAULT,
			function()
				return Plates:GetFont()
			end,
			function(value)
				Plates:SetFont(value)
			end)
		if okFont and fontSetting then
			local function FontOptions()
				local container = Settings.CreateControlTextContainer()
				container:Add(Plates.FONT_DEFAULT, "Game default")
				local names, known = Plates:GetFontNames()
				for _, name in ipairs(names) do
					container:Add(name, known[name] and name or (name .. " (not available)"))
				end
				return container:GetData()
			end
			local okDropdown, dropdown = pcall(Settings.CreateDropdownInitializer, fontSetting, FontOptions,
				"The font of the names, levels and spell names on the minimal nameplates, and of your target's health text and stack counts."
				.. "\n\nFonts that your other addons share are in the list too. If the addon a font comes from is gone, the game's default font is used.")
			if okDropdown and dropdown then
				if type(dropdown.AddSearchTags) == "function" then
					dropdown:AddSearchTags("nameplate", "font", "text")
				end
				layout:AddInitializer(dropdown)
				added = added + 1
			end
		end
	end

	if type(Settings.CreateSliderInitializer) == "function" and type(Settings.CreateSliderOptions) == "function" then
		local function AddSizeSlider(variable, label, tooltip, get, set)
			local okSize, sizeSetting = pcall(Settings.RegisterProxySetting, newCategory, variable,
				varType.Number or "number", label, ns.defaults.plates.fontSize, get, set)
			if not okSize or not sizeSetting then
				return
			end
			local okSlider, slider = pcall(function()
				local options = Settings.CreateSliderOptions(Plates.MIN_FONT_SIZE, Plates.MAX_FONT_SIZE, 1)
				local labels = MinimalSliderWithSteppersMixin and MinimalSliderWithSteppersMixin.Label
				if labels and labels.Right and type(options.SetLabelFormatter) == "function" then
					options:SetLabelFormatter(labels.Right, function(value)
						return string.format("%d", math.floor((tonumber(value) or 0) + 0.5))
					end)
				end
				return Settings.CreateSliderInitializer(sizeSetting, options, tooltip)
			end)
			if okSlider and slider then
				if type(slider.AddSearchTags) == "function" then
					slider:AddSearchTags("nameplate", "font", "text", "size", "target")
				end
				layout:AddInitializer(slider)
				added = added + 1
			end
		end

		AddSizeSlider("MOVIEUI_PLATES_TARGET_FONT_SIZE", "Font size on your target",
			"The size of the name and level on your target's minimal nameplate, and of its health text. The spell name under the cast bar is one size smaller.",
			function()
				return Plates:GetTargetFontSize()
			end,
			function(value)
				Plates:SetTargetFontSize(value)
			end)
		AddSizeSlider("MOVIEUI_PLATES_FONT_SIZE", "Font size on other nameplates",
			"The size of the names on the minimal nameplates of everyone but your target. Spell names under the cast bar are one size smaller.",
			function()
				return Plates:GetFontSize()
			end,
			function(value)
				Plates:SetFontSize(value)
			end)
	end

	-- /mui plates changed a setting: let the checkboxes show it.
	Plates:SetChangedCallback(function()
		if inSetter then
			return
		end
		if type(enabledSetting.NotifyUpdate) == "function" then
			pcall(enabledSetting.NotifyUpdate, enabledSetting)
		end
		if hideFullSetting and type(hideFullSetting.NotifyUpdate) == "function" then
			pcall(hideFullSetting.NotifyUpdate, hideFullSetting)
		end
		if hideNamesSetting and type(hideNamesSetting.NotifyUpdate) == "function" then
			pcall(hideNamesSetting.NotifyUpdate, hideNamesSetting)
		end
	end)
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
