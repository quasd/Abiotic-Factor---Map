# Abiotic Factor map mod (AbioticMap)

An in-game 2D map for Abiotic Factor, built as a UE4SS Lua mod. **Players: see [INSTALL.md](INSTALL.md)** (Windows and Linux).

- **M** shows or hides the map. It opens on the **facility map**: one seamless, north-up plan of the whole facility drawn from the game's level geometry. It is centred on you, and you can zoom and pan it. A red pin marks your position, and its tip points the way you're facing.
- **What it reveals:** an area shows once you have walked through it, or once you have picked up that sector's paper map. The mod reads the game's own replicated map collection (`CurrentMaps` on your character's progression component), so it works in single player and as a multiplayer client.
- **Also drawn:** your bed, tram lines and stations, weather stop buttons, vehicle and cart recall stations, and keypads with the Keypad Hacker tier that opens them.
- **O** switches to the game's own paper map of the sector you are in.
- **Other players** are shown on the map and as nameplates.
- **Images:** the facility map layers are rendered from the game's level geometry. Everything else uses the game's own map textures and icons. The mod ships no third-party images.

Status: played in game on Linux (Proton). These newer features are unit-tested but not yet tried in game:

- mouse-wheel zoom;
- connecting areas;
- button and keypad markers.

Windows has not been tested. Nine of the ten paper maps ship with a world→map calibration fitted from the game's level data. The Residences need a short calibration in game (see below).

## Install (Linux script)

Players: [INSTALL.md](INSTALL.md) covers Windows, Linux and release zips. This section describes the script in detail.

Requirements: Steam, Abiotic Factor on Proton, `curl`, `unzip` and `sha256sum` (part of coreutils, already installed on most systems). To install them:

```bash
sudo pacman -S --needed curl unzip coreutils    # Arch, Manjaro
sudo apt install curl unzip coreutils           # Debian, Ubuntu, Mint, Pop!_OS
sudo dnf install curl unzip coreutils           # Fedora
```

```bash
./install.sh --dry-run     # prints every file and command, changes nothing
./install.sh               # installs UE4SS v3.0.1-553-gc68f4f7 + AbioticMap
```

The installer:

1. Downloads `UE4SS_v3.0.1-553-gc68f4f7.zip` from the UE4SS GitHub "experimental" release into
   `~/.cache/abiotic-factor-map/`. It checks the sha256 (`2475bd35…974b495f`).
   To use a local copy instead, pass `--ue4ss-zip FILE`.
2. Copies `dwmapi.dll` and `ue4ss/` into the game's `Binaries/Win64/` folder. It finds that folder in native Steam (`~/.local/share/Steam`, `~/.steam/steam`) and Flatpak Steam, including extra library folders from `libraryfolders.vdf`.
   To use another folder, pass `--game-dir DIR`.
3. Sets `HookLoadMap = 0` in `ue4ss/UE4SS-settings.ini`. UE4SS's LoadMap hook crashes Abiotic Factor at the main menu; see [docs/NOTES.md](docs/NOTES.md#crash-at-the-main-menu-ue4ss-loadmap-hook-fixed).
4. Rewrites `ue4ss/Mods/mods.txt` and `mods.json`. The UE4SS sample mods are turned off, and only `Keybinds` and `AbioticMap` are turned on.
5. Copies `mod/AbioticMap` to `ue4ss/Mods/AbioticMap`. An existing `calibration_user.lua` is never overwritten.
6. Writes `ue4ss/abiotic-map-install-manifest.txt`, which uninstall uses.

The installer refuses to run while the game is running. It also stops if a `dwmapi.dll` or `ue4ss/` exists that it didn't install. With `--force` it installs anyway: it first backs up every file it would overwrite as `*.abiotic-map-backup`, and uninstall restores those files.

**Steam launch option (manual step).** The script never changes Steam settings. Open Steam → Abiotic Factor → Properties → Launch Options and set:

```
WINEDLLOVERRIDES="dwmapi=n,b" %command%
```

If you already have launch options, put `WINEDLLOVERRIDES="dwmapi=n,b"` at the front.

**Updating only the mod** after a `git pull`: `./install.sh --mod-only`

## Release zips

`tools/make_release.sh` builds two zips for players in `dist/`. It publishes nothing; where to share them is up to you. See [INSTALL.md](INSTALL.md) for what each zip holds.

It also needs `git` and `zip`: `sudo pacman -S --needed git zip` (Arch), `sudo apt install git zip` (Debian), or `sudo dnf install git zip` (Fedora).

- `AbioticMap-<date>-<commit>.zip` holds the mod, `install.sh` and `INSTALL.md`.
- `AbioticMap-<date>-<commit>-full.zip` adds `Win64/`: UE4SS v3.0.1-553-gc68f4f7, set up by running `install.sh` against an empty folder, with the mod inside. UE4SS is MIT licensed; its `LICENSE` is included.
- Only files tracked by git go in. The script refuses to run with uncommitted changes unless you pass `--allow-dirty`.

## Uninstall

```bash
./install.sh --uninstall --dry-run   # show what would be removed
./install.sh --uninstall
```

Your `calibration_user.lua`, `waypoints.lua`, `visited.lua` and `bed.lua`, if any, are saved first to `calibration/` in this repo. If the script installed UE4SS, it removes `dwmapi.dll` and `ue4ss/` completely. If UE4SS was already there (`--force`), it removes only `Mods/AbioticMap`, restores the backed-up files, and leaves any UE4SS files that the zip added. Finally, take `WINEDLLOVERRIDES="dwmapi=n,b"` out of the launch options.

## Keys

| Key | When | Action |
|---|---|---|
| `M` | any time | show / hide the map |
| `Page Up` / `Page Down`, mouse wheel | facility map | zoom in / out |
| arrows (Shift = small, Ctrl = large steps) | facility map | pan |
| `Home` | facility map | centre on yourself again |
| `P` | facility map | add a waypoint at the view centre (where you are, unless you panned) |
| `Del` | facility map | remove the waypoint nearest the view centre |
| `Ctrl+Del` | facility map | remove all waypoints |
| `O` | map open | facility map ↔ paper map of your sector |
| `Page Down` / `Page Up`, mouse wheel | paper map | browse the maps you have found |
| `Home` | paper map | go back to the map of the sector you are in |
| `F8` | map open | calibration mode on / off |
| `F7` | any time | other players' nameplates on / off |

| arrows (Shift = 1 px, Ctrl = 40 px, plain = 8 px) | calibration | move the yellow cursor |
| `Enter` | calibration | record "I am standing at the cursor" |
| `Del` | calibration | delete this map's points |
| `Ctrl+F9` | any time | write diagnostics to `ue4ss/UE4SS.log` |

The mouse wheel normally switches your hotbar slot. While the map is open, the mod puts your slot back after each scroll. The item may flicker for a moment. With the map closed, the wheel works as usual. `Config.MouseWheelZoom = false` leaves the wheel to the game.

## Facility map

The facility map is one seamless plan of the facility, built offline from the level geometry by `tools/render_world_map.py`. Floors are filled with a colour per sector, and walls are drawn light. It ships as one transparent PNG per streamed level (`worldmap/*.png`, about 2.1 MB) plus their placement in `Scripts/worldmap.lua`. The mod loads the PNGs at runtime.

- **What it shows** (`Config.WorldMapReveal`):
  - `"visited"` (default): sectors whose paper map you found, plus every level you have walked through. Visits are saved in `Mods/AbioticMap/visited.lua`; delete that file to reset.
  - `"found"`: found maps only.
  - `"all"`: everything.
- **Connecting areas** (tunnels, tram stations, halls between sectors) belong to the game's persistent level. They are drawn in neutral grey and split into 45 parts. A part shows once you have stood in it, or when an area it touches is shown.
- **Stacked floors:** the level you are in is drawn on top. Levels at your height are nearly opaque. Others are faint. Levels directly above or below yours (such as the office floors) are hidden.
- **Tram:** tram tracks are drawn as amber lines and stations as white diamonds, wherever they run near a revealed area. Tunnels between areas belong to the nearest one. `Config.WorldMapTram = false` hides them.
- **Buttons:** useful buttons show as small squares in revealed areas:
  - blue: the two weather stop buttons. "Ends Radiation leak" is in MF West (crane room); "Ends Fog" is in Office 3. Their names are always shown.
  - green: the 10 vehicle recall stations and the cart recall button. Their names show when you zoom in (`Config.WorldMapButtonLabelSpan`).
  - orange: keypads (84, one marker per door). The name gives the clearance class and the item that opens it without the code: "Class 3 (Hacker T3)". Class 1 opens with the plain Keypad Hacker; Class 6 needs the Gatekey. The names show when you zoom in. `Config.WorldMapKeypads = false` hides keypads.
  - `Config.WorldMapButtons = false` hides the other buttons. Tram call buttons are not marked; they are at the tram stations.
- **Waypoints:** press `P` to mark a spot. It goes where you stand. To place it elsewhere, pan with the arrows first; a small pink cross shows the view centre while you are panned.
  - Each waypoint is a pink diamond with its number and its distance from you, such as "2  140 m". Waypoints outside the view stay at the map edge in their direction, dimmed.
  - `Del` removes the waypoint nearest the view centre; `Ctrl+Del` removes all of them.
  - They are saved in `Mods/AbioticMap/waypoints.lua` and shared by all your saves. They are not shared with other players.
  - Up to 50 waypoints. The keys are `Config.Keys.Waypoint` and `Config.Keys.ClearPoints`.
- **Bed:** your bed is shown with the game's bed icon and its distance, such as "Bed  140 m". Like waypoints, it stays at the map edge, dimmed, when it is outside the view.
  - The mod reads it from your character, or finds a bed with your name on it. Beds in areas that are not loaded can't be seen, so the last seen spot is saved in `Mods/AbioticMap/bed.lua`, one entry per world.
  - When you host or play alone, the entry is the world save's name. As a client the host's save name isn't visible, so all servers share one entry; it is corrected the next time you are near your bed.
  - A bed that is gone is forgotten when you come within 30 m of its spot and the mod sees other beds there but not yours.
  - `Config.WorldMapBed = false` hides it.
- **Names:** sectors whose map you found are labelled. The footer counts mapped areas and found maps, and shows the current zoom.
- `Config.WorldMap = false` turns the facility map off. `Config.DefaultView = "sector"` opens the paper map first.

## Overview (fallback)

Only used when the facility map files are missing. Press `O` while the map is open to see every calibrated sector at its real place in the world, fitted to the screen. Found sectors show their map. Sectors you have not found are dark boxes with their name. Sectors that are not calibrated yet are left out, and the footer counts them. Your arrow and other players (under the pager rule) are drawn across all sectors. The office floors overlap because they sit above each other; the sector you are in is drawn on top.

## Other players

In multiplayer, other players in the sector you are viewing show up as green pins with their name next to them. Names are shrunk to fit and placed so that they don't cover each other or any pin. This only works once that sector is calibrated. By default (`Config.RequirePager = "both"`), you and the other player must both carry a pager item. The game has no item called "pager" (all GATE staff carry one in the story). Two items detect pagers, and they count as the pager: the Employee Locator trinket (item row `trinket_friendfinder`, a signal beacon) and the Employee Locator Watch (`watch_employeelocator`). The item can be in your equipment, hotbar or inventory. Use `"self"` to only require your own, or `"off"` to always show players. You can change the item list in `Config.PagerItems`. `Ctrl+F9` logs each player's sector and pager status.

**Nameplates.** While the map is closed, each other player's name floats above their head in the 3D view. Names are shown at any distance: fully visible up to 25 m, then dimming to 60% opacity at 80 m and staying there. They disappear when the player is behind you, and are dimmed when a wall is in between. Set `Config.NameplateOcclusion = true` to hide them behind walls instead. Names are drawn by the engine, attached to the player, so they follow movement without lag. They are bold with a dark outline. If the engine-drawn tags cannot be created, the mod logs it and places the names itself about 30 times per second; `Config.NameplateMode = "overlay"` forces that. In that mode, names of players standing together stack instead of overlapping. They need no pager item: everyone you look at gets one. Set `Config.NameplatesIgnorePager = false` to apply the map's pager rule to them too. `F7` turns them on and off; `Config.ShowNameplates = false` starts with them off. Distances, size, colour, outline (`Config.NameplateOutline`) and the wall test (`Config.NameplateOcclusion`) can be changed in `config.lua`.

Keys, size, opacity and colours can be changed in `mod/AbioticMap/Scripts/config.lua`. Run `--mod-only` afterwards. If `M` clashes with a game binding, change `Config.Keys.Toggle`.

## Calibration (optional fine-tune)

Each paper map is a top-down picture with its own scale, rotation and offset, so the mod needs a world→map transform for each sector. `calibration_defaults.lua` ships one for every map except The Residences. They were fitted offline by registering each sector's floor geometry against the drawn floor plan (see `docs/NOTES.md`, "Automatic calibration"). They are usually within a few metres, roughly 3–10 map pixels.

To correct a map in game, record your own points. **One point** keeps the automatic rotation and scale and only moves the map so that the point is exact, which is usually enough. **Two or more points** replace the automatic fit with a least-squares similarity (scale + rotation + translation) through your points. More points, spread far apart, give a better fit.

1. Stand on a spot you can recognise on the paper map, such as a room corner, a door or a stair landing.
2. Press `M`, then `F8`. Move the yellow cursor onto that spot on the map and press `Enter`.
3. Optionally walk to a second spot far from the first and repeat. With 2 or more points your own fit replaces the automatic one; add 3–5 to improve it. The status line shows the error (RMS, in pixels). `Del` removes your points and goes back to the automatic fit.
4. Points are saved immediately to
   `…/Win64/ue4ss/Mods/AbioticMap/calibration_user.lua`.

Please send that file back so the points can go into `calibration_defaults.lua` for everyone.
A point is recorded only when the map on screen is the sector the mod detects you in. This guards against browsing to another map and recording on it by mistake.

## How it works (and why this design)

- **Drawing: runtime UMG from Lua.** The overlay is a normal UE widget. The mod creates a tiny existing game widget blueprint (`W_TraderItem_Entry_Blank`), replaces its root with a `CanvasPanel` built at runtime (background, map `Image`, teardrop markers made of disc and square `Image`s, `TextBlock`s). It styles the widget and then adds it to the viewport.
  - Rejected: UE4SS's ImGui GUI, because it opens a separate debug window rather than drawing over the game.
  - Rejected: a C++ UE4SS mod, because it needs an MSVC toolchain this machine doesn't have.
  - Rejected: a custom-cooked widget pak, because it needs the UE editor.

  Runtime UMG needs only Lua and the game's own assets.
- **Map data:** `DT_MapPamphlets` (row struct `FJournalMap`) links each sector to its texture (`/Game/Models/Environment/Facility/…`, 1024×512). `Map_Containment` reuses the Office 1 texture in the game data, so containment levels use the Labs map instead.
- **Fog:** the replicated `Abiotic_CharacterProgressionComponent_C.CurrentMaps` holds the row names of maps you've picked up. Because it is replicated, it is also correct on multiplayer clients.
- **Sector detection:** the mod looks at the floor component under the player, falling back to a short downward line trace. The streaming sub-level it belongs to (`/Game/Maps/Facility_Office2…`) is mapped by prefix (`Config.LevelToMap`). Floor that belongs to the persistent `Facility` level keeps the last sector.
- **Marker:** the player's location goes through the calibrated transform, and the pin is rotated by control yaw + map rotation. When you are outside the picture, the arrow is clamped to the edge and drawn faded.

Research notes, class names and asset paths are in [docs/NOTES.md](docs/NOTES.md).

## Development

```bash
tests/run.sh          # Lua unit tests + mocked-UE4SS tests + syntax checks (needs lua5.4)
tools/extract_maps.sh /path/to/retoc   # optional: extract DT + map textures to tools/out/ (gitignored)
```

Rebuilding the facility map needs the level mesh dumps (mesh, location and axes per level) in the scratch format `render_world_map.py` reads. Run `python3 tools/render_world_map.py --help` for the inputs; `--uu 20` is the shipped resolution (20 cm per pixel).

The tram overlay (`Scripts/tramlines.lua`) comes from the persistent level and the game's usmap mappings: `python3 tools/tram_lines.py Mappings.usmap Facility.umap --lua mod/AbioticMap/Scripts/tramlines.lua`. Without `--lua`, it prints the raw sampled points as TSV.

The button markers (`Scripts/buttons.lua`) come from the streamed levels: `python3 tools/map_buttons.py Mappings.usmap <Maps folder> levels.tsv --bp <Content/Blueprints folder> --lua mod/AbioticMap/Scripts/buttons.lua`. It finds `Button_WeatherEnd_C`, `VehicleRecallStation_C`, `CartRecallButton_C` and `Button_Keypad_C`, and moves them by each level's transform. It names the weather event from the level's `DT_WeatherEvents` row. For keypads it needs `--bp`, the extracted `Meta/AbioticActor`, `Environment/Switches/Button_Generic` and `Button_Keypad` blueprints: their property lists (`tools/bp_schema.py`) decode the keypad's `KeypadSecurityLevel`.

## What still needs testing in game

See the checklist in [docs/NOTES.md](docs/NOTES.md#in-game-test-checklist).

## Credits

AbioticMap runs on [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) (RE-UE4SS), the Unreal Engine scripting system by the UE4SS team. It provides the Lua runtime, the Unreal object access and the key bindings that this mod is built on. Thank you!

UE4SS is released under the MIT License, Copyright (c) 2022 Narknon. It is not part of this repository. The install script downloads the official release, and the full release zip includes UE4SS with its `LICENSE` file (`Win64/ue4ss/LICENSE`).
