# Research notes

## Game build

- Abiotic Factor, Steam AppID 427410. Unreal Engine 5.4.4 (`++DF+ABF-CL-1060000`), runs under GE-Proton.
- Paks are IoStore (`Content/Paks/pakchunk0-Windows.utoc/.ucas`), unencrypted. Assets were extracted with
  [retoc](https://github.com/trumank/retoc) v0.1.5:
  `retoc to-legacy --no-shaders --no-script-objects --version UE5_4 -f <filter> <Paks> out/`.
- UE4SS: `UE4SS_v3.0.1-553-gc68f4f7.zip` from the RE-UE4SS "experimental" release,
  sha256 `2475bd3537f61115607ec2f105da5018f2f783f5b09ab75357c38201974b495f`. It loads through the
  `dwmapi.dll` proxy, so Proton needs `WINEDLLOVERRIDES="dwmapi=n,b"`.

## Map data

`/Game/Blueprints/DataTables/Environment/DT_MapPamphlets`, row struct `FJournalMap`:
`Sector` (byte enum), `AssociatedLevel` (DT_Levels row handle), `MapImage` (soft `Texture2D`), `StrippedFromBuild`.

| Row | Texture (`/Game/Models/Environment/Facility/`) | Notes |
|---|---|---|
| Map_Office1 | T_Office1_Map | |
| Map_Office2 | T_Office2_Map | |
| Map_Office3 | T_Office3_Map | |
| Map_MF | Map_MF | Manufacturing |
| Map_Pens | Map_Pens | |
| Map_Lab | Map_Labs | |
| Map_Containment | T_Office1_Map | placeholder in game data, so the mod skips it |
| Map_Dam | Map_Dam | |
| Map_Security | Map_Security | |
| Map_Reactors | Map_Reactor | |
| Map_Residence | Map_ResidenceTerribleMap | |

All textures are 1024×512 top-down renders. North points a different way on different maps, and there's no world-bounds metadata, so the mod needs a per-map calibration. The transform is a similarity `w = a·z + b` over complex numbers. There is no mirror term: UE is left-handed (X forward, Y right), and texture V points down, so a top-down view keeps its handedness.

Collected maps: `/Game/Blueprints/Characters/Abiotic_CharacterProgressionComponent_C`, property `CurrentMaps`. It is replicated: `OnRep_CurrentMaps` exists, and pickups go through `Server_AddMapToJournal`. The elements are row names, most likely `TArray<FName>`. The mod accepts FName, FString or a struct with `RowName`. **Verify this in game with Ctrl+F9.**

Levels: `DT_Levels` and `/Game/Maps/`. There is a persistent `Facility` level plus streamed sub-levels (`Facility_Office1..4`, `Facility_MF*`, `Facility_Labs*`, `Facility_Dam*`, `Facility_Plant`, `Facility_Residence`, `Facility_Security`, `Facility_Reservoir`, `Facility_Containment`, `Facility_Pens`, …). `DarkFusion`/`DF_*` and other worlds have no paper map, so the overlay shows "Unknown area" there.

Textures used for UI: `/Game/Textures/GUI/Icons/icon_arrow_left` (the marker; it points left, so the mod rotates it by −180°).

## Overlay technique

- `UUserWidget` can't be built directly, because the native class is abstract for `CreateWidget`. Instead the mod creates `/Game/Blueprints/Widgets/Trading/W_TraderItem_Entry_Blank.W_TraderItem_Entry_Blank_C` (an `AbioticWidget` whose root is a `Spacer`) with `WidgetBlueprintLibrary:Create`.
- It then sets `WidgetTree.RootWidget` to a `CanvasPanel` built with `StaticConstructObject`, adds `Image`/`TextBlock` children, and calls `AddToViewport(60)`. All widgets are `HitTestInvisible`, so mouse and keyboard input still reach the game.
- Updates run every ~33 ms from `LoopAsync` and are queued onto the game thread with `ExecuteInGameThread`.
- Layout: the mod reads the viewport with `WidgetLayoutLibrary:GetViewportSize` / `GetViewportScale` and divides pixels by the DPI scale to get Slate units. It fits a PDA-style panel (header, 2:1 map, two-line footer) inside a safe margin (`Config.SafeMargin`, 4% of the shorter side) and re-applies sizes and font sizes when the viewport changes; the widgets are not rebuilt. Text boxes are as wide as the map, wrap, and clip to their bounds, so text can't leave the panel.
- Footer and text: UMG font sizes are points (1 pt = 4/3 Slate units), so box heights use size x 4/3 x 1.3 per line. The footer has padding above, below and at the sides of its two lines. If a line would be too wide for the footer, the status font shrinks until it fits. The bottom `Config.HotbarReserve` (13%) of the screen is kept free so the panel never covers the hotbar.
- Style: colours come from the GatePal journal PDA (`/Game/Textures/GUI/Journal/journal_pda_bg`: charcoal bezel, green screen, pale grey-blue text). Text uses the game's UI font `/Game/Blueprints/Widgets/Fonts/texgyreadventor_Font` (faces `Default` / `Bold`). If the font can't be loaded, the default font is kept and only its size changes.
- Untested in game: whether UE4SS accepts the `SetFont` struct with `TypefaceFontName`. Every styling call is wrapped in `pcall`, so a failure leaves default styling instead of breaking the overlay.

## Other players

- Other characters come from `FindAllOf("Abiotic_PlayerCharacter_C")`, minus the local pawn, polled every 15 refreshes. Each one's sector uses the same floor/level detection as the local player. Position comes from `K2_GetActorLocation`, heading from `K2_GetActorRotation().Yaw`, and name from `PlayerState:GetPlayerName()`. A player is drawn only in the sector being shown, with the same calibration.
- Pager check: the mod reads `CharacterEquipSlotInventory`, `CharacterHotbarInventory` and `CharacterInventory` (`Abiotic_InventoryComponent_C.CurrentInventory`, slot field `ItemDataTable.RowName`) and compares row names case-insensitively with `Config.PagerItems`.
- Not tested in game: whether a client can read other players' inventories. If they are not replicated, `"both"` hides everyone; the `Ctrl+F9` log shows `inv readable=false` in that case, and `"self"` is the fallback.

## Overview

- Each calibrated sector's texture rectangle is mapped back to the world with `Calib.TexToWorld`, the inverse of the similarity. World points are rotated into the orientation of the first calibrated map in `Config.Maps` order, so that map's image is drawn unrotated. The bounding box of all sectors is then fitted, with proportions kept, into the same screen area as the single map. Every other sector image is rotated by `ref.angle - t.angle` and scaled by its own world size.
- Player headings use `yaw + ref.angle`. Positions outside the area are clamped and dimmed (local player) or hidden (other players).

## Risks / unknowns (no in-game run yet)

1. The `WidgetBlueprintLibrary:Create` + root swap approach renders. If it doesn't, the log shows `overlay build error` or `overlay not built`.
2. `LoadAsset` resolves the soft texture paths (the mod tries the object path, then the package path).
3. The element type of `CurrentMaps`.
4. `CharacterMovement.CurrentFloor.HitResult.Component` is readable from Lua. If not, the fallback line trace is used.
5. Whether `M` clashes with a game binding.
6. Whether the sector names match the real streaming levels at every location, for example stairwells or elevators owned by the persistent level.

## In-game test checklist

Do these after `./install.sh` and setting the launch option:

1. Start the game. `…/Win64/ue4ss/UE4SS.log` exists and contains `[AbioticMap] loaded: …`.
2. Load a world and press `Ctrl+F9`. The log shows the pawn, location, floor/level, detected row, progression component and the `CurrentMaps` contents. **Send this log section back.**
3. Press `M`. The log shows `overlay created`, and the overlay shows "You have not found the map of this sector yet" (fog) or the sector map, with the title and status text.
4. Pick up a paper map. The overlay reveals that sector within about half a second.
5. Calibrate each sector you can reach (README → Calibration), and check that the arrow follows you and turns with the camera.
6. `Page Up`/`Page Down` cycles only through maps you have found. `Home` returns to the current sector.
7. Join a multiplayer game as a client and repeat steps 3–5.
8. Send back `…/ue4ss/Mods/AbioticMap/calibration_user.lua` and any `[AbioticMap]` errors from the log.

## Crash at the main menu: UE4SS LoadMap hook (fixed)

The first install crashed about 12 s after the main menu appeared, right after "Engine is initialized". The error was `EXCEPTION_ACCESS_VIOLATION reading 0x0`. Stack, symbolized with `UE4SS.pdb` from the matching `zDEV-UE4SS_v3.0.1-553-gc68f4f7.zip` (its UE4SS.dll is byte-identical to the release):

```
VCRUNTIME140  +1cc1d   memcpy
UE4SS         +5a3f4b  RC::Unreal::FURL::FURL(const FURL&)
UE4SS         +90e07d  RC::Unreal::HookedLoadMap(UEngine*, FWorldContext&, FURL, UPendingNetGame*, FString&)  (Hooks.cpp:588)
AbioticFactor-Win64-Shipping ...
```

UE4SS registers its Lua LoadMap pre/post callbacks in `LuaMod::on_program_start` for every install, whether or not any mod uses them. Its detour then copies the `FURL` by value with a layout that doesn't match this engine build, so UE4SS alone crashes the same way. The fix:

- `install.sh` sets `HookLoadMap = 0` in `ue4ss/UE4SS-settings.ini`. `--mod-only` applies it too.
- AbioticMap no longer calls `RegisterLoadMapPostHook`. It notices a new world when the cached local PlayerController becomes invalid, then drops its widget and per-world state.
