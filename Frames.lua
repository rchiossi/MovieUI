local ADDON, ns = ...

--[[ Frames.lua : puts frames of OTHER addons under Movie UI's visibility rule.

Behaviours, chosen per frame with the picker (Picker.lua), the settings page or /mui frame:
  "active" = Only when active: fades in with combat / weapon drawn, fades out and goes away when idle.
  "hidden" = Always hidden.
  "release" = Leave alone: stop managing it, put it back where its addon had it, forget it.

Technique: we never touch the other addon's alpha or shown state. Each managed frame is reparented
(SetParent) under one of four Movie UI containers, and we drive the container. A child's effective
alpha is its own alpha times its parent's, and a hidden parent hides every descendant, so the owning
addon keeps full control of its own frame (WeaponSwingTimer rewrites its bars' alpha and Show/Hide
every rendered frame; HunterUtilities resets its bars' alpha on combat and mouse-over) and our rule
still applies on top.
 * Containers are children of UIParent with SetAllPoints(UIParent), scale 1, frame level = UIParent's
   level, no mouse. They have UIParent's size and effective scale, so a frame anchored to UIParent
   stays exactly where it was. SetParent keeps anchors; the strata and level a frame had before the
   move are read and restored if the move changed them.
 * Protected frames (frame:IsProtected() also reports protection inherited from protected children,
   e.g. HunterUtilities' bars holding SecureActionButtonTemplate buttons) make their parent protected,
   and a protected frame cannot be shown, hidden or reparented by addon code in combat. So protected
   and unprotected frames go into separate containers, and protected frames are only moved out of
   combat (ns:RunOutOfCombat). A secret IsProtected answer counts as protected.
 * "hidden": a hidden container (alpha 0 as well, so switching Movie UI off/on in combat can act at
   once through alpha). "active": a container faded with ns:FadeTo and hidden once the fade-out ends,
   so a faded-out bar leaves no invisible click targets. When combat starts, Core fires the state
   callback inside PLAYER_REGEN_DISABLED, before lockdown, so we can still Show it. As a safety net
   the protected "active" container is a SecureHandlerStateTemplate frame with a state driver
   "[combat] combat; idle" whose _onstate snippet only ever calls self:Show() on "combat": in combat
   it is guaranteed to be shown even if our handler was late, and it never hides anything.
 * The owning addon may reparent its frame. HunterUtilities, with its pills not snapped to its bar,
   puts each pill back on UIParent whenever it lays them out: on BAG_UPDATE and UNIT_INVENTORY_CHANGED,
   so on every shot that uses ammo. A hooksecurefunc on the frame's SetParent (with a recursion guard)
   records the new parent as the one to restore later and re-asserts ours at once, inside the hook,
   so the frame never shows a frame's worth at full alpha (a protected frame in combat waits for combat
   end), unless the new parent is itself inside the right container. Moving the frame back right after
   the owner's SetParent is safe: SetParent keeps anchors, and strata and level are carried over.
   Event-driven moves like HunterUtilities' are bounded and we follow them forever. Only an owner that
   fights every frame (re-asserts on more than REASSERT_LIMIT distinct frames, GetTime() being constant
   within one, in REASSERT_WINDOW seconds) makes us leave that frame alone for GIVE_UP_SECONDS; then we
   try again, and say so once per session.

Checked against the wow-ui-source "forever" branch (1.60.1 / game type camelot):
 * Blizzard_RestrictedAddOnEnvironment (AllowLoadGameType classic, standard, camelot):
   SecureHandlerTemplates.xml defines SecureHandlerStateTemplate (OnAttributeChanged =
   SecureHandler_StateOnAttributeChanged, which runs the "_onstate-<id>" attribute with
   self, stateid, newstate); SecureStateDriver.lua defines RegisterStateDriver(frame, state, values)
   which sets "state-<state>" from SecureCmdOptionParse(values), rescans on PLAYER_REGEN_DISABLED and
   only writes the attribute when the value changes. If the template or RegisterStateDriver is missing
   at runtime, that container falls back to alpha only (never hidden), and we say so in /mui frames.
 * SimpleScriptRegionAPIDocumentation: IsProtected (returns isProtected, isProtectedExplicitly),
   IsForbidden, GetSourceLocation, IsMouseOver, GetRect are all SecretReturnsForAspect /
   SecretWhenAnchoringSecret: every query below goes through Query(), which treats a secret as unknown.

Which addon owns a frame (Inspect / DetectOwner). Blizzard frames, forbidden frames, UIParent,
WorldFrame, the Settings window and Movie UI's own frames are refused. Evidence, best first:
 1. issecurevariable(rootGlobalName): true = the global was set by secure (Blizzard) code -> refused.
    false + an addon name = the addon whose code created the global. (A Lua builtin, so it is not in
    the generated API docs; we check that it exists at runtime.)
 2. frame:GetSourceLocation(): the file that created the frame. A path under Interface\AddOns\<folder>
    names the addon; a Blizzard_* folder, a SECURE addon (C_AddOns.GetAddOnInfo 6th return, as used by
    Blizzard_AddOnList) or an Interface path outside AddOns (FrameXML) means Blizzard.
    (Blizzard_SharedXMLBase calls AddSourceLocationExclude("Pools.lua"/"FrameFactory.lua"), so pooled
    frames report their real creator.)
 3. The longest installed addon folder name that prefixes the frame's name, only as a tie-breaker.
 If 1 names an addon but 2 says Blizzard, the frame is accepted only when 3 agrees with 1. If neither
 1 nor 2 gives an answer, the frame is refused ("owner could not be determined").

Identifiers: the frame's global name (if _G[name] is that frame), else a dotted path from the nearest
named ancestor through parentKey fields ("Parent.key.key"). Saved in ns.db.managedFrames[id] =
{ mode = "active"|"hidden", addon = name }. Frames that do not exist yet are retried on ADDON_LOADED
and every RETRY_INTERVAL seconds for RETRY_WINDOW seconds; a missing addon just leaves the entry waiting.

Master switch: OnDisable puts every managed frame whose addon parent is not UIParent back under that
parent and shows every container at alpha 1 (protected frames and containers wait for combat end), so managed frames
look exactly as their addon shows them; saved choices are untouched (and loaded at login even while
switched off, for the settings page). OnEnable (re-entrant) re-applies them. While switched off the
hook, the retries and reconciling do nothing.
]]

local M = {}
ns.Frames = M

ns.defaults.managedFrames = {}

local MODE_ACTIVE, MODE_HIDDEN, MODE_RELEASE = "active", "hidden", "release"
M.MODE_ACTIVE, M.MODE_HIDDEN, M.MODE_RELEASE = MODE_ACTIVE, MODE_HIDDEN, MODE_RELEASE
M.MODE_LABELS = {
	[MODE_ACTIVE] = "Only when active",
	[MODE_HIDDEN] = "Always hidden",
	[MODE_RELEASE] = "Leave alone",
}

-- Entry status
local S_MANAGED, S_WAIT_FRAME, S_WAIT_COMBAT = "managed", "waitFrame", "waitCombat"
local S_REFUSED, S_GAVE_UP, S_ERROR, S_OFF = "refused", "gaveUp", "error", "off"

local RETRY_INTERVAL = 2      -- seconds between looks for frames that do not exist yet
local RETRY_WINDOW = 120      -- keep looking this long after login / the last ADDON_LOADED
local REASSERT_LIMIT = 30     -- distinct frames with an owner reparent fight tolerated ...
local REASSERT_WINDOW = 2     -- ... within this many seconds (a fight every frame at 15 fps or more)
local GIVE_UP_SECONDS = 30    -- then leave the frame alone this long before trying again
local MAX_PATH_DEPTH = 8
local NO_PARENT = {}          -- sentinel: the frame had no parent

-------------------------------------------------------------------------------
-- Small helpers
-------------------------------------------------------------------------------
local function report(err)
	local handler = geterrorhandler and geterrorhandler()
	if handler then
		handler(err)
	end
end

local function safecall(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then
		report(err)
	end
	return ok
end

local function IsSecret(v)
	return v ~= nil and issecretvalue ~= nil and issecretvalue(v) and true or false
end

local function readable(v)
	if IsSecret(v) then
		return nil
	end
	return v
end

local function CallMethod(object, method, ...)
	return object[method](object, ...)
end

-- object:method(...) without ever raising. Returns value, state with state "ok", "secret" or "error".
local function Query(object, method, ...)
	if type(object) ~= "table" then
		return nil, "error"
	end
	local ok, value = pcall(CallMethod, object, method, ...)
	if not ok then
		return nil, "error"
	end
	if IsSecret(value) then
		return nil, "secret"
	end
	return value, "ok"
end
M.Query = Query

local function IsFrame(object)
	return type(object) == "table" and Query(object, "IsObjectType", "Frame") == true
end
M.IsFrame = IsFrame

local function IsEnabled()
	if type(ns.IsEnabled) == "function" then
		return ns:IsEnabled() and true or false
	end
	return true
end

local function Now()
	return GetTime and GetTime() or 0
end

local function After(delay, fn)
	if C_Timer and type(C_Timer.After) == "function" then
		C_Timer.After(delay, function() safecall(fn) end)
	else
		safecall(fn)
	end
end

local function IsProtectedFrame(frame)
	local protected, state = Query(frame, "IsProtected")
	if state ~= "ok" then
		return true -- unknown counts as protected
	end
	return protected and true or false
end
M.IsProtectedFrame = IsProtectedFrame

-------------------------------------------------------------------------------
-- Containers
-------------------------------------------------------------------------------
local containers = {}    -- key -> frame
local containerSet = {}  -- frame -> key
local ownUI = {}         -- Movie UI frames that must never be managed (picker, dialog)
local secureDriver = false

local function NewContainer(key, template)
	local frame
	if template then
		local ok, made = pcall(CreateFrame, "Frame", nil, UIParent, template)
		if ok then
			frame = made
		end
	end
	if not frame then
		frame = CreateFrame("Frame", nil, UIParent)
	end
	frame:SetAllPoints(UIParent)
	local level = readable(UIParent:GetFrameLevel())
	if type(level) == "number" then
		frame:SetFrameLevel(level)
	end
	if frame.EnableMouse then
		frame:EnableMouse(false)
	end
	containers[key] = frame
	containerSet[frame] = key
	return frame
end

NewContainer("hidden")
NewContainer("hiddenSecure")
NewContainer("active")
do
	local secure = NewContainer("activeSecure", "SecureHandlerStateTemplate")
	local okProtected, _, explicit = pcall(secure.IsProtected, secure)
	if type(RegisterStateDriver) == "function" and okProtected and readable(explicit) == true
		and secure.GetScript and secure:GetScript("OnAttributeChanged") ~= nil then
		-- Only ever shows, never hides: addon code hides it out of combat when idle.
		secure:SetAttribute("_onstate-movieui", [[ if newstate == "combat" then self:Show() end ]])
		RegisterStateDriver(secure, "movieui", "[combat] combat; idle")
		secureDriver = true
	end
end

for key, frame in pairs(containers) do
	frame:SetAlpha(0)
	if key ~= "activeSecure" or secureDriver then
		frame:Hide()
	end
end

local function CanToggle(frame)
	if not InCombatLockdown() then
		return true
	end
	local protected, state = Query(frame, "IsProtected")
	return state == "ok" and not protected
end

local active = false     -- module enabled: OnEnable ran and OnDisable did not run since

-- What each container should look like right now: shown, alpha.
local function Desired(key)
	if not active or not IsEnabled() then
		return true, 1 -- switched off: as if Movie UI managed nothing
	end
	if key == "hidden" or key == "hiddenSecure" then
		return false, 0
	end
	local alphaOnly = key == "activeSecure" and not secureDriver
	if ns:IsActive() then
		return true, 1
	end
	return alphaOnly, 0
end

local syncQueued = false

-- Brings each container's shown state to what Desired says NOW (read when it runs, so a step
-- deferred to combat end never applies a stale state). Active containers that should end up
-- hidden are only hidden once their alpha reached 0 (the fade-out is done).
local function SyncShown()
	syncQueued = false
	local blocked = false
	for key, frame in pairs(containers) do
		local wantShown = Desired(key)
		local shown = readable(frame:IsShown())
		if wantShown and not shown then
			if CanToggle(frame) then frame:Show() else blocked = true end
		elseif not wantShown and shown ~= false then
			local alpha = readable(frame:GetAlpha()) or 0
			if alpha <= 0.001 then
				if CanToggle(frame) then frame:Hide() else blocked = true end
			end
		end
	end
	if blocked and not syncQueued then
		syncQueued = true
		ns:RunOutOfCombat(SyncShown)
	end
end

-- Alpha changes at once (allowed in combat); Show/Hide through SyncShown. A container fading out
-- is hidden by SyncShown when its fade finishes.
local function Refresh(duration)
	local on = active and IsEnabled()
	for key, frame in pairs(containers) do
		local _, alpha = Desired(key)
		if key == "hidden" or key == "hiddenSecure" or not on then
			ns:FadeTo(frame, alpha, 0)
		else
			ns:FadeTo(frame, alpha, duration, SyncShown)
		end
	end
	SyncShown()
end

-------------------------------------------------------------------------------
-- Ownership
-------------------------------------------------------------------------------
local addonNames -- lowercase folder name -> folder name

local function InstalledAddOns()
	if addonNames then
		return addonNames
	end
	addonNames = {}
	local getNum = (C_AddOns and C_AddOns.GetNumAddOns) or GetNumAddOns
	local getInfo = (C_AddOns and C_AddOns.GetAddOnInfo) or GetAddOnInfo
	if type(getNum) == "function" and type(getInfo) == "function" then
		local ok, num = pcall(getNum)
		if ok and type(num) == "number" then
			for i = 1, num do
				local okInfo, name = pcall(getInfo, i)
				if okInfo and type(name) == "string" and name ~= "" then
					addonNames[string.lower(name)] = name
				end
			end
		end
	end
	return addonNames
end

local function CanonicalAddOn(name)
	if type(name) ~= "string" then
		return nil
	end
	return InstalledAddOns()[string.lower(name)] or name
end

local function IsBlizzardAddOn(name)
	if type(name) ~= "string" then
		return false
	end
	if string.find(string.lower(name), "^blizzard_") then
		return true
	end
	local getInfo = (C_AddOns and C_AddOns.GetAddOnInfo) or GetAddOnInfo
	if type(getInfo) == "function" then
		local ok, _, _, _, _, _, security = pcall(getInfo, name)
		if ok and readable(security) == "SECURE" then
			return true
		end
	end
	return false
end

-- Longest installed addon folder name that starts the given global name.
local function PrefixOwner(name)
	if type(name) ~= "string" then
		return nil
	end
	local lower = string.lower(name)
	local best
	for lowerAddon, addon in pairs(InstalledAddOns()) do
		if string.sub(lower, 1, #lowerAddon) == lowerAddon and (not best or #addon > #best) then
			best = addon
		end
	end
	return best
end
M.PrefixOwner = PrefixOwner

-- "BLIZZARD", "UNKNOWN", an addon folder name, or nil when there is no location.
local function SourceOwner(frame)
	local location = Query(frame, "GetSourceLocation")
	if type(location) ~= "string" or location == "" then
		return nil
	end
	local folder = string.match(location, "[Aa][Dd][Dd][Oo][Nn][Ss][\\/]+([^\\/:]+)[\\/]")
	if folder then
		if IsBlizzardAddOn(folder) then
			return "BLIZZARD"
		end
		return CanonicalAddOn(folder)
	end
	if string.find(string.lower(location), "interface[\\/]") then
		return "BLIZZARD" -- FrameXML, SharedXML and other core files
	end
	return "UNKNOWN"
end

local BLIZZARD_REASON = "it is a Blizzard frame"

-- Returns the owning addon's name, or nil, a reason and true when the reason is "Blizzard's".
-- isRoot: the frame itself is the named global (not a keyed child of it).
local function DetectOwner(frame, rootName, isRoot)
	local taintOwner
	local source = SourceOwner(frame)
	if type(issecurevariable) == "function" and type(rootName) == "string" then
		local ok, isSecure, taint = pcall(issecurevariable, rootName)
		if ok then
			isSecure, taint = readable(isSecure), readable(taint)
			if isSecure == true then
				-- A frame that an addon's own file created is that addon's, whatever the global says.
				if isRoot and source and source ~= "BLIZZARD" and source ~= "UNKNOWN" then
					return source
				end
				return nil, BLIZZARD_REASON, true
			end
			if type(taint) == "string" and taint ~= "" then
				taintOwner = taint
			end
		end
	end
	local prefix = PrefixOwner(rootName)
	if taintOwner then
		if IsBlizzardAddOn(taintOwner) then
			return nil, BLIZZARD_REASON, true
		end
		taintOwner = CanonicalAddOn(taintOwner)
		if source == "BLIZZARD" and prefix ~= taintOwner then
			return nil, "its owner could not be confirmed (it may be a Blizzard frame)"
		end
		return taintOwner
	end
	if source == "BLIZZARD" then
		return nil, BLIZZARD_REASON, true
	end
	if source and source ~= "UNKNOWN" then
		return source
	end
	if prefix then
		return nil, "its owner could not be verified (it looks like " .. prefix .. "'s)"
	end
	return nil, "its owner could not be determined"
end

-------------------------------------------------------------------------------
-- Manager state
-------------------------------------------------------------------------------
local entries = {}       -- id -> { id, mode, addon, frame, status, detail, checked }
local frameEntry = {}    -- frame -> entry, while we hold (or want to hold) it
local origParent = {}    -- frame -> parent its owner gave it (NO_PARENT for none)
local hooked = {}        -- frame -> true once SetParent is hooked
local gaveUp = {}        -- frame -> GetTime() until which we leave it alone: the owner fights every frame
local gaveUpWarned = {}  -- frame -> true once the give-up message was printed
local reassertTimes = {} -- frame -> { GetTime(), ... }, one per frame (render frame) with a re-assert
local pendingRelease = {}-- frame -> true: put back at combat end
local selfCall = false   -- true while we call SetParent (recursion guard for the hook)
local listeners = {}
local enabledOnce = false
local firstEnable = true

local function Notify(id)
	for i = 1, #listeners do
		safecall(listeners[i], id)
	end
end

function M:RegisterCallback(fn)
	if type(fn) == "function" then
		listeners[#listeners + 1] = fn
	end
end

function M:RegisterOwnFrame(frame)
	if frame then
		ownUI[frame] = true
	end
end

-- True while we leave the frame alone; clears an expired give-up.
local function IsGivenUp(frame)
	local untilTime = gaveUp[frame]
	if not untilTime then
		return false
	end
	if Now() < untilTime then
		return true
	end
	gaveUp[frame] = nil
	reassertTimes[frame] = nil
	return false
end

local function RealParent(frame)
	if frameEntry[frame] and origParent[frame] ~= nil then
		local parent = origParent[frame]
		if parent == NO_PARENT then
			return nil
		end
		return parent
	end
	return (Query(frame, "GetParent"))
end

local function IsUnder(frame, ancestor)
	local current = frame
	for _ = 1, 60 do
		if current == nil then
			return false
		end
		if current == ancestor then
			return true
		end
		current = Query(current, "GetParent")
	end
	return false
end

-- The picker, its dialog, a container itself, or anything under ns.hiddenParent. (Children of a
-- managed frame are under a container too, and stay pickable.)
local function IsUnderOwnUI(frame)
	if containerSet[frame] then
		return true
	end
	local current = frame
	for _ = 1, 60 do
		if current == nil then
			return false
		end
		if ownUI[current] or current == ns.hiddenParent then
			return true
		end
		current = Query(current, "GetParent")
	end
	return false
end

-------------------------------------------------------------------------------
-- Identifiers
-------------------------------------------------------------------------------
local function ValidKey(key)
	return type(key) == "string" and key ~= "" and not string.find(key, "[%.%s]")
end

local function NamedGlobal(frame)
	local name = Query(frame, "GetName")
	if ValidKey(name) and rawget(_G, name) == frame then
		return name
	end
	return nil
end

local function FindKey(parent, frame)
	local key = Query(frame, "GetParentKey")
	if ValidKey(key) and rawget(parent, key) == frame then
		return key
	end
	local found
	pcall(function()
		for k, v in pairs(parent) do
			if v == frame and ValidKey(k) then
				found = k
				break
			end
		end
	end)
	return found
end

-- Returns id, rootName (the named global the id starts from), or nil.
local function GetIdentifier(frame, depth)
	depth = depth or 0
	local name = NamedGlobal(frame)
	if name then
		return name, name
	end
	if depth >= MAX_PATH_DEPTH then
		return nil
	end
	local parent = RealParent(frame)
	if type(parent) ~= "table" or parent == UIParent or parent == WorldFrame or containerSet[parent] then
		return nil
	end
	local key = FindKey(parent, frame)
	if not key then
		return nil
	end
	local parentId, rootName = GetIdentifier(parent, depth + 1)
	if not parentId then
		return nil
	end
	return parentId .. "." .. key, rootName
end

local function Resolve(id)
	if type(id) ~= "string" then
		return nil
	end
	local object, first = nil, true
	for segment in string.gmatch(id, "[^%.]+") do
		if first then
			object = rawget(_G, segment)
			first = false
		elseif type(object) == "table" then
			object = rawget(object, segment)
		else
			return nil
		end
		if object == nil then
			return nil
		end
	end
	if IsFrame(object) then
		return object
	end
	return nil
end
M.Resolve = Resolve

local function NearestNamedAncestor(frame)
	local current = RealParent(frame)
	for _ = 1, 60 do
		if type(current) ~= "table" or current == UIParent or current == WorldFrame then
			return nil
		end
		if NamedGlobal(current) then
			return current
		end
		current = RealParent(current)
	end
	return nil
end

-------------------------------------------------------------------------------
-- Inspect: can this frame be managed?
-- Returns { frame, id, addon, ok, reason, protected, fallback = frame or nil }
-------------------------------------------------------------------------------
function M:Inspect(frame)
	local info = { frame = frame }
	if not IsFrame(frame) then
		info.reason = "it is not a frame"
		return info
	end
	-- info.internal / info.blizzard: never pickable, and not worth showing in the picker.
	local forbidden, state = Query(frame, "IsForbidden")
	if forbidden or state ~= "ok" then
		info.reason = "it is a forbidden frame"
		info.internal = true
		return info
	end
	if frame == UIParent or frame == WorldFrame then
		info.reason = "it is the game's root frame"
		info.internal = true
		return info
	end
	if IsUnderOwnUI(frame) then
		info.reason = "it is one of Movie UI's own frames"
		info.internal = true
		return info
	end
	if SettingsPanel and IsUnder(frame, SettingsPanel) then
		info.reason = "it is part of the Settings window"
		info.internal = true
		return info
	end
	local id, rootName = GetIdentifier(frame)
	info.id = id
	if not id then
		info.reason = "it has no name, so it can't be remembered"
		info.fallback = NearestNamedAncestor(frame)
		return info
	end
	local owner, why, blizzard = DetectOwner(frame, rootName, id == rootName)
	if owner == ADDON then
		info.reason = "it is one of Movie UI's own frames"
		info.internal = true
		return info
	end
	info.addon = owner
	if not owner then
		info.reason = why
		info.blizzard = blizzard or nil
		return info
	end
	info.protected = IsProtectedFrame(frame)
	info.ok = true
	return info
end

-------------------------------------------------------------------------------
-- Moving frames
-------------------------------------------------------------------------------
local function SetParentGuarded(frame, parent)
	local strata = Query(frame, "GetFrameStrata")
	local level = Query(frame, "GetFrameLevel")
	selfCall = true
	local ok = pcall(frame.SetParent, frame, parent)
	selfCall = false
	if not ok then
		return false
	end
	if type(strata) == "string" and Query(frame, "GetFrameStrata") ~= strata then
		pcall(frame.SetFrameStrata, frame, strata)
	end
	if type(level) == "number" and Query(frame, "GetFrameLevel") ~= level then
		pcall(frame.SetFrameLevel, frame, level)
	end
	return true
end

local function DesiredContainer(entry, frame)
	local protected = IsProtectedFrame(frame)
	if entry.mode == MODE_HIDDEN then
		return protected and containers.hiddenSecure or containers.hidden, protected
	end
	return protected and containers.activeSecure or containers.active, protected
end

local OnOwnerSetParent -- forward

local function HookFrame(frame)
	if hooked[frame] or type(frame.SetParent) ~= "function" then
		return
	end
	hooked[frame] = true
	hooksecurefunc(frame, "SetParent", function(...) OnOwnerSetParent(...) end)
end

local ApplyEntry -- forward

local function QueueApply(entry)
	if entry.queued then
		return
	end
	entry.queued = true
	ns:RunOutOfCombat(function()
		entry.queued = nil
		if entries[entry.id] == entry then
			ApplyEntry(entry)
			Notify(entry.id)
		end
	end)
end

-- Puts the entry's frame where its behaviour wants it. Reads the current state when it runs.
-- Returns true when the status changed.
ApplyEntry = function(entry)
	local before = entry.status
	if entries[entry.id] ~= entry then
		return false
	end
	if not active then
		entry.status = S_OFF
		return before ~= entry.status
	end

	local frame = entry.frame
	if not frame then
		frame = Resolve(entry.id)
		if not frame then
			entry.status = S_WAIT_FRAME
			return before ~= entry.status
		end
	end

	local other = frameEntry[frame]
	if other and other ~= entry and entries[other.id] == other then
		entry.status, entry.detail = S_REFUSED, "it is already managed as " .. other.id
		return before ~= entry.status
	end

	if not entry.checked then
		local info = M:Inspect(frame)
		if not info.ok then
			entry.status, entry.detail = S_REFUSED, info.reason
			return before ~= entry.status
		end
		entry.checked = true
		if info.addon and info.addon ~= entry.addon then
			entry.addon = info.addon
			local saved = ns.db.managedFrames[entry.id]
			if type(saved) == "table" then
				saved.addon = info.addon
			end
		end
	end

	entry.frame = frame
	frameEntry[frame] = entry
	if IsGivenUp(frame) then
		entry.status = S_GAVE_UP
		return before ~= entry.status
	end

	local target, protected = DesiredContainer(entry, frame)
	local parent, parentState = Query(frame, "GetParent")
	if parentState ~= "ok" then
		entry.status, entry.detail = S_ERROR, "its parent can't be read"
		return before ~= entry.status
	end
	if parent == target then
		entry.status = S_MANAGED
		return before ~= entry.status
	end
	if protected and InCombatLockdown() then
		entry.status = S_WAIT_COMBAT
		QueueApply(entry)
		return before ~= entry.status
	end
	if not containerSet[parent] then
		origParent[frame] = (parent == nil) and NO_PARENT or parent
	end
	HookFrame(frame)
	if SetParentGuarded(frame, target) then
		entry.status, entry.detail = S_MANAGED, nil
	else
		entry.status, entry.detail = S_ERROR, "SetParent failed"
	end
	return before ~= entry.status
end

-- Gives the frame back to the parent its owner chose. Out of combat when protected.
-- Also used by OnDisable (switched off: every frame back with its owner while its entry is kept).
local function RestoreFrame(frame)
	if frameEntry[frame] and active then
		pendingRelease[frame] = nil
		return -- managed again meanwhile (or switched back on)
	end
	local parent = Query(frame, "GetParent")
	if not containerSet[parent] then
		pendingRelease[frame] = nil
		origParent[frame] = nil
		return
	end
	if IsProtectedFrame(frame) and InCombatLockdown() then
		if not pendingRelease[frame] then
			pendingRelease[frame] = true
			ns:RunOutOfCombat(function()
				pendingRelease[frame] = nil
				RestoreFrame(frame)
			end)
		end
		return
	end
	pendingRelease[frame] = nil
	local target = origParent[frame]
	if target == NO_PARENT then
		target = nil
	elseif not IsFrame(target) then
		target = UIParent
	end
	SetParentGuarded(frame, target)
	origParent[frame] = nil
end

-- Counts render frames, not SetParent calls: GetTime() is the same throughout one frame, so an owner
-- that reparents several times in one frame (several events in a burst) counts once.
local function TooManyReasserts(frame)
	local now = Now()
	local list = reassertTimes[frame] or {}
	reassertTimes[frame] = list
	if list[#list] == now then
		return false
	end
	local kept = {}
	for i = 1, #list do
		if now - list[i] <= REASSERT_WINDOW then
			kept[#kept + 1] = list[i]
		end
	end
	kept[#kept + 1] = now
	reassertTimes[frame] = kept
	return #kept > REASSERT_LIMIT
end

OnOwnerSetParent = function(frame, newParent)
	if selfCall or not active or not IsEnabled() then
		return
	end
	local entry = frameEntry[frame]
	if not entry or entries[entry.id] ~= entry then
		return
	end
	if containerSet[newParent] then
		return
	end
	-- The owner's choice: this is where "Leave alone" will put it back.
	origParent[frame] = (newParent == nil) and NO_PARENT or newParent
	if IsGivenUp(frame) then
		return
	end
	local target = DesiredContainer(entry, frame)
	if newParent ~= nil and IsUnder(newParent, target) then
		return -- still governed through its new parent
	end
	if TooManyReasserts(frame) then
		gaveUp[frame] = Now() + GIVE_UP_SECONDS
		reassertTimes[frame] = nil
		entry.status = S_GAVE_UP
		if not gaveUpWarned[frame] then
			gaveUpWarned[frame] = true
			local hint = ""
			if newParent ~= nil and newParent ~= UIParent then
				hint = " Managing the frame it moves into instead usually works."
			end
			ns:Print(string.format("%s moves %s back every frame, so Movie UI leaves it alone for %d seconds "
				.. "at a time.%s", entry.addon or "Its addon", entry.id, GIVE_UP_SECONDS, hint))
		end
		Notify(entry.id)
		-- Try again once the pause is over, even if the owner has stopped moving it meanwhile.
		After(GIVE_UP_SECONDS + 0.1, function()
			if active and IsEnabled() and entries[entry.id] == entry and not IsGivenUp(frame) then
				if ApplyEntry(entry) then
					Notify(entry.id)
				end
			end
		end)
		return
	end
	-- At once, inside the hook: on the next frame the frame would already have been drawn once
	-- under the owner's parent at full alpha. A protected frame in combat is queued by ApplyEntry.
	if ApplyEntry(entry) then
		Notify(entry.id)
	end
end

-------------------------------------------------------------------------------
-- Retries for frames that do not exist yet, and reconciling
-------------------------------------------------------------------------------
local retryUntil = 0
local retryElapsed = 0
local retryFrame = CreateFrame("Frame")
retryFrame:Hide()

local function TryWaiting()
	if not active or not IsEnabled() then
		return false
	end
	local waiting, changed = false, false
	for _, entry in pairs(entries) do
		if not entry.frame and entry.status ~= S_REFUSED then
			if ApplyEntry(entry) then
				changed = true
			end
			if entry.status == S_WAIT_FRAME then
				waiting = true
			end
		end
	end
	if changed then
		Notify()
	end
	return waiting
end

retryFrame:SetScript("OnUpdate", function(self, elapsed)
	retryElapsed = retryElapsed + elapsed
	if retryElapsed < RETRY_INTERVAL then
		return
	end
	retryElapsed = 0
	if not TryWaiting() or Now() > retryUntil then
		self:Hide() -- nothing left to wait for, or waited long enough
	end
end)

local function StartRetry()
	retryUntil = Now() + RETRY_WINDOW
	retryElapsed = 0
	retryFrame:Show()
end

local reconcileQueued = false

-- Moves frames whose protection changed (e.g. secure buttons added later) or that slipped out.
local function ReconcileAll()
	reconcileQueued = false
	if not active or not IsEnabled() then
		return
	end
	local changed = false
	for _, entry in pairs(entries) do
		if entry.frame and entry.checked and not IsGivenUp(entry.frame) then
			if ApplyEntry(entry) then
				changed = true
			end
		end
	end
	if changed then
		Notify()
	end
end

local function QueueReconcile()
	if reconcileQueued then
		return
	end
	reconcileQueued = true
	ns:RunOutOfCombat(ReconcileAll)
end

-------------------------------------------------------------------------------
-- Public API (Picker.lua, Settings.lua, slash commands)
-------------------------------------------------------------------------------
local function Save(entry)
	ns.db.managedFrames[entry.id] = { mode = entry.mode, addon = entry.addon }
end

local function GuessAddOn(id)
	local root = type(id) == "string" and string.match(id, "^[^%.]+")
	return PrefixOwner(root)
end

-- Sets a behaviour. Returns status, detail.
function M:Set(id, mode, info)
	if mode == MODE_RELEASE then
		return self:Release(id)
	end
	if type(id) ~= "string" or id == "" or (mode ~= MODE_ACTIVE and mode ~= MODE_HIDDEN) then
		return S_ERROR, "unknown frame or behaviour"
	end
	local entry = entries[id]
	local isNew = entry == nil
	if isNew then
		entry = { id = id }
		entries[id] = entry
	end
	entry.mode = mode
	if info and info.addon then
		entry.addon = info.addon
	end
	entry.addon = entry.addon or GuessAddOn(id)
	if entry.frame then
		gaveUp[entry.frame] = nil
		gaveUpWarned[entry.frame] = nil
		reassertTimes[entry.frame] = nil
	end
	ApplyEntry(entry)
	if entry.status == S_REFUSED and isNew then
		entries[id] = nil
		Notify(id)
		return S_REFUSED, entry.detail
	end
	Save(entry)
	if entry.status == S_WAIT_FRAME and active then
		StartRetry()
	end
	Notify(id)
	return entry.status, entry.detail
end

-- Stops managing a frame, puts it back and forgets it. Returns "released", "combat" or "unknown".
function M:Release(id)
	local entry = entries[id]
	if ns.db and ns.db.managedFrames then
		ns.db.managedFrames[id] = nil
	end
	if not entry then
		return "unknown"
	end
	entries[id] = nil
	local result = "released"
	local frame = entry.frame
	if frame and frameEntry[frame] == entry then
		frameEntry[frame] = nil
		gaveUp[frame] = nil
		gaveUpWarned[frame] = nil
		reassertTimes[frame] = nil
		RestoreFrame(frame)
		if pendingRelease[frame] then
			result = "combat"
		end
	end
	Notify(id)
	return result
end

function M:GetMode(id)
	local entry = entries[id]
	return entry and entry.mode or nil
end

function M:GetEntryForFrame(frame)
	local entry = frame and frameEntry[frame]
	if entry and entries[entry.id] == entry then
		return entry.id, entry.mode
	end
	return nil
end

-- Movie UI's own UI (picker, dialog), its containers and ns.hiddenParent's contents.
function M:IsOwnUI(frame)
	return IsUnderOwnUI(frame)
end

-- Quick test for the picker's scan: did the game itself create this frame? False when unsure.
function M:IsBlizzardFrame(frame)
	local source = SourceOwner(frame)
	local name = NamedGlobal(frame)
	if name and type(issecurevariable) == "function" then
		local ok, isSecure = pcall(issecurevariable, name)
		if ok then
			isSecure = readable(isSecure)
			if isSecure == false then
				return false
			end
			if isSecure == true then
				return not (source and source ~= "BLIZZARD" and source ~= "UNKNOWN")
			end
		end
	end
	return source == "BLIZZARD"
end

function M:IsAvailable()
	return active and IsEnabled()
end

local STATUS_TEXT = {
	[S_MANAGED] = "managed",
	[S_WAIT_FRAME] = "waiting for the frame to exist",
	[S_WAIT_COMBAT] = "waiting for combat to end",
	[S_OFF] = "Movie UI is switched off",
}

function M:GetStatusText(id)
	local entry = entries[id]
	if not entry then
		return "not managed"
	end
	local status = entry.status
	if not IsEnabled() then
		return STATUS_TEXT[S_OFF]
	end
	if status == S_WAIT_FRAME then
		local addon = entry.addon
		local isLoaded = C_AddOns and C_AddOns.IsAddOnLoaded
		if addon and type(isLoaded) == "function" then
			local ok, loaded = pcall(isLoaded, addon)
			if ok and not loaded then
				return STATUS_TEXT[S_WAIT_FRAME] .. " (" .. addon .. " is not loaded)"
			end
		end
		return STATUS_TEXT[S_WAIT_FRAME]
	end
	if status == S_REFUSED then
		return "not managed: " .. tostring(entry.detail)
	end
	if status == S_GAVE_UP then
		return "paused: " .. (entry.addon or "its addon") .. " moves it back every frame (retried every "
			.. GIVE_UP_SECONDS .. " seconds)"
	end
	if status == S_ERROR then
		return "error: " .. tostring(entry.detail)
	end
	if status == S_MANAGED and entry.mode == MODE_ACTIVE and entry.frame
		and IsProtectedFrame(entry.frame) and not secureDriver then
		return "managed (fades only: the secure handler template is missing)"
	end
	return STATUS_TEXT[status] or tostring(status or "unknown")
end

-- Sorted list of { id, mode, addon, status }.
function M:List()
	local list = {}
	for id, entry in pairs(entries) do
		list[#list + 1] = { id = id, mode = entry.mode, addon = entry.addon, status = self:GetStatusText(id) }
	end
	table.sort(list, function(a, b)
		local aa, ba = string.lower(a.addon or ""), string.lower(b.addon or "")
		if aa ~= ba then
			return aa < ba
		end
		return string.lower(a.id) < string.lower(b.id)
	end)
	return list
end

function M:GetLabel(id)
	local entry = entries[id]
	local addon = (entry and entry.addon) or GuessAddOn(id) or "?"
	return addon .. ": " .. id
end

-------------------------------------------------------------------------------
-- Module
-------------------------------------------------------------------------------
local function LoadSaved()
	local saved = ns.db.managedFrames
	if type(saved) ~= "table" then
		saved = {}
		ns.db.managedFrames = saved
	end
	for id, data in pairs(saved) do
		local mode = type(data) == "table" and data.mode
		if type(id) ~= "string" or (mode ~= MODE_ACTIVE and mode ~= MODE_HIDDEN) then
			saved[id] = nil
		else
			local entry = entries[id]
			if not entry then
				entry = { id = id }
				entries[id] = entry
			end
			entry.mode = mode
			entry.addon = entry.addon or (type(data.addon) == "string" and data.addon) or nil
		end
	end
end

local function OneTimeSetup()
	ns:RegisterEvent("ADDON_LOADED", function()
		if active and IsEnabled() then
			TryWaiting()
			StartRetry()
		end
	end)
	ns:RegisterEvent("PLAYER_ENTERING_WORLD", function()
		if active and IsEnabled() then
			TryWaiting()
			QueueReconcile()
		end
	end)
	ns:RegisterEvent("PLAYER_REGEN_ENABLED", function()
		if active and IsEnabled() then
			QueueReconcile()
			SyncShown()
		end
	end)
	-- Fires right after the modules are enabled (also after switching Movie UI back on), then on
	-- every change. Not fired while switched off.
	local first = true
	ns:RegisterStateCallback(function()
		if not active then
			return
		end
		Refresh(first and 0 or nil)
		first = false
		QueueReconcile()
	end)
end

function M:OnEnable()
	if not enabledOnce then
		enabledOnce = true
		OneTimeSetup()
	end
	local again = active == false and enabledOnce and not firstEnable
	firstEnable = false
	active = true
	LoadSaved()
	for _, entry in pairs(entries) do
		entry.status = nil
		ApplyEntry(entry)
	end
	if again then
		-- Switched back on: hide what is hidden now (alpha at once, Show/Hide when allowed); Core's
		-- state callback that follows fades the "active" containers to the current state.
		Refresh(0)
	end
	StartRetry()
	Notify()
end

function M:OnDisable()
	active = false
	retryFrame:Hide()
	-- Everything as its own addon shows it: containers visible at alpha 1. Alpha now; a protected
	-- container's Show waits for combat end (SyncShown re-reads the switch when it runs).
	Refresh(0)
	-- A frame its addon had put under some other frame (or under no parent) goes back there, so that
	-- parent's scale, alpha and shown state (and, for no parent, being outside UIParent) apply again;
	-- protected ones at combat end. A frame from UIParent stays in its container, which is then
	-- equivalent to UIParent and lets a switch-on in combat act at once through the container's alpha.
	-- The entries are kept; OnEnable moves them again.
	for frame in pairs(frameEntry) do
		local parent = origParent[frame]
		if parent ~= nil and parent ~= UIParent then
			RestoreFrame(frame)
		end
	end
	for _, entry in pairs(entries) do
		entry.status = S_OFF
	end
	Notify()
end

ns:RegisterModule("Frames", M)

-- Switched off at login, OnEnable does not run: still load the saved choices, so the settings
-- page and /mui frames list them (they apply at the next switch-on). Runs after Core's handler.
ns:RegisterEvent("PLAYER_LOGIN", function()
	if ns.db and not active then
		LoadSaved()
	end
end)

-------------------------------------------------------------------------------
-- Slash commands
-------------------------------------------------------------------------------
local MODE_ALIASES = {
	active = MODE_ACTIVE, show = MODE_ACTIVE, combat = MODE_ACTIVE,
	hidden = MODE_HIDDEN, hide = MODE_HIDDEN,
	leave = MODE_RELEASE, release = MODE_RELEASE, alone = MODE_RELEASE, none = MODE_RELEASE, off = MODE_RELEASE,
}

ns:RegisterSlash("frames", function()
	local list = M:List()
	if #list == 0 then
		ns:Print("No other addon's frames are managed. Use /mui pick or the settings page (/mui config).")
		return
	end
	ns:Print(string.format("managed frames (%d):", #list))
	for _, item in ipairs(list) do
		ns:Print(string.format("  %s (%s): %s - %s", item.id, item.addon or "?",
			M.MODE_LABELS[item.mode] or tostring(item.mode), item.status))
	end
end, "list other addons' frames managed by Movie UI")

ns:RegisterSlash("frame", function(rest)
	local id, word = string.match(rest or "", "^(%S+)%s+(%S+)$")
	local mode = word and MODE_ALIASES[string.lower(word)]
	if not id or not mode then
		ns:Print("usage: /mui frame <FrameName or Parent.key> active|hidden|leave")
		return
	end
	if mode == MODE_RELEASE then
		local result = M:Release(id)
		if result == "unknown" then
			ns:Print(id .. " is not managed.")
		elseif result == "combat" then
			ns:Print(id .. " is no longer managed; it goes back to its addon when combat ends.")
		else
			ns:Print(id .. " is no longer managed.")
		end
		return
	end
	local info
	local frame = Resolve(id)
	if frame then
		info = M:Inspect(frame)
		if not info.ok then
			local text = "Can't manage " .. id .. ": " .. tostring(info.reason) .. "."
			if info.fallback then
				local parentId = GetIdentifier(info.fallback)
				if parentId then
					text = text .. " Try its nearest named parent: " .. parentId
				end
			end
			ns:Print(text)
			return
		end
		id = info.id
	end
	local status, detail = M:Set(id, mode, info)
	M:PrintResult(id, mode, status, detail)
end, "<name> active|hidden|leave - set or release another addon's frame")

function M:PrintResult(id, mode, status, detail)
	local label = self:GetLabel(id)
	local what = mode == MODE_HIDDEN and "is now always hidden" or "now only shows when active"
	if status == S_MANAGED then
		ns:Print(label .. " " .. what .. ".")
	elseif status == S_WAIT_COMBAT then
		ns:Print(label .. " " .. what .. " (applied when combat ends).")
	elseif status == S_WAIT_FRAME then
		ns:Print(label .. ": saved; it is applied as soon as the frame exists.")
	elseif status == S_OFF or not IsEnabled() then
		ns:Print(label .. ": saved; it is applied when Movie UI is switched on.")
	elseif status == S_REFUSED then
		ns:Print("Can't manage " .. id .. ": " .. tostring(detail) .. ".")
	elseif status == S_GAVE_UP then
		ns:Print(label .. ": saved, but its addon moves it back every frame.")
	else
		ns:Print(label .. ": " .. tostring(detail or status))
	end
end
