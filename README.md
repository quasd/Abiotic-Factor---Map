# AbioticMap

In-game map for Abiotic Factor. UE4SS Lua mod, Windows and Linux (Proton).

Fan-made; not affiliated with Deep Field Games or Playstack.

![Facility map in game](docs/images/facility-map.png)

- **M** opens a zoomable, north-up map of the whole facility, centred on you.
- Areas appear once you walk through them or pick up their paper map. Works in single player and as a multiplayer client.
- Shows your bed, your dropped bag, NPCs and vendors you've met, waypoints (also in 3D), trams, weather stop buttons, recall stations and keypads with the Keypad Hacker tier.
- Lists your active quest objectives in the top-left and stars the game's waypoint for each (where it has one).
- Your position needs an Employee Locator. Other players show on the map and as nameplates.

## Install

Get the zips from [Releases](../../releases). Full guide: [INSTALL.md](INSTALL.md).

**Windows:** quit the game, copy the contents of the full zip's `Win64` folder into `AbioticFactor\Binaries\Win64`, start the game, press **M**.

**Linux:** `./install.sh`, then set the Steam launch option `WINEDLLOVERRIDES="dwmapi=n,b" %command%`.

Update the mod only: `./install.sh --mod-only`. Uninstall: `./install.sh --uninstall`.

## Keys

| Key | Action |
|---|---|
| `M` / `Esc` | open / close |
| `Page Up` / `Page Down`, wheel | zoom |
| arrows, mouse | pan |
| `Home` | centre on you |
| `L` | legend |
| `P` | add waypoint |
| `Del` / `Ctrl+Del` | remove nearest / all waypoints |
| `F7` | nameplates on / off |
| `Ctrl+F9` | write diagnostics to `UE4SS.log` |

Settings: `mod/AbioticMap/Scripts/config.lua`.

## Status

Played on Linux. Windows install not yet confirmed; please report issues with `UE4SS.log`. Not yet tried in game: [checklist](docs/NOTES.md#in-game-test-checklist).

## Building the zips

`tools/make_release.sh` (Linux only; needs `git`, `curl`, `unzip`, `sha256sum`, `zip`) writes to `dist/`:

- `AbioticMap-<date>-<commit>.zip`: mod, `install.sh`, `INSTALL.md`.
- `AbioticMap-<date>-<commit>-full.zip`: adds `Win64/` with UE4SS v3.0.1-553-gc68f4f7 and the mod.

## Development

- `tests/run.sh`: tests (needs lua5.4).
- `tools/render_world_map.py` (`--uu 20`), `tools/tram_lines.py`, `tools/map_buttons.py` (then `tools/marker_layers.py`), `tools/map_quests.py`, `tools/npc_names.py`: regenerate map data; see `--help`.
- Design and research notes: [docs/NOTES.md](docs/NOTES.md).
- The area change freeze near the Pens, its cause and how to fix it in the game or another mod: [docs/lighting-scenario-hitch.md](docs/lighting-scenario-hitch.md).

## Licence

MIT. Runs on [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) (MIT, © 2022 Narknon); thanks to the UE4SS team.
