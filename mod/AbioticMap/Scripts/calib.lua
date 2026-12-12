-- Pure-Lua calibration math (no UE4SS dependencies; unit-tested by tests/test_calib.lua).
--
-- A map is calibrated by pairs of (world X,Y) <-> (texture pixel U,V).
-- The game's sector maps are top-down orthographic renders, so the transform is
-- a similarity: uniform scale + rotation + translation, no mirroring.
-- Unreal is left-handed (Z up, +Yaw turns clockwise seen from above) and
-- texture space has V pointing down, so a non-mirrored render maps clockwise to
-- clockwise and the transform is plain complex multiplication:
--     w = a * z + b,   z = X + iY,  w = U + iV,  a, b complex.
-- On-screen heading of a world yaw is then  yaw + arg(a)  (degrees, clockwise).
local Calib = {}

local function cmul(ar, ai, br, bi) return ar * br - ai * bi, ar * bi + ai * br end

-- Least-squares similarity fit from >= 2 points {x=,y=,u=,v=}.
-- Returns {ar=,ai=,br=,bi=,scale=,angle=,rms=} or nil, reason.
function Calib.Solve(points)
    local n = points and #points or 0
    if n < 2 then return nil, "need at least 2 points" end
    local zx, zy, wx, wy = 0, 0, 0, 0
    for _, p in ipairs(points) do zx, zy, wx, wy = zx + p.x, zy + p.y, wx + p.u, wy + p.v end
    zx, zy, wx, wy = zx / n, zy / n, wx / n, wy / n
    -- a = sum((w - wm) * conj(z - zm)) / sum(|z - zm|^2)
    local numr, numi, den = 0, 0, 0
    for _, p in ipairs(points) do
        local dzr, dzi = p.x - zx, p.y - zy
        local dwr, dwi = p.u - wx, p.v - wy
        local r, i = cmul(dwr, dwi, dzr, -dzi)
        numr, numi, den = numr + r, numi + i, den + dzr * dzr + dzi * dzi
    end
    if den < 1e-6 then return nil, "points are at the same world position" end
    local ar, ai = numr / den, numi / den
    local mr, mi = cmul(ar, ai, zx, zy)
    local t = { ar = ar, ai = ai, br = wx - mr, bi = wy - mi }
    t.scale = math.sqrt(ar * ar + ai * ai)
    t.angle = math.deg(math.atan(ai, ar))
    local se = 0
    for _, p in ipairs(points) do
        local u, v = Calib.WorldToTex(t, p.x, p.y)
        se = se + (u - p.u) ^ 2 + (v - p.v) ^ 2
    end
    t.rms = math.sqrt(se / n)
    return t
end

function Calib.WorldToTex(t, x, y)
    local r, i = cmul(t.ar, t.ai, x, y)
    return r + t.br, i + t.bi
end

-- Inverse of WorldToTex: z = (w - b) / a.
function Calib.TexToWorld(t, u, v)
    local d = t.ar * t.ar + t.ai * t.ai
    local r, i = cmul(u - t.br, v - t.bi, t.ar / d, -t.ai / d)
    return r, i
end

-- Copy of t moved so world (p.x, p.y) lands exactly on texture (p.u, p.v);
-- rotation and scale are kept. Used to fine-tune a default with one point.
function Calib.Shift(t, p)
    local u, v = Calib.WorldToTex(t, p.x, p.y)
    local s = {}
    for k, val in pairs(t) do s[k] = val end
    s.br, s.bi = t.br + (p.u - u), t.bi + (p.v - v)
    s.rms = 0
    return s
end

function Calib.HeadingOnMap(t, yaw)
    return yaw + t.angle
end

-- Serialise a {Row = {points}} table as a Lua chunk that returns it.
function Calib.Serialize(byRow)
    local rows = {}
    for row in pairs(byRow) do rows[#rows + 1] = row end
    table.sort(rows)
    local out = { "-- Written by AbioticMap calibration mode. Safe to edit or delete.", "return {" }
    for _, row in ipairs(rows) do
        local pts = byRow[row]
        if pts and #pts > 0 then
            out[#out + 1] = string.format("    [%q] = {", row)
            for _, p in ipairs(pts) do
                out[#out + 1] = string.format("        { x = %.1f, y = %.1f, u = %.1f, v = %.1f },", p.x, p.y, p.u, p.v)
            end
            out[#out + 1] = "    },"
        end
    end
    out[#out + 1] = "}"
    return table.concat(out, "\n") .. "\n"
end

return Calib
