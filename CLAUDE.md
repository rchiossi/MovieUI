# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Movie UI is a World of Warcraft addon in plain Lua that keeps the screen empty and fades interface elements in only when needed. README.md describes every user-facing feature and slash command; update it when one changes.

## Running and checking changes

There is no build step, linter or test suite. The repository is the live addon folder: the client loads the files listed in `MovieUI.toc`, so a change is tested in game by the user.

- `/reload` picks up edits to existing files. A new file must be added to `MovieUI.toc`.
- `/mui status` prints the master switch, the active/idle state, the raw sheath value and the registered modules. `/mui plates status` and `/mui frames` do the same for nameplates and managed frames.
- The addon prints to chat, which Movie UI hides by default (`/mui chat` shows it).
- Check each change with the master switch off and on again (`/mui toggle`), and when switching in combat.

## Target client

The client is WoW Forever (`_forever_`, interface 16001, version 1.60.1, game type "camelot"). Despite the 1.x number, its UI is the modern retail one: `EditModeManagerFrame`, `MainActionBar` and `ObjectiveTrackerFrame` exist; `MainMenuBar`, `WatchFrame` and `QuestWatchFrame` do not. Don't assume Classic-era frames or APIs.

- Blizzard's UI source is not on disk. The reference is the `forever` branch of `Gethe/wow-ui-source` on GitHub. When that doesn't settle it, ask the user for a `/dump` in game.
- Nil-check every Blizzard frame and API. A missing one is a silent no-op, never an error.
- **Secret values:** unit health, power, auras, cast info and some frame queries can return values that Lua may not compare or do arithmetic on. Either treat a secret as unknown (the `readable` / `plain` / `Query` helpers, built on `issecretvalue`) or pass it straight to a widget setter that accepts secrets, such as `StatusBar:SetValue`, `FontString:SetText` or `SetAlpha`. "Is it full?" is answered by `UnitHealthPercent` / `UnitPowerPercent` through a curve fed to `SetAlpha`.

## Architecture

All files share the addon namespace (`local ADDON, ns = ...`). `Core.lua` loads first and provides the services; each other file is one module that calls `ns:RegisterModule(name, module)`.

Core services:

- `ns.defaults` / `ns.db`: modules add their defaults at file load. Core merges them into the `MovieUIDB` saved variable on `ADDON_LOADED`, so `ns.db` is nil before that.
- `ns:RegisterEvent`, `ns:RegisterSlash`: each callback runs isolated, so one error doesn't stop the others. There is no unregister for events.
- `ns:IsActive` / `ns:RegisterStateCallback`: the active/idle state. Active means in combat or weapon drawn. Sheathing has no event, so Core polls `GetSheathState()`; going idle waits `idleDelay` seconds. On combat start the callbacks run inside `PLAYER_REGEN_DISABLED`, before lockdown, while protected calls are still allowed.
- `ns:ShouldShow(mode)`: whether an element with a "when to show it" option (`ns.SHOW_ACTIVE`, `ns.SHOW_NEVER`, `ns.SHOW_ALWAYS`) is on screen now. Used by `ActionBars.lua` (bars 1 and 2), `DamageMeter.lua` and `FishingBar.lua`.
- `ns:RunOutOfCombat(fn)`: runs now, or queues until combat ends. A queued function must read the current state when it runs, not capture it when queued.
- `ns:FadeTo(frame, alpha, duration, onFinished)`: the shared fader. It only calls `GetAlpha` / `SetAlpha`, so it also accepts a proxy table (see `SwingTimer.lua`).
- `ns.hiddenParent`: a hidden frame; anything reparented to it stays invisible however often Blizzard shows it.

### Master switch contract

Switched off, the game must behave as if Movie UI were not installed, without a `/reload`. This shapes every module:

- `OnEnable` runs at login and on every switch-on, so it must be re-entrant: install hooks, events and state callbacks once, re-apply everything else.
- `OnDisable` (called in reverse registration order) puts back what Blizzard last wanted: parent, strata, level, alpha, mouse state and CVars. Alpha changes at once; protected parts wait for combat end.
- `hooksecurefunc` hooks can't be removed, so each hook and queued step does nothing when `ns:IsEnabled()` is false.
- If switched off at login, `OnEnable` doesn't run. `Settings.lua` and `Frames.lua` therefore also set themselves up on `PLAYER_LOGIN`.
- A module's own on/off option is separate from the master switch, and the saved choice survives switching.

### Hiding Blizzard frames

Never call `Hide` / `SetShown` on Edit Mode or protected frames, replace Blizzard functions, or write fields on Blizzard tables: that causes taint, and Blizzard shows the frames again anyway. Use one of these:

- **Reparent to `ns.hiddenParent`**, out of combat, with a `SetParent` hook that re-asserts it: frames that are never shown (`Hud.lua`, `Minimap.lua`, the extra bars in `ActionBars.lua`).
- **Alpha 0 with a `SetAlpha` hook** that re-applies ours when Blizzard sets its own: frames Blizzard must keep driving (`SwingTimer.lua`, `FishingBar.lua`, `Objectives.lua`, `Plates.lua`). Where Blizzard's alpha varies, the hook also records it so it can be restored. `DamageMeter.lua` needs no hook, but must use alpha: its `OnShow` reads values that are secret in combat, so showing it from addon code would taint it.
- **Reparent into a container and drive the container**: other addons' frames (`Frames.lua`), so the owning addon keeps control of its own alpha and shown state. Protected frames use separate containers.

Each file's header comment explains why its technique was chosen, what was checked in the Blizzard source and the known limits. Read it before changing the file, and keep it current.

### Links between modules

- `Plates.lua` draws the minimal nameplates over Blizzard's invisible ones. `Nameplates.lua` (target power, auras and health text) and `Overhead.lua` (bars above the player and pet) attach to its bars through `ns.Plates:GetBar(plate)`, `:IsLeaving(plate)` and `:RegisterCallback(fn)`. Both must also work with minimal nameplates off, when they attach to Blizzard's plate. `Plates.lua` also owns the nameplate font and its two sizes (target, others): any text on a nameplate gets its font from `ns.Plates:ApplyFont(fontString, size)` and re-applies it in `:RegisterFontCallback(fn)`.
- `BarPlacement.lua` positions bars 1, 2 and the pet bar and draws the background behind them. It calls only the C `SetPoint` / `ClearAllPoints` (Edit Mode overrides the Lua ones) and re-asserts after Blizzard's own calls through hooks. Its background frames fade with the bars through `ns.ActionBars:AddFollower`, its move mode keeps the bars shown through `ns.ActionBars:SetForceShow`, and `ActionBars.lua` calls `ns.BarPlacement:OnBarsChanged()` when the pet bar option hides it or gives it back.
- `Frames.lua` manages other addons' frames; `Picker.lua` is the click-to-pick UI for it and reads `ns.Frames` at file load, so `Frames.lua` must come first in the TOC.
- `Settings.lua` builds the page in the game's Settings window from `AddSection` builders, using the other modules' getters and setters.
- `Bindings.xml` is loaded by the client without a TOC entry. It calls the global `MovieUI_Toggle*` functions; the labels are the `BINDING_*` globals in `Core.lua`.
- Options that change game CVars (friendly nameplates in `Overhead.lua`, floating names in `Plates.lua`) save the previous values in `ns.db` and restore them when switched off. The exception is `nameplateShowEnemies`, which `Nameplates.lua` may turn on at login and deliberately leaves on.

## Design rules

- There is one visibility rule, active or idle. Action bars 1 and 2 (with the pet bar), the damage meter and the fishing bar follow it by default and have an option to be always hidden or always shown. The overhead bars and nameplates are exempt: they show whenever they have something to tell.
- No reveal on mouseover. Hidden HUD elements are reached through the game's own keybinds.
- Never modify another addon's files; support for other addons (such as Chattynator in `Chat.lua`) lives here.
