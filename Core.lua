local ADDON, ns = ...

-- Movie UI core: saved settings, module registry, events, out-of-combat queue,
-- the active/idle state machine, the shared alpha fader, the master on/off
-- switch and the slash command.

-------------------------------------------------------------------------------
-- Key binding labels (Bindings.xml is loaded by the client from the addon root)
-------------------------------------------------------------------------------
BINDING_HEADER_MOVIEUI = "Movie UI"
BINDING_NAME_MOVIEUI_TOGGLE = "Toggle Movie UI"
BINDING_NAME_MOVIEUI_TOGGLECHAT = "Toggle Chat"
BINDING_NAME_MOVIEUI_TOGGLEOBJECTIVES = "Toggle Objectives"

-------------------------------------------------------------------------------
-- Defaults
-------------------------------------------------------------------------------
ns.defaults = {
	enabled = true,     -- master switch: false = Blizzard's default UI, as if Movie UI were not installed
	fadeDuration = 0.4, -- seconds, default for ns:FadeTo
	idleDelay = 1.5,    -- seconds the "active" conditions must be gone before going idle
}

local PREFIX = "|cffe6c35cMovie UI|r: "
local POLL_INTERVAL = 0.2 -- sheath polling, about 5 times a second

local function report(err)
	local handler = geterrorhandler and geterrorhandler()
	if handler then
		handler(err)
	end
end

-- Calls fn(...) and reports an error through the error handler instead of
-- propagating it, so one failing callback never stops the others.
local function safecall(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then
		report(err)
	end
	return ok
end

-- This client has secret values (issecretvalue exists on 16001). A secret
-- cannot be tested, so treat it as unknown (nil).
local function readable(v)
	if v ~= nil and issecretvalue and issecretvalue(v) then
		return nil
	end
	return v
end

-------------------------------------------------------------------------------
-- Hidden parent
-------------------------------------------------------------------------------
ns.hiddenParent = CreateFrame("Frame", nil, UIParent)
ns.hiddenParent:Hide()

-------------------------------------------------------------------------------
-- Output
-------------------------------------------------------------------------------
function ns:Print(msg)
	local text = PREFIX .. tostring(msg)
	if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
		DEFAULT_CHAT_FRAME:AddMessage(text)
	else
		print(text)
	end
end

-------------------------------------------------------------------------------
-- Events
-------------------------------------------------------------------------------
local eventFrame = CreateFrame("Frame")
local eventCallbacks = {} -- event -> { callback, ... }

function ns:RegisterEvent(event, callback)
	if type(event) ~= "string" or type(callback) ~= "function" then
		return
	end
	local list = eventCallbacks[event]
	if not list then
		list = {}
		eventCallbacks[event] = list
		-- An event this client does not know must not raise a Lua error.
		local ok = pcall(eventFrame.RegisterEvent, eventFrame, event)
		if not ok then
			eventCallbacks[event] = nil
			return
		end
	end
	list[#list + 1] = callback
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
	local list = eventCallbacks[event]
	if not list then
		return
	end
	for i = 1, #list do
		safecall(list[i], event, ...)
	end
end)

-------------------------------------------------------------------------------
-- Out of combat queue
-------------------------------------------------------------------------------
local combatQueue = {}

function ns:RunOutOfCombat(fn)
	if type(fn) ~= "function" then
		return
	end
	if InCombatLockdown() then
		combatQueue[#combatQueue + 1] = fn
	else
		safecall(fn)
	end
end

local function FlushCombatQueue()
	if #combatQueue == 0 or InCombatLockdown() then
		return
	end
	local queue = combatQueue
	combatQueue = {}
	for i = 1, #queue do
		if InCombatLockdown() then
			-- Lockdown came back while flushing: keep the rest for later.
			for j = i, #queue do
				combatQueue[#combatQueue + 1] = queue[j]
			end
			return
		end
		safecall(queue[i])
	end
end

-------------------------------------------------------------------------------
-- Fading (one shared OnUpdate driver, only ever calls SetAlpha)
-------------------------------------------------------------------------------
local fades = {} -- frame -> { from, to, duration, elapsed, onFinished }
local fadeDriver = CreateFrame("Frame")
fadeDriver:Hide()

fadeDriver:SetScript("OnUpdate", function(self, elapsed)
	local finished
	for frame, fade in pairs(fades) do
		fade.elapsed = fade.elapsed + elapsed
		local progress = fade.elapsed / fade.duration
		if progress >= 1 then
			frame:SetAlpha(fade.to)
			fades[frame] = nil -- clearing an existing key during pairs is allowed
			if fade.onFinished then
				finished = finished or {}
				finished[#finished + 1] = fade.onFinished
			end
		else
			frame:SetAlpha(fade.from + (fade.to - fade.from) * progress)
		end
	end
	if next(fades) == nil then
		self:Hide()
	end
	-- Callbacks run after the loop, because they may start new fades.
	if finished then
		for i = 1, #finished do
			safecall(finished[i])
		end
	end
end)

function ns:FadeTo(frame, alpha, duration, onFinished)
	if not frame or not frame.SetAlpha then
		return
	end
	alpha = tonumber(alpha) or 1
	if alpha < 0 then alpha = 0 elseif alpha > 1 then alpha = 1 end
	if duration == nil then
		duration = (ns.db and tonumber(ns.db.fadeDuration)) or ns.defaults.fadeDuration or 0.4
	end
	duration = tonumber(duration) or 0

	-- A new call replaces any running fade for this frame.
	fades[frame] = nil

	local current = frame.GetAlpha and readable(frame:GetAlpha()) or nil
	if duration <= 0 or current == nil or math.abs(current - alpha) < 0.001 then
		frame:SetAlpha(alpha)
		if type(onFinished) == "function" then
			safecall(onFinished)
		end
		return
	end

	fades[frame] = {
		from = current,
		to = alpha,
		duration = duration,
		elapsed = 0,
		onFinished = type(onFinished) == "function" and onFinished or nil,
	}
	fadeDriver:Show()
end

-------------------------------------------------------------------------------
-- Modules
-------------------------------------------------------------------------------
local modules = {} -- { { name = name, module = module }, ... } in registration order
local started = false  -- true once PLAYER_LOGIN has been handled
local enabled = true   -- the master switch (ns.db.enabled once the saved variables are loaded)
local earlyEnabled     -- a switch made before the saved variables loaded, applied by InitDB
local enabling = false -- true while Core runs the OnEnable calls of a switch-on

function ns:IsEnabled()
	return enabled
end

-- OnEnable is called at login (if switched on) and again on every switch-on, so modules
-- make it re-entrant. Each call is isolated: one failing module never stops the others.
local function CallEnable()
	enabling = true
	for i = 1, #modules do
		local entry = modules[i]
		if type(entry.module.OnEnable) == "function" then
			safecall(entry.module.OnEnable, entry.module)
		end
	end
	enabling = false
end

-- Reverse registration order, so a module is undone before the ones it was built on.
local function CallDisable()
	for i = #modules, 1, -1 do
		local entry = modules[i]
		if type(entry.module.OnDisable) == "function" then
			safecall(entry.module.OnDisable, entry.module)
		end
	end
end

function ns:RegisterModule(name, module)
	if type(module) ~= "table" then
		return
	end
	modules[#modules + 1] = { name = tostring(name), module = module }
	if started and enabled and type(module.OnEnable) == "function" then
		-- Registered late (after login) while switched on: enable right away.
		-- While switched off it waits for the next switch-on like every other module.
		safecall(module.OnEnable, module)
	end
end

-------------------------------------------------------------------------------
-- Saved variables
-------------------------------------------------------------------------------
local function CopyDefaults(src, dst)
	for key, value in pairs(src) do
		if type(value) == "table" then
			if type(dst[key]) ~= "table" then
				dst[key] = {}
			end
			CopyDefaults(value, dst[key])
		elseif dst[key] == nil then
			dst[key] = value
		end
	end
end

local function InitDB()
	if ns.db then
		return
	end
	if type(MovieUIDB) ~= "table" then
		MovieUIDB = {}
	end
	CopyDefaults(ns.defaults, MovieUIDB)
	ns.db = MovieUIDB
	if earlyEnabled ~= nil then
		ns.db.enabled = earlyEnabled
		earlyEnabled = nil
	end
	enabled = ns.db.enabled ~= false
end

-------------------------------------------------------------------------------
-- Active / idle state machine
-------------------------------------------------------------------------------
local active = false
local stateReady = false  -- true once the initial state has been delivered
local stateCallbacks = {}
local idleSince = nil     -- GetTime() when the active conditions first went away

function ns:IsActive()
	return active
end

-- The choice offered for elements with a "when to show it" option (action bars 1 and 2, the
-- damage meter, the fishing bar). "active" is the addon's one visibility rule.
ns.SHOW_ACTIVE, ns.SHOW_NEVER, ns.SHOW_ALWAYS = "active", "hidden", "shown"

function ns:ShouldShow(mode)
	if mode == ns.SHOW_NEVER then
		return false
	end
	return mode == ns.SHOW_ALWAYS or active
end

local function IsSheathed()
	if not GetSheathState then
		return true
	end
	local state = readable(GetSheathState())
	-- 1 = sheathed, 2 = melee drawn, 3 = ranged drawn. Unknown counts as sheathed.
	return state == nil or state == 1
end

local function WantActive()
	if InCombatLockdown() then
		return true
	end
	if UnitAffectingCombat and readable(UnitAffectingCombat("player")) then
		return true
	end
	return not IsSheathed()
end

local function FireState()
	for i = 1, #stateCallbacks do
		safecall(stateCallbacks[i], active)
	end
end

-- While switched off the state is still tracked (ns:IsActive() stays true to the game),
-- but no callback fires: the modules are not supposed to do anything then.
local function SetActive(value)
	value = value and true or false
	if value == active then
		return
	end
	active = value
	if stateReady and enabled then
		FireState()
	end
end

-- forceActive: the caller knows we are active (PLAYER_REGEN_DISABLED fires
-- before InCombatLockdown() reports true).
local function UpdateState(forceActive)
	if forceActive or WantActive() then
		idleSince = nil
		SetActive(true)
		return
	end
	if not active then
		idleSince = nil
		return
	end
	local now = GetTime()
	if not idleSince then
		idleSince = now
	end
	local delay = (ns.db and tonumber(ns.db.idleDelay)) or ns.defaults.idleDelay or 0
	if now - idleSince >= delay then
		idleSince = nil
		SetActive(false)
	end
end

function ns:RegisterStateCallback(fn)
	if type(fn) ~= "function" then
		return
	end
	stateCallbacks[#stateCallbacks + 1] = fn
	-- During a switch-on Core fires every callback once after all OnEnable calls,
	-- so a callback registered inside one of them is not fired twice.
	if stateReady and enabled and not enabling then
		safecall(fn, active)
	end
end

-- Cheap poller: GetSheathState has no change event on this client.
local pollFrame = CreateFrame("Frame")
pollFrame:Hide()
local pollElapsed = 0
pollFrame:SetScript("OnUpdate", function(_, elapsed)
	pollElapsed = pollElapsed + elapsed
	if pollElapsed < POLL_INTERVAL then
		return
	end
	pollElapsed = 0
	UpdateState(false)
end)

-- Registered before any module file runs, so these handlers run first for
-- their events. State callbacks fire synchronously inside PLAYER_REGEN_DISABLED,
-- while protected calls are still allowed.
ns:RegisterEvent("PLAYER_REGEN_DISABLED", function()
	UpdateState(true)
end)

ns:RegisterEvent("PLAYER_REGEN_ENABLED", function()
	FlushCombatQueue()
	UpdateState(false)
end)

-------------------------------------------------------------------------------
-- Startup
-------------------------------------------------------------------------------
local function Startup()
	if started then
		return
	end
	InitDB()
	started = true

	if enabled then
		CallEnable()
	end

	active = WantActive() and true or false
	idleSince = nil
	stateReady = true
	if enabled then
		FireState()
	end
	-- The poller runs while switched off too, so ns:IsActive() stays current.
	pollFrame:Show()
end

ns:RegisterEvent("ADDON_LOADED", function(_, name)
	if name == ADDON then
		InitDB()
		if IsLoggedIn and IsLoggedIn() then
			Startup()
		end
	end
end)

ns:RegisterEvent("PLAYER_LOGIN", function()
	Startup()
end)

-------------------------------------------------------------------------------
-- Master switch
-------------------------------------------------------------------------------
function ns:SetEnabled(flag)
	flag = flag and true or false
	if ns.db then
		ns.db.enabled = flag
	else
		earlyEnabled = flag -- saved variables not loaded yet: InitDB stores it
	end
	if flag == enabled then
		if started then
			ns:Print(flag and "already on." or "already off.")
		end
		return
	end
	enabled = flag
	if not started then
		return -- login applies it
	end

	if flag then
		CallEnable()
		-- Every module re-applies the current state (kept up to date while switched off).
		FireState()
	else
		CallDisable()
	end

	-- Printed after the modules ran, so when switching off the chat is already visible again.
	local msg = flag and "on." or "off. Blizzard's default UI is back."
	if InCombatLockdown() and #combatQueue > 0 then
		msg = msg .. " Some frames follow when combat ends."
	end
	ns:Print(msg)
end

function ns:ToggleEnabled()
	ns:SetEnabled(not enabled)
end

-- Key binding (Bindings.xml: MOVIEUI_TOGGLE).
function MovieUI_Toggle()
	ns:ToggleEnabled()
end

-------------------------------------------------------------------------------
-- Slash command: /movieui, /mui
-------------------------------------------------------------------------------
local slashCommands = {} -- sub -> { fn = fn, help = help }

function ns:RegisterSlash(sub, fn, help)
	if type(sub) ~= "string" or type(fn) ~= "function" then
		return
	end
	slashCommands[string.lower(sub)] = { fn = fn, help = help }
end

local function PrintSlashHelp()
	ns:Print("commands (/movieui or /mui):")
	local names = {}
	for name in pairs(slashCommands) do
		names[#names + 1] = name
	end
	table.sort(names)
	for i = 1, #names do
		local help = slashCommands[names[i]].help
		if help and help ~= "" then
			ns:Print("  /mui " .. names[i] .. " - " .. tostring(help))
		else
			ns:Print("  /mui " .. names[i])
		end
	end
end

SLASH_MOVIEUI1 = "/movieui"
SLASH_MOVIEUI2 = "/mui"
SlashCmdList["MOVIEUI"] = function(msg)
	msg = msg or ""
	local sub, rest = string.match(msg, "^%s*(%S+)%s*(.-)%s*$")
	local command = sub and slashCommands[string.lower(sub)]
	if command then
		safecall(command.fn, rest or "")
	else
		PrintSlashHelp()
	end
end

ns:RegisterSlash("toggle", function()
	ns:ToggleEnabled()
end, "switch Movie UI on or off (Blizzard's default UI while off)")

ns:RegisterSlash("on", function()
	ns:SetEnabled(true)
end, "switch Movie UI on")

ns:RegisterSlash("off", function()
	ns:SetEnabled(false)
end, "switch Movie UI off (Blizzard's default UI)")

ns:RegisterSlash("status", function()
	local sheath = GetSheathState and readable(GetSheathState())
	ns:Print("switched " .. (enabled and "on" or "off"))
	ns:Print(string.format("active: %s, combat lockdown: %s, sheath state: %s",
		tostring(active), tostring(InCombatLockdown() and true or false), tostring(sheath)))
	local names = {}
	for i = 1, #modules do
		names[#names + 1] = modules[i].name
	end
	ns:Print("modules: " .. (#names > 0 and table.concat(names, ", ") or "none"))
end, "show the switch, the active/idle state and loaded modules")
