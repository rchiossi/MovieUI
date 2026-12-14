# Movie UI

A cinematic UI addon for World of Warcraft Forever (interface 16001). It keeps the screen empty most of the time and fades interface elements in only when they are needed.

## What it does

- **Out of combat, weapon sheathed:** only the minimap is visible, stripped of its border, buttons and header.
- **In combat or with a weapon drawn:** action bars 1 and 2 fade in, showing only the skill icons. All other action bars stay hidden.
- **Always hidden:** player frame, target frame, focus frame, buffs and debuffs, micro menu, bags bar, experience and reputation bars.
- **Target information on nameplates:** a power bar, health text and buffs are drawn on the target's nameplate.
- **Chat toggle:** a keybind shows and hides the chat. While it is hidden, opening the chat input reveals it until you finish typing. Chattynator windows are supported.
- **Objectives toggle:** a keybind shows and hides the objective tracker.

## Installation

Copy this folder into `World of Warcraft\_forever_\Interface\AddOns\` as `MovieUI`, then enable **Movie UI** in the addon list.

## Keybinds

Set them in Options → Keybindings → AddOns → Movie UI:

- Toggle Chat
- Toggle Objectives

## Commands

`/movieui` (or `/mui`) lists all commands.

| Command | Effect |
|---|---|
| `/mui status` | Prints the active state and the raw sheath value |
| `/mui chat` | Toggles the chat |
| `/mui objectives` | Toggles the objective tracker |
| `/mui hud [key]` | Lists the hidden HUD elements, or switches one (applies after `/reload`) |
| `/mui nameplates` | Toggles the nameplate target information |
| `/mui count` | Toggles stack and charge counts on action buttons |

The addon's own messages are printed to chat, which starts hidden.

## Notes

- Action bar 2 only appears if it is enabled in the game's action bar settings.
- If the cast bar is locked to the player frame in Edit Mode, it is hidden with that frame. Unlock it in Edit Mode to keep it.
- The addon does not modify any other addon's files.

## License

Licensed under the [Apache License, Version 2.0](LICENSE).
