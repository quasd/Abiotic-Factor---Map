-- Facility map: pure helpers for the seamless map drawn from level geometry
-- (layers from tools/render_world_map.py, placement in worldmap.lua).
--
-- Map frame: u = -Y, v = X in world units, so the map's up is world -X, as
-- on the game's own paper maps. Screen offsets are relative to the view centre:
-- sx = (u - cu) * k, sy = (v - cv) * k, with k Slate units per world unit.
local W = {}

function W.ToMap(x, y) return -y, x end

-- Screen heading of a world yaw (degrees, 0 = right, clockwise).
function W.Heading(yaw) return yaw + 90 end

-- Layer box on screen: centre offset and size.
function W.LayerRect(layer, uu, cu, cv, k)
    local w, h = layer.w * uu, layer.h * uu
    return (layer.u0 + w / 2 - cu) * k, (layer.v0 + h / 2 - cv) * k, w * k, h * k
end

-- World box of a layer: u0, v0, u1, v1.
function W.Box(layer, uu)
    return layer.u0, layer.v0, layer.u0 + layer.w * uu, layer.v0 + layer.h * uu
end

-- Overlap area of two boxes divided by the smaller box's area.
function W.OverlapFraction(a, b)
    local ow = math.min(a[3], b[3]) - math.max(a[1], b[1])
    local oh = math.min(a[4], b[4]) - math.max(a[2], b[2])
    if ow <= 0 or oh <= 0 then return 0 end
    local aa = (a[3] - a[1]) * (a[4] - a[2])
    local ab = (b[3] - b[1]) * (b[4] - b[2])
    return ow * oh / math.max(math.min(aa, ab), 1e-9)
end

-- Opacity and draw order of every layer for a player at height pz standing
-- in level `current` (nil if unknown).
--   * the current level: fully opaque, drawn on top;
--   * levels whose floors span the player's height (+-margin): nearly opaque;
--   * other levels: faint, and dimmer still where they lie under or over the
--     current level (stacked floors such as the three office levels). They
--     are drawn below it, so they show only where it has no floor.
-- Returns { [i] = { alpha = a, z = order } } (higher z drawn later).
function W.Arrange(layers, uu, pz, current, opts)
    opts = opts or {}
    local margin = opts.margin or 400
    local faint = opts.faint or 0.4
    local stacked = math.min(opts.stacked or 0.25, faint)
    local cur
    for i, l in ipairs(layers) do if l.level == current then cur = i end end
    local curBox = cur and { W.Box(layers[cur], uu) }
    local res, order = {}, {}
    for i, l in ipairs(layers) do
        local a
        if i == cur then
            a = 1
        elseif pz and pz >= l.zmin - margin and pz <= l.zmax + margin then
            a = 0.9
        elseif curBox and W.OverlapFraction(curBox, { W.Box(l, uu) }) > 0.15 then
            a = stacked
        else
            a = faint
        end
        res[i] = { alpha = a }
        local mid = (l.zmin + l.zmax) / 2
        order[#order + 1] = { i = i, key = (i == cur and 1e9 or 0) + a * 1e6 - math.abs(mid - (pz or mid)) }
    end
    table.sort(order, function(p, q) return p.key < q.key end)
    for rank, o in ipairs(order) do res[o.i].z = rank end
    return res
end

-- Screen strip for the world segment (u1,v1)-(u2,v2): centre offset, length
-- and angle (degrees clockwise, as SetRenderTransformAngle takes it).
function W.Segment(u1, v1, u2, v2, cu, cv, k)
    local x1, y1 = (u1 - cu) * k, (v1 - cv) * k
    local x2, y2 = (u2 - cu) * k, (v2 - cv) * k
    local dx, dy = x2 - x1, y2 - y1
    return (x1 + x2) / 2, (y1 + y2) / 2, math.sqrt(dx * dx + dy * dy), math.deg(math.atan(dy, dx))
end

-- Indices of the layers whose box, grown by margin, contains (u, v); the
-- nearest layer if none does (track between two levels' boxes).
function W.LayersAt(layers, uu, u, v, margin)
    local hit, best, bestD = {}, nil, math.huge
    for i, l in ipairs(layers) do
        local a, b, c, d = W.Box(l, uu)
        local du = math.max(a - u, 0, u - c)
        local dv = math.max(b - v, 0, v - d)
        if du <= margin and dv <= margin then hit[#hit + 1] = i end
        local dist = du * du + dv * dv
        if dist < bestD then best, bestD = i, dist end
    end
    if #hit == 0 and best then hit[1] = best end
    return hit
end

-- The persistent level ("Facility") is drawn as parts (layers with part =
-- true, level "Facility#n"). Index of the part the player stands in: the
-- smallest part box containing (u, v) whose height range (+-margin) holds z.
function W.PartAt(layers, uu, u, v, z, margin)
    margin = margin or 400
    local best, bestA
    for i, l in ipairs(layers) do
        if l.part then
            local a, b, c, d = W.Box(l, uu)
            if u >= a and u <= c and v >= b and v <= d and z >= l.zmin - margin and z <= l.zmax + margin then
                local area = (c - a) * (d - b)
                if not bestA or area < bestA then best, bestA = i, area end
            end
        end
    end
    return best
end

-- Layers a fixed map marker (button) belongs to: the layer drawn under it
-- (m.layer, see tools/marker_layers.py), its own streamed level, or for the
-- persistent level the part holding it (else the nearest layer).
function W.MarkerLayers(layers, uu, m)
    local own = m.level ~= "Facility" and m.level or nil
    for _, name in ipairs({ m.layer or own, own }) do
        for i, l in ipairs(layers) do
            if l.level == name then return { i } end
        end
    end
    local p = W.PartAt(layers, uu, m.u, m.v, m.z or 0)
    if p then return { p } end
    return W.LayersAt(layers, uu, m.u, m.v, 0)
end

-- Smallest and largest view span (world units across the map width).
function W.SpanLimits(layers, uu)
    local u0, v0, u1, v1 = math.huge, math.huge, -math.huge, -math.huge
    for _, l in ipairs(layers) do
        local a, b, c, d = W.Box(l, uu)
        u0, v0, u1, v1 = math.min(u0, a), math.min(v0, b), math.max(u1, c), math.max(v1, d)
    end
    if u0 == math.huge then return 2500, 20000 end
    return 2500, math.max(u1 - u0, (v1 - v0) * 2) * 1.05
end

return W
