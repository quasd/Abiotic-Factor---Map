-- Exercises Scripts/main.lua against a minimal mock of the UE4SS Lua API.
-- It cannot prove the game accepts the calls, but it catches Lua runtime errors
-- and checks the overlay / fog / facility map logic end to end.
-- Run: lua5.4 tests/test_main_mock.lua   (from the repo root)

local tmp = os.tmpname(); os.remove(tmp)
assert(os.execute(string.format("mkdir -p %q && cp -r mod/AbioticMap %q/", tmp, tmp)))
local scripts = tmp .. "/AbioticMap/Scripts"
-- A small facility map: Office 1 and 2 stacked (found / not found), the Lab
-- elsewhere and far below (no paper map), and two parts of the persistent
-- level: one touching Office 1, one on its own (it took over an old part
-- named after the Lab: "was", so a visit to the Lab reveals it too).
do
    local f = assert(io.open(scripts .. "/worldmap.lua", "w"))
    f:write([[return {
  uu = 10,
  layers = {
    { level = "Facility_Office1", row = "Map_Office1", file = "Facility_Office1.png", u0 = -1000, v0 = -1000, w = 200, h = 200, zmin = 0, zmax = 400 },
    { level = "Facility_Office2", row = "Map_Office2", file = "Facility_Office2.png", u0 = -1000, v0 = -1000, w = 200, h = 200, zmin = 600, zmax = 1000 },
    { level = "Facility_Lab", row = nil, file = "Facility_Lab.png", u0 = 3000, v0 = -1000, w = 200, h = 200, zmin = -2000, zmax = -1500 },
    { level = "Facility#1", row = nil, file = "Facility_part01.png", u0 = -1000, v0 = 1000, w = 200, h = 100, zmin = 0, zmax = 400, part = true, near = { "Facility_Office1" } },
    { level = "Facility#2", row = nil, file = "Facility_part02.png", u0 = 3000, v0 = 1000, w = 200, h = 100, zmin = 0, zmax = 400, part = true, near = {  }, was = { "Facility_Lab" } },
  },
  labels = { { row = "Map_Office1", u = 0, v = 0 }, { row = "Map_Office2", u = 0, v = 0 } },
}]])
    f:close()
end
-- One tram line from Office 1 (u -1000..1000) to the Lab (u 3000..5000), a
-- station in the Lab.
do
    local f = assert(io.open(scripts .. "/tramlines.lua", "w"))
    f:write([[return { lines = { { 0, 0, 2000, 0, 4000, 500 } }, stations = { { 4000, 500 } } }]])
    f:close()
end
-- Buttons: a vehicle recall in Office 1, a weather stop in the Lab, a cart
-- recall in the persistent part on its own and two keypads in Office 1.
do
    local f = assert(io.open(scripts .. "/buttons.lua", "w"))
    f:write([[return {
    { u = 100, v = 100, z = 100, kind = "vehicle", level = "Facility_Office1" },
    { u = 4100, v = -900, z = -1800, kind = "weather", level = "Facility_Lab", weather = "RadLeak" },
    { u = 3100, v = 1050, z = 100, kind = "cart", level = "Facility" },
    { u = -100, v = 100, z = 100, kind = "keypad", level = "Facility_Office1", class = 3 },
    { u = -200, v = 100, z = 100, kind = "keypad", level = "Facility_Office1", class = 6 },
}]])
    f:close()
end
-- Quests: one with a sub-quest and a waypoint in Office 1, one with no waypoint.
do
    local f = assert(io.open(scripts .. "/quests.lua", "w"))
    f:write([[return {
    { row = "q_main", text = "Find the exit", start = "s_main", done = "d_main", subs = { "q_sub" }, spots = { { u = 200, v = 0, z = 100 } } },
    { row = "q_sub", text = "Open the door", start = "s_sub", done = "d_sub" },
    { row = "q_talk", text = "Talk to the boss", start = "s_talk", done = "d_talk" },
}]])
    f:close()
end
package.path = scripts .. "/?.lua;" .. package.path

------------------------------------------------------------------------------
-- Mock objects
------------------------------------------------------------------------------
local nextAddr = 1000
local calls = {}      -- log of method calls: {obj=name, m=method, args}
local function record(name, m, ...) calls[#calls + 1] = { obj = name, m = m, args = { ... } } end

local Obj = {}
local slotParent = {}   -- child widget name -> the canvas it was added to
local function MockObj(name, fields)
    nextAddr = nextAddr + 1
    local o = fields or {}
    o.__name, o.__addr = name, nextAddr
    return setmetatable(o, Obj)
end
local freedTouch     -- first touch of an object of a world that was garbage collected
Obj.__index = function(self, k)
    if rawget(self, "__freed") and not freedTouch then freedTouch = rawget(self, "__name") .. ":" .. k end
    if k == "GetFName" then return function(s)
        local n = rawget(s, "__name"):match("([^%.:%s]+)$")
        return { ToString = function() return n end }
    end end
    if k == "IsValid" then return function(o) return not rawget(o, "__dead") end end
    if k == "GetFullName" then return function(s) return s.__name end end
    if k == "GetAddress" then return function(s) return s.__addr end end
    -- A text block's laid-out size: 0.45 em a character (narrower than the
    -- mod's guess, as real text is); 0 until it has a font.
    if k == "GetDesiredSize" then return function(s)
        local text, size
        for i = #calls, 1, -1 do
            local c = calls[i]
            if c.obj == s.__name then
                if not text and c.m == "SetText" then text = c.args[1].text end
                if not size and c.m == "SetFont" then size = c.args[1].Size end
            end
            if text and size then break end
        end
        return { X = text and size and utf8.len(text) * size * 4 / 3 * 0.45 or 0, Y = size or 0 }
    end end
    -- any other method: record and return a generic mock (e.g. canvas slot)
    return function(s, ...)
        record(rawget(s, "__name"), k, ...)
        if k == "AddChildToCanvas" then
            slotParent[rawget(..., "__name")] = rawget(s, "__name")
            return MockObj("CanvasPanelSlot:" .. rawget(..., "__name"))
        end
        return nil
    end
end

local Invalid = setmetatable({}, { __index = function(_, k)
    if k == "IsValid" then return function() return false end end
    error("method on invalid object: " .. k, 2)
end })

-- World state the test manipulates
local World = {
    loc = { X = 0, Y = 0, Z = 100 },
    yaw = 0,
    level = "Facility_Dam_Lower",
    maps = { "Map_Dam", "map_office1" },   -- the game really returns lower-case names for some rows
    viewport = { X = 1920, Y = 1080, scale = 1.0 },   -- pixels and DPI scale
}

local function FNameMock(s) return { ToString = function() return s end } end

local progression = MockObj("Abiotic_CharacterProgressionComponent_C /Game/Maps/Facility.Facility:PersistentLevel.Player.Prog", {
    CurrentMaps = {
        ForEach = function(_, fn)
            for i, s in ipairs(World.maps) do fn(i, { get = function() return FNameMock(s) end }) end
        end,
    },
})

local floorComp = MockObj("floor")
floorComp.GetFullName = function()
    return string.format("StaticMeshComponent /Game/Maps/%s.%s:PersistentLevel.SM_Floor.StaticMeshComponent0", World.level, World.level)
end

-- An inventory slot; other fields are missing (reading one is a Lua error, counted)
local slotMisses = 0
local function Slot(row)
    return setmetatable({ ItemDataTable = { RowName = FNameMock(row) } }, { __index = function(_, k)
        slotMisses = slotMisses + 1
        error("no field " .. k)
    end })
end
-- Inventory component whose CurrentInventory holds the given item rows (nil = empty slot)
local function Inventory(name, items)
    return MockObj(name, { CurrentInventory = { ForEach = function(_, fn)
        for i = 1, #items + 1 do   -- plus one empty slot
            local r = items[i]
            fn(i, { get = function() return Slot(r or "None") end })
        end
    end } })
end
World.selfEquip = {}
local function PlayerStateMock(n) return { GetPlayerName = function() return { ToString = function() return n end } end } end

local pawn = MockObj("Abiotic_PlayerCharacter_C /Game/Maps/Facility.Facility:PersistentLevel.Abiotic_PlayerCharacter_C_1", {
    K2_GetActorLocation = function() return { X = World.loc.X, Y = World.loc.Y, Z = World.loc.Z } end,
    GetComponentByClass = function() return progression end,
    CharacterMovement = { CurrentFloor = { HitResult = { Component = { Get = function() return floorComp end } } } },
    PlayerState = PlayerStateMock("Me"),
    CurrentHotbarSlotSelected = { Index_5_6BDC7B3944A5DE0B319F9FA20720872F = 2 },
    Client_ForceHotbarSelection = function(s, i)
        record(s.__name, "Client_ForceHotbarSelection", i)
        s.CurrentHotbarSlotSelected.Index_5_6BDC7B3944A5DE0B319F9FA20720872F = i
    end,
})
pawn.CharacterEquipSlotInventory = MockObj("EquipInv", { CurrentInventory = { ForEach = function(_, fn)
    for i, r in ipairs(World.selfEquip) do
        fn(i, { get = function() return Slot(r) end })
    end
end } })
-- The player blueprint class: its look events (mouse panning finds them by name)
do
    local BPC = "/Game/Blueprints/Characters/Abiotic_PlayerCharacter.Abiotic_PlayerCharacter_C:"
    local fns = {}
    for _, n in ipairs({ "ReceiveTick", "InpAxisEvt_Turn_K2Node_InputAxisEvent_3", "InpAxisEvt_LookUp_K2Node_InputAxisEvent_4" }) do
        fns[#fns + 1] = { GetFName = function() return { ToString = function() return n end } end,
                          GetFullName = function() return "Function " .. BPC .. n end }
    end
    local cls = MockObj("BlueprintGeneratedClass " .. BPC, {
        ForEachFunction = function(_, cb) for _, f in ipairs(fns) do cb(f) end end })
    rawset(pawn, "GetClass", function() return cls end)
end

-- Other players: name, level they stand in, location, yaw, items
local others = {}
local function OtherPawn(name, level, loc, yaw, equip, hotbar)
    local floor = MockObj("floor_" .. name)
    floor.GetFullName = function()
        return string.format("StaticMeshComponent /Game/Maps/%s.%s:PersistentLevel.SM_Floor", level(), level())
    end
    local o = MockObj("Abiotic_PlayerCharacter_C /Game/Maps/Facility.Facility:PersistentLevel." .. name, {
        K2_GetActorLocation = function() return loc() end,
        K2_GetActorRotation = function() return { Pitch = 0, Yaw = yaw, Roll = 0 } end,
        CharacterMovement = { CurrentFloor = { HitResult = { Component = { Get = function() return floor end } } } },
        PlayerState = PlayerStateMock(name),
        CharacterEquipSlotInventory = Inventory("Equip_" .. name, equip),
        CharacterHotbarInventory = Inventory("Hotbar_" .. name, hotbar),
    })
    others[#others + 1] = o
    return o
end
local pc = MockObj("Abiotic_PlayerController_C /Game/Maps/Facility.Facility:PersistentLevel.PC_1", {
    IsLocalController = function() return true end,
    GetControlRotation = function() return { Pitch = 0, Yaw = World.yaw, Roll = 0 } end,
    Pawn = pawn,
})

local created = {}
local function NewWidgetObj(className)
    local w = MockObj(className .. "_" .. (#created + 1) .. "#", { __class = className })
    if className == "TextBlock" then
        -- Font is read back after SetFont to check that the size took effect.
        rawset(w, "Font", { Size = 24 })
        rawset(w, "SetFont", function(s, f) record(s.__name, "SetFont", f); s.Font = { Size = f.Size, FontObject = f.FontObject } end)
    end
    created[#created + 1] = w
    return w
end

local hostWidget, hostCount
local hostStart = {}  -- host widget -> #created when it was made (its widgets follow)
local currentPC   -- set when the test simulates a new world
local WBL = MockObj("Default__WidgetBlueprintLibrary", {
    Create = function(_, owner, cls, owningPlayer)
        local want = currentPC or pc
        assert(owner == want and owningPlayer == want, "Create owner")
        hostCount = (hostCount or 0) + 1
        hostWidget = MockObj("W_TraderItem_Entry_Blank_C_" .. hostCount .. "#", { WidgetTree = MockObj("WidgetTree") })
        hostStart[hostWidget] = #created
        return hostWidget
    end,
})

local textures = {}
local function Asset(path) textures[path] = textures[path] or MockObj("Texture2D " .. path); return textures[path] end

local texImports, maxTexImports = 0, 0   -- layer PNG loads in one frame (each stalls it)
local known = {
    ["/Script/UMG.Default__WidgetBlueprintLibrary"] = WBL,
    ["/Script/UMG.Default__WidgetLayoutLibrary"] = MockObj("Default__WidgetLayoutLibrary", {
        GetViewportSize = function() return { X = World.viewport.X, Y = World.viewport.Y } end,
        GetViewportScale = function() return World.viewport.scale end,
    }),
    ["/Script/Engine.Default__KismetSystemLibrary"] = MockObj("Default__KismetSystemLibrary"),
    -- Players come from GameState.PlayerArray; World.noPlayerArray forces the FindAllOf fallback
    ["/Script/Engine.Default__GameplayStatics"] = MockObj("Default__GameplayStatics", {
        GetGameState = function()
            if World.noPlayerArray then error("no game state") end
            local list = { pawn }
            for _, o in ipairs(others) do if not rawget(o, "__dead") then list[#list + 1] = o end end
            return { PlayerArray = { ForEach = function(_, fn)
                for i, p in ipairs(list) do fn(i, { get = function() return { PawnPrivate = p } end }) end
            end }, WorldFlags = { GetArrayNum = function() return #(World.flags or {}) end, ForEach = function(_, fn)
                for i, f in ipairs(World.flags or {}) do fn(i, { get = function() return { RowName = FNameMock(f) } end }) end
            end } }
        end,
    }),
    ["/Script/Engine.Default__KismetRenderingLibrary"] = MockObj("Default__KismetRenderingLibrary", {
        ImportFileAsTexture2D = function(_, owner, path)
            assert(owner, "import needs a world context")
            texImports = texImports + 1
            maxTexImports = math.max(maxTexImports, texImports)
            return MockObj("Texture2D " .. path .. "#")
        end,
    }),
    ["/Script/UMG.CanvasPanel"] = MockObj("Class /Script/UMG.CanvasPanel", { __cls = "CanvasPanel" }),
    ["/Script/UMG.Image"] = MockObj("Class /Script/UMG.Image", { __cls = "Image" }),
    ["/Script/UMG.TextBlock"] = MockObj("Class /Script/UMG.TextBlock", { __cls = "TextBlock" }),
    ["/Script/UMG.WidgetComponent"] = MockObj("Class /Script/UMG.WidgetComponent"),
    ["/Game/Blueprints/Characters/Abiotic_CharacterProgressionComponent.Abiotic_CharacterProgressionComponent_C"] = MockObj("Class Prog"),
}
-- Classes the mod lists with GetAllActorsOfClass; their actors are the World lists.
local tracked = {
    ["/Game/Blueprints/DeployedObjects/Furniture/Deployed_Furniture_Bed_ParentBP.Deployed_Furniture_Bed_ParentBP_C"] = "beds",
    ["/Game/Blueprints/Characters/Abiotic_PlayerCorpse.Abiotic_PlayerCorpse_C"] = "corpses",
    ["/Game/Blueprints/Characters/NarrativeNPCs/NarrativeNPC_ParentBP.NarrativeNPC_ParentBP_C"] = "npcs",
    ["/Game/Blueprints/Environment/Switches/Button_Keypad.Button_Keypad_C"] = "keypads",
}
for path in pairs(tracked) do
    known[path] = MockObj("Class " .. path, { __list = tracked[path] })
end
-- UE4SS 3.0.1 leaves a registry reference to each 'Out' parameter table
local function KeepOut(out) local reg = debug.getregistry(); reg[#reg + 1] = out end
known["/Script/Engine.Default__GameplayStatics"].GetAllActorsOfClass = function(_, ctx, cls, out)
    assert(ctx, "needs a world context")
    KeepOut(out)
    if World.noActorList then error("GetAllActorsOfClass unavailable") end
    for _, o in ipairs(World[rawget(cls, "__list")] or {}) do
        if not rawget(o, "__dead") then out[#out + 1] = { get = function() return o end } end
    end
end
local loadable = {}   -- assets that only exist after LoadAsset

------------------------------------------------------------------------------
-- UE4SS globals
------------------------------------------------------------------------------
local findCalls = {}   -- path -> StaticFindObject calls (each walks every object in UE4SS)
StaticFindObject = function(path)
    findCalls[path] = (findCalls[path] or 0) + 1
    if known[path] then return known[path] end
    if loadable[path] then return loadable[path] end
    return Invalid
end
LoadAsset = function(path)
    if path:find("^/Game/") then
        local full = path:find("%.") and path or (path .. "." .. path:match("([^/]+)$"))
        if full:find("W_TraderItem_Entry_Blank") then full = full:gsub("%.W_TraderItem_Entry_Blank$", ".W_TraderItem_Entry_Blank_C") end
        loadable[full] = loadable[full] or Asset(full)
        return loadable[full]
    end
    return Invalid
end
local scans = {}   -- FindAllOf calls per class
FindAllOf = function(cls)
    scans[cls] = (scans[cls] or 0) + 1
    if cls == "PlayerController" then return { currentPC or pc } end
    if cls == "Deployed_Furniture_Bed_ParentBP_C" then return World.beds end
    if cls == "Abiotic_PlayerCorpse_C" then return World.corpses end
    if cls == "Button_Keypad_C" then return World.keypads end
    if cls == "NarrativeNPC_ParentBP_C" then return World.npcs end
    if cls == "Abiotic_PlayerCharacter_C" then
        local all = { pawn }
        for _, o in ipairs(others) do if not rawget(o, "__dead") then all[#all + 1] = o end end
        return all
    end
    return nil
end
StaticConstructObject = function(cls, outer)
    assert(cls and cls.__cls, "StaticConstructObject needs a class")
    return NewWidgetObj(cls.__cls)
end
FText = function(s) return { text = s } end
FName = function(s) return FNameMock(s) end
Key = setmetatable({}, { __index = function(_, k) return "KEY_" .. k end })
ModifierKey = setmetatable({}, { __index = function(_, k) return "MOD_" .. k end })

local binds, loops, gameQueue = {}, {}, {}
RegisterKeyBind = function(k, a, b)
    local mods, fn = nil, a
    if b then mods, fn = a, b end
    local id = k .. (mods and ("+" .. table.concat(mods, "+")) or "")
    assert(not binds[id], "duplicate keybind " .. id)
    binds[id] = fn
end
local hooks, postHooks = {}, {}
RegisterHook = function(name, fn, post)
    assert(not hooks[name], "hooked twice: " .. name)
    hooks[name], postHooks[name] = fn, post
end
LoopAsync = function(ms, fn) loops[#loops + 1] = fn end
ExecuteInGameThread = function(fn) gameQueue[#gameQueue + 1] = fn end
-- UE4SS's LoadMap hook crashes Abiotic Factor (HookLoadMap = 0), so the mod must not use it.
RegisterLoadMapPostHook = function() error("mod must not use RegisterLoadMapPostHook") end
RegisterLoadMapPreHook = RegisterLoadMapPostHook

local printed = {}
local realPrint = print
print = function(s) printed[#printed + 1] = s; if os.getenv("VERBOSE") then realPrint((s:gsub("\n$", ""))) end end

------------------------------------------------------------------------------
-- Drive it
------------------------------------------------------------------------------
-- The mod's game-thread work runs from the player controller's tick hook;
-- ExecuteInGameThread only registers that hook.
local TICK = "/Game/Blueprints/Meta/Abiotic_PlayerController.Abiotic_PlayerController_C:ReceiveTick"
local function flush()
    local guard = 0
    while #gameQueue > 0 or (hooks[TICK] and GameThreadPending() > 0) do
        local q = gameQueue; gameQueue = {}
        for _, fn in ipairs(q) do fn() end
        if hooks[TICK] then hooks[TICK]({ get = function() return currentPC or pc end }) end
        guard = guard + 1
        assert(guard < 100, "game thread queue does not settle")
    end
end
local function frame()
    texImports = 0
    for _, l in ipairs(loops) do l() end
    flush()
end
local function press(id) texImports = 0; assert(binds[id], "no bind " .. id)(); flush() end
local function frames(n) for _ = 1, n do frame() end end

local function lastCall(objPrefix, method)
    for i = #calls, 1, -1 do
        local c = calls[i]
        if c.m == method and c.obj:find(objPrefix, 1, true) == 1 then return c end
    end
end
local function slotCall(w, method)
    local c = lastCall("CanvasPanelSlot:" .. w.__name, method)
    if c and method == "SetPosition" and slotParent[w.__name] then
        -- as seen: plus the parent canvas's translation (the map content moves that way)
        local t = lastCall(slotParent[w.__name], "SetRenderTranslation")
        if t then return { X = c.args[1].X + t.args[1].X, Y = c.args[1].Y + t.args[1].Y } end
    end
    return c and c.args[1]
end
-- Screen rectangle of a centre-anchored, centre-aligned child (Slate units).
local function rect(w)
    local p, sz = assert(slotCall(w, "SetPosition"), "no position"), assert(slotCall(w, "SetSize"), "no size")
    return p.X - sz.X / 2, p.Y - sz.Y / 2, p.X + sz.X / 2, p.Y + sz.Y / 2, sz
end
local function lastText(w)
    local c = lastCall(w.__name, "SetText")
    return c and c.args[1].text
end
local function visible(w)
    local c = lastCall(w.__name, "SetVisibility")
    return c and c.args[1] == 3
end
local Labels = dofile("mod/AbioticMap/Scripts/labels.lua")
-- Estimated box of an auto-sized, centre-aligned label (as the mod estimates it).
local function labelBox(l)
    local p = assert(slotCall(l, "SetPosition"), "label has no position")
    local size = lastCall(l.__name, "SetFont").args[1].Size
    local w, h = Labels.Size(lastText(l), size)
    return { p.X - w / 2, p.Y - h / 2, p.X + w / 2, p.Y + h / 2 }
end
local function boxesOverlap(a, b)
    return math.min(a[3], b[3]) > math.max(a[1], b[1]) and math.min(a[4], b[4]) > math.max(a[2], b[2])
end

dofile(scripts .. "/main.lua")
assert(package.loaded["config"].LogSkyLight == false, "sky light log off by default")
package.loaded["config"].LogSkyLight = true   -- tested below
package.loaded["config"].MapNeedsLocator = false   -- the locator rule has its own section below
assert(binds["KEY_M"], "toggle bound")
assert(binds["KEY_F9+MOD_CONTROL"], "debug bound")
for _, k in ipairs({ "KEY_O", "KEY_F8", "KEY_RETURN" }) do
    assert(not binds[k], "paper-map key still bound: " .. k)
end

-- The map key does nothing while the game shows the mouse cursor (typing a crate's name)
rawset(pc, "bShowMouseCursor", true)
press("KEY_M")
frames(2)
assert(not hostWidget, "map not opened while typing")
rawset(pc, "bShowMouseCursor", false)

-- Open the map (in the Dam: not part of the test's facility map)
press("KEY_M")
frames(2)
assert(hostWidget, "host widget created")
assert(hostWidget.WidgetTree.RootWidget and hostWidget.WidgetTree.RootWidget.__class == "CanvasPanel", "root replaced by canvas")
assert(lastCall(hostWidget.__name, "AddToViewport"), "added to viewport")

-- roles by creation order in BuildOverlay, from the start of the newest map overlay
local PER_BUILD = 9 + 8 * 2 + 9 * 6   -- base, 8 players x2, 9 markers x6 parts; the facility map follows
local mapBase = hostStart[hostWidget]
local function role(i) return created[mapBase + i] end
local function roles()
    return { panel = role(3), screen = role(4), unknown = role(6), marker = role(7), title = role(8),
             status = role(9), clip = role(PER_BUILD + 1) }
end
local function playerWidgets(i) return role(9 + 2 * i - 1), role(9 + 2 * i) end
local R = roles()
local marker, title, status = R.marker, R.title, R.status
assert(R.unknown.__class == "TextBlock" and title.__class == "TextBlock" and status.__class == "TextBlock", "widget roles")
assert(R.clip.__class == "CanvasPanel" and lastCall(R.clip.__name, "SetClipping"), "facility map canvas follows the overlay")
assert(lastText(title) == "Facility map", "title: " .. tostring(lastText(title)))
assert(visible(R.clip) and not visible(R.unknown), "facility map shown")
assert(lastText(status):find("areas mapped"), "status: " .. tostring(lastText(status)))
assert(visible(marker), "player marker shown")
local cp = slotCall(R.clip, "SetPosition")
local mpos = slotCall(marker, "SetPosition")
assert(math.abs(mpos.X) < 1e-6 and math.abs(mpos.Y - cp.Y) < 1e-6, "player at the centre of the map")
World.yaw = 90; frame()
assert(lastCall(marker.__name, "SetRenderTransformAngle"), "marker rotated")

-- Other players. Alice stands where we stand with a Friend Finder equipped; Bob
-- is 10 m away without a pager; Carol has a pager but is far off the view.
local Config = package.loaded["config"]
assert(Config and Config.RequirePager == "both", "pager rule defaults to both")
World.loc = { X = -4000, Y = 7000, Z = 0 }
local damLoc = function() return { X = -4000, Y = 7000, Z = 0 } end
OtherPawn("Alice", function() return "Facility_Dam_Lower" end, damLoc, 0, { "trinket_friendfinder" }, {})
World.bobLoc = { X = -3000, Y = 6000, Z = 0 }
OtherPawn("Bob", function() return "Facility_Dam_Lower" end, function() return World.bobLoc end, 90, {}, { "weapon_pipe" })
OtherPawn("Carol", function() return "Facility_Office2" end, function() return { X = 0, Y = 0, Z = 0 } end, 0, {}, { "Watch_EmployeeLocator" })
local function shownNames()
    local names = {}
    for i = 1, 8 do
        local m, l = playerWidgets(i)
        if visible(m) then
            assert(visible(l), "label shown with marker")
            names[#names + 1] = lastText(l)
        end
    end
    table.sort(names)
    return table.concat(names, ",")
end
frames(15)
assert(shownNames() == "", "no pager on us: nobody shown, got " .. shownNames())
assert(lastText(status):find("pager"), "status hints at the pager: " .. tostring(lastText(status)))
World.selfEquip = { "watch_employeelocator" }
frames(15)
assert(shownNames() == "Alice", "both: only Alice (has pager, in view), got " .. shownNames())
local ap = slotCall((playerWidgets(1)), "SetPosition")
mpos = slotCall(marker, "SetPosition")
assert(math.abs(ap.X - mpos.X) < 1e-6 and math.abs(ap.Y - mpos.Y) < 1e-6, "Alice drawn where she stands (on us)")
assert(lastText(status):find("1 other player"), "status counts players: " .. tostring(lastText(status)))
Config.RequirePager = "self"
frames(15)
assert(shownNames() == "Alice,Bob", "self: Alice and Bob, got " .. shownNames())
do  -- Bob: 1000 east (u) and 1000 south (v) of us in the map frame (u = -Y, v = X)
    local bp
    for i = 1, 2 do
        local m, l = playerWidgets(i)
        if lastText(l) == "Bob" then bp = slotCall(m, "SetPosition") end
    end
    assert(bp.X > mpos.X + 1 and math.abs((bp.X - mpos.X) - (bp.Y - mpos.Y)) < 1e-6, "Bob placed in the map frame")
end
World.selfEquip = {}
Config.RequirePager = "off"
frames(15)
assert(shownNames() == "Alice,Bob", "off: everyone in view, got " .. shownNames())
-- Bob steps right next to Alice: the two names must not overlap each other or the markers.
World.bobLoc = { X = -4010, Y = 7005, Z = 0 }
frames(15)
do
    local m1, l1 = playerWidgets(1)
    local m2, l2 = playerWidgets(2)
    assert(visible(l1) and visible(l2), "both labels shown")
    local b1, b2 = labelBox(l1), labelBox(l2)
    assert(not boxesOverlap(b1, b2), "map labels overlap")
    for _, m in ipairs({ m1, m2 }) do
        local p, sz = slotCall(m, "SetPosition"), slotCall(m, "SetSize")
        local mb = { p.X - sz.X / 2, p.Y - sz.Y / 2, p.X + sz.X / 2, p.Y + sz.Y / 2 }
        assert(not boxesOverlap(b1, mb) and not boxesOverlap(b2, mb), "label covers a marker")
    end
end
World.bobLoc = { X = -3000, Y = 6000, Z = 0 }
Config.RequirePager = "both"
World.selfEquip = { "trinket_friendfinder" }
frames(15)
assert(shownNames() == "Alice", "back to both")
-- Players come from GameState.PlayerArray: no FindAllOf object scan (a frame stall) per update
do
    local before = scans["Abiotic_PlayerCharacter_C"] or 0
    frames(90)
    assert((scans["Abiotic_PlayerCharacter_C"] or 0) == before, "player list scanned with FindAllOf")
    -- without a readable PlayerArray: still no scan (it can crash while a world loads)
    World.noPlayerArray = true
    frames(15 * 40)
    assert((scans["Abiotic_PlayerCharacter_C"] or 0) == before, "fallback scan with FindAllOf")
    World.noPlayerArray = nil
    frames(15)
end

-- Walking through a level remembers it (Office 2: its paper map is not found)
World.level = "Facility_Office2"
frames(15)
do
    local f = assert(io.open(tmp .. "/AbioticMap/visited.lua"))
    local txt = f:read("a"); f:close()
    assert(txt:find("Facility_Office2", 1, true), "visit saved: " .. txt)
end

-- New world (e.g. back to menu and load a save): old PC and widget die, a new PC appears.
World.level = "Facility_Office1"
local oldHost = hostWidget
-- freed: the mod must not touch them at all (IsValid on freed memory crashes the game)
rawset(pc, "__dead", true); rawset(oldHost, "__dead", true)
rawset(pc, "__freed", true); rawset(oldHost, "__freed", true)
currentPC = MockObj("Abiotic_PlayerController_C /Game/Maps/Facility.Facility:PersistentLevel.PC_2", {
    IsLocalController = function() return true end,
    GetControlRotation = function() return { Pitch = 0, Yaw = 0, Roll = 0 } end,
    Pawn = pawn,
})
frames(2)
assert(hostWidget ~= oldHost, "overlay rebuilt for the new world")
assert(not freedTouch, "touched an object of the old world: " .. tostring(freedTouch))
rawset(pc, "__freed", nil); rawset(oldHost, "__freed", nil)
assert(lastCall(hostWidget.__name, "AddToViewport"), "new overlay added to viewport")
mapBase = hostStart[hostWidget]
R = roles()
marker, title, status = R.marker, R.title, R.status
assert(lastText(title) == "Facility map" and visible(R.clip), "facility map rebuilt after world change")

-- Diagnostics: the lower-case "map_office1" counts as Map_Office1
press("KEY_F9+MOD_CONTROL")
local diagFound = false
for _, l in ipairs(printed) do
    if l:find("CurrentMaps (read ok=true): Map_Dam, Map_Office1", 1, true) then diagFound = true end
end
assert(diagFound, "case-insensitive match reported in diagnostics")

-- Close and reopen: the same widget is collapsed and reused, not rebuilt
local function countCreated()
    local n = 0
    for _, l in ipairs(printed) do if l:find("overlay created", 1, true) then n = n + 1 end end
    return n
end
local hostBefore, createdBefore = hostWidget, countCreated()
press("KEY_M")
local hide = lastCall(hostWidget.__name, "SetVisibility")
assert(hide and hide.args[1] == 1, "overlay collapsed on close")
assert(not lastCall(hostWidget.__name, "RemoveFromParent"), "not removed on close")
press("KEY_M"); frames(2)
assert(hostWidget == hostBefore and countCreated() == createdBefore, "overlay reused on reopen")
local show = lastCall(hostWidget.__name, "SetVisibility")
assert(show and show.args[1] == 3, "overlay visible again")

-- Layout follows the viewport: everything stays on screen, map stays 2:1 and centred.
local fontAsset = textures["/Game/Blueprints/Widgets/Fonts/texgyreadventor_Font.texgyreadventor_Font"]
assert(fontAsset, "game font loaded")
local cases = {
    { 1280, 720, 720 / 1080 },       -- 720p, DPI 0.667
    { 2560, 1440, 1440 / 1080 },     -- 1440p, DPI 1.333
    { 3440, 1440, 1440 / 1080 },     -- ultrawide 21:9
    { 5120, 1440, 1440 / 1080 },     -- super ultrawide 32:9
    { 2160, 1300, 1300 / 1080 },     -- owner's window
    { 3840, 2160, 2160 / 1080 },     -- 4K TV
    { 1080, 1920, 1080 / 1080 },     -- portrait (worst case for width)
}
for _, c in ipairs(cases) do
    World.viewport = { X = c[1], Y = c[2], scale = c[3] }
    frames(15)
    local vw, vh = c[1] / c[3], c[2] / c[3]
    local tag = string.format("%dx%d", c[1], c[2])
    local cpanel, cmap, ctitle, cstatus, cunknown = R.panel, R.clip, R.title, R.status, R.unknown
    for _, w in ipairs({ cpanel, cmap, ctitle, cstatus, cunknown, R.screen }) do
        local l, t, r, b = rect(w)
        assert(l >= -vw / 2 and r <= vw / 2 and t >= -vh / 2 and b <= vh / 2,
            string.format("%s: %s outside viewport (%.0f,%.0f,%.0f,%.0f) in %.0fx%.0f", tag, w.__name, l, t, r, b, vw, vh))
    end
    local pl, pt, pr, pb = rect(cpanel)
    local ml, mt, mr, mb, msz2 = rect(cmap)
    assert(math.abs(msz2.X - 2 * msz2.Y) < 1e-6, tag .. ": map not 2:1")
    assert(math.abs(ml + mr) < 1e-6, tag .. ": map not centred horizontally")
    local margin = math.min(vw, vh) * 0.04 - 1e-6
    local hotbar = vh * 0.13 - 1e-6
    assert(pl >= -vw / 2 + margin and pt >= -vh / 2 + margin and pr <= vw / 2 - margin,
        tag .. ": panel inside safe margin")
    assert(pb <= vh / 2 - hotbar, string.format("%s: panel bottom %.0f covers the hotbar band (%.0f)", tag, pb, vh / 2 - hotbar))
    assert(math.min(vw / 2 - pr, pt + vh / 2) < margin + 2, tag .. ": panel fills the free space")
    for _, w in ipairs({ ctitle, cstatus }) do
        local l, t, r, b = rect(w)
        assert(l >= pl and r <= pr and t >= pt and b <= pb, tag .. ": text outside panel " .. w.__name)
        assert(b <= mt + 1e-6 or t >= mb - 1e-6, tag .. ": text overlaps map " .. w.__name)
    end
    -- status: game font, wrapped and clipped to its box; lines short enough to fit
    local f = lastCall(cstatus.__name, "SetFont").args[1]
    assert(f.FontObject == fontAsset and f.Size >= 6, tag .. ": status font")
    assert(lastCall(cstatus.__name, "SetAutoWrapText").args[1] == true, tag .. ": status wraps")
    assert(lastCall(cstatus.__name, "SetClipping"), tag .. ": status clipped")
    local sl, st, sr, sb, ssz = rect(cstatus)
    assert(sb <= pb - 2 and sl >= pl + 2 and sr <= pr - 2, tag .. ": footer text has padding inside the bar")
    local text = lastText(cstatus)
    local lines = 0
    local em = f.Size * 4 / 3            -- UMG font size is in points (96 DPI)
    for line in (text .. "\n"):gmatch("(.-)\n") do
        lines = lines + 1
        -- texgyreadventor averages ~0.55 em per glyph
        assert(utf8.len(line) * em * 0.55 <= ssz.X, string.format("%s: status line too wide for %.0f: %s", tag, ssz.X, line))
    end
    assert(lines == 1, tag .. ": one status line (the keys are in the key help box)")
    assert(lines * em * 1.25 <= ssz.Y, string.format("%s: %d lines of %.0f pt do not fit %.0f high", tag, lines, f.Size, ssz.Y))
    local tf = lastCall(ctitle.__name, "SetFont").args[1]
    local _, _, _, _, tsz = rect(ctitle)
    assert(tf.Size * 4 / 3 * 1.25 <= tsz.Y, tag .. ": title fits its header")
end
World.viewport = { X = 1920, Y = 1080, scale = 1 }
frames(15)
-- Everything was laid out on the existing widget, nothing rebuilt
assert(hostWidget == hostBefore, "resize reuses the overlay")
for _, w in ipairs(created) do
    local v = lastCall(w.__name, "SetVisibility")
    assert(not v or v.args[1] == 1 or v.args[1] == 3, "only Collapsed / HitTestInvisible used")
end
press("KEY_M")

-- Nameplates (map closed). Camera 500 cm behind Alice, looking along +X.
do
    assert(Config.NameplatesIgnorePager == true, "nameplates ignore the pager by default")
    Config.NameplatesIgnorePager = false   -- the pager-rule cases below
    local camState = { loc = { X = -4500, Y = 7000, Z = 100 }, rot = { Pitch = 0, Yaw = 0, Roll = 0 }, fov = 90 }
    rawset(currentPC, "PlayerCameraManager", MockObj("PlayerCameraManager", {
        GetCameraLocation = function() return camState.loc end,
        GetCameraRotation = function() return camState.rot end,
        GetFOVAngle = function() return camState.fov end,
    }))
    World.wall = false
    known["/Script/Engine.Default__KismetSystemLibrary"].LineTraceSingle =
        function(_, ctx, from, to, channel, complex, ignore, dbg, hit, ignoreSelf)
            assert(ctx == pawn and ignoreSelf == true and type(hit) == "table", "trace args")
            KeepOut(hit)
            if not World.wall then return false end
            hit.Distance = 100
            return true
        end
    World.viewport = { X = 1920, Y = 1080, scale = 1 }
    local mapHost = hostWidget
    frames(20)
    local plateHost = hostWidget
    assert(plateHost ~= mapHost, "nameplate widget is separate from the map")
    assert(lastCall(plateHost.__name, "AddToViewport"), "nameplates added to viewport")
    local plates = {}
    for i = #created - 7, #created do plates[#plates + 1] = created[i] end
    local function shownPlates()
        local n = {}
        for _, l in ipairs(plates) do if visible(l) then n[#n + 1] = lastText(l) end end
        table.sort(n)
        return table.concat(n, ",")
    end
    local function plateVisible() local c = lastCall(plateHost.__name, "SetVisibility"); return c and c.args[1] == 3 end
    assert(plateVisible() and shownPlates() == "Alice", "pager rule: only Alice, got " .. shownPlates())
    local alice = plates[1]
    local p = slotCall(alice, "SetPosition")
    -- head at z = 0 + 88 + 25 = 113, 13 above the camera, 500 ahead: 13/500*960 px above centre
    local headY = -13 / 500 * 960
    local b = labelBox(alice)
    assert(math.abs(p.X) < 1e-6 and b[4] <= headY + 1e-6 and b[4] > headY - 10, "plate sits just above the head")
    local op = lastCall(alice.__name, "SetRenderOpacity").args[1]
    assert(op > 0.95, "close player fully opaque: " .. op)
    -- Behind a wall: dimmed by default, hidden with NameplateOcclusion = true
    assert(Config.NameplateOcclusion == "dim", "walls dim names by default")
    World.wall = true
    frames(20)
    op = lastCall(alice.__name, "SetRenderOpacity").args[1]
    assert(shownPlates() == "Alice" and math.abs(op - 0.45) < 0.03, "occluded plate dimmed: " .. op)
    Config.NameplateOcclusion = true
    frames(20)
    assert(not plateVisible() or shownPlates() == "", "occluded plate hidden")
    Config.NameplateOcclusion = "dim"
    World.wall = false
    frames(20)
    assert(plateVisible() and shownPlates() == "Alice", "visible again")
    -- Camera turned around: hidden at once
    camState.rot = { Pitch = 0, Yaw = 180, Roll = 0 }
    frame()
    assert(not plateVisible(), "behind the camera")
    camState.rot = { Pitch = 0, Yaw = 0, Roll = 0 }
    -- Far away: dims with distance but stays readable at any range
    camState.loc = { X = -4000 - 5250, Y = 7000, Z = 113 }
    frames(20)
    op = lastCall(alice.__name, "SetRenderOpacity").args[1]
    assert(plateVisible() and math.abs(op - 0.8) < 0.05, "half way at 52.5 m: " .. op)
    camState.loc = { X = -4000 - 50000, Y = 7000, Z = 113 }
    frames(20)
    op = lastCall(alice.__name, "SetRenderOpacity").args[1]
    -- (Carol, 540 m ahead in another sector, now shows too: she has a pager)
    assert(plateVisible() and shownPlates() == "Alice,Carol" and math.abs(op - 0.6) < 0.03,
        "still shown at 500 m: " .. op .. " [" .. shownPlates() .. "]")
    Config.NameplateFarOpacity = 0
    frames(20)
    assert(not plateVisible(), "hidden far away with NameplateFarOpacity = 0")
    Config.NameplateFarOpacity = 0.6
    -- Ignore the pager: Bob too; Bob stands next to Alice: names stacked, not overlapping
    camState.loc = { X = -4500, Y = 7000, Z = 100 }
    Config.NameplatesIgnorePager = true
    World.bobLoc = { X = -4000, Y = 7010, Z = 0 }
    frames(20)
    assert(shownPlates() == "Alice,Bob", "ignore pager: " .. shownPlates())
    local ba, bb = labelBox(plates[1]), labelBox(plates[2])
    assert(not boxesOverlap(ba, bb), "nameplates overlap")
    Config.NameplatesIgnorePager = false
    -- Opening the map hides them; closing brings them back
    press("KEY_M"); frame()
    assert(not plateVisible(), "hidden under the map")
    press("KEY_M"); frames(3)
    assert(plateVisible(), "back after closing the map")
    -- F7 toggles
    press("KEY_F7"); frames(3)
    assert(not plateVisible(), "toggled off")
    press("KEY_F7"); frames(3)
    assert(plateVisible(), "toggled on")
    -- All of the above ran on the overlay: the mock pawns cannot take components
    local fellBack = false
    for _, l in ipairs(printed) do if l:find("engine-drawn tags unusable", 1, true) then fellBack = true end end
    assert(fellBack, "engine tags failing falls back to the overlay (logged)")

    -- Engine-drawn tags: a screen-space WidgetComponent on each player's capsule
    local comps = {}
    for _, o in ipairs(others) do
        rawset(o, "AddComponentByClass", function(self, cls, manual, xf, deferred)
            record(self.__name, "AddComponentByClass", cls, manual, xf, deferred)
            local c = MockObj("WidgetComponent_" .. #comps + 1 .. "_" .. self.__name:match("[^.]+$"))
            comps[#comps + 1] = c
            return c
        end)
    end
    Config.NameplateMode = "overlay"; frames(2)
    Config.NameplateMode = "engine"
    camState.loc = { X = -4500, Y = 7000, Z = 100 }
    frames(20)
    assert(not plateVisible(), "overlay hidden when the engine draws the tags")
    -- Alice, and Carol (pager, far ahead: the engine hides tags that are off screen)
    assert(#comps == 2, "tags for Alice and Carol: " .. #comps)
    local c
    for _, x in ipairs(comps) do if x.__name:find("Alice") then c = x end end
    assert(c, "Alice has a tag")
    local add = lastCall("Abiotic_PlayerCharacter_C /Game/Maps/Facility.Facility:PersistentLevel.Alice", "AddComponentByClass")
    assert(add and add.args[2] == false and add.args[3].Translation.Z == 113, "attached to the capsule at head height")
    assert(lastCall(c.__name, "SetWidgetSpace").args[1] == 1, "screen space")
    assert(lastCall(c.__name, "SetDrawAtDesiredSize").args[1] == true, "desired size")
    local pv = lastCall(c.__name, "SetPivot").args[1]
    assert(pv.X == 0.5 and pv.Y == 1, "pivot bottom centre")
    local tagHost = lastCall(c.__name, "SetWidget").args[1]
    local tagText = tagHost.WidgetTree.RootWidget
    assert(lastText(tagText) == "Alice" and visible(tagText), "tag shows Alice")
    assert(lastCall(tagText.__name, "SetRenderOpacity").args[1] > 0.95, "close tag opaque")
    assert(lastCall(tagText.__name, "SetClipping").args[1] == 0, "tag not clipped (outline intact)")
    local f = lastCall(tagText.__name, "SetFont").args[1]
    assert(f.OutlineSettings and f.OutlineSettings.OutlineSize == 1, "tag outlined")
    assert(lastCall(tagText.__name, "SetPosition") == nil, "the engine places the tag, not the mod")
    -- walls dim it, distance shrinks it, the map hides it
    World.wall = true; frames(20)
    local op = lastCall(tagText.__name, "SetRenderOpacity").args[1]
    assert(math.abs(op - 0.45) < 0.03, "occluded tag dimmed: " .. op)
    World.wall = false; frames(20)
    local near = lastCall(tagText.__name, "SetFont").args[1].Size
    camState.loc = { X = -4000 - 7000, Y = 7000, Z = 113 }; frames(20)
    local far = lastCall(tagText.__name, "SetFont").args[1].Size
    assert(far < near, string.format("far tag smaller: %s vs %s", far, near))
    camState.loc = { X = -4500, Y = 7000, Z = 100 }; frames(20)
    press("KEY_M"); frame()
    assert(not visible(tagText), "tag hidden under the map")
    press("KEY_M"); frames(3)
    assert(visible(tagText), "tag back after closing the map")
    press("KEY_F7"); frames(3)
    assert(not visible(tagText), "tag toggled off")
    press("KEY_F7"); frames(3)
    assert(visible(tagText), "tag toggled on")
    frames(20)
    assert(#comps == 2, "tags reused, not re-created")
    Config.NameplateMode = "overlay"; frames(3)
    assert(not visible(tagText), "overlay mode hides engine tags")
end

-- Facility map (the seamless map drawn from level geometry)
do
    local Config = package.loaded["config"]
    World.viewport = { X = 1920, Y = 1080, scale = 1 }
    World.level, World.loc, World.yaw = "Facility_Office1", { X = 0, Y = 0, Z = 100 }, 0
    frames(15)
    press("KEY_M"); frames(2)
    local ci = mapBase + PER_BUILD + 2     -- the clip, then the inner canvas that pans
    local clip = created[ci - 1]
    local content = created[ci]
    assert(content.__class == "CanvasPanel", "inner pan canvas after the clip")
    local imgs = { created[ci + 1], created[ci + 2], created[ci + 3], created[ci + 4], created[ci + 5] }
    local labels = { created[ci + 6], created[ci + 7] }
    local ctitle
    -- the overlay may have been rebuilt by the earlier tests: use the newest set
    for i = #created, 1, -1 do
        if lastText(created[i]) == "Facility map" then ctitle = created[i]; break end
    end
    assert(ctitle and lastText(ctitle) == "Facility map", "title: " .. tostring(lastText(ctitle)))
    assert(visible(clip), "clip shown")
    assert(lastCall(clip.__name, "SetClipping").args[1] == 1, "clip to bounds")
    local brush = lastCall(imgs[1].__name, "SetBrushFromTexture")
    assert(visible(imgs[1]) and brush and brush.args[1].__name:find("worldmap\\Facility_Office1.png", 1, true),
        "office1 layer textured: " .. tostring(brush and brush.args[1].__name))
    do   -- office2 is stacked over the current level: dim, and drawn below it
        local c = lastCall(imgs[2].__name, "SetColorAndOpacity")
        assert(visible(imgs[2]) and c and math.abs(c.args[1].A - 0.25) < 1e-6,
            "office2 stacked: dim, got " .. tostring(c and c.args[1].A))
        local z1, z2 = slotCall(imgs[1], "SetZOrder"), slotCall(imgs[2], "SetZOrder")
        assert(z1 and z2 and z2 < z1, "stacked level drawn below the current one")
    end
    assert(not visible(imgs[3]), "lab not visited: hidden")
    assert(visible(labels[1]) and lastText(labels[1]):find("Office"), "office1 label")
    assert(not visible(labels[2]), "office2 map not found: no label")
    local seg1, seg2, station = created[ci + 8], created[ci + 9], created[ci + 10]
    assert(visible(imgs[4]), "persistent part touching the found office1 shown")
    assert(not visible(imgs[5]), "persistent part on its own hidden until visited")
    assert(visible(seg1), "track next to office1 shown")
    assert(not visible(seg2) and not visible(station), "track and station in the unvisited lab hidden")
    assert(lastCall(seg1.__name, "SetRenderTransformAngle").args[1] == 0, "horizontal track")
    local a2 = lastCall(seg2.__name, "SetRenderTransformAngle").args[1]
    assert(math.abs(a2 - math.deg(math.atan(500, 2000))) < 1e-6, "sloped track angle " .. a2)
    do   -- stations, buttons and keypads use the game's icons (Config.MapIcons)
        local function brush(img) local c = lastCall(img.__name, "SetBrushFromTexture"); return c and c.args[1].__name end
        assert(tostring(brush(station)):find("icon_train", 1, true) and not lastCall(station.__name, "SetRenderTransformAngle"),
            "station: train icon, not turned: " .. tostring(brush(station)))
        assert(tostring(brush(created[ci + 11])):find("icon_suv_64", 1, true), "vehicle recall: car icon")
        assert(tostring(brush(created[ci + 13])):find("icon_radiation", 1, true), "radiation leak: radiation icon")
        assert(tostring(brush(created[ci + 17])):find("icon_keypad_white", 1, true), "keypad: keypad icon")
    end
    local vehBtn, vehTxt = created[ci + 11], created[ci + 12]
    local wxBtn, wxTxt = created[ci + 13], created[ci + 14]
    local cartBtn, cartTxt = created[ci + 15], created[ci + 16]
    assert(visible(vehBtn) and visible(vehTxt), "vehicle recall in the found office1 shown")
    do   -- each marker keeps its legend colour once shown (not the keypad orange)
        local c = lastCall(vehBtn.__name, "SetColorAndOpacity").args[1]
        assert(c.R == 0.75 and c.G == 0.95, "vehicle recall marker green, as in the legend")
    end
    assert(lastText(vehTxt) == "Vehicle recall", "vehicle label: " .. tostring(lastText(vehTxt)))
    assert(not visible(wxBtn) and not visible(wxTxt), "weather button in the unvisited lab hidden")
    assert(lastText(wxTxt) == "Ends Radiation leak", "weather label: " .. tostring(lastText(wxTxt)))
    assert(not visible(cartBtn), "cart recall in the unvisited part hidden")
    local kpBtn, kpTxt, gkTxt = created[ci + 17], created[ci + 18], created[ci + 20]
    assert(visible(kpBtn) and visible(kpTxt), "keypad in the found office1 shown")
    assert(lastText(kpTxt) == "Class 3 (Hacker T3)", "keypad label: " .. tostring(lastText(kpTxt)))
    assert(lastText(gkTxt) == "Class 6 (Gatekey)", "class 6 label: " .. tostring(lastText(gkTxt)))
    do   -- marker names: bold, lighter than the marker, strong shadow
        local sh = lastCall(kpTxt.__name, "SetShadowColorAndOpacity").args[1]
        assert(sh.A > 0.9, "map names: strong shadow")
        assert(lastCall(kpTxt.__name, "SetShadowOffset").args[1].X >= 1.5, "map names: shadow at least 1.5 px")
        local tc = lastCall(kpTxt.__name, "SetColorAndOpacity").args[1].SpecifiedColor
        assert(tc and tc.G > 0.45 and tc.B > 0.3, "keypad name lighter than its icon")
        assert(lastCall(kpTxt.__name, "SetFont").args[1].TypefaceFontName:ToString() == "Bold", "marker names bold")
    end
    package.loaded["config"].WorldMapKeypads = false; frame()
    assert(not visible(kpBtn) and not visible(kpTxt) and visible(vehBtn), "WorldMapKeypads = false hides only keypads")
    package.loaded["config"].WorldMapKeypads = true; frame()

    -- A keypad already opened (Activated) is left off the map (or, with
    -- WorldMapOpenedKeypads, grey without a name); remembered per world
    do
        local function color(img) return lastCall(img.__name, "SetColorAndOpacity").args[1] end
        assert(color(kpBtn).R == 1, "unopened keypad orange")
        local kp = MockObj("Button_Keypad_C /Game/Maps/Facility_Office1.Facility_Office1:PersistentLevel.Keypad_2", {
            K2_GetActorLocation = function() return { X = 140, Y = 90, Z = 90 } end,   -- u = -90, v = 140
            Activated = true })
        World.keypads = { kp }
        press("KEY_M"); press("KEY_M"); frames(2)   -- reopening scans the keypads
        assert(not visible(kpBtn) and not visible(kpTxt), "opened keypad left off the map")
        assert(visible(gkTxt) or visible(created[ci + 19]), "the other keypad still shown")
        local Ck = package.loaded["config"]
        Ck.WorldMapOpenedKeypads = true; frame()
        assert(visible(kpBtn) and color(kpBtn).R < 0.5, "WorldMapOpenedKeypads: opened keypad grey")
        assert(lastCall(kpBtn.__name, "SetBrushFromTexture").args[1].__name:find("icon_unlock", 1, true),
            "opened keypad: unlock icon")
        assert(not visible(kpTxt), "opened keypad has no name")
        assert(visible(gkTxt) or color(created[ci + 19]).R == 1, "the other keypad stays orange")
        local f = assert(io.open(tmp .. "/AbioticMap/keypads.lua"))
        local kt = f:read("a"); f:close()
        assert(kt:find('["-100,100,100"] = true', 1, true), "opened keypad saved: " .. kt)
        World.keypads = {}   -- area unloaded: still known to be open
        press("KEY_M"); press("KEY_M"); frames(2)
        assert(color(kpBtn).R < 0.5, "opened keypad remembered while unloaded")
        kp.Activated = false; World.keypads = { kp }   -- loaded and locked again
        press("KEY_M"); press("KEY_M"); frames(2)
        assert(color(kpBtn).R == 1 and visible(kpTxt), "locked keypad orange again")
        Ck.WorldMapOpenedKeypads = nil; frame()
        assert(visible(kpBtn), "locked keypad shown with the default too")
        World.keypads = nil
    end

    -- Legend: a box in the map's bottom-left corner naming each colour; L toggles it
    local lgBg = created[ci + 25]
    local function legendRow(text)
        for j = ci + 26, ci + 26 + 2 * 16, 2 do
            if lastText(created[j + 1]) == text then return created[j], created[j + 1] end
        end
    end
    assert(visible(lgBg), "legend shown by default")
    for _, t in ipairs({ "You", "Your bed", "Tram track", "Tram station", "Button: ends a radiation leak", "Button: ends fog",
                         "Keypad: its code, or the hacker named", "Faded: another floor" }) do
        local img, tb = legendRow(t)
        assert(tb and visible(img) and visible(tb), "legend row: " .. t)
    end
    for t, icon in pairs({ ["Tram station"] = "icon_train", ["Button: ends fog"] = "icon_fog_128",
                           ["Keypad you have opened"] = "icon_unlock", You = "icon_objective_circle" }) do
        local img = legendRow(t)
        local c = lastCall(img.__name, "SetBrushFromTexture")
        assert(c and c.args[1].__name:find(icon, 1, true), "legend row " .. t .. " uses " .. icon)
    end
    local wimg, wtb = legendRow("Waypoint (P add, Del remove)")
    assert(wtb and visible(wtb), "waypoint legend row names the keys")
    assert(lastCall(wimg.__name, "SetRenderTransformAngle").args[1] == 45, "waypoint swatch is a diamond")
    local lgPos, lgSize = slotCall(lgBg, "SetPosition"), slotCall(lgBg, "SetSize")
    local cw = slotCall(clip, "SetSize")
    assert(lgPos.X >= -cw.X / 2 and lgPos.Y + lgSize.Y <= cw.Y / 2 and lgPos.Y > 0, "legend in the bottom-left corner")
    package.loaded["config"].WorldMapKeypads = false; frame()
    assert(not visible((legendRow("Keypad: its code, or the hacker named"))), "keypad row hidden with the keypads")
    package.loaded["config"].WorldMapKeypads = true; frame()
    press("KEY_L"); frame()
    assert(not visible(lgBg) and not visible((legendRow("You"))), "L hides the legend")
    press("KEY_L"); frame()
    assert(visible(lgBg), "L shows it again")

    -- Key help: every map key listed in the top-right corner while the map is open
    local khBg = created[ci + 58]
    local function keyRow(keys)
        for j = ci + 59, ci + 59 + 2 * 12, 2 do
            if lastText(created[j]) == keys then return created[j], created[j + 1] end
        end
    end
    local expect = { ["PgUp / PgDn, wheel"] = "zoom in / out", Arrows = "pan (Shift: small, Ctrl: big steps)",
        Home = "centre on you", P = "add a waypoint", Del = "remove the nearest waypoint",
        ["Ctrl+Del"] = "remove all waypoints", L = "colour legend on / off", F7 = "nameplates on / off",
        ["M / Esc"] = "close the map", Mouse = "pan (move the mouse)" }
    for keys, what in pairs(expect) do
        local kt, tt = keyRow(keys)
        assert(kt and visible(kt) and visible(tt) and lastText(tt) == what, "key help row: " .. keys)
        for _, w in ipairs({ kt, tt }) do
            local pv = lastCall(w.__name, "SetRenderTransformPivot")
            assert(pv and pv.args[1].X == 0, "key help text scales from its left edge: " .. keys)
        end
    end
    assert(visible(khBg), "key help box shown")
    local mapHost
    for w, start in pairs(hostStart) do if start == mapBase then mapHost = w end end
    local function hostVis() local c = lastCall(mapHost.__name, "SetVisibility"); return c and c.args[1] end
    press("KEY_ESCAPE"); frame()
    assert(hostVis() == 1, "Esc closes the map")
    press("KEY_ESCAPE"); frame()
    assert(hostVis() == 1, "Esc does not open it")
    press("KEY_M"); frames(2)
    assert(hostVis() == 3, "M opens it again")
    press("KEY_L"); frame()
    assert(visible(khBg), "L hides only the legend, not the keys")
    press("KEY_L"); frame()
    -- it fits the map on the narrowest (portrait) screen, in the top-right corner, clear of the legend
    World.viewport = { X = 1080, Y = 1920, scale = 1 }
    frames(15)
    do
        local cw = slotCall(clip, "SetSize")
        local p, sz = slotCall(khBg, "SetPosition"), slotCall(khBg, "SetSize")
        assert(p.X + sz.X <= cw.X / 2 and p.Y >= -cw.Y / 2 and p.Y + sz.Y < 0, "key help in the top-right corner")
        local lp = slotCall(lgBg, "SetPosition")
        assert(p.Y + sz.Y <= lp.Y, "key help and legend do not overlap")
        local kt, tt = keyRow("Arrows")
        local f = lastCall(tt.__name, "SetFont").args[1]
        local tp = slotCall(tt, "SetPosition")
        local right = tp.X + utf8.len(lastText(tt)) * f.Size * 4 / 3 * 0.45
        assert(right <= p.X + sz.X and right >= p.X + sz.X - 3 * f.Size, "key help box fits its measured text")
        assert(p.X + sz.X == cw.X / 2 and p.Y == -cw.Y / 2, "key help flush in the top-right corner")
        assert(lp.X == -cw.X / 2 and lp.Y + slotCall(lgBg, "SetSize").Y == cw.Y / 2, "legend flush in the bottom-left corner")
    end
    -- turned off, the main keys go back into the footer, and still fit
    package.loaded["config"].WorldMapKeyHelp = false; frames(2)
    assert(not visible(khBg) and not visible((keyRow("Arrows"))), "WorldMapKeyHelp = false hides the box")
    local st
    for i = #created, 1, -1 do
        local t = lastText(created[i])
        if t and t:find("waypoint") and t:find("areas mapped") then st = created[i]; break end
    end
    assert(st, "facility footer with key hints")
    local f = lastCall(st.__name, "SetFont").args[1]
    local _, _, _, _, ssz = rect(st)
    for line in (lastText(st) .. "\n"):gmatch("(.-)\n") do
        assert(utf8.len(line) * f.Size * 4 / 3 * 0.55 <= ssz.X, "facility footer line too wide: " .. line)
    end
    package.loaded["config"].WorldMapKeyHelp = nil
    World.viewport = { X = 1920, Y = 1080, scale = 1 }
    frames(15)

    -- Waypoints: P drops one at the view centre, Del removes the nearest, Ctrl+Del all
    local bedImg, bedTxt, cross = created[ci + 21], created[ci + 22], created[ci + 23]
    assert(not visible(cross), "no centre cross while centred")
    local function waypointLabel(n)
        for i = #created, 1, -1 do
            local t = lastText(created[i])
            if t and t:match("^" .. n .. "  ") then return created[i], t end
        end
    end
    press("KEY_P"); frame()
    local wp1, t1 = waypointLabel(1)
    assert(wp1 and visible(wp1) and t1 == "1  0 m", "waypoint at the player: " .. tostring(t1))
    press("KEY_RIGHT_ARROW"); frame()
    assert(visible(cross), "centre cross while panned")
    press("KEY_P"); frame()
    local wp2, t2 = waypointLabel(2)
    assert(wp2 and visible(wp2) and t2 == "2  6 m", "waypoint at the panned centre: " .. tostring(t2))
    local wf = assert(io.open(tmp .. "/AbioticMap/waypoints.lua"))
    local wtxt = wf:read("a"); wf:close()
    assert(select(2, wtxt:gsub("{ u = ", "")) == 2 and wtxt:find("u = 630, v = 0 }", 1, true)
        and wtxt:find("u = 0, v = 0, z = 100 }", 1, true), "waypoints saved: " .. wtxt)
    press("KEY_DEL"); frame()   -- the panned centre is nearest waypoint 2
    assert(lastText(wp1) == "1  0 m" and not visible(wp2), "nearest waypoint removed")
    press("KEY_HOME"); frame()
    assert(not visible(cross), "cross gone after recentring")
    press("KEY_P"); frame()
    press("KEY_DEL+MOD_CONTROL"); frame()
    assert(not visible(wp1) and not visible(wp2), "Ctrl+Del clears all waypoints")
    wf = assert(io.open(tmp .. "/AbioticMap/waypoints.lua"))
    wtxt = wf:read("a"); wf:close()
    assert(not wtxt:find("{ u = ", 1, true), "cleared waypoints saved")

    -- Without an Employee Locator the map does not show where you are
    do
        local C = package.loaded["config"]
        C.MapNeedsLocator = true
        World.selfEquip = { "trinket_friendfinder" }
        frames(15)
        local marker = created[mapBase + 7]
        assert(visible(marker), "with a locator: your marker")
        local p0 = slotCall(imgs[1], "SetPosition")
        World.selfEquip = {}
        frames(15)
        assert(not visible(marker), "no locator: no marker")
        assert(visible(cross), "no locator: the cross marks where P drops a waypoint")
        local st
        for i = #created, 1, -1 do
            local t = lastText(created[i])
            if t and t:find("areas mapped") then st = t; break end
        end
        assert(st and st:find("^No Employee Locator"), "status says the position is unknown: " .. tostring(st))
        -- walking does not move the view: it stays where the locator was last carried
        World.loc = { X = 300, Y = -400, Z = 100 }
        frames(15)
        local p1 = slotCall(imgs[1], "SetPosition")
        assert(math.abs(p1.X - p0.X) < 1e-6 and math.abs(p1.Y - p0.Y) < 1e-6, "view stays at the last fix")
        -- a waypoint goes at the view centre (the last fix), without your height, and shows no distance
        press("KEY_P"); frame()
        local wlabel
        for i = #created, 1, -1 do
            if lastText(created[i]) == "1" then wlabel = created[i]; break end
        end
        assert(wlabel and visible(wlabel), "waypoint number without a distance")
        local wf2 = assert(io.open(tmp .. "/AbioticMap/waypoints.lua"))
        local wt = wf2:read("a"); wf2:close()
        assert(wt:find("{ u = 0, v = 0 }", 1, true), "waypoint at the last fix, no z: " .. wt)
        press("KEY_DEL+MOD_CONTROL"); frame()
        -- carrying it again: marker back, the view follows you
        World.selfEquip = { "watch_employeelocator" }
        frames(15)
        assert(visible(marker) and not visible(cross), "locator again: marker back")
        local p2 = slotCall(imgs[1], "SetPosition")
        assert(math.abs(p2.X - p0.X) > 1, "view follows you again")
        World.loc = { X = 0, Y = 0, Z = 100 }
        World.selfEquip = {}
        C.MapNeedsLocator = false
        frames(15)
    end

    -- Bed: CurrentBed of your character, remembered in bed.lua
    local function bedFile()
        local f = io.open(tmp .. "/AbioticMap/bed.lua")
        if not f then return "" end
        local t = f:read("a"); f:close(); return t
    end
    assert(not visible(bedImg) and not visible(bedTxt), "no bed yet")
    local bedLoc = { X = 500, Y = 0, Z = 100 }
    local bed = MockObj("Deployed_Furniture_Bed_ParentBP_C /Game/Maps/Facility_Office1.Facility_Office1:PersistentLevel.Bed_1",
        { K2_GetActorLocation = function() return bedLoc end })
    rawset(pawn, "CurrentBed", bed)
    frames(31)
    assert(visible(bedImg) and visible(bedTxt) and lastText(bedTxt) == "Bed  5 m", "bed shown: " .. tostring(lastText(bedTxt)))
    assert(lastCall(bedImg.__name, "SetRenderOpacity").args[1] == 1, "bed in view: full opacity")
    assert(bedFile():find('["server"] = { x = 500, y = 0, z = 100 }', 1, true), "bed saved: " .. bedFile())
    -- far away: kept at the edge of the view, dimmed
    bedLoc = { X = 90000, Y = 0, Z = 100 }
    frames(30)
    assert(lastText(bedTxt) == "Bed  900 m" and lastCall(bedImg.__name, "SetRenderOpacity").args[1] == 0.5,
        "far bed at the edge, dimmed: " .. tostring(lastText(bedTxt)))
    local bp = slotCall(bedImg, "SetPosition")
    assert(bp.Y > 0 and bp.Y < slotCall(clip, "SetSize").Y / 2, "far bed pinned inside the view: " .. bp.Y)
    bedLoc = { X = 500, Y = 0, Z = 100 }
    frames(30)
    -- its area unloaded (no bed actor anywhere): still shown from bed.lua
    rawset(pawn, "CurrentBed", nil)
    World.beds = nil
    frames(160)
    assert(visible(bedImg) and lastText(bedTxt) == "Bed  5 m", "bed remembered while not loaded")
    -- someone else's bed is found by the scan and is not yours: the same spot is still yours
    local alicePS = PlayerStateMock("Alice")
    World.beds = { MockObj("Deployed_Furniture_Bed_ParentBP_C /Game/Maps/X.X:PersistentLevel.Bed_2", {
        K2_GetActorLocation = function() return { X = 800, Y = 0, Z = 100 } end,
        BedOwnerPlayerState = MockObj("PS_Alice", alicePS) }),
      MockObj("Deployed_Furniture_Bed_ParentBP_C /Game/Maps/X.X:PersistentLevel.Bed_3", {
        K2_GetActorLocation = function() return { X = 1500, Y = 0, Z = 100 } end,
        BedOwnerLastPlayerName = { ToString = function() return "Me" end } }) }
    frames(160)
    assert(visible(bedTxt) and lastText(bedTxt) == "Bed  15 m", "own bed found by owner name: " .. tostring(lastText(bedTxt)))
    -- standing near its spot, beds are loaded, none is yours: the bed was removed
    table.remove(World.beds, 2)
    frames(160)
    assert(not visible(bedImg) and not visible(bedTxt), "removed bed forgotten")
    assert(not bedFile():find("server", 1, true), "forgotten bed saved: " .. bedFile())
    World.beds = nil

    -- Death bag: CurrentDeathLocation marks it until it is picked up (deathbags.lua)
    do
        local function bagFile()
            local f = io.open(tmp .. "/AbioticMap/deathbags.lua")
            if not f then return "" end
            local t = f:read("a"); f:close(); return t
        end
        local bagBase = #created   -- bag widgets are made on first use, after this
        local function bagLabels()
            local out = {}
            for i = bagBase + 1, #created do
                local t = lastText(created[i])
                if t and t:match("^Bag") and visible(created[i]) then out[#out + 1] = t end
            end
            return out
        end
        local realTime, now = os.time, 1000000
        os.time = function(...) if select("#", ...) > 0 then return realTime(...) end return now end
        local function corpse(x, fields)
            fields = fields or {}
            fields.K2_GetActorLocation = function() return { X = x, Y = 0, Z = 100 } end
            return MockObj("Abiotic_PlayerCorpse_C /Game/Maps/Facility.Facility:PersistentLevel.Corpse_" .. x, fields)
        end
        assert(#bagLabels() == 0, "no bag before dying")
        rawset(pawn, "CurrentDeathLocation", { X = 3000, Y = 0, Z = 100 })
        frames(31)
        local labels = bagLabels()
        assert(#labels == 1 and labels[1] == "Bag  30 m", "bag shown at the death spot: " .. table.concat(labels, ","))
        assert(bagFile():find("{ x = 3000, y = 0, z = 100 }", 1, true) and bagFile():find("last = { x = 3000", 1, true),
            "bag saved: " .. bagFile())
        -- next to it, just after dying, before the bag actor is seen: kept
        World.loc = { X = 3000, Y = 0, Z = 100 }
        frames(30)
        assert(#bagLabels() == 1, "bag kept just after dying")
        -- later, the bag is there and still full: kept
        now = now + 60
        World.corpses = { corpse(3100, { Looted = false }) }
        frames(30)
        assert(#bagLabels() == 1, "full bag kept")
        -- emptied: forgotten, and not added again from the same death spot
        rawset(World.corpses[1], "Looted", true)
        frames(30)
        assert(#bagLabels() == 0, "emptied bag forgotten")
        World.corpses = nil
        frames(60)
        assert(#bagLabels() == 0 and bagFile():find("spots = {\n        },", 1, true), "picked-up bag stays forgotten: " .. bagFile())
        assert(bagFile():find("last = { x = 3000", 1, true), "last death spot kept")
        -- a new death: a new bag; gone from its spot (no bag actor there) once you go back
        World.loc = { X = 0, Y = 0, Z = 100 }
        rawset(pawn, "CurrentDeathLocation", { X = -2000, Y = 0, Z = 100 })
        frames(30)
        assert(#bagLabels() == 1 and bagLabels()[1] == "Bag  20 m", "second bag: " .. table.concat(bagLabels(), ","))
        now = now + 60
        World.loc = { X = -1900, Y = 0, Z = 100 }
        frames(30)
        assert(#bagLabels() == 0, "bag gone from its spot forgotten")
        -- a bag of yours seen by the scan (death spot unreadable) is added; Del removes a stale marker
        World.loc = { X = 0, Y = 0, Z = 100 }
        rawset(pawn, "CurrentDeathLocation", nil)
        World.corpses = { corpse(20000, { Looted = false, PlayerName = { ToString = function() return "Me" end } }),
                          corpse(25000, { Looted = false, PlayerName = { ToString = function() return "Alice" end } }) }
        frames(160)
        labels = bagLabels()
        assert(#labels == 1 and labels[1] == "Bag  200 m", "own bag found by name, not others': " .. table.concat(labels, ","))
        World.corpses = nil
        press("KEY_DEL+MOD_CONTROL"); frame()
        assert(#bagLabels() == 1, "Ctrl+Del clears waypoints, not bags")
        press("KEY_DEL"); frame()   -- no waypoints: the nearest marker is the bag
        assert(#bagLabels() == 0 and not bagFile():find("{ x = 20000", 1, true), "Del removes the bag marker")
        -- turned off: not shown
        local C = package.loaded["config"]
        rawset(pawn, "CurrentDeathLocation", { X = 4000, Y = 0, Z = 100 })
        frames(30)
        assert(#bagLabels() == 1, "third bag")
        C.WorldMapDeathBag = false
        frames(30)
        assert(#bagLabels() == 0, "WorldMapDeathBag = false hides bags")
        C.WorldMapDeathBag = nil
        frames(30)
        press("KEY_DEL"); frame()
        assert(#bagLabels() == 0, "third bag removed")
        rawset(pawn, "CurrentDeathLocation", nil)
        os.time = realTime
    end

    -- NPCs and vendors: shown once talked to (NarrativeState or standing next to them), kept in npcs.lua
    do
        local C = package.loaded["config"]
        local function npcFile()
            local f = io.open(tmp .. "/AbioticMap/npcs.lua")
            if not f then return "" end
            local t = f:read("a"); f:close(); return t
        end
        local realTime, now = os.time, 2000000
        os.time = function(...) if select("#", ...) > 0 then return realTime(...) end return now end
        local function step() now = now + 5; frames(30) end
        local npcBase = #created   -- NPC widgets are made on first use
        local function shown()
            local out = {}
            for i = npcBase + 1, #created do
                local t = lastText(created[i])
                if t and visible(created[i]) and not t:find("m$") then out[#out + 1] = t end
            end
            table.sort(out)
            return table.concat(out, ",")
        end
        local function npc(cls, n, y, fields)   -- along Y: across the wide map view
            fields = fields or {}
            fields.K2_GetActorLocation = function() return { X = 0, Y = y, Z = 100 } end
            return MockObj(cls .. " /Game/Maps/Facility_Office1.Facility_Office1:PersistentLevel." .. cls .. "_" .. n, fields)
        end
        World.loc = { X = 0, Y = 0, Z = 100 }
        local abe = npc("NarrativeNPC_Human_ParentBP_C", 1, -2800,
            { NarrativeState = 0, IsDead = false, NarrativeNPC_ConversationRow = { RowName = FName("Abe_Offices") } })
        local janet = npc("NarrativeNPC_Human_ParentBP_C", 2, -2600,
            { NarrativeState = 0, NarrativeNPC_ConversationRow = { RowName = FName("Janet_Offices") } })
        local trader = npc("NarrativeNPC_Human_TRADER_C", 3, 2800, { NarrativeState = 0 })
        -- an NPC not placed yet reads as the world origin: never marked
        local ghost = npc("NarrativeNPC_MarionTrader_C", 4, 0, { NarrativeState = 2 })
        rawset(ghost, "K2_GetActorLocation", function() return { X = 0, Y = 0, Z = 0 } end)
        World.npcs = { abe, janet, trader, ghost }
        step()
        assert(shown() == "", "NPCs not talked to are not shown: " .. shown())
        rawset(abe, "NarrativeState", 2)   -- FirstContactMade
        step()
        assert(shown() == "Abe", "NPC talked to is shown by its game name: " .. shown())
        -- standing next to the vendor counts as talking to it
        World.loc = { X = 100, Y = 2700, Z = 100 }
        step()
        assert(shown() == "TRADER", "vendor met by standing next to it (Abe now out of view): " .. shown())
        local tradeImg
        for i = npcBase + 1, #created do
            local c = lastCall(created[i].__name, "SetBrushFromTexture")
            if c and c.args[1].__name:find("icon_suitcase", 1, true) then tradeImg = created[i] end
        end
        assert(tradeImg and visible(tradeImg), "vendor drawn with the suitcase icon")
        -- icon set before the marker goes on the map canvas (as bags do); after, it stalled ~22 ms each
        local brushAt, placedAt
        for i, c in ipairs(calls) do
            if c.obj == tradeImg.__name and c.m == "SetBrushFromTexture" then brushAt = brushAt or i end
            if c.m == "AddChildToCanvas" and c.args[1] == tradeImg then placedAt = placedAt or i end
        end
        assert(brushAt and placedAt and brushAt < placedAt, "NPC icon set before placing")
        now = now + 20
        World.loc = { X = 0, Y = 0, Z = 100 }
        step()
        local f = npcFile()
        assert(f:find('["Abe_Offices"] = { name = "Abe", x = 0, y = -2800', 1, true) and f:find("met = true", 1, true)
            and f:find('["Janet_Offices"] = { name = "Janet", x = 0, y = -2600, z = 100, vendor = false, met = false }', 1, true)
            and f:find('["NarrativeNPC_Human_TRADER_C"]', 1, true), "NPCs saved: " .. f)
        -- "all" also shows the ones not met yet; false hides them
        C.WorldMapNPCs = "all"; step()
        assert(shown() == "Abe,Janet,TRADER", "all NPCs: " .. shown())
        -- walking: NPCs leaving the view keep the others' markers as they are
        do
            local n0 = #calls
            for i = 1, 20 do World.loc = { X = 0, Y = 150 * i, Z = 100 }; frame() end
            local texts = 0
            for i = n0 + 1, #calls do if calls[i].m == "SetText" and created[npcBase + 1] then
                for j = npcBase + 1, #created do if calls[i].obj == created[j].__name then texts = texts + 1 end end
            end end
            assert(texts == 0, "walking relabels NPC markers: " .. texts)
            World.loc = { X = 0, Y = 0, Z = 100 }; frames(3)
        end
        C.WorldMapNPCs = false; step()
        assert(shown() == "", "WorldMapNPCs = false hides NPCs: " .. shown())
        C.WorldMapNPCs = nil
        -- unloaded: still shown from npcs.lua; gone from its spot when you are there: forgotten
        World.npcs = { trader }
        step()
        assert(shown() == "Abe,TRADER", "NPC kept while not loaded: " .. shown())
        World.loc = { X = 0, Y = -2750, Z = 100 }
        step()
        now = now + 20
        step()
        assert(shown() == "" and not npcFile():find("Abe_Offices", 1, true), "NPC not at its spot forgotten: " .. npcFile())
        -- a dead NPC is forgotten
        World.loc = { X = 0, Y = 0, Z = 100 }
        rawset(trader, "IsDead", true)
        step()
        assert(shown() == "", "dead NPC forgotten: " .. shown())
        World.npcs = nil
        os.time = realTime
        assert(maxTexImports == 1, "at most one layer PNG loaded per frame: " .. maxTexImports)
        -- no FindAllOf (a frame stall) while GetAllActorsOfClass works
        for _, c in ipairs({ "NarrativeNPC_ParentBP_C", "Deployed_Furniture_Bed_ParentBP_C",
                "Abiotic_PlayerCorpse_C", "Button_Keypad_C" }) do
            assert((scans[c] or 0) == 0, c .. " scanned " .. tostring(scans[c]) .. " times")
        end
        -- empty slots: no other field names tried once ItemDataTable gave a row
        local m0 = slotMisses
        frames(60)
        assert(slotMisses == m0, "empty inventory slots read other fields: " .. (slotMisses - m0))
        -- Config.EngineSettings: set once with console commands
        local cmds = {}
        for _, c in ipairs(calls) do
            if c.m == "ExecuteConsoleCommand" then cmds[#cmds + 1] = c.args[2] end
        end
        assert(#cmds == 8 and cmds[2] == "s.PriorityAsyncLoadingExtraTime 2", "engine settings: " .. table.concat(cmds, "; "))
        -- if it fails: FindAllOf, but at most every 10 s
        World.noActorList = true
        frames(150)
        assert((scans["NarrativeNPC_ParentBP_C"] or 0) == 1, "fallback FindAllOf throttled: " .. tostring(scans["NarrativeNPC_ParentBP_C"]))
        World.noActorList = nil
    end
    local Cb = package.loaded["config"]
    Cb.WorldMapButtonLabelSpan = 5000; frame()   -- view wider than this: short names
    assert(visible(vehBtn) and visible(vehTxt) and lastText(vehTxt) == "Vehicle",
        "short recall name when zoomed out: " .. tostring(lastText(vehTxt)))
    assert(lastText(kpTxt) == "Hacker T3", "short keypad name: " .. tostring(lastText(kpTxt)))
    press("KEY_PAGE_UP"); frame()
    assert(visible(vehTxt) and lastText(vehTxt) == "Vehicle recall", "full recall name when zoomed in")
    press("KEY_PAGE_DOWN"); Cb.WorldMapButtonLabelSpan = nil; frame()
    -- names shrink as you zoom out past WorldMapButtonLabelSpan (here: the whole span is past it)
    do
        local function fsize(tb) return lastCall(tb.__name, "SetFont").args[1].Size end
        local s1, sv = fsize(labels[1]), fsize(vehTxt)
        Cb.WorldMapButtonLabelSpan = 2500; frame()
        assert(fsize(labels[1]) < s1 and fsize(vehTxt) < sv,
            string.format("zoomed out, smaller names: sector %s -> %s, button %s -> %s", s1, fsize(labels[1]), sv, fsize(vehTxt)))
        Cb.WorldMapButtonLabelSpan = nil; frame()
        assert(fsize(labels[1]) == s1, "back to full size")
    end
    local mapW = slotCall(clip, "SetSize").X
    local function size1() return slotCall(imgs[1], "SetSize").X end
    -- span clamps to the layers' extent: max(6000, 2 * 2000) * 1.05
    assert(math.abs(size1() - 2000 * mapW / 6300) < 1e-6, "layer size " .. size1())
    local function pos1() return slotCall(imgs[1], "SetPosition") end
    assert(math.abs(pos1().X) < 1e-6 and math.abs(pos1().Y) < 1e-6, "office1 centred on the player")

    -- Zoom in (PgUp), pan (arrows), recentre (Home)
    local s0 = size1()
    press("KEY_PAGE_UP"); frame()
    assert(math.abs(size1() - s0 * 1.5) < 1e-6, "zoomed in")
    press("KEY_PAGE_DOWN"); frame()
    assert(math.abs(size1() - s0) < 1e-6, "zoomed out")
    press("KEY_RIGHT_ARROW"); frame()
    assert(pos1().X < -1, "panned right: layer moves left")
    press("KEY_HOME"); frame()
    assert(math.abs(pos1().X) < 1e-6, "recentred")

    -- Mouse wheel: the game's hotbar scroll events zoom; the slot is put back
    local BP = "/Game/Blueprints/Characters/Abiotic_PlayerCharacter.Abiotic_PlayerCharacter_C:"
    local up = hooks[BP .. "InpActEvt_PreviousHotbarItem_K2Node_InputActionEvent_8"]
    local down = hooks[BP .. "InpActEvt_NextHotbarItem_K2Node_InputActionEvent_7"]
    assert(up and down, "hotbar scroll events hooked")
    local IDX = "Index_5_6BDC7B3944A5DE0B319F9FA20720872F"
    local function scroll(hook, newIndex, hookFirst)   -- the game moves the slot; hooks may see it before or after
        if hookFirst then hook(pawn) end
        pawn.CurrentHotbarSlotSelected[IDX] = newIndex
        if not hookFirst then hook(pawn) end
        flush()
    end
    scroll(up, 1, true)
    assert(math.abs(size1() - s0 * 1.5) < 1e-6, "wheel up zooms in")
    assert(pawn.CurrentHotbarSlotSelected[IDX] == 2, "hotbar slot put back")
    scroll(down, 3, false); frames(2)
    assert(math.abs(size1() - s0) < 1e-6, "wheel down zooms out")
    assert(pawn.CurrentHotbarSlotSelected[IDX] == 2, "slot put back when the hook runs after the change")
    pawn.CurrentHotbarSlotSelected[IDX] = 4; frames(3)   -- the game finishes a late change
    assert(pawn.CurrentHotbarSlotSelected[IDX] == 2, "late change undone during the hold")
    frames(25)
    pawn.CurrentHotbarSlotSelected[IDX] = 5; frames(2)   -- number key long after the scroll
    assert(pawn.CurrentHotbarSlotSelected[IDX] == 5, "slot changes are kept once the hold ends")
    pawn.CurrentHotbarSlotSelected[IDX] = 2; frames(2)

    -- Mouse: the look events pan the open map; look input is ignored meanwhile
    do
        local turn = hooks[BP .. "InpAxisEvt_Turn_K2Node_InputAxisEvent_3"]
        local look = hooks[BP .. "InpAxisEvt_LookUp_K2Node_InputAxisEvent_4"]
        assert(turn and look, "look events found and hooked")
        local function ignoring() local c = lastCall((currentPC or pc).__name, "SetIgnoreLookInput"); return c and c.args[1] end
        assert(ignoring() == true, "camera held still while the map is open")
        local function axis(v) return { get = function() return v end } end
        local p0 = pos1()
        local function shift() local c = lastCall(content.__name, "SetRenderTranslation"); return c and c.args[1] end
        local sh0 = shift() or { X = 0, Y = 0 }
        local function rawPos() return lastCall("CanvasPanelSlot:" .. imgs[1].__name, "SetPosition").args[1] end
        local raw0 = rawPos()
        turn(pawn, axis(3))   -- shifted at once, before any refresh
        local sh = shift()
        assert(sh and sh.X - sh0.X < -1 and math.abs(sh.Y - sh0.Y) < 1e-6, "mouse right: contents shift left in the same frame")
        local mk = lastCall(R.marker.__name, "SetRenderTranslation")
        assert(mk and math.abs(mk.args[1].X - (sh.X - sh0.X)) < 1e-6, "your marker shifts with the map")
        turn(pawn, axis(2)); look(pawn, axis(-4)); frame(); frame()
        mk = lastCall(R.marker.__name, "SetRenderTranslation")
        assert(mk.args[1].X == 0 and mk.args[1].Y == 0, "a full refresh redraws your marker at the new pan")
        local raw1 = rawPos()
        assert(raw1.X == raw0.X and raw1.Y == raw0.Y, "panning moves the content, not each map piece")
        local p1 = pos1()
        assert(p1.X < p0.X - 1 and p1.Y > p0.Y + 1, "mouse right and up: the view moves right and up")
        press("KEY_HOME"); frame()
        assert(math.abs(pos1().X - p0.X) < 1e-6, "Home recentres after mouse panning")
        turn(pawn, axis(4)); frame()
        assert(math.abs(pos1().X - p0.X) > 1, "panned again")
        press("KEY_M"); flush(); press("KEY_M"); frames(2)
        assert(math.abs(pos1().X - p0.X) < 1e-6, "reopening the map centres it on you")
        local Cr = package.loaded["config"]
        Cr.WorldMapRecentreOnOpen = false
        turn(pawn, axis(4)); frame()
        local pk = pos1().X
        press("KEY_M"); flush(); press("KEY_M"); frames(2)
        assert(math.abs(pos1().X - pk) < 1e-6, "WorldMapRecentreOnOpen = false keeps the pan")
        Cr.WorldMapRecentreOnOpen = nil
        press("KEY_HOME"); frame()
        press("KEY_M"); flush()
        assert(ignoring() == false, "look input given back when the map closes")
        turn(pawn, axis(50)); frame()
        press("KEY_M"); frames(2)
        assert(ignoring() == true and math.abs(pos1().X - p0.X) < 1e-6, "mouse moves while closed do not pan the map")
        local Cm = package.loaded["config"]
        Cm.MousePan = false; frame()
        assert(ignoring() == false, "MousePan = false gives look input back")
        turn(pawn, axis(5)); frames(2)
        assert(math.abs(pos1().X - p0.X) < 1e-6, "MousePan = false: no panning")
        Cm.MousePan = nil; frame()
    end

    -- Walking into the Lab reveals it and remembers the visit
    World.level, World.loc = "Facility_Lab", { X = -1000, Y = -4000, Z = -1800 }
    frames(15)
    assert(visible(imgs[3]), "lab revealed after visiting")
    assert(visible(imgs[1]), "office1 still shown (faint)")
    local c = lastCall(imgs[1].__name, "SetColorAndOpacity")
    assert(c and math.abs(c.args[1].A - 0.4) < 1e-6, "other level faint: " .. tostring(c and c.args[1].A))
    local f = assert(io.open(tmp .. "/AbioticMap/visited.lua"))
    local txt = f:read("a"); f:close()
    assert(txt:find("Facility_Lab", 1, true), "visit saved")
    for _ = 1, 3 do press("KEY_DOWN_ARROW"); frame() end   -- pan to it (it is below the view)
    frames(15)   -- one layer texture loads per update
    assert(visible(imgs[5]), "part shown: a visit to a name it took over (was) counts")
    press("KEY_HOME"); frames(2)
    assert(visible(seg2), "lab track shown after the visit")
    assert(visible(station), "lab station shown after the visit: mapH " .. slotCall(clip, "SetSize").Y)
    do   -- a plate behind the station icon keeps the track from showing through it
        local plate
        for i = ci + 1, #created do
            local c = lastCall(created[i].__name, "SetColorAndOpacity")
            if c and c.args[1].R == 0.03 and c.args[1].G == 0.05 then plate = created[i]; break end
        end
        assert(plate and visible(plate), "station plate shown with the station")
        assert(slotCall(plate, "SetZOrder") == 501 and slotCall(station, "SetZOrder") == 502,
            "plate between the track and the icon")
        assert(slotCall(plate, "SetPosition").X == slotCall(station, "SetPosition").X, "plate under the icon")
    end
    assert(visible(wxBtn) and visible(wxTxt), "weather button shown after the visit")
    do
        local k = slotCall(clip, "SetSize").X / 6300
        local p = slotCall(wxBtn, "SetPosition")
        assert(math.abs(p.X - 100 * k) < 1e-6 and math.abs(p.Y - 100 * k) < 1e-6, "weather button position")
        assert(slotCall(wxTxt, "SetPosition").X > p.X, "label to the right of its marker")
    end
    Cb.WorldMapButtonLabelSpan = 5000; frame()   -- view wider than this: recall names hidden
    assert(visible(wxTxt), "weather name kept")
    Cb.WorldMapButtonLabelSpan = nil
    do
        local mw = slotCall(clip, "SetSize").X
        local th = math.max(2, math.min(4, mw * 0.0025))
        local k = mw / 6300
        local sz = slotCall(seg1, "SetSize")
        assert(math.abs(sz.X - (2000 * k + th)) < 1e-6 and math.abs(sz.Y - th) < 1e-6, "track strip size")
        local p = slotCall(seg1, "SetPosition")   -- player at u 4000, v -1000 in the lab
        assert(math.abs(p.X - (1000 - 4000) * k) < 1e-6 and math.abs(p.Y - 1000 * k) < 1e-6, "track strip position")
    end
    local Cfg = package.loaded["config"]
    Cfg.WorldMapTram = false; frame()
    assert(not visible(seg1) and not visible(station), "WorldMapTram = false hides the tram")
    Cfg.WorldMapTram = true; frame()
    Cfg.WorldMapButtons = false; frame()
    assert(not visible(wxBtn) and not visible(wxTxt), "WorldMapButtons = false hides the buttons")
    Cfg.WorldMapButtons = true; frame()
    local st
    for i = #created, 1, -1 do
        local t = lastText(created[i])
        if t and t:find("areas mapped") then st = t; break end
    end
    assert(st and st:find("3 of 3 areas mapped"), "status: " .. tostring(st))

    -- Standing in the persistent level reveals the part you are in
    World.level, World.loc = "Facility", { X = 1500, Y = -4000, Z = 100 }
    frames(15)
    assert(visible(imgs[5]), "persistent part shown while standing in it")
    assert(visible(cartBtn) and lastText(cartTxt) == "Cart recall", "cart recall shown with its part")
    f = assert(io.open(tmp .. "/AbioticMap/visited.lua"))
    txt = f:read("a"); f:close()
    assert(txt:find("Facility#2", 1, true), "part visit saved")
    st = nil
    for i = #created, 1, -1 do
        local t = lastText(created[i])
        if t and t:find("areas mapped") then st = t; break end
    end
    assert(st and st:find("3 of 3 areas mapped"), "parts are not counted as areas: " .. tostring(st))

    -- A label first shown later (its map found now) still gets the small font
    assert(not lastCall(labels[2].__name, "SetFont"), "hidden label not styled yet")
    World.maps[#World.maps + 1] = "Map_Office2"
    World.level, World.loc = "Facility_Office1", { X = 0, Y = 0, Z = 100 }
    frames(15)
    local lf = lastCall(labels[2].__name, "SetFont")
    assert(visible(labels[2]) and lf and lf.args[1].Size <= 13, "late label styled small")

    -- Turned off (or files missing): a message instead of the map
    Config.WorldMap = false; frame()
    assert(not visible(clip) and visible(R.unknown) and lastText(R.unknown):find("turned off"),
        "turned-off message: " .. tostring(lastText(R.unknown)))
    Config.WorldMap = true; frame()
    assert(visible(clip) and not visible(R.unknown) and lastText(ctitle) == "Facility map", "facility map back")
    press("KEY_M"); frame()
    -- with the map closed the wheel is the game's again
    local hk = hooks["/Game/Blueprints/Characters/Abiotic_PlayerCharacter.Abiotic_PlayerCharacter_C:InpActEvt_NextHotbarItem_K2Node_InputActionEvent_7"]
    hk(pawn); pawn.CurrentHotbarSlotSelected.Index_5_6BDC7B3944A5DE0B319F9FA20720872F = 3; flush(); frames(3)
    assert(pawn.CurrentHotbarSlotSelected.Index_5_6BDC7B3944A5DE0B319F9FA20720872F == 3, "closed map: hotbar scrolls")
end

-- Waypoints in the 3D view: number and distance float over each waypoint
do
    local Config = package.loaded["config"]
    Config.MapNeedsLocator = false
    World.level, World.loc = "Facility_Office1", { X = 0, Y = 0, Z = 100 }
    press("KEY_M"); frames(2)
    press("KEY_DEL+MOD_CONTROL"); frame()
    press("KEY_P"); frame()                              -- 1: at you (X 0, Y 0, Z 100)
    press("KEY_RIGHT_ARROW"); frame(); press("KEY_P"); frame()   -- 2: panned (u 630), no height
    press("KEY_HOME"); press("KEY_M"); frame()
    rawset(currentPC, "PlayerCameraManager", MockObj("PlayerCameraManager", {
        GetCameraLocation = function() return { X = -1000, Y = 0, Z = 160 } end,
        GetCameraRotation = function() return { Pitch = 0, Yaw = World.camYaw or 0, Roll = 0 } end,
        GetFOVAngle = function() return 90 end,
    }))
    local function newest(pattern)
        for i = #created, 1, -1 do
            local t = lastText(created[i])
            if t and t:match(pattern) then return created[i], t end
        end
    end

    -- overlay: placed by the mod, hidden behind you
    Config.WaypointMarkerMode = "overlay"; frames(3)
    local o1, o2 = newest("^1  "), newest("^2  ")
    assert(o1 and lastText(o1) == "1  0 m" and visible(o1), "overlay marker 1: " .. tostring(o1 and lastText(o1)))
    assert(o2 and lastText(o2) == "2  6 m" and visible(o2), "overlay marker 2")
    local q1, q2 = slotCall(o1, "SetPosition"), slotCall(o2, "SetPosition")
    assert(math.abs(q1.X) < 1 and q2.X < -100, "markers projected: 1 ahead, 2 to the left")
    World.camYaw = 180; frames(2)
    assert(not visible(o1) and not visible(o2), "markers behind you hidden")
    World.camYaw = 0

    -- engine: a screen-space WidgetComponent on your character, pinned to the spot
    local comps = {}
    rawset(pawn, "AddComponentByClass", function(self, cls, manual, xf, deferred)
        record(self.__name, "AddComponentByClass", cls, manual, xf, deferred)
        local c = MockObj("WaypointComponent_" .. #comps + 1)
        comps[#comps + 1] = c
        return c
    end)
    Config.WaypointMarkerMode = "engine"; frames(3)
    assert(#comps == 2, "a marker per waypoint: " .. #comps)
    local function tagOf(c) return lastCall(c.__name, "SetWidget").args[1].WidgetTree.RootWidget end
    local a = lastCall(comps[1].__name, "SetAbsolute").args
    assert(a[1] == true and a[2] == true, "pinned to the world, not to you")
    assert(lastCall(comps[1].__name, "SetWidgetSpace").args[1] == 1, "screen space (drawn over walls)")
    local l1 = lastCall(comps[1].__name, "K2_SetWorldLocation").args[1]
    local l2 = lastCall(comps[2].__name, "K2_SetWorldLocation").args[1]
    assert(l1.X == 0 and l1.Y == 0 and l1.Z == 160, "marker 1 over its spot")
    assert(l2.X == 0 and l2.Y == -630 and l2.Z == 160, "marker 2 (no height) at yours")
    local t1, t2 = tagOf(comps[1]), tagOf(comps[2])
    assert(lastText(t1) == "1  0 m" and visible(t1) and visible(t2), "engine marker text")
    assert(not visible(o1) and not visible(o2), "overlay labels gone")
    World.loc = { X = 500, Y = 0, Z = 700 }; frames(2)
    assert(lastText(t1) == "1  8 m  down", "distance and floor hint: " .. lastText(t1))
    assert(lastText(t2) == "2  8 m", "no floor hint without a height: " .. lastText(t2))
    assert(lastCall(comps[2].__name, "K2_SetWorldLocation").args[1].Z == 760, "height follows you")
    press("KEY_M"); frame()
    assert(not visible(t1) and not visible(t2), "hidden under the map")
    press("KEY_DEL+MOD_CONTROL"); press("KEY_P"); press("KEY_M"); frames(2)
    assert(#comps == 2 and visible(t1) and not visible(t2), "removed waypoint's marker hidden, others reused")
    -- no locator: number only
    Config.MapNeedsLocator = true; World.selfEquip = {}; frames(16)
    assert(lastText(t1) == "1", "no locator: number only")
    Config.MapNeedsLocator = false
    Config.WaypointsIn3D = false; frames(2)
    assert(not visible(t1), "turned off")
    Config.WaypointsIn3D = true; frames(2)
    assert(visible(t1), "turned on again")
    press("KEY_M"); frame(); press("KEY_DEL+MOD_CONTROL"); press("KEY_M"); frame()
    World.loc = { X = 0, Y = 0, Z = 100 }
end

-- A still, open map makes no repeat widget calls (visibility, position, size)
do
    press("KEY_M"); frames(3)
    local n0 = #calls
    frames(5)
    local widgetCalls = 0
    for i = n0 + 1, #calls do
        local m = calls[i].m
        if m == "SetVisibility" or m == "SetPosition" or m == "SetSize" then widgetCalls = widgetCalls + 1 end
    end
    assert(widgetCalls == 0, "still map repeats widget calls: " .. widgetCalls)
    press("KEY_M"); frame()
end

-- Walking with the map open moves the content, not each widget on it
do
    press("KEY_M"); frames(3)
    local loc0 = World.loc
    local n0 = #calls
    for i = 1, 10 do
        World.loc = { X = loc0.X + 150 * i, Y = loc0.Y - 80 * i, Z = loc0.Z }
        frame()
    end
    local moved, inContent = 0, 0
    for i = n0 + 1, #calls do
        local c = calls[i]
        if c.m == "SetPosition" then
            local child = c.obj:match("^CanvasPanelSlot:(.*)$")
            if child and slotParent[child] and lastCall(slotParent[child], "SetRenderTranslation") then
                moved = moved + 1
            end
        end
    end
    assert(moved <= 20, "walking repositions map widgets: " .. moved)
    World.loc = loc0
    press("KEY_M"); frame()
end

-- Quests: the active ones listed in the top-left, a star at the waypoint
do
    local function shownText(t)
        for _, w in ipairs(created) do
            if w.__class == "TextBlock" and visible(w) and (lastText(w) or ""):find(t, 1, true) then return w end
        end
    end
    World.flags = { "s_main", "s_sub", "s_talk", "d_talk" }
    press("KEY_M"); frames(5)
    assert(shownText("Objectives"), "quest box shown soon after the map opens")
    assert(shownText("Find the exit"), "active quest listed")
    assert(shownText("\u{2022} Open the door"), "active sub-quest listed under it")
    assert(not shownText("Talk to the boss"), "finished quest not listed")
    local star
    for _, w in ipairs(created) do
        if w.__class == "Image" and visible(w) and tostring((lastCall(w.__name, "SetBrushFromTexture") or { args = { {} } }).args[1].__name):find("icon_star", 1, true) then star = w end
    end
    assert(star, "star at the quest waypoint")
    World.flags = { "s_main", "s_sub", "s_talk", "d_talk", "d_main", "d_sub" }
    frames(60)
    assert(not shownText("Objectives") and not shownText("Find the exit"), "all done: no quest box")
    assert(not visible(star), "all done: star hidden")
    local logged
    for _, l in ipairs(printed) do if l:find("active: q_main,q_sub", 1, true) then logged = true end end
    assert(logged, "active quests logged")
    press("KEY_M"); frame()
end

-- Game-thread work runs from the player controller tick, not ExecuteInGameThread
do
    assert(hooks[TICK], "player controller tick hooked")
    local logged
    for _, l in ipairs(printed) do if l:find("game thread: running on the player controller tick", 1, true) then logged = true end end
    assert(logged, "game thread hook logged")
    local src = io.open("mod/AbioticMap/Scripts/main.lua"):read("a")
    local _, n = src:gsub("ExecuteInGameThread%(", "")
    assert(n == 1, "ExecuteInGameThread only registers the tick hook, used " .. n .. " times")
end

-- Sky light watch: logs the game's environment FX updates
do
    local name = "/Game/Blueprints/Meta/Abiotic_PlayerController.Abiotic_PlayerController_C:UpdateToNewEnvironmentFX"
    assert(hooks[name] and not postHooks[name], "sky watch hooked, pre-hook only")
    local light = { IsVisible = function() return true end, Intensity = 0.2 }
    local pc = { HasDynamicSkyboxActive = false, Global_SkyLight = { LightComponent = light } }
    hooks[name]({ get = function() return pc end })
    local logged
    for _, l in ipairs(printed) do
        if l:find("env fx #1 at dynSky=false visible=true cube=none int=0.200", 1, true) then logged = true end
    end
    assert(logged, "sky watch logs the change")
end

-- Lighting scenario levels: the flag is cleared on streamed levels (loaded or being
-- shown), never on the persistent level; a few streaming levels per run, logged once.
do
    assert(package.loaded["config"].FixLightingScenarioLevels == true, "level fix on by default")
    local function Level(name, flag)
        return MockObj("Level /Game/Maps/" .. name .. "." .. name .. ":PersistentLevel", { bIsLightingScenario = flag })
    end
    local persistent = Level("Facility", true)
    local labs, pending = Level("Facility_Labs", true), Level("Facility_Containment", true)
    local streaming, visited = {}, 0
    for i = 1, 30 do
        streaming[i] = MockObj("LevelStreamingDynamic " .. i, { LoadedLevel = i == 25 and labs or (i % 3 == 0 and Level("Facility_Part" .. i, false) or Invalid) })
    end
    local world = MockObj("World /Game/Maps/Facility.Facility", {
        PersistentLevel = persistent, CurrentLevelPendingVisibility = pending,
        StreamingLevels = {
            GetArrayNum = function() return #streaming end,
            ForEach = function(_, fn)
                for i, s in ipairs(streaming) do
                    visited = visited + 1
                    if fn(i, { get = function() return s end }) then break end
                end
            end,
        },
    })
    rawset(currentPC, "GetWorld", function() return world end)
    frame()
    assert(pending.bIsLightingScenario == false, "level being shown cleared")
    assert(labs.bIsLightingScenario == true, "only a few streaming levels per run")
    assert(visited <= 9, "stops after its share: " .. visited)
    frames(4)
    assert(labs.bIsLightingScenario == false, "loaded streaming level cleared")
    assert(persistent.bIsLightingScenario == true, "persistent level keeps its flag")
    labs.bIsLightingScenario = true   -- reloaded
    frames(4)
    assert(labs.bIsLightingScenario == false, "cleared again")
    local n = 0
    for _, l in ipairs(printed) do
        if l:find("level fix: cleared the lighting scenario flag of Facility_Labs", 1, true) then n = n + 1 end
    end
    assert(n == 1, "logged once per level: " .. n)
    rawset(currentPC, "GetWorld", nil)
end

-- Map closed in a new world: the facility map is built ahead, hidden, so opening it is instant
do
    if visible(hostWidget) then press("KEY_M"); frame() end
    World.level = "Facility_Office1"
    local old = hostWidget
    rawset(currentPC, "__dead", true); rawset(old, "__dead", true)
    local oldPC = currentPC
    rawset(oldPC, "__freed", true); rawset(old, "__freed", true)
    currentPC = MockObj("Abiotic_PlayerController_C /Game/Maps/Facility.Facility:PersistentLevel.PC_3", {
        IsLocalController = function() return true end,
        GetControlRotation = function() return { Pitch = 0, Yaw = 0, Roll = 0 } end,
        Pawn = pawn,
    })
    local realClock = os.clock
    frames(2)                                           -- the new world is noticed
    os.clock = function() return realClock() + 10 end   -- 10 s later, without a stall
    frames(60)
    os.clock = function() return realClock() + 80 end   -- a minute on: the timing line with the census
    frames(2)
    os.clock = realClock
    local census
    for _, l in ipairs(printed) do if l:find("tables (", 1, true) and l:find("registry %d+ %(newest: ") then census = l end end
    assert(census, "timing line carries the table census and registry sample")
    assert(hostWidget ~= old, "overlay made ahead while closed")
    assert(not freedTouch, "touched an object of the old world: " .. tostring(freedTouch))
    rawset(oldPC, "__freed", nil); rawset(old, "__freed", nil)
    local ahead = false
    for _, l in ipairs(printed) do if l:find("overlay created (ahead, hidden)", 1, true) then ahead = true end end
    assert(ahead, "logged as made ahead")
    assert(not visible(hostWidget), "made ahead but not shown")
    mapBase = hostStart[hostWidget]
    R = roles()
    local before = #created
    press("KEY_M"); frame()
    assert(visible(hostWidget) and lastText(R.title) == "Facility map" and visible(R.clip), "opens drawn at once")
    assert(lastText(R.unknown) ~= "Drawing the map...", "no drawing message")
    assert(#created - before < 20, "no rebuild on open: " .. (#created - before))
end

-- Objects are looked up rarely: StaticFindObject walks every object in UE4SS
do
    local worst, wp = 0, nil
    for p, c in pairs(findCalls) do if c > worst then worst, wp = c, p end end
    local total = 0
    for _, c in pairs(findCalls) do total = total + c end
    assert(worst <= 4 and total <= 40, string.format("StaticFindObject: %d calls, %d of %s", total, worst, tostring(wp)))
end

-- The 'Out' tables UE4SS 3.0.1 keeps in the registry were dropped again
assert(#debug.getregistry() < 10, "registry grew: " .. #debug.getregistry() .. " entries")

-- No refresh errors were logged
for _, s in ipairs(printed) do
    -- (the timing line's registry sample lists table keys, _G's "error" among them here)
    assert(not s:find("error") or s:find("] timing ", 1, true), "logged error: " .. s)
end

os.execute(string.format("rm -rf %q", tmp))
realPrint("test_main_mock: OK")
