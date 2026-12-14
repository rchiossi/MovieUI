local ADDON, ns = ...

-- Minimap: always visible, but only the map itself.
-- Technique: decorative / button frames are reparented to ns.hiddenParent (out of
-- combat), with alpha 0 + mouse disabled applied immediately, and a SetParent hook
-- that re-hides them if Blizzard code pulls them back. Texture / fontstring regions
-- are hidden with Show/SetShown/SetAlpha hooks. All Blizzard names are looked up
-- defensively (a missing frame is a silent no-op) and re-scanned on a slow ticker so
-- late-created frames (LibDBIcon buttons, load-on-demand clock) are caught too.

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

local done = {}      -- [object] = true once processed
local hooked = {}    -- [object] = true once hooks installed
local guard = false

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

local function HideRegion(obj)
    if guard then return end
    guard = true
    pcall(function()
        if obj.SetAlpha then obj:SetAlpha(0) end
        if obj.Hide then obj:Hide() end
    end)
    guard = false
end

local function ReparentHidden(obj)
    ns:RunOutOfCombat(function()
        pcall(function()
            if obj.GetParent and obj.SetParent and obj:GetParent() ~= ns.hiddenParent then
                obj:SetParent(ns.hiddenParent)
            end
        end)
    end)
end

local function HideFrame(obj)
    pcall(function()
        if obj.SetAlpha then obj:SetAlpha(0) end
        if obj.EnableMouse then obj:EnableMouse(false) end
    end)
    ReparentHidden(obj)
end

local function HideObject(obj)
    if not obj or IsProtectedObject(obj) then return end
    local okType, objType = pcall(obj.GetObjectType, obj)
    if not okType then return end

    if REGION_TYPES[objType] then
        HideRegion(obj)
        if not hooked[obj] then
            hooked[obj] = true
            if obj.Show then
                hooksecurefunc(obj, "Show", function(self) if not guard then HideRegion(self) end end)
            end
            if obj.SetShown then
                hooksecurefunc(obj, "SetShown", function(self, shown) if shown and not guard then HideRegion(self) end end)
            end
            if obj.SetAlpha then
                hooksecurefunc(obj, "SetAlpha", function(self, a)
                    if not guard and a and a > 0 then HideRegion(self) end
                end)
            end
        end
    else
        HideFrame(obj)
        if not hooked[obj] and obj.SetParent then
            hooked[obj] = true
            hooksecurefunc(obj, "SetParent", function(self, parent)
                if parent ~= ns.hiddenParent then HideFrame(self) end
            end)
            if obj.Show then
                hooksecurefunc(obj, "Show", function(self)
                    if self.SetAlpha then pcall(self.SetAlpha, self, 0) end
                end)
            end
        end
    end
    done[obj] = true
end

local function HideAddonButtons()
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

-- Mouse wheel zoom: only added when the client does not provide it.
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
            Minimap:EnableMouseWheel(true)
            Minimap:SetScript("OnMouseWheel", OnWheel)
        elseif Minimap.IsMouseWheelEnabled and not Minimap:IsMouseWheelEnabled() then
            Minimap:EnableMouseWheel(true)
        end
    end)
end

function M:OnEnable()
    Scan()
    SetupWheel()

    ns:RegisterEvent("PLAYER_ENTERING_WORLD", function() Scan() end)
    ns:RegisterEvent("ADDON_LOADED", function() Scan() end)

    -- LibDBIcon announces new buttons; the ticker below is the fallback.
    if LibStub then
        local ok, lib = pcall(LibStub, "LibDBIcon-1.0", true)
        if ok and lib and lib.RegisterCallback then
            pcall(lib.RegisterCallback, M, "LibDBIcon_IconCreated", function() HideAddonButtons() end)
        end
    end

    if C_Timer and C_Timer.NewTicker then
        C_Timer.NewTicker(1, Scan)
    end
end

ns:RegisterModule("Minimap", M)
