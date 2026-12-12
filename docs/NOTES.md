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

Textures used for UI: `/Game/Textures/GUI/Icons/icon_objective_circle` (a 64 px disc, 58 px across). Each position marker is a teardrop built from it: a small `CanvasPanel` holds three layers (dark outline, white ring, colour), and each layer is a disc plus a square turned 45°. The square's side equals the disc radius r, and its centre sits r/√2 above the disc centre, so its sides are tangent to the disc and its top corner is the tip. The tip points up inside the canvas, and the canvas is rotated by heading + 90°. The marker box is 7% of the map height (20 to `Config.MarkerSize` units).

## Overlay technique

- `UUserWidget` can't be built directly, because the native class is abstract for `CreateWidget`. Instead the mod creates `/Game/Blueprints/Widgets/Trading/W_TraderItem_Entry_Blank.W_TraderItem_Entry_Blank_C` (an `AbioticWidget` whose root is a `Spacer`) with `WidgetBlueprintLibrary:Create`.
- It then sets `WidgetTree.RootWidget` to a `CanvasPanel` built with `StaticConstructObject`, adds `Image`/`TextBlock` children, and calls `AddToViewport(60)`. All widgets are `HitTestInvisible`, so mouse and keyboard input still reach the game.
- Updates run every ~33 ms from `LoopAsync` and are queued onto the game thread with `ExecuteInGameThread`.
- Layout: the mod reads the viewport with `WidgetLayoutLibrary:GetViewportSize` / `GetViewportScale` and divides pixels by the DPI scale to get Slate units. It fits a PDA-style panel (header, 2:1 map, two-line footer) inside a safe margin (`Config.SafeMargin`, 4% of the shorter side) and re-applies sizes and font sizes when the viewport changes; the widgets are not rebuilt. Text boxes are as wide as the map, wrap, and clip to their bounds, so text can't leave the panel.
- Footer and text: UMG font sizes are points (1 pt = 4/3 Slate units), so box heights use size x 4/3 x 1.3 per line. The footer has padding above, below and at the sides of its two lines. If a line would be too wide for the footer, the status font shrinks until it fits. The bottom `Config.HotbarReserve` (13%) of the screen is kept free so the panel never covers the hotbar.
- Style: colours come from the GatePal journal PDA (`/Game/Textures/GUI/Journal/journal_pda_bg`: charcoal bezel, green screen, pale grey-blue text). Text uses the game's UI font `/Game/Blueprints/Widgets/Fonts/texgyreadventor_Font` (faces `Default` / `Bold`). If the font can't be loaded, the default font is kept and only its size changes.
- In game (Dec 2026), `SetFont` with a Lua table had no visible effect. The footer came out in the default 24 pt Roboto, white and too big, and its second line was clipped. Text styling now tries these ways in order, and reads `Font.Size` back after each one:
  1. a table (`FontObject`, `TypefaceFontName`, `Size`);
  2. a copy of the widget's own `Font` struct with fields changed;
  3. a size-only copy.
  The first way that works is kept for the session, and the log says which one it was (`text: font set via …`). It also logs each failure. If none of them works, the default font is drawn with `SetRenderScale(size/24)`, and the box is enlarged by 24/size so the scaled text still fills it. Colour is tried first as an `FSlateColor` table, then as a copy of `ColorAndOpacity`. The overlay is also styled and laid out before `AddToViewport`, so the Slate widgets are built with the final fonts.

## Other players

- Other characters come from `FindAllOf("Abiotic_PlayerCharacter_C")`, minus the local pawn, polled every 15 refreshes. Each one's sector uses the same floor/level detection as the local player. Position comes from `K2_GetActorLocation`, heading from `K2_GetActorRotation().Yaw`, and name from `PlayerState:GetPlayerName()`. A player is drawn only in the sector being shown, with the same calibration.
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
- The mod reads `CurrentBed`. If that is empty, every 5th check (10 s with the map closed) it runs `FindAllOf("Deployed_Furniture_Bed_ParentBP_C")` and takes the bed whose `BedOwnerPlayerState` is yours, or, with no owner state, whose `BedOwnerLastPlayerName` is your name.
- A bed is only an actor while its level is loaded (and, for a client, while it is network-relevant). So the last seen spot is saved in `bed.lua`, keyed by world: `world:<GameInstance.ActiveWorldSaveName>` when `pc:HasAuthority()` (host or alone), else `server` (a client can't see the host's save name).
- Forgetting: standing within 30 m (and 6 m in height) of the spot, with at least one bed actor found but none yours. Requiring a seen bed avoids forgetting it when the scan sees nothing at all.
- Icon: the game's `/Game/Textures/GUI/Icons/icon_bed` (64x64 white glyph), tinted; loaded at runtime, not shipped.
- Not tested in game: whether `CurrentBed` is replicated to clients, whether `FindAllOf` with the parent class also returns the bed subclasses (`Deployed_Furniture_Bed_Garden_Lounge` etc.), and `GetGameInstance(pc).ActiveWorldSaveName` as a string.

## Facility map

- **Source:** each `Facility_*` streaming level's static mesh placements (mesh path, location, 3×3 axes) and mesh bounds, with level transforms applied.
  - Floors are flat slabs: thinnest axis < 0.25 × the middle axis, middle axis ≥ 50 cm, thin axis pointing up (> 0.9).
  - Walls are upright and thin: up component < 0.2, thickness < 60 cm, height ≥ 200 cm, longest side ≥ 100 cm.
  - `tools/render_world_map.py` rasterises them per level: floor fill tinted per sector, a rim, light walls, and a dark soft halo for contrast. It then closes gaps, fills holes and opens again to remove specks.
- **Frame:** u = −Y, v = X (world cm). This is a pure rotation, so the map's up is world −X, as on the paper maps. Screen heading = yaw + 90. Layer i covers u0 … u0 + w·uu, v0 … v0 + h·uu.
- **Runtime:**
  - The PNGs load with `Default__KismetRenderingLibrary:ImportFileAsTexture2D(pc, path)`. The path uses backslashes; the function name is present in the shipped exe.
  - The layers sit in a canvas clipped with `SetClipping(1)` (ClipToBounds). Off-screen and unrevealed layers are not textured.
  - Opacity and order come from `worldview.lua` (`Arrange`).
- **Persistent level:** `Facility.umap` itself holds the connecting geometry (tunnels, tram stations, halls). Standing there, the floor's level is `Facility`. Before this change it had no layer, so the pin sat in empty space.
  - The renderer splits its floors into connected parts: a 2 m gap, at least 20 m² of floor. The result is 45 layers `Facility#n` (`Facility_partNN.png`, `part = true`).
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
- **Buttons:** `tools/map_buttons.py` lists `Button_WeatherEnd_C`, `VehicleRecallStation_C` and `CartRecallButton_C` actors in `Facility*.umap`.
  - Position: the actor's root component (no `AttachParent`), moved by the level transform from `levels.tsv`.
  - The weather a button ends (`WeatherToEnd`, a `DT_WeatherEvents` row handle) is not parsed from the actor, because blueprint actor properties do not parse. Each level holds one such button, and its name table holds exactly one row name: MF West `RadLeak` (with `EndWeather_MFWestCraneRoom`), Office 3 `Fog` (with `Fog_Completed`).
  - Tram call (`Button_Tram_C`, `Button_TramRecall_C`) and `Button_VehicleRecall_C` instances in the persistent level are child-actor templates on trams and stations. They are skipped.
  - Keypads: `Button_Keypad_C` (`Button_Keypad_Tier1_C` instances are the same class). The class is `KeypadSecurityLevel + 1` (a blueprint enum, 0 when not set; a `ButtonName` such as "Keypad - Class 4 Clearance" agrees in nearly all cases). The keypad accepts its code, or `CheckKeypadHackerSecurityLevel` against the equipped hacker: `keypad_hacker` (Class 1), `keypad_hacker_t2`..`t5`, and "Gatekey (Tier 6)", whose description reads "Clearance Level 6 keypads and below". Keypads of the same class within 4 m are merged into one marker (2 pairs). 84 keypads after that: Class 1 ×15, 2 ×15, 3 ×20, 4 ×11, 5 ×19, 6 ×2.
  - Blueprint instance properties: the usmap holds native classes only. `tools/bp_schema.py` reads a blueprint's ChildProperties from its `BlueprintGeneratedClass` export and registers it as a usmap struct; unversioned data indexes the most derived class first (Button_Keypad_C → Button_Generic_C → AbioticActor_C → Actor). Some button names are `FText` format histories ("{0} - Class {1} Clearance"); `ue_unversioned.read_text` now handles histories 1–3.
  - In game: a square and a name per button. A button shows when its own level is revealed; one in the persistent level shows with the part that holds it (`WV.MarkerLayers`). Pressed state is not shown; `Activated` is only true while the weather event runs.
  - A few stations are off the drawn lines, for example the lift stations and one in the Labs.
- **Limits:** multi-storey levels are flattened into one image. Splitting levels into height bands would fix that if it looks confusing.

## Mouse wheel

UE4SS key binds cannot see the wheel. The game's input config (in `pakchunk0-Windows.pak`) binds `MouseScrollDown` to the action `NextHotbarItem` and `MouseScrollUp` to `PreviousHotbarItem`. `Abiotic_PlayerCharacter_C` handles them as `InpActEvt_NextHotbarItem_K2Node_InputActionEvent_7` and `InpActEvt_PreviousHotbarItem_K2Node_InputActionEvent_8`.

- The mod hooks both events with `RegisterHook`. This happens on the first refresh with a pawn, since the blueprint class is loaded by then. While the map is open, a notch zooms the facility map, or flips paper maps.
- The selected slot is `CurrentHotbarSlotSelected` (`InventorySlotSelected_Struct`: `Inventory_2_B69CD60741EFD551F09ED5AFF44B1E46`, `Index_5_6BDC7B3944A5DE0B319F9FA20720872F`).
- The index from before the scroll is put back with `Client_ForceHotbarSelection(Index)`. This is a client RPC, so it runs locally on the owning client and on a host. It is called straight after the event and then on each refresh for about 0.7 s, in case the game changes the slot late.
- The index is also noted every refresh while the map is open, so it is right even if the hook runs after the game's change.
- Other candidates, if the force call does not stick: `RefreshSelectedHotbarSlot(Inventory, Index, JustRefreshCurrent, Sound, SkipEquip, Holster)` and `Request_UpdateCurrentHotbarItem(InventorySlotSelected_Struct)` (server).
- How these signatures were read: the parameter list of a cooked blueprint `Function` export starts at byte 18 (count, then `FProperty` records). There is a scratch parser; `ue_unversioned.py` does not read functions.

## Overview (fallback when the facility map is missing)

- Each calibrated sector's texture rectangle is mapped back to the world with `Calib.TexToWorld`, the inverse of the similarity. World points are rotated into the orientation of the first calibrated map in `Config.Maps` order, so that map's image is drawn unrotated. The bounding box of all sectors is then fitted, with proportions kept, into the same screen area as the single map. Every other sector image is rotated by `ref.angle - t.angle` and scaled by its own world size.
- Player headings use `yaw + ref.angle`. Positions outside the area are clamped and dimmed (local player) or hidden (other players).

## Automatic calibration

`calibration_defaults.lua` is generated offline. No game file is changed and nothing runs in the game.

**Pipeline** (the tools are in `tools/`; game data stays outside the repo):

1. Extract the levels with retoc: `retoc to-legacy --no-shaders --no-script-objects --version UE5_4 -f "Maps/Facility_<Level>.umap" <Paks> <out>`. The persistent level `Facility.umap` is needed too.
2. Get a `.usmap` schema with UE4SS's DumpUSMAP. The cooked packages are unversioned, so property values can only be decoded against it.
3. Run `level_transforms.py <usmap> Facility.umap`. It prints every `LevelStreamingDynamic.LevelTransform`. The sector sublevels are not at the origin: Office1–3 are at (-12000, 12500), Labs is yawed 59°, Dam is yawed 270°, and so on. Runtime `GetActorLocation` includes this transform, so it has to be applied.
4. Run `level_points.py <usmap> <Level>.umap` for each sector. It prints each StaticMeshComponent's mesh and its world transform, composed through `AttachParent`.
5. Extract the referenced StaticMesh packages with retoc. `mesh_bounds.py` then reads `ExtendedBounds` (the local box) from each one.
6. Run `fit_map_transform.py --meshes --bounds --levels --textures`. It keeps only flat slabs (floors and ceilings: thin axis pointing up, height under 1/4 of the width, under 40 m across), draws their top-down boxes, closes and fills the result into a floor-plan silhouette, and registers that against a mask of the map art.
   - Mask: coloured pixels on the grey Office/Pens pages, or "not the page colour" on the dark render maps.
   - Search: largest connected parts, holes filled.
   - Score: `sum(silhouette * (2*mask - 1))`. This rewards covering the plan and penalises spilling outside it. The best translation for each angle and scale comes from one FFT cross-correlation.
   - Angle: searched within ±30° of the map's north arrow (arrow tip direction + 90°). Without this prior, roughly symmetric plans (MF, Labs, Reactors) flipped.
   - Refinement: 2° and 5% steps at half resolution, then 0.1° and 0.2% at full resolution.
   - Output: three exact points per map.

**Unversioned property layout, as found:** each export starts with 4 zero bytes, then the fragment header (skip:7, hasZero:1, last:1, count:7). Schema indices run most-derived class first, then each super. This is the reverse of the order in which UE4SS writes the usmap. Bools take one byte. `BoxSphereBounds` is a property struct here, not a native one.

**Result:**

| Map | Levels used | Angle | px/uu | IoU | Visual check |
|---|---|---|---|---|---|
| Office1 | Office1 | 98.1 | 0.0341 | 0.63 | plaza, tram, annex and NE wing on the lines; IoU is flat within ±3° |
| Office2 | Office2 | 89.1 | 0.0332 | 0.60 | data farm and pool wing match; the SW wing is not in this level |
| Office3 | Office3 | 91.4 | 0.0355 | 0.73 | good |
| MF | MFWest, MFHQ, MFFoundry | 234.2 | 0.0295 | 0.61 | main corridors line up; looser, because MF slabs are large |
| Pens | Pens | 351.2 | 0.0367 | 0.80 | very good |
| Lab | Labs | 30.3 | 0.0294 | 0.47 | megalift shaft, Lens Epicentre and Control Center match |
| Security | Security | 357.4 | 0.0517 | 0.84 | the map is a schematic, so this fit is approximate |
| Dam | Dam, Dam_Central, Hydroplant, Lower, Waterfall | 84.2 | 0.0168 | 0.47 | arc, towers 1–4 and the security exit on the lines |
| Reactors | Plant | 206.4 | 0.0246 | 0.66 | building outline matches |
| Residence | – | – | – | – | no default: the art is too faint and has no north arrow |

IoU is limited by parts drawn on a map that live in another level, and by level parts the map leaves out. It is not a direct error measure. From the score's flatness and the overlays, the expected error is about 3–10 map pixels, which is 1–3 m in the office sectors. One recorded point (F8, Enter) removes the offset part of that error.

## Risks / unknowns (no in-game run yet)

1. The `WidgetBlueprintLibrary:Create` + root swap approach renders. If it doesn't, the log shows `overlay build error` or `overlay not built`.
2. `LoadAsset` resolves the soft texture paths (the mod tries the object path, then the package path).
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
   - Press `O`: the paper map shows "You have not found the map of this sector yet" (fog) or the sector map, with the title and status text.
4. Pick up a paper map. The overlay reveals that sector within about half a second.
5. Check that the arrow sits where you stand on each found map (automatic calibration). Record one F8 point where it is off, and calibrate The Residences (README → Calibration).
6. `Page Up`/`Page Down` cycles only through maps you have found. `Home` returns to the current sector.
7. Join a multiplayer game as a client and repeat steps 3–5.
   - Other players' names float above their heads in the 3D view (no item needed). With an Employee Locator (trinket) or Employee Locator Watch on both players, their name also appears next to their pin on the map. The log says which projection method is in use.
   - The nameplate dims with distance but stays visible far away, disappears when you turn away, and dims when a wall is in between. Note the farthest distance at which a name still shows.
   - `F7` toggles nameplates.
   - Names stay glued to the head while you turn and walk (the log says "drawn by the engine"). If the log says "engine-drawn tags unusable", send that line; `Config.NameplateMode = "overlay"` forces the old way.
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
