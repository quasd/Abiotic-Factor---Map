-- AbioticMap configuration. Edit and restart the game (or hot-reload UE4SS mods).
local Config = {}

-- Hotkeys (names from UE4SS's Key table, e.g. "M", "F8", "PAGE_UP").
Config.Keys = {
    Toggle         = "M",         -- show / hide the map (not while the game shows the mouse cursor: typing, menus)
    Close          = "ESCAPE",    -- while open: close the map (nil = only Toggle closes it)
    ZoomIn         = "PAGE_UP",   -- while open: zoom in (also the mouse wheel)
    ZoomOut        = "PAGE_DOWN", -- while open: zoom out
    Centre         = "HOME",      -- while open: centre the map on you again after panning
    Legend         = "L",         -- while open: show / hide the colour legend
    Waypoint       = "P",         -- while open: add a waypoint at the view centre (you, unless panned)
    RemoveWaypoint = "DEL",       -- while open: remove the waypoint nearest the view centre (Ctrl: all)
    Nameplates     = "F7",        -- show / hide other players' names above their heads
    Debug       = "F9",       -- with Ctrl: write diagnostics to UE4SS.log
}

-- Fog of war: a sector counts as found once its paper map (pamphlet) has been
-- picked up; found sectors show on the facility map. The game records
-- picked-up maps in Abiotic_CharacterProgressionComponent_C.CurrentMaps (the
-- Journal's map tab). false = every sector counts as found.
Config.RequireMapItem = true

-- Facility map: one seamless, north-up map of the whole facility drawn from
-- the level geometry (worldmap/*.png). PgUp/PgDn zoom, arrows pan, Home recentres.
Config.WorldMap = true
-- Which areas it shows: "visited" = sectors whose map you found plus levels
-- you have walked through (saved in visited.lua); "found" = found maps only;
-- "all" = everything.
Config.WorldMapReveal = "visited"
Config.WorldMapSpan = 12000         -- initial zoom: world units (cm) across the map
Config.MouseWheelZoom = true        -- wheel zooms the open map; your hotbar slot is put back
Config.WorldMapRecentreOnOpen = true -- opening the map centres it on you (false: keep where you panned to)
Config.MousePan = true              -- moving the mouse pans the open map (the camera stays still while it is open)
Config.MousePanSpeed = 1.0          -- how far the map moves per mouse movement
Config.MousePanInvertY = false      -- true: mouse up moves the map view down
Config.WorldMapTram = true          -- draw tram tracks and stations near revealed areas
Config.WorldMapButtons = true       -- mark weather stop, vehicle and cart recall buttons in revealed areas
Config.WorldMapKeypads = true       -- mark keypads (clearance class and the Keypad Hacker that opens them) in revealed areas
Config.WorldMapOpenedKeypads = false  -- false: keypads you have opened are left off the map; true: shown grey
Config.WorldMapButtonLabelSpan = 9000  -- zoomed in this far (or more), recall and keypad names are shown in full; wider, briefly ("Hacker T3", "Vehicle")
Config.WorldMapLegend = true        -- show the colour legend when the map opens (Keys.Legend toggles it)
Config.WorldMapKeyHelp = true       -- list every map key in the map's top-right corner (false: main keys in the footer)
-- Quest objectives: the active quests listed in the map's top-left corner, and
-- the game's own waypoint for each (where it has one) on the map.
Config.WorldMapQuests = true
Config.QuestIcon = "/Game/Textures/GUI/icon_star.icon_star"
-- Your bed (respawn point) on the facility map, with its distance. Its last
-- seen spot is remembered in bed.lua, so it shows from anywhere.
Config.WorldMapBed = true
Config.BedIcon = "/Game/Textures/GUI/Icons/icon_bed.icon_bed"
-- The bag you drop when you die, on the facility map until you pick it up
-- (remembered in deathbags.lua). Del on the map also removes the nearest one.
Config.WorldMapDeathBag = true
Config.DeathBagIcon = "/Game/Textures/GUI/icon_sadskull.icon_sadskull"
-- Story NPCs and vendors on the facility map, remembered in npcs.lua.
-- "met": only those you have talked to (or stood next to); "all": every one
-- seen (not yet met ones faint); false: none.
Config.WorldMapNPCs = "met"
Config.NPCIcon = "/Game/Textures/GUI/icon_scientist_wave.icon_scientist_wave"
Config.VendorIcon = "/Game/Textures/GUI/icon_suitcase.icon_suitcase"
-- The game's icons used for map markers and the legend, tinted with the
-- marker colours. An icon that cannot be loaded falls back to a plain shape;
-- set an entry to false to always use the shape.
Config.MapIcons = {
    tramStation = "/Game/Textures/GUI/Icons/icon_train.icon_train",
    vehicle = "/Game/Textures/GUI/Icons/icon_suv_64.icon_suv_64",
    cart = "/Game/Textures/GUI/Icons/icon_suv_64.icon_suv_64",
    keypad = "/Game/Textures/GUI/Icons/icon_keypad_white.icon_keypad_white",
    keypadOpen = "/Game/Textures/GUI/Icons/icon_unlock.icon_unlock",
    RadLeak = "/Game/Textures/GUI/icon_radiation.icon_radiation",
    Fog = "/Game/Textures/GUI/SectorIcons/icon_fog_128.icon_fog_128",
    weather = "/Game/Textures/GUI/Icons/icon_warning.icon_warning",   -- other weather events
}

-- Overlay layout. The map has a 2:1 aspect and is fitted to the
-- viewport (in Slate units, so it follows the game's DPI scaling) inside a
-- safe margin. SafeMargin is a fraction of the shorter screen side; MapScale
-- (0.3 - 1.0) shrinks the map below the largest size that fits.
Config.SafeMargin = 0.04
-- Fraction of the screen height kept free at the bottom for the game's hotbar.
Config.HotbarReserve = 0.13
Config.MapScale = 1.0
Config.Font = "/Game/Blueprints/Widgets/Fonts/texgyreadventor_Font.texgyreadventor_Font"
Config.BackgroundOpacity = 0.55
Config.MarkerSize = 44          -- largest marker size; it shrinks with the map
Config.MarkerColor = { R = 1.0, G = 0.15, B = 0.1, A = 1.0 }

-- Other players: an arrow and name per other player on the map.
Config.ShowOtherPlayers = true
Config.OtherPlayerColor = { R = 0.25, G = 1.0, B = 0.55, A = 1.0 }
-- Pager rule: "both" = you and the other player must carry a pager item,
-- "self" = only you, "off" = always show other players.
Config.RequirePager = "both"
-- Your own position: without an Employee Locator (Config.PagerItems, carried
-- anywhere in Config.PagerInventories) the facility map does not show where
-- you are: no marker, no distances, and the view stays where you last had one.
-- false = always show your position.
Config.MapNeedsLocator = true
-- The game has no "pager" item itself (all GATE staff carry one); these items
-- detect pagers: the Employee Locator trinket (row trinket_friendfinder) and the Employee Locator Watch.
Config.PagerItems = { "trinket_friendfinder", "watch_employeelocator" }
-- Inventories searched for a pager item (properties of Abiotic_PlayerCharacter_C).
Config.PagerInventories = { "CharacterEquipSlotInventory", "CharacterHotbarInventory", "CharacterInventory" }

-- Nameplates: other players' names above their heads in the 3D view (hidden
-- while the map is open). F7 toggles them in game.
Config.ShowNameplates = true
-- true (default) = always show nameplates in the 3D view, pager or not;
-- false = same pager rule as the map markers (Config.RequirePager).
Config.NameplatesIgnorePager = true
Config.NameplateColor = { R = 0.85, G = 1.0, B = 0.9, A = 1.0 }
Config.NameplateScale = 1.0          -- font size multiplier
Config.NameplateOutline = 1          -- dark outline around the letters (0 = none)
-- "engine" (default): name tags drawn by the engine, attached to the player,
-- so they follow movement smoothly; "overlay": names placed by the mod about
-- 30 times per second (the older way, used automatically if "engine" fails).
Config.NameplateMode = "engine"
-- Names are shown at any distance: full opacity up to NameplateFadeStart, then
-- dimming to NameplateFarOpacity at NameplateMaxDistance and staying there.
-- NameplateFarOpacity = 0 hides names from NameplateMaxDistance on.
Config.NameplateFadeStart = 2500     -- cm
Config.NameplateMaxDistance = 8000   -- cm
Config.NameplateFarOpacity = 0.6
-- Players behind walls (one line trace per player, a few times per second):
-- "dim" = show the name dimmed (NameplateOccludedOpacity), true = hide it,
-- false = no wall test.
Config.NameplateOcclusion = "dim"
Config.NameplateOccludedOpacity = 0.45

-- Waypoints in the 3D view: each waypoint's number and distance float over its
-- spot, on top of walls (hidden while the map is open). Without an Employee
-- Locator (Config.MapNeedsLocator) only the number is shown.
Config.WaypointsIn3D = true
-- "engine" (default): drawn by the engine, pinned to the spot, no lag;
-- "overlay": placed by the mod about 30 times per second (used automatically
-- if "engine" fails).
Config.WaypointMarkerMode = "engine"
Config.WaypointMarkerScale = 1.0     -- font size multiplier
Config.WaypointMarkerHeight = 60     -- cm above the saved spot (about head height)
Config.WaypointFloorHint = 300       -- cm: further above / below than this adds "up" / "down"

-- How often the marker is refreshed while the map is open (milliseconds).
Config.UpdateIntervalMs = 33

-- Log frames that stall this long or longer (ms) to UE4SS.log, with the time
-- the mod itself took in them ("hitch: ~80 ms frame (mod 2 ms; area ...)").
Config.HitchLogMs = 50

-- Log once a minute how long the mod's tasks took (runs, mean and max ms).
Config.LogTimings = true

-- Build the facility map's widgets ahead, a little each frame after a world
-- loads, so the first opening does not stall. false = build on first open.
Config.WorldMapPrebuild = true

-- Fix the stall when walking into or out of some areas (Cascade Labs next to the Pens):
-- those levels are flagged as lighting scenarios, so showing or hiding them rebuilds
-- all rendering at once. The mod clears the flag (no visual change: the game has no
-- built lighting). false = leave the game as it is.
Config.FixLightingScenarioLevels = true

-- Diagnostic: log the game's sky light changes on area switches (UE4SS.log, "sky ...").
Config.LogSkyLight = false

-- UMG host: UE4SS Lua cannot create a native UUserWidget (the class is
-- abstract), so we instantiate this tiny game widget blueprint (an empty
-- AbioticWidget containing one Spacer) and swap its root for our own canvas.
Config.HostWidget = "/Game/Blueprints/Widgets/Trading/W_TraderItem_Entry_Blank.W_TraderItem_Entry_Blank_C"
-- Disc used to draw the position markers (teardrop: disc + pointed tip).
Config.MarkerTexture = "/Game/Textures/GUI/Icons/icon_objective_circle.icon_objective_circle"

-- Map pamphlet rows, from the game's DT_MapPamphlets data table (FJournalMap
-- row names and sector names). Picking one up reveals its sector.
Config.Maps = {
    { Row = "Map_Office1",   Name = "Office Sector - Level 1" },
    { Row = "Map_Office2",   Name = "Office Sector - Level 2" },
    { Row = "Map_Office3",   Name = "Office Sector - Level 3" },
    { Row = "Map_MF",        Name = "Manufacturing West" },
    { Row = "Map_Pens",      Name = "Cascade Labs - Wildlife Pens" },
    { Row = "Map_Lab",       Name = "Cascade Labs - Primary Containment" },
    { Row = "Map_Security",  Name = "Defense Sector" },
    { Row = "Map_Dam",       Name = "Hydroplant / Cascade Reservoir" },
    { Row = "Map_Reactors",  Name = "Cascade Reactors" },
    { Row = "Map_Residence", Name = "The Residences" },
}

-- Which map belongs to the streamed level the player is standing in.
-- Matched in order against the level package name (/Game/Maps/<Level>) of the
-- floor under the player; first prefix that matches wins.
Config.LevelToMap = {
    { "Facility_Office1",     "Map_Office1" },
    { "Facility_Office2",     "Map_Office2" },
    { "Facility_Office3",     "Map_Office3" },
    { "Facility_MF",          "Map_MF" },        -- MFWest, MFHQ, MFFoundry, MFMines, MFMaggot
    { "Facility_Pens",        "Map_Pens" },
    { "Facility_Labs",        "Map_Lab" },       -- Labs, Labs_Adjustment, Labs_Control
    { "Facility_Containment", "Map_Lab" },
    { "Facility_Security",    "Map_Security" },
    { "Facility_Dam",         "Map_Dam" },       -- Dam, Dam_Central/_Hydroplant/_Lower/_Waterfall
    { "Facility_Reservoir",   "Map_Dam" },
    { "Facility_Plant",       "Map_Reactors" },
    { "Facility_Residence",   "Map_Residence" },
}

-- Engine settings set when the game starts. They spread the loading of the next
-- area over more frames, so walking between areas hitches less; an area may
-- appear a moment later. (The game drops these from Engine.ini.)
-- false keeps the game's own values.
Config.EngineSettings = {
    { "s.AsyncLoadingTimeLimit", 3 },                       -- game: 5 ms per frame
    { "s.PriorityAsyncLoadingExtraTime", 2 },               -- game: 15 ms extra
    { "s.LevelStreamingActorsUpdateTimeLimit", 2 },         -- game: 5 ms
    { "s.PriorityLevelStreamingActorsUpdateExtraTime", 0 }, -- game: 5 ms extra
    { "s.LevelStreamingComponentsRegistrationGranularity", 2 },   -- game: 10
    { "s.LevelStreamingComponentsUnregistrationGranularity", 2 }, -- game: 5
    { "s.UnregisterComponentsTimeLimit", 0.5 },             -- game: 1 ms
    { "s.ForceGCAfterLevelStreamedOut", 0 },                -- game: 1 (full GC after each area unloads)
}

return Config
