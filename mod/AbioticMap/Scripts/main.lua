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
local UserPoints = LoadTableFile(UserCalibPath)
local Transforms = {}

local function RebuildTransform(row)
    local pts = UserPoints[row]
    if not pts or #pts < 2 then pts = DefaultPoints[row] end
    Transforms[row] = pts and Calib.Solve(pts) or nil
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
-- Overlay widget
------------------------------------------------------------------------------
local VIS_COLLAPSED, VIS_HIT_TEST_INVISIBLE = 1, 3

local function NewWidget(classPath, outer)
    local cls = Find(classPath)
    if not cls then error("class not found: " .. classPath) end
    local w = StaticConstructObject(cls, outer)
    if not Valid(w) then error("StaticConstructObject failed for " .. classPath) end
    return w
end

local function Place(canvas, child, z, ax, ay, alx, aly)
    local slot = canvas:AddChildToCanvas(child)
    slot:SetZOrder(z or 0)
    slot:SetAnchors({ Minimum = { X = ax, Y = ay }, Maximum = { X = ax, Y = ay } })
    slot:SetAlignment({ X = alx or 0.5, Y = aly or 0.5 })
    return slot
end

local function SetText(tb, s)
    pcall(function() tb:SetText(FText(s)) end)
end

local function Show(w, on)
    if Valid(w) then w:SetVisibility(on and VIS_HIT_TEST_INVISIBLE or VIS_COLLAPSED) end
end

local function MapSize()
    local w = Config.MapWidth
    return w, w * Config.TextureSize.Y / Config.TextureSize.X
end

local function TexToSlot(u, v)
    local W, H = MapSize()
    return -W / 2 + u / Config.TextureSize.X * W, -H / 2 + v / Config.TextureSize.Y * H
end

local MAX_DOTS = 8

local function BuildOverlay()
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

    local W, H = MapSize()
    local ui = {}
    ui.root = NewWidget("/Script/UMG.CanvasPanel", tree)
    tree.RootWidget = ui.root

    ui.bg = NewWidget("/Script/UMG.Image", tree)
    ui.bg:SetColorAndOpacity({ R = 0, G = 0, B = 0, A = Config.BackgroundOpacity })
    local s = ui.root:AddChildToCanvas(ui.bg)
    s:SetAnchors({ Minimum = { X = 0, Y = 0 }, Maximum = { X = 1, Y = 1 } })
    s:SetOffsets({ Left = 0, Top = 0, Right = 0, Bottom = 0 })

    -- Frame shown behind the map (and alone when the map is still unknown).
    ui.frame = NewWidget("/Script/UMG.Image", tree)
    ui.frame:SetColorAndOpacity({ R = 0.05, G = 0.05, B = 0.06, A = 0.92 })
    s = Place(ui.root, ui.frame, 1, 0.5, 0.5)
    s:SetSize({ X = W + 12, Y = H + 12 })
    s:SetPosition({ X = 0, Y = 0 })

    ui.map = NewWidget("/Script/UMG.Image", tree)
    s = Place(ui.root, ui.map, 2, 0.5, 0.5)
    s:SetSize({ X = W, Y = H })
    s:SetPosition({ X = 0, Y = 0 })

    ui.unknown = NewWidget("/Script/UMG.TextBlock", tree)
    s = Place(ui.root, ui.unknown, 3, 0.5, 0.5)
    s:SetAutoSize(true)
    s:SetPosition({ X = 0, Y = 0 })
    pcall(function() ui.unknown:SetJustification(1) end)

    ui.dots = {}
    for i = 1, MAX_DOTS do
        local d = NewWidget("/Script/UMG.Image", tree)
        d:SetColorAndOpacity({ R = 0.1, G = 0.9, B = 1.0, A = 1 })
        ui.dots[i] = { w = d, slot = Place(ui.root, d, 4, 0.5, 0.5) }
        ui.dots[i].slot:SetSize({ X = 10, Y = 10 })
    end

    ui.cursorH = NewWidget("/Script/UMG.Image", tree)
    ui.cursorV = NewWidget("/Script/UMG.Image", tree)
    for _, c in ipairs({ ui.cursorH, ui.cursorV }) do c:SetColorAndOpacity({ R = 1, G = 0.9, B = 0, A = 1 }) end
    ui.cursorHSlot = Place(ui.root, ui.cursorH, 5, 0.5, 0.5)
    ui.cursorHSlot:SetSize({ X = 28, Y = 3 })
    ui.cursorVSlot = Place(ui.root, ui.cursorV, 5, 0.5, 0.5)
    ui.cursorVSlot:SetSize({ X = 3, Y = 28 })

    ui.marker = NewWidget("/Script/UMG.Image", tree)
    local arrow = FindOrLoad(Config.MarkerTexture)
    if arrow then ui.marker:SetBrushFromTexture(arrow, false) end
    ui.marker:SetColorAndOpacity(Config.MarkerColor)
    ui.markerSlot = Place(ui.root, ui.marker, 6, 0.5, 0.5)
    ui.markerSlot:SetSize({ X = Config.MarkerSize, Y = Config.MarkerSize })

    ui.title = NewWidget("/Script/UMG.TextBlock", tree)
    s = Place(ui.root, ui.title, 7, 0.5, 0.5, 0.5, 1.0)
    s:SetAutoSize(true)
    s:SetPosition({ X = 0, Y = -H / 2 - 14 })

    ui.status = NewWidget("/Script/UMG.TextBlock", tree)
    s = Place(ui.root, ui.status, 7, 0.5, 0.5, 0.5, 0.0)
    s:SetAutoSize(true)
    s:SetPosition({ X = 0, Y = H / 2 + 14 })
    pcall(function() ui.status:SetJustification(1) end)

    widget:SetVisibility(VIS_HIT_TEST_INVISIBLE)
    widget:AddToViewport(60)
    return widget, ui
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
    Log("overlay created")
    return true
end

local TexCache = {}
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

local function ResetWorldState()
    if Valid(State.widget) then pcall(function() State.widget:RemoveFromParent() end) end
    State.widget, State.ui = nil, nil
    State.shownRow, State.shownOwned, State.detectedRow, State.level = nil, nil, nil, nil
    State.owned, State.ownedKnown = {}, false
    State.calibrating = false
    State.tick = 0
    TexCache = {}
end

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
    end
    local ui = State.ui
    local pawn = GetPawn()
    if not pawn then
        ShowRow(ui, nil)
        Show(ui.marker, false)
        SetText(ui.status, "No player character.")
        return
    end

    State.tick = State.tick + 1
    if State.tick % 15 == 1 then
        State.owned, State.ownedKnown = ReadOwnedMaps(pawn)
        DetectSector(pawn)
    end

    local row = CurrentViewRow()
    ShowRow(ui, row)
    local revealed = IsRevealed(row) and Valid(TexCache[row])
    local t = row and Transforms[row] or nil

    local markerShown = false
    if revealed and t then
        local loc = pawn:K2_GetActorLocation()
        local u, v = Calib.WorldToTex(t, loc.X, loc.Y)
        local inside = u >= 0 and v >= 0 and u <= Config.TextureSize.X and v <= Config.TextureSize.Y
        if inside or row == State.detectedRow then
            local cu = math.max(0, math.min(Config.TextureSize.X, u))
            local cv = math.max(0, math.min(Config.TextureSize.Y, v))
            local x, y = TexToSlot(cu, cv)
            ui.markerSlot:SetPosition({ X = x, Y = y })
            local yaw = 0
            local pc = GetLocalPC()
            pcall(function() yaw = pc:GetControlRotation().Yaw end)
            -- The arrow texture points left (180 deg on screen).
            ui.marker:SetRenderTransformAngle(Calib.HeadingOnMap(t, yaw) - 180)
            ui.marker:SetRenderOpacity(inside and 1.0 or 0.4)
            markerShown = true
        end
    end
    Show(ui.marker, markerShown)

    local calibOn = State.calibrating and revealed
    Show(ui.cursorH, calibOn)
    Show(ui.cursorV, calibOn)
    if calibOn then
        local x, y = TexToSlot(State.cursorU, State.cursorV)
        ui.cursorHSlot:SetPosition({ X = x, Y = y })
        ui.cursorVSlot:SetPosition({ X = x, Y = y })
    end
    UpdateDots(ui, revealed and row or nil)

    local status
    if State.calibrating then
        local n = row and UserPoints[row] and #UserPoints[row] or 0
        local fit = (t and n >= 2) and string.format(", fit error %.1f px", t.rms) or ""
        status = string.format("CALIBRATION  -  arrows move the cursor (Shift fine, Ctrl coarse) to where you stand, "
            .. "%s records (%d points%s), %s clears, %s exits",
            Config.Keys.Record, n, fit, Config.Keys.ClearPoints, Config.Keys.Calibrate)
        if row ~= State.detectedRow then
            status = "CALIBRATION: you are not standing in this sector - press " .. Config.Keys.FollowMe .. " first"
        end
    elseif not State.ownedKnown and Config.RequireMapItem then
        status = "Could not read found maps (see UE4SS.log)."
    elseif revealed and not t then
        status = "Map not calibrated yet - press " .. Config.Keys.Calibrate .. " to calibrate."
    else
        local found = #OwnedRows()
        status = string.format("%s%d of %d maps found   |   %s/%s browse   %s here   %s calibrate",
            State.follow and "" or "[browsing]  ", found, #MapOrder,
            Config.Keys.PrevMap, Config.Keys.NextMap, Config.Keys.FollowMe, Config.Keys.Calibrate)
    end
    SetText(ui.status, status)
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

local function StartLoop()
    if State.loopStarted then return end
    State.loopStarted = true
    LoopAsync(Config.UpdateIntervalMs, function()
        if State.visible then QueueRefresh() end
        return false
    end)
end

------------------------------------------------------------------------------
-- Actions
------------------------------------------------------------------------------
local function SetVisible(on)
    State.visible = on
    if on then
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

local function Browse(step)
    if not State.visible then return end
    local rows = OwnedRows()
    if #rows == 0 then return end
    local cur = CurrentViewRow()
    local idx = 0
    for i, r in ipairs(rows) do if r == cur then idx = i end end
    idx = ((idx - 1 + step) % #rows) + 1
    if idx < 1 then idx = #rows end
    State.follow = false
    State.viewRow = rows[idx]
    QueueRefresh()
end

local function FollowMe()
    if not State.visible then return end
    State.follow = true
    QueueRefresh()
end

local function ToggleCalibration()
    if not State.visible then return end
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
Bind(Config.Keys.Calibrate, nil, ToggleCalibration)
Bind(Config.Keys.Record, nil, RecordPoint)
Bind(Config.Keys.ClearPoints, nil, ClearPoints)
Bind(Config.Keys.Debug, { ModifierKey.CONTROL }, DumpDiagnostics)

local Steps = { { nil, 8 }, { { ModifierKey.SHIFT }, 1 }, { { ModifierKey.CONTROL }, 40 } }
for _, st in ipairs(Steps) do
    local mods, step = st[1], st[2]
    Bind("LEFT_ARROW", mods, function() MoveCursor(-step, 0) end)
    Bind("RIGHT_ARROW", mods, function() MoveCursor(step, 0) end)
    Bind("UP_ARROW", mods, function() MoveCursor(0, -step) end)
    Bind("DOWN_ARROW", mods, function() MoveCursor(0, step) end)
end


local calibrated = 0
for _, row in ipairs(MapOrder) do if Transforms[row] then calibrated = calibrated + 1 end end
Log("loaded: %d maps, %d calibrated; toggle with %s, Ctrl+%s for diagnostics",
    #MapOrder, calibrated, Config.Keys.Toggle, Config.Keys.Debug)
