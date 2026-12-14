# Movie UI

A cinematic UI addon for World of Warcraft Forever (interface 16001). It keeps the screen empty most of the time and fades interface elements in only when they are needed.

## What it does

- **Out of combat, weapon sheathed:** only the minimap is visible, stripped of its border, buttons and header.
- **In combat or with a weapon drawn:** action bars 1 and 2 fade in, showing only the skill icons. All other action bars stay hidden.
- **Always hidden:** player frame, target frame, focus frame, buffs and debuffs, micro menu, bags bar, experience and reputation bars.
- **Target information on nameplates:** a power bar, health text and buffs are drawn on the target's nameplate.
- **Health and mana bars overhead:** a health bar and a mana (or rage, energy, focus) bar appear above your character and above your pet, each only while it is not full. The game has no nameplate for your own character, so the spot above your head is estimated from the camera distance; a slider on the settings page moves it up or down. Your pet's bars sit just above yours. The "Pet's bars follow your pet" option (settings page or `/mui bars pet`) puts them on the pet instead: it turns on the game's friendly nameplates, so other friendly players get nameplates too and the pet's own nameplate shows its health all the time, with the mana or focus bar added under it. Switching the option off puts the nameplate options back as they were. Turn the bars off on the settings page or with `/mui bars`.
- **Chat toggle:** a keybind shows and hides the chat. While it is hidden, opening the chat input reveals it until you finish typing. Chattynator windows are supported.
- **Objectives toggle:** a keybind shows and hides the objective tracker.
- **Swing timer:** the game's built-in swing timer fades in and out with the action bars. To leave it alone, type `/run MovieUIDB.swingTimer = false` and then `/reload`.
- **Other addons' frames:** pick any other addon's frame on screen (for example HunterUtilities or WeaponSwingTimer bars) and choose "Only when active" (it fades in with the action bars) or "Always hidden"; the choices are saved and listed on the settings page, where "Leave alone" gives a frame back to its addon.
- **On/off switch:** one keybind (or `/mui toggle`) switches the whole cinematic mode off and back on without a `/reload`. Switched off, the game looks and behaves as if Movie UI were not installed; your chat and objectives toggles are kept for when you switch it back on. Switching in combat finishes the protected parts when combat ends.
- **Settings page:** a Movie UI page on the AddOns tab of the game's Settings window, with the addon's keybindings, the overhead bars switch and the list of managed frames.

## Installation

Copy this folder into `World of Warcraft\_forever_\Interface\AddOns\` as `MovieUI`, then enable **Movie UI** in the addon list.

## Keybinds

Set them in Options → Keybindings → AddOns → Movie UI, or on the Movie UI page (`/mui config`):

- Toggle Movie UI
- Toggle Chat
- Toggle Objectives

## Commands

`/movieui` (or `/mui`) lists all commands.

| Command | Effect |
|---|---|
| `/mui toggle` | Switches Movie UI off (the default interface) or back on |
| `/mui on` / `/mui off` | Switches Movie UI on or off |
| `/mui status` | Prints whether Movie UI is switched on, the active state and the raw sheath value |
| `/mui config` | Opens the Movie UI page in the game's Settings window |
| `/mui chat` | Toggles the chat |
| `/mui objectives` | Toggles the objective tracker |
| `/mui hud [key]` | Lists the hidden HUD elements, or switches one (applies after `/reload`) |
| `/mui nameplates` | Toggles the nameplate target information |
| `/mui bars` | Toggles the health and mana bars above your character and pet |
| `/mui bars pet` | Toggles whether the pet's bars follow the pet (turns friendly nameplates on or back) |
| `/mui count` | Toggles stack and charge counts on action buttons |
| `/mui pick` | Picks another addon's frame on screen to show only when active, or to hide |
| `/mui frames` | Lists the managed frames with their behaviour and status |
| `/mui frame <name> active\|hidden\|leave` | Sets or releases a frame by name (or `Parent.key` path) |

The addon's own messages are printed to chat, which starts hidden.

## Notes

- Action bar 2 only appears if it is enabled in the game's action bar settings.
- If the cast bar is locked to the player frame in Edit Mode, it is hidden with that frame. Unlock it in Edit Mode to keep it.
- The addon does not modify any other addon's files.

## License

Licensed under the [Apache License, Version 2.0](LICENSE).
