# Research notes

## Game build

- Abiotic Factor, Steam AppID 427410. Unreal Engine 5.4.4 (`++DF+ABF-CL-1060000`), runs under GE-Proton.
- Paks are IoStore (`Content/Paks/pakchunk0-Windows.utoc/.ucas`), unencrypted. Assets were extracted with
  [retoc](https://github.com/trumank/retoc) v0.1.5:
  `retoc to-legacy --no-shaders --no-script-objects --version UE5_4 -f <filter> <Paks> out/`.
- UE4SS: `UE4SS_v3.0.1-553-gc68f4f7.zip` from the RE-UE4SS "experimental" release,
  sha256 `2475bd3537f61115607ec2f105da5018f2f783f5b09ab75357c38201974b495f`. It loads through the
  `dwmapi.dll` proxy, so Proton needs `WINEDLLOVERRIDES="dwmapi=n,b"`.
- UE4SS v4.0.0 (2026-11-12, has the 'Out' table fix #1452) was tried on 2026-12-13: the game stopped
  ~8 s after joining a server, no crash dump, log ending on "Asset loaded". Cause: upstream bug #1504,
  a deadlock. A Lua callback on the game thread (script hook or game-thread task) holds
  `m_thread_actions_mutex`; `LoadAsset` of an unloaded asset waits for the async loading thread, which
  waits for that mutex in the StaticConstructObject post-hook. The mod loads icons and widget assets
  from its ReceiveTick hook, so v4.0.0 hangs. Fixed in #1505 (merged 2026-11-23), not released yet.
  Back on 3.0.1; `install.sh` replaces a UE4SS version it installed (removes old files the other
  version does not ship). Move to a release after v4.0.0 that has #1505.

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

The mod no longer shows these textures (the paper-map view and its calibration were removed); the rows only decide which sectors count as found.

Collected maps: `/Game/Blueprints/Characters/Abiotic_CharacterProgressionComponent_C`, property `CurrentMaps`. It is replicated: `OnRep_CurrentMaps` exists, and pickups go through `Server_AddMapToJournal`. The elements are row names, most likely `TArray<FName>`. The mod accepts FName, FString or a struct with `RowName`. **Verify this in game with Ctrl+F9.**

Levels: `DT_Levels` and `/Game/Maps/`. There is a persistent `Facility` level plus streamed sub-levels (`Facility_Office1..4`, `Facility_MF*`, `Facility_Labs*`, `Facility_Dam*`, `Facility_Plant`, `Facility_Residence`, `Facility_Security`, `Facility_Reservoir`, `Facility_Containment`, `Facility_Pens`, …). `DarkFusion`/`DF_*` and other worlds are not on the facility map.

Textures used for UI: `/Game/Textures/GUI/Icons/icon_objective_circle` (a 64 px disc, 58 px across). Each position marker is a teardrop built from it: a small `CanvasPanel` holds three layers (dark outline, white ring, colour), and each layer is a disc plus a square turned 45°. The square's side equals the disc radius r, and its centre sits r/√2 above the disc centre, so its sides are tangent to the disc and its top corner is the tip. The tip points up inside the canvas, and the canvas is rotated by heading + 90°. The marker box is 7% of the map height (20 to `Config.MarkerSize` units).

## Overlay technique

- `UUserWidget` can't be built directly, because the native class is abstract for `CreateWidget`. Instead the mod creates `/Game/Blueprints/Widgets/Trading/W_TraderItem_Entry_Blank.W_TraderItem_Entry_Blank_C` (an `AbioticWidget` whose root is a `Spacer`) with `WidgetBlueprintLibrary:Create`.
- It then sets `WidgetTree.RootWidget` to a `CanvasPanel` built with `StaticConstructObject`, adds `Image`/`TextBlock` children, and calls `AddToViewport(60)`. All widgets are `HitTestInvisible`, so mouse and keyboard input still reach the game.
- Updates run every ~33 ms from `LoopAsync` and are queued onto the game thread with `GameThread(fn, key)`. Its queue runs from a hook on `Abiotic_PlayerController_C:ReceiveTick`, once per frame on the game thread.
  - Why not `ExecuteInGameThread`: UE4SS 3.0.1 runs that queue from a ProcessEvent pre-hook, on whatever thread calls ProcessEvent, including engine worker threads (thread-safe animation). Objects created there get the `Async` internal flag, which the garbage collector never frees. A nameplate/marker `WidgetComponent` made that way kept the old world alive. Leaving the server then hit "Fatal world leaks detected ... WidgetComponent ... (async)" (2026-12-12). `ExecuteInGameThread` now only registers the tick hook.
- Layout: the mod reads the viewport with `WidgetLayoutLibrary:GetViewportSize` / `GetViewportScale` and divides pixels by the DPI scale to get Slate units. It fits a PDA-style panel (header, 2:1 map, two-line footer) inside a safe margin (`Config.SafeMargin`, 4% of the shorter side) and re-applies sizes and font sizes when the viewport changes; the widgets are not rebuilt. Text boxes are as wide as the map, wrap, and clip to their bounds, so text can't leave the panel.
- Footer and text: UMG font sizes are points (1 pt = 4/3 Slate units), so box heights use size x 4/3 x 1.3 per line. The footer has padding above, below and at the sides of its two lines. If a line would be too wide for the footer, the status font shrinks until it fits. The bottom `Config.HotbarReserve` (13%) of the screen is kept free so the panel never covers the hotbar.
- Style: colours come from the GatePal journal PDA (`/Game/Textures/GUI/Journal/journal_pda_bg`: charcoal bezel, green screen, pale grey-blue text). Text uses the game's UI font `/Game/Blueprints/Widgets/Fonts/texgyreadventor_Font` (faces `Default` / `Bold`). If the font can't be loaded, the default font is kept and only its size changes.
- In game (Dec 2026), `SetFont` with a Lua table had no visible effect. The footer came out in the default 24 pt Roboto, white and too big, and its second line was clipped. Text styling now tries these ways in order, and reads `Font.Size` back after each one:
  1. a table (`FontObject`, `TypefaceFontName`, `Size`);
  2. a copy of the widget's own `Font` struct with fields changed;
  3. a size-only copy.
  The first way that works is kept for the session, and the log says which one it was (`text: font set via …`). It also logs each failure. If none of them works, the default font is drawn with `SetRenderScale(size/24)`, and the box is enlarged by 24/size so the scaled text still fills it. Colour is tried first as an `FSlateColor` table, then as a copy of `ColorAndOpacity`. The overlay is also styled and laid out before `AddToViewport`, so the Slate widgets are built with the final fonts.

## Other players

- Other characters come from `FindAllOf("Abiotic_PlayerCharacter_C")`, minus the local pawn, polled every 15 refreshes. Position comes from `K2_GetActorLocation`, heading from `K2_GetActorRotation().Yaw`, and name from `PlayerState:GetPlayerName()`. A player is drawn when inside the facility map's view.
- Pager check: the mod reads `CharacterEquipSlotInventory`, `CharacterHotbarInventory` and `CharacterInventory` (`Abiotic_InventoryComponent_C.CurrentInventory`, slot field `ItemDataTable.RowName`) and compares row names case-insensitively with `Config.PagerItems`.
- Not tested in game: whether a client can read other players' inventories. If they are not replicated, `"both"` hides everyone; the `Ctrl+F9` log shows `inv readable=false` in that case, and `"self"` is the fallback.
- Map labels: each name's box is estimated from the font metrics (`labels.lua`), and its font is shrunk to fit 22% of the map width. Labels are then placed greedily: each one tries 14 spots around its arrow (below, above, beside, diagonals, one line further), and the spot with the least overlap with earlier labels, all arrows and the area outside the map wins. Ties go to the earlier spot in that list.
- Nameplates, engine mode (`Config.NameplateMode = "engine"`, the default): each other player gets a `UMG.WidgetComponent` added with `AActor:AddComponentByClass(cls, false, transform, false)`. It is attached to the capsule at head height (Z = half height + 25), with `SetWidgetSpace(1)` (screen), `SetDrawAtDesiredSize(true)`, pivot (0.5, 1) and a host widget whose root is one TextBlock. The engine projects it every frame and hides it behind the camera, so there is no lag. The 30 Hz Lua loop only sets the text, the font size (with 0.8 pt hysteresis) and the opacity (distance fade, walls). The component dies with the pawn, and a dead entry is dropped.
  - Why: this UE4SS build has no per-frame Lua callback (no `LoopInGameThreadAfterFrames`, no engine tick hook; checked with `strings` on UE4SS.dll), so positions set from `LoopAsync` move at about 30 Hz and trail the camera.
  - If creating the first tag fails, the failure is logged once ("engine-drawn tags unusable") and the overlay below is used until `NameplateMode` changes. Overlap stacking is overlay-only.
  - Text: bold, `OutlineSettings.OutlineSize = Config.NameplateOutline` (1) in black, plus the 1 px shadow, and no clipping (clipping cut the shadow off at the box edge). If the font call with an outline fails, outlines are dropped for the session and logged.
- Nameplates, overlay mode (the fallback) use a second host widget (Z order 5, below the map's 60), created only when a nameplate is first visible and collapsed while the map is open. The loop runs at 30 Hz while the map is closed. With no other players it only rescans players every 15 ticks.
  - Head position: actor location plus capsule half height plus 25 cm.
  - Projection: `PlayerController:ProjectWorldLocationToScreen(loc, out, false)`. UE4SS fills the struct out param into the `out` table. If that returns no screen position, the mod falls back to its own projection, using `PlayerCameraManager` location, rotation and FOV with the horizontal FOV kept. Which method is used is logged once. Pixels are divided by the viewport DPI scale to get Slate units.
  - Behind the camera (depth ≤ 1 cm) or more than 10% off-screen: hidden at once.
  - Occlusion: `KismetSystemLibrary:LineTraceSingle` from the camera to the head on the Visibility channel, ignoring the local pawn. It runs per player every 5 ticks, staggered between players. A hit counts as a wall unless it is the target itself (`HitObjectHandle.ReferenceObject`, UE 5.4) or lies within 60 cm of the head. If the trace call fails, the test is switched off and the failure logged.
  - Opacity eases towards the fade, which is capped at `NameplateOccludedOpacity` behind walls (or 0 with `NameplateOcclusion = true`). Fade is 1 up to `NameplateFadeStart` and falls linearly to `NameplateFarOpacity` (0.6) at `NameplateMaxDistance`, then stays there, so names never vanish with distance. Font size shrinks to 65% with distance.
  - Range is still limited by network relevancy: the client only has other players' pawns within the server's net cull distance (UE default for characters is 150 m; the game may set its own). Beyond that there is no pawn to label.
  - Overlaps: names are placed nearest first, each stacking one line higher if the spot above its head is taken.
- Not tested in game: engine-drawn tags (`AddComponentByClass` from Lua, screen-space widget size and DPI), font outlines, the out-param form of `ProjectWorldLocationToScreen`, and whether held items or the other player's attachments make the wall test report false walls. `F7` hides nameplates if they misbehave.

## Bed

- `Abiotic_PlayerCharacter_C.CurrentBed` (a `Deployed_Furniture_Bed_ParentBP_C`) is the bed you respawn at; the save has it as `CurrentBed` in `AbioticCharacterSaveData`. The bed blueprint has `BedOwnerPlayerState`, `BedOwnerID` and `BedOwnerLastPlayerName` (from `tools/bp_schema.py` on the extracted blueprint).
- The mod reads `CurrentBed`. If that is empty, every 5th check it looks through the loaded beds and takes the bed whose `BedOwnerPlayerState` is yours, or, with no owner state, whose `BedOwnerLastPlayerName` is your name.
- A bed is only an actor while its level is loaded (and, for a client, while it is network-relevant). So the last seen spot is saved in `bed.lua`, keyed by world: `world:<GameInstance.ActiveWorldSaveName>` when `pc:HasAuthority()` (host or alone), else `server` (a client can't see the host's save name).
- Forgetting: standing within 30 m (and 6 m in height) of the spot, with at least one bed actor found but none yours. Requiring a seen bed avoids forgetting it when the scan sees nothing at all.
- Icon: the game's `/Game/Textures/GUI/Icons/icon_bed` (64x64 white glyph), tinted; loaded at runtime, not shipped.
- Not tested in game: whether `CurrentBed` is replicated to clients, whether `FindAllOf` with the parent class also returns the bed subclasses (`Deployed_Furniture_Bed_Garden_Lounge` etc.), and `GetGameInstance(pc).ActiveWorldSaveName` as a string.

## Facility map

- **Source:** each `Facility_*` streaming level's static mesh placements (mesh path, location, 3×3 axes) and mesh bounds, with level transforms applied.
  - Floors are flat slabs: thinnest axis < 0.25 × the middle axis, middle axis ≥ 50 cm, thin axis pointing up (> 0.9).
  - The game's hallway floor tiles (`SM_HallwayFloor_*`, 3.4 m wide, 0.9 m thick, often stretched past 40 m) fail that test and the size limit; in the area levels they count as floors when at most 1.2 m thick (2026-12-13: ~22,000 tiles were missing, e.g. Pens hallways showed empty). Not in the persistent level: its hallways would join its parts into one.
  - Walls are upright and thin: up component < 0.2, thickness < 60 cm, height ≥ 200 cm, longest side ≥ 100 cm.
  - `tools/render_world_map.py` rasterises them per level: floor fill tinted per sector, a rim, light walls, and a dark soft halo for contrast. It then closes gaps, fills holes and opens again to remove specks. Each layer's image covers the level's whole floor plus 4 m. Until 2026-12-13 it covered only the 0.5–99.5 percentile of floor points, which cut the outer rooms of 32 layers off along straight lines.
- **Frame:** u = −Y, v = X (world cm). This is a pure rotation, so the map's up is world −X, as on the paper maps. Screen heading = yaw + 90. Layer i covers u0 … u0 + w·uu, v0 … v0 + h·uu.
- **Runtime:**
  - The PNGs load with `Default__KismetRenderingLibrary:ImportFileAsTexture2D(pc, path)`. The path uses backslashes; the function name is present in the shipped exe.
  - The layers sit in a canvas clipped with `SetClipping(1)` (ClipToBounds). Off-screen and unrevealed layers are not textured.
  - Opacity and order come from `worldview.lua` (`Arrange`). Floors stacked over or under the current level are dim (0.25) and drawn below it, so they show only where it has no floor. Until 2026-12-13 they were hidden, which left blank areas, e.g. the parts of Office 2 beside Office 1.
- **Persistent level:** `Facility.umap` itself holds the connecting geometry (tunnels, tram stations, halls). Standing there, the floor's level is `Facility`. Before this change it had no layer, so the pin sat in empty space.
  - The renderer splits its floors into connected parts: a 2 m gap, at least 20 m² of floor. The result is 47 layers `Facility#n` (`Facility_partNN.png`, `part = true`).
  - Rocks (`*Rock*` meshes) are not floor in the persistent level: there they are the cliffs and arches over the tram tunnels, up to 90 m high. Drawn, they made stray slabs and joined unrelated parts (2026-12-13). In the cave levels they stay: they are most of the floor there (76% in MF Maggot).
  - Office wall panels (`SM_Wall_Office_*`) laid flat and scaled to 40–120 m are the floor of some big halls, e.g. south of the Pens. They pass the size limit as floors only, and only if more walls stand on them than hang under them: most such panels are ceilings (all in Botanical, Labs, Parking, Residence). In the persistent level they do not join parts: each goes to the part it overlaps most, or forms its own (2026-12-13).
  - A floor's outline is the box face across its thin axis, a wall's the face across its upright axis. Until 2026-12-13 it was always the local −Z face, so meshes placed on their side (about 4,600 floors, mostly wall panels laid flat and rocks, and 11,000 walls) were drawn as slivers or stubs, e.g. a 0.65 m strip in MF Mines where a 10 × 13 m rock lies.
  - Part numbers are stable: a re-render reads the existing `worldmap.lua`, and each part keeps the number of the old part whose box it overlaps most (IoU ≥ 0.5), because `visited.lua` stores part names. A part that took in a part that is gone, or a new part split off from one, lists it in `was`; a visit to that old name still reveals it.
  - Each part lists `near`: the streamed levels whose floor it touches, within 3 m and with overlapping heights.
  - In game, `WV.PartAt` picks the smallest part box holding the player (with its height range ±4 m). That key is used for visits and for `Arrange`.
  - A part is revealed when visited or when a `near` level is revealed. Parts are not counted in "areas mapped".
- **Visits:** while the map is closed, the detected level is checked about every 2 s and new levels are written to `visited.lua`.
- **Tram:** `tools/tram_lines.py` reads `Facility.umap` (unversioned properties, via `tools/ue_unversioned.py`).
  - Tracks: the SplineComponents of `TramSystem_Rail_C` actors. The blueprint makes them absolute: the template default `bAbsoluteLocation` is not stored in the instance, so the points are world space after the component's own location and rotation, not its attach parent's. An instance with an explicit `bAbsoluteLocation: False` is composed with its parent.
  - Points are sampled as UE Hermite curves (arrive/leave tangents; linear and constant modes honoured), every 2 m. Then simplified with Douglas–Peucker at 1 m. Lift shafts (rails under 5 m across in plan) are dropped.
  - Stations: the root components of `TramSystem_Station_C`. Stacked lift stops within 3 m are merged.
  - In game: one tinted `Image` strip per segment, its angle fixed at build time, plus a 45°-turned square per station. Each piece shows when a layer whose box (grown by 15 m) contains it is revealed, or else the nearest layer.
  - Spline meshes are not used: they add stray pieces.
- **Quests:** `tools/map_quests.py` reads `DT_Quests` (`QuestData`: text, `StartWorldFlag`, `CompletionWorldFlag`, `SubQuests`) and the `QuestWaypointMarker_C` actors (`QuestRow`) in the persistent `Facility` level. A quest is active when `AbioticGameState.WorldFlags` (replicated, per world) has its start flag and not its completion flag. 81 quests (no `tutorial_`), 47 with a waypoint; the others (e.g. talk-to quests) have none in the game.
- **Buttons:** `tools/map_buttons.py` lists `Button_WeatherEnd_C`, `VehicleRecallStation_C` and `CartRecallButton_C` actors in `Facility*.umap`.
  - Position: the actor's root component (no `AttachParent`), moved by the level transform from `levels.tsv`.
  - The weather a button ends (`WeatherToEnd`, a `DT_WeatherEvents` row handle) is not parsed from the actor, because blueprint actor properties do not parse. Each level holds one such button, and its name table holds exactly one row name: MF West `RadLeak` (with `EndWeather_MFWestCraneRoom`), Office 3 `Fog` (with `Fog_Completed`).
  - A button of the persistent level shows with the layer drawn under it: `tools/marker_layers.py` adds `layer = "..."` (run it after each render, as part names can change). Before, it took the smallest part box around it, which could be revealed while the floor under it was not: a door keypad of Office 3 showed alone over the empty map.
  - Tram call (`Button_Tram_C`, `Button_TramRecall_C`) and `Button_VehicleRecall_C` instances in the persistent level are child-actor templates on trams and stations. They are skipped.
  - Keypads: `Button_Keypad_C` (`Button_Keypad_Tier1_C` instances are the same class). The class is `KeypadSecurityLevel + 1` (a blueprint enum, 0 when not set; a `ButtonName` such as "Keypad - Class 4 Clearance" agrees in nearly all cases). The keypad accepts its code, or `CheckKeypadHackerSecurityLevel` against the equipped hacker: `keypad_hacker` (Class 1), `keypad_hacker_t2`..`t5`, and "Gatekey (Tier 6)", whose description reads "Clearance Level 6 keypads and below". Keypads of the same class within 4 m are merged into one marker (2 pairs). 84 keypads after that: Class 1 ×15, 2 ×15, 3 ×20, 4 ×11, 5 ×19, 6 ×2.
  - Blueprint instance properties: the usmap holds native classes only. `tools/bp_schema.py` reads a blueprint's ChildProperties from its `BlueprintGeneratedClass` export and registers it as a usmap struct; unversioned data indexes the most derived class first (Button_Keypad_C → Button_Generic_C → AbioticActor_C → Actor). Some button names are `FText` format histories ("{0} - Class {1} Clearance"); `ue_unversioned.read_text` now handles histories 1–3.
  - In game: a square and a name per button. A button shows when its own level is revealed; one in the persistent level shows with the part that holds it (`WV.MarkerLayers`). Pressed state is not shown; `Activated` is only true while the weather event runs.
  - A few stations are off the drawn lines, for example the lift stations and one in the Labs.
- **Limits:** multi-storey levels are flattened into one image. Splitting levels into height bands would fix that if it looks confusing.

## Mouse wheel

UE4SS key binds cannot see the wheel. The game's input config (in `pakchunk0-Windows.pak`) binds `MouseScrollDown` to the action `NextHotbarItem` and `MouseScrollUp` to `PreviousHotbarItem`. `Abiotic_PlayerCharacter_C` handles them as `InpActEvt_NextHotbarItem_K2Node_InputActionEvent_7` and `InpActEvt_PreviousHotbarItem_K2Node_InputActionEvent_8`.

- The mod hooks both events with `RegisterHook`. This happens on the first refresh with a pawn, since the blueprint class is loaded by then. While the map is open, a notch zooms the facility map.
- The selected slot is `CurrentHotbarSlotSelected` (`InventorySlotSelected_Struct`: `Inventory_2_B69CD60741EFD551F09ED5AFF44B1E46`, `Index_5_6BDC7B3944A5DE0B319F9FA20720872F`).
- The index from before the scroll is put back with `Client_ForceHotbarSelection(Index)`. This is a client RPC, so it runs locally on the owning client and on a host. It is called straight after the event and then on each refresh for about 0.7 s, in case the game changes the slot late.
- The index is also noted every refresh while the map is open, so it is right even if the hook runs after the game's change.
- Other candidates, if the force call does not stick: `RefreshSelectedHotbarSlot(Inventory, Index, JustRefreshCurrent, Sound, SkipEquip, Holster)` and `Request_UpdateCurrentHotbarItem(InventorySlotSelected_Struct)` (server).
- How these signatures were read: the parameter list of a cooked blueprint `Function` export starts at byte 18 (count, then `FProperty` records). There is a scratch parser; `ue_unversioned.py` does not read functions.

## Level geometry pipeline

The facility map (`render_world_map.py`), the tram lines and the buttons are generated offline from the cooked levels. No game file is changed and nothing runs in the game.

**Pipeline** (the tools are in `tools/`; game data stays outside the repo):

1. Extract the levels with retoc: `retoc to-legacy --no-shaders --no-script-objects --version UE5_4 -f "Maps/Facility_<Level>.umap" <Paks> <out>`. The persistent level `Facility.umap` is needed too.
2. Get a `.usmap` schema with UE4SS's DumpUSMAP. The cooked packages are unversioned, so property values can only be decoded against it.
3. Run `level_transforms.py <usmap> Facility.umap`. It prints every `LevelStreamingDynamic.LevelTransform`. The sector sublevels are not at the origin: Office1–3 are at (-12000, 12500), Labs is yawed 59°, Dam is yawed 270°, and so on. Runtime `GetActorLocation` includes this transform, so it has to be applied.
4. Run `level_points.py <usmap> <Level>.umap` for each sector. It prints each StaticMeshComponent's mesh and its world transform, composed through `AttachParent`.
5. Extract the referenced StaticMesh packages with retoc. `mesh_bounds.py` then reads `ExtendedBounds` (the local box) from each one.

**Unversioned property layout, as found:** each export starts with 4 zero bytes, then the fragment header (skip:7, hasZero:1, last:1, count:7). Schema indices run most-derived class first, then each super. This is the reverse of the order in which UE4SS writes the usmap. Bools take one byte. `BoxSphereBounds` is a property struct here, not a native one.

## Risks / unknowns (no in-game run yet)

- Beds, bags, NPCs and keypads are listed with `GameplayStatics.GetAllActorsOfClass` (per-class, cheap). `FindAllOf` walks every object (~30 ms here) and caused stutter; it also returns actors of unloaded areas not yet garbage collected (more of them with `s.ForceGCAfterLevelStreamedOut=0`). It is only a fallback, every 10 s. `NotifyOnNewObject` crashed the game inside UE4SS (multiplayer client, 2026-12-12), so it is not used.

1. The `WidgetBlueprintLibrary:Create` + root swap approach renders. If it doesn't, the log shows `overlay build error` or `overlay not built`.
2. `LoadAsset` resolves the font and icon paths (the mod tries the object path, then the package path).
3. The element type of `CurrentMaps`.
4. `CharacterMovement.CurrentFloor.HitResult.Component` is readable from Lua. If not, the fallback line trace is used.
5. Whether `M` clashes with a game binding.
6. Facility map: `ImportFileAsTexture2D` accepts the Proton path (Z:\… style via backslashes), `SetClipping` clips child images, and the imported textures are not garbage collected while referenced only from Lua. Look for `facility map: loaded` / `could not load` in the log.
7. Mouse wheel: whether `RegisterHook` fires on the blueprint input events, and whether `Client_ForceHotbarSelection` puts the slot back cleanly, without an equip animation loop or a desync on clients. Look for `mouse wheel: hooked` and `could not restore` in the log.
8. Whether the sector names match the real streaming levels at every location, for example stairwells or elevators owned by the persistent level.

## In-game test checklist

Do these after `./install.sh` and setting the launch option:

1. Start the game. `…/Win64/ue4ss/UE4SS.log` exists and contains `[AbioticMap] loaded: …`.
2. Load a world and press `Ctrl+F9`. The log shows the pawn, location, floor/level, detected row, progression component and the `CurrentMaps` contents. **Send this log section back.**
3. Press `M`. The log shows `overlay created` and `facility map: loaded …`. The facility map appears centred on you with the area you stand in drawn. `Page Up`/`Page Down` zoom, the arrows pan, and `Home` recentres. Walk into a new area and it appears.
   - Scroll the mouse wheel: the map zooms and the held item stays the same (at most a brief flicker). Close the map and scroll: the hotbar changes as usual.
   - Tram lines (amber) and stations (white diamonds) show near the areas on the map.
4. Pick up a paper map. The facility map reveals that sector within about half a second.
5. Join a multiplayer game as a client and repeat steps 3–4.
   - Other players' names float above their heads in the 3D view (no item needed). With an Employee Locator (trinket) or Employee Locator Watch on both players, their name also appears next to their pin on the map. The log says which projection method is in use.
   - The nameplate dims with distance but stays visible far away, disappears when you turn away, and dims when a wall is in between. Note the farthest distance at which a name still shows.
   - `F7` toggles nameplates.
   - Names stay glued to the head while you turn and walk (the log says "drawn by the engine"). If the log says "engine-drawn tags unusable", send that line; `Config.NameplateMode = "overlay"` forces the old way.
6. Send back any `[AbioticMap]` errors from the log.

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
- AbioticMap no longer calls `RegisterLoadMapPostHook`. It notices a new world on its controller tick hook: the local controller's name changed (each spawned controller gets a new number; the address can be reused). It then drops its widgets and per-world state without touching them.

## Crash after rejoining: IsValid on a freed object (fixed 2026-12-13)

Rejoining the server from the main menu crashed ~3 s after loading: `EXCEPTION_ACCESS_VIOLATION reading 0x683fe98c` in `UE4SS.dll+8a672f` `UObjectBase::GetInternalIndex`, called from Lua `UObject:IsValid` (lambda_17 of `setup_member_functions`), called by the mod. The old code found a new world by `IsValid` on the cached menu controller. That stayed "valid" until the GC that runs as the loading screen drops; after it, `IsValid` read the freed object and crashed (`pcall` does not catch it). UE4SS `IsValid` dereferences the object, so it is not safe on a pointer that may be freed. The mod now never checks objects of an old world (see above). Symbols: the zDEV UE4SS zip of the same build has `UE4SS.pdb`; its `UE4SS.dll` is byte-identical to the release one.

## Crash on loading into a world: StaticFindObject walks every object (fixed 2026-12-13)

~1 s after the loading screen: `EXCEPTION_ACCESS_VIOLATION reading 0xffffffffffffffff` in `UE4SS.dll` `UObject::GetOutermost`, under `UObjectGlobals::FindObject` → `ObjectSearcherSlowInternal` → `ForEachUObject`, called from the Lua global `StaticFindObject`. In this UE4SS build `StaticFindObject(path)` walks every object (milliseconds), and while a world loads, one object had a broken outer. The mod had just cleared its lookup cache for the new world and looked up a burst of paths. Now:

- native `/Script/` objects are kept for good (never freed);
- assets come from `LoadAsset` (asset registry: no walk);
- a path not found is not looked up again for 10 s;
- the map is built ahead only once loading has settled (5 s without a stall);
- no `FindAllOf` fallbacks for the controller or the progression component.

The mock test counts `StaticFindObject` calls (78 before, 26 after).

## Crash right after joining a server: the game's own (not the mod)

"Fatal error!" about a second after the loading screen hides when joining a dedicated server (seen 2026-12-11 and twice on 2026-12-12, about 1 in 4 joins). All three dumps: `EXCEPTION_ACCESS_VIOLATION writing 0x18` at the same place, `AbioticFactor-Win64-Shipping.exe+442d40c`, with `EOSSDK-Win64-Shipping.dll` frames on the stack and no UE4SS or Lua frames. The log line before it is always `FOnlineSessionEOS::StartLobbySearch ... LobbySearch_Find not successful ... EOS_NotFound`. The 2026-12-11 dump has no UE4SS.dll loaded at all, so the game crashes this way without UE4SS. Rejoining works.

## Area loading hitches

The game's `DefaultEngine.ini` lets streaming take up to ~25 ms a frame (`s.PriorityAsyncLoadingExtraTime=15` plus 5 + 5) and forces a full GC after each level streams out. Settings in the user `Engine.ini` are dropped by the game (file rewritten on exit, values never applied), so the mod sets lower values with console commands at start (`Config.EngineSettings`; log: `engine settings: name before -> after`).

With those set, stalls remain in the main facility (2026-12-12: 60–210 ms at area changes) but not in separate zones such as V_Salem. The hitch log showed 1–3 ms of mod time in those frames, so they are the game's own streaming.

The worst ones (100–210 ms) come with `LogRenderer: Forcing update for all mesh draw commands: Disable SkyLight` then `Enable SkyLight` in the same frame: the sky light is recreated, and each line rebuilds all mesh draw commands. The only sky light is `AbioticSkylight_C` in Facility.umap. `Abiotic_PlayerController_C:UpdateToNewEnvironmentFX` sets it on FX changes: `SetVisibility(not HasDynamicSkyboxActive)`, `SetCubemap` (every DT_LevelFX row has GrayLightTextureCube), `SetIntensity`, `SetLightColor` (the fast path, no recreate). Visibility and cubemap changes are applied at the end of the frame, so a flip and back in one frame still recreates it. `Config.LogSkyLight` logs these calls (`sky ...` lines) to find which one flips. Result (2026-12-12, walking into Pens): at each rebuild nothing had called UpdateToNewEnvironmentFX for 8–54 s, the light stayed visible with the same cubemap, and it was the only sky light (SpecifiedCubemap, Stationary, no real-time capture). So the game's FX code does not cause it; it is the engine rebuilding the stationary light at those area crossings, probably when a level streams in or out. The mod does not touch it; `Config.LogSkyLight` is off by default. Tried and dropped (2026-12-13): a second, identical SkyLightComponent on the sky light actor (deferred add, settings copied, also with one `RecaptureSky()`), meant to keep the scene from ever being without a sky light. Entering Pens still logged Disable/Enable SkyLight, and the capture added one more rebuild after loading. 

Write-up for game developers and other modders: [lighting-scenario-hitch.md](lighting-scenario-hitch.md).

Cause (2026-12-13, from the cooked maps and the game binary): `Facility_Labs.umap` (Cascade Labs, next to the Pens) is saved with `ULevel.bIsLightingScenario = 1`. Only it and the persistent `Facility.umap` have the flag; no map has built lighting (no MapBuildData), so the flag does nothing useful. When a streamed level finishes being shown or is hidden, `ULevelStreaming::UpdateStreamingState` passes `LoadedLevel->bIsLightingScenario` to `FScene::OnLevelAddedToWorld` / `OnLevelRemovedFromWorld`. If set, they call `UWorld::PropagateLightingScenarioChange` (its only callers), which recreates the render state of every component in the world. The Disable/Enable SkyLight lines are part of that.

Fix: `State.LevelFix` (`Config.FixLightingScenarioLevels`, on by default) clears the flag on streamed levels, never the persistent one, before the engine reads it. On the game thread each loop run, it checks `World.CurrentLevelPendingVisibility` (one read; adding a level takes many frames) and the `LoadedLevel` of 8 `World.StreamingLevels` entries, round robin. It logs `level fix: cleared the lighting scenario flag of Facility_Labs` once per level. The loop now always starts, so the fix works with all map features off.

## Map cost (2026-12-13)

Each UE4SS call costs ~30 µs, so the mod's cost is the number of calls. Measured before this change: first map open 217 ms (building ~520 widgets), routine "map update" 8–10 ms (NPC and bag scans), layer PNG loads 31–35 ms each, `level fix` 18 ms at world load (FindAllOf for the PC).

- Sliced jobs (`Jobs` in main.lua): building the facility map, the NPC, bed, bag and keypad scans run as steps within a per-frame budget (1.5–2 ms, `Config.WorldMapBuildMs` 4 for the build while the map is open). Steps are functions, not coroutines.
- Prebuild (`Config.WorldMapPrebuild`): with the map closed, the overlay is made hidden and the facility map built in the background after a world change, so the first open is instant. It waits until no frame has stalled for 5 s: a synchronous asset load (the marker icons) while the game streams waits for the pending loads (127 ms once). The map's input hooks are installed there too (probably most of the 26 ms unmarked time of the first open; now marked `hook wheel`, `hook mouse`). Log: `overlay created (ahead, hidden)`.
- `Find()` caches StaticFindObject/LoadAsset results per world; `Track.All` reuses a non-empty actor list for up to 20 s (`NPC.LIST_AGE`) in the same area; NPC names and rows are read once per actor.
- `GetLocalPC` takes the controller from the tick hook's context instead of FindAllOf.
- Layer PNGs are palette PNGs (`tools/palette_png.py`, libimagequant, no dither): ~5× faster to decode, 4.5 → 1.9 MB.
- `Config.LogTimings`: one `timing 60 s: name n x avg max M (k >= 8)` line a minute. Slow lines (≥ 8 ms) list their sections.

## Lua heap leak: UE4SS keeps 'Out' parameter tables (fixed 2026-12-13)

- Symptom: Lua heap low point rose ~10 MB a minute; GC pauses grew (level fix, nameplates slow lines).
- Cause: UE4SS 3.0.1 takes a registry ref (`luaL_ref`) to every 'Out' table passed to a UFunction and never releases it (fixed upstream in RE-UE4SS #1452). Mostly `LineTraceSingle` hit results (nameplate occlusion, floor trace) and `GetAllActorsOfClass` lists.
- Found with the minute timing line's `lua heap N KB (low M KB)` plus a temporary census of the mod's tables and the registry (removed; see git history, commit e50f31a). After the fix: registry flat at 39, heap low point levels off at ~13.5 MB after 15 min.
- Fix: `State.FreeOut(out)` right after each such call drops the registry's last entry if it is that table. On a fixed UE4SS nothing matches, so it does nothing.
- New calls with an 'Out' table must call `State.FreeOut`.
