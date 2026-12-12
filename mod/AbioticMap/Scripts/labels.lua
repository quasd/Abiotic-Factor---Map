-- Pure helpers for name labels: size estimates, overlap-free placement,
-- camera projection and distance fade. No UE4SS calls, so tests run offline.
local Labels = {}

-- UMG font sizes are points at 96 DPI (1 pt = 4/3 Slate units). Glyph width
-- and line height are estimates for the game font (texgyreadventor).
local PT, GLYPH_W, LINE_H = 4 / 3, 0.55, 1.3

-- Estimated box (w, h) of a one-line label in Slate units.
function Labels.Size(text, size)
    local n = utf8.len(text) or #text
    return math.ceil(n * GLYPH_W * size * PT) + 4, math.ceil(size * PT * LINE_H)
end

-- Largest font size in [minSize, maxSize] at which text fits maxW.
function Labels.FitSize(text, maxW, maxSize, minSize)
    local n = math.max(1, utf8.len(text) or #text)
    return math.max(minSize or 6, math.min(maxSize, math.floor((maxW - 4) / (n * GLYPH_W * PT))))
end

local function overlap(x0, y0, x1, y1, b)
    local w = math.min(x1, b[3]) - math.max(x0, b[1])
    local h = math.min(y1, b[4]) - math.max(y0, b[2])
    if w <= 0 or h <= 0 then return 0 end
    return w * h
end

-- Box {x0, y0, x1, y1} of a square of size s centred on x, y.
function Labels.Box(x, y, s)
    return { x - s / 2, y - s / 2, x + s / 2, y + s / 2 }
end

-- Candidate offsets around the anchor, in order of preference: {sx, sy}.
-- sy = +-k puts the label k-1 lines beyond the first slot below / above;
-- sx = +-1 alone puts it beside the anchor; both set gives a diagonal.
Labels.AROUND = { { 0, 1 }, { 0, -1 }, { 1, 0 }, { -1, 0 }, { 1, 1 }, { -1, 1 }, { 1, -1 }, { -1, -1 },
                  { 0, 2 }, { 0, -2 }, { 1, 2 }, { -1, 2 }, { 0, 3 }, { 0, -3 } }
Labels.ABOVE = { { 0, -1 }, { 0, -2 }, { 0, -3 }, { 0, -4 } }

local function candidate(it, c)
    local sx, sy = c[1], c[2]
    local r, w, h = it.r or 0, it.w, it.h
    local cx, cy = it.x, it.y
    if sy ~= 0 then
        local k = math.abs(sy)
        cy = it.y + (sy > 0 and 1 or -1) * (r + (k - 0.5) * h)
        if sx ~= 0 then cx = it.x + sx * w / 2 end
    elseif sx ~= 0 then
        cx = it.x + sx * (r + w / 2)
    end
    return cx, cy
end

-- Greedy placement. items: { x, y (anchor), w, h (label), r (clearance from
-- the anchor), cands (optional offset list) }, in priority order.
-- opts.obstacles: boxes labels should avoid (markers); opts.bounds: box the
-- labels should stay inside. Returns { {x, y, cost}, ... } label centres.
function Labels.Place(items, opts)
    opts = opts or {}
    local obstacles, bounds = opts.obstacles or {}, opts.bounds
    local placed, out = {}, {}
    for i, it in ipairs(items) do
        local best, bx, by
        local area = it.w * it.h
        for ci, c in ipairs(it.cands or Labels.AROUND) do
            local cx, cy = candidate(it, c)
            local x0, y0, x1, y1 = cx - it.w / 2, cy - it.h / 2, cx + it.w / 2, cy + it.h / 2
            local cost = ci * 1e-3 * area
            for _, b in ipairs(placed) do cost = cost + overlap(x0, y0, x1, y1, b) end
            for _, b in ipairs(obstacles) do cost = cost + overlap(x0, y0, x1, y1, b) end
            if bounds then cost = cost + 2 * (area - overlap(x0, y0, x1, y1, bounds)) end
            if not best or cost < best then best, bx, by = cost, cx, cy end
        end
        placed[#placed + 1] = { bx - it.w / 2, by - it.h / 2, bx + it.w / 2, by + it.h / 2 }
        out[i] = { x = bx, y = by, cost = best }
    end
    return out
end

-- Perspective projection of world point p for a camera
-- cam = { x, y, z, pitch, yaw, fov (horizontal, degrees) } onto a W x H pixel
-- viewport (UE keeps the horizontal FOV). Returns px, py, depth, or nil when
-- the point is behind (or almost on) the camera plane. Roll is ignored.
function Labels.Project(cam, p, W, H)
    local cp, sp = math.cos(math.rad(cam.pitch)), math.sin(math.rad(cam.pitch))
    local cy, sy = math.cos(math.rad(cam.yaw)), math.sin(math.rad(cam.yaw))
    local dx, dy, dz = p.x - cam.x, p.y - cam.y, p.z - cam.z
    local depth = dx * cp * cy + dy * cp * sy + dz * sp
    if depth <= 1 then return nil end
    local right = -dx * sy + dy * cy
    local up = -dx * sp * cy - dy * sp * sy + dz * cp
    local k = (W / 2) / math.tan(math.rad(cam.fov) / 2)
    return W / 2 + right / depth * k, H / 2 - up / depth * k, depth
end

-- 1 up to `start`, falling linearly to 0 at `max`.
-- Distance fade: 1 up to `start`, falling linearly to `floor` (default 0) at
-- `max` and staying there.
function Labels.Fade(dist, start, max, floor)
    floor = floor or 0
    if dist <= start then return 1 end
    if dist >= max then return floor end
    return 1 - (1 - floor) * (dist - start) / (max - start)
end

return Labels
