local ADDON, ns = ...

--[[ Plates.lua : minimal nameplates, in the look of the bars above the player (Overhead.lua).

On every nameplate the game shows: the unit's name above a thin flat health bar, a thinner cast bar under it
and the raid target marker beside it. The level is shown next to the name only on the current target, whose
bar also gets a faint 1px outline. A health bar at 100% is hidden (the name stays), except on the current
target; that is the "hideFull" setting.

The game's own nameplate is not replaced, it is made invisible, and ours is drawn on the same plate.
Checked against the wow-ui-source "forever" branch (1.60.1 / game type camelot):
 * Blizzard_NamePlates.lua: the client creates the plate base frames (NAME_PLATE_CREATED) and Blizzard's
   NamePlateDriverFrame mixes NamePlateBaseMixin into them. On NAME_PLATE_UNIT_ADDED it takes a UnitFrame out
   of a frame pool, parents it to the plate (plate.UnitFrame, SetAllPoints) and sets the unit; on
   NAME_PLATE_UNIT_REMOVED it gives the UnitFrame back to the pool and clears plate.UnitFrame. So a UnitFrame
   moves from plate to plate, and everything Blizzard draws (health bar, name, cast bar, auras, level,
   classification, raid target, soft target icon, UI widgets) is a child of that UnitFrame. Nothing else
   hangs on the plate itself (the class resource bars only go on the player's plate, which does not exist
   on this client). Forbidden plates have their own events and pool; GetNamePlateForUnit(unit) without
   includeForbidden never returns one, so they are never touched.
 * Our frame (from our own pool) is parented to the plate base frame, not to the UnitFrame: the client moves,
   scales and fades the base frame (no Lua in Blizzard_NamePlates sets a scale or an alpha on either), so
   ours follows. It sits at the height of UnitFrame.HealthBarsContainer, where the game's clickable area
   is, and in the middle of the plate.
 * Invisible = UnitFrame:SetAlpha(0). No Hide/SetShown/SetParent/SetPoint on any Blizzard frame, and no field
   written on a Blizzard table, so the pooled UnitFrame's own logic keeps running untouched. Who else sets
   that alpha: CompactUnitFrame_UpdateCenterStatusIcon (Blizzard_UnitFrame/Shared/CompactUnitFrame.lua) ends
   with frame:SetAlpha(CompactUnitFrame_GetRangeAlpha(frame)), which is 1 for nameplates (fadeOutOfRange is
   false in both NamePlate...FrameOptions tables). It runs from CompactUnitFrame_UpdateAll (every time a
   unit is set, the options are applied, PLAYER_ENTERING_WORLD, UNIT_PET) and on UNIT_PHASE, UNIT_FLAGS,
   UNIT_CTR_OPTIONS, INCOMING_SUMMON_CHANGED and distance changes. So, as in SwingTimer.lua, a
   hooksecurefunc on each UnitFrame's SetAlpha records the value Blizzard wants and puts 0 back while the
   plate is ours. The pool's reset (Pool_HideAndClearAnchors) does not touch alpha. When a plate goes away,
   the module is switched off or Movie UI is switched off, the UnitFrame gets Blizzard's last value back.
 * One child ignores its parent's alpha: UnitFrame.selectionHighlight (ignoreParentAlpha="true" in
   Blizzard_NamePlates.xml; shown on the target and on mouseover in the "Classic" nameplate style). While
   the plate is ours it is told to follow its parent (SetIgnoreParentAlpha(false)) and told to ignore it
   again afterwards. Nothing in Blizzard's code calls that setter on it.
 * Clicking: "Nothing in the nameplate is clickable. Hit testing is done at the C++ level"
   (NamePlateUnitFrameMixin:OnLoad). The area comes from SetHitTestPoints, anchored to Blizzard's name and
   health bar. Alpha does not change layout, so clicking a plate targets as before. Our frames take no mouse.
 * Plates that are not a unit with health are left to Blizzard, visible as always: widgets-only plates
   (UnitNameplateShowsWidgetsOnly), game objects (UnitIsGameObject) and loot objects (WorldLootObjectExists).
   Where Blizzard hides its health bar but shows the name (friendly players with
   "nameplateShowOnlyNameForFriendlyPlayerUnits"), ours shows only the name too.

Secret values (API documentation of the same branch):
 * Health: UnitHealth can be secret and UnitHealthMax is secret for every unit that is not player-controlled,
   so the fill is StatusBar:SetMinMaxValues/SetValue and "is it full?" is UnitHealthPercent through a curve
   passed straight to SetAlpha, as in Overhead.lua. Plain numbers are compared in Lua and the bar fades.
 * Colour: UnitIsFriend, UnitReaction, UnitCanAttack, UnitIsTapDenied and UnitPlayerControlled are never
   secret. Blizzard's NamePlateHealthBar is coloured by CompactUnitFrame_UpdateHealthColor: grey when tapped
   by someone else, red for a neutral unit on the player's threat list, else UnitSelectionColor (class
   colours and threat colours are options, not used here). The threat status can be secret
   (SecretWhenUnitThreatValuesRestricted): then a neutral unit in combat (UnitAffectingCombat, never
   secret) is taken as fighting.
 * Name: UnitName can be secret; FontString:SetText accepts secrets from addon code.
 * Target: UnitIsUnit can be secret, so the target's plate is found by frame identity:
   C_NamePlate.GetNamePlateForUnit("target") is compared with the plates we hold.
 * Cast bar: for any unit but the player and the pet, UnitCastingInfo / UnitChannelInfo return secrets
   (SecretWhenUnitSpellCastRestricted), also out of combat; only isTradeskill, castBarID and delayTimeMs
   are NeverSecret. Blizzard's own bar does Lua arithmetic on the times, which addon code cannot. So:
   "is it casting" is the NeverSecret isTradeskill (nil without a cast); the bar is driven by the client
   with StatusBar:SetTimerDuration(UnitCastingDuration(unit) or UnitChannelDuration(unit)); if that is
   not available the (secret) start and end times become the bar's range and the plain clock its value.
   The spell name goes into SetText, the "cannot be interrupted" flag into
   C_CurveUtil.EvaluateColorValueFromBoolean. Every cast event just re-reads the state.
 * Raid target marker: GetRaidTargetIndex can be secret; Texture:SetSpriteSheetCell accepts a secret cell,
   which is also how Blizzard's SetRaidTargetIconTexture does it. As Blizzard: none on enemy players.

For the other modules: M:GetBar(plate) returns our health bar, our frame, our name and "draws health" for a
Blizzard plate (nil when the plate is not ours), M:IsLeaving(plate) is true for a plate from its NAME_PLATE_UNIT_REMOVED
until the next frame (the client may still return it for its unit during that event), and
M:RegisterCallback(fn) calls fn(plate) when a plate becomes ours or stops being ours, fn(nil) when all did.
Nameplates.lua puts the target overlay on our bar and Overhead.lua the pet's power bar under it.

Not drawn (Blizzard draws them on the UnitFrame, which is invisible): buffs and debuffs, crowd control,
health text, threat glow and colours, elite/rare/quest/PvP icons, the level badge, the soft target icon,
heal prediction and absorbs, the cast icon and cast target, UI widgets on unit plates.

The game's floating names are not nameplates. Beyond nameplate range, and on every unit that gets no
nameplate (by default friendly players and friendly NPCs), the client itself draws the unit's name in the
world; no addon can restyle that text, it has no frame and no event. It is governed by the "UnitName..."
CVars of the game's Names options (Blizzard_SettingsDefinitions_Frame/Nameplates.lua). So next to our plates
there are names in the game's look, and a unit walking into nameplate range swaps from one to the other.
The "hideNames" setting (off unless asked for) sets those CVars to 0 while minimal nameplates run and puts
back what they were, the way Overhead.lua handles the friendly nameplate CVars. The player's own name
(UnitNameOwn) is left alone.

Font: ns.db.plates.font is a font's name, or "default" for the game's own (STANDARD_TEXT_FONT).
ns.db.plates.targetFontSize is its size on the current target's plate and ns.db.plates.fontSize on all others
(the cast text is one smaller). targetFontSize has no default: until one of the two is changed, the target's
plate uses fontSize. All three are set on the settings page and apply at once, to the plates in use and to the
pooled ones; a plate changes size when it becomes the target or stops being it. The font names are those of LibSharedMedia-3.0, the library other
addons use to share their fonts: if one of them loaded it, every font in it is offered, else only the game's
fonts in GAME_FONTS. Movie UI does not ship the library. A name that is not known (its addon is gone, or
registers it later) or a file the client refuses is drawn in the default font, and the choice is kept.
Nameplates.lua uses the same font through M:ApplyFont(fontString, size), M:GetTargetFontSize()
and M:RegisterFontCallback(fn), also while minimal nameplates are off.

Settings: ns.db.plates.enabled (settings page, /mui plates), ns.db.plates.hideFull (settings page,
/mui plates full), ns.db.plates.hideNames (settings page, /mui plates names) and the font above. /mui plates
status prints how many of the game's nameplates are ours. The other sizes are read when a plate frame is
created, so a changed one applies after /reload.
]]

local M = {}
ns.Plates = M

M.FONT_DEFAULT = "default" -- the game's own font; not a font name
M.MIN_FONT_SIZE, M.MAX_FONT_SIZE = 6, 20

ns.defaults.plates = {
	enabled = true,
	hideFull = true,  -- a health bar at 100% is hidden (the name stays), except on the current target
	hideNames = false, -- the game's own floating names (drawn where there is no nameplate) are switched off
	-- savedNames = { cvar = value }: what the name CVars were before hideNames changed them
	width = 96,
	healthHeight = 5,
	castHeight = 3,
	font = M.FONT_DEFAULT, -- or a font's name, see "Font" above
	fontSize = 9,
	-- targetFontSize: the size on the current target's plate; not set = fontSize
	markSize = 14,
}

local WHITE = "Interface\\Buttons\\WHITE8X8"
local RAID_ICONS = "Interface\\TargetingFrame\\UI-RaidTargetingIcons"
local FADE = 0.2             -- seconds, a health bar appearing or going away
local NAME_GAP = 3           -- between the health bar and the name above it
local LEVEL_GAP = 3          -- between the name and the level
local CAST_GAP = 2           -- between the health bar and the cast bar
local MARK_GAP = 4           -- between the raid target marker and the health bar
local OUTLINE_ALPHA = 0.4    -- the target's outline: white at this alpha over the dark rim

local BAR_COLOR = {
	hostile = { 0.85, 0.22, 0.2 },
	neutral = { 0.9, 0.78, 0.25 },
	friendly = { 0.15, 0.8, 0.2 }, -- Overhead.lua's health colour
	tapped = { 0.55, 0.55, 0.55 },
}
-- The same, lighter: with the bar hidden at full health the name is all there is to tell them apart.
local NAME_COLOR = {
	hostile = { 1, 0.62, 0.58 },
	neutral = { 1, 0.93, 0.6 },
	friendly = { 0.7, 1, 0.72 },
	tapped = { 0.7, 0.7, 0.7 },
}
local CAST_COLOR = { 1, 0.75, 0.25 }
local CAST_LOCKED_COLOR = { 0.6, 0.6, 0.6 } -- cannot be interrupted
local LEVEL_COLOR = { 0.85, 0.85, 0.85 }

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

local function index(t, key)
	return t[key]
end

-- A field of a (Blizzard) table, read without writing anything; nil if it errors or is secret.
local function field(t, key)
	if type(t) ~= "table" then
		return nil
	end
	local ok, v = pcall(index, t, key)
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
	return ns.db and ns.db.plates or ns.defaults.plates
end

local function setting(key)
	local v = tonumber(db()[key])
	if v == nil then
		v = ns.defaults.plates[key]
	end
	return v
end

-- Health percent (0..1) -> bar alpha: shown until full. nil = not built yet, false = not available.
local fullCurve

local function getFullCurve()
	if fullCurve == nil then
		fullCurve = false
		if C_CurveUtil and C_CurveUtil.CreateCurve then
			local ok, curve = pcall(function()
				local c = C_CurveUtil.CreateCurve()
				if Enum and Enum.LuaCurveType and Enum.LuaCurveType.Linear and c.SetType then
					c:SetType(Enum.LuaCurveType.Linear)
				end
				c:AddPoint(0, 1)
				c:AddPoint(0.995, 1)
				c:AddPoint(1, 0)
				return c
			end)
			if ok and curve then
				fullCurve = curve
			end
		end
	end
	return fullCurve or nil
end

-------------------------------------------------------------------------------
-- State
-------------------------------------------------------------------------------

local supported = false
local running = false
local pool = {}        -- plate frames not in use
local byPlate = {}     -- [Blizzard plate] = our frame on it
local byUnit = {}      -- [nameplate unit token] = the same frame
local leaving = {}     -- [Blizzard plate] = true from its NAME_PLATE_UNIT_REMOVED until the next frame
local leavingTimer = false
local targetFrame      -- our frame on the current target's plate, or nil
local callbacks = {}   -- other modules: fn(plate) / fn(nil)
local fontCallbacks = {} -- other modules: fn() after the font or a size changed
local changedCallback  -- set by Settings.lua: a setting changed from outside the settings page

local function notify(plate)
	for i = 1, #callbacks do
		pcall(callbacks[i], plate)
	end
end

-------------------------------------------------------------------------------
-- Blizzard's UnitFrame: invisible while the plate is ours
-------------------------------------------------------------------------------

local hooked = {}        -- [UnitFrame] = true once its SetAlpha is hooked (for the session)
local blizzardAlpha = {} -- [UnitFrame] = the last alpha Blizzard set on it
local concealed = {}     -- [UnitFrame] = true while we keep it at alpha 0
local highlightOf = {}   -- [UnitFrame] = its selectionHighlight while we made it follow its parent's alpha
local selfCall = false   -- true while we are the caller of SetAlpha (recursion guard for the hook)

local function setAlpha(unitFrame, alpha)
	selfCall = true
	pcall(unitFrame.SetAlpha, unitFrame, alpha)
	selfCall = false
end

-- Runs after every SetAlpha on a hooked UnitFrame, including our own (those return through selfCall).
local function onUnitFrameSetAlpha(unitFrame, alpha)
	if selfCall then
		return
	end
	alpha = plainNumber(alpha)
	if alpha then
		blizzardAlpha[unitFrame] = alpha
	end
	if concealed[unitFrame] then
		setAlpha(unitFrame, 0) -- Blizzard just made it visible again
	end
end

-- Makes Blizzard's UnitFrame invisible. Returns false if that cannot be done (then the plate stays Blizzard's).
local function conceal(unitFrame)
	if not hooked[unitFrame] then
		if type(unitFrame.SetAlpha) ~= "function" or type(unitFrame.GetAlpha) ~= "function" then
			return false
		end
		-- Read before we ever change it: this is Blizzard's value.
		blizzardAlpha[unitFrame] = plainNumber(read(unitFrame.GetAlpha, unitFrame)) or 1
		if not pcall(hooksecurefunc, unitFrame, "SetAlpha", onUnitFrameSetAlpha) then
			return false
		end
		hooked[unitFrame] = true
	end
	concealed[unitFrame] = true
	setAlpha(unitFrame, 0)
	local alpha = plainNumber(read(unitFrame.GetAlpha, unitFrame))
	if alpha and alpha > 0.01 then
		concealed[unitFrame] = nil -- the client did not take it: leave the plate to Blizzard rather than draw two
		return false
	end

	local highlight = field(unitFrame, "selectionHighlight")
	if type(highlight) == "table" and not highlightOf[unitFrame]
		and type(highlight.SetIgnoreParentAlpha) == "function" and type(highlight.IsIgnoringParentAlpha) == "function"
		and read(highlight.IsIgnoringParentAlpha, highlight) == true
		and pcall(highlight.SetIgnoreParentAlpha, highlight, false) then
		highlightOf[unitFrame] = highlight
	end
	return true
end

-- Gives the UnitFrame back as Blizzard last set it.
local function reveal(unitFrame)
	if not concealed[unitFrame] then
		return
	end
	concealed[unitFrame] = nil
	setAlpha(unitFrame, blizzardAlpha[unitFrame] or 1)
	local highlight = highlightOf[unitFrame]
	if highlight then
		highlightOf[unitFrame] = nil
		pcall(highlight.SetIgnoreParentAlpha, highlight, true)
	end
end

-------------------------------------------------------------------------------
-- Font
-------------------------------------------------------------------------------

-- The game's fonts with Latin letters (Blizzard_Fonts_Shared), under their LibSharedMedia names.
local GAME_FONTS = {
	["Arial Narrow"] = "Fonts\\ARIALN.TTF",
	["Friz Quadrata TT"] = "Fonts\\FRIZQT__.TTF",
	["Morpheus"] = "Fonts\\MORPHEUS.TTF",
}

local function defaultFont()
	return STANDARD_TEXT_FONT or GAME_FONTS["Friz Quadrata TT"]
end

-- LibSharedMedia-3.0 if another addon loaded it, else nil.
local function sharedMedia()
	if type(LibStub) ~= "table" and type(LibStub) ~= "function" then
		return nil
	end
	local ok, lib = pcall(LibStub, "LibSharedMedia-3.0", true)
	return ok and type(lib) == "table" and lib or nil
end

-- [name] = file of every font there is to choose from. Not to be changed: it can be the library's own table.
local function knownFonts()
	local lib = sharedMedia()
	if lib and type(lib.HashTable) == "function" then
		local ok, fonts = pcall(lib.HashTable, lib, "font")
		if ok and type(fonts) == "table" and next(fonts) ~= nil then
			return fonts
		end
	end
	-- These files have no Cyrillic, Korean or Chinese letters: only for clients whose own font is one of them.
	if string.find(string.upper(defaultFont()), "FRIZQT__.TTF", 1, true) then
		return GAME_FONTS
	end
	return {}
end

local function trySetFont(fs, file, size)
	local ok, result = pcall(fs.SetFont, fs, file, size, "OUTLINE")
	return ok and result ~= false
end

-- Puts the chosen font on a font string, or the default font if that one cannot be had.
function M:ApplyFont(fs, size)
	local name = self:GetFont()
	local file = name ~= M.FONT_DEFAULT and knownFonts()[name] or nil
	if file and trySetFont(fs, file, size) then
		return
	end
	if not trySetFont(fs, defaultFont(), size) and GameFontHighlightSmall then
		fs:SetFontObject(GameFontHighlightSmall)
	end
end

local function fontSizeFor(f)
	return f == targetFrame and M:GetTargetFontSize() or M:GetFontSize()
end

local function applyFonts(f)
	local size = fontSizeFor(f)
	f.fontSize = size
	M:ApplyFont(f.name, size)
	M:ApplyFont(f.level, size)
	M:ApplyFont(f.castText, math.max(M.MIN_FONT_SIZE, size - 1))
end

-- The plate may have become the target's, or stopped being it.
local function updateFontSize(f)
	if f.fontSize ~= fontSizeFor(f) then
		applyFonts(f)
	end
end

-- The font or a size changed: every plate frame there is, then the other modules.
local function fontChanged()
	for _, f in pairs(byPlate) do
		applyFonts(f)
	end
	for i = 1, #pool do
		applyFonts(pool[i])
	end
	for i = 1, #fontCallbacks do
		pcall(fontCallbacks[i])
	end
end

-- An addon can register its fonts after the first plates were drawn (one that loads on demand): if the chosen
-- font is among them, use it now.
local watchingFonts = false
local function watchFonts()
	if watchingFonts then
		return
	end
	local lib = sharedMedia()
	if lib and type(lib.RegisterCallback) == "function" then
		watchingFonts = pcall(lib.RegisterCallback, "MovieUI", "LibSharedMedia_Registered", function(_, mediaType, name)
			if mediaType == "font" and name == M:GetFont() then
				fontChanged()
			end
		end)
	end
end

-------------------------------------------------------------------------------
-- Frames
-------------------------------------------------------------------------------

-- A thin flat bar with a dark background 1px larger than the bar, as in Overhead.lua.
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
	return bar
end

-- The target's outline: four 1px lines on the bar's dark rim. No glow and no change of size.
local function createOutline(bar)
	local holder = CreateFrame("Frame", nil, bar)
	holder:SetAllPoints(bar)
	holder:EnableMouse(false)
	-- A line between two corners of the bar, moved out onto the rim by the offsets.
	local function line(point1, x1, y1, point2, x2, y2, horizontal)
		local t = holder:CreateTexture(nil, "BORDER")
		t:SetColorTexture(1, 1, 1, OUTLINE_ALPHA)
		t:SetPoint(point1, holder, point1, x1, y1)
		t:SetPoint(point2, holder, point2, x2, y2)
		if horizontal then
			t:SetHeight(1)
		else
			t:SetWidth(1)
		end
	end
	line("TOPLEFT", -1, 1, "TOPRIGHT", 1, 1, true)        -- above the bar, corners included
	line("BOTTOMLEFT", -1, -1, "BOTTOMRIGHT", 1, -1, true) -- below
	line("TOPLEFT", -1, 0, "BOTTOMLEFT", -1, 0, false)     -- left, between the two
	line("TOPRIGHT", 1, 0, "BOTTOMRIGHT", 1, 0, false)     -- right
	holder:Hide()
	return holder
end

local onUnitEvent -- defined with the events

local function createPlate()
	local f = CreateFrame("Frame", nil, UIParent)
	f:EnableMouse(false)
	f:Hide()

	local healthHeight = math.max(2, setting("healthHeight"))
	f:SetSize(math.max(20, setting("width")), healthHeight)

	f.health = createBar(f, healthHeight)
	f.health:SetAllPoints(f)
	f.health:SetAlpha(0)
	f.outline = createOutline(f.health)

	-- Texts belong to the plate frame, not to the health bar: the bar's alpha goes to 0 at full health.
	f.name = f:CreateFontString(nil, "OVERLAY")
	f.name:SetPoint("BOTTOM", f, "TOP", 0, NAME_GAP)
	f.name:SetJustifyH("CENTER")
	if f.name.SetWordWrap then
		f.name:SetWordWrap(false)
	end

	f.level = f:CreateFontString(nil, "OVERLAY")
	f.level:SetPoint("LEFT", f.name, "RIGHT", LEVEL_GAP, 0)
	f.level:Hide()

	f.cast = createBar(f, math.max(1, setting("castHeight")))
	f.cast:SetStatusBarColor(CAST_COLOR[1], CAST_COLOR[2], CAST_COLOR[3])
	f.cast:Hide()
	f.castText = f.cast:CreateFontString(nil, "OVERLAY")
	f.castText:SetPoint("TOP", f.cast, "BOTTOM", 0, -2)
	f.castText:SetJustifyH("CENTER")
	if f.castText.SetWordWrap then
		f.castText:SetWordWrap(false)
	end
	applyFonts(f)

	local markSize = math.max(6, setting("markSize"))
	f.mark = f:CreateTexture(nil, "ARTWORK")
	f.mark:SetTexture(RAID_ICONS)
	f.mark:SetSize(markSize, markSize)
	f.mark:SetPoint("RIGHT", f, "LEFT", -MARK_GAP, 0)
	f.mark:Hide()

	f.healthWant = false -- true/false: the plain state we last set; nil: alpha was set from a secret
	f.fresh = true       -- no fade for the first state on a plate
	f:SetScript("OnEvent", onUnitEvent)
	return f
end

-------------------------------------------------------------------------------
-- Health
-------------------------------------------------------------------------------

local function fill(bar, current, maximum)
	bar:SetMinMaxValues(0, maximum)
	bar:SetValue(current)
end

local function setHealthShown(f, want)
	if f.healthWant == want then
		return
	end
	f.healthWant = want
	ns:FadeTo(f.health, want and 1 or 0, f.fresh and 0 or FADE)
end

local function updateHealth(f)
	local unit = f.unit
	local okCurrent, current = pcall(UnitHealth, unit)
	local okMax, maximum = pcall(UnitHealthMax, unit)
	local filled = okCurrent and okMax and pcall(fill, f.health, current, maximum)

	if f.nameOnly or not filled then
		setHealthShown(f, false)
	elseif f == targetFrame or not db().hideFull then
		setHealthShown(f, true)
	else
		local c, m = plainNumber(current), plainNumber(maximum)
		if c and m then
			setHealthShown(f, c < m)
		else
			-- Secret values: "is it full?" cannot be tested, the curve's answer goes straight into SetAlpha.
			local curve = getFullCurve()
			local done = false
			if curve and type(UnitHealthPercent) == "function" then
				local ok, alpha = pcall(UnitHealthPercent, unit, true, curve)
				if ok and (isSecret(alpha) or type(alpha) == "number") then
					if f.healthWant ~= nil then
						ns:FadeTo(f.health, 1, 0) -- stops a running fade, which would overwrite the alpha below
						f.healthWant = nil
					end
					done = pcall(f.health.SetAlpha, f.health, alpha)
				end
			end
			if not done then
				setHealthShown(f, true) -- cannot tell whether it is full: show it
			end
		end
	end
	f.fresh = false
end

-------------------------------------------------------------------------------
-- Name, colour, level, raid target marker
-------------------------------------------------------------------------------

local function updateName(f)
	local ok, name = pcall(UnitName, f.unit)
	if not ok or (not isSecret(name) and name == nil) then
		name = ""
	end
	-- The name may be secret: FontString:SetText accepts it.
	if not pcall(f.name.SetText, f.name, name) then
		f.name:SetText("")
	end
end

-- Whether a neutral unit is fighting the player.
local function engaged(unit)
	if type(UnitDetailedThreatSituation) == "function" then
		local ok, _, status = pcall(UnitDetailedThreatSituation, "player", unit)
		if ok and not isSecret(status) then
			return status ~= nil
		end
	end
	-- The threat list is hidden from addons here: a neutral unit in combat is taken as fighting.
	return read(UnitAffectingCombat, unit) == true
end

-- What the unit is to the player: "hostile", "neutral", "friendly" or "tapped", and whether its own
-- reaction is neutral (then the threat events can change the answer).
local function classify(unit)
	if read(UnitIsTapDenied, unit) == true and read(UnitPlayerControlled, unit) ~= true then
		return "tapped", false
	end
	if read(UnitIsFriend, "player", unit) == true then
		return "friendly", false
	end
	local reaction = plainNumber(read(UnitReaction, unit, "player"))
	if reaction == nil then
		if read(UnitCanAttack, "player", unit) == false then
			return "friendly", false
		end
		return "hostile", false
	end
	if reaction >= 5 then
		return "friendly", false
	end
	if reaction == 4 then
		if engaged(unit) then
			return "hostile", true
		end
		return "neutral", true
	end
	return "hostile", false
end

local function updateColor(f)
	local kind, neutral = classify(f.unit)
	f.neutral = neutral
	if kind == f.kind then
		return
	end
	f.kind = kind
	local c = BAR_COLOR[kind]
	f.health:SetStatusBarColor(c[1], c[2], c[3])
	c = NAME_COLOR[kind]
	f.name:SetTextColor(c[1], c[2], c[3])
end

-- The level, only on the current target's plate.
local function updateLevel(f)
	local level = (f == targetFrame) and plainNumber(read(UnitLevel, f.unit)) or nil
	if not level then
		f.level:Hide()
		return
	end
	local r, g, b = LEVEL_COLOR[1], LEVEL_COLOR[2], LEVEL_COLOR[3]
	if level > 0 then
		if read(UnitCanAttack, "player", f.unit) == true and type(GetCreatureDifficultyColor) == "function" then
			local ok, color = pcall(GetCreatureDifficultyColor, level)
			if ok and type(color) == "table" then
				local cr, cg, cb = plainNumber(color.r), plainNumber(color.g), plainNumber(color.b)
				if cr and cg and cb then
					r, g, b = cr, cg, cb
				end
			end
		end
		f.level:SetText(tostring(level))
	else
		f.level:SetText("??") -- too high to tell
		r, g, b = 1, 0.3, 0.3
	end
	f.level:SetTextColor(r, g, b)
	f.level:Show()
end

local function updateMark(f)
	local unit = f.unit
	-- As Blizzard's plate: no marker on enemy players.
	local enemyPlayer = read(UnitIsPlayer, unit) == true and read(UnitIsFriend, "player", unit) ~= true
	if not enemyPlayer and type(GetRaidTargetIndex) == "function" then
		local ok, markIndex = pcall(GetRaidTargetIndex, unit)
		-- The index may be secret: it only goes into the texture, which picks the cell itself.
		if ok and (isSecret(markIndex) or type(markIndex) == "number")
			and pcall(f.mark.SetSpriteSheetCell, f.mark, markIndex,
				RAID_TARGET_TEXTURE_ROWS or 4, RAID_TARGET_TEXTURE_COLUMNS or 4) then
			f.mark:Show()
			return
		end
	end
	f.mark:Hide()
end

-------------------------------------------------------------------------------
-- Cast bar
-------------------------------------------------------------------------------

-- Used only when the client cannot drive the bar from a duration object: the bar's range is the cast's
-- start and end time (milliseconds, possibly secret) and its value is the clock.
local function castOnUpdate(bar)
	bar:SetValue(GetTime() * 1000)
end

local function setCastClock(bar, on)
	if bar.clock ~= on then
		bar.clock = on
		bar:SetScript("OnUpdate", on and castOnUpdate or nil)
	end
end

local function secretCastColor(bar, locked)
	local eval = C_CurveUtil.EvaluateColorValueFromBoolean
	bar:SetStatusBarColor(
		eval(locked, CAST_LOCKED_COLOR[1], CAST_COLOR[1]),
		eval(locked, CAST_LOCKED_COLOR[2], CAST_COLOR[2]),
		eval(locked, CAST_LOCKED_COLOR[3], CAST_COLOR[3]))
end

local function hideCast(f)
	if f.casting then
		f.casting = false
		setCastClock(f.cast, false)
		f.cast:Hide()
	end
end

-- The cast bar sits under the health bar. Two other modules put a power bar right under our health bar:
-- Nameplates.lua on the target's plate and Overhead.lua on the pet's. There the cast bar goes below it.
local function placeCast(f)
	local room = 0
	local settings = ns.db
	if settings and f == targetFrame then
		local n = settings.nameplates
		if n and n.enabled then
			room = (tonumber(n.powerBarHeight) or 3) + 1
		end
	end
	if settings and f.isPet then
		local o = settings.overhead
		if o and o.enabled then
			local petRoom = (tonumber(o.powerHeight) or 4) * (tonumber(o.petScale) or 1) + 1
			if petRoom > room then
				room = petRoom
			end
		end
	end
	local gap = CAST_GAP + room
	if f.castGap == gap then
		return
	end
	f.castGap = gap
	f.cast:ClearAllPoints()
	f.cast:SetPoint("TOPLEFT", f, "BOTTOMLEFT", 0, -gap)
	f.cast:SetPoint("TOPRIGHT", f, "BOTTOMRIGHT", 0, -gap)
end

local INTERPOLATION_IMMEDIATE = (Enum and Enum.StatusBarInterpolation and Enum.StatusBarInterpolation.Immediate) or 0
local DIRECTION_ELAPSED = (Enum and Enum.StatusBarTimerDirection and Enum.StatusBarTimerDirection.ElapsedTime) or 0
local DIRECTION_REMAINING = (Enum and Enum.StatusBarTimerDirection and Enum.StatusBarTimerDirection.RemainingTime) or 1

-- Reads what the unit is casting now and shows, updates or hides the bar. Every cast event comes here.
local function updateCast(f)
	local unit = f.unit
	local bar = f.cast
	local channel = false
	-- isTradeSkill is never secret and nil without a cast: the only value here that may be tested.
	local ok, _, text, _, startMs, endMs, isTradeSkill, _, locked = pcall(UnitCastingInfo, unit)
	if not ok or (not isSecret(isTradeSkill) and isTradeSkill == nil) then
		channel = true
		ok, _, text, _, startMs, endMs, isTradeSkill, locked = pcall(UnitChannelInfo, unit)
	end
	if not ok or (not isSecret(isTradeSkill) and (isTradeSkill == nil or isTradeSkill == true)) then
		hideCast(f) -- nothing, or a profession cast (Blizzard's plate does not show those either)
		return
	end

	local driven = false
	if type(bar.SetTimerDuration) == "function" then
		local getDuration = channel and UnitChannelDuration or UnitCastingDuration
		if type(getDuration) == "function" then
			local okDuration, duration = pcall(getDuration, unit)
			if okDuration and (isSecret(duration) or duration ~= nil) then
				driven = pcall(bar.SetTimerDuration, bar, duration, INTERPOLATION_IMMEDIATE,
					channel and DIRECTION_REMAINING or DIRECTION_ELAPSED)
			end
		end
	end
	if driven then
		setCastClock(bar, false)
	elseif pcall(bar.SetMinMaxValues, bar, startMs, endMs) and pcall(castOnUpdate, bar) then
		setCastClock(bar, true)
	else
		hideCast(f)
		return
	end

	if not pcall(f.castText.SetText, f.castText, text) then
		f.castText:SetText("")
	end

	local colored = false
	if isSecret(locked) then
		colored = C_CurveUtil ~= nil and type(C_CurveUtil.EvaluateColorValueFromBoolean) == "function"
			and pcall(secretCastColor, bar, locked)
	elseif locked == true then
		bar:SetStatusBarColor(CAST_LOCKED_COLOR[1], CAST_LOCKED_COLOR[2], CAST_LOCKED_COLOR[3])
		colored = true
	end
	if not colored then
		bar:SetStatusBarColor(CAST_COLOR[1], CAST_COLOR[2], CAST_COLOR[3])
	end

	if not f.casting then
		f.casting = true
		placeCast(f) -- the other modules may have been switched on or off since the last cast
		bar:Show()
	end
end

-------------------------------------------------------------------------------
-- Unit events: each plate frame is registered for its own unit
-------------------------------------------------------------------------------

local UNIT_HANDLERS = {
	UNIT_HEALTH = updateHealth,
	UNIT_MAXHEALTH = updateHealth,
	UNIT_NAME_UPDATE = function(f)
		updateName(f)
		updateColor(f)
	end,
	-- Also fires when the unit is tapped by someone else.
	UNIT_FACTION = function(f)
		updateColor(f)
		updateMark(f)
	end,
	UNIT_THREAT_LIST_UPDATE = function(f)
		if f.neutral then
			updateColor(f)
		end
	end,
	UNIT_LEVEL = updateLevel,
	UNIT_SPELLCAST_START = updateCast,
	UNIT_SPELLCAST_STOP = updateCast,
	UNIT_SPELLCAST_FAILED = updateCast,
	UNIT_SPELLCAST_INTERRUPTED = updateCast,
	UNIT_SPELLCAST_DELAYED = updateCast,
	UNIT_SPELLCAST_INTERRUPTIBLE = updateCast,
	UNIT_SPELLCAST_NOT_INTERRUPTIBLE = updateCast,
	UNIT_SPELLCAST_CHANNEL_START = updateCast,
	UNIT_SPELLCAST_CHANNEL_UPDATE = updateCast,
	UNIT_SPELLCAST_CHANNEL_STOP = updateCast,
	UNIT_SPELLCAST_EMPOWER_START = updateCast,
	UNIT_SPELLCAST_EMPOWER_UPDATE = updateCast,
	UNIT_SPELLCAST_EMPOWER_STOP = updateCast,
}

-- Registered with RegisterUnitEvent for the frame's own unit, so the unit argument (which may be secret)
-- is never looked at.
onUnitEvent = function(f, event)
	if not f.unit then
		return
	end
	local handler = UNIT_HANDLERS[event]
	if handler then
		handler(f)
	end
end

local unitEvents      -- the events of UNIT_HANDLERS this client knows, built on the first plate
local function registerUnitEvents(f, unit)
	if unitEvents then
		for i = 1, #unitEvents do
			f:RegisterUnitEvent(unitEvents[i], unit)
		end
		return
	end
	-- First plate: an event this client does not know raises an error, so try each one once.
	unitEvents = {}
	for event in pairs(UNIT_HANDLERS) do
		if pcall(f.RegisterUnitEvent, f, event, unit) then
			unitEvents[#unitEvents + 1] = event
		end
	end
end

-------------------------------------------------------------------------------
-- Attach / release
-------------------------------------------------------------------------------

-- The unit's nameplate if the game shows one that addons may use, else nil.
local function plateFor(unit)
	local ok, plate = pcall(C_NamePlate.GetNamePlateForUnit, unit)
	if not ok or isSecret(plate) or type(plate) ~= "table" or forbidden(plate) then
		return nil
	end
	return plate
end

-- Plates that are not a unit with health stay Blizzard's.
local function special(unit)
	return read(UnitNameplateShowsWidgetsOnly, unit) == true
		or read(UnitIsGameObject, unit) == true
		or read(WorldLootObjectExists, unit) == true
end

local function refreshPlate(f)
	-- Blizzard hides its health bar where the game shows only a name (see the header).
	local bar = field(field(f.unitFrame, "HealthBarsContainer"), "healthBar")
	f.nameOnly = (type(bar) == "table" and not forbidden(bar) and not shown(bar)) or false
	f.isPet = read(UnitIsUnit, f.unit, "pet") == true
	f.outline:SetShown(f == targetFrame)
	updateFontSize(f)
	updateName(f)
	updateColor(f)
	updateHealth(f)
	updateLevel(f)
	updateMark(f)
	placeCast(f)
	updateCast(f)
end

local function release(f)
	local unit, plate, unitFrame = f.unit, f.plate, f.unitFrame
	if unit and byUnit[unit] == f then
		byUnit[unit] = nil
	end
	if plate and byPlate[plate] == f then
		byPlate[plate] = nil
	end
	if targetFrame == f then
		targetFrame = nil
	end
	f.unit, f.plate, f.unitFrame = nil, nil, nil

	f:UnregisterAllEvents()
	f:Hide()
	f:ClearAllPoints()
	pcall(f.SetParent, f, UIParent)

	-- Back to the state of a new frame, so nothing of the last unit shows on the next one.
	hideCast(f)
	f.outline:Hide()
	f.level:Hide()
	f.mark:Hide()
	f.healthWant = false
	ns:FadeTo(f.health, 0, 0) -- also stops a running fade
	f.fresh = true
	f.kind = nil
	f.neutral = false
	f.nameOnly = false
	f.isPet = false

	if unitFrame then
		reveal(unitFrame)
	end
	pool[#pool + 1] = f
end

local function acquire()
	local n = #pool
	if n > 0 then
		local f = pool[n]
		pool[n] = nil
		return f
	end
	return createPlate()
end

-- Parents our frame to the plate (so the client moves, scales and fades it with the plate) and puts it at
-- the height of Blizzard's health bar, centred on the plate.
local function anchor(f, plate, unitFrame)
	if not pcall(f.SetParent, f, plate) then
		return false
	end
	f:ClearAllPoints()
	local container = field(unitFrame, "HealthBarsContainer")
	if type(container) == "table" and not forbidden(container) then
		-- Blizzard's bar ends early on the right where a level badge sits beside it, so its centre is left of
		-- the plate's (NamePlateUnitFrameMixin:UpdateAnchors: HealthBarsContainer is anchored to both top
		-- corners of CastBarsContainer, which spans the plate, less the badge). Half the difference in width
		-- is the way back to the middle of the plate.
		local x = 0
		local castBars = field(unitFrame, "CastBarsContainer")
		if type(castBars) == "table" and not forbidden(castBars) then
			local full = plainNumber(read(castBars.GetWidth, castBars))
			local short = plainNumber(read(container.GetWidth, container))
			if full and short and short > 0 and full > short and full - short < 80 then
				x = (full - short) / 2
			end
		end
		if pcall(f.SetPoint, f, "CENTER", container, "CENTER", x, 0) then
			return true
		end
		f:ClearAllPoints()
	end
	return (pcall(f.SetPoint, f, "CENTER", plate, "CENTER", 0, 0))
end

local function applyTarget(f)
	f.outline:SetShown(f == targetFrame)
	updateFontSize(f)
	updateLevel(f)
	updateHealth(f) -- the target's bar always shows
	placeCast(f)
end

-- Finds the target's plate among ours and moves the level, the outline and the target's font size.
local function updateTarget()
	local f = nil
	local okExists, exists = pcall(UnitExists, "target")
	if okExists and (isSecret(exists) or exists) then
		local plate = plateFor("target")
		if plate then
			f = byPlate[plate]
		end
	end
	if f == targetFrame then
		return
	end
	local old = targetFrame
	targetFrame = f
	if old then
		applyTarget(old)
	end
	if f then
		applyTarget(f)
	end
end

local attach

local function attachLater(unit)
	if C_Timer and C_Timer.After then
		C_Timer.After(0, function()
			attach(unit, true)
		end)
	end
end

attach = function(unit, isRetry)
	if not running or isSecret(unit) or type(unit) ~= "string" then
		return
	end
	-- Normally nothing of ours is left for this unit or on this plate (NAME_PLATE_UNIT_REMOVED came first).
	local stale = byUnit[unit]
	if stale then
		local stalePlate = stale.plate
		release(stale)
		notify(stalePlate)
	end
	local plate = plateFor(unit)
	if not plate then
		return -- no plate, or a forbidden one
	end
	stale = byPlate[plate]
	if stale then
		release(stale)
	end
	leaving[plate] = nil

	local unitFrame = field(plate, "UnitFrame")
	if unitFrame == nil then
		-- Blizzard's driver handles this event too and normally runs first. If it has not put a UnitFrame
		-- on the plate yet, look again on the next frame.
		if not isRetry then
			attachLater(unit)
		end
		return
	end
	if type(unitFrame) ~= "table" or forbidden(unitFrame) or special(unit) or not conceal(unitFrame) then
		return -- stays Blizzard's
	end

	local f = acquire()
	if not anchor(f, plate, unitFrame) then
		f:ClearAllPoints()
		pcall(f.SetParent, f, UIParent)
		pool[#pool + 1] = f
		reveal(unitFrame)
		return
	end
	f.unit, f.plate, f.unitFrame = unit, plate, unitFrame
	byUnit[unit] = f
	byPlate[plate] = f
	pcall(registerUnitEvents, f, unit)
	f:Show()
	updateTarget() -- first, so the target's plate starts with its bar shown instead of fading in
	refreshPlate(f)
	notify(plate)
end

local function clearLeaving()
	leavingTimer = false
	for plate in pairs(leaving) do
		leaving[plate] = nil
	end
end

local function detach(unit)
	if isSecret(unit) or type(unit) ~= "string" then
		return
	end
	local f = byUnit[unit]
	if not f then
		return
	end
	local plate = f.plate
	-- The client may still return this plate for its unit while the event runs: the other modules ask
	-- M:IsLeaving before they anchor to it.
	if plate and C_Timer and C_Timer.After then
		leaving[plate] = true
		if not leavingTimer then
			leavingTimer = true
			C_Timer.After(0, clearLeaving)
		end
	end
	release(f)
	notify(plate)
end

-- Every plate the game shows now.
local function attachAll()
	if type(C_NamePlate.GetNamePlates) ~= "function" then
		return
	end
	local ok, plates = pcall(C_NamePlate.GetNamePlates)
	if not ok or isSecret(plates) or type(plates) ~= "table" then
		return
	end
	for _, plate in pairs(plates) do
		if not isSecret(plate) and type(plate) == "table" and not forbidden(plate) and not byPlate[plate] then
			-- NamePlateBaseMixin:SetUnit keeps the token in plate.unitToken, CompactUnitFrame_SetUnit in UnitFrame.unit.
			local unit = field(plate, "unitToken") or field(field(plate, "UnitFrame"), "unit")
				or field(plate, "namePlateUnitToken")
			if type(unit) == "string" then
				attach(unit, true)
			end
		end
	end
end

local function releaseAll()
	for _, f in pairs(byPlate) do
		release(f) -- clears its own key, which is allowed while iterating
	end
	for _, f in pairs(byUnit) do
		release(f)
	end
	-- Nothing of ours is left on any plate; make sure no UnitFrame stays invisible.
	for unitFrame in pairs(concealed) do
		reveal(unitFrame)
	end
	targetFrame = nil
end

-- After a nameplate option changed: Blizzard may have laid its plate out differently.
local function refreshAll()
	for _, f in pairs(byPlate) do
		anchor(f, f.plate, f.unitFrame)
		refreshPlate(f)
	end
end

local refreshPending = false
local function refreshAllSoon()
	if refreshPending or not running then
		return
	end
	if not (C_Timer and C_Timer.After) then
		refreshAll()
		return
	end
	refreshPending = true
	C_Timer.After(0, function()
		refreshPending = false
		if running then
			refreshAll()
			notify(nil) -- a plate may have gone from bar to name only or back
		end
	end)
end

-------------------------------------------------------------------------------
-- The game's floating names
-------------------------------------------------------------------------------

-- The CVars of the game's Names options, and the per-kind ones older clients have. One this client does
-- not know reads as nil and is skipped. UnitNameOwn (the player's own name) is not in the list.
local NAME_CVARS = {
	"UnitNameFriendlyPlayerName", "UnitNameFriendlyMinionName",
	"UnitNameFriendlyPetName", "UnitNameFriendlyGuardianName", "UnitNameFriendlyTotemName",
	"UnitNameEnemyPlayerName", "UnitNameEnemyMinionName",
	"UnitNameEnemyPetName", "UnitNameEnemyGuardianName", "UnitNameEnemyTotemName",
	"UnitNameNPC", "UnitNameFriendlySpecialNPCName", "UnitNameHostleNPC", "UnitNameInteractiveNPC",
	"UnitNameNonCombatCreatureName",
}

local function getCVar(name)
	local get = (C_CVar and C_CVar.GetCVar) or GetCVar
	local v = read(get, name)
	if v == nil then
		return nil
	end
	return tostring(v)
end

local function setCVar(name, value)
	local set = (C_CVar and C_CVar.SetCVar) or SetCVar
	if type(set) ~= "function" then
		return false
	end
	return (pcall(set, name, value))
end

local namesNoticePrinted = false

-- Switches the game's floating names off while the option applies and puts them back when it does not.
-- Always run through ns:RunOutOfCombat; it reads the settings when it runs, so switching twice in one
-- fight never applies a stale state.
local function applyHideNames()
	local s = ns.db and ns.db.plates
	if not s then
		return
	end
	if supported and s.enabled and s.hideNames and ns:IsEnabled() then
		local changed = false
		for _, name in ipairs(NAME_CVARS) do
			local current = getCVar(name)
			if current ~= nil and current ~= "0" and setCVar(name, "0") then
				if type(s.savedNames) ~= "table" then
					s.savedNames = {}
				end
				if s.savedNames[name] == nil then
					s.savedNames[name] = current
				end
				changed = true
			end
		end
		if changed and not namesNoticePrinted then
			namesNoticePrinted = true
			ns:Print("switched off the game's floating names. /mui plates names brings them back.")
		end
	elseif type(s.savedNames) == "table" then
		for _, name in ipairs(NAME_CVARS) do
			local saved = s.savedNames[name]
			-- Only what is still as we set it; a value the user changed since is theirs.
			if saved ~= nil and getCVar(name) == "0" then
				setCVar(name, saved)
			end
		end
		s.savedNames = nil
	end
end

-- For /mui plates status: how many of the game's nameplates are ours, and whether the game still draws
-- floating names. Tells a nameplate we failed to take over from a name that never was a nameplate.
local function printStatus()
	if not supported then
		ns:Print("minimal nameplates are not available on this client.")
		return
	end
	local total, ours, objects, unready, other = 0, 0, 0, 0, 0
	local ok, plates = pcall(C_NamePlate.GetNamePlates)
	if ok and not isSecret(plates) and type(plates) == "table" then
		for _, plate in pairs(plates) do
			if not isSecret(plate) and type(plate) == "table" and not forbidden(plate) then
				total = total + 1
				local unit = field(plate, "unitToken") or field(field(plate, "UnitFrame"), "unit")
				if byPlate[plate] then
					ours = ours + 1
				elseif type(unit) == "string" and special(unit) then
					objects = objects + 1
				elseif field(plate, "UnitFrame") == nil then
					unready = unready + 1
				else
					other = other + 1
				end
			end
		end
	end
	ns:Print(string.format("the game shows %d nameplates: %d minimal, %d objects or widgets left to the game, %d not taken over.",
		total, ours, objects, unready + other))
	local known, on = 0, 0
	for _, name in ipairs(NAME_CVARS) do
		local v = getCVar(name)
		if v ~= nil then
			known = known + 1
			if v ~= "0" then
				on = on + 1
			end
		end
	end
	if on > 0 then
		ns:Print(string.format("the game's floating names are on (%d of %d kinds). They are drawn where a unit has no nameplate; /mui plates names hides them.",
			on, known))
	else
		ns:Print("the game's floating names are off.")
	end
	if not running then
		ns:Print("minimal nameplates are " .. (db().enabled and "waiting for Movie UI to be switched on." or "off."))
	end
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------

local eventsRegistered = false
local function registerGlobalEvents()
	if eventsRegistered then
		return
	end
	eventsRegistered = true

	ns:RegisterEvent("NAME_PLATE_UNIT_ADDED", function(_, unit)
		attach(unit, false)
	end)
	ns:RegisterEvent("NAME_PLATE_UNIT_REMOVED", function(_, unit)
		if running then
			detach(unit)
		end
	end)
	ns:RegisterEvent("PLAYER_TARGET_CHANGED", function()
		if running then
			updateTarget()
		end
	end)
	ns:RegisterEvent("RAID_TARGET_UPDATE", function()
		if running then
			for _, f in pairs(byPlate) do
				updateMark(f)
			end
		end
	end)
	ns:RegisterEvent("PLAYER_ENTERING_WORLD", function()
		if running then
			releaseAll()
			attachAll()
			updateTarget()
			notify(nil)
		end
	end)
	-- Values turn secret or plain again at the edges of combat.
	for _, event in ipairs({ "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED" }) do
		ns:RegisterEvent(event, function()
			if running then
				for _, f in pairs(byPlate) do
					updateHealth(f)
				end
			end
		end)
	end
	-- A nameplate option may change where Blizzard shows only a name. Blizzard applies it from its own
	-- CVar callbacks, so look on the next frame.
	ns:RegisterEvent("CVAR_UPDATE", function(_, name)
		if not running then
			return
		end
		name = plain(name)
		if type(name) == "string" and string.find(string.lower(name), "nameplate", 1, true) then
			refreshAllSoon()
		end
	end)
end

-------------------------------------------------------------------------------
-- Enable / disable
-------------------------------------------------------------------------------

local function start()
	if running or not supported then
		return
	end
	running = true
	attachAll()
	updateTarget()
	notify(nil)
end

-- Every plate is Blizzard's again: our frames are released and every UnitFrame gets its alpha back.
local function stop()
	if not running then
		return
	end
	releaseAll()
	running = false
	clearLeaving()
	notify(nil)
end

-- Called at login and on every switch-on. The global events are registered once (they do nothing
-- while not running); start() is a no-op when already running.
function M:OnEnable()
	supported = C_NamePlate ~= nil and type(C_NamePlate.GetNamePlateForUnit) == "function"
		and type(hooksecurefunc) == "function"
	if not supported then
		return -- no nameplate API on this client: stay off silently
	end
	registerGlobalEvents()
	watchFonts()
	if db().enabled then
		start()
	end
	ns:RunOutOfCombat(applyHideNames)
end

-- Master switch off: Blizzard's nameplates exactly as they were. The setting is not changed.
function M:OnDisable()
	stop()
	ns:RunOutOfCombat(applyHideNames) -- puts the game's floating names back if we switched them off
end

function M:IsOn()
	return db().enabled and true or false
end

-- The module's own on/off (settings page, /mui plates). While Movie UI is switched off only the
-- setting changes; it applies at the next switch-on.
function M:SetOn(on)
	on = on and true or false
	local s = ns.db and ns.db.plates
	if s then
		s.enabled = on
	end
	if not on then
		stop()
	elseif ns:IsEnabled() then
		start()
	end
	ns:RunOutOfCombat(applyHideNames)
	if changedCallback then
		pcall(changedCallback)
	end
end

function M:IsHideFull()
	return db().hideFull and true or false
end

function M:SetHideFull(on)
	local s = ns.db and ns.db.plates
	if not s then
		return
	end
	s.hideFull = on and true or false
	for _, f in pairs(byPlate) do
		updateHealth(f)
	end
	if changedCallback then
		pcall(changedCallback)
	end
end

function M:IsHideNames()
	return db().hideNames and true or false
end

-- Whether the game's own floating names are switched off while minimal nameplates run. Changes game
-- options (the "UnitName..." CVars), so it is off unless asked for; what they were is put back.
function M:SetHideNames(on)
	local s = ns.db and ns.db.plates
	if not s then
		return
	end
	s.hideNames = on and true or false
	ns:RunOutOfCombat(applyHideNames)
	if changedCallback then
		pcall(changedCallback)
	end
end

-- The chosen font's name, or M.FONT_DEFAULT.
function M:GetFont()
	local name = db().font
	if type(name) ~= "string" or name == "" then
		return M.FONT_DEFAULT
	end
	return name
end

function M:SetFont(name)
	local s = ns.db and ns.db.plates
	if not s or type(name) ~= "string" or name == s.font then
		return
	end
	s.font = name
	fontChanged()
end

local function clampFontSize(size)
	return math.min(M.MAX_FONT_SIZE, math.max(M.MIN_FONT_SIZE, math.floor(size + 0.5)))
end

-- The size on every plate but the target's.
function M:GetFontSize()
	return clampFontSize(setting("fontSize"))
end

-- The size on the target's plate.
function M:GetTargetFontSize()
	return clampFontSize(tonumber(db().targetFontSize) or setting("fontSize"))
end

function M:SetFontSize(size)
	local s = ns.db and ns.db.plates
	size = tonumber(size)
	if not s or not size or size == s.fontSize then
		return
	end
	if s.targetFontSize == nil then
		s.targetFontSize = self:GetTargetFontSize() -- from here on the two are separate: the target's stays as it was
	end
	s.fontSize = size
	fontChanged()
end

function M:SetTargetFontSize(size)
	local s = ns.db and ns.db.plates
	size = tonumber(size)
	if not s or not size or size == s.targetFontSize then
		return
	end
	s.targetFontSize = size
	fontChanged()
end

-- The names to choose from, sorted, and the known ones as a set. The chosen name is always in the list, also
-- when its font is not there.
function M:GetFontNames()
	local names, known = {}, {}
	for name in pairs(knownFonts()) do
		if type(name) == "string" then
			known[name] = true
			names[#names + 1] = name
		end
	end
	local chosen = self:GetFont()
	if chosen ~= M.FONT_DEFAULT and not known[chosen] then
		names[#names + 1] = chosen
	end
	table.sort(names, function(a, b)
		local la, lb = string.lower(a), string.lower(b)
		if la ~= lb then
			return la < lb
		end
		return a < b
	end)
	return names, known
end

-- fn(): the font or a size changed, apply it again (M:ApplyFont).
function M:RegisterFontCallback(fn)
	if type(fn) == "function" then
		fontCallbacks[#fontCallbacks + 1] = fn
	end
end

function M:SetChangedCallback(fn)
	changedCallback = type(fn) == "function" and fn or nil
end

-- For Nameplates.lua and Overhead.lua. Our health bar, our frame and our name on a Blizzard plate, and
-- whether the plate draws health at all (false where the game shows only a name); nil when minimal
-- nameplates are off or the plate is left to Blizzard.
function M:GetBar(plate)
	local f = running and plate ~= nil and byPlate[plate] or nil
	if f then
		return f.health, f, f.name, not f.nameOnly
	end
	return nil
end

-- True for a plate we just let go of, until the next frame.
function M:IsLeaving(plate)
	return plate ~= nil and leaving[plate] == true
end

-- fn(plate): the plate became ours or stopped being ours. fn(nil): all of them did (module on or off).
function M:RegisterCallback(fn)
	if type(fn) == "function" then
		callbacks[#callbacks + 1] = fn
	end
end

ns:RegisterSlash("plates", function(rest)
	local sub = type(rest) == "string" and string.lower(rest) or ""
	if sub == "status" then
		printStatus()
		return
	end
	if sub == "names" then
		local hide = not M:IsHideNames()
		M:SetHideNames(hide)
		if not hide then
			ns:Print("the game's floating names are back as you had them.")
		elseif not (M:IsOn() and ns:IsEnabled()) then
			ns:Print("the game's floating names will be hidden while minimal nameplates are on.")
		elseif InCombatLockdown and InCombatLockdown() then
			ns:Print("the game's floating names will be hidden when you leave combat.")
		else
			ns:Print("the game's floating names are hidden. Units without a nameplate show no name.")
		end
		return
	end
	if sub == "full" then
		local hide = not M:IsHideFull()
		M:SetHideFull(hide)
		ns:Print(hide and "nameplate health bars are hidden at full health (your target's always shows)."
			or "nameplate health bars always show.")
		return
	end
	local on = not M:IsOn()
	M:SetOn(on)
	if on and not ns:IsEnabled() then
		ns:Print("minimal nameplates on (shown once Movie UI is switched back on).")
	elseif on and not supported then
		ns:Print("minimal nameplates are not available on this client.")
	else
		ns:Print("minimal nameplates " .. (on and "on." or "off. The game's own nameplates are back."))
	end
end, "toggle the minimal nameplates (\"plates full\": health bars at full health, \"plates names\": the game's floating names, \"plates status\": what is shown)")

ns:RegisterModule("Plates", M)
