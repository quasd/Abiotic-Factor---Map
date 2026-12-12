# Installing AbioticMap

AbioticMap adds an in-game map to Abiotic Factor. Press **M** for a map of the facility, centred on you. It fills in as you explore and as you pick up the game's paper maps. It runs on [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS), a mod loader for Unreal Engine games.

Fan-made; not affiliated with or endorsed by Deep Field Games or Playstack. Abiotic Factor is their game.

New versions, source code and bug reports: https://github.com/quasd/Abiotic-Factor---Map

- Works in single player and in multiplayer. Each player installs it for themselves. Other players and the server don't need it.
- Tested with UE4SS **v3.0.1-553-gc68f4f7**. Other UE4SS versions may not work.
- A game update can break UE4SS or the mod. If the game crashes or the map stops working after an update, remove the mod (see [Uninstall](#uninstall)).

There are two zips:

| Zip | Contains | Use when |
|---|---|---|
| `AbioticMap-…-full.zip` | `Win64/`: UE4SS, already set up for this game, with the mod inside | you don't have UE4SS yet (most people) |
| `AbioticMap-….zip` | `mod/AbioticMap` and the Linux `install.sh` | you already use UE4SS, or you install on Linux with the script |

## Find the game folder

In Steam, right-click **Abiotic Factor** and choose **Manage → Browse local files**. Then open `AbioticFactor\Binaries\Win64`. It holds `AbioticFactor-Win64-Shipping.exe`. Below, this folder is called **Win64**.

## Windows

1. Quit the game.
2. Unzip `AbioticMap-…-full.zip`.
3. Copy everything inside its `Win64` folder (`dwmapi.dll` and the `ue4ss` folder) into the game's **Win64** folder.
4. Start the game, load a save and press **M**.

No launch options are needed on Windows.

**If you already have UE4SS:** use the small zip. Copy `mod/AbioticMap` into `Win64\ue4ss\Mods\`. Then open `Win64\ue4ss\UE4SS-settings.ini` and set `HookLoadMap = 0`, because otherwise the game crashes at the main menu. The mod's `enabled.txt` turns it on; you don't have to edit `mods.txt`.

## Linux (Steam with Proton)

The game runs through Proton. UE4SS works there too, but Proton must be told to load its `dwmapi.dll`.

**Option A: the install script** (small zip, or a clone of this repo). It needs `curl`, `unzip` and `sha256sum`. Most systems have them already. If not:

```bash
sudo pacman -S --needed curl unzip coreutils    # Arch, Manjaro
sudo apt install curl unzip coreutils           # Debian, Ubuntu, Mint
sudo dnf install curl unzip coreutils           # Fedora
```

On the Steam Deck the system is read-only, so `pacman` doesn't work without extra steps. Use option B instead.

```bash
./install.sh --dry-run   # shows every file it would copy, changes nothing
./install.sh             # downloads UE4SS v3.0.1-553-gc68f4f7 (sha256 checked) and installs it with the mod
```

The script finds the game in native and Flatpak Steam, including extra Steam library folders. If it can't find it, pass `--game-dir /path/to/Win64`. It refuses to run while the game is running.

**Option B: by hand.** Do the Windows steps 2–3 with the full zip.

**Then, either way, set the launch option.** In Steam, open Abiotic Factor → Properties → Launch Options and enter:

```
WINEDLLOVERRIDES="dwmapi=n,b" %command%
```

If you already have launch options, put `WINEDLLOVERRIDES="dwmapi=n,b"` at the front and keep `%command%` and anything after it.

Steam Deck: the Linux steps should work in desktop mode, but this has not been tested.

## Using it

| Key | Action |
|---|---|
| `M` | show / hide the map |
| `Esc` | close the map (while it is open) |
| `Page Up` / `Page Down` or mouse wheel | zoom |
| arrow keys or moving the mouse | pan (`Home` centres on you again; the map always opens centred on you) |
| `L` | show / hide the colour legend |
| `P` | add a waypoint where you stand (or at the view centre after panning); its number and distance also float over the spot in the 3D view |
| `Del` / `Ctrl+Del` | remove the nearest waypoint / all waypoints |
| `F7` | other players' nameplates on / off |

- **You need an Employee Locator** (trinket or watch) to see where you are on the map. Without one the map still shows the areas you know, but not you.
- **What the map shows:** areas you have walked through, and every sector whose paper map you have picked up.
- **Your bed** shows with a bed icon and its distance. The mod remembers where it last saw it, so it shows from anywhere.
- **Your dropped bag:** when you die, the bag you leave behind shows as a red skull with its distance until you pick it up. If a marker stays after the bag is gone, centre the map on it and press `Del`.
- **Also marked:** tram lines, weather stop buttons (radiation leak, fog), vehicle and cart recall stations, and keypads. A keypad's name, such as "Class 3 (Hacker T3)", tells you which Keypad Hacker opens it without the code (Class 6: the Gatekey). Zoomed out, it shows just the item, such as "Hacker T3". Keypads you have already opened are left off the map.
- **You don't need to remember the keys:** while the map is open, its top-right corner lists them all.
- **Legend:** the box in the map's bottom-left corner says what each colour means. `L` hides or shows it.
- **Settings:** the file `ue4ss/Mods/AbioticMap/Scripts/config.lua`. Each setting has a comment.

## Updating

Replace the `ue4ss/Mods/AbioticMap` folder with the new one. To keep your progress, keep these files from the old folder, if they are there:

- `visited.lua`: the areas you explored;
- `waypoints.lua`: your waypoints;
- `keypads.lua`: keypads you have opened;
- `bed.lua`: where your bed is;
- `deathbags.lua`: bags you dropped and haven't picked up yet;
- `npcs.lua`: NPCs and vendors you have met.

On Linux with the script: `./install.sh --mod-only`, which keeps them all.

## Uninstall

- **Windows:** delete `dwmapi.dll` and the `ue4ss` folder from **Win64**. If you use UE4SS for other mods, delete only `ue4ss\Mods\AbioticMap`.
- **Linux, installed with the script:** run `./install.sh --uninstall`.
- **Linux, installed by hand:** delete the same files as on Windows.
- **On Linux, either way:** remove `WINEDLLOVERRIDES="dwmapi=n,b"` from the launch options.

## Troubleshooting

- **The log** is `Win64/ue4ss/UE4SS.log`. Lines from the mod start with `[AbioticMap]`.
- **Nothing happens when you press M:**
  - Check that the log mentions AbioticMap.
  - On Linux, check the launch option. Without it, UE4SS doesn't load and `UE4SS.log` is not created.
  - On Windows, check that `dwmapi.dll` is still in **Win64**. It is UE4SS's loader, and some antivirus programs (including Windows Defender) quarantine it because it loads code into the game. If it was removed, restore it from your antivirus's quarantine and allow it, or copy it again from the zip. Without it, `UE4SS.log` is not created.
- **The game crashes at the main menu:** set `HookLoadMap = 0` in `Win64/ue4ss/UE4SS-settings.ini`. The full zip and the script already do this.
- **The map is blank:** load a save first. The map fills in as you explore or find sector maps. To see everything, set `Config.WorldMapReveal = "all"` in `config.lua`.
- **Reporting a problem:** press `Ctrl+F9` in game. This writes diagnostics to `UE4SS.log`; send that file.

## Licence

AbioticMap is released under the MIT License (see `LICENSE`).

## Credits

This mod runs on [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) (RE-UE4SS) by the UE4SS team, which makes Lua mods for Unreal Engine games possible. Thank you!

UE4SS is released under the MIT License, Copyright (c) 2022 Narknon. The full zip includes it unchanged, with its licence in `Win64/ue4ss/LICENSE`.
