local ADDON, ns = ...

-- Minimap: always visible, but only the map itself.
-- Technique: decorative / button frames are reparented to ns.hiddenParent (out of
-- combat), with alpha 0 + mouse disabled applied immediately, and a SetParent hook
-- that re-hides them if Blizzard code pulls them back. Texture / fontstring regions
-- are hidden with Show/SetShown/SetAlpha hooks. All Blizzard names are looked up
-- defensively (a missing frame is a silent no-op) and re-scanned on a slow ticker so
-- late-created frames (LibDBIcon buttons, load-on-demand clock) are caught too.
--
-- Master switch off (M:OnDisable): every frame goes back under the parent it had when we
-- took it (with its strata, level, alpha and mouse state), every region gets back the
-- alpha and shown state Blizzard last asked for (the hooks keep recording those while
-- we hold it hidden), our mouse wheel zoom is removed again and the ticker stops. The
-- hooks stay (hooksecurefunc cannot be removed) but do nothing while switched off.

ns.defaults.hideAddonMinimapButtons = true

local M = {}

-- Frames/regions to hide (dotted global paths). Unknown paths are ignored.
local TARGETS = {
    -- border / compass / backdrop art
    "MinimapBackdrop",
    "MinimapBorder",
    "MinimapBorderTop",
    "MinimapCompassTexture",
    "MinimapNorthTag",
    "Minimap.Backdrop",
    "Minimap.Border",
    -- zone name header bar
    "MinimapCluster.BorderTop",
    "MinimapCluster.ZoneTextButton",
    "MinimapZoneTextButton",
    "MinimapZoneText",
    -- zoom buttons (mouse wheel zoom is kept)
    "Minimap.ZoomIn",
    "Minimap.ZoomOut",
    "MinimapZoomIn",
    "MinimapZoomOut",
    -- tracking
    "MinimapCluster.Tracking",
    "MiniMapTracking",
    "MiniMapTrackingButton",
    -- calendar and clock
    "GameTimeFrame",
    "TimeManagerClockButton",
    -- mail and crafting orders
    "MinimapCluster.IndicatorFrame",
    "MiniMapMailFrame",
    "MiniMapCraftingOrderFrame",
    -- instance difficulty
    "MinimapCluster.InstanceDifficulty",
    "MiniMapInstanceDifficulty",
    "GuildInstanceDifficulty",
    "MiniMapChallengeMode",
    -- expansion / garrison landing page button
    "ExpansionLandingPageMinimapButton",
    "GarrisonLandingPageMinimapButton",
    -- addon compartment
    "AddonCompartmentFrame",
    -- misc legacy buttons
    "MiniMapWorldMapButton",
}

local REGION_TYPES = { Texture = true, FontString = true, Line = true, MaskTexture = true }

local done = {}        -- [object] = true while we hold it hidden (cleared when switched off)
local hooked = {}      -- [object] = true once hooks installed
local guard = false
local regionState = {} -- [region] = { alpha, shown } Blizzard wants, restored when switched off
local frameState = {}  -- [frame] = { parent, strata, level, alpha, mouse } to restore when switched off
local ticker
local installed = false -- events and the LibDBIcon callback are installed once

-- A secret cannot be tested, so treat it as unknown (nil).
local function readable(v)
    if v ~= nil and issecretvalue and issecretvalue(v) then
        return nil
    end
    return v
end

local function Resolve(path)
    local obj = _G
    for key in string.gmatch(path, "[^%.]+") do
        if type(obj) ~= "table" then return nil end
        local ok, nxt = pcall(function() return obj[key] end)
        if not ok then return nil end
        obj = nxt
    end
    if type(obj) == "table" and obj ~= _G and obj.GetObjectType then
        return obj
    end
    return nil
end

local function IsProtectedObject(obj)
    return obj == Minimap or obj == MinimapCluster or obj == UIParent
end

-- Combat lockdown blocks SetParent/EnableMouse only on protected frames.
local function IsProtectedFrame(obj)
    if not obj.IsProtected then return false end
    local ok, protected = pcall(obj.IsProtected, obj)
    return ok and protected and true or false
end

----------------------------------------------------------------------
-- Regions (textures, font strings)
----------------------------------------------------------------------

local function HideRegion(obj)
    if guard then return end
    if not regionState[obj] then
        -- First time: remember what Blizzard shows, to give it back when switched off.
        local okA, a = pcall(obj.GetAlpha, obj)
        local okS, s = pcall(obj.IsShown, obj)
        a = okA and readable(a) or nil
        s = okS and readable(s)
        regionState[obj] = { alpha = type(a) == "number" and a or 1, shown = s ~= false }
    end
    guard = true
    pcall(function()
        if obj.SetAlpha then obj:SetAlpha(0) end
        if obj.Hide then obj:Hide() end
    end)
    guard = false
end

-- Blizzard's own Show/Hide/SetShown/SetAlpha on a region we hold: record what it wants,
-- and (while switched on) hide it again.
local function OnRegionShown(self, shown)
    if guard then return end
    local st = regionState[self]
    if st then st.shown = shown and true or false end
    if shown and done[self] and ns:IsEnabled() then HideRegion(self) end
end

local function OnRegionSetAlpha(self, a)
    if guard then return end
    a = readable(a)
    local st = regionState[self]
    if st and type(a) == "number" then st.alpha = a end
    if a and a > 0 and done[self] and ns:IsEnabled() then HideRegion(self) end
end

local function RestoreRegion(obj)
    local st = regionState[obj]
    if not st then return end
    guard = true
    pcall(function()
        if obj.SetAlpha then obj:SetAlpha(st.alpha) end
        if obj.SetShown then obj:SetShown(st.shown) end
    end)
    guard = false
    regionState[obj] = nil
end

----------------------------------------------------------------------
-- Frames (buttons, decorations)
----------------------------------------------------------------------

-- Restores one frame. Alpha always (allowed in combat); parent and mouse only when allowed.
-- Returns false if the rest has to wait for the end of combat.
local function RestoreFrame(obj)
    local st = frameState[obj]
    if not st then return true end
    if obj.SetAlpha then pcall(obj.SetAlpha, obj, st.alpha) end
    if InCombatLockdown() and IsProtectedFrame(obj) then return false end
    pcall(function()
        if st.parent and obj:GetParent() == ns.hiddenParent then
            obj:SetParent(st.parent)
            -- SetParent may change strata and level; put back what it had (as Blizzard's
            -- FrameUtil.SetParentMaintainRenderLayering does).
            if st.strata and obj:GetFrameStrata() ~= st.strata then obj:SetFrameStrata(st.strata) end
            if st.level and obj:GetFrameLevel() ~= st.level then obj:SetFrameLevel(st.level) end
        end
        if st.mouse ~= nil and obj.EnableMouse then obj:EnableMouse(st.mouse) end
    end)
    frameState[obj] = nil
    return true
end

-- Out of combat. Reads the switch when it runs: hides what we hold while switched on,
-- restores everything while switched off. So a step queued in combat is never stale.
local function SyncFrames()
    local on = ns:IsEnabled()
    for obj, st in pairs(frameState) do
        if on then
            if done[obj] then
                pcall(function()
                    local parent = obj:GetParent()
                    if obj.SetParent and parent ~= ns.hiddenParent then
                        st.parent = parent
                        st.strata = obj.GetFrameStrata and obj:GetFrameStrata() or nil
                        st.level = obj.GetFrameLevel and obj:GetFrameLevel() or nil
                        obj:SetParent(ns.hiddenParent)
                    end
                end)
            end
        else
            RestoreFrame(obj) -- clears its own entry (allowed during pairs)
        end
    end
end

local function HideFrame(obj)
    if not frameState[obj] then
        -- First time: remember Blizzard's alpha and mouse state. The parent is recorded when
        -- the frame is actually moved (SyncFrames), so it is always Blizzard's latest choice.
        local st = {}
        local okA, a = pcall(obj.GetAlpha, obj)
        a = okA and readable(a) or nil
        st.alpha = type(a) == "number" and a or 1
        if obj.IsMouseEnabled then
            local okM, m = pcall(obj.IsMouseEnabled, obj)
            m = okM and readable(m)
            if m ~= nil then st.mouse = m and true or false end
        end
        frameState[obj] = st
    end
    pcall(function()
        if obj.SetAlpha then obj:SetAlpha(0) end
        if obj.EnableMouse then obj:EnableMouse(false) end
    end)
    ns:RunOutOfCombat(SyncFrames)
end

local function HideObject(obj)
    if not obj or IsProtectedObject(obj) then return end
    local okType, objType = pcall(obj.GetObjectType, obj)
    if not okType then return end

    done[obj] = true
    if REGION_TYPES[objType] then
        HideRegion(obj)
        if not hooked[obj] then
            hooked[obj] = true
            if obj.Show then
                hooksecurefunc(obj, "Show", function(self) OnRegionShown(self, true) end)
            end
            if obj.Hide then
                hooksecurefunc(obj, "Hide", function(self) OnRegionShown(self, false) end)
            end
            if obj.SetShown then
                hooksecurefunc(obj, "SetShown", function(self, shown) OnRegionShown(self, shown) end)
            end
            if obj.SetAlpha then
                hooksecurefunc(obj, "SetAlpha", OnRegionSetAlpha)
            end
        end
    else
        HideFrame(obj)
        if not hooked[obj] and obj.SetParent then
            hooked[obj] = true
            hooksecurefunc(obj, "SetParent", function(self, parent)
                if parent ~= ns.hiddenParent and done[self] and ns:IsEnabled() then HideFrame(self) end
            end)
            if obj.Show then
                hooksecurefunc(obj, "Show", function(self)
                    if done[self] and ns:IsEnabled() and self.SetAlpha then pcall(self.SetAlpha, self, 0) end
                end)
            end
        end
    end
end

local function HideAddonButtons()
    if not ns:IsEnabled() then return end
    if not (ns.db and ns.db.hideAddonMinimapButtons) then return end
    if not Minimap or not Minimap.GetChildren then return end
    local children = { Minimap:GetChildren() }
    for i = 1, #children do
        local child = children[i]
        if not done[child] then
            local name = child.GetName and child:GetName()
            if type(name) == "string" and string.find(name, "^LibDBIcon10_") then
                HideObject(child)
            end
        end
    end
end

local function Scan()
    if not ns:IsEnabled() then return end
    for i = 1, #TARGETS do
        local obj = Resolve(TARGETS[i])
        if obj and not done[obj] then
            HideObject(obj)
        end
    end
    -- the indicator frame's children, in case Blizzard reparents them individually
    local mail = Resolve("MinimapCluster.IndicatorFrame.MailFrame")
    if mail and not done[mail] then HideObject(mail) end
    local craft = Resolve("MinimapCluster.IndicatorFrame.CraftingOrderFrame")
    if craft and not done[craft] then HideObject(craft) end
    HideAddonButtons()
end

----------------------------------------------------------------------
-- Mouse wheel zoom: only added when the client does not provide it.
----------------------------------------------------------------------

local wheelScriptOurs = false -- the OnMouseWheel script on Minimap is ours
local wheelWasEnabled         -- mouse wheel state before we enabled it (nil = we did not change it)

local function OnWheel(self, delta)
    if not delta or not self.GetZoom or not self.SetZoom then return end
    local levels = self.GetZoomLevels and self:GetZoomLevels() or 6
    local zoom = self:GetZoom() or 0
    if delta > 0 then
        if zoom < levels - 1 then self:SetZoom(zoom + 1) end
    else
        if zoom > 0 then self:SetZoom(zoom - 1) end
    end
end

local function SetupWheel()
    if not Minimap or not Minimap.GetScript then return end
    pcall(function()
        if not Minimap:GetScript("OnMouseWheel") then
            if wheelWasEnabled == nil and Minimap.IsMouseWheelEnabled then
                wheelWasEnabled = Minimap:IsMouseWheelEnabled() and true or false
            end
            Minimap:EnableMouseWheel(true)
            Minimap:SetScript("OnMouseWheel", OnWheel)
            wheelScriptOurs = true
        elseif Minimap.IsMouseWheelEnabled and not Minimap:IsMouseWheelEnabled() then
            if wheelWasEnabled == nil then wheelWasEnabled = false end
            Minimap:EnableMouseWheel(true)
        end
    end)
end

local function UndoWheel()
    if not Minimap or not Minimap.GetScript then return end
    pcall(function()
        -- Only our own script is removed; one set by someone else since then stays.
        if wheelScriptOurs and Minimap:GetScript("OnMouseWheel") == OnWheel then
            Minimap:SetScript("OnMouseWheel", nil)
        end
        wheelScriptOurs = false
        if wheelWasEnabled ~= nil then
            Minimap:EnableMouseWheel(wheelWasEnabled)
            wheelWasEnabled = nil
        end
    end)
end

----------------------------------------------------------------------
-- Enable / disable
----------------------------------------------------------------------

-- Called at login and on every switch-on.
function M:OnEnable()
    Scan()
    SetupWheel()

    if not ticker and C_Timer and C_Timer.NewTicker then
        ticker = C_Timer.NewTicker(1, Scan)
    end

    if installed then return end
    installed = true

    ns:RegisterEvent("PLAYER_ENTERING_WORLD", function() Scan() end)
    ns:RegisterEvent("ADDON_LOADED", function() Scan() end)

    -- LibDBIcon announces new buttons; the ticker above is the fallback.
    if LibStub then
        local ok, lib = pcall(LibStub, "LibDBIcon-1.0", true)
        if ok and lib and lib.RegisterCallback then
            pcall(lib.RegisterCallback, M, "LibDBIcon_IconCreated", function() HideAddonButtons() end)
        end
    end
end

-- Master switch off: the full default minimap, addon buttons included.
function M:OnDisable()
    if ticker then
        ticker:Cancel()
        ticker = nil
    end
    UndoWheel()

    local waiting = false
    for obj in pairs(done) do
        done[obj] = nil -- not ours any more: the hooks ignore it from here on
        if regionState[obj] then
            RestoreRegion(obj)
        elseif not RestoreFrame(obj) then
            waiting = true
        end
    end
    if waiting then
        ns:RunOutOfCombat(SyncFrames)
    end
end

ns:RegisterModule("Minimap", M)
