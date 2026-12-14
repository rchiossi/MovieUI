local ADDON, ns = ...

-- Chat toggle.
--  * Chattynator: its windows are anonymous frames parented to the global
--    ChattynatorHyperlinkHandler. They ignore parent alpha and Chattynator runs its own
--    alpha ticker on them, so alpha fading would be overwritten. They are hidden with
--    Hide() and kept hidden by Show/SetShown hooks (instant, no fade).
--  * Blizzard chat: ChatFrameN, tabs, dock, buttons, toast button. Faded with ns:FadeTo,
--    then locked at alpha 0 (SetAlpha hook + maintenance ticker) with mouse disabled.
--  * While an edit box is active (Enter or /) the chat is revealed, and hidden again
--    when it closes. The saved toggle (ns.db.chatShown) is never touched by that.
--  * Master switch off (M:OnDisable): everything shown and interactive (Blizzard alpha
--    and mouse state, Chattynator windows, edit boxes we hid), the ticker stopped, and
--    every hook inert. The saved toggle is not changed; switching on applies it again.

ns.defaults.chatShown = false

local M = {}

local MAX_CHAT_FRAMES = 30

local editing = {}      -- [editBox] = true while active (tracked while switched off too)
local applied = nil     -- last applied visibility (nil = never applied)
local guard = false
local ticker
local installed = false -- hooks, events and the slash command are installed once

----------------------------------------------------------------------
-- Visibility rule
----------------------------------------------------------------------

local function WantVisible()
    if ns.db and ns.db.chatShown then return true end
    return next(editing) ~= nil
end

local function ChatToggledOn()
    return ns.db and ns.db.chatShown
end

----------------------------------------------------------------------
-- Blizzard chat elements
----------------------------------------------------------------------

local elements = {}     -- ordered list of frames
local known = {}        -- [frame] = true
local state = {}        -- [frame] = { hidden, locked, saved, mouse, gen, revealing }
local alphaHooked = {}

local SINGLE_NAMES = {
    "GeneralDockManager",
    "ChatFrameMenuButton",
    "ChatFrameChannelButton",
    "ChatFrameToggleVoiceDeafenButton",
    "ChatFrameToggleVoiceMuteButton",
    "QuickJoinToastButton",
}

local FRAME_KEYS = { "ScrollBar", "ScrollToBottomButton", "ResizeButton", "buttonFrame", "ButtonFrame", "clickAnywhereButton" }

local function AddElement(obj, out)
    if type(obj) == "table" and obj.GetObjectType and obj.SetAlpha and not known[obj] then
        known[obj] = true
        elements[#elements + 1] = obj
        out[#out + 1] = obj
    end
end

-- Returns the list of newly discovered elements.
local function DiscoverBlizzard()
    local new = {}
    for i = 1, MAX_CHAT_FRAMES do
        local name = "ChatFrame" .. i
        local cf = _G[name]
        if cf then
            AddElement(cf, new)
            AddElement(_G[name .. "Tab"], new)
            AddElement(_G[name .. "ButtonFrame"], new)
            AddElement(_G[name .. "ClickAnywhereButton"], new)
            AddElement(_G[name .. "ResizeButton"], new)
            for k = 1, #FRAME_KEYS do
                local ok, child = pcall(function() return cf[FRAME_KEYS[k]] end)
                if ok then AddElement(child, new) end
            end
        end
    end
    for i = 1, #SINGLE_NAMES do
        AddElement(_G[SINGLE_NAMES[i]], new)
    end
    return new
end

local function SetMouse(el, enabled)
    if el.EnableMouse then pcall(el.EnableMouse, el, enabled) end
end

local function HookAlpha(el)
    if alphaHooked[el] then return end
    alphaHooked[el] = true
    pcall(hooksecurefunc, el, "SetAlpha", function(self, a)
        if guard then return end
        local st = state[self]
        if st and st.locked and a and a > 0 then
            guard = true
            pcall(self.SetAlpha, self, 0)
            guard = false
        end
    end)
end

local function HideElement(el, instant)
    HookAlpha(el)
    local st = state[el]
    if not st then st = { gen = 0 }; state[el] = st end
    st.gen = st.gen + 1
    local gen = st.gen

    if not st.hidden then
        local ok, a = pcall(el.GetAlpha, el)
        if ok and a and (st.saved == nil or (a > 0.05 and not st.revealing)) then
            st.saved = a
        end
        if el.IsMouseEnabled then
            local okm, m = pcall(el.IsMouseEnabled, el)
            if okm then st.mouse = m end
        end
    end
    st.hidden = true
    st.revealing = false
    SetMouse(el, false)

    local function finish()
        if st.gen == gen and st.hidden then
            st.locked = true
            guard = true
            pcall(el.SetAlpha, el, 0)
            guard = false
        end
    end
    if instant then
        ns:FadeTo(el, 0, 0)
        finish()
    else
        ns:FadeTo(el, 0, nil, finish)
    end
end

local function ShowElement(el, instant)
    local st = state[el]
    if not st or not st.hidden then return end
    st.gen = st.gen + 1
    local gen = st.gen
    st.hidden = false
    st.locked = false
    if st.mouse ~= nil then SetMouse(el, st.mouse) end
    -- Restore the alpha Blizzard had, including 0 (ScrollBar / ScrollToBottomButton rest at 0
    -- and are faded in on hover by FCF_FadeInScrollbar).
    local target = st.saved or 1
    st.revealing = true
    local function finish()
        if st.gen == gen then st.revealing = false end
    end
    if instant then
        ns:FadeTo(el, target, 0)
        finish()
    else
        ns:FadeTo(el, target, nil, finish)
    end
end

----------------------------------------------------------------------
-- Chattynator windows
----------------------------------------------------------------------

local cnWindows = {}    -- ordered list
local cnKnown = {}
local cnWasShown = {}   -- [window] = bool, remembered while we hold it hidden
local cnHidden = false
local cnGuard = false

local function CNHide(win)
    if cnWasShown[win] == nil then
        local ok, shown = pcall(win.IsShown, win)
        cnWasShown[win] = ok and shown and true or false
    end
    cnGuard = true
    pcall(win.Hide, win)
    cnGuard = false
end

local function CNHook(win)
    pcall(hooksecurefunc, win, "Show", function(self)
        if cnHidden and not cnGuard then
            cnWasShown[self] = true
            CNHide(self)
        end
    end)
    pcall(hooksecurefunc, win, "SetShown", function(self, shown)
        if cnHidden and not cnGuard then
            if shown then
                cnWasShown[self] = true
                CNHide(self)
            else
                cnWasShown[self] = false
            end
        end
    end)
    pcall(hooksecurefunc, win, "Hide", function(self)
        if cnHidden and not cnGuard then
            cnWasShown[self] = false
        end
    end)
end

local function DiscoverChattynator()
    local handler = _G.ChattynatorHyperlinkHandler
    if not handler or not handler.GetChildren then return end
    local ok, children = pcall(function() return { handler:GetChildren() } end)
    if not ok then return end
    for i = 1, #children do
        local child = children[i]
        if not cnKnown[child] and child.ScrollingMessages and child.TabsBar then
            cnKnown[child] = true
            cnWindows[#cnWindows + 1] = child
            CNHook(child)
            if cnHidden then CNHide(child) end
        end
    end
end

local function ApplyChattynator(visible)
    DiscoverChattynator()
    cnHidden = not visible
    for i = 1, #cnWindows do
        local win = cnWindows[i]
        if cnHidden then
            CNHide(win)
        else
            local was = cnWasShown[win]
            cnWasShown[win] = nil
            if was ~= false then
                cnGuard = true
                pcall(win.Show, win)
                cnGuard = false
            end
        end
    end
end

----------------------------------------------------------------------
-- Applying state
----------------------------------------------------------------------

local function Apply(visible, instant)
    applied = visible
    ApplyChattynator(visible)
    DiscoverBlizzard()
    for i = 1, #elements do
        if visible then
            ShowElement(elements[i], instant)
        else
            HideElement(elements[i], instant)
        end
    end
end

local function Refresh(instant)
    if not ns.db or not ns:IsEnabled() then return end
    local want = WantVisible() and true or false
    if want ~= applied then
        Apply(want, instant)
    end
end

-- Periodic upkeep: picks up late-created frames, and enforces the hidden state.
local tickCount = 0
local function Maintain()
    if not ns.db or not ns:IsEnabled() then return end
    tickCount = tickCount + 1

    -- drop stale edit-box flags
    for eb in pairs(editing) do
        local ok, shown = pcall(eb.IsShown, eb)
        if ok and not shown then editing[eb] = nil end
    end

    if _G.ChattynatorHyperlinkHandler then
        local before = #cnWindows
        DiscoverChattynator()
        if before ~= #cnWindows and applied ~= nil then
            ApplyChattynator(applied)
        end
    end

    if tickCount % 4 == 1 then
        local new = DiscoverBlizzard()
        if applied == false then
            for i = 1, #new do HideElement(new[i], true) end
        end
    end

    Refresh()

    if applied == false then
        for i = 1, #elements do
            local el = elements[i]
            local st = state[el]
            if st and st.locked then
                local ok, a = pcall(el.GetAlpha, el)
                if ok and a and a > 0.001 then
                    guard = true
                    pcall(el.SetAlpha, el, 0)
                    guard = false
                end
                if el.IsMouseEnabled then
                    local okm, m = pcall(el.IsMouseEnabled, el)
                    if okm and m then SetMouse(el, false) end
                end
            end
        end
    end
end

----------------------------------------------------------------------
-- Edit boxes
----------------------------------------------------------------------

local editHooked = {}
local ebHidden = {}     -- [editBox] = true while it is hidden by us
local ebReshown = {}    -- [editBox] = true: we showed it again at switch-off, hide it at switch-on
local ebGuard = false   -- true while we are the caller of Hide

-- Editing is tracked while switched off too (so the state is right at switch-on), but the
-- chat is only revealed/hidden while switched on (Refresh checks the switch).
local function EditBoxActive(eb)
    if not eb then return end
    editing[eb] = true
    Refresh()
end

local function EditBoxInactive(eb)
    if not eb then return end
    editing[eb] = nil
    Refresh()
end

-- An always-visible edit box (classic style, Chattynator "keep visible") must not peek out
-- while the chat is toggled off.
local function HideIdleEditBox(eb)
    if not ns:IsEnabled() or ChatToggledOn() or editing[eb] then return end
    local okf, focus = pcall(eb.HasFocus, eb)
    if okf and focus then return end
    local oks, shown = pcall(eb.IsShown, eb)
    if oks and not shown then return end
    ebGuard = true
    pcall(eb.Hide, eb)
    ebGuard = false
    ebHidden[eb] = true
end

local function HookEditBox(eb)
    if not eb or editHooked[eb] or not eb.HookScript then return end
    editHooked[eb] = true
    pcall(eb.HookScript, eb, "OnEditFocusGained", function(self) EditBoxActive(self) end)
    pcall(eb.HookScript, eb, "OnEditFocusLost", function(self) EditBoxInactive(self) end)
    pcall(eb.HookScript, eb, "OnShow", function(self)
        ebHidden[self] = nil -- shown again (by Blizzard, Chattynator or us)
        if not ns:IsEnabled() or ChatToggledOn() then return end
        C_Timer.After(0, function() HideIdleEditBox(self) end)
    end)
    pcall(eb.HookScript, eb, "OnHide", function(self)
        -- Hidden by its owner: it wants it hidden, so it is not ours to show again.
        if not ebGuard then ebHidden[self] = nil end
    end)
end

local function HookEditBoxes()
    for i = 1, MAX_CHAT_FRAMES do
        local eb = _G["ChatFrame" .. i .. "EditBox"]
        if eb then HookEditBox(eb) end
    end
end

----------------------------------------------------------------------
-- Public API
----------------------------------------------------------------------

function MovieUI_ToggleChat()
    if not ns.db then return end
    if not ns:IsEnabled() then
        -- The saved toggle is left alone: it applies again when Movie UI is switched on.
        ns:Print("is switched off, so Toggle Chat does nothing (the chat is always shown). /mui on switches Movie UI back on.")
        return
    end
    ns.db.chatShown = not ns.db.chatShown
    Refresh()
end

-- Called at login and on every switch-on. Hooks, events and the slash command are installed once.
function M:OnEnable()
    HookEditBoxes()

    if installed then
        -- Switched back on: forget edit boxes that closed meanwhile, hide the ones we showed at
        -- switch-off again, and apply the saved toggle.
        for eb in pairs(editing) do
            local ok, shown = pcall(eb.IsShown, eb)
            if ok and not shown then editing[eb] = nil end
        end
        for eb in pairs(ebReshown) do
            ebReshown[eb] = nil
            HideIdleEditBox(eb)
        end
        DiscoverChattynator()
        Refresh(true)
        if not ticker then ticker = C_Timer.NewTicker(0.25, Maintain) end
        return
    end
    installed = true

    -- activation / deactivation of the edit box (retail 12.x namespace and legacy globals)
    if type(ChatFrameUtil) == "table" then
        if type(ChatFrameUtil.ActivateChat) == "function" then
            hooksecurefunc(ChatFrameUtil, "ActivateChat", EditBoxActive)
        end
        if type(ChatFrameUtil.DeactivateChat) == "function" then
            hooksecurefunc(ChatFrameUtil, "DeactivateChat", EditBoxInactive)
        end
    end
    if type(ChatEdit_ActivateChat) == "function" then
        hooksecurefunc("ChatEdit_ActivateChat", EditBoxActive)
    end
    if type(ChatEdit_DeactivateChat) == "function" then
        hooksecurefunc("ChatEdit_DeactivateChat", EditBoxInactive)
    end

    -- temporary (whisper) windows
    if type(FCF_OpenTemporaryWindow) == "function" then
        hooksecurefunc("FCF_OpenTemporaryWindow", function()
            -- the edit box hook is harmless while switched off (its handlers check the switch)
            C_Timer.After(0, function() HookEditBoxes(); tickCount = 0; Maintain() end)
        end)
    end

    ns:RegisterEvent("PLAYER_ENTERING_WORLD", function()
        HookEditBoxes()
        tickCount = 0
        Maintain()
    end)

    ns:RegisterSlash("chat", function() MovieUI_ToggleChat() end, "toggle the chat window")

    DiscoverChattynator()
    Refresh(true)
    ticker = C_Timer.NewTicker(0.25, Maintain)
end

-- Master switch off: chat visible and interactive whatever the saved toggle says.
-- Nothing here is protected, so it all applies at once, in combat too.
function M:OnDisable()
    if ticker then
        ticker:Cancel()
        ticker = nil
    end
    Apply(true, true) -- Blizzard alpha and mouse back, Chattynator windows shown
    for eb in pairs(ebHidden) do
        ebHidden[eb] = nil
        ebReshown[eb] = true
        pcall(eb.Show, eb)
    end
end

ns:RegisterModule("Chat", M)
