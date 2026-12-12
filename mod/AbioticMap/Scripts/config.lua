-- AbioticMap configuration. Edit and restart the game (or hot-reload UE4SS mods).
local Config = {}

-- Hotkeys (names from UE4SS's Key table, e.g. "M", "F8", "PAGE_UP").
Config.Keys = {
    Toggle      = "M",        -- show / hide the map overlay
    NextMap     = "PAGE_DOWN",-- while open: browse to the next found map
    PrevMap     = "PAGE_UP",  -- while open: browse to the previous found map
    FollowMe    = "HOME",     -- while open: jump back to the sector you are in
    Overview    = "O",        -- while open: switch facility map <-> paper map of the sector
    Nameplates  = "F7",       -- show / hide other players' names above their heads
    Calibrate   = "F8",       -- while open: toggle calibration mode
    Record      = "RETURN",   -- calibration: record "I am standing here" point
    ClearPoints = "DEL",      -- calibration: delete this map's points; facility map: remove the nearest waypoint (Ctrl: all)
    Waypoint    = "P",        -- facility map: add a waypoint at the view centre (you, unless panned)
    Debug       = "F9",       -- with Ctrl: write diagnostics to UE4SS.log
}

-- Fog of war: only show a sector's map once its paper map (pamphlet) has been
-- picked up. The game records picked-up maps in
-- Abiotic_CharacterProgressionComponent_C.CurrentMaps (the Journal's map tab).
Config.RequireMapItem = true

-- Facility map: one seamless, north-up map of the whole facility drawn from
-- the level geometry (worldmap/*.png). It opens first; O switches to the
-- game's paper map of your sector. PgUp/PgDn zoom, arrows pan, Home recentres.
Config.WorldMap = true
Config.DefaultView = "world"       -- "world" or "sector" (paper map)
-- Which areas it shows: "visited" = sectors whose map you found plus levels
-- you have walked through (saved in visited.lua); "found" = found maps only;
-- "all" = everything.
Config.WorldMapReveal = "visited"
Config.WorldMapSpan = 12000         -- initial zoom: world units (cm) across the map
Config.MouseWheelZoom = true        -- wheel zooms the open map (flips paper maps); your hotbar slot is put back
Config.WorldMapTram = true          -- draw tram tracks and stations near revealed areas
Config.WorldMapButtons = true       -- mark weather stop, vehicle and cart recall buttons in revealed areas
Config.WorldMapKeypads = true       -- mark keypads (clearance class and the Keypad Hacker that opens them) in revealed areas
Config.WorldMapButtonLabelSpan = 9000  -- recall and keypad names show when the view is this narrow or less (weather names always)
-- Your bed (respawn point) on the facility map, with its distance. Its last
-- seen spot is remembered in bed.lua, so it shows from anywhere.
Config.WorldMapBed = true
Config.BedIcon = "/Game/Textures/GUI/Icons/icon_bed.icon_bed"

-- Overlay layout. The map keeps the textures' 2:1 aspect and is fitted to the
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

-- Other players: an arrow and name per other player in the sector being shown.
Config.ShowOtherPlayers = true
Config.OtherPlayerColor = { R = 0.25, G = 1.0, B = 0.55, A = 1.0 }
-- Pager rule: "both" = you and the other player must carry a pager item,
-- "self" = only you, "off" = always show other players.
Config.RequirePager = "both"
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

-- How often the marker is refreshed while the map is open (milliseconds).
Config.UpdateIntervalMs = 33

-- UMG host: UE4SS Lua cannot create a native UUserWidget (the class is
-- abstract), so we instantiate this tiny game widget blueprint (an empty
-- AbioticWidget containing one Spacer) and swap its root for our own canvas.
Config.HostWidget = "/Game/Blueprints/Widgets/Trading/W_TraderItem_Entry_Blank.W_TraderItem_Entry_Blank_C"
-- Disc used to draw the position markers (teardrop: disc + pointed tip).
Config.MarkerTexture = "/Game/Textures/GUI/Icons/icon_objective_circle.icon_objective_circle"

-- Map pamphlet rows, from the game's DT_MapPamphlets data table (FJournalMap:
-- Sector, AssociatedLevel, MapImage). Texture paths are the game's own assets,
-- loaded at runtime; no image files are shipped.
Config.Maps = {
    { Row = "Map_Office1",   Name = "Office Sector - Level 1",      Texture = "/Game/Models/Environment/Facility/T_Office1_Map.T_Office1_Map" },
    { Row = "Map_Office2",   Name = "Office Sector - Level 2",      Texture = "/Game/Models/Environment/Facility/T_Office2_Map.T_Office2_Map" },
    { Row = "Map_Office3",   Name = "Office Sector - Level 3",      Texture = "/Game/Models/Environment/Facility/T_Office3_Map.T_Office3_Map" },
    { Row = "Map_MF",        Name = "Manufacturing West",           Texture = "/Game/Models/Environment/Facility/Map_MF.Map_MF" },
    { Row = "Map_Pens",      Name = "Cascade Labs - Wildlife Pens", Texture = "/Game/Models/Environment/Facility/Map_Pens.Map_Pens" },
    { Row = "Map_Lab",       Name = "Cascade Labs - Primary Containment", Texture = "/Game/Models/Environment/Facility/Map_Labs.Map_Labs" },
    { Row = "Map_Security",  Name = "Defense Sector",               Texture = "/Game/Models/Environment/Facility/Map_Security.Map_Security" },
    { Row = "Map_Dam",       Name = "Hydroplant / Cascade Reservoir", Texture = "/Game/Models/Environment/Facility/Map_Dam.Map_Dam" },
    { Row = "Map_Reactors",  Name = "Cascade Reactors",             Texture = "/Game/Models/Environment/Facility/Map_Reactor.Map_Reactor" },
    { Row = "Map_Residence", Name = "The Residences",               Texture = "/Game/Models/Environment/Facility/Map_ResidenceTerribleMap.Map_ResidenceTerribleMap" },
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

-- Map texture pixel space used by calibration points (all game maps are 1024x512).
Config.TextureSize = { X = 1024, Y = 512 }

return Config
