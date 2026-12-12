-- Exercises Scripts/main.lua against a minimal mock of the UE4SS Lua API.
-- It cannot prove the game accepts the calls, but it catches Lua runtime errors
-- and checks the overlay / fog / calibration logic end to end.
-- Run: lua5.4 tests/test_main_mock.lua   (from the repo root)

local tmp = os.tmpname(); os.remove(tmp)
assert(os.execute(string.format("mkdir -p %q && cp -r mod/AbioticMap %q/", tmp, tmp)))
local scripts = tmp .. "/AbioticMap/Scripts"
-- Shipped calibration for two sectors (Dam is calibrated by the test itself):
-- Office 1 at world scale 0.1 px/unit, unrotated; Office 2 rotated by -90 degrees.
do
    local f = assert(io.open(scripts .. "/calibration_defaults.lua", "w"))
    f:write([[return {
  Map_Office1 = { {x=0,y=0,u=0,v=0}, {x=10240,y=0,u=1024,v=0} },
  Map_Office2 = { {x=20000,y=0,u=0,v=0}, {x=20000,y=10240,u=1024,v=0} },
}]])
    f:close()
end
-- A small facility map: Office 1 and 2 stacked (found / not found), the Lab
-- elsewhere and far below (no paper map), and two parts of the persistent
-- level: one touching Office 1, one on its own.
do
    local f = assert(io.open(scripts .. "/worldmap.lua", "w"))
    f:write([[return {
  uu = 10,
  layers = {
    { level = "Facility_Office1", row = "Map_Office1", file = "Facility_Office1.png", u0 = -1000, v0 = -1000, w = 200, h = 200, zmin = 0, zmax = 400 },
    { level = "Facility_Office2", row = "Map_Office2", file = "Facility_Office2.png", u0 = -1000, v0 = -1000, w = 200, h = 200, zmin = 600, zmax = 1000 },
    { level = "Facility_Lab", row = nil, file = "Facility_Lab.png", u0 = 3000, v0 = -1000, w = 200, h = 200, zmin = -2000, zmax = -1500 },
    { level = "Facility#1", row = nil, file = "Facility_part01.png", u0 = -1000, v0 = 1000, w = 200, h = 100, zmin = 0, zmax = 400, part = true, near = { "Facility_Office1" } },
    { level = "Facility#2", row = nil, file = "Facility_part02.png", u0 = 3000, v0 = 1000, w = 200, h = 100, zmin = 0, zmax = 400, part = true, near = {  } },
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
package.path = scripts .. "/?.lua;" .. package.path

------------------------------------------------------------------------------
-- Mock objects
------------------------------------------------------------------------------
local nextAddr = 1000
local calls = {}      -- log of method calls: {obj=name, m=method, args}
local function record(name, m, ...) calls[#calls + 1] = { obj = name, m = m, args = { ... } } end

local Obj = {}
local function MockObj(name, fields)
    nextAddr = nextAddr + 1
    local o = fields or {}
    o.__name, o.__addr = name, nextAddr
    return setmetatable(o, Obj)
end
Obj.__index = function(self, k)
    if k == "IsValid" then return function(o) return not rawget(o, "__dead") end end
    if k == "GetFullName" then return function(s) return s.__name end end
    if k == "GetAddress" then return function(s) return s.__addr end end
    -- any other method: record and return a generic mock (e.g. canvas slot)
    return function(s, ...)
        record(rawget(s, "__name"), k, ...)
        if k == "AddChildToCanvas" then return MockObj("CanvasPanelSlot:" .. rawget(..., "__name")) end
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

-- Inventory component whose CurrentInventory holds the given item rows (nil = empty slot)
local function Inventory(name, items)
    return MockObj(name, { CurrentInventory = { ForEach = function(_, fn)
        for i = 1, #items + 1 do   -- plus one empty slot
            local r = items[i]
            fn(i, { get = function() return { ItemDataTable = { RowName = FNameMock(r or "None") } } end })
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
        fn(i, { get = function() return { ItemDataTable = { RowName = FNameMock(r) } } end })
    end
end } })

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
local currentPC   -- set when the test simulates a new world
local WBL = MockObj("Default__WidgetBlueprintLibrary", {
    Create = function(_, owner, cls, owningPlayer)
        local want = currentPC or pc
        assert(owner == want and owningPlayer == want, "Create owner")
        hostCount = (hostCount or 0) + 1
        hostWidget = MockObj("W_TraderItem_Entry_Blank_C_" .. hostCount .. "#", { WidgetTree = MockObj("WidgetTree") })
        return hostWidget
    end,
})

local textures = {}
local function Asset(path) textures[path] = textures[path] or MockObj("Texture2D " .. path); return textures[path] end

local known = {
    ["/Script/UMG.Default__WidgetBlueprintLibrary"] = WBL,
    ["/Script/UMG.Default__WidgetLayoutLibrary"] = MockObj("Default__WidgetLayoutLibrary", {
        GetViewportSize = function() return { X = World.viewport.X, Y = World.viewport.Y } end,
        GetViewportScale = function() return World.viewport.scale end,
    }),
    ["/Script/Engine.Default__KismetSystemLibrary"] = MockObj("Default__KismetSystemLibrary"),
    ["/Script/Engine.Default__KismetRenderingLibrary"] = MockObj("Default__KismetRenderingLibrary", {
        ImportFileAsTexture2D = function(_, owner, path)
            assert(owner, "import needs a world context")
            return MockObj("Texture2D " .. path .. "#")
        end,
    }),
    ["/Script/UMG.CanvasPanel"] = MockObj("Class /Script/UMG.CanvasPanel", { __cls = "CanvasPanel" }),
    ["/Script/UMG.Image"] = MockObj("Class /Script/UMG.Image", { __cls = "Image" }),
    ["/Script/UMG.TextBlock"] = MockObj("Class /Script/UMG.TextBlock", { __cls = "TextBlock" }),
    ["/Script/UMG.WidgetComponent"] = MockObj("Class /Script/UMG.WidgetComponent"),
    ["/Game/Blueprints/Characters/Abiotic_CharacterProgressionComponent.Abiotic_CharacterProgressionComponent_C"] = MockObj("Class Prog"),
}
local loadable = {}   -- assets that only exist after LoadAsset

------------------------------------------------------------------------------
-- UE4SS globals
------------------------------------------------------------------------------
StaticFindObject = function(path)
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
FindAllOf = function(cls)
    if cls == "PlayerController" then return { currentPC or pc } end
    if cls == "Deployed_Furniture_Bed_ParentBP_C" then return World.beds end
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
local hooks = {}
RegisterHook = function(name, fn)
    assert(not hooks[name], "hooked twice: " .. name)
    hooks[name] = fn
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
local function flush()
    local guard = 0
    while #gameQueue > 0 do
        local q = gameQueue; gameQueue = {}
        for _, fn in ipairs(q) do fn() end
        guard = guard + 1
        assert(guard < 100, "game thread queue does not settle")
    end
end
local function frame()
    for _, l in ipairs(loops) do l() end
    flush()
end
local function press(id) assert(binds[id], "no bind " .. id)(); flush() end
local function frames(n) for _ = 1, n do frame() end end

local function lastCall(objPrefix, method)
    for i = #calls, 1, -1 do
        local c = calls[i]
        if c.m == method and c.obj:find(objPrefix, 1, true) == 1 then return c end
    end
end
local function slotCall(w, method)
    local c = lastCall("CanvasPanelSlot:" .. w.__name, method)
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
-- The paper-map flow first; the facility map is tested at the end.
package.loaded["config"].WorldMap = false
assert(binds["KEY_M"], "toggle bound")
assert(binds["KEY_F9+MOD_CONTROL"], "debug bound")

-- Open the map in the Dam (map found, not calibrated)
press("KEY_M")
frames(2)
assert(hostWidget, "host widget created")
assert(hostWidget.WidgetTree.RootWidget and hostWidget.WidgetTree.RootWidget.__class == "CanvasPanel", "root replaced by canvas")
assert(lastCall(hostWidget.__name, "AddToViewport"), "added to viewport")

-- roles by creation order in BuildOverlay
local root, bg, panel, screen, rule, map, unknown = table.unpack(created, 1, 7)
local marker = created[7 + 8 + 2 + 1]
local title, status = created[7 + 8 + 2 + 2], created[7 + 8 + 2 + 3]
local PER_BUILD = 20 + 8 * 2 + 10 * 3 + 9 * 6   -- per overlay build: base, 8 players x2, 10 sectors x3, 9 markers x6 parts
local function playerWidgets(i) return created[20 + 2 * i - 1], created[20 + 2 * i] end
assert(map.__class == "Image" and unknown.__class == "TextBlock" and title.__class == "TextBlock", "widget roles")
local brush = lastCall(map.__name, "SetBrushFromTexture")
assert(brush and brush.args[1].__name:find("Map_Dam.Map_Dam", 1, true), "Dam texture applied")
assert(visible(map) and not visible(unknown), "map visible")
assert(lastText(title):find("Hydroplant"), "title: " .. tostring(lastText(title)))
assert(lastText(status):find("not calibrated"), "status: " .. tostring(lastText(status)))
assert(not visible(marker), "no marker before calibration")

-- Calibrate with two points
press("KEY_F8")
frame()
World.loc = { X = 1000, Y = 2000, Z = 0 }
press("KEY_LEFT_ARROW+MOD_CONTROL")   -- cursor 512-40 = 472
press("KEY_RETURN")
World.loc = { X = -4000, Y = 7000, Z = 0 }
for _ = 1, 5 do press("KEY_RIGHT_ARROW+MOD_CONTROL") end -- 472 + 200 = 672
press("KEY_DOWN_ARROW+MOD_CONTROL")   -- v 296
press("KEY_RETURN")
frames(1)
assert(lastText(status):find("2 points"), "status after 2 points: " .. tostring(lastText(status)))
local saved = assert(loadfile(tmp .. "/AbioticMap/calibration_user.lua"))()
assert(#saved.Map_Dam == 2, "two points saved")
assert(saved.Map_Dam[1].u == 472 and saved.Map_Dam[2].u == 672 and saved.Map_Dam[2].v == 296, "saved u/v")

-- Leave calibration; marker should sit exactly on the second recorded point
press("KEY_F8")
World.yaw = 90
frames(1)
assert(visible(marker), "marker visible after calibration")
local pos = slotCall(marker, "SetPosition")
local msz, mpos = slotCall(map, "SetSize"), slotCall(map, "SetPosition")
local W, H = msz.X, msz.Y
local ex, ey = -W / 2 + 672 / 1024 * W, mpos.Y - H / 2 + 296 / 512 * H
assert(math.abs(pos.X - ex) < 1e-6 and math.abs(pos.Y - ey) < 1e-6,
    string.format("marker pos %.2f,%.2f expected %.2f,%.2f", pos.X, pos.Y, ex, ey))
assert(lastCall(marker.__name, "SetRenderTransformAngle"), "marker rotated")

-- Other players (Dam is calibrated now). Alice stands on the second calibration point
-- with a Friend Finder equipped; Bob is next to her without a pager; Carol has a pager
-- but is in another sector.
local Config = package.loaded["config"]
assert(Config and Config.RequirePager == "both", "pager rule defaults to both")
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
assert(shownNames() == "Alice", "both: only Alice (has pager, same sector), got " .. shownNames())
local am = playerWidgets(1)
local ap = slotCall(am, "SetPosition")
assert(math.abs(ap.X - ex) < 1e-6 and math.abs(ap.Y - ey) < 1e-6, "Alice drawn at her calibrated position")
assert(lastText(status):find("1 other player"), "status counts players: " .. tostring(lastText(status)))
Config.RequirePager = "self"
frames(15)
assert(shownNames() == "Alice,Bob", "self: Alice and Bob, got " .. shownNames())
World.selfEquip = {}
Config.RequirePager = "off"
frames(15)
assert(shownNames() == "Alice,Bob", "off: everyone in the sector, got " .. shownNames())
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

-- Fog of war: Office 1 found, Office 2 not
World.level = "Facility_Office2"
frames(15)
assert(lastText(title):find("Level 2"), "title office2")
assert(not visible(map) and visible(unknown), "office2 hidden")
assert(lastText(unknown):find("not found the map"), "fog text")
assert(not visible(marker), "no marker in fog")

-- Browsing only cycles found maps
press("KEY_PAGE_DOWN"); frame()
local t1 = lastText(title)
press("KEY_PAGE_DOWN"); frame()
local t2 = lastText(title)
assert(t1 ~= t2 and (t1:find("Office Sector %- Level 1") or t2:find("Office Sector %- Level 1")), "browse: " .. t1 .. " / " .. t2)
press("KEY_HOME"); frame()
assert(lastText(title):find("Level 2"), "follow returns to current sector")

-- Persistent-level floor keeps last sector; unmapped sub-level clears it
World.level = "Facility"
frames(15)
assert(lastText(title):find("Level 2"), "persistent level keeps sector")
World.level = "Facility_DarkFusion"
frames(15)
assert(lastText(title) == "Unknown area", "unmapped level")

-- New world (e.g. back to menu and load a save): old PC and widget die, a new PC appears.
World.level = "Facility_Office1"
local oldHost = hostWidget
rawset(pc, "__dead", true); rawset(oldHost, "__dead", true)
currentPC = MockObj("Abiotic_PlayerController_C /Game/Maps/Facility.Facility:PersistentLevel.PC_2", {
    IsLocalController = function() return true end,
    GetControlRotation = function() return { Pitch = 0, Yaw = 0, Roll = 0 } end,
    Pawn = pawn,
})
frames(2)
assert(hostWidget ~= oldHost, "overlay rebuilt for the new world")
assert(lastCall(hostWidget.__name, "AddToViewport"), "new overlay added to viewport")
title = created[#created - PER_BUILD + 19]
assert(lastText(title):find("Office Sector %- Level 1"), "sector re-detected after world change: " .. tostring(lastText(title)))

-- Diagnostics: the lower-case "map_office1" counts as Map_Office1
press("KEY_F9+MOD_CONTROL")
local diagFound = false
for _, l in ipairs(printed) do
    if l:find("Map_Office1%s+found=true") then diagFound = true end
end
assert(diagFound, "case-insensitive match reported in diagnostics")

-- Overview: all calibrated sectors at their world positions
do
    local base = #created - PER_BUILD
    local function sec(i) return created[base + 36 + 3 * i - 2], created[base + 36 + 3 * i - 1], created[base + 36 + 3 * i] end
    local omap, otitle, ostatus, omarker = created[base + 6], created[base + 19], created[base + 20], created[base + 18]
    local function oPlayers()
        local names = {}
        for i = 1, 8 do
            local m, l = created[base + 20 + 2 * i - 1], created[base + 20 + 2 * i]
            if visible(m) then names[#names + 1] = lastText(l) end
        end
        table.sort(names)
        return table.concat(names, ",")
    end
    local function angle(w) local c = lastCall(w.__name, "SetRenderTransformAngle"); return c and c.args[1] or 0 end
    local function checkInside(tag)
        local ml, mt, mr, mb = rect(omap)
        for _, i in ipairs({ 1, 2, 8 }) do
            local _, fill = sec(i)
            local p, sz = slotCall(fill, "SetPosition"), slotCall(fill, "SetSize")
            local a = math.rad(angle(fill))
            local ex2 = (math.abs(sz.X * math.cos(a)) + math.abs(sz.Y * math.sin(a))) / 2
            local ey2 = (math.abs(sz.X * math.sin(a)) + math.abs(sz.Y * math.cos(a))) / 2
            assert(p.X - ex2 >= ml - 1e-6 and p.X + ex2 <= mr + 1e-6 and p.Y - ey2 >= mt - 1e-6 and p.Y + ey2 <= mb + 1e-6,
                tag .. ": sector " .. i .. " outside the overview area")
        end
    end
    World.viewport = { X = 1920, Y = 1080, scale = 1 }
    frames(15)
    press("KEY_O"); frame()
    assert(lastText(otitle) == "Facility overview", "overview title: " .. tostring(lastText(otitle)))
    assert(not visible(omap), "single map hidden in overview")
    local f1, f1fill, f1label = sec(1)            -- Office 1: found, calibrated
    local f2, f2fill, f2label = sec(2)            -- Office 2: calibrated, not found
    local _, f3fill = sec(3)                      -- Office 3: not calibrated
    local _, damFill = sec(8)                     -- Dam: found, calibrated by the test
    assert(visible(f1fill) and lastCall(f1fill.__name, "SetBrushFromTexture").args[1].__name:find("T_Office1_Map", 1, true), "office1 textured")
    assert(visible(f2fill) and not lastCall(f2fill.__name, "SetBrushFromTexture"), "office2 locked: no texture")
    assert(visible(f2label) and lastText(f2label):find("Level 2"), "locked sector labelled")
    assert(not visible(f3fill), "uncalibrated sector omitted")
    assert(visible(damFill), "dam shown")
    assert(math.abs(angle(f1fill)) < 1e-6 and math.abs(angle(f2fill) - 90) < 1e-6, "office2 turned 90 deg clockwise: its u axis is world +Y = screen down")
    assert(lastText(ostatus):find("7 not calibrated"), "footer counts uncalibrated: " .. tostring(lastText(ostatus)))
    checkInside("1080p")
    -- The player stands on Dam calibration point 2 (u=672, v=296): the marker must sit on
    -- that pixel of the (rotated, scaled) Dam image.
    local p, sz, a = slotCall(damFill, "SetPosition"), slotCall(damFill, "SetSize"), math.rad(angle(damFill))
    local lx, ly = (672 / 1024 - 0.5) * sz.X, (296 / 512 - 0.5) * sz.Y
    local exX, exY = p.X + lx * math.cos(a) - ly * math.sin(a), p.Y + lx * math.sin(a) + ly * math.cos(a)
    local mp = slotCall(omarker, "SetPosition")
    assert(visible(omarker) and math.abs(mp.X - exX) < 1e-6 and math.abs(mp.Y - exY) < 1e-6,
        string.format("overview marker %.2f,%.2f expected %.2f,%.2f", mp.X, mp.Y, exX, exY))
    -- Office 1 texture pixel (0,0) is world (0,0): check the Office 1 image corner too
    local p1, s1 = slotCall(f1fill, "SetPosition"), slotCall(f1fill, "SetSize")
    assert(math.abs(s1.X / s1.Y - 2) < 1e-6, "office1 keeps 2:1")
    -- Other players under the pager rule, in any sector (Alice in the Dam, Carol in Office 2)
    assert(oPlayers() == "Alice,Carol", "overview players: " .. oPlayers())
    -- Portrait screen: still fits
    World.viewport = { X = 1080, Y = 1920, scale = 1 }
    frames(15)
    checkInside("portrait")
    -- Back to the sector view
    press("KEY_O"); frame()
    assert(not visible(f1fill) and not visible(damFill), "sectors hidden in sector view")
    assert(visible(omap) and lastText(otitle):find("Office Sector %- Level 1"), "sector view restored: " .. tostring(lastText(otitle)))
    World.viewport = { X = 1920, Y = 1080, scale = 1 }
    frames(15)
end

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
local function role(i) return created[#created - PER_BUILD + i] end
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
    local cpanel, cmap, ctitle, cstatus, cunknown = role(3), role(6), role(19), role(20), role(7)
    for _, w in ipairs({ cpanel, cmap, ctitle, cstatus, cunknown, role(4) }) do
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
    assert(f.FontObject == fontAsset and f.Size >= 9, tag .. ": status font")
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
    assert(lines == 2, tag .. ": two status lines")
    assert(lines * em * 1.25 <= ssz.Y, string.format("%s: %d lines of %.0f pt do not fit %.0f high", tag, lines, f.Size, ssz.Y))
    local tf = lastCall(ctitle.__name, "SetFont").args[1]
    local _, _, _, _, tsz = rect(ctitle)
    assert(tf.Size * 4 / 3 * 1.25 <= tsz.Y, tag .. ": title fits its header")
end
-- The longest footer (calibration) still fits on the narrowest (portrait) screen
do
    World.viewport = { X = 1080, Y = 1920, scale = 1 }
    frames(15)
    press("KEY_F8"); frame()
    local st = role(20)
    local text = lastText(st)
    assert(text:find("Calibration"), "calibration footer: " .. tostring(text))
    local f = lastCall(st.__name, "SetFont").args[1]
    local _, _, _, _, ssz = rect(st)
    for line in (text .. "\n"):gmatch("(.-)\n") do
        assert(utf8.len(line) * f.Size * 4 / 3 * 0.55 <= ssz.X, "calibration line too wide: " .. line)
    end
    press("KEY_F8"); frame()
end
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
    if visible(marker) then press("KEY_M"); frame() end
    frames(15)
    Config.WorldMap = true
    local before = #created
    press("KEY_M"); frames(2)
    local ci
    for i = before + 1, #created do
        if lastCall(created[i].__name, "SetClipping") then ci = i; break end
    end
    assert(ci, "facility map clip canvas built")
    local clip = created[ci]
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
    assert(not visible(imgs[2]), "office2 stacked over the current level: hidden")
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
    assert(lastCall(station.__name, "SetRenderTransformAngle").args[1] == 45, "station diamond")
    local vehBtn, vehTxt = created[ci + 11], created[ci + 12]
    local wxBtn, wxTxt = created[ci + 13], created[ci + 14]
    local cartBtn, cartTxt = created[ci + 15], created[ci + 16]
    assert(visible(vehBtn) and visible(vehTxt), "vehicle recall in the found office1 shown")
    assert(lastText(vehTxt) == "Vehicle recall", "vehicle label: " .. tostring(lastText(vehTxt)))
    assert(not visible(wxBtn) and not visible(wxTxt), "weather button in the unvisited lab hidden")
    assert(lastText(wxTxt) == "Ends Radiation leak", "weather label: " .. tostring(lastText(wxTxt)))
    assert(not visible(cartBtn), "cart recall in the unvisited part hidden")
    local kpBtn, kpTxt, gkTxt = created[ci + 17], created[ci + 18], created[ci + 20]
    assert(visible(kpBtn) and visible(kpTxt), "keypad in the found office1 shown")
    assert(lastText(kpTxt) == "Class 3 (Hacker T3)", "keypad label: " .. tostring(lastText(kpTxt)))
    assert(lastText(gkTxt) == "Class 6 (Gatekey)", "class 6 label: " .. tostring(lastText(gkTxt)))
    package.loaded["config"].WorldMapKeypads = false; frame()
    assert(not visible(kpBtn) and not visible(kpTxt) and visible(vehBtn), "WorldMapKeypads = false hides only keypads")
    package.loaded["config"].WorldMapKeypads = true; frame()

    -- The footer key hints fit the narrowest (portrait) screen
    World.viewport = { X = 1080, Y = 1920, scale = 1 }
    frames(15)
    local st
    for i = #created, 1, -1 do
        local t = lastText(created[i])
        if t and t:find("waypoint") then st = created[i]; break end
    end
    assert(st, "facility footer with key hints")
    local f = lastCall(st.__name, "SetFont").args[1]
    local _, _, _, _, ssz = rect(st)
    for line in (lastText(st) .. "\n"):gmatch("(.-)\n") do
        assert(utf8.len(line) * f.Size * 4 / 3 * 0.55 <= ssz.X, "facility footer line too wide: " .. line)
    end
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
    local Cb = package.loaded["config"]
    Cb.WorldMapButtonLabelSpan = 5000; frame()   -- view wider than this: recall names hidden
    assert(visible(vehBtn) and not visible(vehTxt), "recall label hidden when zoomed out")
    press("KEY_PAGE_UP"); frame()
    assert(visible(vehTxt), "recall label back when zoomed in")
    press("KEY_PAGE_DOWN"); Cb.WorldMapButtonLabelSpan = nil; frame()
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

    -- Walking into the Lab reveals it and remembers the visit
    World.level, World.loc = "Facility_Lab", { X = -1000, Y = -4000, Z = -1800 }
    frames(15)
    assert(visible(imgs[3]), "lab revealed after visiting")
    assert(visible(imgs[1]), "office1 still shown (faint)")
    local c = lastCall(imgs[1].__name, "SetColorAndOpacity")
    assert(c and math.abs(c.args[1].A - 0.4) < 1e-6, "other level faint")
    local f = assert(io.open(tmp .. "/AbioticMap/visited.lua"))
    local txt = f:read("a"); f:close()
    assert(txt:find("Facility_Lab", 1, true), "visit saved")
    assert(visible(seg2), "lab track shown after the visit")
    assert(visible(station), "lab station shown after the visit: mapH " .. slotCall(clip, "SetSize").Y)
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
    assert(visible(imgs[5]), "persistent part revealed after standing in it")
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

    -- O switches to the paper sector map and back
    press("KEY_O"); frame()
    assert(not visible(clip), "sector map hides the facility map")
    assert(lastText(ctitle) ~= "Facility map", "sector title")
    press("KEY_O"); frame()
    assert(visible(clip) and lastText(ctitle) == "Facility map", "back to the facility map")
    press("KEY_M"); frame()
    -- with the map closed the wheel is the game's again
    local hk = hooks["/Game/Blueprints/Characters/Abiotic_PlayerCharacter.Abiotic_PlayerCharacter_C:InpActEvt_NextHotbarItem_K2Node_InputActionEvent_7"]
    hk(pawn); pawn.CurrentHotbarSlotSelected.Index_5_6BDC7B3944A5DE0B319F9FA20720872F = 3; flush(); frames(3)
    assert(pawn.CurrentHotbarSlotSelected.Index_5_6BDC7B3944A5DE0B319F9FA20720872F == 3, "closed map: hotbar scrolls")
end

-- No refresh errors were logged
for _, s in ipairs(printed) do
    assert(not s:find("error"), "logged error: " .. s)
end

os.execute(string.format("rm -rf %q", tmp))
realPrint("test_main_mock: OK")
