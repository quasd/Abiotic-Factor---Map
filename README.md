# Abiotic Factor map mod (AbioticMap)

An in-game 2D map for Abiotic Factor, built as a UE4SS Lua mod, for Windows and Linux (Proton). Install steps are [below](#install).

Fan-made; not affiliated with or endorsed by Deep Field Games or Playstack. Abiotic Factor is their game.

![The facility map in game: explored areas coloured by sector, tram lines, keypad markers with the Keypad Hacker tier, your bed at the top edge, the legend bottom-left and the key list top-right](docs/images/facility-map.png)

- **M** shows or hides the map. It opens on the **facility map**: one seamless, north-up plan of the whole facility drawn from the game's level geometry. It is centred on you, and you can zoom and pan it. A red pin marks your position, and its tip points the way you're facing.
- **What it reveals:** an area shows once you have walked through it, or once you have picked up that sector's paper map. The mod reads the game's own replicated map collection (`CurrentMaps` on your character's progression component), so it works in single player and as a multiplayer client.
- **Also drawn:** your bed, the bag you dropped when you died (until you pick it up), story NPCs and vendors you have talked to, your waypoints (also shown in the 3D view), tram lines and stations, weather stop buttons, vehicle and cart recall stations, and keypads with the Keypad Hacker tier that opens them (grey once opened). A legend explains the colours and a box lists every key.
- **Your position** shows only while you carry an Employee Locator (configurable).
- **Other players** are shown on the map and as nameplates.
- **Images:** the facility map layers are rendered from the game's level geometry. The markers use the game's own icons. The mod ships no third-party images and does not show the game's paper map pictures.

## Install

Download the zips from the [Releases](../../releases) page. Full steps, updating, uninstalling and troubleshooting: [INSTALL.md](INSTALL.md).

The zips are not files in this repository. They are built by `tools/make_release.sh` (see [Release zips](#release-zips)) and shared as GitHub releases. If there is no release yet, or you want the latest commit, build them on a Linux machine and copy the full zip to the Windows PC.

**Windows:**

1. Quit the game.
2. In Steam, right-click **Abiotic Factor** → **Manage → Browse local files**, and open `AbioticFactor\Binaries\Win64` (the folder with `AbioticFactor-Win64-Shipping.exe`).
3. Unzip `AbioticMap-…-full.zip` and copy everything inside its `Win64` folder (`dwmapi.dll` and the `ue4ss` folder) into that folder.
4. Start the game, load a save and press **M**.

Already using UE4SS? Copy `mod/AbioticMap` from the small zip into `Win64\ue4ss\Mods\` and set `HookLoadMap = 0` in `Win64\ue4ss\UE4SS-settings.ini`.

**Linux (Proton):** run `./install.sh` from the small zip or a clone of this repo, then set the launch option `WINEDLLOVERRIDES="dwmapi=n,b" %command%`. Details below and in [INSTALL.md](INSTALL.md).

## Status

Played in game on Linux (Steam with Proton). Proton runs the game's Windows build with the Windows UE4SS, so the mod runs the same code on Windows; only the install steps differ, and those have not been tried on Windows yet. If something does not work there, please open an issue with `UE4SS.log` (press `Ctrl+F9` in game first).

Unit-tested but not yet tried in game: NPC and vendor markers, connecting areas, hiding opened keypads, the Employee Locator rule, waypoints in the 3D view, the dropped-bag marker and per-frame mouse panning. Seen working in game: mouse-wheel zoom and mouse panning hooks, button and keypad markers, the marker icons, the legend, the key help box and closing with Esc.

## Linux install script in detail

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
5. Copies `mod/AbioticMap` to `ue4ss/Mods/AbioticMap`. Your `waypoints.lua`, `visited.lua`, `bed.lua`, `keypads.lua`, `deathbags.lua` and `npcs.lua` there are never overwritten.
6. Writes `ue4ss/abiotic-map-install-manifest.txt`, which uninstall uses.

The installer refuses to run while the game is running. It also stops if a `dwmapi.dll` or `ue4ss/` exists that it didn't install. With `--force` it installs anyway: it first backs up every file it would overwrite as `*.abiotic-map-backup`, and uninstall restores those files.

**Steam launch option (manual step).** The script never changes Steam settings. Open Steam → Abiotic Factor → Properties → Launch Options and set:

```
WINEDLLOVERRIDES="dwmapi=n,b" %command%
```

If you already have launch options, put `WINEDLLOVERRIDES="dwmapi=n,b"` at the front.

**Updating only the mod** after a `git pull`: `./install.sh --mod-only`

## Release zips

`tools/make_release.sh` builds two zips for players in `dist/` (ignored by git, so they never end up in the repository). It publishes nothing; where to share them is up to you. See [INSTALL.md](INSTALL.md) for what each zip holds.

It also needs `git` and `zip`: `sudo pacman -S --needed git zip` (Arch), `sudo apt install git zip` (Debian), or `sudo dnf install git zip` (Fedora).

The script runs on Linux. It is a bash script that runs `install.sh` and needs `git`, `curl`, `unzip`, `sha256sum` and `zip`, so it does not run in Windows cmd or PowerShell. Git Bash lacks `zip`. WSL should work like Linux but has not been tried. Windows players don't need to build anything: the full zip holds the Windows build of UE4SS whichever system made it, so build it on Linux and copy it over.

- `AbioticMap-<date>-<commit>.zip` holds the mod, `install.sh` and `INSTALL.md`.
- `AbioticMap-<date>-<commit>-full.zip` adds `Win64/`: UE4SS v3.0.1-553-gc68f4f7, set up by running `install.sh` against an empty folder, with the mod inside. UE4SS is MIT licensed; its `LICENSE` is included.
- Only files tracked by git go in. The script refuses to run with uncommitted changes unless you pass `--allow-dirty`.

## Uninstall

```bash
./install.sh --uninstall --dry-run   # show what would be removed
./install.sh --uninstall
```

Your `calibration_user.lua`, `waypoints.lua`, `visited.lua`, `bed.lua`, `keypads.lua`, `deathbags.lua` and `npcs.lua`, if any, are saved first to `calibration/` in this repo. If the script installed UE4SS, it removes `dwmapi.dll` and `ue4ss/` completely. If UE4SS was already there (`--force`), it removes only `Mods/AbioticMap`, restores the backed-up files, and leaves any UE4SS files that the zip added. Finally, take `WINEDLLOVERRIDES="dwmapi=n,b"` out of the launch options.

## Keys

| Key | When | Action |
|---|---|---|
| `M` | any time | show / hide the map |
| `Esc` | map open | close the map |
| `Page Up` / `Page Down`, mouse wheel | facility map | zoom in / out |
| arrows (Shift = small, Ctrl = large steps) | facility map | pan |
| moving the mouse | facility map | pan |
| `Home` | facility map | centre on yourself again (opening the map does this too; `Config.WorldMapRecentreOnOpen = false` keeps your pan) |
| `L` | facility map | show / hide the colour legend |
| `P` | facility map | add a waypoint at the view centre (where you are, unless you panned) |
| `Del` | facility map | remove the waypoint (or dropped-bag marker) nearest the view centre |
| `Ctrl+Del` | facility map | remove all waypoints |
| `F7` | any time | other players' nameplates on / off |
| `Ctrl+F9` | any time | write diagnostics to `ue4ss/UE4SS.log` |

The mouse wheel normally switches your hotbar slot. While the map is open, the mod puts your slot back after each scroll. The item may flicker for a moment. With the map closed, the wheel works as usual. `Config.MouseWheelZoom = false` leaves the wheel to the game.

Moving the mouse while the map is open pans it, the same way as looking around, and the camera stays still. The mod hooks the player's look events (`InpAxisEvt_Turn` / `InpAxisEvt_LookUp`, found by name at runtime) to add up the movement, and calls `SetIgnoreLookInput` on your controller while the map is open, giving look input back when it closes. Each frame's movement shifts the drawn map at once (one inner canvas, moved with a render translation), and the full redraw every `Config.UpdateIntervalMs` then places everything at the new position, so panning follows the frame rate. `Config.MousePanSpeed` sets how far the map moves, `Config.MousePanInvertY = true` flips up and down, and `Config.MousePan = false` turns it off. The log says `mouse pan: hooked the look events` when it works.

## Facility map

The facility map is one seamless plan of the facility, built offline from the level geometry by `tools/render_world_map.py`. Floors are filled with a colour per sector, and walls are drawn light. It ships as one transparent PNG per streamed level (`worldmap/*.png`, about 2.1 MB) plus their placement in `Scripts/worldmap.lua`. The mod loads the PNGs at runtime.

- **What it shows** (`Config.WorldMapReveal`):
  - `"visited"` (default): sectors whose paper map you found, plus every level you have walked through. Visits are saved in `Mods/AbioticMap/visited.lua`; delete that file to reset.
  - `"found"`: found maps only.
  - `"all"`: everything.
- **Connecting areas** (tunnels, tram stations, halls between sectors) belong to the game's persistent level. They are drawn in neutral grey and split into 45 parts. A part shows once you have stood in it, or when an area it touches is shown.
- **Stacked floors:** the level you are in is drawn on top. Levels at your height are nearly opaque. Others are faint. Levels directly above or below yours (such as the office floors) are hidden.
- **Tram:** tram tracks are drawn as amber lines and stations as a white train icon, wherever they run near a revealed area. Tunnels between areas belong to the nearest one. `Config.WorldMapTram = false` hides them.
- **Buttons:** useful buttons show in revealed areas with the game's own icons, tinted:
  - blue: the two weather stop buttons (a radiation symbol and a fog icon). "Ends Radiation leak" is in MF West (crane room); "Ends Fog" is in Office 3. Their names are always shown.
  - green, a car: the 10 vehicle recall stations and the cart recall button ("Vehicle recall", "Cart recall").
  - orange, a keypad: keypads (84, one marker per door). The name gives the clearance class and the item that opens it without the code: "Class 3 (Hacker T3)". Class 1 opens with the plain Keypad Hacker; Class 6 needs the Gatekey. `Config.WorldMapKeypads = false` hides keypads.
  - keypads you have already opened are left off the map. The mod reads each keypad's `Activated` flag in the loaded areas when you open the map and every 10 s while it is open, and remembers opened ones per world in `Mods/AbioticMap/keypads.lua`, so they stay hidden from anywhere. A keypad you opened before installing this version disappears once you have had the map open near it. `Config.WorldMapOpenedKeypads = true` shows them instead, grey with an open padlock and no name.
  - Zoomed out, recall and keypad names are short: "Vehicle", "Cart", or just the item a keypad needs ("Hacker T3", "Gatekey"). Zoomed in (`Config.WorldMapButtonLabelSpan`), they are shown in full. A name goes on the right of its marker, or the left if that side is taken; where names would overlap (each other, a sector name or a box), some are left out until you zoom in. Sector, button, waypoint and bed names get smaller as you zoom out, down to 7 pt.
  - The icons are listed in `Config.MapIcons`. An icon the game can't load (or an entry set to `false`) falls back to a plain square (a diamond for stations).
  - `Config.WorldMapButtons = false` hides the other buttons. Tram call buttons are not marked; they are at the tram stations.
- **Employee Locator:** the map shows where you are only while you carry an Employee Locator (the trinket or the watch, anywhere in your equipment, hotbar or backpack). Without one there is no marker and no distances to waypoints or your bed; the map stays where you last had a locator (or in the middle of the facility) and you can still pan, zoom and add waypoints at the cross. Areas you walk through are still remembered. `Config.MapNeedsLocator = false` always shows your position.
- **Key help:** while the map is open, a box in its top-right corner lists every map key and what it does, so you don't have to remember them. `Config.WorldMapKeyHelp = false` hides it; the main keys then go in the footer.
- **Legend:** a box in the map's bottom-left corner says what each colour and symbol means, with the same icons as the map: you, other players, your bed, your dropped bag, waypoints, tram track and stations, the radiation leak and fog buttons, recall buttons, keypads, and faded floors. `L` hides or shows it; `Config.WorldMapLegend = false` starts with it hidden. Rows for markers you have turned off are left out.
- **Waypoints:** press `P` to mark a spot. It goes where you stand. To place it elsewhere, pan with the arrows first; a small pink cross shows the view centre while you are panned.
  - Each waypoint is a pink diamond with its number and its distance from you, such as "2  140 m". Waypoints outside the view stay at the map edge in their direction, dimmed.
  - In the 3D view, each waypoint's number and distance float over its spot in pink, drawn on top of walls so you can find it from anywhere, such as "2  140 m  up". "up" or "down" is added when it is more than 3 m above or below you. A waypoint placed on a panned map has no height, so its marker floats at your height. Without an Employee Locator only the number is shown.
  - `Config.WaypointsIn3D = false` turns the 3D markers off. `Config.WaypointMarkerScale` sets their size. They are drawn by the engine; if that fails (see the log), or with `Config.WaypointMarkerMode = "overlay"`, the mod places them itself about 30 times per second.
  - `Del` removes the waypoint nearest the view centre; `Ctrl+Del` removes all of them.
  - They are saved in `Mods/AbioticMap/waypoints.lua` and shared by all your saves. They are not shared with other players.
  - Up to 50 waypoints. The keys are `Config.Keys.Waypoint` and `Config.Keys.RemoveWaypoint`.
- **Bed:** your bed is shown with the game's bed icon and its distance, such as "Bed  140 m". Like waypoints, it stays at the map edge, dimmed, when it is outside the view.
  - The mod reads it from your character, or finds a bed with your name on it. Beds in areas that are not loaded can't be seen, so the last seen spot is saved in `Mods/AbioticMap/bed.lua`, one entry per world.
  - When you host or play alone, the entry is the world save's name. As a client the host's save name isn't visible, so all servers share one entry; it is corrected the next time you are near your bed.
  - A bed that is gone is forgotten when you come within 30 m of its spot and the mod sees other beds there but not yours.
  - `Config.WorldMapBed = false` hides it.
- **NPCs and vendors:** story characters you have talked to are shown with the game's waving-scientist icon and their name (such as "Abe" or "Dr. Thule"), and vendors with a briefcase.
  - An NPC counts as met when the game's `NarrativeState` says contact was made, or when you have stood within 4 m of them. On a server your client may not be able to read that state, which is why standing next to an NPC also counts.
  - Names come from the game's conversation table (`Scripts/npcnames.lua`, made by `tools/npc_names.py`).
  - Seen NPCs are kept in `Mods/AbioticMap/npcs.lua`, per world, so they show while their area isn't loaded. One is forgotten when you come within 25 m of its spot and it isn't there (it moved on in the story), or when it dies.
  - `Config.WorldMapNPCs = "all"` also shows NPCs you haven't met yet (faint); `false` hides them.
- **Dropped bag:** when you die, the bag you leave behind is shown as a red skull (the game's `icon_sadskull`) with its distance, such as "Bag  85 m", until you pick it up. Like the bed, it stays at the map edge, dimmed, when it is outside the view.
  - The spot comes from your character's `CurrentDeathLocation`. Loaded bags (`Abiotic_PlayerCorpse_C`) with your name that are not emptied are added too, in case that spot can't be read (for example as a client).
  - Bags are kept in `Mods/AbioticMap/deathbags.lua`, per world, like the bed. `last` there is the last death spot already noted, so a bag you picked up isn't added again.
  - A marker goes once you come within 15 m of it (at least 15 s after dying) and no unemptied bag lies within 5 m of its spot. `Del` on the map removes the dropped-bag marker nearest the view centre if no waypoint is nearer; `Ctrl+Del` leaves bags alone.
  - The first time the mod sees a world, an older death spot is not marked unless your bag is seen there, since that bag may be long gone.
  - `Config.WorldMapDeathBag = false` hides them. `Ctrl+F9` logs the death spot and any loaded bags.
- **Names:** sectors whose map you found are labelled. The footer counts mapped areas and found maps, and shows the current zoom.
- `Config.WorldMap = false` turns the facility map off.

Earlier versions also showed the game's own paper map of each sector (the `O` key), with an in-game calibration (`F8`). That view is gone. A leftover `calibration_user.lua` in the mod folder is no longer used and can be deleted.

## Other players

In multiplayer, other players in view on the facility map show up as green pins with their name next to them. Names are shrunk to fit and placed so that they don't cover each other or any pin. By default (`Config.RequirePager = "both"`), you and the other player must both carry a pager item. The game has no item called "pager" (all GATE staff carry one in the story). Two items detect pagers, and they count as the pager: the Employee Locator trinket (item row `trinket_friendfinder`, a signal beacon) and the Employee Locator Watch (`watch_employeelocator`). The item can be in your equipment, hotbar or inventory. Use `"self"` to only require your own, or `"off"` to always show players. You can change the item list in `Config.PagerItems`. `Ctrl+F9` logs each player's pager status.

**Nameplates.** While the map is closed, each other player's name floats above their head in the 3D view. Names are shown at any distance: fully visible up to 25 m, then dimming to 60% opacity at 80 m and staying there. They disappear when the player is behind you, and are dimmed when a wall is in between. Set `Config.NameplateOcclusion = true` to hide them behind walls instead. Names are drawn by the engine, attached to the player, so they follow movement without lag. They are bold with a dark outline. If the engine-drawn tags cannot be created, the mod logs it and places the names itself about 30 times per second; `Config.NameplateMode = "overlay"` forces that. In that mode, names of players standing together stack instead of overlapping. They need no pager item: everyone you look at gets one. Set `Config.NameplatesIgnorePager = false` to apply the map's pager rule to them too. `F7` turns them on and off; `Config.ShowNameplates = false` starts with them off. Distances, size, colour, outline (`Config.NameplateOutline`) and the wall test (`Config.NameplateOcclusion`) can be changed in `config.lua`.

Keys, size, opacity and colours can be changed in `mod/AbioticMap/Scripts/config.lua`. Run `--mod-only` afterwards. If `M` clashes with a game binding, change `Config.Keys.Toggle`.

## How it works (and why this design)

- **Drawing: runtime UMG from Lua.** The overlay is a normal UE widget. The mod creates a tiny existing game widget blueprint (`W_TraderItem_Entry_Blank`), replaces its root with a `CanvasPanel` built at runtime (background, a clipping canvas with one `Image` per map layer, teardrop markers made of disc and square `Image`s, `TextBlock`s). It styles the widget and then adds it to the viewport.
  - Rejected: UE4SS's ImGui GUI, because it opens a separate debug window rather than drawing over the game.
  - Rejected: a C++ UE4SS mod, because it needs an MSVC toolchain this machine doesn't have.
  - Rejected: a custom-cooked widget pak, because it needs the UE editor.

  Runtime UMG needs only Lua and the game's own assets.
- **Map data:** `DT_MapPamphlets` (row struct `FJournalMap`) lists the sectors' paper maps; their row names and sector names are in `config.lua`. Picking one up reveals its sector. Containment levels count as the Labs sector.
- **Fog:** the replicated `Abiotic_CharacterProgressionComponent_C.CurrentMaps` holds the row names of maps you've picked up. Because it is replicated, it is also correct on multiplayer clients.
- **Area detection:** the mod looks at the floor component under the player, falling back to a short downward line trace. The streaming sub-level it belongs to (`/Game/Maps/Facility_Office2…`) is the area you are in; `Config.LevelToMap` maps it to its sector by prefix. In the persistent `Facility` level, your position picks the part.
- **Marker:** world X, Y map straight onto the facility map (u = -Y, v = X, no calibration needed), and the pin is rotated by control yaw. When you pan away, the pin is clamped to the edge and drawn faded.

Research notes, class names and asset paths are in [docs/NOTES.md](docs/NOTES.md).

## Development

```bash
tests/run.sh          # Lua unit tests + mocked-UE4SS tests + syntax checks (needs lua5.4)
```

Rebuilding the facility map needs the level mesh dumps (mesh, location and axes per level) in the scratch format `render_world_map.py` reads. Run `python3 tools/render_world_map.py --help` for the inputs; `--uu 20` is the shipped resolution (20 cm per pixel).

The tram overlay (`Scripts/tramlines.lua`) comes from the persistent level and the game's usmap mappings: `python3 tools/tram_lines.py Mappings.usmap Facility.umap --lua mod/AbioticMap/Scripts/tramlines.lua`. Without `--lua`, it prints the raw sampled points as TSV.

The button markers (`Scripts/buttons.lua`) come from the streamed levels: `python3 tools/map_buttons.py Mappings.usmap <Maps folder> levels.tsv --bp <Content/Blueprints folder> --lua mod/AbioticMap/Scripts/buttons.lua`. It finds `Button_WeatherEnd_C`, `VehicleRecallStation_C`, `CartRecallButton_C` and `Button_Keypad_C`, and moves them by each level's transform. It names the weather event from the level's `DT_WeatherEvents` row. For keypads it needs `--bp`, the extracted `Meta/AbioticActor`, `Environment/Switches/Button_Generic` and `Button_Keypad` blueprints: their property lists (`tools/bp_schema.py`) decode the keypad's `KeypadSecurityLevel`.

## What still needs testing in game

See the checklist in [docs/NOTES.md](docs/NOTES.md#in-game-test-checklist).

## Licence

AbioticMap is released under the [MIT License](LICENSE). UE4SS has its own licence (see Credits).

Fan-made; not affiliated with or endorsed by Deep Field Games or Playstack. Abiotic Factor is their game.

## Credits

AbioticMap runs on [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) (RE-UE4SS), the Unreal Engine scripting system by the UE4SS team. It provides the Lua runtime, the Unreal object access and the key bindings that this mod is built on. Thank you!

UE4SS is released under the MIT License, Copyright (c) 2022 Narknon. It is not part of this repository. The install script downloads the official release, and the full release zip includes UE4SS with its `LICENSE` file (`Win64/ue4ss/LICENSE`).
