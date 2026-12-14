local ADDON, ns = ...

--[[ Overhead.lua : health and power bars above the player's and the pet's head.

Each bar is shown only while its resource is away from its resting value: health below maximum; mana,
energy and focus below maximum; rage and the other build-up resources above zero. A dead unit and a
missing pet show nothing. The bars do not follow the active/idle state: like a nameplate, they show
whenever there is something to tell.

Where the bars go, checked against the wow-ui-source "forever" branch (1.60.1 / game type camelot):
 * The player has no nameplate on this client. The Personal Resource Display is an Edit Mode HUD frame
   (Blizzard_PersonalResourceDisplay, driven by the "nameplateShowSelf" CVar), not a nameplate, and the
   API has no world-to-screen function. So the player's position is estimated: the camera looks at a
   point at about head level, which stays at the centre of the screen at every zoom, and a point
   `height` yards above it is (height / GetCameraZoom()) / (2 * tan(vertical FOV / 2)) screen heights
   above the centre. The vertical half angle is taken as 0.3 * the "cameraFov" CVar (27 degrees at the
   default 90). Camera pitch, the race's size, a mount and camera collision are not known to addons, so
   the result is close, not exact; `height` is the user's adjustment (settings page).
 * The pet has a nameplate only while the game shows friendly nameplates ("nameplateShowFriendlyPlayers"
   with "nameplateShowFriendlyPlayerMinions", which also puts plates on every other friendly player).
   Without a plate the pet's bars sit just above the player's bars. With one they follow the pet:
   Blizzard's plate already draws the pet's health bar, so ours is left out and our power bar goes
   right under Blizzard's bar, with the same anchors as the target overlay of Nameplates.lua (if the
   pet is also the target the two power bars coincide). On a plate without a visible health bar the
   whole group goes above it. Blizzard's plate itself is not changed. With minimal nameplates on
   (Plates.lua) the visible health bar on the plate is Movie UI's own and Blizzard's is invisible: the
   same is done with that bar, which ns.Plates:GetBar(plate) returns.
 * The "follow the pet" option (ns.db.overhead.followPet, off by default) turns those two CVars on,
   out of combat, and remembers what they were in ns.db.overhead.savedCVars. They are put back when
   the option, the bars or Movie UI is switched off. Plates still come and go by the game's own rules
   (for example only in combat while "Always Show Nameplates" is off); the bars fall back to the spot
   above the player whenever the pet has no plate.
 * If the client ever returns a nameplate for "player", the player's bars use it the same way.

Secret values (the player's and the pet's health and power can be secret in combat): a secret goes only
into widget setters. The fill is StatusBar:SetMinMaxValues/SetValue. "Is it full?" cannot be tested in
Lua, so the bar's alpha comes from UnitHealthPercent / UnitPowerPercent evaluated through a curve that
is 1 below 99.5% and 0 at 100% (mirrored for rage), passed straight to SetAlpha, which accepts secrets
from addon code. With plain numbers the test is done in Lua and the bar fades through ns:FadeTo.

Nothing here is protected and no Blizzard frame is changed: the bars are our own frames under UIParent.

Settings: ns.db.overhead.enabled (settings page checkbox, /mui bars), ns.db.overhead.height and
ns.db.overhead.followPet (settings page checkbox, /mui bars pet).
]]

local M = {}
ns.Overhead = M

M.DEFAULT_HEIGHT = 0.8
M.MIN_HEIGHT = 0
M.MAX_HEIGHT = 5

ns.defaults.overhead = {
	enabled = true,
	height = M.DEFAULT_HEIGHT, -- yards above the camera's focus point (about head level) for the player's bars
	width = 110,
	healthHeight = 7,
	powerHeight = 4,
	petScale = 0.8,            -- the pet's bars are this much smaller
	followPet = false,         -- turn on friendly nameplates so the pet's bars can sit on the pet's plate
	-- savedCVars = { name = value }: what the friendly nameplate CVars were before followPet changed them
}

local WHITE = "Interface\\Buttons\\WHITE8X8"
local FADE = 0.25               -- seconds, a bar appearing or going away
local BAR_GAP = 2               -- between the health bar and the power bar
local PET_GAP = 6               -- between the player's bars and the pet's bars above them
local PLATE_GAP = 16            -- above a nameplate's health bar (clears the name)
local PLATE_POWER_GAP = 1       -- between Blizzard's health bar on a plate and our power bar under it
-- What the game needs to give the player's pet a nameplate. The first one covers every friendly player.
local FRIENDLY_PLATE_CVARS = { "nameplateShowFriendlyPlayers", "nameplateShowFriendlyPlayerMinions" }
local MIN_ZOOM = 2              -- yards; closer than this the estimate stops growing
local MAX_SCREEN_FRACTION = 0.3 -- the bars never go higher than this above the screen centre
local NO_ZOOM_FRACTION = 0.06   -- used if the client has no GetCameraZoom
local DEFAULT_FOV = 90
local FOV_TO_HALF_ANGLE = 0.3   -- vertical half angle = cameraFov * 0.3 degrees
local HEALTH_COLOR = { 0.15, 0.8, 0.2 }
local MANA_COLOR = { 0.2, 0.45, 1 } -- PowerBarColor.MANA is too dark over the world
local DEFAULT_POWER_COLOR = { 0.25, 0.5, 1 }

-- Resources that rest at zero: their bar shows while there is some, not while some is missing.
local REST_EMPTY = {
	RAGE = true, RUNIC_POWER = true, LUNAR_POWER = true, MAELSTROM = true,
	INSANITY = true, FURY = true, PAIN = true,
}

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
	local ok, r = pcall(region.IsShown, region)
	return ok and plain(r) == true
end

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

local function db()
	return ns.db and ns.db.overhead or ns.defaults.overhead
end

local function setting(key)
	local v = tonumber(db()[key])
	if v == nil then
		v = ns.defaults.overhead[key]
	end
	return v
end

-------------------------------------------------------------------------------
-- Curves: resource percent (0..1) -> bar alpha, for secret values
-------------------------------------------------------------------------------

local fullCurve, emptyCurve -- nil = not built yet, false = not available on this client

local function makeCurve(points)
	if not (C_CurveUtil and C_CurveUtil.CreateCurve) then
		return false
	end
	local ok, curve = pcall(function()
		local c = C_CurveUtil.CreateCurve()
		if Enum and Enum.LuaCurveType and Enum.LuaCurveType.Linear and c.SetType then
			c:SetType(Enum.LuaCurveType.Linear)
		end
		for i = 1, #points, 2 do
			c:AddPoint(points[i], points[i + 1])
		end
		return c
	end)
	return ok and curve or false
end

local function getCurve(restEmpty)
	if fullCurve == nil then
		fullCurve = makeCurve({ 0, 1, 0.995, 1, 1, 0 })  -- shown until full
		emptyCurve = makeCurve({ 0, 0, 0.005, 1, 1, 1 }) -- shown unless empty
	end
	return (restEmpty and emptyCurve or fullCurve) or nil
end

-------------------------------------------------------------------------------
-- Frames
-------------------------------------------------------------------------------

local root, headPoint     -- root: shown while the module runs; headPoint: the estimated spot above the player's head
local playerGroup, petGroup
local running = false
local changedCallback     -- set by Settings.lua: the on/off setting changed from outside the settings page

local function createBar(parent, height)
	local bar = CreateFrame("StatusBar", nil, parent)
	bar:SetStatusBarTexture(WHITE)
	bar:SetMinMaxValues(0, 1)
	bar:SetValue(1)
	bar:SetHeight(height)
	bar:EnableMouse(false)
	local bg = bar:CreateTexture(nil, "BACKGROUND")
	bg:SetPoint("TOPLEFT", -1, 1)
	bg:SetPoint("BOTTOMRIGHT", 1, -1)
	bg:SetColorTexture(0, 0, 0, 0.6)
	bar:SetAlpha(0)
	bar.want = false -- true/false: the plain state we last faded to; nil: alpha was set from a secret
	return bar
end

local function anchorPowerToGroup(g)
	g.power:ClearAllPoints()
	g.power:SetPoint("BOTTOMLEFT", g, "BOTTOMLEFT", 0, 0)
	g.power:SetPoint("BOTTOMRIGHT", g, "BOTTOMRIGHT", 0, 0)
end

local function createGroup(unit, scale)
	local g = CreateFrame("Frame", nil, root)
	g.unit = unit
	g:EnableMouse(false)

	local healthHeight = math.max(2, math.floor(setting("healthHeight") * scale + 0.5))
	local powerHeight = math.max(2, math.floor(setting("powerHeight") * scale + 0.5))
	g:SetSize(math.max(20, setting("width") * scale), healthHeight + BAR_GAP + powerHeight)

	g.power = createBar(g, powerHeight)
	anchorPowerToGroup(g)

	g.health = createBar(g, healthHeight)
	g.health:SetPoint("TOPLEFT")
	g.health:SetPoint("TOPRIGHT")
	g.health:SetStatusBarColor(HEALTH_COLOR[1], HEALTH_COLOR[2], HEALTH_COLOR[3])

	-- Created once, so the frequent power events allocate nothing.
	g.healthPercent = function(curve)
		return UnitHealthPercent(unit, true, curve)
	end
	g.powerPercent = function(curve)
		return UnitPowerPercent(unit, nil, false, curve)
	end

	g.restEmpty = false
	g.onPlateBar = false -- true while Blizzard's plate shows this unit's health and ours is left out
	g:Hide()
	return g
end

local function createFrames()
	if root then
		return
	end
	root = CreateFrame("Frame", nil, UIParent)
	root:SetFrameStrata("BACKGROUND") -- under every window, like nameplates
	root:SetAllPoints(UIParent)
	root:EnableMouse(false)
	root:Hide()

	headPoint = CreateFrame("Frame", nil, root)
	headPoint:SetSize(1, 1)
	headPoint:SetPoint("CENTER", UIParent, "CENTER", 0, 0)

	playerGroup = createGroup("player", 1)
	petGroup = createGroup("pet", setting("petScale"))
end

-------------------------------------------------------------------------------
-- Bars
-------------------------------------------------------------------------------

local function setWanted(bar, want)
	if bar.want == want then
		return
	end
	bar.want = want
	ns:FadeTo(bar, want and 1 or 0, FADE)
end

local function resetBar(bar)
	bar.want = false
	ns:FadeTo(bar, 0, 0) -- also stops a running fade
end

-- Fills the bar and decides whether it shows. percent(curve) returns the unit's percent run through curve.
local function applyBar(bar, current, maximum, restEmpty, percent)
	local c, m = plainNumber(current), plainNumber(maximum)
	if c and m then
		if m <= 0 then
			setWanted(bar, false) -- the unit has no such resource
			return
		end
		bar:SetMinMaxValues(0, m)
		bar:SetValue(c)
		if restEmpty then
			setWanted(bar, c > 0)
		else
			setWanted(bar, c < m)
		end
		return
	end

	-- Secret (or missing) values: setters only.
	local filled = pcall(function()
		bar:SetMinMaxValues(0, maximum)
		bar:SetValue(current)
	end)
	if not filled then
		setWanted(bar, false)
		return
	end
	local curve = getCurve(restEmpty)
	if curve then
		local ok, alpha = pcall(percent, curve)
		if ok and (isSecret(alpha) or type(alpha) == "number") then
			if bar.want ~= nil then
				ns:FadeTo(bar, 1, 0) -- stops a running fade, which would overwrite the alpha below
				bar.want = nil
			end
			if pcall(bar.SetAlpha, bar, alpha) then
				return
			end
		end
	end
	setWanted(bar, true) -- cannot tell whether it is full: show it
end

local function updateHealth(g)
	if g.onPlateBar then
		resetBar(g.health) -- Blizzard's plate shows it
		return
	end
	local okCurrent, current = pcall(UnitHealth, g.unit)
	local okMax, maximum = pcall(UnitHealthMax, g.unit)
	if not (okCurrent and okMax) then
		setWanted(g.health, false)
		return
	end
	applyBar(g.health, current, maximum, false, g.healthPercent)
end

local function updatePowerType(g)
	local ok, powerType, token = pcall(UnitPowerType, g.unit)
	token = ok and plain(token) or nil
	local index = ok and plainNumber(powerType) or nil

	local color
	if token == "MANA" then
		color = MANA_COLOR
	elseif type(PowerBarColor) == "table" then
		local c = (type(token) == "string" and PowerBarColor[token]) or (index and PowerBarColor[index]) or nil
		if type(c) == "table" then
			local r, gr, b = plainNumber(c.r), plainNumber(c.g), plainNumber(c.b)
			if r and gr and b then
				color = { r, gr, b }
			end
		end
	end
	color = color or DEFAULT_POWER_COLOR
	g.power:SetStatusBarColor(color[1], color[2], color[3])
	g.restEmpty = (type(token) == "string" and REST_EMPTY[token]) or false
end

local function updatePower(g)
	local okCurrent, current = pcall(UnitPower, g.unit)
	local okMax, maximum = pcall(UnitPowerMax, g.unit)
	if not (okCurrent and okMax) then
		setWanted(g.power, false)
		return
	end
	applyBar(g.power, current, maximum, g.restEmpty, g.powerPercent)
end

-- The unit is there and alive.
local function usable(unit)
	local ok, exists = pcall(UnitExists, unit)
	if not ok or (not isSecret(exists) and not exists) then
		return false
	end
	local okDead, dead = pcall(UnitIsDeadOrGhost, unit)
	if okDead and not isSecret(dead) and dead then
		return false
	end
	return true
end

local function updateGroup(g)
	if not usable(g.unit) then
		if g:IsShown() then
			g:Hide()
			-- So nothing flashes when the unit comes back with full bars.
			resetBar(g.health)
			resetBar(g.power)
		end
		return
	end
	g:Show()
	updatePowerType(g)
	updateHealth(g)
	updatePower(g)
end

-------------------------------------------------------------------------------
-- Position
-------------------------------------------------------------------------------

local fov = DEFAULT_FOV
local lastZoom
local headDirty = true

local function readFov()
	local value
	if C_CVar and C_CVar.GetCVar then
		local ok, v = pcall(C_CVar.GetCVar, "cameraFov")
		if ok then
			value = tonumber(plain(v))
		end
	end
	if not value or value < 30 or value > 150 then
		value = DEFAULT_FOV
	end
	fov = value
	headDirty = true
end

-- Moves headPoint to the estimated spot above the player's head. Runs every frame; does nothing
-- unless the camera distance (or a setting) changed.
local function updateHead()
	local zoom = nil
	if type(GetCameraZoom) == "function" then
		zoom = plainNumber(GetCameraZoom())
	end
	if not headDirty and zoom == lastZoom then
		return
	end
	headDirty = false
	lastZoom = zoom

	local screenHeight = UIParent:GetHeight() or 768
	local y
	if zoom then
		local distance = zoom < MIN_ZOOM and MIN_ZOOM or zoom
		y = screenHeight * (M:GetHeight() / distance) / (2 * math.tan(math.rad(fov * FOV_TO_HALF_ANGLE)))
	else
		y = screenHeight * NO_ZOOM_FRACTION
	end
	local cap = screenHeight * MAX_SCREEN_FRACTION
	if y > cap then
		y = cap
	end
	headPoint:ClearAllPoints()
	headPoint:SetPoint("CENTER", UIParent, "CENTER", 0, y)
end

-- The unit's nameplate if the game shows one that addons may use, else nil.
local function plateFor(unit)
	if not (C_NamePlate and C_NamePlate.GetNamePlateForUnit) then
		return nil
	end
	local ok, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
	if not ok or type(plate) ~= "table" or isSecret(plate) or forbidden(plate) then
		return nil
	end
	-- Minimal nameplates just let go of this plate: it is going away (see NAME_PLATE_UNIT_REMOVED below).
	local plates = ns.Plates
	if plates and type(plates.IsLeaving) == "function" and plates:IsLeaving(plate) then
		return nil
	end
	return plate
end

-- Returns true if the group now sits on the plate. Sets g.onPlateBar when the plate shows a health
-- bar (Blizzard's, or Movie UI's own with minimal nameplates on): then only our power bar is used,
-- right under that bar.
local function anchorToPlate(g, plate)
	local bar, barShown
	local plates = ns.Plates
	if plates and type(plates.GetBar) == "function" then
		local ours, _, _, drawsHealth = plates:GetBar(plate)
		if ours then
			bar, barShown = ours, drawsHealth
		end
	end
	if not bar then
		local container = field(field(plate, "UnitFrame"), "HealthBarsContainer")
		bar = field(container, "healthBar")
		barShown = type(bar) == "table" and not forbidden(bar) and shown(bar)
	end
	if type(bar) == "table" and not forbidden(bar) then
		if barShown then
			g.power:ClearAllPoints()
			local ok = pcall(function()
				g.power:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -PLATE_POWER_GAP)
				g.power:SetPoint("TOPRIGHT", bar, "BOTTOMRIGHT", 0, -PLATE_POWER_GAP)
				g:SetPoint("BOTTOM", bar, "TOP", 0, PLATE_GAP)
			end)
			if ok then
				g.onPlateBar = true
				return true
			end
			anchorPowerToGroup(g)
			g:ClearAllPoints()
		end
		if pcall(g.SetPoint, g, "BOTTOM", bar, "TOP", 0, PLATE_GAP) then
			return true
		end
		g:ClearAllPoints()
	end
	return (pcall(g.SetPoint, g, "BOTTOM", plate, "CENTER", 0, 0))
end

-- Anchors a group to its unit's nameplate, or to the spot above the player's head (yOffset above it).
local function placeGroup(g, yOffset, force)
	local plate = plateFor(g.unit)
	if not force and g.placed and plate == g.plate then
		return
	end
	local wasOnPlateBar = g.onPlateBar
	g.placed = true
	g.plate = plate
	g.onPlateBar = false
	anchorPowerToGroup(g)
	g:ClearAllPoints()
	if not (plate and anchorToPlate(g, plate)) then
		g.plate = nil
		g:ClearAllPoints()
		g:SetPoint("BOTTOM", headPoint, "CENTER", 0, yOffset)
	end
	if g.onPlateBar ~= wasOnPlateBar and g:IsShown() then
		updateHealth(g) -- our health bar is left out on a plate and comes back off it
	end
end

local function place(force)
	if not running then
		return
	end
	placeGroup(playerGroup, 0, force)
	placeGroup(petGroup, playerGroup:GetHeight() + PET_GAP, force)
end

local function refreshAll()
	if not running then
		return
	end
	headDirty = true
	place(true)
	updateGroup(playerGroup)
	updateGroup(petGroup)
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local unitEvents = CreateFrame("Frame")
local UNIT_EVENTS = { "UNIT_HEALTH", "UNIT_MAXHEALTH", "UNIT_MAXPOWER", "UNIT_DISPLAYPOWER" }

unitEvents:SetScript("OnEvent", function(_, event, unit)
	if not running then
		return
	end
	if isSecret(unit) then
		return
	end
	local g = (unit == "player" and playerGroup) or (unit == "pet" and petGroup) or nil
	if not g then
		return
	end
	if event == "UNIT_HEALTH" or event == "UNIT_MAXHEALTH" then
		-- Also where a death or a resurrection is noticed.
		local alive = usable(g.unit)
		if alive ~= g:IsShown() then
			updateGroup(g)
		elseif alive then
			updateHealth(g)
		end
	elseif not g:IsShown() then
		return
	elseif event == "UNIT_DISPLAYPOWER" then
		updatePowerType(g)
		updatePower(g)
	else
		updatePower(g)
	end
end)

local function registerUnitEvent(event)
	if unitEvents.RegisterUnitEvent and pcall(unitEvents.RegisterUnitEvent, unitEvents, event, "player", "pet") then
		return true
	end
	return (pcall(unitEvents.RegisterEvent, unitEvents, event))
end

local function registerUnitEvents()
	for _, event in ipairs(UNIT_EVENTS) do
		registerUnitEvent(event)
	end
	-- Smooth regeneration where the client has the frequent event.
	if not registerUnitEvent("UNIT_POWER_FREQUENT") then
		registerUnitEvent("UNIT_POWER_UPDATE")
	end
end

local eventsRegistered = false
local function registerGlobalEvents()
	if eventsRegistered then
		return
	end
	eventsRegistered = true

	ns:RegisterEvent("PLAYER_ENTERING_WORLD", function()
		readFov()
		refreshAll()
	end)
	ns:RegisterEvent("UNIT_PET", function(_, unit)
		if running and (isSecret(unit) or unit == "player") then
			place(true)
			updateGroup(petGroup)
		end
	end)
	for _, event in ipairs({ "PLAYER_DEAD", "PLAYER_ALIVE", "PLAYER_UNGHOST" }) do
		ns:RegisterEvent(event, function()
			if running then
				updateGroup(playerGroup)
				updateGroup(petGroup)
			end
		end)
	end
	-- Values turn secret or plain again at the edges of combat.
	for _, event in ipairs({ "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }) do
		ns:RegisterEvent(event, function()
			if running then
				updateGroup(playerGroup)
				updateGroup(petGroup)
			end
		end)
	end
	ns:RegisterEvent("NAME_PLATE_UNIT_ADDED", function()
		place(false)
	end)
	ns:RegisterEvent("NAME_PLATE_UNIT_REMOVED", function()
		place(false)
		if C_Timer and C_Timer.After then
			-- A plate being removed may still be returned during its own NAME_PLATE_UNIT_REMOVED.
			C_Timer.After(0, function()
				place(false)
			end)
		end
	end)
	-- Minimal nameplates took over or gave back a plate (nil: all of them): the bar to sit on changed
	-- although the plate did not.
	local plates = ns.Plates
	if plates and type(plates.RegisterCallback) == "function" then
		plates:RegisterCallback(function(plate)
			if not running then
				return -- also: the groups do not exist until the bars first run
			end
			if plate == nil or plate == playerGroup.plate or plate == petGroup.plate then
				place(true)
			end
		end)
	end
	for _, event in ipairs({ "UI_SCALE_CHANGED", "DISPLAY_SIZE_CHANGED" }) do
		ns:RegisterEvent(event, function()
			headDirty = true
		end)
	end
	ns:RegisterEvent("CVAR_UPDATE", function(_, name)
		name = plain(name)
		if type(name) ~= "string" then
			return
		end
		name = string.lower(name)
		if name == "camerafov" then
			readFov()
		elseif string.find(name, "nameplate", 1, true) then
			place(true) -- a nameplate option may change whether the plate shows a health bar
		end
	end)
end

-------------------------------------------------------------------------------
-- Follow the pet: friendly nameplates
-------------------------------------------------------------------------------

local followNoticePrinted = false

-- Turns the friendly nameplate CVars on while the option applies and puts them back when it does not.
-- Always run through ns:RunOutOfCombat (nameplate CVars cannot be changed in combat); it reads the
-- settings when it runs, so switching twice in one fight never applies a stale state.
local function applyFollowPet()
	local s = ns.db and ns.db.overhead
	if not s then
		return
	end
	if s.enabled and s.followPet and ns:IsEnabled() then
		local changed = false
		for _, name in ipairs(FRIENDLY_PLATE_CVARS) do
			local current = getCVar(name)
			if current ~= nil and current ~= "1" and setCVar(name, "1") then
				if type(s.savedCVars) ~= "table" then
					s.savedCVars = {}
				end
				if s.savedCVars[name] == nil then
					s.savedCVars[name] = current
				end
				changed = true
			end
		end
		if changed and not followNoticePrinted then
			followNoticePrinted = true
			ns:Print("turned on friendly nameplates so your pet's bars can follow it. /mui bars pet turns this off.")
		end
	elseif type(s.savedCVars) == "table" then
		for _, name in ipairs(FRIENDLY_PLATE_CVARS) do
			local saved = s.savedCVars[name]
			-- Only what is still as we set it; a value the user changed since is theirs.
			if saved ~= nil and getCVar(name) == "1" then
				setCVar(name, saved)
			end
		end
		s.savedCVars = nil
	end
end

-------------------------------------------------------------------------------
-- Enable / disable
-------------------------------------------------------------------------------

local function start()
	if running then
		return
	end
	running = true
	createFrames()
	if not root:GetScript("OnUpdate") then
		root:SetScript("OnUpdate", updateHead)
	end
	registerUnitEvents()
	readFov()
	root:Show()
	refreshAll()
	ns:RunOutOfCombat(applyFollowPet)
end

local function stop()
	ns:RunOutOfCombat(applyFollowPet) -- puts the friendly nameplate CVars back if we changed them
	if not running then
		return
	end
	running = false
	unitEvents:UnregisterAllEvents()
	root:Hide()
	for _, g in ipairs({ playerGroup, petGroup }) do
		g:Hide()
		resetBar(g.health)
		resetBar(g.power)
	end
end

-- Called at login and on every switch-on. The global events are registered once (they do nothing
-- while not running); start() is a no-op when already running.
function M:OnEnable()
	registerGlobalEvents()
	if db().enabled then
		start()
	end
end

-- Master switch off: every bar hidden, unit events unregistered. The setting is not changed.
function M:OnDisable()
	stop()
end

function M:IsOn()
	return db().enabled and true or false
end

-- The module's own on/off (settings page, /mui bars). While Movie UI is switched off only the
-- setting changes; it applies at the next switch-on.
function M:SetOn(on)
	on = on and true or false
	local s = ns.db and ns.db.overhead
	if s then
		s.enabled = on
	end
	if not on then
		stop()
	elseif ns:IsEnabled() then
		start()
	end
	if changedCallback then
		pcall(changedCallback)
	end
end

function M:GetHeight()
	local v = tonumber(db().height) or M.DEFAULT_HEIGHT
	if v < M.MIN_HEIGHT then
		v = M.MIN_HEIGHT
	elseif v > M.MAX_HEIGHT then
		v = M.MAX_HEIGHT
	end
	return v
end

function M:SetHeight(value)
	value = tonumber(value)
	local s = ns.db and ns.db.overhead
	if not value or not s then
		return
	end
	s.height = value
	headDirty = true
end

function M:IsFollowPet()
	return db().followPet and true or false
end

-- Turns the friendly nameplates on (or puts them back) so the pet's bars can sit on the pet's plate.
function M:SetFollowPet(on)
	local s = ns.db and ns.db.overhead
	if not s then
		return
	end
	s.followPet = on and true or false
	ns:RunOutOfCombat(applyFollowPet)
	if changedCallback then
		pcall(changedCallback)
	end
end

function M:SetChangedCallback(fn)
	changedCallback = type(fn) == "function" and fn or nil
end

ns:RegisterSlash("bars", function(rest)
	if type(rest) == "string" and string.lower(rest) == "pet" then
		local follow = not M:IsFollowPet()
		M:SetFollowPet(follow)
		if follow and not (M:IsOn() and ns:IsEnabled()) then
			ns:Print("your pet's bars will follow your pet once the bars and Movie UI are switched on.")
		elseif follow then
			ns:Print("your pet's bars follow your pet: friendly nameplates are turned on" .. (InCombatLockdown() and " when combat ends." or "."))
		else
			ns:Print("your pet's bars sit above yours again; friendly nameplates are back as they were" .. (InCombatLockdown() and " when combat ends." or "."))
		end
		return
	end
	local on = not M:IsOn()
	M:SetOn(on)
	if on and not ns:IsEnabled() then
		ns:Print("health and mana bars above your character and pet on (shown once Movie UI is switched back on).")
	else
		ns:Print("health and mana bars above your character and pet " .. (on and "on." or "off."))
	end
end, "toggle the health and mana bars above your character and pet (\"bars pet\": the pet's bars follow the pet)")

ns:RegisterModule("Overhead", M)
