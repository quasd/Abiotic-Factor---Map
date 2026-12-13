# Installing AbioticMap

In-game map for Abiotic Factor. Press **M**. Fan-made; not affiliated with Deep Field Games or Playstack.

Source and issues: https://github.com/quasd/Abiotic-Factor---Map

- Only you need it; other players and the server don't.
- Uses UE4SS v4.0.0 (earlier: v3.0.1-553-gc68f4f7; it leaks Lua memory, which the mod works around).
- If a game update breaks things, [uninstall](#uninstall).

| Zip | Use when |
|---|---|
| `AbioticMap-…-full.zip` | no UE4SS yet (most people) |
| `AbioticMap-….zip` | you already have UE4SS, or use the Linux script |

**Win64 folder:** Steam → right-click Abiotic Factor → Manage → Browse local files → `AbioticFactor\Binaries\Win64`.

## Windows

1. Quit the game.
2. Copy the contents of the full zip's `Win64` folder (`dwmapi.dll`, `ue4ss`) into **Win64**.
3. Start the game, load a save, press **M**.

Already have UE4SS: copy `mod/AbioticMap` from the small zip into `Win64\ue4ss\Mods\` and set `HookLoadMap = 0` in `Win64\ue4ss\UE4SS-settings.ini`.

## Linux (Proton)

1. Install, either:
   - `./install.sh` from the small zip (needs `curl`, `unzip`, `sha256sum`; `--dry-run` to preview, `--game-dir DIR` if not found), or
   - the Windows steps with the full zip (use this on Steam Deck).
2. Steam → Abiotic Factor → Properties → Launch Options: `WINEDLLOVERRIDES="dwmapi=n,b" %command%`

## Using it

| Key | Action |
|---|---|
| `M` / `Esc` | open / close |
| `Page Up` / `Page Down`, wheel | zoom |
| arrows, mouse | pan (`Home` re-centres) |
| `L` | legend |
| `P` | add waypoint |
| `Del` / `Ctrl+Del` | remove nearest / all waypoints |
| `F7` | nameplates on / off |

- Your position needs an Employee Locator.
- Areas show once visited or once you have their paper map.
- Keys are listed on the map; the legend explains the colours.
- Settings: `ue4ss/Mods/AbioticMap/Scripts/config.lua`.

## Updating

Replace `ue4ss/Mods/AbioticMap`, but keep these files from the old one: `visited.lua`, `waypoints.lua`, `keypads.lua`, `bed.lua`, `deathbags.lua`, `npcs.lua`. Linux script: `./install.sh --mod-only` does this.

## Uninstall

- Windows: delete `dwmapi.dll` and `ue4ss` from **Win64** (or just `ue4ss\Mods\AbioticMap` if you use other UE4SS mods).
- Linux: `./install.sh --uninstall` or delete the same files, then remove the launch option.

## Troubleshooting

- Log: `Win64/ue4ss/UE4SS.log` (mod lines start with `[AbioticMap]`). No log = UE4SS didn't load: check the launch option (Linux) or whether antivirus removed `dwmapi.dll` (Windows).
- Crash at main menu: set `HookLoadMap = 0` in `UE4SS-settings.ini`.
- Blank map: load a save; or set `Config.WorldMapReveal = "all"`.
- Report: press `Ctrl+F9` in game and send `UE4SS.log`.

## Licence

MIT. Includes [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) (MIT, © 2022 Narknon), licence in `Win64/ue4ss/LICENSE`.
