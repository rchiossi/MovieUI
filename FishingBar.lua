local ADDON, ns = ...

--[[ FishingBar.lua : shows the cast bar while fishing only when active, never, or always.

Setting: ns.db.fishingBar = "active" (default), "hidden" or "shown" (ns:ShouldShow in Core.lua).
Only the Fishing channel is affected; the cast bar works as usual for every other cast.

How the cast bar works, checked against the wow-ui-source "forever" branch (1.60.1 / game type camelot):
 * Fishing has no bar of its own: it is a channel on PlayerCastingBarFrame (CastingBarMixin, an Edit Mode
   system and a BottomManagedFrame, not secure).
 * Every cast start calls ApplyAlpha(1) and shows the bar. ManagedFrameSystem also sets its alpha to 0/1
   when the vehicle/override bar comes and goes.
 * When a cast ends, PlayFadeAnim plays FadeOutAnim, which fades from alpha 1 to 0 and then hides the bar.
   It is skipped when the bar's alpha is 0. An interrupted cast plays HoldFadeOutAnim instead.

Technique: as in SwingTimer.lua, a hooksecurefunc on SetAlpha records the alpha Blizzard wants and the bar
is shown at (Blizzard's alpha * our level). We never call Show/Hide on it, because its OnHide changes the
managed frame layout. Two details follow from the way a cast ends:
 * Our lowest alpha is MIN_ALPHA, not 0. At 0 Blizzard would skip the fade-out and the bar would stay
   shown, finished, and reappear as soon as anything set its alpha.
 * The fade-out animations start at alpha 1, so the hidden bar would flash when the catch ends. While it is
   hidden their alphas are set to 0, and put back afterwards.

Recognising Fishing: the spell ID of UNIT_SPELLCAST_CHANNEL_START is 7620 or has the same (localized) name
as 7620, which covers the other ranks. A secret spell ID counts as another spell, so the bar shows.
The fishing state lasts until the bar has been hidden or another cast starts, so it covers the fade-out.

Limit: "active" follows GetSheathState like everything else, so if the client reports a fishing pole in
hand as a drawn weapon, the bar shows while fishing. "hidden" does not depend on that.

While Edit Mode is open nothing is hidden. Master switch off (M:OnDisable): Blizzard's alpha and
animations at once. The fishing state is still tracked, nothing is applied.
]]

local M = {}
ns.FishingBar = M

ns.defaults.fishingBar = ns.SHOW_ACTIVE

local FISHING_SPELL = 7620
local MIN_ALPHA = 0.01 -- invisible to the eye, but not 0 (see above)

local bar                -- PlayerCastingBarFrame, nil until found
local blizzardAlpha = 1  -- the last alpha Blizzard set on it
local level = 1          -- our multiplier, 0 (hidden) .. 1 (as Blizzard wants it)
local fishing = false    -- the bar is showing a Fishing channel, or fading out after one
local selfCall = false   -- true while we are the caller of SetAlpha
local inEditMode = false
local installed = false  -- events and hooks are installed once
local fadeAlphas         -- { { animation, from, to }, ... } while the fade-out is muted

-- This client has secret values. A secret cannot be compared, so treat it as unknown.
local function readable(v)
	if v ~= nil and issecretvalue and issecretvalue(v) then
		return nil
	end
	return v
end

local function SpellName(spellID)
	if C_Spell and type(C_Spell.GetSpellName) == "function" then
		return readable(C_Spell.GetSpellName(spellID))
	end
end

local function IsFishingSpell(spellID)
	spellID = readable(spellID)
	if type(spellID) ~= "number" then
		return false
	end
	if spellID == FISHING_SPELL then
		return true
	end
	local name = SpellName(spellID)
	return name ~= nil and name == SpellName(FISHING_SPELL)
end

-------------------------------------------------------------------------------
-- Alpha
-------------------------------------------------------------------------------
local function ApplyBar()
	local alpha = blizzardAlpha * level
	if blizzardAlpha > 0 and alpha < MIN_ALPHA then
		alpha = MIN_ALPHA
	end
	selfCall = true
	bar:SetAlpha(alpha)
	selfCall = false
end

-- What ns:FadeTo animates, so Blizzard's own alpha is never lost.
local fader = {}

function fader:GetAlpha()
	return level
end

function fader:SetAlpha(alpha)
	level = alpha
	ApplyBar()
end

local function OnBarSetAlpha(_, alpha)
	if selfCall then
		return
	end
	alpha = readable(alpha)
	if type(alpha) == "number" then
		blizzardAlpha = alpha
	end
	if level < 1 then
		ApplyBar()
	end
end

local function MuteFadeOut(mute)
	if mute and not fadeAlphas then
		fadeAlphas = {}
		for _, key in ipairs({ "FadeOutAnim", "HoldFadeOutAnim" }) do
			local group = bar[key]
			if group and group.GetAnimations then
				for _, animation in ipairs({ group:GetAnimations() }) do
					if animation.GetFromAlpha and animation.SetFromAlpha then
						fadeAlphas[#fadeAlphas + 1] = { animation, animation:GetFromAlpha(), animation:GetToAlpha() }
						animation:SetFromAlpha(0)
						animation:SetToAlpha(0)
					end
				end
			end
		end
	elseif not mute and fadeAlphas then
		for _, saved in ipairs(fadeAlphas) do
			saved[1]:SetFromAlpha(saved[2])
			saved[1]:SetToAlpha(saved[3])
		end
		fadeAlphas = nil
	end
end

local function Refresh(duration)
	local show = not fishing or inEditMode or not ns:IsEnabled() or ns:ShouldShow(ns.db.fishingBar)
	MuteFadeOut(not show)
	ns:FadeTo(fader, show and 1 or 0, duration)
end

-------------------------------------------------------------------------------
-- State
-------------------------------------------------------------------------------
local function SetFishing(on)
	if on or fishing then -- other casts never touch the bar
		fishing = on
		Refresh(0)
	end
end

local function SetEditMode(on)
	inEditMode = on
	if fishing then
		Refresh(0)
	end
end

function M:GetMode()
	return ns.db.fishingBar
end

function M:SetMode(mode)
	ns.db.fishingBar = mode
	if bar and fishing then
		Refresh()
	end
end

local function Install()
	bar = _G.PlayerCastingBarFrame
	if type(bar) ~= "table" or not bar.SetAlpha or not bar.HookScript then
		bar = nil
		return
	end
	installed = true
	blizzardAlpha = readable(bar:GetAlpha()) or 1
	hooksecurefunc(bar, "SetAlpha", OnBarSetAlpha)

	-- The fade-out is done. OnHide also fires when the whole interface is hidden (Alt-Z), while the bar's
	-- own shown state stays true: that is not the end of the cast.
	bar:HookScript("OnHide", function(self)
		if not self:IsShown() then
			SetFishing(false)
		end
	end)

	-- Its own frame, for RegisterUnitEvent: only the player's casts.
	local events = CreateFrame("Frame")
	for _, event in ipairs({ "UNIT_SPELLCAST_START", "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_EMPOWER_START" }) do
		pcall(events.RegisterUnitEvent, events, event, "player")
	end
	events:SetScript("OnEvent", function(_, event, _, _, spellID)
		SetFishing(event == "UNIT_SPELLCAST_CHANNEL_START" and IsFishingSpell(spellID))
	end)

	if EventRegistry and type(EventRegistry.RegisterCallback) == "function" then
		EventRegistry:RegisterCallback("EditMode.Enter", function() SetEditMode(true) end, M)
		EventRegistry:RegisterCallback("EditMode.Exit", function() SetEditMode(false) end, M)
	end
	if EditModeManagerFrame and type(EditModeManagerFrame.IsEditModeActive) == "function"
		and EditModeManagerFrame:IsEditModeActive() then
		inEditMode = true
	end

	ns:RegisterStateCallback(function()
		if fishing then
			Refresh()
		end
	end)

	-- Already fishing (a /reload during the channel, or the first switch-on).
	if UnitChannelInfo then
		local spellID = select(8, UnitChannelInfo("player"))
		SetFishing(IsFishingSpell(spellID))
	end
end

-- Called at login and on every switch-on. After a switch-on Core fires the state callback, which applies
-- the current state.
function M:OnEnable()
	if not installed then
		Install()
	end
end

function M:OnDisable()
	if bar and fishing then
		Refresh(0) -- the switch is off by now, so this shows the bar
	end
end

ns:RegisterModule("FishingBar", M)
