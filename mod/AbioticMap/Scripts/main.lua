-- AbioticMap: in-game facility map overlay for Abiotic Factor (UE4SS Lua mod).
--
-- * Draws a UMG overlay: a north-up map of the facility drawn from the level
--   geometry (worldmap/*.png), the player, other players, waypoints, the bed.
-- * Fog of war: an area shows once visited, or once its sector's paper map was
--   picked up (Abiotic_CharacterProgressionComponent_C.CurrentMaps, replicated).
-- * Current area = streamed level of the floor under the player.

local Config = require("config")
local Labels = require("labels")
local WV = require("worldview")

local TAG = "[AbioticMap] "
local function Log(fmt, ...)
    local ok, msg = pcall(string.format, fmt, ...)
    print(TAG .. (ok and msg or tostring(fmt)) .. "\n")
end

-- GameThread(fn[, key]): run fn on the game thread, once a frame.
-- UE4SS's ExecuteInGameThread runs its queue from a ProcessEvent hook, on whatever
-- thread calls ProcessEvent, engine worker threads (thread-safe animation) included.
-- Objects made there get the Async flag, are never garbage collected and keep the old
-- world alive on travel: "Fatal world leaks detected ... WidgetComponent ... (async)".
-- So the mod's work runs from the player controller's ReceiveTick (game thread, every
-- frame); ExecuteInGameThread only registers that hook. A key keeps one call queued.
-- TickContext: our (local) player controller while the queue runs; the queue only
-- runs on its tick. A new controller means a new world: OnNewWorld drops every
-- object the mod kept, unchecked. Checking a freed object (IsValid included) reads
-- freed memory and crashes the game once the old world is garbage collected.
-- Controllers are told apart by name: each spawned one gets a new number, while a
-- new one can reuse the old one's address.
TickContext = nil
OnNewWorld = nil
do
    local TICK = "/Game/Blueprints/Meta/Abiotic_PlayerController.Abiotic_PlayerController_C:ReceiveTick"
    local q, keys, hooked, pending, nextTry, failLogged = {}, {}, false, false, 0, false
    local localName
    local function Drain(ctx)
        if #q == 0 then return end
        local ok, c, name = pcall(function()
            local c = ctx:get()
            return c, c:GetFName():ToString()
        end)
        if not ok or not c then return end
        if name ~= localName then
            local okL, isLocal = pcall(function() return c:IsLocalController() end)
            if not (okL and isLocal) then return end   -- another player's controller (host)
            local had = localName ~= nil
            localName = name
            if had and OnNewWorld then
                local okW, err = pcall(OnNewWorld, name)
                if not okW then Log("new world: %s", tostring(err)) end
            end
        end
        local run = q
        q, keys = {}, {}
        TickContext = c
        for i = 1, #run do
            local ok, err = pcall(run[i])
            if not ok then Log("game thread task: %s", tostring(err)) end
        end
        TickContext = nil
    end
    function GameThreadPending() return #q end
    function GameThread(fn, key)
        if key then
            if keys[key] then return end
            keys[key] = true
        end
        q[#q + 1] = fn
        if hooked or pending or os.clock() < nextTry then return end
        pending = true
        ExecuteInGameThread(function()   -- registers a hook, creates no objects
            pending = false
            if hooked then return end
            nextTry = os.clock() + 1
            local ok, err = pcall(RegisterHook, TICK, Drain)
            hooked = ok
            if ok then Log("game thread: running on the player controller tick")
            elseif not failLogged then
                failLogged = true   -- the class loads with the first game world
                Log("game thread: waiting for the player controller (%s)", tostring(err))
            end
        end)
    end
end

------------------------------------------------------------------------------
-- Paths and map data
------------------------------------------------------------------------------
local ScriptDir = (debug.getinfo(1, "S").source or ""):gsub("^@", ""):match("^(.*)[/\\][^/\\]*$") or "."
local ModDir = ScriptDir:match("^(.*)[/\\]Scripts$") or (ScriptDir .. "/..")

local function LoadTableFile(path)
    local chunk = loadfile(path)
    if not chunk then return {} end
    local ok, t = pcall(chunk)
    if ok and type(t) == "table" then return t end
    Log("could not read %s: %s", path, tostring(t))
    return {}
end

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
TramLines.plate = { R = 0.03, G = 0.05, B = 0.06, A = 0.85 }   -- behind tram station icons
TramLines.margin = 1500   -- track this close to a revealed level's box is shown
-- Useful buttons (tools/map_buttons.py): weather stop, vehicle and cart recall.
local Buttons = LoadTableFile(ScriptDir .. "/buttons.lua")
local BUTTON_COLOR = {
    weather = { R = 0.35, G = 0.85, B = 1, A = 1 },
    vehicle = { R = 0.75, G = 0.95, B = 0.45, A = 1 },
    cart = { R = 0.75, G = 0.95, B = 0.45, A = 1 },
    keypad = { R = 1, G = 0.45, B = 0.3, A = 1 },
    keypad_open = { R = 0.42, G = 0.46, B = 0.48, A = 0.85 },   -- a keypad you have already opened
}
-- Marker names: the marker's colour, lighter, so they read on the floor plans.
local function LabelColor(c)
    local t = 0.35
    return { R = c.R + (1 - c.R) * t, G = c.G + (1 - c.G) * t, B = c.B + (1 - c.B) * t, A = 1 }
end
local WEATHER_NAMES = { RadLeak = "Radiation leak", Fog = "Fog", Blackout = "Blackout",
    ColdSnap = "Cold snap", Spores = "Spores", BlackFog = "Black fog" }
-- The Config.MapIcons entry for a button marker (open: an opened keypad).
local function ButtonIcon(b, open)
    if b.kind == "keypad" then return open and "keypadOpen" or "keypad" end
    if b.kind == "weather" then
        return b.weather and (Config.MapIcons or {})[b.weather] and b.weather or "weather"
    end
    return b.kind
end
-- The name beside a button marker. short: the version shown when zoomed out
-- (what a keypad needs, what a recall button calls).
local function ButtonLabel(b, short)
    if b.kind == "weather" then
        return "Ends " .. (WEATHER_NAMES[b.weather] or b.weather or "weather")
    end
    if b.kind == "keypad" then
        -- opens with its code, or a Keypad Hacker of its class (class 6: the Gatekey)
        local c = b.class or 1
        local item = c >= 6 and "Gatekey" or (c == 1 and "Hacker" or ("Hacker T" .. c))
        return short and item or string.format("Class %d (%s)", c, item)
    end
    if b.kind == "cart" then return short and "Cart" or "Cart recall" end
    return short and "Vehicle" or "Vehicle recall"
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
-- The bag you drop when you die, per world, until you pick it up. Kept in
-- <mod>/deathbags.lua: spots = bags not yet picked up, last = the last death
-- spot already noted (so a bag you picked up is not added again).
local Bag = {
    path = ModDir .. "/deathbags.lua",
    worlds = {},            -- world key -> { spots = { {x, y, z, t} }, last = {x, y, z} }
    color = { R = 1, G = 0.35, B = 0.3, A = 1 },
    class = "Abiotic_PlayerCorpse_C",
    key = nil, n = 0,
}
-- The world origin is what the game reports for an unset location or an actor
-- not placed yet; nothing real is marked there.
function Bag.Origin(x, y, z)
    return math.abs(tonumber(x) or 0) + math.abs(tonumber(y) or 0) + math.abs(tonumber(z) or 0) < 1
end
for key, t in pairs(LoadTableFile(Bag.path)) do
    if type(key) == "string" and type(t) == "table" then
        local wt = { spots = {} }
        for _, b in ipairs(type(t.spots) == "table" and t.spots or {}) do
            if type(b) == "table" and tonumber(b.x) and tonumber(b.y) and not Bag.Origin(b.x, b.y, b.z) then
                wt.spots[#wt.spots + 1] = { x = tonumber(b.x), y = tonumber(b.y), z = tonumber(b.z) or 0, t = 0 }
            end
        end
        local l = t.last
        if type(l) == "table" and tonumber(l.x) and tonumber(l.y) then
            wt.last = { x = tonumber(l.x), y = tonumber(l.y), z = tonumber(l.z) or 0 }
        end
        Bag.worlds[key] = wt
    end
end
-- Story NPCs and vendors (NarrativeNPC_ParentBP_C), per world. Kept in
-- <mod>/npcs.lua so they show while their area is not loaded.
local NPC = {
    path = ModDir .. "/npcs.lua",
    worlds = {},            -- world key -> id -> { name, x, y, z, vendor, met }
    class = "NarrativeNPC_ParentBP_C",
    color = { R = 0.55, G = 0.95, B = 0.6, A = 1 },
    vendorColor = { R = 0.45, G = 0.85, B = 1, A = 1 },
    MET_STATE = 2,          -- ENarrativeNPCState: 0 NoContactYet, 1 SpottedPlayer, 2 FirstContactMade, ...
    MET_DIST = 400,         -- standing this close (cm) counts as having talked
    key = nil, n = 0, dirty = false, savedAt = 0,
    names = LoadTableFile(ScriptDir .. "/npcnames.lua"),   -- conversation row -> shown name
}
for key, t in pairs(LoadTableFile(NPC.path)) do
    if type(key) == "string" and type(t) == "table" then
        local wt = {}
        for id, e in pairs(t) do
            if type(id) == "string" and type(e) == "table" and tonumber(e.x) and tonumber(e.y)
                    and not Bag.Origin(e.x, e.y, e.z) then
                wt[id] = { name = tostring(e.name or "?"), x = tonumber(e.x), y = tonumber(e.y),
                    z = tonumber(e.z) or 0, vendor = e.vendor == true, met = e.met == true }
            end
        end
        NPC.worlds[key] = wt
    end
end
-- Keypads already opened, per world (see Keypads.Scan).
local Keypads = { path = ModDir .. "/keypads.lua", worlds = {}, set = nil, logged = false }
-- Quests (tools/map_quests.py): active while the quest's start flag is set and
-- its completion flag is not. The flags are GameState.WorldFlags (one set per
-- world, shared by all players). Functions with the map code.
local Quests = { list = LoadTableFile(ScriptDir .. "/quests.lua"), active = {}, key = "",
                 color = { R = 1, G = 0.82, B = 0.25, A = 1 }, MAX_ROWS = 8 }
for wk, t in pairs(LoadTableFile(Keypads.path)) do
    if type(wk) == "string" and type(t) == "table" then
        local set = {}
        for k, v in pairs(t) do if type(k) == "string" and v == true then set[k] = true end end
        Keypads.worlds[wk] = set
    end
end
local function ButtonKindOn(kind)
    if kind == "keypad" then return Config.WorldMapKeypads ~= false end
    return Config.WorldMapButtons ~= false
end
local function WorldOn() return Config.WorldMap ~= false and #WorldLayers > 0 end
local MapsByRow, MapOrder = {}, {}
local RowByLower = {}   -- FNames compare case-insensitively: "map_office1" == "Map_Office1"
for i, m in ipairs(Config.Maps) do
    MapsByRow[m.Row] = m
    RowByLower[m.Row:lower()] = m.Row
    MapOrder[i] = m.Row
end

------------------------------------------------------------------------------
-- Small UE helpers
------------------------------------------------------------------------------
local function Valid(o)
    if o == nil then return false end
    local ok, v = pcall(function() return o:IsValid() end)
    return ok and v
end

-- UE4SS's StaticFindObject walks every object: milliseconds, and it crashed the
-- game while a new world was loading (an object half torn down). So a path is
-- looked up as rarely as possible:
-- FindKeep: native /Script/ objects (classes, CDOs) are never freed: kept for good.
-- FindCache: other found objects, per world (cleared on a world change).
-- FindMiss: a path not found is not looked up again for 10 s.
FindCache, FindKeep, FindMiss = {}, {}, {}   -- globals: main.lua is at Lua's limit of 200 locals
local function Find(path)
    local o = FindKeep[path]
    if o then return o end
    o = FindCache[path]
    if o and Valid(o) then return o end
    FindCache[path] = nil
    local miss = FindMiss[path]
    if miss and os.clock() - miss < 10 then return nil end
    o = StaticFindObject(path)
    if Valid(o) then
        FindMiss[path] = nil
        if path:sub(1, 8) == "/Script/" then FindKeep[path] = o else FindCache[path] = o end
        return o
    end
    FindMiss[path] = os.clock()
    return nil
end

-- Find an asset, loading it if necessary. Must run on the game thread.
-- An asset (not a class) comes from the asset registry: found or loaded, no walk.
local function FindOrLoad(objectPath)
    local o = FindCache[objectPath]
    if o and Valid(o) then return o end
    if not objectPath:find("_C$") then
        local ok, res = pcall(LoadAsset, objectPath)
        if ok and Valid(res) and res:GetFullName():find(objectPath, 1, true) then
            FindCache[objectPath] = res
            return res
        end
    end
    o = Find(objectPath)
    if o then return o end
    local pkg = objectPath:match("^([^%.]+)")
    for _, p in ipairs({ objectPath, pkg }) do
        local ok, res = pcall(LoadAsset, p)
        if ok and Valid(res) and res:GetFullName():find(objectPath, 1, true) then
            FindCache[objectPath] = res
            return res
        end
        o = Find(objectPath)
        if o then return o end
    end
    return nil
end

-- A marker icon from Config.MapIcons (cached; nil when off or not loadable).
local IconCache = {}
local function MapIcon(name)
    local path = name and (Config.MapIcons or {})[name]
    if not path then return nil end
    local c = IconCache[path]
    if c == nil then
        c = FindOrLoad(path) or false
        IconCache[path] = c
    end
    if c and not Valid(c) then IconCache[path] = nil; return nil end
    return c or nil
end
-- Put icon `name` on an image; false when it has none (keep the plain shape).
local function SetIcon(img, name)
    local tex = MapIcon(name)
    if not tex then return false end
    img:SetBrushFromTexture(tex, false)
    return true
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
    detectedRow = nil, level = nil,
    owned = {}, ownedKnown = false,
    tick = 0, loopStarted = false, refreshQueued = false,
    pc = nil,
    others = {}, selfPager = false,
    worldSpan = nil,        -- facility map zoom: world units across the map width
    panU = 0, panV = 0,     -- facility map pan from the player (world units)
    legend = Config.WorldMapLegend ~= false,   -- colour key in the map corner
}
-- Like pcall, but logs calls that stall the frame (>= 8 ms; per name at most every 10 s).
State.slowAt = {}
-- Calls of 30 ms or more are always logged, with the time per section
-- (State.Mark) of the top-level task.
State.depth, State.modMs = 0, 0
function State.Mark(name)
    local p = State.prof
    if p then p[#p + 1] = name; p[#p + 1] = os.clock() end
end
-- UE4SS 3.0.1 keeps a registry reference to the 'Out' parameter table of every
-- UFunction call (LineTraceSingle's hit, GetAllActorsOfClass's list, ...) and never
-- drops it (fixed upstream, RE-UE4SS #1452): the tables and all in them pile up,
-- ~10 MB of Lua heap a minute, and Lua's GC pauses grow with it. Right after the
-- call that reference is the registry's last entry: drop it (a fixed UE4SS left
-- none, so then nothing matches).
function State.FreeOut(out)
    local reg = debug.getregistry()
    local n = #reg
    if n > 0 and rawequal(reg[n], out) then reg[n] = nil end
end

function State.Timed(name, fn, ...)
    local kb0 = (collectgarbage("count") or 0)   -- nil while Lua GCs; a drop means Lua's GC ran inside (slow log)
    if kb0 < (State.heapLow or math.huge) then State.heapLow = kb0 end   -- ~ live size after a GC cycle
    local t0 = os.clock()
    State.depth = State.depth + 1
    local top = State.depth == 1
    if top then State.prof = { name, t0 } end
    local ok, err = pcall(fn, ...)
    State.depth = State.depth - 1
    local t1 = os.clock()
    local ms = (t1 - t0) * 1000
    if top then State.modMs = State.modMs + ms end   -- for the hitch log
    if top then State.Stat(name, ms) end
    local big = ms >= 30
    if (ms >= 8 and os.time() - (State.slowAt[name] or 0) >= 10) or big then
        State.slowAt[name] = os.time()
        local detail = ""
        local p = top and State.prof
        if p and #p > 2 then
            p[#p + 1] = "end"; p[#p + 1] = t1
            local parts, sum, order = {}, {}, {}
            for i = 1, #p - 2, 2 do   -- a section marked more than once is summed
                local n = p[i]
                if not sum[n] then order[#order + 1] = n; sum[n] = 0 end
                sum[n] = sum[n] + (p[i + 3] - p[i + 1]) * 1000
            end
            for _, n in ipairs(order) do
                if sum[n] >= 1 then parts[#parts + 1] = string.format("%s %.0f", n, sum[n]) end
            end
            detail = " (" .. table.concat(parts, ", ") .. ")"
        end
        local kb1 = collectgarbage("count") or kb0
        if kb1 < kb0 - 64 then detail = detail .. string.format(" [lua gc: %.0f -> %.0f KB]", kb0, kb1) end
        Log("slow: %s took %.0f ms%s", name, ms, detail)
    end
    if top then State.prof = nil end
    return ok, err
end

-- Timing summary (Config.LogTimings): per task, runs, mean and max ms, and how
-- many took 8 ms or more (a frame at 120 fps), one line a minute.
State.stats, State.statsAt = {}, os.clock()
function State.Stat(name, ms)
    if Config.LogTimings == false then return end
    local s = State.stats[name]
    if not s then s = { n = 0, sum = 0, max = 0, over = 0 }; State.stats[name] = s end
    s.n, s.sum = s.n + 1, s.sum + ms
    if ms > s.max then s.max = ms end
    if ms >= 8 then s.over = s.over + 1 end
    local now = os.clock()
    if now - State.statsAt < 60 then return end
    local names, parts = {}, {}
    for k in pairs(State.stats) do names[#names + 1] = k end
    table.sort(names)
    for _, k in ipairs(names) do
        local t = State.stats[k]
        parts[#parts + 1] = string.format("%s %d x %.1f max %.0f%s", k, t.n, t.sum / t.n, t.max,
            t.over > 0 and string.format(" (%d >= 8)", t.over) or "")
    end
    -- Lua heap: if it keeps growing, so do the GC pauses (a cache that never shrinks)
    Log("timing %.0f s: %s; lua heap %.0f KB (low %.0f KB)%s", now - State.statsAt, table.concat(parts, "; "),
        collectgarbage("count") or 0, State.heapLow or 0, State.Census and State.Census() or "")
    State.heapLow = nil
    State.stats, State.statsAt = {}, now
end

-- Jobs: scans and the map build, cut into small steps and spread over frames.
-- A job is a step function, called again and again until it returns true;
-- Jobs.Step runs steps once per update tick until its time budget is used.
-- (Step functions, not coroutines: no yield through UE4SS calls.)
local Jobs = { list = {}, order = {}, errLogged = {} }
function Jobs.Running(name) return Jobs.list[name] ~= nil end
-- Start job `name` unless it is running; step may be nil (nothing to do).
function Jobs.Start(name, step)
    if Jobs.list[name] or not step then return false end
    Jobs.list[name] = step
    Jobs.order[#Jobs.order + 1] = name
    return true
end
function Jobs.Done(name)
    Jobs.list[name] = nil
    for i, n in ipairs(Jobs.order) do
        if n == name then table.remove(Jobs.order, i) break end
    end
end
-- Steps of job `name` until it is done or budgetMs is used (at least one step);
-- true when it is done (or not running).
function Jobs.Run(name, budgetMs)
    local step = Jobs.list[name]
    if not step then return true end
    State.Mark("job " .. name)
    local stop = os.clock() + budgetMs / 1000
    repeat
        local ok, done = pcall(step)
        if not ok and not Jobs.errLogged[name] then
            Jobs.errLogged[name] = true
            Log("job %s: %s", name, tostring(done))
        end
        if not ok or done then Jobs.Done(name) return true end
    until os.clock() >= stop or Jobs.list[name] ~= step
    return false
end
-- The jobs in start order, until budgetMs is used.
function Jobs.Step(budgetMs)
    local stop = os.clock() + budgetMs / 1000
    local i = 1
    while Jobs.order[i] and os.clock() < stop do
        local name = Jobs.order[i]
        if not Jobs.Run(name, (stop - os.clock()) * 1000) then i = i + 1 end
    end
end
function Jobs.Reset() Jobs.list, Jobs.order = {}, {} end
-- Start job `name` with the step make(...) returns, unless it is running.
function Jobs.Launch(name, make, ...)
    if Jobs.list[name] then return end
    local ok, step = pcall(make, ...)
    if not ok then
        if not Jobs.errLogged[name] then
            Jobs.errLogged[name] = true
            Log("job %s: %s", name, tostring(step))
        end
        return
    end
    Jobs.Start(name, step)
end
-- A step that calls fn(...) once.
function Jobs.Once(fn, ...)
    local args = table.pack(...)
    return function() fn(table.unpack(args, 1, args.n)) return true end
end
-- All steps at once (diagnostics, tests).
function Jobs.Finish(step)
    if step then repeat until step() end
end
-- A step function over a list: each(item) per step, then finish() once.
function Jobs.Each(list, each, finish)
    local i = 0
    return function()
        i = i + 1
        if i <= #list then each(list[i], i) return false end
        if finish then finish() end
        return true
    end
end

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
-- Waypoints in the 3D view (functions further down, before RefreshPlates).
local Beacons = {
    tags = {},              -- per waypoint index: engine-drawn marker (or overlay label)
    ok = nil,               -- engine-drawn markers usable? (nil = untested, false = overlay)
    widget = nil, ui = nil, hidden = false,   -- the overlay fallback
}

local function GetLocalPC()
    -- On the game thread queue: the ticking controller, ours (see GameThread). A new
    -- world (main menu, save, server travel) is noticed there, not by checking the
    -- old controller: UE4SS's LoadMap hook crashes this game (see docs/NOTES.md).
    if TickContext then
        State.pc = TickContext
        return TickContext
    end
    return State.pc   -- outside the queue: the last tick's (nil before; no object walk)
end

-- Config.EngineSettings, once per session. Must run on the game thread.
function State.ApplyEngineSettings()
    if State.engineSet or type(Config.EngineSettings) ~= "table" then return end
    local pc = GetLocalPC()
    if not pc then return end
    State.engineSet = true
    local ksl = Find("/Script/Engine.Default__KismetSystemLibrary")
    local parts = {}
    for _, e in ipairs(Config.EngineSettings) do
        local name, value = e[1], e[2]
        local before, after
        pcall(function() before = ksl:GetConsoleVariableFloatValue(name) end)
        local ok, err = pcall(function() ksl:ExecuteConsoleCommand(pc, name .. " " .. tostring(value), pc) end)
        pcall(function() after = ksl:GetConsoleVariableFloatValue(name) end)
        parts[#parts + 1] = ok and string.format("%s %s -> %s", name, tostring(before), tostring(after))
            or string.format("%s failed: %s", name, tostring(err))
    end
    Log("engine settings: %s", table.concat(parts, ", "))
end

-- Loaded actors of a class. FindAllOf walks every object and stalls a frame;
-- GameplayStatics.GetAllActorsOfClass only looks at that class.
local Track = {
    paths = {
        Deployed_Furniture_Bed_ParentBP_C = "/Game/Blueprints/DeployedObjects/Furniture/Deployed_Furniture_Bed_ParentBP.Deployed_Furniture_Bed_ParentBP_C",
        Abiotic_PlayerCorpse_C = "/Game/Blueprints/Characters/Abiotic_PlayerCorpse.Abiotic_PlayerCorpse_C",
        NarrativeNPC_ParentBP_C = "/Game/Blueprints/Characters/NarrativeNPCs/NarrativeNPC_ParentBP.NarrativeNPC_ParentBP_C",
        Button_Keypad_C = "/Game/Blueprints/Environment/Switches/Button_Keypad.Button_Keypad_C",
    },
    checked = {},           -- class -> count logged
}
function Track.Actors(cls)
    State.Mark("track find")
    local c = Find(Track.paths[cls])
    if not c then return nil end   -- class not loaded: no instances
    local out, list = {}, { exact = true }   -- exact: no class default objects in it
    State.Mark("track call")
    local ok, err = pcall(function()
        Find("/Script/Engine.Default__GameplayStatics"):GetAllActorsOfClass(GetLocalPC(), c, out)
    end)
    State.FreeOut(out)
    if not ok then return nil, err end
    State.Mark("track list")
    for _, v in ipairs(out) do
        local okg, o = pcall(function() return v:get() end)
        if not (okg and Valid(o)) then o = v end
        if Valid(o) then list[#list + 1] = o end
    end
    return list
end
-- The loaded objects of class cls (short name). Must run on the game thread.
-- FindAllOf also returns actors of unloaded areas not yet garbage collected,
-- so it finds more; GetAllActorsOfClass is the right list when it works. If
-- it fails, FindAllOf is used, at most every 10 s (the last list in between).
-- maxAge (s): the last list is reused while it is younger and the player is
-- in the same area (actors come and go with areas); entries may be invalid.
Track.lists = {}
function Track.All(cls, maxAge)
    local last = Track.lists[cls]
    -- an empty list is fetched again: it is cheap, and actors may stream in
    local age = last and os.time() - last.t
    if last and maxAge and #last.list > 0 and age >= 0 and age < maxAge and last.level == State.worldLevel then
        return last.list
    end
    local list, err = Track.Actors(cls)
    if list then
        if not Track.checked[cls] then
            Track.checked[cls] = true
            Log("track %s: %d loaded", cls, #list)
        end
    elseif not err then
        list = { exact = true }   -- class not loaded
    else
        Track.cache = Track.cache or {}
        local c = Track.cache[cls]
        if not c or os.time() - c.t >= 10 or os.time() < c.t then
            if not c then Log("track %s: GetAllActorsOfClass failed, using FindAllOf every 10 s: %s", cls, tostring(err)) end
            c = { t = os.time(), list = FindAllOf(cls) or {} }
            Track.cache[cls] = c
        end
        list = c.list
    end
    Track.lists[cls] = { t = os.time(), level = State.worldLevel, list = list }
    return list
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
    -- Or on our controller / player state (no FindAllOf: it walks every object).
    local pc = GetLocalPC()
    local ps = pc and pc.PlayerState or nil
    for _, owner in ipairs({ pc or false, ps or false }) do
        if cls and owner then
            local ok, c = pcall(function() return owner:GetComponentByClass(cls) end)
            if ok and Valid(c) then return c end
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
    State.FreeOut(hit)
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
-- The field that worked is tried first next time. Once one has given a row,
-- "None" from it means an empty slot: the others are not tried (a missing
-- field costs a Lua error, and empty slots are most of an inventory).
local SLOT_FIELDS = { "ItemDataTable", "ItemRowHandle", "ItemDataRow", learned = false }
local function SlotRow(slot)
    for i, f in ipairs(SLOT_FIELDS) do
        local ok, s = pcall(function() return slot[f].RowName:ToString() end)
        if ok and type(s) == "string" and s ~= "" and s ~= "None" then
            if i > 1 then table.remove(SLOT_FIELDS, i); table.insert(SLOT_FIELDS, 1, f) end
            SLOT_FIELDS.learned = true
            return s
        end
        if ok and i == 1 and SLOT_FIELDS.learned then return nil end
    end
    return nil
end

-- Item rows in a character's inventories, and whether any inventory was readable.
-- With stop, reading ends at the first row for which stop(row) is true.
local function InventoryRows(pawn, stop)
    local rows, readable, done = {}, false, false
    for _, prop in ipairs(Config.PagerInventories or {}) do
        if done then break end
        pcall(function()
            local inv = pawn[prop]
            if not Valid(inv) then return end
            inv.CurrentInventory:ForEach(function(_, elem)
                readable = true
                if done then return end
                local r = SlotRow(elem:get())
                if r then
                    rows[#rows + 1] = r
                    if stop and stop(r) then done = true end
                end
            end)
        end)
    end
    return rows, readable
end

local function HasPager(pawn)
    local found = false
    InventoryRows(pawn, function(r)
        if PagerSet[r:lower()] then found = true end
        return found
    end)
    return found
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

-- Player characters, from the game state's PlayerArray (cheap). An empty array
-- (right after joining, before it replicates) is a valid answer. No FindAllOf
-- fallback: it walks every object, stalls tens of ms and can crash while a world loads.
local Roster = { updates = 0, pager = {}, turn = 0 }
function Roster.Pawns(localPawn)
    local pawns = {}
    local ok, err = pcall(function()
        local GS = Find("/Script/Engine.Default__GameplayStatics")
        GS:GetGameState(localPawn).PlayerArray:ForEach(function(_, elem)
            local p = elem:get().PawnPrivate
            if Valid(p) then pawns[#pawns + 1] = p end
        end)
    end)
    if ok then return pawns end
    if not Roster.fallbackLogged then
        Roster.fallbackLogged = true
        Log("players: GameState.PlayerArray unreadable (%s); other players not shown", tostring(err))
    end
    return nil
end

-- Does this character carry a pager locator? Other players' inventories are
-- read one per update in turn (a newcomer at once), not all every time.
function Roster.Pager(p, addr, due)
    local known = Roster.pager[addr]
    if known == nil or due then
        known = HasPager(p)
        Roster.pager[addr] = known
    end
    return known
end

-- Refresh the list of other player characters (polled, not every frame).
local function UpdateOthers(localPawn)
    Roster.updates = Roster.updates + 1
    local pawns
    if Config.ShowOtherPlayers then pawns = Roster.Pawns(localPawn) else pawns = {} end
    local full = pawns ~= nil
    if not full then   -- fallback scan not due: keep the list, drop players that left
        local keep = {}
        for _, o in ipairs(State.others) do if Valid(o.pawn) then keep[#keep + 1] = o end end
        State.others = keep
        pawns = {}
    end
    local list = { localPawn }
    for _, p in ipairs(pawns) do
        if not SameObject(p, localPawn) then list[#list + 1] = p end
    end
    Roster.turn = #list > 1 and Roster.turn % (#list - 1) + 2 or 0   -- one other player per update
    local seen = {}
    local others = {}
    for i, p in ipairs(list) do
        local addr = p:GetAddress()
        seen[addr] = true
        local pager = Roster.Pager(p, addr, i == 1 or i == Roster.turn)   -- your own: every update
        if i == 1 then
            State.selfPager = pager
        else
            local half = 88
            pcall(function() half = p.CapsuleComponent:GetScaledCapsuleHalfHeight() end)
            if type(half) ~= "number" or half <= 0 then half = 88 end
            others[#others + 1] = { pawn = p, name = PlayerName(p), pager = pager, headZ = half + 25 }
        end
    end
    if full then
        for addr in pairs(Roster.pager) do if not seen[addr] then Roster.pager[addr] = nil end end
        State.others = others
    end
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
-- Kept per world (State.worldKey); "local" (no save name yet) is asked again.
function Bed.WorldKey(pc)
    if State.worldKey then return State.worldKey end
    local host = false
    pcall(function() host = pc:HasAuthority() == true end)
    if not host then State.worldKey = "server" return "server" end
    local name
    pcall(function()
        local GS = Find("/Script/Engine.Default__GameplayStatics")
        name = ToStr(GS:GetGameInstance(pc).ActiveWorldSaveName)
    end)
    if type(name) == "string" and name ~= "" then State.worldKey = "world:" .. name return State.worldKey end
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
    for _, b in ipairs(Track.All(Bed.class)) do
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

-- Death bag -----------------------------------------------------------------
function Bag.Save()
    local f, err = io.open(Bag.path, "w")
    if not f then
        Log("cannot write %s: %s", Bag.path, tostring(err))
        return
    end
    f:write("-- Bags you dropped when you died, per world (world location, cm), until picked up.\n"
        .. "-- last = the last death spot already noted. Delete to forget.\nreturn {\n")
    local keys = {}
    for key in pairs(Bag.worlds) do keys[#keys + 1] = key end
    table.sort(keys)
    for _, key in ipairs(keys) do
        local wt = Bag.worlds[key]
        f:write(string.format("    [%q] = {\n        spots = {\n", key))
        for _, b in ipairs(wt.spots) do
            f:write(string.format("            { x = %.0f, y = %.0f, z = %.0f },\n", b.x, b.y, b.z))
        end
        f:write("        },\n")
        if wt.last then
            f:write(string.format("        last = { x = %.0f, y = %.0f, z = %.0f },\n", wt.last.x, wt.last.y, wt.last.z))
        end
        f:write("    },\n")
    end
    f:write("}\n")
    f:close()
end

-- The bags of the current world (Bag.key is set by Bag.Update).
function Bag.Spots()
    local wt = Bag.key and Bag.worlds[Bag.key]
    return wt and wt.spots or {}
end

-- Where the game says you last died, or nil (never died, or not readable here).
function Bag.DeathLocation(pawn)
    local x, y, z
    pcall(function()
        local l = pawn.CurrentDeathLocation
        x, y, z = l.X, l.Y, l.Z
    end)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
    if x ~= x or y ~= y or Bag.Origin(x, y, z) then return nil end
    return { x = x, y = y, z = z }
end

local function BagNear(spots, l, r)
    for i, b in ipairs(spots) do
        if (b.x - l.x) ^ 2 + (b.y - l.y) ^ 2 < r ^ 2 and math.abs(b.z - l.z) < 400 then return i end
    end
    return nil
end

-- Dropped bags that are loaded: { x, y, z, looted, mine }.
function Bag.Corpses(pawn)
    local me, out = PlayerName(pawn), {}
    for _, c in ipairs(Track.All(Bag.class)) do
        if Valid(c) and not c:GetFullName():find("Default__", 1, true) then
            local l, looted, name
            pcall(function() l = c:K2_GetActorLocation() end)
            pcall(function() looted = c.Looted end)
            pcall(function() name = ToStr(c.PlayerName) end)
            if l and not Bag.Origin(l.X, l.Y, l.Z) then
                out[#out + 1] = { x = l.X, y = l.Y, z = l.Z, looted = looted == true,
                    mine = name ~= nil and name == me and me ~= "Player" }
            end
        end
    end
    return out
end

-- Note a new death spot (CurrentDeathLocation). Bags of yours that are loaded
-- are added too (in case that spot cannot be read). A bag is forgotten when
-- you are near its spot and no bag that is not yet emptied lies there.
function Bag.Update(pawn, scan)
    if Config.WorldMapDeathBag == false then return end
    local pc = GetLocalPC()
    if not pc then return end
    local key = Bed.WorldKey(pc)
    Bag.key = key
    Bag.n = Bag.n + 1
    local now = os.time()
    local wt = Bag.worlds[key]
    local changed = false
    local death = Bag.DeathLocation(pawn)
    if not wt then
        -- First visit of this world with the mod: an old death spot may be a bag
        -- picked up long ago, so only a bag actually seen there is added.
        wt = { spots = {}, last = death }
        Bag.worlds[key] = wt
        changed, scan = true, true
    elseif death and (not wt.last or (wt.last.x - death.x) ^ 2 + (wt.last.y - death.y) ^ 2
            + (wt.last.z - death.z) ^ 2 > 100 ^ 2) then
        wt.last = death
        changed = true
        if not BagNear(wt.spots, death, 300) then
            wt.spots[#wt.spots + 1] = { x = death.x, y = death.y, z = death.z, t = now }
            Log("death bag: at %.0f, %.0f, %.0f (%s)", death.x, death.y, death.z, key)
        end
    end
    -- Near one of the spots (its area is loaded)? Then look at the bags there.
    local p
    pcall(function() local l = pawn:K2_GetActorLocation(); p = { x = l.X, y = l.Y, z = l.Z } end)
    local near = p and BagNear(wt.spots, p, 1500)
    if near or scan or Bag.n % 5 == 1 then
        local corpses = Bag.Corpses(pawn)
        for _, c in ipairs(corpses) do
            if c.mine and not c.looted and not BagNear(wt.spots, c, 300) then
                wt.spots[#wt.spots + 1] = { x = c.x, y = c.y, z = c.z, t = now }
                changed = true
                Log("death bag: yours found at %.0f, %.0f, %.0f (%s)", c.x, c.y, c.z, key)
            end
        end
        if p then
            for i = #wt.spots, 1, -1 do
                local b = wt.spots[i]
                -- Not just after dying: the bag may not be there yet.
                if now - (b.t or 0) > 15 and (b.x - p.x) ^ 2 + (b.y - p.y) ^ 2 < 1500 ^ 2
                        and math.abs(b.z - p.z) < 400 then
                    local full = false
                    for _, c in ipairs(corpses) do
                        if not c.looted and BagNear({ b }, c, 500) then full = true break end
                    end
                    if not full then
                        table.remove(wt.spots, i)
                        changed = true
                        Log("death bag: picked up or gone at %.0f, %.0f, %.0f (%s)", b.x, b.y, b.z, key)
                    end
                end
            end
        end
    end
    if changed then Bag.Save() end
end

-- NPCs ----------------------------------------------------------------------
-- "met" (default): only NPCs you have talked to; "all": every one seen; false: none.
function NPC.Mode()
    local m = Config.WorldMapNPCs
    if m == nil or m == true then return "met" end
    if m == "all" or m == "met" then return m end
    return nil
end

function NPC.Save()
    local f, err = io.open(NPC.path, "w")
    if not f then
        Log("cannot write %s: %s", NPC.path, tostring(err))
        return
    end
    f:write("-- Story NPCs and vendors seen, per world (world location, cm). met = talked to.\n"
        .. "-- Delete to forget.\nreturn {\n")
    local keys = {}
    for key in pairs(NPC.worlds) do keys[#keys + 1] = key end
    table.sort(keys)
    for _, key in ipairs(keys) do
        f:write(string.format("    [%q] = {\n", key))
        local ids = {}
        for id in pairs(NPC.worlds[key]) do ids[#ids + 1] = id end
        table.sort(ids)
        for _, id in ipairs(ids) do
            local e = NPC.worlds[key][id]
            f:write(string.format("        [%q] = { name = %q, x = %.0f, y = %.0f, z = %.0f, vendor = %s, met = %s },\n",
                id, e.name, e.x, e.y, e.z, tostring(e.vendor), tostring(e.met)))
        end
        f:write("    },\n")
    end
    f:write("}\n")
    f:close()
    NPC.dirty, NPC.savedAt = false, os.time()
end

-- Turns a conversation row or class name into something readable.
function NPC.NameOf(row, cls)
    if row and NPC.names[row] then return NPC.names[row] end
    local s = row or (cls or "NPC"):gsub("^NarrativeNPC_", ""):gsub("_C$", ""):gsub("^Human_", "")
    s = s:gsub("_", " "):gsub("(%l)(%u)", "%1 %2")
    return s
end

-- One loaded NPC: { id, name, x, y, z, vendor, state, dead }, or nil. What
-- does not change (class, conversation row, name) is read once per actor list
-- (NPC.info by address; a new list may reuse an address for another actor).
NPC.info = {}
function NPC.Read(a, list)
    if NPC.infoList ~= list then NPC.info, NPC.infoList = {}, list end
    if not Valid(a) then return nil end
    local okA, addr = pcall(function() return a:GetAddress() end)
    local s = okA and NPC.info[addr]
    if not s then
        local full
        pcall(function() full = a:GetFullName() end)
        if not full or (not list.exact and full:find("Default__", 1, true)) then return nil end
        local cls = full:match("^(%S+)") or "?"
        local row
        pcall(function()
            local r = ToStr(a.NarrativeNPC_ConversationRow.RowName)
            if type(r) == "string" and r ~= "" and r ~= "None" then row = r end
        end)
        local vendor = cls:lower():find("trader", 1, true) ~= nil
        -- Vendors can be spawned anew on each load: one entry per vendor class.
        s = { id = vendor and cls or row or (full:match("^%S+%s+(.*)$") or full), name = NPC.NameOf(row, cls),
            vendor = vendor, row = row, cls = cls }
        if okA then NPC.info[addr] = s end
    end
    local l, state, dead
    pcall(function() l = a:K2_GetActorLocation() end)
    if not l or Bag.Origin(l.X, l.Y, l.Z) then return nil end   -- not placed (yet)
    pcall(function() state = tonumber(a.NarrativeState) end)
    pcall(function() dead = a.IsDead == true end)
    return { id = s.id, name = s.name, x = l.X, y = l.Y, z = l.Z, vendor = s.vendor, state = state, dead = dead,
        row = s.row, cls = s.cls }
end

-- Note NPCs that are loaded. One counts as met when the game says contact was
-- made (NarrativeState) or you stood next to it. A remembered NPC is
-- forgotten when you are near its spot and it is not there (or it died).
-- Returns a job step (one NPC per step), or nil when there is nothing to do.
NPC.LIST_AGE = 20   -- s: the actor list is fetched again after this (or in another area)
function NPC.Update(pawn, scan)
    if not NPC.Mode() then return nil end
    local pc = GetLocalPC()
    if not pc then return nil end
    local key = Bed.WorldKey(pc)
    NPC.key = key
    NPC.n = NPC.n + 1
    local wt = NPC.worlds[key]
    if not wt then wt = {}; NPC.worlds[key] = wt end
    local p
    pcall(function() local l = pawn:K2_GetActorLocation(); p = { x = l.X, y = l.Y, z = l.Z } end)
    local list = Track.All(NPC.class, not scan and NPC.LIST_AGE or nil)
    local loaded, gone = {}, false
    return Jobs.Each(list, function(a)
        local n = NPC.Read(a, list)
        if n then loaded[#loaded + 1] = n
        elseif not Valid(a) then gone = true end
    end, function()
        -- an actor of the reused list is gone: fetch a new list next time, and
        -- forget nobody now (one that was spawned again is not in this list)
        if gone then Track.lists[NPC.class] = nil end
        NPC.Note(wt, key, loaded, p, scan, gone)
    end)
end

function NPC.Note(wt, key, loaded, p, scan, keep)
    if not NPC.logged or scan then
        NPC.logged = true
        local parts = {}
        for i, n in ipairs(loaded) do
            if i > 12 then parts[#parts + 1] = "..." break end
            parts[#parts + 1] = string.format("%s [%s] state=%s", n.name, n.row or n.cls, tostring(n.state))
        end
        local line = string.format("npcs: %d loaded (%s): %s", #loaded, key, table.concat(parts, ", "))
        if line ~= NPC.lastLine then   -- each map open scans: log only a change
            NPC.lastLine = line
            Log("%s", line)
        end
    end
    local here = {}
    for _, n in ipairs(loaded) do
        here[n.id] = true
        local e = wt[n.id]
        if n.dead then
            if e then
                wt[n.id] = nil
                NPC.dirty = true
                Log("npcs: %s is dead, forgotten", n.name)
            end
        else
            local near = p and (n.x - p.x) ^ 2 + (n.y - p.y) ^ 2 < NPC.MET_DIST ^ 2 and math.abs(n.z - p.z) < 300
            local met = (n.state or 0) >= NPC.MET_STATE or near or (e and e.met) or false
            if not e then
                wt[n.id] = { name = n.name, x = n.x, y = n.y, z = n.z, vendor = n.vendor, met = met }
                NPC.dirty = true
                if met then Log("npcs: met %s at %.0f, %.0f, %.0f", n.name, n.x, n.y, n.z) end
            else
                if met and not e.met then
                    e.met = true
                    NPC.dirty = true
                    Log("npcs: met %s", n.name)
                end
                if (e.x - n.x) ^ 2 + (e.y - n.y) ^ 2 + (e.z - n.z) ^ 2 > 500 ^ 2 or e.name ~= n.name then
                    e.x, e.y, e.z, e.name = n.x, n.y, n.z, n.name
                    NPC.dirty = true
                end
            end
        end
    end
    if p and not keep then
        for id, e in pairs(wt) do
            if not here[id] and (e.x - p.x) ^ 2 + (e.y - p.y) ^ 2 < 2500 ^ 2 and math.abs(e.z - p.z) < 500 then
                wt[id] = nil
                NPC.dirty = true
                Log("npcs: %s not at its spot any more, forgotten", e.name)
            end
        end
    end
    if NPC.dirty and os.time() - NPC.savedAt >= 10 then NPC.Save() end
end

-- The NPCs to draw in the current world, sorted by id (stable widget use).
-- Icon and colour of an NPC marker (vendor or not). Textures cached per world.
NPC.tex = {}
function NPC.IconPath(vendor)
    return vendor and (Config.VendorIcon or "/Game/Textures/GUI/icon_suitcase.icon_suitcase")
        or (Config.NPCIcon or "/Game/Textures/GUI/icon_scientist_wave.icon_scientist_wave")
end
function NPC.SetIcon(wg, vendor)
    State.Mark("npc icon find")
    local path = NPC.IconPath(vendor)
    local tex = NPC.tex[path]
    if not Valid(tex) then
        tex = FindOrLoad(path)
        NPC.tex[path] = tex
    end
    State.Mark("npc icon")
    if tex then wg.img:SetBrushFromTexture(tex, false) end
    State.Mark("npc color")
    wg.img:SetColorAndOpacity(vendor and NPC.vendorColor or NPC.color)
    wg.vendor, wg.size = vendor, nil
end

function NPC.Shown()
    local mode = NPC.Mode()
    local wt = mode and NPC.key and NPC.worlds[NPC.key]
    if not wt then return {} end
    local out = {}
    for id, e in pairs(wt) do
        if mode == "all" or e.met then out[#out + 1] = { id = id, e = e } end
    end
    table.sort(out, function(a, b) return a.id < b.id end)
    return out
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
    panelGap = 0,   -- the key, quest and legend boxes sit flush in the map's corners
    MapShadow = { R = 0, G = 0, B = 0, A = 0.95 },   -- names on the map: they sit on busy floor plans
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
-- Text scaled with SetRenderScale (when SetFont is unusable) shrinks around its
-- render pivot, so the pivot follows the slot alignment: a left-aligned text
-- keeps its left edge where it was placed.
local function Align(slot, child, alx, aly)
    slot:SetAlignment({ X = alx, Y = aly })
    pcall(function() child:SetRenderTransformPivot({ X = alx, Y = aly }) end)
end

local function Place(canvas, child, z, alx, aly)
    local slot = canvas:AddChildToCanvas(child)
    slot:SetZOrder(z or 0)
    slot:SetAnchors({ Minimum = { X = 0.5, Y = 0.5 }, Maximum = { X = 0.5, Y = 0.5 } })
    alx, aly = alx or 0.5, aly or 0.5
    if alx == 0.5 and aly == 0.5 then slot:SetAlignment({ X = 0.5, Y = 0.5 })
    else Align(slot, child, alx, aly) end
    return slot
end

local function SetText(tb, s)
    pcall(function() tb:SetText(FText(s)) end)
end

-- Widget calls cost a game call each; the map sets hundreds per update, so
-- values that did not change are skipped (last value kept per widget/slot).
State.vis = setmetatable({}, { __mode = "k" })
State.slots = setmetatable({}, { __mode = "k" })
local function Show(w, on)
    on = on and true or false
    if w == nil or State.vis[w] == on then return end
    if Valid(w) then
        w:SetVisibility(on and VIS_HIT_TEST_INVISIBLE or VIS_COLLAPSED)
        State.vis[w] = on
    end
end
local function Same(a, b) return a and math.abs(a - b) < 0.05 end
function State.Pos(slot, x, y)
    local c = State.slots[slot] or {}
    State.slots[slot] = c
    if Same(c.x, x) and Same(c.y, y) then return end
    slot:SetPosition({ X = x, Y = y })
    c.x, c.y = x, y
end
function State.Size(slot, w, h)
    local c = State.slots[slot] or {}
    State.slots[slot] = c
    if Same(c.w, w) and Same(c.h, h) then return end
    slot:SetSize({ X = w, Y = h })
    c.w, c.h = w, h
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

local GameFont
-- A failed lookup costs two blocking load attempts: retried at most every 30 s.
local function Font()
    if Valid(GameFont) then return GameFont end
    if State.fontTry and os.clock() - State.fontTry < 30 then return nil end
    State.fontTry = os.clock()
    State.Timed("font", function() GameFont = FindOrLoad(Config.Font) end)
    if not GameFont and not State.fontLogged then
        State.fontLogged = true
        Log("text: font %s not found, using the default font", tostring(Config.Font))
    end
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
    if StyleWay.font ~= "scale" then
        local font, face = Font(), FName(bold and "Bold" or "Default")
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

-- The drop shadow, about 1.5 screen pixels. Text drawn with the render-scale
-- fallback shrinks its shadow too (to well under a pixel on small map names),
-- so the offset is scaled back up.
local function SetShadow(tb, strong)
    local o = (strong and 1.5 or 1) / math.max(TextScaleOf(tb), 0.05)
    pcall(function() tb:SetShadowOffset({ X = o, Y = o }) end)
    pcall(function() tb:SetShadowColorAndOpacity(strong and Style.MapShadow or Style.Shadow) end)
end

local function StyleText(tb, size, bold, color, justify, strong)
    SetFontSize(tb, size, bold)
    SetTextColor(tb, color)
    SetShadow(tb, strong)
    pcall(function() tb:SetJustification(justify or JUSTIFY_CENTER) end)
    pcall(function() tb:SetClipping(CLIP_TO_BOUNDS) end)
end

-- The width a text block takes on screen. A layout pass measures it (call
-- only when its text or size changed); if that fails, a guess from the length
-- (wider than most text: the boxes were too wide with it).
function Style.TextWidth(tb, text, size, bold)
    local guess = (utf8.len(text) or #text) * size * PT * GLYPH_W * (bold and 1.08 or 1)
    if StyleWay.measure == false then return guess, true end
    local ok, w = pcall(function()
        tb:ForceLayoutPrepass()
        return tb:GetDesiredSize().X
    end)
    if not ok then
        StyleWay.measure = false
        Log("text: cannot measure (%s), box widths are guessed", tostring(w))
        return guess, true
    end
    if type(w) ~= "number" or w <= 0 then return guess, false end   -- not laid out yet: retry later
    w = w * TextScaleOf(tb)
    if StyleWay.measure == nil then
        StyleWay.measure = true
        Log("text: measured %q: %.0f px (guess %.0f)", text, w, guess)
    end
    return w, true
end

-- Name tags: bold, dark outline (shadow as well, in case the outline is not
-- applied), and no clipping so the outline is not cut at the text box.
local function StylePlate(tb, size)
    SetFontSize(tb, size, true, Config.NameplateOutline or 1)
    SetTextColor(tb, Config.NameplateColor or Config.OtherPlayerColor)
    SetShadow(tb)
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
    local inner = L.mapW * 0.8
    StyleText(ui.unknown, L.titleSize, false, Style.Title)
    SetTextBox(ui.unknownSlot, ui.unknown, inner, L.mapH * 0.6, 0, L.mapY)
    SetWrap(ui.unknown, inner)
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
    ui.statusText, ui.statusSize, ui.statusLines = nil, nil, nil   -- restyle on the next SetStatus
end

-- Status text: shrink the font when a line would not fit the footer width.
local function SetStatus(ui, s)
    if s == ui.statusText then return end
    ui.statusText = s
    local L = State.layout
    local size = L and FitTextSize(s, L.statusW, L.textSize) or 12
    local lines = s:find("\n", 1, true) and 2 or 1   -- one line sits in the middle of the footer
    if size ~= ui.statusSize or lines ~= ui.statusLines then
        if size ~= ui.statusSize then StyleText(ui.status, size, false, Style.Text) end
        ui.statusSize, ui.statusLines = size, lines
        if L then
            SetTextBox(ui.statusSlot, ui.status, L.statusW, lines == 1 and L.lineH or L.statusH, 0, L.footerY)
            SetWrap(ui.status, L.statusW)
        end
    end
    SetText(ui.status, s)
end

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

    ui.unknown = NewWidget("/Script/UMG.TextBlock", tree)
    ui.unknownSlot = Place(ui.root, ui.unknown, 4)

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

-- hidden: made while the map is closed (collapsed until it opens).
local function EnsureOverlay(hidden)
    if Valid(State.widget) and State.ui and Valid(State.ui.root) then return true end
    State.widget, State.ui = nil, nil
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
    if hidden then
        pcall(function() w:SetVisibility(VIS_COLLAPSED) end)
        State.widgetHidden = true
    end
    w:AddToViewport(60)
    Log("overlay created%s", hidden and " (ahead, hidden)" or "")
    return true
end

local WorldTex, WorldTexFailed = {}, {}   -- facility map layer textures by index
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

local function IsRevealed(row)
    return row ~= nil and (not Config.RequireMapItem or State.owned[row] == true)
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

local KEY_LABELS = { PAGE_UP = "PgUp", PAGE_DOWN = "PgDn", HOME = "Home", END = "End", RETURN = "Enter",
    DEL = "Del", INSERT = "Ins", ESCAPE = "Esc", SPACE = "Space", BACKSPACE = "Bksp" }
local function KeyLabel(k) return KEY_LABELS[k] or k end

-- A new world: forget what belonged to the old one, without touching it (its objects
-- may be freed; the engine already removed its viewport widgets).
local function ResetWorldState()
    State.widget, State.ui = nil, nil
    State.pc = nil
    IconCache, NPC.tex, FindMiss = {}, {}, {}
    State.detectedRow, State.level = nil, nil
    Quests.count, State.anchor = nil, nil   -- flags and map widgets are per world
    State.lastFix, State.located, State.viewU, State.viewV = nil, nil, nil, nil   -- a fix is per world
    Keypads.set = nil
    State.worldLevel = nil
    State.owned, State.ownedKnown = {}, false
    State.tick = 0
    State.layout = nil
    WorldTex, WorldTexFailed = {}, {}
    State.others, State.selfPager = {}, false
    Plates.widget, Plates.ui, Plates.hidden, Plates.info = nil, nil, false, {}
    Plates.tags = {}
    Beacons.widget, Beacons.ui, Beacons.hidden = nil, nil, false
    Beacons.tags, Beacons.pawnAddr = {}, nil
    Bag.key = nil
    State.worldKey = nil
    FindCache = {}
    Track.lists = {}
    Jobs.Reset()
    NPC.info, NPC.infoList = {}, nil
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
    -- a part that took over a part of an older map (visited.lua keeps old names)
    if mode == "visited" and l.was then
        for _, name in ipairs(l.was) do
            if Visited[name] == true then return true end
        end
    end
    -- a part of the persistent level (tunnel, hall) shows with an area it touches
    for _, name in ipairs(l.near or {}) do
        local n = LayerByLevel[name]
        if n and LayerRevealed(n) then return true end
    end
    return false
end

-- Keypads already opened. A keypad (Button_Keypad_C) sets its Activated flag
-- once its code or a hacker was used. The flag is read from the keypads in
-- loaded levels and kept per world in <mod>/keypads.lua, so opened doors stay
-- marked while their area is not loaded. The scan (FindAllOf walks every
-- object and costs a frame) runs when the map opens and every 10 s while open.
function Keypads.Key(b) return string.format("%.0f,%.0f,%.0f", b.u, b.v, b.z) end

function Keypads.Save()
    local f, err = io.open(Keypads.path, "w")
    if not f then
        Log("cannot write %s: %s", Keypads.path, tostring(err))
        return
    end
    f:write("-- Keypads you have opened, per world (marker position u,v,z). Delete to forget.\nreturn {\n")
    local wks = {}
    for wk in pairs(Keypads.worlds) do wks[#wks + 1] = wk end
    table.sort(wks)
    for _, wk in ipairs(wks) do
        local keys = {}
        for k in pairs(Keypads.worlds[wk]) do keys[#keys + 1] = k end
        table.sort(keys)
        f:write(string.format("    [%q] = {\n", wk))
        for _, k in ipairs(keys) do f:write(string.format("        [%q] = true,\n", k)) end
        f:write("    },\n")
    end
    f:write("}\n")
    f:close()
end

-- The keypad marker (one per door) a keypad actor at world location loc belongs to.
function Keypads.Marker(loc)
    local u, v = WV.ToMap(loc.X, loc.Y)
    local best, bestD = nil, 400
    for _, b in ipairs(Buttons) do
        if b.kind == "keypad" and math.abs(b.z - loc.Z) < 300 then
            local d = math.sqrt((b.u - u) ^ 2 + (b.v - v) ^ 2)
            if d < bestD then best, bestD = b, d end
        end
    end
    return best
end

-- Returns a job step (one keypad per step).
function Keypads.Scan(pc)
    local wk = Bed.WorldKey(pc)
    local set = Keypads.worlds[wk] or {}
    Keypads.worlds[wk], Keypads.set = set, set
    local doors, n = {}, 0   -- marker key -> any of its keypads opened
    local list = Track.All("Button_Keypad_C")
    return Jobs.Each(list, function(a)
        if Valid(a) and (list.exact or not a:GetFullName():find("Default__", 1, true)) then
            local loc, act
            pcall(function() loc = a:K2_GetActorLocation() end)
            pcall(function() act = a.Activated end)
            local b = loc and type(act) == "boolean" and Keypads.Marker(loc)
            if b then
                n = n + 1
                local key = Keypads.Key(b)
                doors[key] = doors[key] or act
            end
        end
    end, function()
        local changed, nOpen, nDoors = false, 0, 0
        for key, open in pairs(doors) do
            nDoors = nDoors + 1
            if open then nOpen = nOpen + 1 end
            if open and not set[key] then set[key] = true; changed = true
            elseif not open and set[key] then set[key] = nil; changed = true end
        end
        if changed then Keypads.Save() end
        if not Keypads.logged then
            Keypads.logged = true
            Log("keypads: %d loaded (on %d marked doors), %d of those doors open", n, nDoors, nOpen)
        end
    end)
end

function Keypads.IsOpen(b)
    return Keypads.set ~= nil and Keypads.set[b.key or Keypads.Key(b)] == true
end

-- Layer PNG loaded at runtime (KismetRenderingLibrary.ImportFileAsTexture2D).
-- Decoding one stalls the frame, so at most one is loaded per update
-- (State.texLoads); a layer that has to wait shows an update later.
local function WorldTexture(i)
    local t = WorldTex[i]
    if Valid(t) then return t end
    if WorldTexFailed[i] or (State.texLoads or 1) <= 0 then return nil end
    State.texLoads = (State.texLoads or 1) - 1
    local path = (WorldMapDir .. WorldLayers[i].file):gsub("/", "\\")
    local krl = Find("/Script/Engine.Default__KismetRenderingLibrary")
    local t0 = os.clock()
    local ok, tex = pcall(function() return krl:ImportFileAsTexture2D(GetLocalPC(), path) end)
    if ok and Valid(tex) then
        WorldTex[i] = tex
        local ms = (os.clock() - t0) * 1000
        if not State.worldTexLogged or ms >= 30 then
            State.worldTexLogged = true
            Log("facility map: loaded %s in %.0f ms", path, ms)
        end
        return tex
    end
    WorldTexFailed[i] = true
    Log("facility map: could not load %s (%s)", path, ok and "no texture" or tostring(tex))
    return nil
end

-- Legend: what each colour and symbol on the facility map means. A row shows
-- only while its markers are turned on (on = nil: always).
local Legend = {}
function Legend.Rows()
    local K = KeyLabel
    local function buttons() return Config.WorldMapButtons ~= false end
    return {
        { shape = "icon", icon = Config.MarkerTexture, color = Config.MarkerColor, text = "You" },
        { shape = "icon", icon = Config.MarkerTexture, color = Config.OtherPlayerColor,
          text = Config.RequirePager ~= "off" and "Other players (needs a pager locator)" or "Other players" },
        { shape = "icon", color = Bed.color, text = "Your bed",
          on = function() return Config.WorldMapBed ~= false end },
        { shape = "icon", icon = Config.DeathBagIcon or "/Game/Textures/GUI/icon_sadskull.icon_sadskull",
          color = Bag.color, text = "Your dropped bag (until picked up)",
          on = function() return Config.WorldMapDeathBag ~= false end },
        { shape = "icon", icon = Config.NPCIcon or "/Game/Textures/GUI/icon_scientist_wave.icon_scientist_wave",
          color = NPC.color, text = NPC.Mode() == "all" and "NPC (faint: not talked to yet)" or "NPC you have talked to",
          on = function() return NPC.Mode() ~= nil end },
        { shape = "icon", icon = Config.VendorIcon or "/Game/Textures/GUI/icon_suitcase.icon_suitcase",
          color = NPC.vendorColor, text = "Vendor", on = function() return NPC.Mode() ~= nil end },
        { shape = "icon", icon = Config.QuestIcon or "/Game/Textures/GUI/icon_star.icon_star", color = Quests.color,
          text = "Quest objective (where the game has a waypoint)",
          on = function() return Config.WorldMapQuests ~= false end },
        { shape = "diamond", color = WAYPOINT_COLOR,
          text = string.format("Waypoint (%s add, %s remove)", K(Config.Keys.Waypoint), K(Config.Keys.RemoveWaypoint)) },
        { shape = "bar", color = TRAM_COLOR, text = "Tram track",
          on = function() return Config.WorldMapTram ~= false end },
        { shape = "diamond", mapIcon = "tramStation", color = Style.Lit, text = "Tram station",
          on = function() return Config.WorldMapTram ~= false end },
        { shape = "square", mapIcon = "RadLeak", color = BUTTON_COLOR.weather, text = "Button: ends a radiation leak", on = buttons },
        { shape = "square", mapIcon = "Fog", color = BUTTON_COLOR.weather, text = "Button: ends fog", on = buttons },
        { shape = "square", mapIcon = "vehicle", color = BUTTON_COLOR.vehicle, text = "Button: recalls a vehicle or cart", on = buttons },
        { shape = "square", mapIcon = "keypad", color = BUTTON_COLOR.keypad, text = "Keypad: its code, or the hacker named",
          on = function() return Config.WorldMapKeypads ~= false end },
        { shape = "square", mapIcon = "keypadOpen", color = BUTTON_COLOR.keypad_open, text = "Keypad you have opened",
          on = function() return Config.WorldMapKeypads ~= false and Config.WorldMapOpenedKeypads == true end },
        { shape = "faded", color = { R = 0.55, G = 0.6, B = 0.62, A = 0.4 }, text = "Faded: another floor" },
    }
end

function Legend.Build(ui, clip)
    local tree = ui.tree
    local lg = { rows = {} }
    lg.bg = NewWidget("/Script/UMG.Image", tree)
    lg.bgSlot = Place(clip, lg.bg, 1100, 0, 0)
    lg.bg:SetColorAndOpacity({ R = 0.012, G = 0.016, B = 0.02, A = 0.82 })
    Show(lg.bg, false)
    for _, r in ipairs(Legend.Rows()) do
        local img = NewWidget("/Script/UMG.Image", tree)
        local shape = r.shape
        if shape == "icon" then
            local tex = FindOrLoad(r.icon or Config.BedIcon or "/Game/Textures/GUI/Icons/icon_bed.icon_bed")
            if tex then img:SetBrushFromTexture(tex, false) end
        elseif r.mapIcon and SetIcon(img, r.mapIcon) then
            shape = "icon"   -- the same icon as on the map
        end
        if shape == "diamond" then img:SetRenderTransformAngle(45) end
        img:SetColorAndOpacity(r.color)
        local slot = Place(clip, img, 1101)
        Show(img, false)
        local tb = NewWidget("/Script/UMG.TextBlock", tree)
        local tslot = Place(clip, tb, 1101, 0, 0.5)
        tslot:SetAutoSize(true)
        SetText(tb, r.text)
        Show(tb, false)
        lg.rows[#lg.rows + 1] = { row = r, shape = shape, img = img, slot = slot, tb = tb, tslot = tslot }
    end
    return lg
end

-- Lay the legend out in the map's bottom-left corner (or hide it).
function Legend.Refresh(lg, halfW, halfH, size, maxH)
    local rows = {}
    for _, lr in ipairs(lg.rows) do
        local on = State.legend and (lr.row.on == nil or lr.row.on())
        if on then rows[#rows + 1] = lr end
        Show(lr.img, on)
        Show(lr.tb, on)
    end
    Show(lg.bg, #rows > 0)
    if #rows == 0 then return end
    -- Smaller text when the rows would not fit in maxH (the key list is above).
    while maxH and size > 6 and 2 * math.max(4, math.floor(size * 0.6)) + #rows * math.ceil(size * PT * LINE_H) > maxH do
        size = size - 1
    end
    local lineH = math.ceil(size * PT * LINE_H)
    local sw = math.floor(size * PT * 0.8)            -- swatch size
    local pad = math.max(4, math.floor(size * 0.6))
    local longest = 1
    for _, lr in ipairs(rows) do
        if lr.size ~= size then StyleText(lr.tb, size, false, Style.Title, JUSTIFY_LEFT); lr.size, lr.w = size, nil end
        if not lr.w then
            local w, done = Style.TextWidth(lr.tb, lr.row.text, size, false)
            lr.w = done and w or nil
            longest = math.max(longest, w)
        else
            longest = math.max(longest, lr.w)
        end
    end
    local boxW = 3 * pad + sw + math.ceil(longest)
    local boxH = 2 * pad + #rows * lineH
    local x0, y0 = -halfW + Style.panelGap, halfH - Style.panelGap - boxH
    State.Size(lg.bgSlot, boxW, boxH)
    State.Pos(lg.bgSlot, x0, y0)
    local sx = x0 + pad + sw / 2
    for i, lr in ipairs(rows) do
        local y = y0 + pad + (i - 0.5) * lineH
        local shape = lr.shape
        local w, h = sw, sw
        if shape == "bar" then w, h = sw * 1.4, math.max(2, sw * 0.3)
        elseif shape == "diamond" then w, h = sw * 0.75, sw * 0.75
        elseif shape == "icon" then w, h = sw * 1.25, sw * 1.25 end
        State.Size(lr.slot, w, h)
        State.Pos(lr.slot, sx, y)
        State.Pos(lr.tslot, x0 + 2 * pad + sw, y)
    end
    lg.boxW, lg.boxH = boxW, boxH
end

-- Key help: every map key and what it does, in the map's top-right corner,
-- shown whenever the map is open (Config.WorldMapKeyHelp = false hides it).
local KeyHelp = {}
function KeyHelp.Rows()
    local K, k = KeyLabel, Config.Keys
    local rows = {
        { keys = K(k.ZoomIn) .. " / " .. K(k.ZoomOut) .. (Config.MouseWheelZoom ~= false and ", wheel" or ""),
          text = "zoom in / out" },
        { keys = "Arrows", text = "pan (Shift: small, Ctrl: big steps)" },
        { keys = K(k.Centre), text = "centre on you" },
        { keys = K(k.Waypoint), text = "add a waypoint" },
        { keys = K(k.RemoveWaypoint), text = "remove the nearest waypoint" },
        { keys = "Ctrl+" .. K(k.RemoveWaypoint), text = "remove all waypoints" },
    }
    if Config.MousePan ~= false then table.insert(rows, 3, { keys = "Mouse", text = "pan (move the mouse)" }) end
    if k.Legend then rows[#rows + 1] = { keys = K(k.Legend), text = "colour legend on / off" } end
    if k.Nameplates then rows[#rows + 1] = { keys = K(k.Nameplates), text = "nameplates on / off" } end
    rows[#rows + 1] = { keys = K(k.Toggle) .. (k.Close and k.Close ~= k.Toggle and (" / " .. K(k.Close)) or ""),
                        text = "close the map" }
    return rows
end

function KeyHelp.Build(ui, clip)
    local tree = ui.tree
    local kh = { rows = {} }
    kh.bg = NewWidget("/Script/UMG.Image", tree)
    kh.bgSlot = Place(clip, kh.bg, 1100, 0, 0)
    kh.bg:SetColorAndOpacity({ R = 0.012, G = 0.016, B = 0.02, A = 0.82 })
    Show(kh.bg, false)
    for _, r in ipairs(KeyHelp.Rows()) do
        local row = { row = r }
        for _, f in ipairs({ "k", "t" }) do
            local tb = NewWidget("/Script/UMG.TextBlock", tree)
            local slot = Place(clip, tb, 1101, 0, 0.5)
            slot:SetAutoSize(true)
            SetText(tb, f == "k" and r.keys or r.text)
            Show(tb, false)
            row[f], row[f .. "slot"] = tb, slot
        end
        kh.rows[#kh.rows + 1] = row
    end
    return kh
end

-- Lay the key help out in the top-right corner (or hide it).
function KeyHelp.Refresh(kh, halfW, halfH, size)
    local on = Config.WorldMapKeyHelp ~= false
    Show(kh.bg, on)
    for _, r in ipairs(kh.rows) do Show(r.k, on); Show(r.t, on) end
    kh.boxW, kh.boxH = nil, nil
    if not on then return end
    local lineH = math.ceil(size * PT * LINE_H)
    local pad = math.max(4, math.floor(size * 0.6))
    local kw, tw = 1, 1
    for _, r in ipairs(kh.rows) do
        if r.size ~= size then
            StyleText(r.k, size, true, Style.Title, JUSTIFY_LEFT)
            StyleText(r.t, size, false, Style.Text, JUSTIFY_LEFT)
            r.size, r.kw, r.tw = size, nil, nil
        end
        local a, b = r.kw, r.tw
        if not a then local done; a, done = Style.TextWidth(r.k, r.row.keys, size, true); r.kw = done and a or nil end
        if not b then local done; b, done = Style.TextWidth(r.t, r.row.text, size, false); r.tw = done and b or nil end
        kw, tw = math.max(kw, a), math.max(tw, b)
    end
    kw = math.ceil(kw)
    local boxW = 3 * pad + kw + math.ceil(tw)
    local boxH = 2 * pad + #kh.rows * lineH
    local x0, y0 = halfW - Style.panelGap - boxW, -halfH + Style.panelGap
    State.Size(kh.bgSlot, boxW, boxH)
    State.Pos(kh.bgSlot, x0, y0)
    for i, r in ipairs(kh.rows) do
        local y = y0 + pad + (i - 0.5) * lineH
        State.Pos(r.kslot, x0 + pad, y)
        State.Pos(r.tslot, x0 + 2 * pad + kw, y)
    end
    kh.boxW, kh.boxH = boxW, boxH
end

-- Active quests from the world flags; a quest's active sub-quests follow it.
function Quests.Update(pawn)
    if Config.WorldMapQuests == false then Quests.active, Quests.count = {}, nil return end
    -- Reading the flags costs ~10 ms (one call per flag): only when their
    -- number changed (flags are added as the story goes on).
    local arr = Find("/Script/Engine.Default__GameplayStatics"):GetGameState(pawn).WorldFlags
    local count = arr:GetArrayNum()
    if count == Quests.count then return end
    Quests.count = count
    local flags, n = {}, 0
    arr:ForEach(function(_, e)
        local s = ToStr(e:get().RowName)
        if s then flags[s] = true; n = n + 1 end
    end)
    local byRow, parent = {}, {}
    for _, q in ipairs(Quests.list) do
        byRow[q.row] = q
        for _, sub in ipairs(q.subs or {}) do parent[sub] = q.row end
    end
    local function on(q) return q and q.start and q.done and q.text ~= "" and flags[q.start] and not flags[q.done] end
    local active, names = {}, {}
    for _, q in ipairs(Quests.list) do
        if on(q) and not (parent[q.row] and on(byRow[parent[q.row]])) then
            active[#active + 1] = { q = q }
            names[#names + 1] = q.row
            for _, sub in ipairs(q.subs or {}) do
                if on(byRow[sub]) then
                    active[#active + 1] = { q = byRow[sub], sub = true }
                    names[#names + 1] = sub
                end
            end
        end
    end
    Quests.active = active
    local key = table.concat(names, ",")
    if key ~= Quests.key then
        Quests.key = key
        Log("quests: %d world flags; active: %s", n, key == "" and "none" or key)
    end
end

-- The active quests in the map's top-left corner (rows made on first use).
function Quests.Build(ui, clip)
    local qb = { rows = {}, tree = ui.tree, clip = clip }
    qb.bg = NewWidget("/Script/UMG.Image", ui.tree)
    qb.bgSlot = Place(clip, qb.bg, 1100, 0, 0)
    qb.bg:SetColorAndOpacity({ R = 0.012, G = 0.016, B = 0.02, A = 0.82 })
    Show(qb.bg, false)
    return qb
end

function Quests.Refresh(qb, halfW, halfH, size)
    local lines = {}
    if #Quests.active > 0 then lines[1] = { text = "Objectives", title = true } end
    for _, a in ipairs(Quests.active) do
        if #lines > Quests.MAX_ROWS then break end
        lines[#lines + 1] = { text = (a.sub and "   \u{2022} " or "") .. a.q.text }
    end
    for i, ln in ipairs(lines) do
        local r = qb.rows[i]
        if not r then
            r = { tb = NewWidget("/Script/UMG.TextBlock", qb.tree) }
            r.slot = Place(qb.clip, r.tb, 1101, 0, 0.5)
            r.slot:SetAutoSize(true)
            qb.rows[i] = r
        end
        if r.text ~= ln.text then SetText(r.tb, ln.text); r.text, r.w = ln.text, nil end
        if r.size ~= size or r.title ~= ln.title then
            StyleText(r.tb, size, ln.title, ln.title and Quests.color or Style.Text, JUSTIFY_LEFT)
            r.size, r.title, r.w = size, ln.title, nil
        end
    end
    for i = 1, #qb.rows do Show(qb.rows[i].tb, i <= #lines) end
    Show(qb.bg, #lines > 0)
    qb.boxW, qb.boxH = nil, nil
    if #lines == 0 then return end
    local lineH = math.ceil(size * PT * LINE_H)
    local pad = math.max(4, math.floor(size * 0.6))
    local longest = 1
    for i, ln in ipairs(lines) do
        local r = qb.rows[i]
        local w = r.w
        if not w then local done; w, done = Style.TextWidth(r.tb, ln.text, size, ln.title); r.w = done and w or nil end
        longest = math.max(longest, w)
    end
    local boxW = 2 * pad + math.ceil(longest)
    local boxH = 2 * pad + #lines * lineH
    local x0, y0 = -halfW + Style.panelGap, -halfH + Style.panelGap
    State.Size(qb.bgSlot, boxW, boxH)
    State.Pos(qb.bgSlot, x0, y0)
    for i = 1, #lines do State.Pos(qb.rows[i].slot, x0 + pad, y0 + pad + (i - 0.5) * lineH) end
    qb.boxW, qb.boxH = boxW, boxH
end

-- Widgets: a clipping canvas the size of the map, one image per layer and a
-- name per sector. Returns a job step that makes one item per step (about
-- 500 widgets in all: built at once they stalled a frame by 130 ms); ui.world
-- is set by the last step. Built after a world loads, while the map is closed
-- (or, if opened before that is done, a few ms per update).
local function BuildWorld(ui)
    local tree = ui.tree
    local w = { layers = {}, labels = {} }
    local tasks = {}
    local function add(f) tasks[#tasks + 1] = f end
    add(function()
        w.clip = NewWidget("/Script/UMG.CanvasPanel", tree)
        w.clipSlot = Place(ui.root, w.clip, 3)
        pcall(function() w.clip:SetClipping(1) end)   -- EWidgetClipping::ClipToBounds
        Show(w.clip, false)   -- shown by RefreshWorld once all is built
        -- Everything that pans sits in one inner canvas the size of the clip, so
        -- mouse panning can shift it every frame between full refreshes (PanNow).
        w.content = NewWidget("/Script/UMG.CanvasPanel", tree)
        pcall(function()
            local cs = w.clip:AddChildToCanvas(w.content)
            cs:SetAnchors({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 1, Y = 1 } })
            cs:SetOffsets({ Left = 0, Top = 0, Right = 0, Bottom = 0 })
            cs:SetZOrder(1)
        end)
    end)
    -- Marker icons first (a load can take tens of ms; best while the world is
    -- still loading). The NPC, vendor, bag and quest icons are kept loaded by
    -- the legend, which is built below.
    for _, path in ipairs({ NPC.IconPath(false), NPC.IconPath(true),
            Config.DeathBagIcon or "/Game/Textures/GUI/icon_sadskull.icon_sadskull",
            Config.QuestIcon or "/Game/Textures/GUI/icon_star.icon_star",
            Config.BedIcon or "/Game/Textures/GUI/Icons/icon_bed.icon_bed" }) do
        add(function() State.Mark("icon " .. path:match("[^%.]+$")); FindOrLoad(path) end)
    end
    for i in ipairs(WorldLayers) do
        add(function()
            local img = NewWidget("/Script/UMG.Image", tree)
            w.layers[i] = { img = img, slot = Place(w.content, img, i) }
            Show(img, false)
        end)
    end
    for i, lb in ipairs(WorldMap.labels or {}) do
        add(function()
            local tb = NewWidget("/Script/UMG.TextBlock", tree)
            local slot = Place(w.content, tb, 1000)
            slot:SetAutoSize(true)
            local text = MapsByRow[lb.row] and MapsByRow[lb.row].Name or lb.row
            SetText(tb, text)
            Show(tb, false)
            w.labels[i] = { tb = tb, slot = slot, row = lb.row, u = lb.u, v = lb.v, text = text }
        end)
    end
    -- Tram: one tinted strip per track segment (its angle never changes) and a
    -- small diamond per station. Each shows once a level near it is revealed.
    w.tramSegs, w.tramStations = {}, {}
    for _, line in ipairs(TramLines.lines or {}) do
        for j = 1, #line - 3, 2 do
            add(function()
                local u1, v1, u2, v2 = line[j], line[j + 1], line[j + 2], line[j + 3]
                local img = NewWidget("/Script/UMG.Image", tree)
                local slot = Place(w.content, img, 500)
                img:SetColorAndOpacity(TRAM_COLOR)
                local _, _, _, ang = WV.Segment(u1, v1, u2, v2, 0, 0, 1)
                img:SetRenderTransformAngle(ang)
                Show(img, false)
                w.tramSegs[#w.tramSegs + 1] = { img = img, slot = slot, u1 = u1, v1 = v1, u2 = u2, v2 = v2,
                    layers = WV.LayersAt(WorldLayers, WorldMap.uu, (u1 + u2) / 2, (v1 + v2) / 2, TramLines.margin) }
            end)
        end
    end
    for _, st in ipairs(TramLines.stations or {}) do
        add(function()
            local img = NewWidget("/Script/UMG.Image", tree)
            local slot = Place(w.content, img, 502)   -- above its plate (501) and the track (500)
            img:SetColorAndOpacity(Style.Lit)
            local icon = SetIcon(img, "tramStation")   -- else a small diamond
            if not icon then img:SetRenderTransformAngle(45) end
            Show(img, false)
            w.tramStations[#w.tramStations + 1] = { img = img, slot = slot, u = st[1], v = st[2], icon = icon,
                layers = WV.LayersAt(WorldLayers, WorldMap.uu, st[1], st[2], TramLines.margin) }
        end)
    end
    -- Buttons: the game's icon for the kind (a square if it cannot be loaded)
    -- and a short name beside it.
    w.buttons = {}
    for _, b in ipairs(Buttons) do
        add(function()
            local img = NewWidget("/Script/UMG.Image", tree)
            local slot = Place(w.content, img, 502)
            img:SetColorAndOpacity(BUTTON_COLOR[b.kind] or Style.Lit)
            local icon = SetIcon(img, ButtonIcon(b))
            Show(img, false)
            local tb = NewWidget("/Script/UMG.TextBlock", tree)
            local tslot = Place(w.content, tb, 1001, 0, 0.5)
            tslot:SetAutoSize(true)
            SetText(tb, ButtonLabel(b))
            Show(tb, false)
            if b.kind == "keypad" then b.key = Keypads.Key(b) end
            w.buttons[#w.buttons + 1] = { img = img, slot = slot, tb = tb, tslot = tslot, b = b, text = ButtonLabel(b), icon = icon,
                layers = WV.MarkerLayers(WorldLayers, WorldMap.uu, b) }
        end)
    end
    -- Bed: the game's bed icon (a plain square if it cannot be loaded) and a label.
    add(function()
        local img = NewWidget("/Script/UMG.Image", tree)
        local tex = FindOrLoad(Config.BedIcon or "/Game/Textures/GUI/Icons/icon_bed.icon_bed")
        if tex then img:SetBrushFromTexture(tex, false) end
        img:SetColorAndOpacity(Bed.color)
        local slot = Place(w.content, img, 504)
        Show(img, false)
        local tb = NewWidget("/Script/UMG.TextBlock", tree)
        local tslot = Place(w.content, tb, 1002, 0, 0.5)
        tslot:SetAutoSize(true)
        Show(tb, false)
        w.bed = { img = img, slot = slot, tb = tb, tslot = tslot }
    end)
    w.bags = {}   -- death bags: widgets on first use (RefreshWorld)
    -- Waypoints get their widgets on first use (RefreshWorld). A small cross
    -- marks the view centre while panned: that is where P drops a waypoint.
    w.waypoints = {}
    w.cross = {}
    for i, sz in ipairs({ { 14, 2 }, { 2, 14 } }) do
        add(function()
            local img = NewWidget("/Script/UMG.Image", tree)
            local slot = Place(w.clip, img, 1003)
            img:SetColorAndOpacity(WAYPOINT_COLOR)
            slot:SetSize({ X = sz[1], Y = sz[2] })
            slot:SetPosition({ X = 0, Y = 0 })
            Show(img, false)
            w.cross[i] = img
        end)
    end
    add(function() w.legend = Legend.Build(ui, w.clip) end)
    add(function() w.keyHelp = KeyHelp.Build(ui, w.clip) end)
    -- The train icon has see-through gaps; a dark plate behind it keeps the
    -- track from showing through. (Made last, so the widget order above stays.)
    for i in ipairs(TramLines.stations or {}) do
        add(function()
            local st = w.tramStations[i]
            if st and st.icon then
                st.plate = NewWidget("/Script/UMG.Image", tree)
                st.plateSlot = Place(w.content, st.plate, 501)
                st.plate:SetColorAndOpacity(TramLines.plate)
                Show(st.plate, false)
            end
        end)
    end
    add(function()
        w.quests = Quests.Build(ui, w.clip)
        w.questSpots = {}   -- quest waypoint widgets: made on first use (RefreshWorld)
        local L = State.layout
        if L then SetBox(w.clipSlot, L.mapW, L.mapH, 0, L.mapY) end
        ui.world = w
    end)
    return Jobs.Each(tasks, function(f) f() end)
end

local function HideWorld(ui)
    if ui.world then Show(ui.world.clip, false) end
end

local function WorldSpan()
    local lo, hi = WV.SpanLimits(WorldLayers, WorldMap.uu)
    State.worldSpan = Clamp(State.worldSpan or Config.WorldMapSpan or 12000, lo, hi)
    return State.worldSpan, lo, hi
end

-- Middle of the whole facility map (the view without a known position).
local function WorldCentre()
    if not State.worldCentre then
        local u0, v0, u1, v1 = math.huge, math.huge, -math.huge, -math.huge
        for _, l in ipairs(WorldLayers) do
            local a, b, c, d = WV.Box(l, WorldMap.uu)
            u0, v0, u1, v1 = math.min(u0, a), math.min(v0, b), math.max(u1, c), math.max(v1, d)
        end
        State.worldCentre = u0 < math.huge and { u = (u0 + u1) / 2, v = (v0 + v1) / 2 } or { u = 0, v = 0 }
    end
    return State.worldCentre
end

-- Shift the map contents and the player markers by (dx, dy) without a full
-- refresh (mouse panning between refreshes); RefreshWorld sets it back to 0.
-- Content sits at the anchor's translation (State.tx, ty) plus (dx, dy), the
-- mouse pan since the last refresh; the player markers (outside the content)
-- only get (dx, dy).
local function SetPanShift(ui, dx, dy)
    local w = ui.world
    if not w or not Valid(w.content) then return end
    local cx, cy = (State.tx or 0) + dx, (State.ty or 0) + dy
    if w.shiftX ~= cx or w.shiftY ~= cy then
        w.shiftX, w.shiftY = cx, cy
        pcall(function() w.content:SetRenderTranslation({ X = cx, Y = cy }) end)
    end
    if w.mShiftX == dx and w.mShiftY == dy then return end
    w.mShiftX, w.mShiftY = dx, dy
    local t = { X = dx, Y = dy }
    pcall(function() ui.marker:SetRenderTranslation(t) end)
    for _, pl in ipairs(ui.players or {}) do
        pcall(function() pl.marker:SetRenderTranslation(t); pl.label:SetRenderTranslation(t) end)
    end
end
-- Place a content widget at view position (x, y). Content positions are kept
-- relative to a fixed anchor (set again only on zoom), and the view moves by
-- translating the content: moving the view (panning, walking) changes one
-- translation instead of every widget's position.
function State.CPos(slot, x, y) State.Pos(slot, x - State.tx, y - State.ty) end

local function RefreshWorld(ui, pawn)
    local L = State.layout
    local w = ui.world
    if not w then   -- opened before the map was built: a few ms per update
        Jobs.Launch("build", BuildWorld, ui)
        Jobs.Run("build", Config.WorldMapBuildMs or 4)
        w = ui.world
        if not w then
            if not ui.drawing then
                ui.drawing = true
                SetText(ui.title, "Facility map")
                SetText(ui.unknown, "Drawing the map...")
                Show(ui.unknown, true)
                Show(ui.marker, false)
                ShowPlayers(ui, 0)
            end
            return
        end
    end
    ui.drawing = nil
    if not ui.worldOn then
        ui.worldOn = true
        Show(ui.unknown, false)
        Show(w.clip, true)
        SetText(ui.title, "Facility map")
    end
    local uu = WorldMap.uu
    local span = WorldSpan()
    local k = L.mapW / span
    local loc = pawn:K2_GetActorLocation()
    -- Without an Employee Locator you do not know where you are: no marker, no
    -- distances, and the view stays where you last had one (else mid-facility).
    local located = Config.MapNeedsLocator == false or State.selfPager
    local pu, pv, pz, plevel
    if located then
        pu, pv = WV.ToMap(loc.X, loc.Y)
        pz, plevel = loc.Z, State.worldLevel
        State.lastFix = { u = pu, v = pv, z = pz, level = plevel }
    end
    local fix = State.lastFix or WorldCentre()
    local cu, cv = (pu or fix.u) + State.panU, (pv or fix.v) + State.panV
    State.located, State.viewU, State.viewV = located, cu, cv
    -- Everything below is placed for this pan: undo any per-frame shift.
    local A = State.anchor
    if not A or A.k ~= k or A.w ~= w or math.abs((cu - A.u) * k) + math.abs((cv - A.v) * k) > 50000 then
        A = { u = cu, v = cv, k = k, w = w }
        State.anchor = A
    end
    State.tx, State.ty = -(cu - A.u) * k, -(cv - A.v) * k
    State.drawn = { u = State.panU, v = State.panV, k = k }
    SetPanShift(ui, 0, 0)
    local halfW, halfH = L.mapW / 2, L.mapH / 2

    State.Mark("layers")
    local arr = WV.Arrange(WorldLayers, uu, pz or fix.z, plevel or fix.level,
        (pz or fix.z) == nil and { faint = 0.9 } or nil)   -- no height known at all: no floor is faint
    local shown = 0
    local revealed = {}
    State.texLoads = 1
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
            State.Size(lw.slot, sw, sh)
            State.CPos(lw.slot, x, y)
            if lw.z ~= arr[i].z then lw.slot:SetZOrder(arr[i].z); lw.z = arr[i].z end
            if lw.alpha ~= a then
                lw.alpha = a
                lw.img:SetColorAndOpacity({ R = 1, G = 1, B = 1, A = a })
            end
            shown = shown + 1
        end
        Show(lw.img, tex ~= nil)
    end
    State.Mark("preload")
    -- Nothing loaded this update: preload the revealed layer nearest the view,
    -- so panning finds it ready. Its image holds it (unreferenced textures are
    -- garbage collected).
    if State.texLoads > 0 and State.tick % 6 == 0 then   -- spread out: each load stalls a frame
        local best, bestD
        for i, l in ipairs(WorldLayers) do
            if revealed[i] and not WorldTexFailed[i] and not w.layers[i].lit then
                local x, y = WV.LayerRect(l, uu, cu, cv, k)
                local d = x * x + y * y
                if not bestD or d < bestD then best, bestD = i, d end
            end
        end
        local tex = best and WorldTexture(best)
        if tex then
            w.layers[best].img:SetBrushFromTexture(tex, false)
            w.layers[best].lit = true
        end
    end

    State.Mark("trams")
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
            State.Size(sg.slot, len + th, th)   -- + th closes the joints
            State.CPos(sg.slot, x, y)
        end
        Show(sg.img, on)
    end
    local ds = Clamp(L.mapW * 0.007, 6, 10)
    for _, st in ipairs(w.tramStations) do
        local x, y = (st.u - cu) * k, (st.v - cv) * k
        local on = tramOn and math.abs(x) < halfW and math.abs(y) < halfH and near(st.layers)
        if on then
            local sz = st.icon and ds * 1.8 or ds
            State.Size(st.slot, sz, sz)
            State.CPos(st.slot, x, y)
            if st.plate then
                State.Size(st.plateSlot, sz * 1.15, sz * 1.15)
                State.CPos(st.plateSlot, x, y)
            end
        end
        Show(st.img, on)
        if st.plate then Show(st.plate, on) end
    end

    State.Mark("boxes")
    -- Legend in the bottom-left corner; button names keep clear of it.
    local size = math.floor(Clamp(L.textSize, 8, 13))
    local boxSize = math.max(size - 2, 8)
    -- Active quests (world flags) soon after opening and every 60th frame, before the box is laid out.
    if State.tick % 60 == 4 then
        local ok, err = State.Timed("quests", Quests.Update, pawn)
        if not ok and not Quests.errLogged then Quests.errLogged = true; Log("quests: %s", tostring(err)) end
    end
    KeyHelp.Refresh(w.keyHelp, halfW, halfH, boxSize)
    Quests.Refresh(w.quests, halfW, halfH, boxSize)   -- top-left, above the legend
    Legend.Refresh(w.legend, halfW, halfH, boxSize,
        2 * halfH - 3 * Style.panelGap - math.max(w.keyHelp.boxH or 0, w.quests.boxH or 0))
    State.Mark("label sizes")
    -- Names on the map shrink as you zoom out (down to 7 pt), so they do not crowd it.
    local zs = Clamp(math.sqrt((Config.WorldMapButtonLabelSpan or 9000) / span), 0.55, 1)
    local nameSize = math.max(7, math.floor(size * zs + 0.5))         -- sector names
    local bsize = math.max(7, math.floor((size - 2) * zs + 0.5))      -- button, waypoint and bed names
    local taken = {}   -- screen boxes already used by a button name or a box: { x1, y1, x2, y2 }
    if State.legend and w.legend.boxW then
        taken[#taken + 1] = { -halfW, halfH - Style.panelGap - w.legend.boxH, -halfW + Style.panelGap + w.legend.boxW, halfH }
    end
    if w.keyHelp.boxW then
        taken[#taken + 1] = { halfW - Style.panelGap - w.keyHelp.boxW, -halfH, halfW, -halfH + Style.panelGap + w.keyHelp.boxH }
    end
    if w.quests.boxW then
        taken[#taken + 1] = { -halfW, -halfH, -halfW + Style.panelGap + w.quests.boxW, -halfH + Style.panelGap + w.quests.boxH }
    end
    local function free(x1, y1, x2, y2)
        for _, t in ipairs(taken) do
            if x1 < t[3] and x2 > t[1] and y1 < t[4] and y2 > t[2] then return false end
        end
        return true
    end

    State.Mark("names")
    -- Sector names at their centre (found sectors only); drawn before button names.
    for _, lb in ipairs(w.labels) do
        local x, y = (lb.u - cu) * k, (lb.v - cv) * k
        local on = IsRevealed(lb.row) and math.abs(x) < halfW - 40 and math.abs(y) < halfH - 10
        if on then
            -- styled per label: a label first shown later (pan, zoom, new map) needs it too
            if lb.size ~= nameSize then
                StyleText(lb.tb, nameSize, true, Style.Title, nil, true)
                lb.size = nameSize
            end
            State.CPos(lb.slot, x, y)
            local hw = utf8.len(lb.text) * nameSize * PT * GLYPH_W / 2
            local hh = nameSize * PT * LINE_H / 2
            taken[#taken + 1] = { x - hw, y - hh, x + hw, y + hh }   -- button names keep clear
        end
        Show(lb.tb, on)
    end

    State.Mark("buttons")
    -- Buttons in revealed levels. Zoomed in, each is named in full; zoomed out,
    -- briefly (what a keypad needs). Weather buttons are named first, and a
    -- name that would overlap one already drawn is left out.
    local bs = Clamp(L.mapW * 0.008, 7, 11)
    local full = span <= (Config.WorldMapButtonLabelSpan or 9000)
    local textH = bsize * PT * LINE_H
    for pass = 1, 2 do
        for _, bt in ipairs(w.buttons) do
            if (bt.b.kind == "weather") == (pass == 1) then
                local x, y = (bt.b.u - cu) * k, (bt.b.v - cv) * k
                local on = ButtonKindOn(bt.b.kind) and math.abs(x) < halfW and math.abs(y) < halfH
                    and near(bt.layers)
                -- an opened keypad is left off the map (nothing left to unlock),
                -- or shown grey without a name with Config.WorldMapOpenedKeypads
                if on and bt.b.kind == "keypad" and Config.WorldMapOpenedKeypads ~= true
                        and Keypads.IsOpen(bt.b) then
                    on = false
                end
                local sz = bt.icon and bs * 1.7 or bs
                local off = (sz + bs) / 2   -- marker centre to name
                if on then
                    State.Size(bt.slot, sz, sz)
                    State.CPos(bt.slot, x, y)
                end
                Show(bt.img, on)
                local open = on and bt.b.kind == "keypad" and Keypads.IsOpen(bt.b)
                if on and bt.b.kind == "keypad" and bt.open ~= open then
                    bt.img:SetColorAndOpacity(open and BUTTON_COLOR.keypad_open or BUTTON_COLOR.keypad)
                    if bt.icon then SetIcon(bt.img, ButtonIcon(bt.b, open)) end
                    bt.open = open
                end
                local text = ButtonLabel(bt.b, not full)
                local tw = utf8.len(text) * bsize * PT * GLYPH_W
                local y1, y2 = y - textH / 2, y + textH / 2
                local left   -- nil: no room for the name; else which side of the marker
                if on and not open then
                    if x + off + tw < halfW and free(x + off, y1, x + off + tw, y2) then left = false
                    elseif x - off - tw > -halfW and free(x - off - tw, y1, x - off, y2) then left = true end
                end
                local label = left ~= nil
                if label then
                    local x1 = left and x - off - tw or x + off
                    taken[#taken + 1] = { x1, y1, x1 + tw, y2 }
                    if bt.text ~= text then SetText(bt.tb, text); bt.text = text end
                    if bt.size ~= bsize then
                        StyleText(bt.tb, bsize, true, LabelColor(BUTTON_COLOR[bt.b.kind] or Style.Lit), nil, true)
                        bt.size = bsize
                    end
                    if bt.left ~= left then
                        Align(bt.tslot, bt.tb, left and 1 or 0, 0.5)
                        bt.left = left
                    end
                    State.CPos(bt.tslot, left and x - off or x + off, y)
                end
                Show(bt.tb, label)
            end
        end
    end

    State.Mark("waypoints")
    -- Waypoints: a numbered diamond with its distance. Off-screen ones sit
    -- dimmed at the edge, in their direction.
    local ws = Clamp(L.mapW * 0.009, 8, 12)
    for i, wp in ipairs(Waypoints) do
        local ww = w.waypoints[i]
        if not ww then
            ww = {}
            ww.img = NewWidget("/Script/UMG.Image", ui.tree)
            ww.slot = Place(w.content, ww.img, 503)
            ww.img:SetColorAndOpacity(WAYPOINT_COLOR)
            ww.img:SetRenderTransformAngle(45)
            ww.tb = NewWidget("/Script/UMG.TextBlock", ui.tree)
            ww.tslot = Place(w.content, ww.tb, 1002, 0, 0.5)
            ww.tslot:SetAutoSize(true)
            w.waypoints[i] = ww
        end
        local x, y = (wp.u - cu) * k, (wp.v - cv) * k
        local inside = math.abs(x) <= halfW and math.abs(y) <= halfH
        x, y = Clamp(x, -halfW + ws, halfW - ws), Clamp(y, -halfH + ws, halfH - ws)
        State.Size(ww.slot, ws, ws)
        State.CPos(ww.slot, x, y)
        local text = located and string.format("%d  %.0f m", i, math.sqrt((wp.u - pu) ^ 2 + (wp.v - pv) ^ 2) / 100)
            or tostring(i)
        if ww.text ~= text then SetText(ww.tb, text); ww.text = text end
        if ww.size ~= bsize then StyleText(ww.tb, bsize, true, WAYPOINT_COLOR, nil, true); ww.size = bsize end
        local left = x > halfW - 90   -- near the right edge: label on the left
        if ww.left ~= left then
            Align(ww.tslot, ww.tb, left and 1 or 0, 0.5)
            ww.left = left
        end
        State.CPos(ww.tslot, left and x - ws or x + ws, y)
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
    State.Mark("bed")
    -- Bed: like a waypoint, kept at the edge when outside the view.
    if State.tick % 30 == 11 then Jobs.Launch("bed", Jobs.Once, Bed.Update, pawn, State.tick == 11) end
    local bed = Config.WorldMapBed ~= false and Bed.key and Bed.spots[Bed.key]
    local wb = w.bed
    if bed then
        local bu, bv = WV.ToMap(bed.x, bed.y)
        local bsz = Clamp(L.mapW * 0.016, 14, 22)
        local x, y = (bu - cu) * k, (bv - cv) * k
        local inside = math.abs(x) <= halfW and math.abs(y) <= halfH
        x, y = Clamp(x, -halfW + bsz / 2, halfW - bsz / 2), Clamp(y, -halfH + bsz / 2, halfH - bsz / 2)
        State.Size(wb.slot, bsz, bsz)
        State.CPos(wb.slot, x, y)
        local text = located and string.format("Bed  %.0f m", math.sqrt((bu - pu) ^ 2 + (bv - pv) ^ 2) / 100)
            or "Bed"
        if wb.text ~= text then SetText(wb.tb, text); wb.text = text end
        if wb.size ~= bsize then StyleText(wb.tb, bsize, true, Bed.color, nil, true); wb.size = bsize end
        local left = x > halfW - 90
        if wb.left ~= left then
            Align(wb.tslot, wb.tb, left and 1 or 0, 0.5)
            wb.left = left
        end
        State.CPos(wb.tslot, left and x - bsz / 2 - 2 or x + bsz / 2 + 2, y)
        local op = inside and 1.0 or 0.5
        if wb.op ~= op then
            wb.img:SetRenderOpacity(op); wb.tb:SetRenderOpacity(op); wb.op = op
        end
    end
    Show(wb.img, bed and true or false)
    Show(wb.tb, bed and true or false)
    State.Mark("bags")
    -- Death bags: like the bed, until picked up.
    if State.tick % 30 == 16 then Jobs.Launch("bag", Jobs.Once, Bag.Update, pawn, State.tick == 16) end
    local bags = Config.WorldMapDeathBag ~= false and Bag.Spots() or {}
    for i, bag in ipairs(bags) do
        local wg = w.bags[i]
        if not wg then
            wg = {}
            wg.img = NewWidget("/Script/UMG.Image", ui.tree)
            local tex = FindOrLoad(Config.DeathBagIcon or "/Game/Textures/GUI/icon_sadskull.icon_sadskull")
            if tex then wg.img:SetBrushFromTexture(tex, false) end
            wg.img:SetColorAndOpacity(Bag.color)
            wg.slot = Place(w.content, wg.img, 505)
            wg.tb = NewWidget("/Script/UMG.TextBlock", ui.tree)
            wg.tslot = Place(w.content, wg.tb, 1002, 0, 0.5)
            wg.tslot:SetAutoSize(true)
            w.bags[i] = wg
        end
        local gu, gv = WV.ToMap(bag.x, bag.y)
        local gsz = Clamp(L.mapW * 0.016, 14, 22)
        local x, y = (gu - cu) * k, (gv - cv) * k
        local inside = math.abs(x) <= halfW and math.abs(y) <= halfH
        x, y = Clamp(x, -halfW + gsz / 2, halfW - gsz / 2), Clamp(y, -halfH + gsz / 2, halfH - gsz / 2)
        State.Size(wg.slot, gsz, gsz)
        State.CPos(wg.slot, x, y)
        local text = located and string.format("Bag  %.0f m", math.sqrt((gu - pu) ^ 2 + (gv - pv) ^ 2) / 100)
            or "Bag"
        if wg.text ~= text then SetText(wg.tb, text); wg.text = text end
        if wg.size ~= bsize then StyleText(wg.tb, bsize, true, Bag.color, nil, true); wg.size = bsize end
        local left = x > halfW - 90
        if wg.left ~= left then
            Align(wg.tslot, wg.tb, left and 1 or 0, 0.5)
            wg.left = left
        end
        State.CPos(wg.tslot, left and x - gsz / 2 - 2 or x + gsz / 2 + 2, y)
        local op = inside and 1.0 or 0.5
        if wg.op ~= op then
            wg.img:SetRenderOpacity(op); wg.tb:SetRenderOpacity(op); wg.op = op
        end
        Show(wg.img, true)
        Show(wg.tb, true)
    end
    for i = #bags + 1, #w.bags do
        Show(w.bags[i].img, false)
        Show(w.bags[i].tb, false)
    end
    State.Mark("quest spots")
    -- Quest objectives: the game's waypoint of each active quest; like the bed,
    -- kept at the edge when outside the view.
    local nq = 0
    local qsz = Clamp(L.mapW * 0.016, 14, 22)
    for _, a in ipairs(Quests.active) do
        for _, sp in ipairs(a.q.spots or {}) do
            nq = nq + 1
            local wg = w.questSpots[nq]
            if not wg then
                wg = {}
                wg.img = NewWidget("/Script/UMG.Image", ui.tree)
                local tex = FindOrLoad(Config.QuestIcon or "/Game/Textures/GUI/icon_star.icon_star")
                if tex then wg.img:SetBrushFromTexture(tex, false) end
                wg.img:SetColorAndOpacity(Quests.color)
                wg.slot = Place(w.content, wg.img, 506)
                wg.tb = NewWidget("/Script/UMG.TextBlock", ui.tree)
                wg.tslot = Place(w.content, wg.tb, 1002, 0, 0.5)
                wg.tslot:SetAutoSize(true)
                w.questSpots[nq] = wg
            end
            local x, y = (sp.u - cu) * k, (sp.v - cv) * k
            local inside = math.abs(x) <= halfW and math.abs(y) <= halfH
            x, y = Clamp(x, -halfW + qsz / 2, halfW - qsz / 2), Clamp(y, -halfH + qsz / 2, halfH - qsz / 2)
            State.Size(wg.slot, qsz, qsz)
            State.CPos(wg.slot, x, y)
            local text = located and string.format("%s  %.0f m", a.q.text, math.sqrt((sp.u - pu) ^ 2 + (sp.v - pv) ^ 2) / 100)
                or a.q.text
            if wg.text ~= text then SetText(wg.tb, text); wg.text = text end
            if wg.size ~= bsize then StyleText(wg.tb, bsize, true, LabelColor(Quests.color), nil, true); wg.size = bsize end
            local left = x > 0   -- right half: name on the left, so long names stay in view
            if wg.left ~= left then
                Align(wg.tslot, wg.tb, left and 1 or 0, 0.5)
                wg.left = left
            end
            State.CPos(wg.tslot, left and x - qsz / 2 - 2 or x + qsz / 2 + 2, y)
            local op = inside and 1.0 or 0.5
            if wg.op ~= op then
                wg.img:SetRenderOpacity(op); wg.tb:SetRenderOpacity(op); wg.op = op
            end
            Show(wg.img, true)
            Show(wg.tb, true)
        end
    end
    for i = nq + 1, #w.questSpots do
        Show(w.questSpots[i].img, false)
        Show(w.questSpots[i].tb, false)
    end
    State.Mark("npcs")
    -- NPCs and vendors: an icon and the name, only inside the view.
    if State.tick % 30 == 8 then Jobs.Launch("npcs", NPC.Update, pawn, State.tick == 8) end
    -- One widget pair per NPC (by id), not per slot in the visible list: with
    -- per-slot reuse, one NPC crossing the view edge while walking or panning
    -- shifted every later marker (new text, icon, position) each update.
    -- At most 4 new pairs per update, so opening the map does not stall.
    w.npcs = w.npcs or {}
    local npcs = NPC.Shown()
    State.Mark("npc widgets")
    local nsz = Clamp(L.mapW * 0.015, 13, 20)
    local seen, made = {}, 0
    for _, it in ipairs(npcs) do
        local e = it.e
        local nu, nv = WV.ToMap(e.x, e.y)
        local x, y = (nu - cu) * k, (nv - cv) * k
        local wg = w.npcs[it.id]
        if math.abs(x) <= halfW and math.abs(y) <= halfH and (wg or made < 4) then
            seen[it.id] = true
            if not wg then
                made = made + 1
                State.Mark("npc new")
                wg = {}
                wg.img = NewWidget("/Script/UMG.Image", ui.tree)
                NPC.SetIcon(wg, e.vendor)   -- before it is on the canvas, like the bag markers
                State.Mark("npc new")
                wg.slot = Place(w.content, wg.img, 503)
                wg.tb = NewWidget("/Script/UMG.TextBlock", ui.tree)
                wg.tslot = Place(w.content, wg.tb, 1002, 0, 0.5)
                wg.tslot:SetAutoSize(true)
                w.npcs[it.id] = wg
                State.Mark("npc widgets")
            end
            if wg.vendor ~= e.vendor then
                NPC.SetIcon(wg, e.vendor)
                State.Mark("npc widgets")
            end
            State.Size(wg.slot, nsz, nsz)
            State.CPos(wg.slot, x, y)
            local op = e.met and 1.0 or 0.6
            if wg.op ~= op then
                wg.img:SetRenderOpacity(op); wg.tb:SetRenderOpacity(op); wg.op = op
            end
            if wg.text ~= e.name then SetText(wg.tb, e.name); wg.text = e.name end
            if wg.size ~= bsize then
                State.Mark("npc style")
                StyleText(wg.tb, bsize, true, LabelColor(e.vendor and NPC.vendorColor or NPC.color), nil, true)
                wg.size = bsize
                State.Mark("npc widgets")
            end
            local left = x > halfW - 90
            if wg.left ~= left then
                Align(wg.tslot, wg.tb, left and 1 or 0, 0.5)
                wg.left = left
            end
            State.CPos(wg.tslot, left and x - nsz / 2 - 2 or x + nsz / 2 + 2, y)
            Show(wg.img, true)
            Show(wg.tb, true)
        end
    end
    for id, wg in pairs(w.npcs) do
        if not seen[id] then
            Show(wg.img, false)
            Show(wg.tb, false)
        end
    end

    local panned = State.panU ~= 0 or State.panV ~= 0 or not located   -- the cross: where P drops a waypoint
    Show(w.cross[1], panned)
    Show(w.cross[2], panned)

    State.Mark("players")
    -- The player: at the centre unless the view is panned (then clamped, dimmed).
    local mx, my = -State.panU * k, -State.panV * k
    local inside = math.abs(mx) <= halfW and math.abs(my) <= halfH
    mx, my = Clamp(mx, -halfW, halfW), L.mapY + Clamp(my, -halfH, halfH)
    if located then
        State.Pos(ui.markerSlot, mx, my)
        ui.marker:SetRenderTransformAngle(WV.Heading(ControlYaw()) + 90)
        ui.marker:SetRenderOpacity(inside and 1.0 or 0.4)
        State.selfX, State.selfY = mx, my
    else
        State.selfX, State.selfY = nil, nil
    end
    Show(ui.marker, located)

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

    State.Mark("status")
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
    if not located then
        state = "No Employee Locator: your position is unknown  \u{2022}  " .. state
    end
    if shownPlayers > 0 then
        state = state .. string.format("  \u{2022}  %d other player%s", shownPlayers, shownPlayers == 1 and "" or "s")
    elseif located and #State.others > 0 and Config.RequirePager ~= "off" and not State.selfPager then
        state = state .. "  \u{2022}  equip a pager locator to see others"
    end
    -- the keys are listed in the key help box; without it, the main ones go here
    local keys = ""
    if Config.WorldMapKeyHelp == false then
        keys = string.format("\n%s/%s zoom  arrows pan  %s centre  %s waypoint  %s close",
            K(Config.Keys.ZoomIn), K(Config.Keys.ZoomOut), K(Config.Keys.Centre), K(Config.Keys.Waypoint),
            K(Config.Keys.Toggle))
    end
    SetStatus(ui, state .. keys)
end

local WheelTick   -- mouse wheel on the map; defined with the actions below
local MouseTick   -- mouse movement pans the map; defined with the actions below
local Mouse = { hooked = false, tries = 0, pc = nil, seen = false }
local MouseRelease, PanNow
local Wheel = { hooked = {}, tries = 0, ticks = 0 }

local function ShowMessage(ui, title, text)
    if ui.worldOn then
        ui.worldOn = false
        HideWorld(ui)
    end
    SetText(ui.title, title)
    SetText(ui.unknown, text)
    Show(ui.unknown, true)
    Show(ui.marker, false)
    ShowPlayers(ui, 0)
end

local function Refresh()
    State.refreshQueued = false
    if not State.visible then return end
    if not EnsureOverlay() then return end
    if State.widgetHidden then
        State.widgetHidden = false
        State.widget:SetVisibility(VIS_HIT_TEST_INVISIBLE)
        UpdateLayout(false)
    end
    local ui = State.ui
    local pawn = GetPawn()
    if not pawn then
        ShowMessage(ui, "Facility map", "")
        SetStatus(ui, "No player character.")
        return
    end
    if not WorldOn() then
        ShowMessage(ui, "Facility map", Config.WorldMap == false and "The facility map is turned off (Config.WorldMap)."
            or "The facility map files are missing (Scripts/worldmap.lua, worldmap/*.png).\nReinstall the mod.")
        SetStatus(ui, string.format("%s close", KeyLabel(Config.Keys.Toggle)))
        return
    end

    if WheelTick then WheelTick(pawn) end
    if MouseTick then MouseTick(pawn) end
    State.tick = State.tick + 1
    -- Twice a second, each in its own update (together they made one slow frame).
    local t15 = State.tick % 15
    if t15 == 1 then
        State.Timed("owned maps", function() State.owned, State.ownedKnown = ReadOwnedMaps(pawn) end)
        DetectSector(pawn)
        MarkVisited(State.worldLevel)
    elseif t15 == 3 then State.Timed("players", UpdateOthers, pawn)
    elseif t15 == 6 then UpdateLayout(false) end
    if State.tick % 300 == 1 and Config.WorldMapKeypads ~= false then Jobs.Launch("keypads", Keypads.Scan, State.pc) end
    State.Mark("world setup")
    RefreshWorld(ui, pawn)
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
        State.FreeOut(out)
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
    State.FreeOut(hit)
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

-- Waypoints in the 3D view: each waypoint's number (and distance) floats over
-- its spot, drawn on top of walls so it can be found from anywhere. Drawn by
-- the engine: a screen-space WidgetComponent on your own character, pinned to
-- the world spot (absolute location), so it stays put without lag. Placed by
-- the mod in an overlay instead with Config.WaypointMarkerMode = "overlay", or
-- when the engine way fails.
function Beacons.On() return Config.WaypointsIn3D ~= false end

-- World spot of a waypoint (map frame u = -Y, v = X). One added on a panned map
-- has no height: it floats at yours.
function Beacons.Spot(wp, loc)
    return { x = wp.v, y = -wp.u, z = (wp.z or loc.Z) + (Config.WaypointMarkerHeight or 60) }
end

function Beacons.Text(i, wp, loc)
    if Config.MapNeedsLocator ~= false and not State.selfPager then return tostring(i) end
    local dz = (wp.z or loc.Z) - loc.Z
    local d = math.sqrt((wp.v - loc.X) ^ 2 + (-wp.u - loc.Y) ^ 2 + dz ^ 2) / 100
    local text = string.format("%d  %.0f m", i, d)
    if math.abs(dz) > (Config.WaypointFloorHint or 300) then text = text .. (dz > 0 and "  up" or "  down") end
    return text
end

function Beacons.Style(tag, text, size)
    if tag.size ~= size then
        tag.size = size
        SetFontSize(tag.tb, size, true, 1)
        SetTextColor(tag.tb, WAYPOINT_COLOR)
    end
    if tag.text ~= text then tag.text = text; SetText(tag.tb, text) end
end

function Beacons.Create(pawn)
    local cls = Find("/Script/UMG.WidgetComponent")
    if not cls then error("WidgetComponent class not found") end
    local widget, tree = NewHost()
    if not widget then error(tree) end
    local tb = NewWidget("/Script/UMG.TextBlock", tree)
    tree.RootWidget = tb
    local comp = pawn:AddComponentByClass(cls, false, {
        Translation = { X = 0, Y = 0, Z = 0 },
        Rotation = { X = 0, Y = 0, Z = 0, W = 1 },
        Scale3D = { X = 1, Y = 1, Z = 1 },
    }, false)
    if not Valid(comp) then error("AddComponentByClass returned no component") end
    comp:SetAbsolute(true, true, true)                  -- pinned to the world, not to you
    comp:SetWidgetSpace(WIDGET_SPACE_SCREEN)
    comp:SetDrawAtDesiredSize(true)
    comp:SetPivot({ X = 0.5, Y = 1 })
    pcall(function() comp:SetCollisionEnabled(0) end)
    comp:SetWidget(widget)
    Show(tb, false)
    return { comp = comp, tb = tb, shown = false }
end

function Beacons.Hide(from)
    for i, tag in pairs(Beacons.tags) do
        if i >= (from or 1) and Valid(tag.tb) then ShowTag(tag, false) end
    end
    if not from and Valid(Beacons.widget) and not Beacons.hidden then
        pcall(function() Beacons.widget:SetVisibility(VIS_COLLAPSED) end)
        Beacons.hidden = true
    end
end

function Beacons.Overlay()
    if Valid(Beacons.widget) and Beacons.ui then return true end
    local ok, widget, tree, root = pcall(CreateHost)
    if not ok or not widget then
        if not Beacons.buildLogged then
            Beacons.buildLogged = true
            Log("waypoint markers not built: %s", tostring(ok and tree or widget))
        end
        return false
    end
    widget:SetVisibility(VIS_HIT_TEST_INVISIBLE)
    widget:AddToViewport(Config.NameplateZOrder or 5)
    Beacons.widget, Beacons.ui, Beacons.hidden = widget, { tree = tree, root = root }, false
    Beacons.tags = {}
    return true
end

function Beacons.Refresh(pc, pawn)
    if not Beacons.On() or #Waypoints == 0 then Beacons.Hide() return end
    local loc = pawn:K2_GetActorLocation()
    local mode = Config.WaypointMarkerMode or "engine"
    local addr = pawn:GetAddress()
    if Beacons.mode ~= mode or Beacons.pawnAddr ~= addr then
        -- mode changed, or a new body (respawn): the old markers went with the old one
        Beacons.Hide()
        if Beacons.mode ~= mode then Beacons.ok = nil end
        Beacons.mode, Beacons.pawnAddr, Beacons.tags = mode, addr, {}
        if Valid(Beacons.widget) then pcall(function() Beacons.widget:RemoveFromParent() end) end
        Beacons.widget, Beacons.ui = nil, nil
    end
    if not Beacons.size or Plates.tick % 30 == 1 then
        local w, h, sc = ViewportInfo(pc)
        Beacons.size = math.floor(Clamp(math.min(w, h) / sc * 0.015, 9, 18)
            * (Config.WaypointMarkerScale or 1) + 0.5)
    end
    if mode ~= "overlay" and Beacons.ok ~= false then
        for i, wp in ipairs(Waypoints) do
            local tag = Beacons.tags[i]
            if not (tag and Valid(tag.comp) and Valid(tag.tb)) then
                local ok, res = pcall(Beacons.Create, pawn)
                if not ok then
                    if Beacons.ok == nil then
                        Beacons.ok = false
                        Log("waypoint markers: engine-drawn markers unusable (%s), using the overlay", tostring(res))
                        Beacons.Hide()
                        Beacons.tags = {}
                    elseif not Beacons.errLogged then
                        Beacons.errLogged = true
                        Log("waypoint markers: marker not created: %s", tostring(res))
                    end
                    return
                end
                tag = res
                Beacons.tags[i] = tag
                if Beacons.ok == nil then
                    Beacons.ok = true
                    Log("waypoint markers: drawn by the engine (screen-space WidgetComponent)")
                end
            end
            local p = Beacons.Spot(wp, loc)
            if not tag.p or math.abs(tag.p.x - p.x) + math.abs(tag.p.y - p.y) + math.abs(tag.p.z - p.z) > 10 then
                local sweep = {}
                tag.comp:K2_SetWorldLocation({ X = p.x, Y = p.y, Z = p.z }, false, sweep, true)
                State.FreeOut(sweep)
                tag.p = p
            end
            Beacons.Style(tag, Beacons.Text(i, wp, loc), Beacons.size)
            ShowTag(tag, true)
        end
        Beacons.Hide(#Waypoints + 1)
        return
    end

    -- overlay: placed by the mod each tick; hidden while behind you or off screen
    local cam = CameraView(pc)
    if not cam or not Beacons.Overlay() then Beacons.Hide() return end
    local pxW, pxH, scale = ViewportInfo(pc)
    local any = false
    for i, wp in ipairs(Waypoints) do
        local lb = Beacons.tags[i]
        if not lb then
            local tb = NewWidget("/Script/UMG.TextBlock", Beacons.ui.tree)
            local slot = Place(Beacons.ui.root, tb, 1, 0.5, 1)
            slot:SetAutoSize(true)
            Show(tb, false)
            lb = { tb = tb, slot = slot, shown = false }
            Beacons.tags[i] = lb
        end
        local sx, sy = ProjectToScreen(pc, cam, Beacons.Spot(wp, loc), pxW, pxH)
        if sx and (sx < 0 or sx > pxW or sy < 0 or sy > pxH) then sx = nil end
        if sx then
            Beacons.Style(lb, Beacons.Text(i, wp, loc), Beacons.size)
            lb.slot:SetPosition({ X = (sx - pxW / 2) / scale, Y = (sy - pxH / 2) / scale })
            any = true
        end
        ShowTag(lb, sx ~= nil)
    end
    Beacons.Hide(#Waypoints + 1)
    if any and Beacons.hidden then
        Beacons.hidden = false
        Beacons.widget:SetVisibility(VIS_HIT_TEST_INVISIBLE)
    end
end

local function HideAll3D()
    HidePlates()
    Beacons.Hide()
end

local function RefreshPlates()
    Plates.queued = false
    if State.visible or not (Plates.on or Beacons.On()) then HideAll3D() return end
    Plates.tick = Plates.tick + 1
    -- Re-find the controller only now and then; GetLocalPC scans all controllers.
    local pc = GetLocalPC()
    if not pc then HideAll3D() return end
    local pawn = pc.Pawn
    if not Valid(pawn) then HideAll3D() return end
    State.Mark("players")
    if Plates.tick % 15 == 1 then UpdateOthers(pawn) end
    State.Mark("waypoint markers")
    local okB, errB = pcall(Beacons.Refresh, pc, pawn)
    if not okB and not Beacons.errLogged then
        Beacons.errLogged = true
        Log("waypoint marker error: %s", tostring(errB))
    end
    if not Plates.on then HidePlates() return end
    State.Mark("plates")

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

    State.Mark("tags")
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
    GameThread(function()
        local ok, err = State.Timed("nameplates", RefreshPlates)
        if not ok then
            Plates.queued = false
            Log("nameplate error: %s", tostring(err))
        end
    end)
end

local function QueueRefresh()
    if State.refreshQueued then return end
    State.refreshQueued = true
    GameThread(function()
        local ok, err = State.Timed("map update", Refresh)
        if not ok then
            State.refreshQueued = false
            Log("refresh error: %s", tostring(err))
        end
    end)
end

-- While the map is closed: note the level the player is in every 2 s, so the
-- facility map can reveal visited areas, where the bed is, and dropped bags.
-- One step per call, each in its own frame (together they stalled one frame
-- by 30-40 ms): "area", "bed", "bag" or "npcs".
local function QueueExplore(step)
    GameThread(function()
        local pawn = GetPawn()
        if not pawn then return end
        if step == "area" then
            State.Timed("explore: area", function()
                if (Config.WorldMapReveal or "visited") == "visited" then
                    DetectSector(pawn)
                    MarkVisited(State.worldLevel)
                end
            end)
            return
        end
        -- run by Jobs.Step, a little per frame
        if step == "npcs" then Jobs.Launch("npcs", NPC.Update, pawn)
        else Jobs.Launch(step, Jobs.Once, step == "bed" and Bed.Update or Bag.Update, pawn) end
    end, "explore " .. step)
end

-- Sky light watch (diagnostic, Config.LogSkyLight). Area changes stall 100-200 ms when
-- the game recreates the sky light ("Forcing update for all mesh draw commands:
-- Disable SkyLight / Enable SkyLight" in the game log). The player controller's
-- UpdateToNewEnvironmentFX sets its visibility (not HasDynamicSkyboxActive) and its
-- cubemap. Logs those calls; the hook fires only on FX changes, not every frame.
-- No native hook on SkyLightComponent:SetCubemap: it crashed the game at boot (UE4SS 3.0.1).
State.Sky = { pc = "/Game/Blueprints/Meta/Abiotic_PlayerController.Abiotic_PlayerController_C:UpdateToNewEnvironmentFX",
    hooked = false, tries = 0, lines = 0, dropped = 0, window = 0, calls = 0 }

function State.Sky.Log(fmt, ...)
    local now = os.clock()
    if now - State.Sky.window > 60 then
        if State.Sky.dropped > 0 then Log("sky: %d lines skipped", State.Sky.dropped) end
        State.Sky.window, State.Sky.lines, State.Sky.dropped = now, 0, 0
    end
    if State.Sky.lines >= 40 then State.Sky.dropped = State.Sky.dropped + 1 return end
    State.Sky.lines = State.Sky.lines + 1
    Log("sky %.3f: " .. fmt, now, ...)
end

function State.Sky.State(pc)
    local s = {}
    pcall(function() s.flag = pc.HasDynamicSkyboxActive end)
    pcall(function()
        local c = pc.Global_SkyLight.LightComponent
        s.vis = c:IsVisible()
        s.cube = c.Cubemap and Valid(c.Cubemap) and c.Cubemap:GetFName():ToString() or "none"
        s.int = c.Intensity
    end)
    return s
end

function State.Sky.Str(s)
    return string.format("dynSky=%s visible=%s cube=%s int=%s", tostring(s.flag), tostring(s.vis),
        tostring(s.cube), s.int and string.format("%.3f", s.int) or "?")
end

-- After a long frame: the sky light now, how recently the FX changed, and every
-- SkyLight actor in the world (a second one streaming in or out also rebuilds).
-- At most every 20 s; runs only after a hitch.
function State.Sky.AfterHitch(gap)
    if Config.LogSkyLight ~= true or gap < 100 or os.clock() - (State.Sky.dumpAt or -99) < 20 then return end
    State.Sky.dumpAt = os.clock()
    local pc = GetLocalPC()
    if not pc then return end
    local since = State.Sky.at and string.format("%.2f s", os.clock() - State.Sky.at) or "never"
    local parts = {}
    pcall(function()
        local cls = Find("/Script/Engine.SkyLight")
        local out = {}
        Find("/Script/Engine.Default__GameplayStatics"):GetAllActorsOfClass(pc, cls, out)
        State.FreeOut(out)
        for _, v in ipairs(out) do
            local okg, a = pcall(function() return v:get() end)
            if not okg then a = v end
            local d = "?"
            pcall(function()
                local c = a.LightComponent
                d = string.format("%s vis=%s cube=%s source=%s realtime=%s mobility=%s", a:GetFullName():match("[^%.:]+%.[^%.:]+:PersistentLevel%.(.*)$")
                    or a:GetFullName(), tostring(c:IsVisible()),
                    c.Cubemap and Valid(c.Cubemap) and c.Cubemap:GetFName():ToString() or "none",
                    tostring(c.SourceType), tostring(c.bRealTimeCapture), tostring(c.Mobility))
                d = a:GetFullName():match("/Game/Maps/([^%.]+)") .. ":" .. d
            end)
            parts[#parts + 1] = d
        end
    end)
    Log("sky after %.0f ms hitch: %s; last env fx %s ago (#%d); sky lights: %s", gap,
        State.Sky.Str(State.Sky.State(pc)), since, State.Sky.calls, #parts > 0 and table.concat(parts, ", ") or "none")
end

function State.Sky.Hook()
    if State.Sky.hooked or State.Sky.tries >= 5 or Config.LogSkyLight ~= true or not GetLocalPC() then return end
    State.Sky.tries = State.Sky.tries + 1
    -- pre-hook only (like the mod's other hooks): each call logs the state the last one left
    -- Logs a call only when the light's visibility, cubemap or skybox flag differs from
    -- the last call, or after 2 s without calls (fades call it every frame).
    local ok, err = pcall(RegisterHook, State.Sky.pc, function(ctx)
        local now = os.clock()
        State.Sky.calls = State.Sky.calls + 1
        State.Sky.at = now
        local s = State.Sky.State(ctx:get())
        local key = tostring(s.flag) .. tostring(s.vis) .. tostring(s.cube)
        if key ~= State.Sky.key or now - (State.Sky.prev or 0) > 2 then
            State.Sky.Log("env fx #%d at %s", State.Sky.calls, State.Sky.Str(s))
        end
        State.Sky.key, State.Sky.prev = key, now
    end)
    State.Sky.hooked = ok
    Log("sky watch: %s", ok and "hooked UpdateToNewEnvironmentFX" or ("cannot hook: " .. tostring(err)))
end

-- Area change hitch fix (Config.FixLightingScenarioLevels). Facility_Labs is saved as a
-- lighting scenario level (ULevel.bIsLightingScenario), although no map has built lighting.
-- Each time such a streamed level is shown or hidden, the engine rebuilds every
-- component's render state (FScene::OnLevelAdded/RemovedFromWorld ->
-- UWorld::PropagateLightingScenarioChange; "Forcing update for all mesh draw commands:
-- Disable SkyLight / Enable SkyLight" in the game log): a 100-650 ms frame.
-- The engine reads the flag when the level has finished being added or is removed, so
-- clearing it on the loaded level before then skips the rebuild. The persistent level
-- keeps its flag. Per run: the level being made visible (one read), and a few streaming
-- levels, round robin.
State.LevelFix = { at = 1, per = 8, named = {}, nextTry = 0 }

function State.LevelFix.Clear(world, lv)
    if not Valid(lv) or lv.bIsLightingScenario ~= true then return end
    if SameObject(lv, world.PersistentLevel) then return end
    local name = LevelOf(lv) or tostring(lv:GetFullName())
    lv.bIsLightingScenario = false
    if lv.bIsLightingScenario ~= false then
        State.LevelFix.off = true
        Log("level fix: cannot clear the lighting scenario flag of %s, giving up", name)
        return
    end
    if not State.LevelFix.named[name] then
        State.LevelFix.named[name] = true
        Log("level fix: cleared the lighting scenario flag of %s (no render rebuild when it shows or hides)", name)
    end
end

function State.LevelFix.Run()
    local F = State.LevelFix
    if F.off or os.clock() < F.nextTry then return end
    local pc = GetLocalPC()   -- none yet: wait a second
    if not pc then F.nextTry = os.clock() + 1 return end
    local world = pc:GetWorld()
    if not Valid(world) then return end
    F.Clear(world, world.CurrentLevelPendingVisibility)
    local levels = world.StreamingLevels
    local from = F.at
    if from > levels:GetArrayNum() then from = 1 end
    local to, k = from + F.per - 1, 0
    levels:ForEach(function(_, elem)
        k = k + 1
        if k < from then return end
        if k > to then return true end
        local s = elem:get()
        if Valid(s) then F.Clear(world, s.LoadedLevel) end
    end)
    F.at = to + 1
end


-- While the map is closed: build its widgets ahead (a few ms a frame), and
-- read what the first update needs (quests, opened keypads), so opening the
-- map does not stall. Starts as soon as there is a player character.
function State.Prebuild()
    if State.visible then return end
    local pawn = GetPawn()
    if not pawn or not EnsureOverlay(true) then return end
    Jobs.Launch("build", BuildWorld, State.ui)
    if Quests.count == nil then Jobs.Launch("quests", Jobs.Once, Quests.Update, pawn) end
    if Config.WorldMapKeypads ~= false and not Keypads.set then Jobs.Launch("keypads", Keypads.Scan, State.pc) end
    -- the map's input hooks (once a game session), one per frame
    Jobs.Start("hooks", Jobs.Each({ Wheel.Hook, Mouse.Hook }, function(f) f(pawn) end))
end

local function StartLoop()
    if State.loopStarted then return end
    State.loopStarted = true
    local n = 0
    local every = math.max(1, math.floor(2000 / math.max(Config.UpdateIntervalMs, 1)))
    LoopAsync(Config.UpdateIntervalMs, function()
        n = n + 1
        -- Hitch log: a gap between game-thread runs means a stalled frame.
        if Config.LogHitches ~= false then
            GameThread(function()
                local now = os.clock()
                local gap = State.gtLast and (now - State.gtLast) * 1000 - Config.UpdateIntervalMs
                State.gtLast = now
                -- mod: time in the mod's own tasks since the last check (the rest is the game)
                if gap and gap >= (Config.HitchLogMs or 50) and gap < 5000 then
                    Log("hitch: ~%.0f ms frame (mod %.0f ms; area %s)", gap, State.modMs, tostring(State.level))
                    State.hitchAt = now
                    State.Sky.AfterHitch(gap)
                end
                State.modMs = 0
            end, "hitch")
        end
        if Config.FixLightingScenarioLevels ~= false and not State.LevelFix.off then
            GameThread(function()
                local ok, err = State.Timed("level fix", State.LevelFix.Run)
                if not ok and not State.LevelFix.errLogged then
                    State.LevelFix.errLogged = true
                    Log("level fix: %s", tostring(err))
                end
            end, "levelfix")
        end
        if not State.engineSet and (n - 1) % every == 0 then
            GameThread(function() State.Timed("engine settings", State.ApplyEngineSettings) end, "engine")
        end
        if not State.Sky.hooked and State.Sky.tries < 5 and Config.LogSkyLight == true and (n - 1) % every == 0 then
            GameThread(State.Sky.Hook, "sky")
        end
        if State.visible then QueueRefresh()
        else
            if Plates.on or (Beacons.On() and #Waypoints > 0) then QueuePlates() end
            -- the area every ~2 s; bed, bag and NPCs every ~6 s, each in another frame
            if WorldOn() and ((Config.WorldMapReveal or "visited") == "visited" or Config.WorldMapBed ~= false
                    or Config.WorldMapDeathBag ~= false or NPC.Mode()) then
                local c = n % (3 * every)
                if n % every == 0 then QueueExplore("area")
                elseif c == math.floor(every / 4) then QueueExplore("bed")
                elseif c == math.floor(every / 2) then QueueExplore("bag")
                elseif c == math.floor(3 * every / 4) then QueueExplore("npcs") end
            end
            -- (only once nothing has stalled for 5 s: a load while the game streams waits for it)
    if Config.WorldMapPrebuild ~= false and n % 15 == 7 and WorldOn() and not Jobs.Running("build")
            and os.clock() - (State.hitchAt or -1e9) > 5
                    and not (State.ui and State.ui.world) then
                GameThread(State.Prebuild, "prebuild")
            end
        end
        -- Scans and the map build: a little each tick (Jobs).
        if Jobs.order[1] then
            GameThread(function()
                State.Timed("jobs", Jobs.Step, State.visible and 2 or 1.5)
            end, "jobs")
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
        if Config.WorldMapRecentreOnOpen ~= false then State.panU, State.panV = 0, 0 end   -- open centred on you
        GameThread(HideAll3D)    -- the map covers the 3D view
        State.tick = 0
        StartLoop()
        QueueRefresh()
    else
        -- Keep the widget (collapsed) and reuse it on the next show; it is only
        -- rebuilt when it became invalid (new world).
        GameThread(function()
            if not State.visible then MouseRelease() end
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
    else GameThread(HidePlates) end
end

-- Facility map zoom: step < 0 zooms in.
local function Zoom(step)
    if not State.visible or not WorldOn() then return end
    local span, lo, hi = WorldSpan()
    State.worldSpan = Clamp(span * (step < 0 and 1 / 1.5 or 1.5), lo, hi)
    QueueRefresh()
end

-- Mouse wheel on the open map. The game scrolls the hotbar with the wheel
-- through the input actions NextHotbarItem (wheel down) and PreviousHotbarItem
-- (wheel up) on the player blueprint. UE4SS key binds cannot see the wheel, so
-- the mod hooks those two events: while the map is open a notch zooms and
-- the hotbar slot from before the scroll is put back.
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
        Zoom(step)
        GameThread(function() pcall(RestoreHotbar, GetPawn()) end)
    end
end

-- Called from Refresh (game thread) while the map is open.
function Wheel.Hook()
    if Config.MouseWheelZoom == false then return end
    State.Mark("hook wheel")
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
end
WheelTick = function(pawn)
    if Config.MouseWheelZoom == false then return end
    Wheel.Hook()
    if Wheel.ticks > 0 then
        Wheel.ticks = Wheel.ticks - 1
        RestoreHotbar(pawn)
        if Wheel.ticks == 0 then Wheel.keep = nil end
    else
        Wheel.last = HotbarIndex(pawn)
    end
end

-- Mouse movement on the open map pans it, and the camera stays still. The
-- player blueprint's look events (InpAxisEvt_Turn / _LookUp, every frame)
-- are hooked to add up the movement; look input is ignored while the map is
-- open (SetIgnoreLookInput, given back when it closes).
local function OnLook(axis)
    return function(_, value)
        if not State.visible or Config.MousePan == false then return end
        local v = 0
        pcall(function() v = value:get() end)
        if type(v) ~= "number" or v ~= v or v == 0 then return end
        if not Mouse.seen then
            Mouse.seen = true
            Log("mouse pan: first movement (%s %.2f)", axis == "u" and "turn" or "look up", v)
        end
        -- Moving the mouse moves the view the same way, like looking around.
        local f = (State.worldSpan or 12000) * 0.004 * (Config.MousePanSpeed or 1)
        if axis == "u" then State.panU = State.panU + v * f
        else State.panV = State.panV + v * f * (Config.MousePanInvertY and -1 or 1) end
        PanNow()
    end
end

-- Called every frame from the look hooks (game thread): shift what is drawn
-- by the pan since the last full refresh, so panning is as smooth as the
-- frame rate; the next refresh redraws everything at the new pan.
PanNow = function()
    local ui, d = State.ui, State.drawn
    if not ui or not ui.world or not ui.worldOn or not d then return end
    SetPanShift(ui, -(State.panU - d.u) * d.k, -(State.panV - d.v) * d.k)
end

-- The look event names end in a number that differs per build: find them.
local function FindLookEvents(pawn)
    local found = {}
    local cls
    pcall(function() cls = pawn:GetClass() end)
    for _ = 1, 4 do
        if not Valid(cls) then break end
        pcall(function()
            cls:ForEachFunction(function(fn)
                local name = fn:GetFName():ToString()
                for _, a in ipairs({ { "u", "^InpAxisEvt_Turn_K2Node" }, { "v", "^InpAxisEvt_LookUp_K2Node" } }) do
                    if not found[a[1]] and name:find(a[2]) then
                        found[a[1]] = (fn:GetFullName():gsub("^%S+%s+", ""))
                    end
                end
            end)
        end)
        if found.u and found.v then break end
        local super
        pcall(function() super = cls:GetSuperStruct() end)
        cls = super
    end
    return found
end

-- A new world (our controller changed; see GameThread).
OnNewWorld = function(name)
    Mouse.pc = nil
    ResetWorldState()
    State.hitchAt = os.clock()   -- the map is built ahead once loading has settled (5 s)
    Log("new world (%s): dropped the old world's objects", name)
end

-- Give look input back (map closed, mouse panning off, or a new world).
MouseRelease = function()
    if Mouse.pc and Valid(Mouse.pc) then
        pcall(function() Mouse.pc:SetIgnoreLookInput(false) end)
    end
    Mouse.pc = nil
end

-- Called from Refresh (game thread) while the map is open.
function Mouse.Hook(pawn)
    if Config.MousePan == false or Mouse.hooked or Mouse.tries >= 3 then return end
    State.Mark("hook mouse")
    do
        Mouse.tries = Mouse.tries + 1   -- the class is loaded once a player exists
        local ev = FindLookEvents(pawn)
        if ev.u and ev.v then
            local ok1, e1 = pcall(RegisterHook, ev.u, OnLook("u"))
            local ok2, e2 = pcall(RegisterHook, ev.v, OnLook("v"))
            Mouse.hooked = ok1 and ok2
            Log("mouse pan: %s (%s, %s)", Mouse.hooked and "hooked the look events" or "cannot hook",
                ok1 and ev.u or tostring(e1), ok2 and ev.v or tostring(e2))
        else
            Log("mouse pan: look events not found on %s", pawn:GetFullName())
        end
    end
end
MouseTick = function(pawn)
    if Config.MousePan == false then MouseRelease() return end
    Mouse.Hook(pawn)
    if not Mouse.hooked then return end
    local pc = GetLocalPC()
    if pc and not (Mouse.pc and SameObject(Mouse.pc, pc)) then
        MouseRelease()
        if pcall(function() pc:SetIgnoreLookInput(true) end) then Mouse.pc = pc end
    end
end

local function Recentre()
    if not State.visible then return end
    State.panU, State.panV = 0, 0
    QueueRefresh()
end

local function ToggleLegend()
    if not State.visible or not WorldOn() then return end
    State.legend = not State.legend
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
    if State.located == false and State.viewU then return State.viewU, State.viewV, nil end   -- no locator
    local pu, pv = WV.ToMap(loc.X, loc.Y)
    return pu + State.panU, pv + State.panV, loc
end

local function WaypointKeysActive()
    return State.visible and WorldOn()
end

local function AddWaypoint()
    if not WaypointKeysActive() then return end
    GameThread(function()
        local pawn = GetPawn()
        if not pawn then return end
        if #Waypoints >= MAX_WAYPOINTS then
            Log("waypoints: %d is the limit; remove one first", MAX_WAYPOINTS)
            return
        end
        local u, v, loc = ViewCentre(pawn)
        local here = loc and State.panU == 0 and State.panV == 0
        Waypoints[#Waypoints + 1] = { u = u, v = v, z = here and loc.Z or nil }
        SaveWaypoints()
        Log("waypoint %d added", #Waypoints)
        QueueRefresh()
    end)
end

-- Remove the waypoint nearest the view centre, or all of them.
local function RemoveWaypoint(all)
    if not WaypointKeysActive() then return end
    if #Waypoints == 0 and (all or #Bag.Spots() == 0) then return end
    if all then
        for i = #Waypoints, 1, -1 do Waypoints[i] = nil end
        SaveWaypoints()
        Log("waypoints cleared")
        QueueRefresh()
        return
    end
    GameThread(function()
        local pawn = GetPawn()
        if not pawn then return end
        local u, v = ViewCentre(pawn)
        local best, bestD
        for i, wp in ipairs(Waypoints) do
            local d = (wp.u - u) ^ 2 + (wp.v - v) ^ 2
            if not bestD or d < bestD then best, bestD = i, d end
        end
        -- A death bag marker nearer the view centre goes instead (one that is stale).
        local bags, bag, bagD = Bag.Spots(), nil, nil
        if Config.WorldMapDeathBag ~= false then
            for i, b in ipairs(bags) do
                local bu, bv = WV.ToMap(b.x, b.y)
                local d = (bu - u) ^ 2 + (bv - v) ^ 2
                if not bagD or d < bagD then bag, bagD = i, d end
            end
        end
        if bag and (not bestD or bagD < bestD) then
            table.remove(bags, bag)
            Bag.Save()
            Log("death bag marker %d removed", bag)
            QueueRefresh()
            return
        end
        if not best then return end
        table.remove(Waypoints, best)
        SaveWaypoints()
        Log("waypoint %d removed", best)
        QueueRefresh()
    end)
end

-- Arrows pan the facility map by a tenth of the view per plain step (8).
local function Pan(du, dv)
    if not (State.visible and WorldOn()) then return end
    local f = (State.worldSpan or 12000) * 0.1 / 8
    State.panU, State.panV = State.panU + du * f, State.panV + dv * f
    QueueRefresh()
end

local function DumpDiagnostics()
    GameThread(function()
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
        Log("Level: %s -> map row %s, facility map layer %s", tostring(level),
            tostring(level and RowForLevel(level)), tostring(State.worldLevel))
        Keypads.logged = false   -- the scan logs its counts again
        local ok = pcall(function() Jobs.Finish(Keypads.Scan(pc)) end)
        local nOpen = 0
        for _ in pairs(Keypads.set or {}) do nOpen = nOpen + 1 end
        Log("Keypads: scan ok=%s, %d marked doors opened in this world (%s)", tostring(ok), nOpen,
            tostring(Bed.WorldKey(pc)))
        pcall(function()
            local d = Bag.DeathLocation(pawn)
            Log("Death bag: CurrentDeathLocation %s, %d marked here",
                d and string.format("%.0f, %.0f, %.0f", d.x, d.y, d.z) or "none/unreadable", #Bag.Spots())
            for _, c in ipairs(Bag.Corpses(pawn)) do
                Log("  bag at %.0f, %.0f, %.0f looted=%s yours=%s", c.x, c.y, c.z, tostring(c.looted), tostring(c.mine))
            end
        end)
        local comp = GetProgressionComponent(pawn)
        Log("ProgressionComponent: %s", comp and comp:GetFullName() or "NOT FOUND")
        local owned, ok = ReadOwnedMaps(pawn)
        local names = {}
        for k in pairs(owned) do names[#names + 1] = k end
        table.sort(names)
        Log("CurrentMaps (read ok=%s): %s", tostring(ok), table.concat(names, ", "))
        local rows, readable = InventoryRows(pawn)
        Log("Pager rule %s: self has pager=%s (inventories readable=%s); items: %s", tostring(Config.RequirePager),
            tostring(HasPager(pawn)), tostring(readable), table.concat(rows, ", "))
        UpdateOthers(pawn)
        for _, o in ipairs(State.others) do
            local oRows, oReadable = InventoryRows(o.pawn)
            Log("  other player %-20s pager=%-5s inv readable=%s (%d items) shown=%s", o.name,
                tostring(o.pager), tostring(oReadable), #oRows, tostring(OtherVisible(o)))
        end
        Log("Waypoint markers: %s, mode %s, engine-drawn ok=%s, %d waypoints", tostring(Beacons.On()),
            tostring(Config.WaypointMarkerMode or "engine"), tostring(Beacons.ok), #Waypoints)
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

-- Key binds fire whatever the game is doing: while it shows the mouse cursor (a
-- text box such as naming a crate, chat, menus, inventory) the key opens nothing.
Bind(Config.Keys.Toggle, nil, function()
    if State.visible then SetVisible(false) return end
    GameThread(function()
        if State.visible then return end
        local pc = GetLocalPC()
        local ok, cursor = pcall(function() return pc.bShowMouseCursor end)
        if ok and cursor == true then
            if not State.cursorLogged then
                State.cursorLogged = true
                Log("map key ignored: the game shows the mouse cursor (typing or in a menu)")
            end
            return
        end
        SetVisible(true)
    end, "open")
end)
if Config.Keys.Close and Config.Keys.Close ~= Config.Keys.Toggle then
    Bind(Config.Keys.Close, nil, function() if State.visible then SetVisible(false) end end)
end
Bind(Config.Keys.ZoomIn, nil, function() Zoom(-1) end)
Bind(Config.Keys.ZoomOut, nil, function() Zoom(1) end)
Bind(Config.Keys.Centre, nil, Recentre)
if Config.Keys.Legend then Bind(Config.Keys.Legend, nil, ToggleLegend) end
if Config.Keys.Nameplates then Bind(Config.Keys.Nameplates, nil, ToggleNameplates) end
Bind(Config.Keys.Waypoint, nil, AddWaypoint)
-- Del: the waypoint nearest the view centre; Ctrl+Del: all waypoints.
Bind(Config.Keys.RemoveWaypoint, nil, function() RemoveWaypoint(false) end)
Bind(Config.Keys.RemoveWaypoint, { ModifierKey.CONTROL }, function() RemoveWaypoint(true) end)
Bind(Config.Keys.Debug, { ModifierKey.CONTROL }, DumpDiagnostics)

for _, st in ipairs({ { nil, 8 }, { { ModifierKey.SHIFT }, 1 }, { { ModifierKey.CONTROL }, 40 } }) do
    local mods, step = st[1], st[2]
    Bind("LEFT_ARROW", mods, function() Pan(-step, 0) end)
    Bind("RIGHT_ARROW", mods, function() Pan(step, 0) end)
    Bind("UP_ARROW", mods, function() Pan(0, -step) end)
    Bind("DOWN_ARROW", mods, function() Pan(0, step) end)
end

-- Heap census for the timing line: entries reachable from each of the mod's tables
-- (and UE4SS's registry), to find one that keeps growing. A visit budget keeps it
-- cheap; "+" marks a count cut short by the budget.
function State.Census()
    local roots = {
        { "State", State }, { "Plates", Plates }, { "NPC", NPC },
        { "Roster", Roster }, { "Track", Track }, { "Beacons", Beacons }, { "Jobs", Jobs },
        { "Bed", Bed }, { "Bag", Bag }, { "Keypads", Keypads }, { "Quests", Quests },
        { "TextScale", TextScale }, { "IconCache", IconCache }, { "Find", { FindCache, FindKeep, FindMiss } },
        { "Legend", Legend }, { "KeyHelp", KeyHelp }, { "Mouse", Mouse }, { "Wheel", Wheel },
    }
    local t0 = os.clock()
    local seen, parts, budget = {}, {}, 30000   -- ~3 ms
    for _, r in ipairs(roots) do
        local n, stack = 0, { r[2] }
        seen[r[2]] = true
        while #stack > 0 and budget > 0 do
            local t = table.remove(stack)
            for k, v in next, t do
                n, budget = n + 1, budget - 1
                if type(v) == "table" and not seen[v] then seen[v] = true; stack[#stack + 1] = v end
                if type(k) == "table" and not seen[k] then seen[k] = true; stack[#stack + 1] = k end
                if budget <= 0 then break end
            end
        end
        parts[#parts + 1] = string.format("%s %d%s", r[1], n, budget <= 0 and "+" or "")
    end
    -- registry: its length, and what its newest 200 entries are (type, metatable
    -- name or function source); a count that only grows is a leak in UE4SS's refs
    local reg = debug.getregistry()
    local len, kinds, order = #reg, {}, {}
    for i = math.max(1, len - 199), len do
        local v = reg[i]
        local k = type(v)
        if k == "userdata" or k == "table" then
            local mt = getmetatable(v)
            local nm = type(mt) == "table" and rawget(mt, "__name")
            if nm then k = k .. ":" .. tostring(nm) end
            if k == "table" then   -- its keys (up to 6) and size tell which call made it
                local ks, n = {}, 0
                for kk in next, v do
                    n = n + 1
                    if n <= 6 then ks[#ks + 1] = tostring(kk) end
                end
                table.sort(ks)
                k = string.format("table{%s%s}", table.concat(ks, ","), n > 6 and (",.. " .. n) or "")
            end
        elseif k == "function" then
            local info = debug.getinfo(v, "S")
            k = "function:" .. tostring(info and info.short_src):match("[^/\\]*$") .. ":" .. tostring(info and info.linedefined)
        end
        if not kinds[k] then kinds[k] = 0; order[#order + 1] = k end
        kinds[k] = kinds[k] + 1
    end
    local rk = {}
    for _, k in ipairs(order) do rk[#rk + 1] = k .. " " .. kinds[k] end
    return string.format("; tables (%.1f ms): %s; registry %d (newest: %s)", (os.clock() - t0) * 1000,
        table.concat(parts, ", "), len, table.concat(rk, ", "))
end

if Plates.on or Beacons.On() or (WorldOn() and (Config.WorldMapReveal or "visited") == "visited")
        or Config.FixLightingScenarioLevels ~= false then StartLoop() end

Log("loaded: facility map %s (%d layers), %d paper maps tracked; toggle with %s, Ctrl+%s for diagnostics",
    WorldOn() and "on" or "off", #WorldLayers, #MapOrder, Config.Keys.Toggle, Config.Keys.Debug)
