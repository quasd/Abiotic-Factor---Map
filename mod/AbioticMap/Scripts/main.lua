-- AbioticMap: in-game sector map overlay for Abiotic Factor (UE4SS Lua mod).
--
-- * Draws a UMG overlay: the game's own sector map texture + a player arrow.
-- * Fog of war: a sector's map is only shown once its paper map was picked up
--   (Abiotic_CharacterProgressionComponent_C.CurrentMaps, replicated to clients).
-- * Current sector = streamed level of the floor under the player.
-- * World -> map transform per sector comes from calibration points
--   (calibration_defaults.lua + calibration_user.lua written in calibration mode).

local Config = require("config")
local Calib = require("calib")
local Labels = require("labels")
local WV = require("worldview")

local TAG = "[AbioticMap] "
local function Log(fmt, ...)
    local ok, msg = pcall(string.format, fmt, ...)
    print(TAG .. (ok and msg or tostring(fmt)) .. "\n")
end

------------------------------------------------------------------------------
-- Paths and calibration data
------------------------------------------------------------------------------
local ScriptDir = (debug.getinfo(1, "S").source or ""):gsub("^@", ""):match("^(.*)[/\\][^/\\]*$") or "."
local ModDir = ScriptDir:match("^(.*)[/\\]Scripts$") or (ScriptDir .. "/..")
local UserCalibPath = ModDir .. "/calibration_user.lua"

local function LoadTableFile(path)
    local chunk = loadfile(path)
    if not chunk then return {} end
    local ok, t = pcall(chunk)
    if ok and type(t) == "table" then return t end
    Log("could not read %s: %s", path, tostring(t))
    return {}
end

local DefaultPoints = LoadTableFile(ScriptDir .. "/calibration_defaults.lua")

-- Facility map: one seamless map drawn offline from level geometry
-- (tools/render_world_map.py): PNG layers in <mod>/worldmap, placement in
-- Scripts/worldmap.lua. Levels are revealed by found maps or by visiting them.
local WorldMap = LoadTableFile(ScriptDir .. "/worldmap.lua")
local WorldLayers = WorldMap.layers or {}
local WorldMapDir = ModDir .. "/worldmap/"
local VisitedPath = ModDir .. "/visited.lua"
local Visited = LoadTableFile(VisitedPath)
-- Tram tracks and stations (tools/tram_lines.py), drawn over the layers.
local TramLines = LoadTableFile(ScriptDir .. "/tramlines.lua")
local TRAM_COLOR = { R = 1, G = 0.72, B = 0.15, A = 0.9 }
local TRAM_MARGIN = 1500   -- track this close to a revealed level's box is shown
-- Useful buttons (tools/map_buttons.py): weather stop, vehicle and cart recall.
local Buttons = LoadTableFile(ScriptDir .. "/buttons.lua")
local BUTTON_COLOR = {
    weather = { R = 0.35, G = 0.85, B = 1, A = 1 },
    vehicle = { R = 0.75, G = 0.95, B = 0.45, A = 1 },
    cart = { R = 0.75, G = 0.95, B = 0.45, A = 1 },
    keypad = { R = 1, G = 0.45, B = 0.3, A = 1 },
}
local WEATHER_NAMES = { RadLeak = "Radiation leak", Fog = "Fog", Blackout = "Blackout",
    ColdSnap = "Cold snap", Spores = "Spores", BlackFog = "Black fog" }
local function ButtonLabel(b)
    if b.kind == "weather" then
        return "Ends " .. (WEATHER_NAMES[b.weather] or b.weather or "weather")
    end
    if b.kind == "keypad" then
        -- opens with its code, or a Keypad Hacker of its class (class 6: the Gatekey)
        local c = b.class or 1
        local item = c >= 6 and "Gatekey" or (c == 1 and "Hacker" or ("Hacker T" .. c))
        return string.format("Class %d (%s)", c, item)
    end
    return b.kind == "cart" and "Cart recall" or "Vehicle recall"
end
-- Personal waypoints (P on the facility map), saved in <mod>/waypoints.lua.
local WaypointsPath = ModDir .. "/waypoints.lua"
local Waypoints = {}
for _, wp in ipairs(LoadTableFile(WaypointsPath)) do
    if type(wp) == "table" and tonumber(wp.u) and tonumber(wp.v) then
        Waypoints[#Waypoints + 1] = { u = tonumber(wp.u), v = tonumber(wp.v), z = tonumber(wp.z) }
    end
end
local MAX_WAYPOINTS = 50
local WAYPOINT_COLOR = { R = 1, G = 0.35, B = 0.85, A = 1 }
-- Your bed (respawn point). Its last seen spot is kept per world in
-- <mod>/bed.lua, so it shows while its area is not loaded.
local Bed = {
    path = ModDir .. "/bed.lua",
    spots = {},             -- world key -> { x, y, z }
    color = { R = 1, G = 0.82, B = 0.35, A = 1 },
    class = "Deployed_Furniture_Bed_ParentBP_C",
    key = nil, n = 0,
}
for key, b in pairs(LoadTableFile(Bed.path)) do
    if type(key) == "string" and type(b) == "table" and tonumber(b.x) and tonumber(b.y) then
        Bed.spots[key] = { x = tonumber(b.x), y = tonumber(b.y), z = tonumber(b.z) or 0 }
    end
end
local function ButtonKindOn(kind)
    if kind == "keypad" then return Config.WorldMapKeypads ~= false end
    return Config.WorldMapButtons ~= false
end
local function WorldOn() return Config.WorldMap ~= false and #WorldLayers > 0 end
local UserPoints = LoadTableFile(UserCalibPath)
local Transforms = {}

-- Shipped defaults (calibration_defaults.lua, fitted offline) are the base.
-- One user point shifts the default onto it; two or more replace it.
local function RebuildTransform(row)
    local pts = UserPoints[row]
    local def = DefaultPoints[row] and Calib.Solve(DefaultPoints[row]) or nil
    if pts and #pts >= 2 then
        Transforms[row] = Calib.Solve(pts)
    elseif pts and #pts == 1 and def then
        Transforms[row] = Calib.Shift(def, pts[1])
    else
        Transforms[row] = def
    end
end

local MapsByRow, MapOrder = {}, {}
local RowByLower = {}   -- FNames compare case-insensitively: "map_office1" == "Map_Office1"
for i, m in ipairs(Config.Maps) do
    MapsByRow[m.Row] = m
    RowByLower[m.Row:lower()] = m.Row
    MapOrder[i] = m.Row
    RebuildTransform(m.Row)
end

local function SaveUserPoints()
    local f, err = io.open(UserCalibPath, "w")
    if not f then
        Log("cannot write %s: %s", UserCalibPath, tostring(err))
        return false
    end
    f:write(Calib.Serialize(UserPoints))
    f:close()
    Log("calibration saved to %s", UserCalibPath)
    return true
end

------------------------------------------------------------------------------
-- Small UE helpers
------------------------------------------------------------------------------
local function Valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v
end

local function Find(path)
    local o = StaticFindObject(path)
    if Valid(o) then return o end
    return nil
end

-- Find an asset, loading it if necessary. Must run on the game thread.
local function FindOrLoad(objectPath)
    local o = Find(objectPath)
    if o then return o end
    local pkg = objectPath:match("^([^%.]+)")
    for _, p in ipairs({ objectPath, pkg }) do
        local ok, res = pcall(LoadAsset, p)
        if ok and Valid(res) and res:GetFullName():find(objectPath, 1, true) then return res end
        o = Find(objectPath)
        if o then return o end
    end
    return nil
end

local function ToStr(v)
    if v == nil then return nil end
    if type(v) == "string" then return v end
    local ok, s = pcall(function() return v:ToString() end)
    if ok and type(s) == "string" then return s end
    ok, s = pcall(function() return v.RowName:ToString() end)
    if ok and type(s) == "string" then return s end
    return nil
end

local function SameObject(a, b)
    if not Valid(a) or not Valid(b) then return false end
    return a:GetAddress() == b:GetAddress()
end

------------------------------------------------------------------------------
-- Game state readers
------------------------------------------------------------------------------
local State = {
    visible = false,
    widget = nil, ui = nil,
    follow = true,          -- show the sector the player is in
    viewRow = nil,          -- map browsed manually (follow == false)
    shownRow = nil, shownOwned = nil,
    detectedRow = nil, level = nil,
    owned = {}, ownedKnown = false,
    calibrating = false, cursorU = 512, cursorV = 256,
    tick = 0, loopStarted = false, refreshQueued = false,
    pc = nil,
    others = {}, otherRows = {}, selfPager = false,
    overview = false,       -- all calibrated sectors in world position
    world = nil,            -- facility map view (nil: Config.DefaultView decides)
    worldSpan = nil,        -- facility map zoom: world units across the map width
    panU = 0, panV = 0,     -- facility map pan from the player (world units)
}

-- Nameplates over other players' heads (a second, separate overlay widget).
local Plates = {
    on = Config.ShowNameplates ~= false,
    widget = nil, ui = nil, hidden = false,
    tick = 0, queued = false,
    info = {},              -- per pawn address: alpha, occluded
    engine = nil,           -- ProjectWorldLocationToScreen usable? (nil = untested)
    traceOk = true,
    tags = {},              -- per pawn address: engine-drawn name tag (see CreateTag)
    tagsOk = nil,           -- engine-drawn tags usable? (nil = untested, false = overlay)
}

local function GetLocalPC()
    if Valid(State.pc) then return State.pc end
    -- A cached controller that went invalid means a new world was loaded (main menu,
    -- save, server travel). Detected by polling: UE4SS's LoadMap hook crashes this game,
    -- so RegisterLoadMapPostHook is not used (see docs/NOTES.md).
    if State.pc ~= nil then State.worldChanged = true end
    State.pc = nil
    local pcs = FindAllOf("PlayerController")
    if pcs then
        for _, pc in ipairs(pcs) do
            if Valid(pc) then
                local ok, isLocal = pcall(function() return pc:IsLocalController() end)
                if ok and isLocal then
                    State.pc = pc
                    return pc
                end
            end
        end
    end
    return nil
end

local function GetPawn()
    local pc = GetLocalPC()
    if not pc then return nil end
    local pawn = pc.Pawn
    if Valid(pawn) then return pawn end
    return nil
end

local ProgressionClassPath = "/Game/Blueprints/Characters/Abiotic_CharacterProgressionComponent.Abiotic_CharacterProgressionComponent_C"

local function GetProgressionComponent(pawn)
    local cls = Find(ProgressionClassPath)
    if cls then
        local ok, c = pcall(function() return pawn:GetComponentByClass(cls) end)
        if ok and Valid(c) then return c end
    end
    -- Fallback: any progression component owned by our pawn / controller / player state.
    local pc = GetLocalPC()
    local ps = pc and pc.PlayerState or nil
    local all = FindAllOf("Abiotic_CharacterProgressionComponent_C")
    if all then
        for _, c in ipairs(all) do
            if Valid(c) then
                local owner = c:GetOwner()
                if SameObject(owner, pawn) or SameObject(owner, pc) or SameObject(owner, ps) then return c end
            end
        end
    end
    return nil
end

-- Returns set of owned map row names, and whether the list could be read at all.
local function ReadOwnedMaps(pawn)
    local owned = {}
    local comp = GetProgressionComponent(pawn)
    if not comp then return owned, false end
    local ok = pcall(function()
        comp.CurrentMaps:ForEach(function(_, elem)
            local s = ToStr(elem:get())
            if s then owned[RowByLower[s:lower()] or s] = true end
        end)
    end)
    return owned, ok
end

-- "/Game/Maps/Facility_Office1.Facility_Office1:PersistentLevel.X" -> "Facility_Office1"
local function LevelOf(obj)
    if not Valid(obj) then return nil end
    local full = obj:GetFullName()
    local pkg = full:match(" (/[^%.:]+)[%.:]")
    if not pkg then return nil, full end
    local lvl = pkg:match("([^/]+)$")
    lvl = lvl:gsub("_LevelInstance_%d+$", "")
    return lvl, full
end

local function FloorObject(pawn)
    local obj
    pcall(function()
        local hit = pawn.CharacterMovement.CurrentFloor.HitResult
        obj = hit.Component:Get()
        if not Valid(obj) then obj = hit.HitObjectHandle.ReferenceObject:Get() end
    end)
    if Valid(obj) then return obj, "floor" end

    -- Fallback (falling, swimming, ladders): trace straight down.
    local KSL = Find("/Script/Engine.Default__KismetSystemLibrary")
    if not KSL then return nil end
    local loc = pawn:K2_GetActorLocation()
    local hit = {}
    local col = { R = 0, G = 0, B = 0, A = 0 }
    local ok, wasHit = pcall(function()
        return KSL:LineTraceSingle(pawn, { X = loc.X, Y = loc.Y, Z = loc.Z },
            { X = loc.X, Y = loc.Y, Z = loc.Z - 5000.0 }, 0, false, {}, 0, hit, true, col, col, 0.0)
    end)
    if ok and wasHit then
        pcall(function() obj = hit.HitObjectHandle.ReferenceObject:Get() end)
        if not Valid(obj) then pcall(function() obj = hit.Component:Get() end) end
        if Valid(obj) then return obj, "trace" end
    end
    return nil
end

local function RowForLevel(level)
    for _, pair in ipairs(Config.LevelToMap) do
        if level:sub(1, #pair[1]) == pair[1] then return pair[2] end
    end
    return nil
end

local function DetectSector(pawn)
    local obj = FloorObject(pawn)
    local level = LevelOf(obj)
    if level then
        State.level = level
        -- facility map level: the persistent level is split into parts
        State.worldLevel = level
        if level == "Facility" then
            local loc = pawn:K2_GetActorLocation()
            local u, v = WV.ToMap(loc.X, loc.Y)
            local i = WV.PartAt(WorldLayers, WorldMap.uu, u, v, loc.Z)
            if i then State.worldLevel = WorldLayers[i].level end
        end
        local row = RowForLevel(level)
        if row then
            State.detectedRow = row
        elseif level ~= "Facility" then
            -- A known sub-level without a map (vignettes, Fusion, ...). The
            -- persistent "Facility" level holds connecting geometry: keep last.
            State.detectedRow = nil
        end
    end
    return State.detectedRow
end

------------------------------------------------------------------------------
-- Other players and pagers
------------------------------------------------------------------------------
-- The game has no pager item: every GATE employee carries a pager, and two
-- items detect them ("detects the pagers of nearby GATE employees"): the
-- Employee Locator trinket (row trinket_friendfinder) and the Employee Locator Watch. Config.PagerItems
-- lists the item rows that count as "having a pager".
local PagerSet = {}
for _, r in ipairs(Config.PagerItems or {}) do PagerSet[r:lower()] = true end

-- Row name of an inventory slot (FAbioticInventoryItemSlot), or nil if empty.
local function SlotRow(slot)
    for _, f in ipairs({ "ItemDataTable", "ItemRowHandle", "ItemDataRow" }) do
        local ok, s = pcall(function() return slot[f].RowName:ToString() end)
        if ok and type(s) == "string" and s ~= "" and s ~= "None" then return s end
    end
    return nil
end

-- Item rows in a character's inventories, and whether any inventory was readable.
local function InventoryRows(pawn)
    local rows, readable = {}, false
    for _, prop in ipairs(Config.PagerInventories or {}) do
        pcall(function()
            local inv = pawn[prop]
            if not Valid(inv) then return end
            inv.CurrentInventory:ForEach(function(_, elem)
                readable = true
                local r = SlotRow(elem:get())
                if r then rows[#rows + 1] = r end
            end)
        end)
    end
    return rows, readable
end

local function HasPager(pawn)
    for _, r in ipairs((InventoryRows(pawn))) do
        if PagerSet[r:lower()] then return true end
    end
    return false
end

local function PlayerName(pawn)
    local name
    pcall(function() name = pawn.PlayerState:GetPlayerName():ToString() end)
    if type(name) ~= "string" or name == "" then
        pcall(function() name = pawn.PlayerState.PlayerNamePrivate:ToString() end)
    end
    if type(name) ~= "string" or name == "" then return "Player" end
    if utf8.len(name) and utf8.len(name) > 20 then name = name:sub(1, utf8.offset(name, 21) - 1) .. "..." end
    return name
end

-- Sector of any character; the persistent "Facility" level keeps the last one.
local function SectorOfPawn(pawn, prev)
    local level = LevelOf((FloorObject(pawn)))
    if not level then return prev end
    local row = RowForLevel(level)
    if row then return row end
    if level == "Facility" then return prev end
    return nil
end

-- Refresh the list of other player characters (polled, not every frame).
local function UpdateOthers(localPawn)
    State.selfPager = HasPager(localPawn)
    local others, rows = {}, {}
    if Config.ShowOtherPlayers then
        local prev = State.otherRows or {}
        for _, p in ipairs(FindAllOf("Abiotic_PlayerCharacter_C") or {}) do
            if Valid(p) and not SameObject(p, localPawn) and not p:GetFullName():find("Default__", 1, true) then
                local addr = p:GetAddress()
                rows[addr] = SectorOfPawn(p, prev[addr])
                local half = 88
                pcall(function() half = p.CapsuleComponent:GetScaledCapsuleHalfHeight() end)
                if type(half) ~= "number" or half <= 0 then half = 88 end
                others[#others + 1] = { pawn = p, row = rows[addr], name = PlayerName(p), pager = HasPager(p),
                                        headZ = half + 25 }
            end
        end
    end
    State.others, State.otherRows = others, rows
end

-- Bed ------------------------------------------------------------------------
function Bed.Save()
    local f, err = io.open(Bed.path, "w")
    if not f then
        Log("cannot write %s: %s", Bed.path, tostring(err))
        return
    end
    f:write("-- Last seen spot of your bed, per world (world location, cm). Delete to forget.\nreturn {\n")
    local keys = {}
    for key in pairs(Bed.spots) do keys[#keys + 1] = key end
    table.sort(keys)
    for _, key in ipairs(keys) do
        local b = Bed.spots[key]
        f:write(string.format("    [%q] = { x = %.0f, y = %.0f, z = %.0f },\n", key, b.x, b.y, b.z))
    end
    f:write("}\n")
    f:close()
end

-- Which world we are in: the world save name when we host (or play alone);
-- a client cannot see the host's save name, so all servers share "server".
function Bed.WorldKey(pc)
    local host = false
    pcall(function() host = pc:HasAuthority() == true end)
    if not host then return "server" end
    local name
    pcall(function()
        local GS = Find("/Script/Engine.Default__GameplayStatics")
        name = ToStr(GS:GetGameInstance(pc).ActiveWorldSaveName)
    end)
    if type(name) == "string" and name ~= "" then return "world:" .. name end
    return "local"
end

-- Your bed actor if it is loaded. With scan, beds are searched for one you
-- own when CurrentBed is empty; the second result says whether any bed was seen.
function Bed.Own(pawn, scan)
    local bed
    pcall(function() bed = pawn.CurrentBed end)
    if Valid(bed) then return bed, true end
    if not scan then return nil, false end
    local ps, me = nil, PlayerName(pawn)
    pcall(function() ps = pawn.PlayerState end)
    local seen = false
    for _, b in ipairs(FindAllOf(Bed.class) or {}) do
        if Valid(b) and not b:GetFullName():find("Default__", 1, true) then
            seen = true
            local owner, last
            pcall(function() owner = b.BedOwnerPlayerState end)
            if Valid(owner) then
                if Valid(ps) and SameObject(owner, ps) then return b, true end
            else
                pcall(function() last = ToStr(b.BedOwnerLastPlayerName) end)
                if last and last == me and me ~= "Player" then return b, true end
            end
        end
    end
    return nil, seen
end

-- Note where your bed is. Forget it when you stand near its spot (its area is
-- loaded), beds are visible, and none of them is yours: it was removed.
function Bed.Update(pawn, scan)
    if Config.WorldMapBed == false then return end
    local pc = GetLocalPC()
    if not pc then return end
    local key = Bed.WorldKey(pc)
    Bed.key = key
    Bed.n = Bed.n + 1
    local bed, seen = Bed.Own(pawn, scan or Bed.n % 5 == 1)
    local cur = Bed.spots[key]
    if bed then
        local l = bed:K2_GetActorLocation()
        if not cur or (cur.x - l.X) ^ 2 + (cur.y - l.Y) ^ 2 + (cur.z - l.Z) ^ 2 > 50 ^ 2 then
            Bed.spots[key] = { x = l.X, y = l.Y, z = l.Z }
            Bed.Save()
            Log("bed: at %.0f, %.0f, %.0f (%s)", l.X, l.Y, l.Z, key)
        end
    elseif seen and cur then
        local l = pawn:K2_GetActorLocation()
        if (cur.x - l.X) ^ 2 + (cur.y - l.Y) ^ 2 < 3000 ^ 2 and math.abs(cur.z - l.Z) < 600 then
            Bed.spots[key] = nil
            Bed.Save()
            Log("bed: not found at its spot any more, forgotten (%s)", key)
        end
    end
end

-- Pager rule: "both" = we and they need a pager, "self" = only we, "off" = always.
local function OtherVisible(o)
    local mode = Config.RequirePager or "both"
    if mode == "off" then return true end
    if not State.selfPager then return false end
    return mode == "self" or o.pager
end

------------------------------------------------------------------------------
-- Overlay widget
------------------------------------------------------------------------------
local VIS_COLLAPSED, VIS_HIT_TEST_INVISIBLE = 1, 3
local CLIP_TO_BOUNDS = 1
local JUSTIFY_LEFT, JUSTIFY_CENTER = 0, 1

-- Palette taken from the game's GatePal PDA (Textures/GUI/Journal/journal_pda_bg):
-- charcoal bezel, green screen, pale grey-blue lettering. UMG colours are linear.
local Style = {
    Bezel  = { R = 0.022, G = 0.024, B = 0.031, A = 0.97 },
    Screen = { R = 0.050, G = 0.170, B = 0.125, A = 1.0 },
    Rule   = { R = 0.110, G = 0.320, B = 0.240, A = 1.0 },
    Title  = { R = 0.800, G = 0.820, B = 0.900, A = 1.0 },
    Text   = { R = 0.560, G = 0.600, B = 0.680, A = 1.0 },
    Shadow = { R = 0, G = 0, B = 0, A = 0.7 },
    Locked = { R = 0.012, G = 0.014, B = 0.018, A = 0.92 },
    Lit    = { R = 1, G = 1, B = 1, A = 1 },
}

local function NewWidget(classPath, outer)
    local cls = Find(classPath)
    if not cls then error("class not found: " .. classPath) end
    local w = StaticConstructObject(cls, outer)
    if not Valid(w) then error("StaticConstructObject failed for " .. classPath) end
    return w
end

-- Every child is anchored at the screen centre; positions are offsets from it.
local function Place(canvas, child, z, alx, aly)
    local slot = canvas:AddChildToCanvas(child)
    slot:SetZOrder(z or 0)
    slot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
    slot:SetAlignment({ X = alx or 0.5, Y = aly or 0.5 })
    return slot
end

local function SetText(tb, s)
    pcall(function() tb:SetText(FText(s)) end)
end

local function Show(w, on)
    if Valid(w) then w:SetVisibility(on and VIS_HIT_TEST_INVISIBLE or VIS_COLLAPSED) end
end

local function Clamp(x, lo, hi) return math.max(lo, math.min(hi, x)) end

-- Viewport size in pixels and the DPI scale (pixels per Slate unit).
-- Falls back to 1080p at scale 1.
local function ViewportInfo(pc)
    local WLL = Find("/Script/UMG.Default__WidgetLayoutLibrary")
    local w, h, scale
    if WLL and pc then
        pcall(function()
            local v = WLL:GetViewportSize(pc)
            w, h = v.X, v.Y
        end)
        pcall(function() scale = WLL:GetViewportScale(pc) end)
    end
    if type(w) ~= "number" or type(h) ~= "number" or w < 64 or h < 64 then w, h, scale = 1920, 1080, 1 end
    if type(scale) ~= "number" or scale <= 0.05 then scale = 1 end
    return w, h, scale
end

-- Viewport size in Slate units (pixels / DPI scale).
local function ViewportSlateSize(pc)
    local w, h, scale = ViewportInfo(pc)
    return w / scale, h / scale
end

-- UMG font sizes are points at 96 DPI: one point is 4/3 Slate units. Text
-- metrics below are estimates for texgyreadventor (glyphs ~0.55 em wide,
-- lines ~1.3 em tall) and keep a margin so text never touches its box.
local PT = 4 / 3
local GLYPH_W, LINE_H = 0.55, 1.3

-- Pure layout maths, all in Slate units relative to the screen centre.
-- The panel (bezel) holds a header with the sector name, the 2:1 map screen,
-- and a padded two-line footer. It is fitted inside the viewport minus a safe
-- margin, and kept above the bottom HotbarReserve so the hotbar stays visible.
local function ComputeLayout(vw, vh)
    local short = math.min(vw, vh)
    local L = { vw = vw, vh = vh }
    L.margin = Clamp(short * Config.SafeMargin, 8, 96)
    L.bottom = math.max(L.margin, vh * Config.HotbarReserve)
    L.pad = Clamp(short * 0.012, 4, 16)
    L.titleSize = math.floor(Clamp(short * 0.020, 11, 24))
    L.textSize = math.floor(Clamp(short * 0.0125, 8, 14))
    L.headerH = math.ceil(L.titleSize * PT * LINE_H) + L.pad
    L.lineH = math.ceil(L.textSize * PT * LINE_H)
    L.statusH = L.lineH * 2
    L.footerH = L.statusH + 2 * L.pad          -- padding above and below the text
    local availW = vw - 2 * L.margin - 2 * L.pad
    local availH = vh - L.margin - L.bottom - L.pad - L.headerH - L.footerH
    L.mapW = math.max(64, math.min(availW, 2 * availH) * Config.MapScale)
    L.mapH = L.mapW / 2
    L.statusW = L.mapW - 2 * L.pad
    L.panelW = L.mapW + 2 * L.pad
    L.panelH = L.pad + L.headerH + L.mapH + L.footerH
    L.panelY = (L.margin - L.bottom) / 2        -- centred in the free band
    local top = L.panelY - L.panelH / 2
    L.titleY = top + L.pad + (L.headerH - L.pad) / 2
    L.mapY = top + L.pad + L.headerH + L.mapH / 2
    L.footerY = L.mapY + L.mapH / 2 + L.footerH / 2
    L.marker = Clamp(L.mapH * 0.07, 20, Config.MarkerSize)
    L.dot = Clamp(L.mapH * 0.014, 5, 12)
    L.cursor = Clamp(L.mapH * 0.04, 14, 32)
    return L
end

-- Largest font size (<= maxSize) at which every line of s fits in width.
local function FitTextSize(s, width, maxSize)
    local longest = 1
    for line in (s .. "\n"):gmatch("(.-)\n") do longest = math.max(longest, utf8.len(line) or #line) end
    return math.max(6, math.min(maxSize, math.floor(width / (longest * GLYPH_W * PT))))
end

local function MapSize()
    local L = State.layout
    if L then return L.mapW, L.mapH end
    return 1000, 500
end

local function TexToSlot(u, v)
    local W, H = MapSize()
    local cy = State.layout and State.layout.mapY or 0
    return -W / 2 + u / Config.TextureSize.X * W, cy - H / 2 + v / Config.TextureSize.Y * H
end

local GameFont
local function Font()
    if not Valid(GameFont) then GameFont = FindOrLoad(Config.Font) end
    return GameFont
end

-- Text styling. How UE4SS converts FSlateFontInfo / FSlateColor arguments is
-- not certain for this game, so several ways are tried in order and the first
-- one that takes effect (checked by reading the property back) is kept for
-- the session and logged. If no way works, the text keeps the default font
-- (24 pt) and is drawn smaller with a render scale instead (TextScale).
local DEFAULT_FONT_SIZE = 24
local TextScale = {}        -- TextBlock address -> render scale (fallback only)
local StyleWay = { font = nil, color = nil }

local function FontSizeIs(tb, size)
    local ok, cur = pcall(function() return tb.Font.Size end)
    if not ok or type(cur) ~= "number" then return true end   -- cannot read back: trust the call
    return math.abs(cur - size) < 0.01
end

local OUTLINE_COLOR = { R = 0, G = 0, B = 0, A = 0.85 }
local FONT_WAYS = {
    { "table", function(tb, font, face, size, outline)
        local f = { FontObject = font, TypefaceFontName = face, Size = size, LetterSpacing = 0, SkewAmount = 0 }
        if outline then f.OutlineSettings = { OutlineSize = outline, OutlineColor = OUTLINE_COLOR } end
        tb:SetFont(f)
    end },
    { "property copy", function(tb, font, face, size, outline)
        local f = tb.Font
        if font then f.FontObject = font end
        f.TypefaceFontName = face
        f.Size = size
        if outline then
            f.OutlineSettings.OutlineSize = outline
            f.OutlineSettings.OutlineColor = OUTLINE_COLOR
        end
        tb:SetFont(f)
    end },
    { "size only", function(tb, font, face, size)
        local f = tb.Font
        f.Size = size
        tb:SetFont(f)
    end },
}

local function SetFontSize(tb, size, bold, outline)
    if outline and (outline <= 0 or StyleWay.outline == false) then outline = nil end
    local font, face = Font(), FName(bold and "Bold" or "Default")
    if StyleWay.font ~= "scale" then
        for _, way in ipairs(FONT_WAYS) do
            if StyleWay.font == nil or StyleWay.font == way[1] then
                local ok, err = pcall(way[2], tb, font, face, size, outline)
                if outline and not (ok and FontSizeIs(tb, size)) then
                    -- the outline is optional: drop it for the session if it breaks the font call
                    StyleWay.outline = false
                    Log("text: outline not applied (%s), names keep the shadow only", ok and "size not applied" or tostring(err))
                    outline = nil
                    ok, err = pcall(way[2], tb, font, face, size)
                end
                if ok and FontSizeIs(tb, size) then
                    if StyleWay.font == nil then StyleWay.font = way[1]; Log("text: font set via %s", way[1]) end
                    TextScale[tb:GetAddress()] = nil
                    return
                end
                if StyleWay.font == nil then Log("text: font via %s failed: %s", way[1], ok and "size not applied" or tostring(err)) end
                if StyleWay.font == way[1] then break end   -- the chosen way failed this time: fall back for this text
            end
        end
        if StyleWay.font == nil then
            StyleWay.font = "scale"
            Log("text: SetFont unusable, scaling the default %d pt font instead", DEFAULT_FONT_SIZE)
        end
    end
    local k = size / DEFAULT_FONT_SIZE
    TextScale[tb:GetAddress()] = k
    pcall(function() tb:SetRenderScale({ X = k, Y = k }) end)
end

local function SetTextColor(tb, color)
    local ways = {
        { "table", function() tb:SetColorAndOpacity({ SpecifiedColor = color, ColorUseRule = 0 }) end },
        { "property copy", function()
            local c = tb.ColorAndOpacity
            c.SpecifiedColor = color
            tb:SetColorAndOpacity(c)
        end },
    }
    for _, way in ipairs(ways) do
        if StyleWay.color == nil or StyleWay.color == way[1] then
            local ok, err = pcall(way[2])
            if ok then
                if StyleWay.color == nil then StyleWay.color = way[1]; Log("text: colour set via %s", way[1]) end
                return
            end
            if StyleWay.color == nil then Log("text: colour via %s failed: %s", way[1], tostring(err)) end
        end
    end
    if StyleWay.color == nil then StyleWay.color = "none"; Log("text: colour cannot be set; text stays white") end
end

-- Scale of a TextBlock drawn with the render-scale fallback (1 otherwise).
local function TextScaleOf(tb)
    local ok, addr = pcall(function() return tb:GetAddress() end)
    return ok and TextScale[addr] or 1
end

local function StyleText(tb, size, bold, color, justify)
    SetFontSize(tb, size, bold)
    SetTextColor(tb, color)
    pcall(function() tb:SetShadowOffset({ X = 1, Y = 1 }) end)
    pcall(function() tb:SetShadowColorAndOpacity(Style.Shadow) end)
    pcall(function() tb:SetJustification(justify or JUSTIFY_CENTER) end)
    pcall(function() tb:SetClipping(CLIP_TO_BOUNDS) end)
end

-- Name tags: bold, dark outline (shadow as well, in case the outline is not
-- applied), and no clipping so the outline is not cut at the text box.
local function StylePlate(tb, size)
    SetFontSize(tb, size, true, Config.NameplateOutline or 1)
    SetTextColor(tb, Config.NameplateColor or Config.OtherPlayerColor)
    pcall(function() tb:SetShadowOffset({ X = 1, Y = 1 }) end)
    pcall(function() tb:SetShadowColorAndOpacity(Style.Shadow) end)
    pcall(function() tb:SetJustification(JUSTIFY_CENTER) end)
    pcall(function() tb:SetClipping(0) end)
end

local function SetBox(slot, w, h, x, y)
    slot:SetAutoSize(false)
    slot:SetSize({ X = w, Y = h })
    slot:SetPosition({ X = x or 0, Y = y or 0 })
end

local function SetWrap(tb, width)
    pcall(function() tb:SetAutoWrapText(true) end)
    pcall(function() tb.WrapTextAt = width / TextScaleOf(tb) end)
end

-- Box for a TextBlock; with the render-scale fallback the layout box is
-- enlarged by 1/scale so that the scaled text fills exactly w x h.
local function SetTextBox(slot, tb, w, h, x, y)
    local k = TextScaleOf(tb)
    SetBox(slot, w / k, h / k, x, y)
end

-- Position marker: a teardrop (disc plus a 45-degree square whose corner is
-- the tip) in three layers: dark outline, white ring, colour. Drawn from the
-- game's disc icon and plain boxes so it stays sharp at any size. The tip
-- points up inside its canvas; rotate the canvas by heading + 90.
local MARKER_LAYERS = { { r = 0.30, color = { R = 0.004, G = 0.004, B = 0.006, A = 1 } },
                        { r = 0.26, color = { R = 1, G = 1, B = 1, A = 1 } },
                        { r = 0.20 } }
local DISC_FILL = 58 / 64     -- the disc covers 58 of the texture's 64 pixels
local function BuildMarker(tree, canvas, color)
    local disc = FindOrLoad(Config.MarkerTexture)
    local parts = {}
    for i, layer in ipairs(MARKER_LAYERS) do
        local c = layer.color or color
        local sq = NewWidget("/Script/UMG.Image", tree)
        sq:SetColorAndOpacity(c)
        sq:SetRenderTransformAngle(45)
        local d = NewWidget("/Script/UMG.Image", tree)
        if disc then d:SetBrushFromTexture(disc, false) end
        d:SetColorAndOpacity(c)
        parts[i] = { r = layer.r, sqSlot = Place(canvas, sq, 2 * i), discSlot = Place(canvas, d, 2 * i + 1) }
    end
    return parts
end

-- Size the marker canvas (slot) to s and lay out its layers.
local function SizeMarker(slot, parts, s)
    slot:SetSize({ X = s, Y = s })
    for _, p in ipairs(parts) do
        local r = p.r * s
        p.discSlot:SetSize({ X = 2 * r / DISC_FILL, Y = 2 * r / DISC_FILL })
        p.discSlot:SetPosition({ X = 0, Y = 0 })
        p.sqSlot:SetSize({ X = r, Y = r })
        p.sqSlot:SetPosition({ X = 0, Y = -r / math.sqrt(2) })
    end
end

-- Sizes, positions and fonts; re-run when the viewport size / DPI changes.
local function ApplyLayout(ui, L)
    SetBox(ui.panelSlot, L.panelW, L.panelH, 0, L.panelY)
    SetBox(ui.screenSlot, L.mapW + 4, L.mapH + 4, 0, L.mapY)
    SetBox(ui.ruleSlot, L.mapW, math.max(1, math.floor(L.pad / 4)), 0, L.mapY - L.mapH / 2 - L.pad / 2)
    SetBox(ui.mapSlot, L.mapW, L.mapH, 0, L.mapY)
    local inner = L.mapW * 0.8
    StyleText(ui.unknown, L.titleSize, false, Style.Title)
    SetTextBox(ui.unknownSlot, ui.unknown, inner, L.mapH * 0.6, 0, L.mapY)
    SetWrap(ui.unknown, inner)
    for _, d in ipairs(ui.dots) do d.slot:SetSize({ X = L.dot, Y = L.dot }) end
    local thick = math.max(2, math.floor(L.cursor / 10))
    ui.cursorHSlot:SetSize({ X = L.cursor, Y = thick })
    ui.cursorVSlot:SetSize({ X = thick, Y = L.cursor })
    SizeMarker(ui.markerSlot, ui.markerParts, L.marker)
    StyleText(ui.title, L.titleSize, true, Style.Title)
    SetTextBox(ui.titleSlot, ui.title, L.mapW, L.headerH, 0, L.titleY)
    for _, pl in ipairs(ui.players) do
        SizeMarker(pl.slot, pl.parts, L.marker * 0.85)
        pl.labelSlot:SetAutoSize(true)
        pl.size = nil   -- restyled by the next DrawPlayer
    end
    L.labelSize = math.floor(Clamp(L.textSize * 0.9, 7, 12))
    L.labelMaxW = L.mapW * 0.22
    SetTextBox(ui.statusSlot, ui.status, L.statusW, L.statusH, 0, L.footerY)
    SetWrap(ui.status, L.statusW)
    if ui.world then
        SetBox(ui.world.clipSlot, L.mapW, L.mapH, 0, L.mapY)
        for _, lb in ipairs(ui.world.labels) do lb.size = nil end   -- restyle labels on the next refresh
    end
    ui.statusText, ui.statusSize = nil, nil   -- restyle on the next SetStatus
end

-- Status text: shrink the font when a line would not fit the footer width.
local function SetStatus(ui, s)
    if s == ui.statusText then return end
    ui.statusText = s
    local L = State.layout
    local size = L and FitTextSize(s, L.statusW, L.textSize) or 12
    if size ~= ui.statusSize then
        ui.statusSize = size
        StyleText(ui.status, size, false, Style.Text)
        if L then
            SetTextBox(ui.statusSlot, ui.status, L.statusW, L.statusH, 0, L.footerY)
            SetWrap(ui.status, L.statusW)
        end
    end
    SetText(ui.status, s)
end

local MAX_DOTS = 8

local MAX_PLAYERS = 8

-- An instance of the host widget with its root replaced by an empty canvas.
-- A fresh host widget and its tree (root not set yet).
local function NewHost()
    local pc = GetLocalPC()
    if not pc then return nil, "no local PlayerController yet" end
    local hostClass = FindOrLoad(Config.HostWidget)
    if not hostClass then return nil, "host widget class not found: " .. Config.HostWidget end
    local WBL = Find("/Script/UMG.Default__WidgetBlueprintLibrary")
    if not WBL then return nil, "WidgetBlueprintLibrary not found" end

    local widget = WBL:Create(pc, hostClass, pc)
    if not Valid(widget) then return nil, "WidgetBlueprintLibrary:Create failed" end
    local tree = widget.WidgetTree
    if not Valid(tree) then return nil, "host widget has no WidgetTree" end
    return widget, tree
end

local function CreateHost()
    local widget, tree = NewHost()
    if not widget then return nil, tree end
    local root = NewWidget("/Script/UMG.CanvasPanel", tree)
    tree.RootWidget = root
    return widget, tree, root
end

local function BuildOverlay()
    local widget, tree, root = CreateHost()
    if not widget then return nil, tree end

    local ui = {}
    ui.root, ui.tree = root, tree

    -- Dim the game behind the map.
    ui.bg = NewWidget("/Script/UMG.Image", tree)
    ui.bg:SetColorAndOpacity({ R = 0, G = 0, B = 0, A = Config.BackgroundOpacity })
    local s = ui.root:AddChildToCanvas(ui.bg)
    s:SetAnchors({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 1, Y = 1 } })
    s:SetOffsets({ Left = 0, Top = 0, Right = 0, Bottom = 0 })

    -- PDA-style bezel, green screen rim (also the "unknown map" background)
    -- and a thin rule under the header.
    ui.panel = NewWidget("/Script/UMG.Image", tree)
    ui.panel:SetColorAndOpacity(Style.Bezel)
    ui.panelSlot = Place(ui.root, ui.panel, 1)
    ui.screen = NewWidget("/Script/UMG.Image", tree)
    ui.screen:SetColorAndOpacity(Style.Screen)
    ui.screenSlot = Place(ui.root, ui.screen, 2)
    ui.rule = NewWidget("/Script/UMG.Image", tree)
    ui.rule:SetColorAndOpacity(Style.Rule)
    ui.ruleSlot = Place(ui.root, ui.rule, 2)

    ui.map = NewWidget("/Script/UMG.Image", tree)
    ui.mapSlot = Place(ui.root, ui.map, 3)

    ui.unknown = NewWidget("/Script/UMG.TextBlock", tree)
    ui.unknownSlot = Place(ui.root, ui.unknown, 4)

    ui.dots = {}
    for i = 1, MAX_DOTS do
        local d = NewWidget("/Script/UMG.Image", tree)
        d:SetColorAndOpacity({ R = 0.1, G = 0.9, B = 1.0, A = 1 })
        ui.dots[i] = { w = d, slot = Place(ui.root, d, 5) }
    end

    ui.cursorH = NewWidget("/Script/UMG.Image", tree)
    ui.cursorV = NewWidget("/Script/UMG.Image", tree)
    for _, c in ipairs({ ui.cursorH, ui.cursorV }) do c:SetColorAndOpacity({ R = 1, G = 0.9, B = 0, A = 1 }) end
    ui.cursorHSlot = Place(ui.root, ui.cursorH, 6)
    ui.cursorVSlot = Place(ui.root, ui.cursorV, 6)

    -- Markers are small canvases (filled at the end, see BuildMarker) rotated as a whole.
    ui.marker = NewWidget("/Script/UMG.CanvasPanel", tree)
    ui.markerSlot = Place(ui.root, ui.marker, 7)

    ui.title = NewWidget("/Script/UMG.TextBlock", tree)
    ui.titleSlot = Place(ui.root, ui.title, 8)

    ui.status = NewWidget("/Script/UMG.TextBlock", tree)
    ui.statusSlot = Place(ui.root, ui.status, 8)

    -- Other players: arrow + name label each (pool, hidden when unused).
    ui.players = {}
    for i = 1, MAX_PLAYERS do
        local m = NewWidget("/Script/UMG.CanvasPanel", tree)
        local label = NewWidget("/Script/UMG.TextBlock", tree)
        ui.players[i] = { marker = m, slot = Place(ui.root, m, 7), label = label,
                          labelSlot = Place(ui.root, label, 7) }
        Show(m, false); Show(label, false)
    end

    -- Overview: frame + fill + name per sector (in Config.Maps order).
    ui.sectors = {}
    for i, row in ipairs(MapOrder) do
        local sec = { row = row }
        sec.frame = NewWidget("/Script/UMG.Image", tree)
        sec.frame:SetColorAndOpacity(Style.Rule)
        sec.frameSlot = Place(ui.root, sec.frame, 2)
        sec.fill = NewWidget("/Script/UMG.Image", tree)
        sec.fill:SetColorAndOpacity(Style.Locked)
        sec.fillSlot = Place(ui.root, sec.fill, 3)
        sec.label = NewWidget("/Script/UMG.TextBlock", tree)
        sec.labelSlot = Place(ui.root, sec.label, 6)
        SetText(sec.label, MapsByRow[row].Name)
        for _, w in ipairs({ sec.frame, sec.fill, sec.label }) do Show(w, false) end
        ui.sectors[i] = sec
    end

    ui.markerParts = BuildMarker(tree, ui.marker, Config.MarkerColor)
    for _, pl in ipairs(ui.players) do pl.parts = BuildMarker(tree, pl.marker, Config.OtherPlayerColor) end

    -- Nothing in the overlay takes input; the game keeps the mouse and keys.
    widget:SetVisibility(VIS_HIT_TEST_INVISIBLE)
    return widget, ui
end

-- Recompute the layout when the viewport size or DPI scale changed.
local function UpdateLayout(force)
    local vw, vh = ViewportSlateSize(GetLocalPC())
    local L = State.layout
    if not force and L and math.abs(L.vw - vw) < 0.5 and math.abs(L.vh - vh) < 0.5 then return end
    State.layout = ComputeLayout(vw, vh)
    if State.ui then ApplyLayout(State.ui, State.layout) end
end

local function EnsureOverlay()
    if Valid(State.widget) and State.ui and Valid(State.ui.root) then return true end
    State.widget, State.ui, State.shownRow, State.shownOwned = nil, nil, nil, nil
    State.widgetHidden = false
    local ok, w, uiOrErr = pcall(BuildOverlay)
    if not ok then
        Log("overlay build error: %s", tostring(w))
        return false
    end
    if not w then
        Log("overlay not built: %s", tostring(uiOrErr))
        return false
    end
    State.widget, State.ui = w, uiOrErr
    -- Styled and laid out before it goes on screen, so the Slate widgets are
    -- built with the final fonts even where a later SetFont would not apply.
    UpdateLayout(true)
    w:AddToViewport(60)
    Log("overlay created")
    return true
end

local TexCache = {}
local WorldTex, WorldTexFailed = {}, {}   -- facility map layer textures by index
local function MapTexture(row)
    local m = MapsByRow[row]
    if not m then return nil end
    local t = TexCache[row]
    if Valid(t) then return t end
    t = FindOrLoad(m.Texture)
    if not t then Log("map texture not found: %s", m.Texture) end
    TexCache[row] = t
    return t
end

------------------------------------------------------------------------------
-- Per-frame refresh (game thread)
------------------------------------------------------------------------------
local function OwnedRows()
    local rows = {}
    for _, row in ipairs(MapOrder) do
        if not Config.RequireMapItem or State.owned[row] then rows[#rows + 1] = row end
    end
    return rows
end

local function CurrentViewRow()
    if State.follow then return State.detectedRow end
    return State.viewRow
end

local function IsRevealed(row)
    return row ~= nil and (not Config.RequireMapItem or State.owned[row] == true)
end

local function ShowRow(ui, row)
    local revealed = IsRevealed(row)
    if row == State.shownRow and revealed == State.shownOwned then return end
    State.shownRow, State.shownOwned = row, revealed
    local m = row and MapsByRow[row]
    local tex = revealed and MapTexture(row) or nil
    if tex then ui.map:SetBrushFromTexture(tex, false) end
    Show(ui.map, tex ~= nil)
    Show(ui.unknown, tex == nil)
    if not row then
        SetText(ui.title, "Unknown area")
        SetText(ui.unknown, "No sector map covers this area.")
    elseif not revealed then
        SetText(ui.title, m.Name)
        SetText(ui.unknown, "You have not found the map of this sector yet.\nPick up its paper map to reveal it.")
    elseif not tex then
        SetText(ui.title, m.Name)
        SetText(ui.unknown, "Map texture could not be loaded (see UE4SS.log).")
    else
        SetText(ui.title, m.Name)
    end
end

local function UpdateDots(ui, row)
    local pts = (row and State.calibrating) and (UserPoints[row] or {}) or {}
    for i = 1, MAX_DOTS do
        local p = pts[i]
        if p then
            local x, y = TexToSlot(p.u, p.v)
            ui.dots[i].slot:SetPosition({ X = x, Y = y })
        end
        Show(ui.dots[i].w, p ~= nil)
    end
end

-- Draw other player i at slot offset x,y with an on-screen heading (degrees).
-- The name label is placed afterwards by ShowPlayers, once all markers are known.
local function DrawPlayer(ui, i, o, x, y, heading)
    local pl = ui.players[i]
    local L = State.layout
    pl.slot:SetPosition({ X = x, Y = y })
    pl.marker:SetRenderTransformAngle(heading + 90)   -- the marker tip points up
    pl.x, pl.y = x, y
    local size = L and Labels.FitSize(o.name, L.labelMaxW, L.labelSize, 7) or 10
    if pl.size ~= size then
        pl.size = size
        StyleText(pl.label, size, true, Config.OtherPlayerColor)
    end
    if pl.name ~= o.name then pl.name = o.name; SetText(pl.label, o.name) end
    pl.w, pl.h = Labels.Size(o.name, size)
end

-- Show the first n player markers and place their names next to them so that
-- no label covers another label or any marker, keeping labels on the map.
-- selfX/selfY: the local player's marker (an obstacle) or nil.
local function ShowPlayers(ui, n, selfX, selfY)
    for i, pl in ipairs(ui.players) do
        Show(pl.marker, i <= n)
        Show(pl.label, i <= n)
    end
    local L = State.layout
    if n == 0 or not L then return end
    local ms = L.marker * 0.85
    local obstacles, items = {}, {}
    if selfX then obstacles[1] = Labels.Box(selfX, selfY, L.marker) end
    for i = 1, n do
        local pl = ui.players[i]
        obstacles[#obstacles + 1] = Labels.Box(pl.x, pl.y, ms)
        items[i] = { x = pl.x, y = pl.y, w = pl.w, h = pl.h, r = ms / 2 }
    end
    local bounds = { -L.mapW / 2, L.mapY - L.mapH / 2, L.mapW / 2, L.mapY + L.mapH / 2 }
    for i, p in ipairs(Labels.Place(items, { obstacles = obstacles, bounds = bounds })) do
        ui.players[i].labelSlot:SetPosition({ X = p.x, Y = p.y })
    end
end

local function OtherYaw(o)
    local yaw = 0
    pcall(function() yaw = o.pawn:K2_GetActorRotation().Yaw end)
    return yaw
end

local function ControlYaw()
    local yaw = 0
    local pc = GetLocalPC()
    pcall(function() yaw = pc:GetControlRotation().Yaw end)
    return yaw
end

------------------------------------------------------------------------------
-- Overview: every calibrated sector at its world position
------------------------------------------------------------------------------
-- World points are rotated into the orientation of the first calibrated map
-- (its texture is drawn unrotated) and fitted, keeping proportions, into the
-- same screen area as the single map. Uncalibrated sectors are left out.
local function ComputeOverview(L)
    local ref
    for _, row in ipairs(MapOrder) do if Transforms[row] then ref = Transforms[row]; break end end
    if not ref or not L then return nil end
    local qr, qi = ref.ar / ref.scale, ref.ai / ref.scale
    local TX, TY = Config.TextureSize.X, Config.TextureSize.Y
    local minx, miny, maxx, maxy = math.huge, math.huge, -math.huge, -math.huge
    local sectors, missing = {}, 0
    for _, row in ipairs(MapOrder) do
        local t = Transforms[row]
        if t then
            for _, c in ipairs({ { 0, 0 }, { TX, 0 }, { TX, TY }, { 0, TY } }) do
                local x, y = Calib.TexToWorld(t, c[1], c[2])
                local px, py = x * qr - y * qi, x * qi + y * qr
                minx, maxx = math.min(minx, px), math.max(maxx, px)
                miny, maxy = math.min(miny, py), math.max(maxy, py)
            end
            local x, y = Calib.TexToWorld(t, TX / 2, TY / 2)
            sectors[row] = { cx = x * qr - y * qi, cy = x * qi + y * qr,
                             w = TX / t.scale, h = TY / t.scale, angle = ref.angle - t.angle }
        else
            missing = missing + 1
        end
    end
    local areaW, areaH = L.mapW - 2 * L.pad, L.mapH - 2 * L.pad
    local k = math.min(areaW / math.max(maxx - minx, 1e-3), areaH / math.max(maxy - miny, 1e-3))
    return { ref = ref, qr = qr, qi = qi, k = k, ox = (minx + maxx) / 2, oy = (miny + maxy) / 2,
             y0 = L.mapY, areaW = areaW, areaH = areaH, sectors = sectors, missing = missing }
end

-- World X,Y -> overview slot offset, and whether it lies inside the area.
local function OverviewPos(G, x, y)
    local px, py = x * G.qr - y * G.qi, x * G.qi + y * G.qr
    local sx, sy = (px - G.ox) * G.k, (py - G.oy) * G.k
    local inside = math.abs(sx) <= G.areaW / 2 and math.abs(sy) <= G.areaH / 2
    sx = Clamp(sx, -G.areaW / 2, G.areaW / 2)
    sy = Clamp(sy, -G.areaH / 2, G.areaH / 2)
    return sx, G.y0 + sy, inside
end

local function HideSectors(ui)
    for _, sec in ipairs(ui.sectors) do
        for _, w in ipairs({ sec.frame, sec.fill, sec.label }) do Show(w, false) end
    end
end

-- Place the sector images (on entering the overview and every poll).
local function ApplyOverview(ui, G, currentRow)
    local L = State.layout
    local bw = math.max(1, math.floor(L.pad / 4))
    for _, sec in ipairs(ui.sectors) do
        local g = G and G.sectors[sec.row]
        if g then
            local x, y = (g.cx - G.ox) * G.k, G.y0 + (g.cy - G.oy) * G.k
            local w, h = g.w * G.k, g.h * G.k
            local top = sec.row == currentRow
            SetBox(sec.frameSlot, w + 2 * bw, h + 2 * bw, x, y)
            SetBox(sec.fillSlot, w, h, x, y)
            sec.frameSlot:SetZOrder(top and 4 or 2)
            sec.fillSlot:SetZOrder(top and 5 or 3)
            sec.frame:SetRenderTransformAngle(g.angle)
            sec.fill:SetRenderTransformAngle(g.angle)
            local found = IsRevealed(sec.row)
            local tex = found and MapTexture(sec.row) or nil
            if tex and not sec.lit then
                sec.fill:SetBrushFromTexture(tex, false)
                sec.fill:SetColorAndOpacity(Style.Lit)
                sec.lit = true
            end
            Show(sec.frame, true)
            Show(sec.fill, true)
            -- Name inside the sector box (wrapped, clipped); hidden when too small.
            StyleText(sec.label, L.textSize, true, sec.lit and Style.Title or Style.Text)
            SetTextBox(sec.labelSlot, sec.label, w * 0.9, math.min(h * 0.9, L.lineH * 2), x, y)
            SetWrap(sec.label, w * 0.9)
            Show(sec.label, w >= 48 and h >= L.lineH and not sec.lit)
        else
            for _, wdg in ipairs({ sec.frame, sec.fill, sec.label }) do Show(wdg, false) end
        end
    end
end

local KEY_LABELS = { PAGE_UP = "PgUp", PAGE_DOWN = "PgDn", HOME = "Home", END = "End", RETURN = "Enter",
    DEL = "Del", INSERT = "Ins", ESCAPE = "Esc", SPACE = "Space", BACKSPACE = "Bksp" }
local function KeyLabel(k) return KEY_LABELS[k] or k end

local function ResetWorldState()
    if Valid(State.widget) then pcall(function() State.widget:RemoveFromParent() end) end
    State.widget, State.ui = nil, nil
    State.shownRow, State.shownOwned, State.detectedRow, State.level = nil, nil, nil, nil
    State.worldLevel = nil
    State.owned, State.ownedKnown = {}, false
    State.calibrating = false
    State.tick = 0
    State.layout = nil
    TexCache = {}
    WorldTex, WorldTexFailed = {}, {}
    State.others, State.otherRows, State.selfPager = {}, {}, false
    if Valid(Plates.widget) then pcall(function() Plates.widget:RemoveFromParent() end) end
    Plates.widget, Plates.ui, Plates.hidden, Plates.info = nil, nil, false, {}
    Plates.tags = {}
end

local function RefreshOverview(ui, pawn)
    local L = State.layout
    if not ui.overviewOn or State.tick % 15 == 1 or ui.overviewLayout ~= L then
        ui.overviewOn, ui.overviewLayout = true, L
        State.overviewGeo = ComputeOverview(L)
        ApplyOverview(ui, State.overviewGeo, State.detectedRow)
        State.shownRow, State.shownOwned = false, nil   -- sector view re-applies on return
        Show(ui.map, false)
        Show(ui.unknown, State.overviewGeo == nil)
        if not State.overviewGeo then
            SetText(ui.unknown, "No sector is calibrated yet.\nCalibrate sectors in the sector view ("
                .. KeyLabel(Config.Keys.Calibrate) .. ").")
        end
        SetText(ui.title, "Facility overview")
        for _, d in ipairs(ui.dots) do Show(d.w, false) end
        Show(ui.cursorH, false)
        Show(ui.cursorV, false)
    end
    local G = State.overviewGeo

    local markerShown, shownPlayers = false, 0
    State.selfX, State.selfY = nil, nil
    if G then
        local loc = pawn:K2_GetActorLocation()
        local x, y, inside = OverviewPos(G, loc.X, loc.Y)
        ui.markerSlot:SetPosition({ X = x, Y = y })
        State.selfX, State.selfY = x, y
        ui.marker:SetRenderTransformAngle(Calib.HeadingOnMap(G.ref, ControlYaw()) + 90)
        ui.marker:SetRenderOpacity(inside and 1.0 or 0.4)
        markerShown = true
        for _, o in ipairs(State.others) do
            if shownPlayers >= MAX_PLAYERS then break end
            if Valid(o.pawn) and OtherVisible(o) then
                local ol = o.pawn:K2_GetActorLocation()
                local ox, oy, oin = OverviewPos(G, ol.X, ol.Y)
                if oin then
                    shownPlayers = shownPlayers + 1
                    DrawPlayer(ui, shownPlayers, o, ox, oy, Calib.HeadingOnMap(G.ref, OtherYaw(o)))
                end
            end
        end
    end
    Show(ui.marker, markerShown)
    ShowPlayers(ui, shownPlayers, State.selfX, State.selfY)

    local state = string.format("%d of %d maps found", #OwnedRows(), #MapOrder)
    if G and G.missing > 0 then
        state = state .. string.format("  \u{2022}  %d not calibrated (not shown)", G.missing)
    end
    if shownPlayers > 0 then
        state = state .. string.format("  \u{2022}  %d other player%s", shownPlayers, shownPlayers == 1 and "" or "s")
    end
    SetStatus(ui, state .. "\n" .. string.format("%s sector view   %s here   %s close",
        KeyLabel(Config.Keys.Overview), KeyLabel(Config.Keys.FollowMe), KeyLabel(Config.Keys.Toggle)))
end


------------------------------------------------------------------------------
-- Facility map: the seamless map drawn from level geometry
------------------------------------------------------------------------------
local function SaveVisited()
    local f, err = io.open(VisitedPath, "w")
    if not f then
        Log("cannot write %s: %s", VisitedPath, tostring(err))
        return
    end
    local names = {}
    for k in pairs(Visited) do names[#names + 1] = k end
    table.sort(names)
    f:write("-- Levels you have visited (reveal them on the facility map). Delete to reset.\nreturn {\n")
    for _, k in ipairs(names) do f:write(string.format("    [%q] = true,\n", k)) end
    f:write("}\n")
    f:close()
end

local WorldLevels = {}
for _, l in ipairs(WorldLayers) do WorldLevels[l.level] = true end

-- Remember the level the player stands in (reveals it in "visited" mode).
local function MarkVisited(level)
    if level and WorldLevels[level] and not Visited[level] then
        Visited[level] = true
        Log("facility map: visited %s", level)
        SaveVisited()
    end
end

local LayerByLevel = {}
for _, l in ipairs(WorldLayers) do LayerByLevel[l.level] = l end

local function LayerRevealed(l)
    local mode = Config.WorldMapReveal or "visited"
    if mode == "all" then return true end
    if l.row and IsRevealed(l.row) then return true end
    if mode == "visited" and Visited[l.level] == true then return true end
    -- a part of the persistent level (tunnel, hall) shows with an area it touches
    for _, name in ipairs(l.near or {}) do
        local n = LayerByLevel[name]
        if n and LayerRevealed(n) then return true end
    end
    return false
end

-- Layer PNG loaded at runtime (KismetRenderingLibrary.ImportFileAsTexture2D).
local function WorldTexture(i)
    local t = WorldTex[i]
    if Valid(t) then return t end
    if WorldTexFailed[i] then return nil end
    local path = (WorldMapDir .. WorldLayers[i].file):gsub("/", "\\")
    local krl = Find("/Script/Engine.Default__KismetRenderingLibrary")
    local ok, tex = pcall(function() return krl:ImportFileAsTexture2D(GetLocalPC(), path) end)
    if ok and Valid(tex) then
        WorldTex[i] = tex
        if not State.worldTexLogged then
            State.worldTexLogged = true
            Log("facility map: loaded %s", path)
        end
        return tex
    end
    WorldTexFailed[i] = true
    Log("facility map: could not load %s (%s)", path, ok and "no texture" or tostring(tex))
    return nil
end

-- Widgets: a clipping canvas the size of the map, one image per layer and a
-- name per sector. Built on first use.
local function BuildWorld(ui)
    local tree = ui.tree
    local w = { layers = {}, labels = {} }
    w.clip = NewWidget("/Script/UMG.CanvasPanel", tree)
    w.clipSlot = Place(ui.root, w.clip, 3)
    pcall(function() w.clip:SetClipping(1) end)   -- EWidgetClipping::ClipToBounds
    for i in ipairs(WorldLayers) do
        local img = NewWidget("/Script/UMG.Image", tree)
        w.layers[i] = { img = img, slot = Place(w.clip, img, i) }
        Show(img, false)
    end
    for i, lb in ipairs(WorldMap.labels or {}) do
        local tb = NewWidget("/Script/UMG.TextBlock", tree)
        local slot = Place(w.clip, tb, 1000)
        slot:SetAutoSize(true)
        SetText(tb, MapsByRow[lb.row] and MapsByRow[lb.row].Name or lb.row)
        Show(tb, false)
        w.labels[i] = { tb = tb, slot = slot, row = lb.row, u = lb.u, v = lb.v }
    end
    -- Tram: one tinted strip per track segment (its angle never changes) and a
    -- small diamond per station. Each shows once a level near it is revealed.
    w.tramSegs, w.tramStations = {}, {}
    for _, line in ipairs(TramLines.lines or {}) do
        for j = 1, #line - 3, 2 do
            local u1, v1, u2, v2 = line[j], line[j + 1], line[j + 2], line[j + 3]
            local img = NewWidget("/Script/UMG.Image", tree)
            local slot = Place(w.clip, img, 500)
            img:SetColorAndOpacity(TRAM_COLOR)
            local _, _, _, ang = WV.Segment(u1, v1, u2, v2, 0, 0, 1)
            img:SetRenderTransformAngle(ang)
            Show(img, false)
            w.tramSegs[#w.tramSegs + 1] = { img = img, slot = slot, u1 = u1, v1 = v1, u2 = u2, v2 = v2,
                layers = WV.LayersAt(WorldLayers, WorldMap.uu, (u1 + u2) / 2, (v1 + v2) / 2, TRAM_MARGIN) }
        end
    end
    for _, st in ipairs(TramLines.stations or {}) do
        local img = NewWidget("/Script/UMG.Image", tree)
        local slot = Place(w.clip, img, 501)
        img:SetColorAndOpacity(Style.Lit)
        img:SetRenderTransformAngle(45)
        Show(img, false)
        w.tramStations[#w.tramStations + 1] = { img = img, slot = slot, u = st[1], v = st[2],
            layers = WV.LayersAt(WorldLayers, WorldMap.uu, st[1], st[2], TRAM_MARGIN) }
    end
    -- Buttons: a square marker and a short name beside it.
    w.buttons = {}
    for _, b in ipairs(Buttons) do
        local img = NewWidget("/Script/UMG.Image", tree)
        local slot = Place(w.clip, img, 502)
        img:SetColorAndOpacity(BUTTON_COLOR[b.kind] or Style.Lit)
        Show(img, false)
        local tb = NewWidget("/Script/UMG.TextBlock", tree)
        local tslot = Place(w.clip, tb, 1001, 0, 0.5)
        tslot:SetAutoSize(true)
        SetText(tb, ButtonLabel(b))
        Show(tb, false)
        w.buttons[#w.buttons + 1] = { img = img, slot = slot, tb = tb, tslot = tslot, b = b,
            layers = WV.MarkerLayers(WorldLayers, WorldMap.uu, b) }
    end
    -- Bed: the game's bed icon (a plain square if it cannot be loaded) and a label.
    do
        local img = NewWidget("/Script/UMG.Image", tree)
        local tex = FindOrLoad(Config.BedIcon or "/Game/Textures/GUI/Icons/icon_bed.icon_bed")
        if tex then img:SetBrushFromTexture(tex, false) end
        img:SetColorAndOpacity(Bed.color)
        local slot = Place(w.clip, img, 504)
        Show(img, false)
        local tb = NewWidget("/Script/UMG.TextBlock", tree)
        local tslot = Place(w.clip, tb, 1002, 0, 0.5)
        tslot:SetAutoSize(true)
        Show(tb, false)
        w.bed = { img = img, slot = slot, tb = tb, tslot = tslot }
    end
    -- Waypoints get their widgets on first use (RefreshWorld). A small cross
    -- marks the view centre while panned: that is where P drops a waypoint.
    w.waypoints = {}
    w.cross = {}
    for i, sz in ipairs({ { 14, 2 }, { 2, 14 } }) do
        local img = NewWidget("/Script/UMG.Image", tree)
        local slot = Place(w.clip, img, 1003)
        img:SetColorAndOpacity(WAYPOINT_COLOR)
        slot:SetSize({ X = sz[1], Y = sz[2] })
        slot:SetPosition({ X = 0, Y = 0 })
        Show(img, false)
        w.cross[i] = img
    end
    ui.world = w
    local L = State.layout
    if L then SetBox(w.clipSlot, L.mapW, L.mapH, 0, L.mapY) end
    return w
end

local function HideWorld(ui)
    if ui.world then Show(ui.world.clip, false) end
end

local function WorldSpan()
    local lo, hi = WV.SpanLimits(WorldLayers, WorldMap.uu)
    State.worldSpan = Clamp(State.worldSpan or Config.WorldMapSpan or 12000, lo, hi)
    return State.worldSpan, lo, hi
end

local function RefreshWorld(ui, pawn)
    local L = State.layout
    local w = ui.world or BuildWorld(ui)
    if not ui.worldOn then
        ui.worldOn = true
        State.shownRow, State.shownOwned = false, nil   -- sector view re-applies on return
        Show(ui.map, false)
        Show(ui.unknown, false)
        HideSectors(ui)
        ui.overviewOn = false
        for _, d in ipairs(ui.dots) do Show(d.w, false) end
        Show(ui.cursorH, false)
        Show(ui.cursorV, false)
        Show(w.clip, true)
        SetText(ui.title, "Facility map")
    end
    local uu = WorldMap.uu
    local span = WorldSpan()
    local k = L.mapW / span
    local loc = pawn:K2_GetActorLocation()
    local pu, pv = WV.ToMap(loc.X, loc.Y)
    local cu, cv = pu + State.panU, pv + State.panV
    local halfW, halfH = L.mapW / 2, L.mapH / 2

    local arr = WV.Arrange(WorldLayers, uu, loc.Z, State.worldLevel)
    local shown = 0
    local revealed = {}
    for i, l in ipairs(WorldLayers) do
        revealed[i] = LayerRevealed(l)
        local lw = w.layers[i]
        local x, y, sw, sh = WV.LayerRect(l, uu, cu, cv, k)
        local a = arr[i].alpha
        local onScreen = math.abs(x) - sw / 2 < halfW and math.abs(y) - sh / 2 < halfH
        local tex = (a > 0 and onScreen and revealed[i]) and WorldTexture(i) or nil
        if tex then
            if not lw.lit then
                lw.img:SetBrushFromTexture(tex, false)
                lw.lit = true
            end
            lw.slot:SetSize({ X = sw, Y = sh })
            lw.slot:SetPosition({ X = x, Y = y })
            lw.slot:SetZOrder(arr[i].z)
            if lw.alpha ~= a then
                lw.alpha = a
                lw.img:SetColorAndOpacity({ R = 1, G = 1, B = 1, A = a })
            end
            shown = shown + 1
        end
        Show(lw.img, tex ~= nil)
    end

    -- Tram tracks near revealed levels.
    local tramOn = Config.WorldMapTram ~= false
    local function near(layers)
        for _, i in ipairs(layers) do if revealed[i] then return true end end
        return false
    end
    local th = Clamp(L.mapW * 0.0025, 2, 4)
    for _, sg in ipairs(w.tramSegs) do
        local x, y, len = WV.Segment(sg.u1, sg.v1, sg.u2, sg.v2, cu, cv, k)
        local on = tramOn and math.abs(x) - len / 2 < halfW and math.abs(y) - len / 2 < halfH and near(sg.layers)
        if on then
            sg.slot:SetSize({ X = len + th, Y = th })   -- + th closes the joints
            sg.slot:SetPosition({ X = x, Y = y })
        end
        Show(sg.img, on)
    end
    local ds = Clamp(L.mapW * 0.007, 6, 10)
    for _, st in ipairs(w.tramStations) do
        local x, y = (st.u - cu) * k, (st.v - cv) * k
        local on = tramOn and math.abs(x) < halfW and math.abs(y) < halfH and near(st.layers)
        if on then
            st.slot:SetSize({ X = ds, Y = ds })
            st.slot:SetPosition({ X = x, Y = y })
        end
        Show(st.img, on)
    end

    -- Buttons in revealed levels.
    local size = math.floor(Clamp(L.textSize, 8, 13))
    local bs = Clamp(L.mapW * 0.008, 7, 11)
    local bsize = math.max(size - 2, 8)
    for _, bt in ipairs(w.buttons) do
        local x, y = (bt.b.u - cu) * k, (bt.b.v - cv) * k
        local on = ButtonKindOn(bt.b.kind) and math.abs(x) < halfW and math.abs(y) < halfH and near(bt.layers)
        if on then
            bt.slot:SetSize({ X = bs, Y = bs })
            bt.slot:SetPosition({ X = x, Y = y })
        end
        Show(bt.img, on)
        local label = on and (bt.b.kind == "weather" or span <= (Config.WorldMapButtonLabelSpan or 9000))
            and math.abs(x) < halfW - 80
        if label then
            if bt.size ~= bsize then
                StyleText(bt.tb, bsize, false, BUTTON_COLOR[bt.b.kind] or Style.Lit)
                bt.size = bsize
            end
            bt.tslot:SetPosition({ X = x + bs, Y = y })
        end
        Show(bt.tb, label)
    end

    -- Waypoints: a numbered diamond with its distance. Off-screen ones sit
    -- dimmed at the edge, in their direction.
    local ws = Clamp(L.mapW * 0.009, 8, 12)
    for i, wp in ipairs(Waypoints) do
        local ww = w.waypoints[i]
        if not ww then
            ww = {}
            ww.img = NewWidget("/Script/UMG.Image", ui.tree)
            ww.slot = Place(w.clip, ww.img, 503)
            ww.img:SetColorAndOpacity(WAYPOINT_COLOR)
            ww.img:SetRenderTransformAngle(45)
            ww.tb = NewWidget("/Script/UMG.TextBlock", ui.tree)
            ww.tslot = Place(w.clip, ww.tb, 1002, 0, 0.5)
            ww.tslot:SetAutoSize(true)
            w.waypoints[i] = ww
        end
        local x, y = (wp.u - cu) * k, (wp.v - cv) * k
        local inside = math.abs(x) <= halfW and math.abs(y) <= halfH
        x, y = Clamp(x, -halfW + ws, halfW - ws), Clamp(y, -halfH + ws, halfH - ws)
        ww.slot:SetSize({ X = ws, Y = ws })
        ww.slot:SetPosition({ X = x, Y = y })
        local text = string.format("%d  %.0f m", i, math.sqrt((wp.u - pu) ^ 2 + (wp.v - pv) ^ 2) / 100)
        if ww.text ~= text then SetText(ww.tb, text); ww.text = text end
        if ww.size ~= bsize then StyleText(ww.tb, bsize, true, WAYPOINT_COLOR); ww.size = bsize end
        local left = x > halfW - 90   -- near the right edge: label on the left
        if ww.left ~= left then
            ww.tslot:SetAlignment({ X = left and 1 or 0, Y = 0.5 })
            ww.left = left
        end
        ww.tslot:SetPosition({ X = left and x - ws or x + ws, Y = y })
        local op = inside and 1.0 or 0.5
        if ww.op ~= op then
            ww.img:SetRenderOpacity(op); ww.tb:SetRenderOpacity(op); ww.op = op
        end
        Show(ww.img, true)
        Show(ww.tb, true)
    end
    for i = #Waypoints + 1, #w.waypoints do
        Show(w.waypoints[i].img, false)
        Show(w.waypoints[i].tb, false)
    end
    -- Bed: like a waypoint, kept at the edge when outside the view.
    if State.tick % 30 == 1 then pcall(Bed.Update, pawn, State.tick == 1) end
    local bed = Config.WorldMapBed ~= false and Bed.key and Bed.spots[Bed.key]
    local wb = w.bed
    if bed then
        local bu, bv = WV.ToMap(bed.x, bed.y)
        local bsz = Clamp(L.mapW * 0.016, 14, 22)
        local x, y = (bu - cu) * k, (bv - cv) * k
        local inside = math.abs(x) <= halfW and math.abs(y) <= halfH
        x, y = Clamp(x, -halfW + bsz / 2, halfW - bsz / 2), Clamp(y, -halfH + bsz / 2, halfH - bsz / 2)
        wb.slot:SetSize({ X = bsz, Y = bsz })
        wb.slot:SetPosition({ X = x, Y = y })
        local text = string.format("Bed  %.0f m", math.sqrt((bu - pu) ^ 2 + (bv - pv) ^ 2) / 100)
        if wb.text ~= text then SetText(wb.tb, text); wb.text = text end
        if wb.size ~= bsize then StyleText(wb.tb, bsize, true, Bed.color); wb.size = bsize end
        local left = x > halfW - 90
        if wb.left ~= left then
            wb.tslot:SetAlignment({ X = left and 1 or 0, Y = 0.5 })
            wb.left = left
        end
        wb.tslot:SetPosition({ X = left and x - bsz / 2 - 2 or x + bsz / 2 + 2, Y = y })
        local op = inside and 1.0 or 0.5
        if wb.op ~= op then
            wb.img:SetRenderOpacity(op); wb.tb:SetRenderOpacity(op); wb.op = op
        end
    end
    Show(wb.img, bed and true or false)
    Show(wb.tb, bed and true or false)

    local panned = State.panU ~= 0 or State.panV ~= 0
    Show(w.cross[1], panned)
    Show(w.cross[2], panned)

    -- Sector names at their centre (found sectors only).
    for _, lb in ipairs(w.labels) do
        local x, y = (lb.u - cu) * k, (lb.v - cv) * k
        local on = IsRevealed(lb.row) and math.abs(x) < halfW - 40 and math.abs(y) < halfH - 10
        if on then
            -- styled per label: a label first shown later (pan, zoom, new map) needs it too
            if lb.size ~= size then
                StyleText(lb.tb, size, true, Style.Title)
                lb.size = size
            end
            lb.slot:SetPosition({ X = x, Y = y })
        end
        Show(lb.tb, on)
    end

    -- The player: at the centre unless the view is panned (then clamped, dimmed).
    local mx, my = -State.panU * k, -State.panV * k
    local inside = math.abs(mx) <= halfW and math.abs(my) <= halfH
    mx, my = Clamp(mx, -halfW, halfW), L.mapY + Clamp(my, -halfH, halfH)
    ui.markerSlot:SetPosition({ X = mx, Y = my })
    ui.marker:SetRenderTransformAngle(WV.Heading(ControlYaw()) + 90)
    ui.marker:SetRenderOpacity(inside and 1.0 or 0.4)
    Show(ui.marker, true)
    State.selfX, State.selfY = mx, my

    local shownPlayers = 0
    for _, o in ipairs(State.others) do
        if shownPlayers >= MAX_PLAYERS then break end
        if Valid(o.pawn) and OtherVisible(o) then
            local ol = o.pawn:K2_GetActorLocation()
            local ou, ov = WV.ToMap(ol.X, ol.Y)
            local ox, oy = (ou - cu) * k, (ov - cv) * k
            if math.abs(ox) <= halfW and math.abs(oy) <= halfH then
                shownPlayers = shownPlayers + 1
                DrawPlayer(ui, shownPlayers, o, ox, L.mapY + oy, WV.Heading(OtherYaw(o)))
            end
        end
    end
    ShowPlayers(ui, shownPlayers, State.selfX, State.selfY)

    local K = KeyLabel
    local revealedCount, areaCount = 0, 0   -- streamed levels; persistent-level parts are not counted
    for i, l in ipairs(WorldLayers) do
        if not l.part then
            areaCount = areaCount + 1
            if revealed[i] then revealedCount = revealedCount + 1 end
        end
    end
    local state = string.format("%d of %d areas mapped  \u{2022}  %d of %d maps found  \u{2022}  %.0f m across",
        revealedCount, areaCount, #OwnedRows(), #MapOrder, span / 100)
    if shownPlayers > 0 then
        state = state .. string.format("  \u{2022}  %d other player%s", shownPlayers, shownPlayers == 1 and "" or "s")
    end
    SetStatus(ui, state .. "\n" .. string.format("%s/%s zoom  arrows pan  %s centre  %s waypoint  %s sector map  %s close",
        K(Config.Keys.PrevMap), K(Config.Keys.NextMap), K(Config.Keys.FollowMe), K(Config.Keys.Waypoint or "P"),
        K(Config.Keys.Overview), K(Config.Keys.Toggle)))
end

local function WorldViewActive()
    if not WorldOn() then return false end
    if State.world == nil then State.world = (Config.DefaultView or "world") == "world" end
    return State.world
end

local WheelTick   -- mouse wheel on the map; defined with the actions below
local Wheel = { hooked = {}, tries = 0, ticks = 0 }

local function Refresh()
    State.refreshQueued = false
    if not State.visible then return end
    GetLocalPC()
    if State.worldChanged then
        State.worldChanged = false
        ResetWorldState()
    end
    if not EnsureOverlay() then return end
    if State.widgetHidden then
        State.widgetHidden = false
        State.widget:SetVisibility(VIS_HIT_TEST_INVISIBLE)
        UpdateLayout(false)
    end
    local ui = State.ui
    local pawn = GetPawn()
    if not pawn then
        ShowRow(ui, nil)
        Show(ui.marker, false)
        SetStatus(ui, "No player character.")
        return
    end

    if WheelTick then WheelTick(pawn) end
    State.tick = State.tick + 1
    if State.tick % 15 == 1 then
        UpdateLayout(false)
        State.owned, State.ownedKnown = ReadOwnedMaps(pawn)
        DetectSector(pawn)
        MarkVisited(State.worldLevel)
        UpdateOthers(pawn)
    end

    if WorldViewActive() and not State.calibrating then
        RefreshWorld(ui, pawn)
        return
    end
    if ui.worldOn then
        ui.worldOn = false
        HideWorld(ui)
    end

    if State.overview then
        RefreshOverview(ui, pawn)
        return
    end
    if ui.overviewOn then
        ui.overviewOn = false
        HideSectors(ui)
    end

    local row = CurrentViewRow()
    ShowRow(ui, row)
    local revealed = IsRevealed(row) and Valid(TexCache[row])
    local t = row and Transforms[row] or nil

    local markerShown = false
    State.selfX, State.selfY = nil, nil
    if revealed and t then
        local loc = pawn:K2_GetActorLocation()
        local u, v = Calib.WorldToTex(t, loc.X, loc.Y)
        local inside = u >= 0 and v >= 0 and u <= Config.TextureSize.X and v <= Config.TextureSize.Y
        if inside or row == State.detectedRow then
            local cu = math.max(0, math.min(Config.TextureSize.X, u))
            local cv = math.max(0, math.min(Config.TextureSize.Y, v))
            local x, y = TexToSlot(cu, cv)
            ui.markerSlot:SetPosition({ X = x, Y = y })
            State.selfX, State.selfY = x, y
            -- The arrow texture points left (180 deg on screen).
            ui.marker:SetRenderTransformAngle(Calib.HeadingOnMap(t, ControlYaw()) + 90)
            ui.marker:SetRenderOpacity(inside and 1.0 or 0.4)
            markerShown = true
        end
    end
    Show(ui.marker, markerShown)

    -- Other players in the shown sector, under the pager rule.
    local shownPlayers = 0
    if revealed and t then
        for _, o in ipairs(State.others) do
            if shownPlayers >= MAX_PLAYERS then break end
            if o.row == row and Valid(o.pawn) and OtherVisible(o) then
                local loc = o.pawn:K2_GetActorLocation()
                local u, v = Calib.WorldToTex(t, loc.X, loc.Y)
                if u >= 0 and v >= 0 and u <= Config.TextureSize.X and v <= Config.TextureSize.Y then
                    shownPlayers = shownPlayers + 1
                    local x, y = TexToSlot(u, v)
                    DrawPlayer(ui, shownPlayers, o, x, y, Calib.HeadingOnMap(t, OtherYaw(o)))
                end
            end
        end
    end
    ShowPlayers(ui, shownPlayers, State.selfX, State.selfY)

    local calibOn = State.calibrating and revealed
    Show(ui.cursorH, calibOn)
    Show(ui.cursorV, calibOn)
    if calibOn then
        local x, y = TexToSlot(State.cursorU, State.cursorV)
        ui.cursorHSlot:SetPosition({ X = x, Y = y })
        ui.cursorVSlot:SetPosition({ X = x, Y = y })
    end
    UpdateDots(ui, revealed and row or nil)

    -- Two short lines: state, then key hints (wrapped/clipped to the map width).
    local K = KeyLabel
    local state, hints
    if State.calibrating then
        local n = row and UserPoints[row] and #UserPoints[row] or 0
        local hasDefault = row and DefaultPoints[row] ~= nil
        if n >= 2 then
            state = string.format("Calibration: %d points, fit error %.1f px", n, t and t.rms or 0)
        elseif n == 1 and hasDefault then
            state = "Calibration: 1 point, shifts the automatic fit"
        elseif hasDefault then
            state = "Calibration: automatic fit (1 point shifts it, 2+ replace it)"
        else
            state = string.format("Calibration: %d point%s (need 2)", n, n == 1 and "" or "s")
        end
        hints = string.format("Arrows move (Shift fine, Ctrl fast)   %s record   %s clear   %s done",
            K(Config.Keys.Record), K(Config.Keys.ClearPoints), K(Config.Keys.Calibrate))
        if row ~= State.detectedRow then
            state = "Calibration: you are not in this sector"
            hints = string.format("%s go to your sector   %s done", K(Config.Keys.FollowMe), K(Config.Keys.Calibrate))
        end
    else
        if not State.ownedKnown and Config.RequireMapItem then
            state = "Could not read found maps (see UE4SS.log)"
        elseif revealed and not t then
            state = "Map not calibrated yet"
        else
            state = string.format("%s%d of %d maps found", State.follow and "" or "Browsing  \u{2022}  ", #OwnedRows(), #MapOrder)
            if shownPlayers > 0 then
                state = state .. string.format("  \u{2022}  %d other player%s", shownPlayers, shownPlayers == 1 and "" or "s")
            elseif #State.others > 0 and Config.RequirePager ~= "off" and not State.selfPager then
                state = state .. "  \u{2022}  equip a pager locator to see others"
            end
        end
        hints = string.format("%s/%s browse   %s here   %s overview   %s calibrate   %s close",
            K(Config.Keys.PrevMap), K(Config.Keys.NextMap), K(Config.Keys.FollowMe), K(Config.Keys.Overview),
            K(Config.Keys.Calibrate), K(Config.Keys.Toggle))
    end
    local status = state .. "\n" .. hints
    SetStatus(ui, status)
end

------------------------------------------------------------------------------
-- Nameplates: other players' names above their heads in the 3D view
------------------------------------------------------------------------------
-- Drawn in a second overlay widget while the map is closed. Each head is
-- projected to the screen with PlayerController.ProjectWorldLocationToScreen
-- (camera maths as a fallback); names behind the camera are hidden, names
-- behind walls fade out (one Visibility line trace per player, a few times a
-- second), and every name fades with distance. Shown for everyone by default;
-- with Config.NameplatesIgnorePager = false the map markers' pager rule applies.
local function PlateVisible(o)
    if Config.NameplatesIgnorePager then return true end
    return OtherVisible(o)
end

local function ShowTag(tag, on)
    if tag.shown == on then return end
    tag.shown = on
    pcall(function() Show(tag.tb, on) end)
end

local function HidePlates()
    if Valid(Plates.widget) and not Plates.hidden then
        pcall(function() Plates.widget:SetVisibility(VIS_COLLAPSED) end)
        Plates.hidden = true
    end
    for _, tag in pairs(Plates.tags) do ShowTag(tag, false) end
end

-- Engine-drawn name tag: a screen-space WidgetComponent attached to the other
-- player's capsule at head height. The engine projects it every frame, so the
-- name follows the player without lag; Lua only sets text, size and opacity.
local WIDGET_SPACE_SCREEN = 1
local function CreateTag(o)
    local cls = Find("/Script/UMG.WidgetComponent")
    if not cls then error("WidgetComponent class not found") end
    local widget, tree = NewHost()
    if not widget then error(tree) end
    local tb = NewWidget("/Script/UMG.TextBlock", tree)
    tree.RootWidget = tb
    local comp = o.pawn:AddComponentByClass(cls, false, {
        Translation = { X = 0, Y = 0, Z = o.headZ or 113 },
        Rotation = { X = 0, Y = 0, Z = 0, W = 1 },
        Scale3D = { X = 1, Y = 1, Z = 1 },
    }, false)
    if not Valid(comp) then error("AddComponentByClass returned no component") end
    comp:SetWidgetSpace(WIDGET_SPACE_SCREEN)
    comp:SetDrawAtDesiredSize(true)
    comp:SetPivot({ X = 0.5, Y = 1 })                   -- bottom centre on the head
    pcall(function() comp:SetCollisionEnabled(0) end)
    comp:SetWidget(widget)
    Show(tb, false)
    return { comp = comp, widget = widget, tb = tb, shown = false }
end

local function EngineTag(o, addr)
    local tag = Plates.tags[addr]
    if tag and Valid(tag.comp) and Valid(tag.tb) then return tag end
    local ok, res = pcall(CreateTag, o)
    if ok then
        Plates.tags[addr] = res
        if Plates.tagsOk == nil then
            Plates.tagsOk = true
            Log("nameplates: drawn by the engine (screen-space WidgetComponent)")
        end
        return res
    end
    if Plates.tagsOk == nil then
        Plates.tagsOk = false
        Log("nameplates: engine-drawn tags unusable (%s), using the overlay", tostring(res))
    elseif not Plates.tagErrLogged then
        Plates.tagErrLogged = true
        Log("nameplates: name tag not created: %s", tostring(res))
    end
    return nil
end

local function PlateBaseSize(vw, vh)
    return Clamp(math.min(vw, vh) * 0.014, 9, 16) * (Config.NameplateScale or 1)
end

local function PlateSize(base, dist)
    local maxD = Config.NameplateMaxDistance or 8000
    return base * Clamp(1 - 0.35 * dist / maxD, 0.65, 1)
end

local function EnsurePlates()
    if Valid(Plates.widget) and Plates.ui then return true end
    Plates.widget, Plates.ui, Plates.hidden = nil, nil, false
    local ok, widget, tree, root = pcall(CreateHost)
    if not ok or not widget then
        if not Plates.buildLogged then
            Plates.buildLogged = true
            Log("nameplates not built: %s", tostring(ok and tree or widget))
        end
        return false
    end
    local ui = { root = root, labels = {} }
    for i = 1, MAX_PLAYERS do
        local tb = NewWidget("/Script/UMG.TextBlock", tree)
        local slot = Place(root, tb, 1)
        slot:SetAutoSize(true)
        Show(tb, false)
        ui.labels[i] = { w = tb, slot = slot }
    end
    widget:SetVisibility(VIS_HIT_TEST_INVISIBLE)
    widget:AddToViewport(Config.NameplateZOrder or 5)
    Plates.widget, Plates.ui = widget, ui
    Log("nameplates created")
    return true
end

local function CameraView(pc)
    local cam = pc.PlayerCameraManager
    if not Valid(cam) then return nil end
    local ok, view = pcall(function()
        local l, r = cam:GetCameraLocation(), cam:GetCameraRotation()
        return { x = l.X, y = l.Y, z = l.Z, pitch = r.Pitch, yaw = r.Yaw, fov = cam:GetFOVAngle() }
    end)
    if not ok or type(view.fov) ~= "number" or view.fov < 5 or view.fov > 170 then return nil end
    return view
end

-- World point -> viewport pixels, or nil when it is behind the camera.
local function ProjectToScreen(pc, cam, p, pxW, pxH)
    local mx, my = Labels.Project(cam, p, pxW, pxH)
    if not mx then return nil end
    if Plates.engine ~= false then
        local out = {}
        local ok, res = pcall(function()
            return pc:ProjectWorldLocationToScreen({ X = p.x, Y = p.y, Z = p.z }, out, false)
        end)
        if ok and type(out.X) == "number" and type(out.Y) == "number" then
            if Plates.engine == nil then
                Plates.engine = true
                Log("nameplates: projecting with ProjectWorldLocationToScreen")
            end
            if res == false then return nil end
            return out.X, out.Y
        end
        if Plates.engine == nil then
            Plates.engine = false
            Log("nameplates: ProjectWorldLocationToScreen unusable (%s), using camera maths",
                ok and "no screen position returned" or tostring(res))
        end
    end
    return mx, my
end

local NO_COLOR = { R = 0, G = 0, B = 0, A = 0 }
local KSL
-- Is something between the camera and the other player's head?
local function Occluded(pawn, target, cam, head, dist)
    if not Valid(KSL) then KSL = Find("/Script/Engine.Default__KismetSystemLibrary") end
    if not KSL then return false end
    local hit = {}
    local ok, res = pcall(function()
        return KSL:LineTraceSingle(pawn, { X = cam.x, Y = cam.y, Z = cam.z }, { X = head.x, Y = head.y, Z = head.z },
            0, false, {}, 0, hit, true, NO_COLOR, NO_COLOR, 0.0)
    end)
    if not ok then
        Plates.traceOk = false
        Log("nameplates: line trace failed, occlusion test off: %s", tostring(res))
        return false
    end
    if not res then return false end
    -- The trace hit the player itself (capsule, mesh) or something at the head: visible.
    local actor
    pcall(function() actor = hit.HitObjectHandle.ReferenceObject:Get() end)
    if actor and SameObject(actor, target) then return false end
    local d
    pcall(function() d = hit.Distance end)
    if type(d) == "number" and d >= dist - 60 then return false end
    return true
end

local function RefreshPlates()
    Plates.queued = false
    if not Plates.on or State.visible then HidePlates() return end
    Plates.tick = Plates.tick + 1
    -- Re-find the controller only now and then; GetLocalPC scans all controllers.
    local pc = State.pc
    if not Valid(pc) then pc = (Plates.tick % 15 == 1) and GetLocalPC() or nil end
    if State.worldChanged then
        State.worldChanged = false
        ResetWorldState()
    end
    if not pc then HidePlates() return end
    local pawn = pc.Pawn
    if not Valid(pawn) then HidePlates() return end
    if Plates.tick % 15 == 1 then UpdateOthers(pawn) end

    local mode = Config.NameplateMode or "engine"
    if Plates.mode ~= mode then
        -- mode changed (config edited, or set from the console): try engine tags again
        Plates.mode, Plates.tagsOk = mode, nil
        HidePlates()
    end
    local engine = mode ~= "overlay" and Plates.tagsOk ~= false
    local cam, pxW, pxH, scale
    local list = {}
    local seen = {}
    for i, o in ipairs(State.others) do
        if Valid(o.pawn) and PlateVisible(o) then
            cam = cam or CameraView(pc)
            if not cam then break end
            local addr = o.pawn:GetAddress()
            local info = Plates.info[addr] or {}
            Plates.info[addr] = info
            local loc = o.pawn:K2_GetActorLocation()
            local head = { x = loc.X, y = loc.Y, z = loc.Z + (o.headZ or 113) }
            local dist = math.sqrt((head.x - cam.x) ^ 2 + (head.y - cam.y) ^ 2 + (head.z - cam.z) ^ 2)
            local fade = Labels.Fade(dist, Config.NameplateFadeStart or 2500, Config.NameplateMaxDistance or 8000,
                Config.NameplateFarOpacity or 0)
            local sx, sy
            if engine then
                -- the engine places (and hides behind the camera) the tag; only fade and walls here
                if fade > 0 then
                    if not pxW then pxW, pxH, scale = ViewportInfo(pc) end
                    sx, sy = 0, 0
                    if Config.NameplateOcclusion and Plates.traceOk
                        and (info.occluded == nil or (Plates.tick + i) % 5 == 0) then
                        info.occluded = Occluded(pawn, o.pawn, cam, head, dist)
                    end
                    info.vw, info.vh = pxW / scale, pxH / scale
                end
            elseif fade > 0 then
                if not pxW then pxW, pxH, scale = ViewportInfo(pc) end
                sx, sy = ProjectToScreen(pc, cam, head, pxW, pxH)
                if sx and (sx < -pxW * 0.1 or sx > pxW * 1.1 or sy < -pxH * 0.1 or sy > pxH * 1.1) then sx = nil end
                if sx then
                    sx, sy = (sx - pxW / 2) / scale, (sy - pxH / 2) / scale
                    if Config.NameplateOcclusion and Plates.traceOk
                        and (info.occluded == nil or (Plates.tick + i) % 5 == 0) then
                        info.occluded = Occluded(pawn, o.pawn, cam, head, dist)
                    end
                    info.vw, info.vh = pxW / scale, pxH / scale
                end
            end
            if not sx then
                info.alpha = 0                       -- behind the camera / off screen / too far
            else
                local target = fade
                if info.occluded and Config.NameplateOcclusion then
                    target = Config.NameplateOcclusion == "dim"
                        and math.min(fade, Config.NameplateOccludedOpacity or 0.45) or 0
                end
                local a = info.alpha or 0
                a = a + (target - a) * 0.3
                if math.abs(a - target) < 0.02 then a = target end
                info.alpha = a
                if a > 0.01 then
                    list[#list + 1] = { o = o, x = sx, y = sy, dist = dist, alpha = a, vw = info.vw, vh = info.vh,
                                        addr = addr }
                end
            end
        end
    end

    if engine then
        local base = #list > 0 and PlateBaseSize(list[1].vw, list[1].vh)
        for _, e in ipairs(list) do
            local tag = EngineTag(e.o, e.addr)
            if not tag then
                if Plates.tagsOk == false then return end   -- switched to the overlay: next tick draws it
            else
                seen[e.addr] = true
                -- font size follows distance, with a little hysteresis so it does not flicker
                local want = PlateSize(base, e.dist)
                if not tag.size or math.abs(want - tag.size) > 0.8 then
                    tag.size = math.floor(want + 0.5)
                    StylePlate(tag.tb, tag.size)
                end
                if tag.name ~= e.o.name then tag.name = e.o.name; SetText(tag.tb, e.o.name) end
                if tag.alpha ~= e.alpha then tag.alpha = e.alpha; tag.tb:SetRenderOpacity(e.alpha) end
                ShowTag(tag, true)
            end
        end
        for addr, tag in pairs(Plates.tags) do
            if not seen[addr] then
                if Valid(tag.comp) then ShowTag(tag, false) else Plates.tags[addr] = nil end
            end
        end
        return
    end

    if #list == 0 then HidePlates() return end
    if not EnsurePlates() then return end
    if Plates.hidden then
        Plates.hidden = false
        Plates.widget:SetVisibility(VIS_HIT_TEST_INVISIBLE)
    end
    table.sort(list, function(a, b) return a.dist < b.dist end)   -- nearest gets the best spot
    local vw, vh = list[1].vw, list[1].vh
    local base = PlateBaseSize(vw, vh)
    local items = {}
    for i = 1, math.min(#list, MAX_PLAYERS) do
        local e = list[i]
        e.size = math.floor(PlateSize(base, e.dist) + 0.5)
        e.w, e.h = Labels.Size(e.o.name, e.size)
        items[i] = { x = e.x, y = e.y, w = e.w, h = e.h, r = 2, cands = Labels.ABOVE }
    end
    local placed = Labels.Place(items, { bounds = { -vw / 2, -vh / 2, vw / 2, vh / 2 } })
    for i, lb in ipairs(Plates.ui.labels) do
        local e = list[i]
        if e and i <= #items then
            if lb.size ~= e.size then
                lb.size = e.size
                StylePlate(lb.w, e.size)
            end
            if lb.name ~= e.o.name then lb.name = e.o.name; SetText(lb.w, e.o.name) end
            lb.slot:SetPosition({ X = placed[i].x, Y = placed[i].y })
            lb.w:SetRenderOpacity(e.alpha)
            if not lb.shown then lb.shown = true; Show(lb.w, true) end
        elseif lb.shown then
            lb.shown = false
            Show(lb.w, false)
        end
    end
end

local function QueuePlates()
    if Plates.queued then return end
    Plates.queued = true
    ExecuteInGameThread(function()
        local ok, err = pcall(RefreshPlates)
        if not ok then
            Plates.queued = false
            Log("nameplate error: %s", tostring(err))
        end
    end)
end

local function QueueRefresh()
    if State.refreshQueued then return end
    State.refreshQueued = true
    ExecuteInGameThread(function()
        local ok, err = pcall(Refresh)
        if not ok then
            State.refreshQueued = false
            Log("refresh error: %s", tostring(err))
        end
    end)
end

-- While the map is closed: note the level the player is in every 2 s, so the
-- facility map can reveal visited areas, and where the bed is.
local function QueueExplore()
    ExecuteInGameThread(function()
        local pawn
        pcall(function()
            pawn = GetPawn()
            if pawn and (Config.WorldMapReveal or "visited") == "visited" then
                DetectSector(pawn)
                MarkVisited(State.worldLevel)
            end
        end)
        if pawn then
            local ok, err = pcall(Bed.Update, pawn)
            if not ok and not Bed.errLogged then
                Bed.errLogged = true
                Log("bed: %s", tostring(err))
            end
        end
    end)
end

local function StartLoop()
    if State.loopStarted then return end
    State.loopStarted = true
    local n = 0
    local every = math.max(1, math.floor(2000 / math.max(Config.UpdateIntervalMs, 1)))
    LoopAsync(Config.UpdateIntervalMs, function()
        n = n + 1
        if State.visible then QueueRefresh()
        else
            if Plates.on then QueuePlates() end
            if n % every == 0 and WorldOn()
                and ((Config.WorldMapReveal or "visited") == "visited" or Config.WorldMapBed ~= false) then
                QueueExplore()
            end
        end
        return false
    end)
end

------------------------------------------------------------------------------
-- Actions
------------------------------------------------------------------------------
local function SetVisible(on)
    State.visible = on
    Wheel.ticks, Wheel.keep, Wheel.last = 0, nil, nil
    if on then
        ExecuteInGameThread(HidePlates)   -- the map covers the 3D view
        State.tick = 0
        StartLoop()
        QueueRefresh()
    else
        State.calibrating = false
        -- Keep the widget (collapsed) and reuse it on the next show; it is only
        -- rebuilt when it became invalid (new world).
        ExecuteInGameThread(function()
            if Valid(State.widget) and not State.visible then
                pcall(function() State.widget:SetVisibility(VIS_COLLAPSED) end)
                State.widgetHidden = true
            end
        end)
    end
end

local function ToggleNameplates()
    Plates.on = not Plates.on
    Log("nameplates %s", Plates.on and "on" or "off")
    if Plates.on then StartLoop()
    else ExecuteInGameThread(HidePlates) end
end

-- Facility map zoom: step < 0 zooms in.
local function Zoom(step)
    local span, lo, hi = WorldSpan()
    State.worldSpan = Clamp(span * (step < 0 and 1 / 1.5 or 1.5), lo, hi)
    QueueRefresh()
end

local function Browse(step)
    if not State.visible then return end
    if WorldViewActive() and not State.calibrating then return Zoom(step) end
    local rows = OwnedRows()
    if #rows == 0 then return end
    local cur = CurrentViewRow()
    local idx = 0
    for i, r in ipairs(rows) do if r == cur then idx = i end end
    idx = ((idx - 1 + step) % #rows) + 1
    if idx < 1 then idx = #rows end
    State.follow = false
    State.viewRow = rows[idx]
    State.overview = false
    QueueRefresh()
end

-- Mouse wheel on the open map. The game scrolls the hotbar with the wheel
-- through the input actions NextHotbarItem (wheel down) and PreviousHotbarItem
-- (wheel up) on the player blueprint. UE4SS key binds cannot see the wheel, so
-- the mod hooks those two events: while the map is open a notch zooms (or
-- flips paper maps) and the hotbar slot from before the scroll is put back.
local PLAYER_BP = "/Game/Blueprints/Characters/Abiotic_PlayerCharacter.Abiotic_PlayerCharacter_C:"
local HOTBAR_INDEX = "Index_5_6BDC7B3944A5DE0B319F9FA20720872F"   -- InventorySlotSelected_Struct.Index
local WHEEL_HOLD = 20   -- refreshes (~0.7 s) to keep putting the slot back after the last notch
local function HotbarIndex(pawn)
    local ok, i = pcall(function() return pawn.CurrentHotbarSlotSelected[HOTBAR_INDEX] end)
    if ok and type(i) == "number" then return i end
    return nil
end

local function RestoreHotbar(pawn)
    local keep = Wheel.keep
    if not keep or not pawn then return end
    local i = HotbarIndex(pawn)
    if i == nil or i == keep then return end
    local ok, err = pcall(function() pawn:Client_ForceHotbarSelection(keep) end)
    if not ok and not Wheel.warned then
        Wheel.warned = true
        Log("mouse wheel: could not restore hotbar slot %d: %s", keep, tostring(err))
    end
end

local function OnWheel(step)
    return function()
        if not State.visible or Config.MouseWheelZoom == false then return end
        local pawn = GetPawn()
        if not pawn then return end
        -- the slot from before this burst of notches (a hook may run after the change)
        Wheel.keep = Wheel.keep or Wheel.last or HotbarIndex(pawn)
        Wheel.ticks = WHEEL_HOLD
        Browse(step)
        ExecuteInGameThread(function() pcall(RestoreHotbar, GetPawn()) end)
    end
end

-- Called from Refresh (game thread) while the map is open.
WheelTick = function(pawn)
    if Config.MouseWheelZoom == false then return end
    local events = { { "InpActEvt_PreviousHotbarItem_K2Node_InputActionEvent_8", -1 },
                     { "InpActEvt_NextHotbarItem_K2Node_InputActionEvent_7", 1 } }
    if Wheel.tries < 3 and not (Wheel.hooked[1] and Wheel.hooked[2]) then
        Wheel.tries = Wheel.tries + 1   -- the class is loaded once a player exists
        for n, ev in ipairs(events) do
            if not Wheel.hooked[n] then
                local ok, err = pcall(RegisterHook, PLAYER_BP .. ev[1], OnWheel(ev[2]))
                Wheel.hooked[n] = ok
                if not ok then Log("mouse wheel: cannot hook %s: %s", ev[1], tostring(err)) end
            end
        end
        if Wheel.hooked[1] and Wheel.hooked[2] then Log("mouse wheel: hooked hotbar scroll events") end
    end
    if Wheel.ticks > 0 then
        Wheel.ticks = Wheel.ticks - 1
        RestoreHotbar(pawn)
        if Wheel.ticks == 0 then Wheel.keep = nil end
    else
        Wheel.last = HotbarIndex(pawn)
    end
end

local function FollowMe()
    if not State.visible then return end
    if WorldViewActive() and not State.calibrating then
        State.panU, State.panV = 0, 0
        QueueRefresh()
        return
    end
    State.follow = true
    State.overview = false
    QueueRefresh()
end

local function SaveWaypoints()
    local f, err = io.open(WaypointsPath, "w")
    if not f then
        Log("cannot write %s: %s", WaypointsPath, tostring(err))
        return
    end
    f:write("-- Your waypoints on the facility map (map frame: u = -Y, v = X). Delete to clear.\nreturn {\n")
    for _, wp in ipairs(Waypoints) do
        f:write(string.format("    { u = %.0f, v = %.0f%s },\n", wp.u, wp.v,
            wp.z and string.format(", z = %.0f", wp.z) or ""))
    end
    f:write("}\n")
    f:close()
end

-- The facility map's view centre in the map frame: the player, plus the pan.
local function ViewCentre(pawn)
    local loc = pawn:K2_GetActorLocation()
    local pu, pv = WV.ToMap(loc.X, loc.Y)
    return pu + State.panU, pv + State.panV, loc
end

local function WaypointKeysActive()
    return State.visible and not State.calibrating and WorldViewActive()
end

local function AddWaypoint()
    if not WaypointKeysActive() then return end
    ExecuteInGameThread(function()
        local pawn = GetPawn()
        if not pawn then return end
        if #Waypoints >= MAX_WAYPOINTS then
            Log("waypoints: %d is the limit; remove one first", MAX_WAYPOINTS)
            return
        end
        local u, v, loc = ViewCentre(pawn)
        local here = State.panU == 0 and State.panV == 0
        Waypoints[#Waypoints + 1] = { u = u, v = v, z = here and loc.Z or nil }
        SaveWaypoints()
        Log("waypoint %d added", #Waypoints)
        QueueRefresh()
    end)
end

-- Remove the waypoint nearest the view centre, or all of them.
local function RemoveWaypoint(all)
    if not WaypointKeysActive() or #Waypoints == 0 then return end
    if all then
        for i = #Waypoints, 1, -1 do Waypoints[i] = nil end
        SaveWaypoints()
        Log("waypoints cleared")
        QueueRefresh()
        return
    end
    ExecuteInGameThread(function()
        local pawn = GetPawn()
        if not pawn then return end
        local u, v = ViewCentre(pawn)
        local best, bestD
        for i, wp in ipairs(Waypoints) do
            local d = (wp.u - u) ^ 2 + (wp.v - v) ^ 2
            if not bestD or d < bestD then best, bestD = i, d end
        end
        if not best then return end
        table.remove(Waypoints, best)
        SaveWaypoints()
        Log("waypoint %d removed", best)
        QueueRefresh()
    end)
end

local function ToggleOverview()
    if not State.visible then return end
    if WorldOn() then
        -- Facility map <-> paper map of the sector (the old overview is only
        -- used when the facility map files are missing).
        State.world = not WorldViewActive()
        State.overview = false
        State.calibrating = false
        if not State.world then State.follow = true end
        QueueRefresh()
        return
    end
    State.overview = not State.overview
    State.calibrating = false
    QueueRefresh()
end

local function ToggleCalibration()
    if not State.visible then return end
    State.overview = false
    State.calibrating = not State.calibrating
    if State.calibrating then
        ExecuteInGameThread(function()
            local row = CurrentViewRow()
            local t = row and Transforms[row]
            local pawn = GetPawn()
            if t and pawn then
                local loc = pawn:K2_GetActorLocation()
                State.cursorU, State.cursorV = Calib.WorldToTex(t, loc.X, loc.Y)
            else
                State.cursorU, State.cursorV = Config.TextureSize.X / 2, Config.TextureSize.Y / 2
            end
            State.cursorU = math.max(0, math.min(Config.TextureSize.X, State.cursorU))
            State.cursorV = math.max(0, math.min(Config.TextureSize.Y, State.cursorV))
        end)
    end
    QueueRefresh()
end

local function MoveCursor(du, dv)
    if State.visible and not State.calibrating and WorldViewActive() then
        -- Facility map: pan by a tenth of the view per plain step (8 px).
        local f = (State.worldSpan or 12000) * 0.1 / 8
        State.panU, State.panV = State.panU + du * f, State.panV + dv * f
        QueueRefresh()
        return
    end
    if not (State.visible and State.calibrating) then return end
    State.cursorU = math.max(0, math.min(Config.TextureSize.X, State.cursorU + du))
    State.cursorV = math.max(0, math.min(Config.TextureSize.Y, State.cursorV + dv))
    QueueRefresh()
end

local function RecordPoint()
    if not (State.visible and State.calibrating) then return end
    ExecuteInGameThread(function()
        local row = CurrentViewRow()
        local pawn = GetPawn()
        if not row or not pawn or not IsRevealed(row) then return end
        if row ~= State.detectedRow then
            Log("not recording: you are in %s, the map shows %s", tostring(State.detectedRow), row)
            return
        end
        local loc = pawn:K2_GetActorLocation()
        UserPoints[row] = UserPoints[row] or {}
        local pts = UserPoints[row]
        if #pts >= MAX_DOTS then table.remove(pts, 1) end
        pts[#pts + 1] = { x = loc.X, y = loc.Y, u = State.cursorU, v = State.cursorV }
        Log("calibration point %s #%d: world (%.1f, %.1f, %.1f) level %s -> map (%.1f, %.1f)",
            row, #pts, loc.X, loc.Y, loc.Z, tostring(State.level), State.cursorU, State.cursorV)
        RebuildTransform(row)
        local t = Transforms[row]
        if t then Log("  %s transform: scale %.5f px/uu, rotation %.2f deg, rms %.2f px", row, t.scale, t.angle, t.rms) end
        SaveUserPoints()
        QueueRefresh()
    end)
end

local function ClearPoints()
    if not (State.visible and State.calibrating) then return end
    local row = CurrentViewRow()
    if not row then return end
    UserPoints[row] = nil
    RebuildTransform(row)
    SaveUserPoints()
    Log("calibration points cleared for %s", row)
    QueueRefresh()
end

local function DumpDiagnostics()
    ExecuteInGameThread(function()
        Log("---- diagnostics ----")
        local pc = GetLocalPC()
        Log("PlayerController: %s", pc and pc:GetFullName() or "none")
        local pawn = GetPawn()
        if not pawn then Log("no pawn") return end
        Log("Pawn: %s", pawn:GetFullName())
        local loc = pawn:K2_GetActorLocation()
        local yaw = 0
        pcall(function() yaw = pc:GetControlRotation().Yaw end)
        Log("Location: X=%.1f Y=%.1f Z=%.1f  ControlYaw=%.1f", loc.X, loc.Y, loc.Z, yaw)
        local obj, how = FloorObject(pawn)
        local level, full = LevelOf(obj)
        Log("Floor (%s): %s", tostring(how), tostring(full or (obj and obj:GetFullName())))
        Log("Level: %s -> map row %s", tostring(level), tostring(level and RowForLevel(level)))
        local comp = GetProgressionComponent(pawn)
        Log("ProgressionComponent: %s", comp and comp:GetFullName() or "NOT FOUND")
        local owned, ok = ReadOwnedMaps(pawn)
        local names = {}
        for k in pairs(owned) do names[#names + 1] = k end
        table.sort(names)
        Log("CurrentMaps (read ok=%s): %s", tostring(ok), table.concat(names, ", "))
        for _, row in ipairs(MapOrder) do
            local t = Transforms[row]
            Log("  %-14s found=%-5s calibrated=%s", row, tostring(owned[row] == true),
                t and string.format("yes (scale %.5f, rot %.1f, rms %.1f)", t.scale, t.angle, t.rms) or "no")
        end
        local rows, readable = InventoryRows(pawn)
        Log("Pager rule %s: self has pager=%s (inventories readable=%s); items: %s", tostring(Config.RequirePager),
            tostring(HasPager(pawn)), tostring(readable), table.concat(rows, ", "))
        UpdateOthers(pawn)
        for _, o in ipairs(State.others) do
            local oRows, oReadable = InventoryRows(o.pawn)
            Log("  other player %-20s sector=%-14s pager=%-5s inv readable=%s (%d items) shown=%s", o.name,
                tostring(o.row), tostring(o.pager), tostring(oReadable), #oRows, tostring(OtherVisible(o)))
        end
        Log("---------------------")
    end)
end

------------------------------------------------------------------------------
-- Key bindings
------------------------------------------------------------------------------
local function KeyCode(name)
    local k = Key[name]
    if not k then Log("unknown key name in config: %s", tostring(name)) end
    return k
end

local function Bind(name, mods, fn)
    local k = KeyCode(name)
    if not k then return end
    if mods then RegisterKeyBind(k, mods, fn) else RegisterKeyBind(k, fn) end
end

Bind(Config.Keys.Toggle, nil, function() SetVisible(not State.visible) end)
Bind(Config.Keys.NextMap, nil, function() Browse(1) end)
Bind(Config.Keys.PrevMap, nil, function() Browse(-1) end)
Bind(Config.Keys.FollowMe, nil, FollowMe)
Bind(Config.Keys.Overview, nil, ToggleOverview)
Bind(Config.Keys.Calibrate, nil, ToggleCalibration)
if Config.Keys.Nameplates then Bind(Config.Keys.Nameplates, nil, ToggleNameplates) end
Bind(Config.Keys.Record, nil, RecordPoint)
-- Del: calibration points while calibrating, else the nearest waypoint; Ctrl+Del: all waypoints.
Bind(Config.Keys.ClearPoints, nil, function()
    if State.calibrating then ClearPoints() else RemoveWaypoint(false) end
end)
Bind(Config.Keys.ClearPoints, { ModifierKey.CONTROL }, function() RemoveWaypoint(true) end)
Bind(Config.Keys.Waypoint or "P", nil, AddWaypoint)
Bind(Config.Keys.Debug, { ModifierKey.CONTROL }, DumpDiagnostics)

local Steps = { { nil, 8 }, { { ModifierKey.SHIFT }, 1 }, { { ModifierKey.CONTROL }, 40 } }
for _, st in ipairs(Steps) do
    local mods, step = st[1], st[2]
    Bind("LEFT_ARROW", mods, function() MoveCursor(-step, 0) end)
    Bind("RIGHT_ARROW", mods, function() MoveCursor(step, 0) end)
    Bind("UP_ARROW", mods, function() MoveCursor(0, -step) end)
    Bind("DOWN_ARROW", mods, function() MoveCursor(0, step) end)
end


if Plates.on or (WorldOn() and (Config.WorldMapReveal or "visited") == "visited") then StartLoop() end

local calibrated = 0
for _, row in ipairs(MapOrder) do if Transforms[row] then calibrated = calibrated + 1 end end
Log("loaded: %d maps, %d calibrated; toggle with %s, Ctrl+%s for diagnostics",
    #MapOrder, calibrated, Config.Keys.Toggle, Config.Keys.Debug)
