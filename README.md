# Movie UI

A cinematic UI addon for World of Warcraft Forever (interface 16001). It keeps the screen empty most of the time and fades interface elements in only when they are needed.

## What it does

- **Out of combat, weapon sheathed:** only the minimap is visible, stripped of its border, buttons and header.
- **In combat or with a weapon drawn:** action bars 1 and 2 fade in, showing only the skill icons, and the pet bar with them while you have a pet ("Pet bar" on the settings page hides it for good). All other action bars stay hidden. "Action bars 1 and 2" on the settings page can keep them always hidden or always shown instead; their key bindings work either way.
- **Action bar placement:** while Movie UI is on, action bars 1 and 2 and the pet bar sit centred near the bottom of the screen, a tenth of its height up, stacked with bar 2 on top of bar 1 and the pet bar on top of bar 2 (on bar 1 if bar 2 is switched off). `/mui move` (or "Move the action bars" on the settings page) puts a handle on each bar: drag it to move the bar, right click it to put that bar back. A bar you haven't moved stays on top of the one below it and moves with it. The pet bar has a handle only while your pet is out. A black background behind the bars fades in and out with them; "Background opacity" on the settings page sets how dark it is (0% for none). Edit Mode still shows and saves the game's own layout, which comes back when you switch "Place the action bars" off or switch Movie UI off.
- **Always hidden:** player frame, target frame, focus frame, buffs and debuffs, micro menu, bags bar, experience and reputation bars.
- **Minimal nameplates:** the game's nameplates are redrawn in the look of the overhead bars: the name above a thin, flat health bar (red for hostile, yellow for neutral, green for friendly, grey when someone else tapped it), a thinner cast bar with the spell's name underneath while the unit casts, and its raid target marker beside the bar. Your target's nameplate also shows its level next to the name and a faint outline around the bar. A health bar at full health is hidden, leaving only the name, except on your target ("Hide health bars at full health" on the settings page, or `/mui plates full`). Clicking a nameplate still targets. The game's own nameplate is only made invisible, so what it drew besides the bar and the name is not shown: buffs and debuffs on units other than your target, elite, rare, quest and PvP icons, threat colours and glow, and the level badge. Where a unit has no nameplate (too far away, or a kind of unit whose nameplates are off) the game draws its own floating name, which no addon can restyle; "Hide the game's floating names" on the settings page, or `/mui plates names`, switches those off while the minimal nameplates are on and puts them back afterwards. "Nameplate font", "Font size on your target" and "Font size on other nameplates" on the settings page change the text; the fonts to choose from are the game's own and those your other addons share through LibSharedMedia. Turn the minimal nameplates off on the settings page or with `/mui plates` to get the game's nameplates back.
- **Target information on nameplates:** a power bar, health text, buffs and your own debuffs are drawn on the target's nameplate. The health text uses the nameplate font and the target's font size chosen on the settings page, and the stack counts use the font.
- **Health and mana bars overhead:** a health bar and a mana (or rage, energy, focus) bar appear above your character and above your pet, each only while it is not full. The game has no nameplate for your own character, so the spot above your head is estimated from the camera distance; a slider on the settings page moves it up or down. Your pet's bars sit just above yours. The "Pet's bars follow your pet" option (settings page or `/mui bars pet`) puts them on the pet instead: it turns on the game's friendly nameplates, so other friendly players get nameplates too and the pet's own nameplate shows its health, with the mana or focus bar added under it. Switching the option off puts the nameplate options back as they were. Turn the bars off on the settings page or with `/mui bars`.
- **Chat toggle:** a keybind shows and hides the chat. While it is hidden, opening the chat input reveals it until you finish typing. Chattynator windows are supported.
- **Objectives toggle:** a keybind shows and hides the objective tracker.
- **Swing timer:** the game's built-in swing timer fades in in combat or with a weapon drawn, whatever the action bars option says. To leave it alone, type `/run MovieUIDB.swingTimer = false` and then `/reload`.
- **Damage meter:** the game's built-in damage meter appears only in combat or with a weapon drawn, and keeps counting while it is hidden. "Damage meter" on the settings page can keep it always hidden or always shown instead.
- **Fishing bar:** the cast bar stays hidden while you fish with your weapon sheathed; every other cast shows it as usual. "Fishing bar" on the settings page can hide it whenever you fish, or always show it.
- **Other addons' frames:** pick any other addon's frame on screen (for example HunterUtilities or WeaponSwingTimer bars) and choose "Only when active" (it fades in with the action bars) or "Always hidden"; the choices are saved and listed on the settings page, where "Leave alone" gives a frame back to its addon.
- **On/off switch:** one keybind (or `/mui toggle`) switches the whole cinematic mode off and back on without a `/reload`. Switched off, the game looks and behaves as if Movie UI were not installed; your chat and objectives toggles are kept for when you switch it back on. Switching in combat finishes the protected parts when combat ends.
- **Settings page:** a Movie UI page on the AddOns tab of the game's Settings window, with the addon's keybindings, when to show the action bars, the damage meter and the fishing bar, where the action bars sit and how dark their background is, the overhead bars switch, the nameplate options and the list of managed frames.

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
| `/mui plates` | Toggles the minimal nameplates (off: the game's own nameplates) |
| `/mui plates full` | Toggles whether nameplate health bars are hidden at full health |
| `/mui plates names` | Toggles hiding the game's own floating names (drawn where a unit has no nameplate) |
| `/mui plates status` | Prints how many of the game's nameplates are minimal and whether floating names are on |
| `/mui nameplates` | Toggles the nameplate target information |
| `/mui bars` | Toggles the health and mana bars above your character and pet |
| `/mui bars pet` | Toggles whether the pet's bars follow the pet (turns friendly nameplates on or back) |
| `/mui move` | Shows handles to drag action bars 1, 2 and the pet bar (run it again to finish) |
| `/mui move reset` | Puts action bars 1, 2 and the pet bar back in their default spot |
| `/mui count` | Toggles stack and charge counts on action buttons |
| `/mui pick` | Picks another addon's frame on screen to show only when active, or to hide |
| `/mui frames` | Lists the managed frames with their behaviour and status |
| `/mui frame <name> active\|hidden\|leave` | Sets or releases a frame by name (or `Parent.key` path) |

The addon's own messages are printed to chat, which starts hidden.

## Notes

- Action bar 2 only appears if it is enabled in the game's action bar settings.
- Frames that Edit Mode snapped to action bar 1, 2 or the pet bar move with it. The bars can't be moved in combat.
- If the cast bar is locked to the player frame in Edit Mode, it is hidden with that frame. Unlock it in Edit Mode to keep it.
- The addon does not modify any other addon's files.

## License

Licensed under the [Apache License, Version 2.0](LICENSE).
