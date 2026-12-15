-- Movie UI: target info on the target's nameplate.
--
-- The target frame is hidden for good, so the target's power, health text and auras are shown at its nameplate:
-- one addon-owned overlay frame, attached to C_NamePlate.GetNamePlateForUnit("target") and moved whenever the
-- target or the visible plates change. Blizzard's nameplate itself is left alone (no fields written, no functions
-- replaced, no reskin); the overlay is only parented to the plate's UnitFrame (so it scales, fades and hides with
-- it) and anchored to its health bar.
--
-- What WoW Forever's nameplate already shows (Gethe/wow-ui-source, branch "forever", Blizzard_NamePlates):
--   * UnitFrame.HealthBarsContainer.healthBar, a health bar: kept as is.
--   * health text on that bar only when the CVar bitfield "nameplateInfoDisplay" has CurrentHealthPercent (1) or
--     CurrentHealthValue (2) set: our text is shown in "auto" mode only when neither is.
--   * the player's own debuffs on enemies (AurasFrame.DebuffListFrame) when "nameplateEnemyNpcAuraDisplay" /
--     "nameplateEnemyPlayerAuraDisplay" has Debuffs (2) set: our debuff row is off in "auto" mode when it is.
--   * buffs on enemies only when stealable or "important": our buff row shows all HELPFUL auras.
--   * no power bar.
-- With minimal nameplates on (Plates.lua) Blizzard's plate is invisible and the health bar on it is Movie UI's own
-- (ns.Plates:GetBar(plate)): the overlay is parented to that plate frame and anchored to that bar, the health text
-- goes beside the thin bar, the aura rows go above our name, and the "auto" modes show the health text and the
-- player's debuffs, since nothing of Blizzard's is visible. With minimal nameplates off nothing here changes.
-- The texts use the font chosen for the nameplates (Plates.lua: ApplyFont), with minimal nameplates on or off. The
-- health text also follows the size chosen for the target; the stack counts keep theirs, as they have to fit the icons.
-- Secret values (WoW Forever: target health, power and auras are secret in combat): values only ever go into
-- widget setters (StatusBar, FontString:SetFormattedText, Texture:SetTexture, Cooldown), never into Lua
-- comparisons or arithmetic, unless issecretvalue says they are plain.

local ADDON, ns = ...

local M = {}

ns.defaults.nameplates = {
	enabled = true,
	manageCVars = true,   -- make sure enemy nameplates are on (nameplateShowEnemies) out of combat at login
	healthText = "auto",  -- "auto" (only if Blizzard's plate shows no health text), "always", "never"
	showBuffs = true,
	maxBuffs = 8,
	myDebuffs = "auto",   -- "auto" (only if Blizzard's plate does not show them), "always", "never"
	maxDebuffs = 8,
	iconSize = 16,
	iconSpacing = 2,
	powerBarHeight = 3,
}

local UNIT = "target"
local WHITE = "Interface\\Buttons\\WHITE8X8"
local FALLBACK_LEVEL = 200
local FALLBACK_WIDTH, FALLBACK_HEIGHT = 110, 6
local COUNT_FONT_SIZE = 8
local DEFAULT_POWER_COLOR = { r = 0.25, g = 0.5, b = 1 }

-------------------------------------------------------------------------------
-- Secret-safe helpers
-------------------------------------------------------------------------------

local function isSecret(v)
	if type(issecretvalue) ~= "function" then
		return false
	end
	local ok, r = pcall(issecretvalue, v)
	if not ok then
		return true
	end
	return r == true
end

-- v if it is a plain value, else nil.
local function plain(v)
	if v == nil or isSecret(v) then
		return nil
	end
	return v
end

local function plainNumber(v)
	v = plain(v)
	if type(v) == "number" then
		return v
	end
	return nil
end

-- A plain value returned by fn(...), or nil if fn is missing, errors or returns a secret.
local function read(fn, ...)
	if type(fn) ~= "function" then
		return nil
	end
	local ok, v = pcall(fn, ...)
	if not ok then
		return nil
	end
	return plain(v)
end

-- A field of a (Blizzard) table, read without writing anything; nil if it errors or is secret.
local function field(t, key)
	if type(t) ~= "table" then
		return nil
	end
	local ok, v = pcall(function()
		return t[key]
	end)
	if not ok then
		return nil
	end
	return plain(v)
end

local function forbidden(frame)
	if type(frame) ~= "table" then
		return true
	end
	if type(frame.IsForbidden) ~= "function" then
		return false
	end
	local ok, r = pcall(frame.IsForbidden, frame)
	if not ok or isSecret(r) then
		return true
	end
	return r == true
end

local function shown(region)
	if type(region) ~= "table" or type(region.IsShown) ~= "function" then
		return false
	end
	return read(region.IsShown, region) == true
end

local function db()
	return ns.db and ns.db.nameplates or ns.defaults.nameplates
end

-------------------------------------------------------------------------------
-- CVars
-------------------------------------------------------------------------------

local function getCVar(name)
	if C_CVar and C_CVar.GetCVar then
		local ok, v = pcall(C_CVar.GetCVar, name)
		if ok then
			return plain(v)
		end
	end
	if GetCVar then
		local ok, v = pcall(GetCVar, name)
		if ok then
			return plain(v)
		end
	end
	return nil
end

local function setCVar(name, value)
	if C_CVar and C_CVar.SetCVar then
		local ok = pcall(C_CVar.SetCVar, name, value)
		if ok then
			return true
		end
	end
	if SetCVar then
		return (pcall(SetCVar, name, value))
	end
	return false
end

-- One bit of a bitfield CVar (index = the Enum value, 1-based as Blizzard passes it). nil if unknown.
local function cvarBit(name, index)
	local registry = CVarCallbackRegistry
	if type(registry) == "table" and type(registry.GetCVarBitfieldIndex) == "function" then
		local ok, v = pcall(registry.GetCVarBitfieldIndex, registry, name, index)
		if ok and type(plain(v)) == "boolean" then
			return v
		end
	end
	if C_CVar and C_CVar.GetCVarBitfield then
		local ok, v = pcall(C_CVar.GetCVarBitfield, name, index)
		if ok and type(plain(v)) == "boolean" then
			return v
		end
	end
	return nil
end

local function enumValue(enumName, key, fallback)
	local e = Enum and Enum[enumName]
	local v = e and plainNumber(e[key])
	return v or fallback
end

local cvarNoticePrinted = false

local function ensureEnemyPlates()
	local s = db()
	-- Queued out of combat by start(): re-check the switch when it runs.
	if not (s.enabled and s.manageCVars) or not ns:IsEnabled() then
		return
	end
	local current = getCVar("nameplateShowEnemies")
	if current == nil or current == "1" then
		return -- unknown CVar on this client, or already on
	end
	if setCVar("nameplateShowEnemies", "1") and not cvarNoticePrinted then
		cvarNoticePrinted = true
		ns:Print("turned on enemy nameplates (target info is shown there). /mui nameplates turns this module off.")
	end
end

-------------------------------------------------------------------------------
-- What Blizzard's plate already shows
-------------------------------------------------------------------------------

local function blizzardShowsHealthText()
	local name = "nameplateInfoDisplay"
	local percent = cvarBit(name, enumValue("NamePlateInfoDisplay", "CurrentHealthPercent", 1))
	local value = cvarBit(name, enumValue("NamePlateInfoDisplay", "CurrentHealthValue", 2))
	if percent == nil and value == nil then
		return nil -- unknown: this client has no such setting
	end
	return percent == true or value == true
end

-- Whether Blizzard's plate shows the player's debuffs on the target; nil if unknown.
local function blizzardShowsMyDebuffs()
	local canAttack = read(UnitCanAttack, "player", UNIT)
	local isPlayer = read(UnitIsPlayer, UNIT)
	if canAttack == false then
		if isPlayer == true then
			return cvarBit("nameplateFriendlyPlayerAuraDisplay",
				enumValue("NamePlateFriendlyPlayerAuraDisplay", "Debuffs", 2))
		end
		local v = getCVar("nameplateShowDebuffsOnFriendly")
		if v == nil then
			return nil
		end
		return v ~= "0"
	end
	if isPlayer == true then
		return cvarBit("nameplateEnemyPlayerAuraDisplay", enumValue("NamePlateEnemyPlayerAuraDisplay", "Debuffs", 2))
	end
	return cvarBit("nameplateEnemyNpcAuraDisplay", enumValue("NamePlateEnemyNpcAuraDisplay", "Debuffs", 2))
end

-------------------------------------------------------------------------------
-- Frames
-------------------------------------------------------------------------------

local overlay, powerBar, powerBg, healthText, fallbackHealth
local debuffRow, buffRow
local active = false      -- module switched on and supported
local supported = false
local currentPlate, currentHost, currentHealthBar, currentRowAnchor
local currentMinimal = false -- the plate is drawn by Plates.lua: currentHost and currentHealthBar are Movie UI's
local currentName            -- our name above that bar
local showHealthText, showDebuffs = false, false
local lastHasPower = nil  -- last plain answer for the current target

local function createIcon(row)
	local f = CreateFrame("Frame", nil, row)
	f:EnableMouse(false)

	local border = f:CreateTexture(nil, "BACKGROUND")
	border:SetPoint("TOPLEFT", -1, 1)
	border:SetPoint("BOTTOMRIGHT", 1, -1)
	border:SetColorTexture(0, 0, 0, 0.6)

	local icon = f:CreateTexture(nil, "ARTWORK")
	icon:SetAllPoints()
	icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
	f.icon = icon

	local ok, cd = pcall(CreateFrame, "Cooldown", nil, f, "CooldownFrameTemplate")
	if not ok or not cd then
		cd = CreateFrame("Cooldown", nil, f)
	end
	cd:SetAllPoints(icon)
	if cd.SetDrawEdge then cd:SetDrawEdge(false) end
	if cd.SetReverse then cd:SetReverse(true) end
	if cd.SetHideCountdownNumbers then cd:SetHideCountdownNumbers(true) end
	if cd.EnableMouse then cd:EnableMouse(false) end
	f.cooldown = cd

	-- Above the swipe.
	local textHolder = CreateFrame("Frame", nil, f)
	textHolder:SetAllPoints()
	textHolder:SetFrameLevel(cd:GetFrameLevel() + 2)
	local count = textHolder:CreateFontString(nil, "OVERLAY")
	ns.Plates:ApplyFont(count, COUNT_FONT_SIZE)
	count:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 2, -1)
	count:SetJustifyH("RIGHT")
	f.count = count

	f:Hide()
	return f
end

local function createRow()
	local row = CreateFrame("Frame", nil, overlay)
	row:SetSize(1, 1)
	row.icons = {}
	row:Hide()
	return row
end

local function createFrames()
	if overlay then
		return
	end
	overlay = CreateFrame("Frame", nil, UIParent)
	overlay:EnableMouse(false)
	overlay:Hide()

	powerBar = CreateFrame("StatusBar", nil, overlay)
	powerBar:SetStatusBarTexture(WHITE)
	powerBar:SetMinMaxValues(0, 1)
	powerBar:SetValue(0)
	powerBg = powerBar:CreateTexture(nil, "BACKGROUND")
	powerBg:SetPoint("TOPLEFT", -1, 1)
	powerBg:SetPoint("BOTTOMRIGHT", 1, -1)
	powerBg:SetColorTexture(0, 0, 0, 0.55)
	powerBar:Hide()

	-- Only used if the plate has no health bar we can find (not the case on WoW Forever's own plates).
	fallbackHealth = CreateFrame("StatusBar", nil, overlay)
	fallbackHealth:SetStatusBarTexture(WHITE)
	fallbackHealth:SetStatusBarColor(0.8, 0.15, 0.15)
	fallbackHealth:SetAllPoints(overlay)
	local fbBg = fallbackHealth:CreateTexture(nil, "BACKGROUND")
	fbBg:SetAllPoints()
	fbBg:SetColorTexture(0, 0, 0, 0.55)
	fallbackHealth:Hide()

	local textHolder = CreateFrame("Frame", nil, overlay)
	textHolder:SetAllPoints(overlay)
	textHolder:SetFrameLevel(overlay:GetFrameLevel() + 5)
	healthText = textHolder:CreateFontString(nil, "OVERLAY")
	ns.Plates:ApplyFont(healthText, ns.Plates:GetTargetFontSize())
	healthText:SetPoint("RIGHT", overlay, "RIGHT", -3, 0)
	healthText:SetJustifyH("RIGHT")
	healthText:Hide()
	overlay.textHolder = textHolder

	debuffRow = createRow()
	buffRow = createRow()

	-- The font or a size was changed on the settings page. Registered once: the frames are made only once.
	ns.Plates:RegisterFontCallback(function()
		ns.Plates:ApplyFont(healthText, ns.Plates:GetTargetFontSize())
		for _, row in ipairs({ debuffRow, buffRow }) do
			for _, icon in ipairs(row.icons) do
				ns.Plates:ApplyFont(icon.count, COUNT_FONT_SIZE)
			end
		end
	end)
end

-------------------------------------------------------------------------------
-- Plate lookup
-------------------------------------------------------------------------------

local function targetPlate()
	if not (C_NamePlate and C_NamePlate.GetNamePlateForUnit) then
		return nil
	end
	local okExists, exists = pcall(UnitExists, UNIT)
	if not okExists or (not isSecret(exists) and not exists) then
		return nil
	end
	local ok, plate = pcall(C_NamePlate.GetNamePlateForUnit, UNIT)
	if not ok or type(plate) ~= "table" or isSecret(plate) or forbidden(plate) then
		return nil
	end
	-- Minimal nameplates just let go of this plate: it is going away (see refreshSoon).
	local plates = ns.Plates
	if plates and type(plates.IsLeaving) == "function" and plates:IsLeaving(plate) then
		return nil
	end
	return plate
end

-- With minimal nameplates on: Movie UI's own health bar on the plate, its plate frame and its name. Else nil.
local function minimalBar(plate)
	local plates = ns.Plates
	if plate and plates and type(plates.GetBar) == "function" then
		return plates:GetBar(plate)
	end
	return nil
end

-- Blizzard's health bar on the plate (WoW Forever: UnitFrame.HealthBarsContainer.healthBar), or nil.
local function findHealthBar(unitFrame)
	if not unitFrame then
		return nil
	end
	local container = field(unitFrame, "HealthBarsContainer")
	local bar = field(container, "healthBar") or field(unitFrame, "healthBar") or field(unitFrame, "HealthBar")
	if type(bar) == "table" and type(bar.GetObjectType) == "function" and not forbidden(bar) then
		return bar
	end
	return nil
end

-- What our aura rows sit on top of: Blizzard's debuff row when shown, else the name above the bar, else the bar.
local function findRowAnchor()
	if currentMinimal then
		return currentName or currentHealthBar or overlay -- Blizzard's rows and name are invisible
	end
	local uf = currentHost ~= currentPlate and currentHost or nil
	local auras = field(uf, "AurasFrame")
	local debuffs = field(auras, "DebuffListFrame")
	if debuffs and not forbidden(debuffs) and shown(debuffs) then
		return debuffs
	end
	local name = field(uf, "name")
	if name and shown(name) then
		return name
	end
	return currentHealthBar or overlay
end

local function placeRows()
	local anchor = findRowAnchor()
	if anchor ~= currentRowAnchor then
		currentRowAnchor = anchor
		debuffRow:ClearAllPoints()
		if not pcall(debuffRow.SetPoint, debuffRow, "BOTTOM", anchor, "TOP", 0, 3) then
			currentRowAnchor = overlay
			debuffRow:SetPoint("BOTTOM", overlay, "TOP", 0, 3)
		end
	end
	buffRow:ClearAllPoints()
	if debuffRow:IsShown() then
		buffRow:SetPoint("BOTTOM", debuffRow, "TOP", 0, 2)
	else
		buffRow:SetPoint("BOTTOM", debuffRow, "BOTTOM", 0, 0)
	end
end

-------------------------------------------------------------------------------
-- Health
-------------------------------------------------------------------------------

local percentCurve
local function getPercentCurve()
	if percentCurve ~= nil then
		return percentCurve or nil
	end
	percentCurve = false
	if CurveConstants and CurveConstants.ScaleTo100 then
		percentCurve = CurveConstants.ScaleTo100
	elseif C_CurveUtil and C_CurveUtil.CreateCurve then
		local ok, curve = pcall(function()
			local c = C_CurveUtil.CreateCurve()
			if Enum and Enum.LuaCurveType and Enum.LuaCurveType.Linear then
				c:SetType(Enum.LuaCurveType.Linear)
			end
			c:AddPoint(0, 0)
			c:AddPoint(1, 100)
			return c
		end)
		if ok and curve then
			percentCurve = curve
		end
	end
	return percentCurve or nil
end

local function formatLarge(n)
	if type(AbbreviateLargeNumbers) == "function" then
		local ok, s = pcall(AbbreviateLargeNumbers, n)
		if ok and s then
			return s
		end
	end
	return tostring(math.floor(n + 0.5))
end

local function updateHealthText()
	if not showHealthText then
		healthText:Hide()
		return
	end
	local okHealth, health = pcall(UnitHealth, UNIT)
	local okMax, maxHealth = pcall(UnitHealthMax, UNIT)
	local h, m = okHealth and plainNumber(health), okMax and plainNumber(maxHealth)

	local done = false
	if h and m and m > 0 then
		-- Plain numbers (out of combat, or no secrets on this client).
		done = pcall(healthText.SetFormattedText, healthText, "%d%%", math.ceil(h / m * 100 - 0.0001))
	end
	if not done and type(UnitHealthPercent) == "function" then
		local curve = getPercentCurve()
		if curve then
			local ok, pct = pcall(UnitHealthPercent, UNIT, true, curve)
			-- pct may be secret: it goes straight into the formatter (allowed for secrets), never into Lua math.
			if ok and (isSecret(pct) or type(pct) == "number") then
				done = pcall(healthText.SetFormattedText, healthText, "%d%%", pct)
			end
		end
	end
	if not done and h then
		done = pcall(healthText.SetText, healthText, formatLarge(h))
	end
	if not done and okHealth and isSecret(health) then
		-- No percent available: show the (secret) value itself.
		done = pcall(healthText.SetFormattedText, healthText, "%d", health)
	end
	healthText:SetShown(done)
end

local function updateFallbackHealth()
	if not fallbackHealth:IsShown() then
		return
	end
	pcall(function()
		fallbackHealth:SetMinMaxValues(0, UnitHealthMax(UNIT))
		fallbackHealth:SetValue(UnitHealth(UNIT))
	end)
end

local function updateHealth()
	updateFallbackHealth()
	updateHealthText()
end

-------------------------------------------------------------------------------
-- Power
-------------------------------------------------------------------------------

local function updatePowerColor()
	local color
	local ok, powerType, powerToken = pcall(UnitPowerType, UNIT)
	if ok and type(PowerBarColor) == "table" then
		local token = plain(powerToken)
		local index = plainNumber(powerType)
		if type(token) == "string" then
			color = PowerBarColor[token]
		end
		if not color and index then
			color = PowerBarColor[index]
		end
	end
	if type(color) ~= "table" then
		color = DEFAULT_POWER_COLOR
	end
	local r, g, b = plainNumber(color.r), plainNumber(color.g), plainNumber(color.b)
	if not (r and g and b) then
		r, g, b = DEFAULT_POWER_COLOR.r, DEFAULT_POWER_COLOR.g, DEFAULT_POWER_COLOR.b
	end
	powerBar:SetStatusBarColor(r, g, b)
end

local function updatePower()
	local okMax, maxPower = pcall(UnitPowerMax, UNIT)
	local okCur, power = pcall(UnitPower, UNIT)
	if not (okMax and okCur) then
		powerBar:Hide()
		return
	end
	local m = plainNumber(maxPower)
	local hasPower
	if m then
		hasPower = m > 0
		lastHasPower = hasPower
	elseif isSecret(maxPower) then
		-- Can't test a secret: keep the last plain answer for this target, show the bar if there is none.
		hasPower = lastHasPower ~= false
	else
		hasPower = false
	end
	if not hasPower then
		powerBar:Hide()
		return
	end
	local ok = pcall(function()
		powerBar:SetMinMaxValues(0, maxPower)
		powerBar:SetValue(power)
	end)
	powerBar:SetShown(ok)
end

-------------------------------------------------------------------------------
-- Auras
-------------------------------------------------------------------------------

local scratch = {}

-- The aura at index for filter as a table (Blizzard's AuraData, or `scratch` filled from the older API), or nil.
local function getAura(index, filter)
	if C_UnitAuras and C_UnitAuras.GetAuraDataByIndex then
		local ok, aura = pcall(C_UnitAuras.GetAuraDataByIndex, UNIT, index, filter)
		if not ok or isSecret(aura) or type(aura) ~= "table" then
			return nil
		end
		return aura
	end
	local fn = UnitAura
	local isHelpful = string.find(filter, "HELPFUL", 1, true) ~= nil
	if type(fn) ~= "function" then
		fn = isHelpful and UnitBuff or UnitDebuff
	end
	if type(fn) ~= "function" then
		return nil
	end
	local ok, name, icon, count, _, duration, expirationTime = pcall(fn, UNIT, index, filter)
	if not ok or (not isSecret(name) and name == nil) then
		return nil
	end
	-- Very old clients put a rank string second.
	if type(plain(icon)) == "string" and type(plain(count)) == "string" then
		ok, name, _, icon, count, _, duration, expirationTime = pcall(fn, UNIT, index, filter)
		if not ok or (not isSecret(name) and name == nil) then
			return nil
		end
	end
	wipe(scratch)
	scratch.name = name
	scratch.icon = icon
	scratch.applications = count
	scratch.duration = duration
	scratch.expirationTime = expirationTime
	return scratch
end

local function clearCooldown(cd)
	if cd.Clear then
		pcall(cd.Clear, cd)
	else
		pcall(cd.SetCooldown, cd, 0, 0)
	end
end

local function setIcon(f, aura)
	-- Texture: may be secret, SetTexture accepts it.
	if not pcall(f.icon.SetTexture, f.icon, aura.icon) then
		f.icon:SetTexture(nil)
	end

	local id = plainNumber(aura.auraInstanceID)

	-- Stack count.
	local countSet = false
	if id and C_UnitAuras and C_UnitAuras.GetAuraApplicationDisplayCount then
		local ok, text = pcall(C_UnitAuras.GetAuraApplicationDisplayCount, UNIT, id, 2, 99)
		if ok and (isSecret(text) or text ~= nil) then
			countSet = pcall(f.count.SetText, f.count, text)
		end
	end
	if not countSet then
		local apps = plainNumber(aura.applications)
		f.count:SetText((apps and apps > 1) and tostring(apps) or "")
	end

	-- Duration swipe.
	local cd = f.cooldown
	local swipeSet = false
	if id and C_UnitAuras and C_UnitAuras.GetAuraDuration and cd.SetCooldownFromDurationObject then
		local ok, durationObject = pcall(C_UnitAuras.GetAuraDuration, UNIT, id)
		if ok and (isSecret(durationObject) or durationObject ~= nil) then
			swipeSet = pcall(cd.SetCooldownFromDurationObject, cd, durationObject)
		end
	end
	if not swipeSet then
		local duration = plainNumber(aura.duration)
		local expiration = plainNumber(aura.expirationTime)
		if duration and expiration and duration > 0 and expiration > 0 then
			swipeSet = pcall(cd.SetCooldown, cd, expiration - duration, duration)
		end
	end
	if not swipeSet then
		clearCooldown(cd)
	end
	f:Show()
end

local function fillRow(row, filter, maxCount)
	local s = db()
	local size = tonumber(s.iconSize) or 16
	local spacing = tonumber(s.iconSpacing) or 2
	local n = 0
	maxCount = math.max(0, math.floor(tonumber(maxCount) or 0))
	for i = 1, maxCount do
		local aura = getAura(i, filter)
		if not aura then
			break
		end
		n = n + 1
		local f = row.icons[n]
		if not f then
			f = createIcon(row)
			row.icons[n] = f
		end
		f:SetSize(size, size)
		f:ClearAllPoints()
		f:SetPoint("LEFT", row, "LEFT", (n - 1) * (size + spacing), 0)
		if not pcall(setIcon, f, aura) then
			f:Hide()
		end
	end
	for i = n + 1, #row.icons do
		row.icons[i]:Hide()
	end
	if n > 0 then
		row:SetSize(n * size + (n - 1) * spacing, size)
		row:Show()
	else
		row:Hide()
	end
end

local function updateAuras()
	local s = db()
	if showDebuffs then
		fillRow(debuffRow, "HARMFUL|PLAYER", s.maxDebuffs)
	else
		fillRow(debuffRow, "HARMFUL|PLAYER", 0)
	end
	if s.showBuffs then
		fillRow(buffRow, "HELPFUL", s.maxBuffs)
	else
		fillRow(buffRow, "HELPFUL", 0)
	end
	placeRows()
end

-------------------------------------------------------------------------------
-- Attach / detach
-------------------------------------------------------------------------------

local function detach()
	if not overlay then
		return
	end
	overlay:Hide()
	overlay:ClearAllPoints()
	overlay:SetParent(UIParent)
	currentPlate, currentHost, currentHealthBar, currentRowAnchor = nil, nil, nil, nil
	currentMinimal, currentName = false, nil
end

-- Decides the "auto" settings for the current target.
local function evaluateSettings()
	local s = db()
	local mode = s.healthText
	if mode == "always" or mode == true then
		showHealthText = true
	elseif mode == "never" or mode == false then
		showHealthText = false
	elseif currentMinimal then
		showHealthText = true -- Blizzard's health text is invisible
	else
		-- Without a Blizzard health bar there is nothing else showing health: text on.
		showHealthText = (currentHealthBar == nil) or (blizzardShowsHealthText() ~= true)
	end

	mode = s.myDebuffs
	if mode == "always" or mode == true then
		showDebuffs = true
	elseif mode == "never" or mode == false then
		showDebuffs = false
	elseif currentMinimal then
		showDebuffs = true -- Blizzard's debuff row is invisible
	else
		local blizzard = blizzardShowsMyDebuffs()
		if blizzard == nil then
			-- Unknown setting: assume Blizzard's plate shows them if it has a debuff row at all.
			local auras = field(currentHost ~= currentPlate and currentHost or nil, "AurasFrame")
			blizzard = field(auras, "DebuffListFrame") ~= nil
		end
		showDebuffs = not blizzard
	end
end

local function layout()
	local s = db()
	local level
	if currentHealthBar then
		level = read(currentHealthBar.GetFrameLevel, currentHealthBar)
	end
	level = (type(level) == "number") and (level + 5) or FALLBACK_LEVEL
	overlay:SetFrameLevel(level)
	fallbackHealth:SetFrameLevel(level + 1)
	powerBar:SetFrameLevel(level + 1)
	debuffRow:SetFrameLevel(level + 2)
	buffRow:SetFrameLevel(level + 2)
	overlay.textHolder:SetFrameLevel(level + 5)

	overlay:ClearAllPoints()
	local anchored = false
	if currentHealthBar then
		anchored = pcall(overlay.SetAllPoints, overlay, currentHealthBar)
	end
	if anchored then
		fallbackHealth:Hide()
	else
		overlay:ClearAllPoints()
		overlay:SetSize(FALLBACK_WIDTH, FALLBACK_HEIGHT)
		overlay:SetPoint("CENTER", currentPlate, "CENTER", 0, 0)
		fallbackHealth:Show()
	end

	powerBar:ClearAllPoints()
	powerBar:SetPoint("TOPLEFT", overlay, "BOTTOMLEFT", 0, -1)
	powerBar:SetPoint("TOPRIGHT", overlay, "BOTTOMRIGHT", 0, -1)
	powerBar:SetHeight(tonumber(s.powerBarHeight) or 3)

	healthText:ClearAllPoints()
	if currentMinimal then
		-- Our bar is thinner than the text: beside it (the raid target marker is on the other side).
		healthText:SetPoint("LEFT", overlay, "RIGHT", 4, 0)
	else
		healthText:SetPoint("RIGHT", overlay, "RIGHT", -3, 0)
	end
	currentRowAnchor = nil
end

local function fullUpdate()
	if not (active and overlay and currentPlate) then
		return
	end
	evaluateSettings()
	updatePowerColor()
	updatePower()
	updateHealth()
	updateAuras()
end

local function attach(plate)
	createFrames()
	local unitFrame = field(plate, "UnitFrame")
	if unitFrame and forbidden(unitFrame) then
		detach()
		return
	end
	currentPlate = plate
	local ourBar, ourFrame, ourName = minimalBar(plate)
	if ourBar then
		-- Blizzard's UnitFrame is invisible (and would hide the overlay with it): sit on our own plate frame.
		currentMinimal, currentName = true, ourName
		currentHost = ourFrame or plate
		currentHealthBar = ourBar
	else
		currentMinimal, currentName = false, nil
		currentHost = unitFrame or plate
		currentHealthBar = findHealthBar(unitFrame)
	end
	local ok = pcall(overlay.SetParent, overlay, currentHost)
	if not ok then
		currentHost = plate
		if not pcall(overlay.SetParent, overlay, plate) then
			detach()
			return
		end
	end
	layout()
	overlay:Show()
	fullUpdate()
end

-- Re-resolves the target's plate. newTarget: the target changed, so forget what we knew about it.
local function refresh(newTarget)
	if not active then
		return
	end
	if newTarget then
		lastHasPower = nil
	end
	local plate = targetPlate()
	if not plate then
		detach()
		return
	end
	if plate ~= currentPlate then
		attach(plate)
	elseif newTarget then
		fullUpdate()
	end
end

local function refreshSoon()
	refresh(false)
	if C_Timer and C_Timer.After then
		-- A plate being removed may still be returned during its own NAME_PLATE_UNIT_REMOVED.
		C_Timer.After(0, function()
			refresh(false)
		end)
	end
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local unitEvents = CreateFrame("Frame")
local UNIT_EVENTS = {
	"UNIT_HEALTH", "UNIT_MAXHEALTH",
	"UNIT_POWER_UPDATE", "UNIT_MAXPOWER", "UNIT_DISPLAYPOWER",
	"UNIT_AURA",
}

unitEvents:SetScript("OnEvent", function(_, event, unit)
	if not (active and currentPlate) then
		return
	end
	-- Registered for "target" only where RegisterUnitEvent exists; otherwise filter (a secret unit can't be
	-- compared, so it's taken as possibly the target).
	if unitEvents.unfiltered and not isSecret(unit) and unit ~= UNIT then
		return
	end
	if event == "UNIT_HEALTH" or event == "UNIT_MAXHEALTH" then
		updateHealth()
	elseif event == "UNIT_POWER_UPDATE" or event == "UNIT_MAXPOWER" then
		updatePower()
	elseif event == "UNIT_DISPLAYPOWER" then
		updatePowerColor()
		updatePower()
	elseif event == "UNIT_AURA" then
		updateAuras()
	end
end)

local function registerUnitEvents()
	unitEvents.unfiltered = nil
	for _, event in ipairs(UNIT_EVENTS) do
		local ok = false
		if unitEvents.RegisterUnitEvent then
			ok = pcall(unitEvents.RegisterUnitEvent, unitEvents, event, UNIT)
		end
		if not ok then
			if pcall(unitEvents.RegisterEvent, unitEvents, event) then
				unitEvents.unfiltered = true
			end
		end
	end
end

local function unregisterUnitEvents()
	unitEvents:UnregisterAllEvents()
end

local eventsRegistered = false
local function registerGlobalEvents()
	if eventsRegistered then
		return
	end
	eventsRegistered = true
	ns:RegisterEvent("PLAYER_TARGET_CHANGED", function()
		refresh(true)
	end)
	ns:RegisterEvent("NAME_PLATE_UNIT_ADDED", function()
		refresh(false)
	end)
	ns:RegisterEvent("NAME_PLATE_UNIT_REMOVED", function()
		refreshSoon()
	end)
	ns:RegisterEvent("PLAYER_ENTERING_WORLD", function()
		refresh(true)
	end)
	-- Values are plain again: re-decide whether the target has power, etc.
	ns:RegisterEvent("PLAYER_REGEN_ENABLED", function()
		if active and currentPlate then
			fullUpdate()
		end
	end)
	-- The user changed a nameplate option: re-check what Blizzard's plate shows.
	ns:RegisterEvent("CVAR_UPDATE", function(_, name)
		if not (active and currentPlate) then
			return
		end
		name = plain(name)
		if type(name) == "string" and string.find(string.lower(name), "nameplate", 1, true) then
			fullUpdate()
		end
	end)
	-- Minimal nameplates took over or gave back a plate (nil: all of them). If it is the target's, the bar
	-- to sit on changed although the plate did not: attach again.
	local plates = ns.Plates
	if plates and type(plates.RegisterCallback) == "function" then
		plates:RegisterCallback(function(plate)
			if not active then
				return
			end
			if plate == nil or plate == currentPlate
				or (currentMinimal and minimalBar(currentPlate) ~= currentHealthBar)
				or plate == targetPlate() then
				detach()
				refresh(false)
			end
		end)
	end
end

-------------------------------------------------------------------------------
-- Enable / disable
-------------------------------------------------------------------------------

local function start()
	if active or not supported then
		return
	end
	active = true
	createFrames()
	registerUnitEvents()
	ns:RunOutOfCombat(ensureEnemyPlates)
	refresh(true)
end

local function stop()
	active = false
	unregisterUnitEvents()
	detach()
end

-- Called at login and on every switch-on. The global events are registered once (they do
-- nothing while `active` is false); start() is a no-op when already running.
function M:OnEnable()
	supported = (C_NamePlate ~= nil and type(C_NamePlate.GetNamePlateForUnit) == "function")
	if not supported then
		return -- no nameplate API on this client: stay off silently
	end
	registerGlobalEvents()
	if db().enabled then
		start()
	end
end

-- Master switch off: overlay hidden and detached, unit events unregistered. The module's own
-- setting (ns.db.nameplates.enabled) is not changed. The nameplateShowEnemies CVar that
-- ensureEnemyPlates may have turned on at some login is a game setting and is left as it is.
function M:OnDisable()
	stop()
end

-- The module's own on/off (/mui nameplates). While Movie UI is switched off only the setting
-- changes; it applies at the next switch-on.
function M:SetEnabled(on)
	local s = ns.db and ns.db.nameplates
	if s then
		s.enabled = on and true or false
	end
	if on then
		if ns:IsEnabled() then
			start()
		end
	else
		stop()
	end
end

ns:RegisterSlash("nameplates", function()
	if not supported then
		ns:Print("target nameplate info is not available on this client.")
		return
	end
	local on = not db().enabled
	M:SetEnabled(on)
	if on and not ns:IsEnabled() then
		ns:Print("target info on the nameplate on (shown once Movie UI is switched back on).")
	else
		ns:Print("target info on the nameplate " .. (on and "on." or "off."))
	end
end, "toggle the target's power, health text and buffs on its nameplate")

ns:RegisterModule("Nameplates", M)
