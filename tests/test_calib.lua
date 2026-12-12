-- Run: lua5.4 tests/test_calib.lua   (from the repo root)
package.path = "mod/AbioticMap/Scripts/?.lua;" .. package.path
local Calib = require("calib")

local function near(a, b, eps, what)
    if math.abs(a - b) > (eps or 1e-6) then
        error(string.format("%s: expected %.6f got %.6f", what or "value", b, a), 2)
    end
end

-- Ground truth: scale 0.02 px/uu, rotated 90 deg (world +X points up on the map), offset.
local truth = { ar = 0.0, ai = -0.02, br = 600, bi = 300 }
truth.scale, truth.angle = 0.02, -90
local function gen(x, y)
    local u, v = Calib.WorldToTex(truth, x, y)
    return { x = x, y = y, u = u, v = v }
end

-- 2-point exact fit
local t = assert(Calib.Solve({ gen(1000, -2000), gen(-5000, 3000) }))
near(t.ar, truth.ar, 1e-9, "ar"); near(t.ai, truth.ai, 1e-9, "ai")
near(t.br, truth.br, 1e-6, "br"); near(t.bi, truth.bi, 1e-6, "bi")
near(t.scale, 0.02, 1e-9, "scale"); near(t.angle, -90, 1e-6, "angle"); near(t.rms, 0, 1e-6, "rms")

-- heading: world yaw 0 (+X) is "up" on this map; arrow angle -90 = up in UMG (clockwise positive)
near(Calib.HeadingOnMap(t, 0), -90, 1e-6, "heading")

-- Rotation sanity: world +X maps to screen up (v decreases), +Y to screen right (u increases).
local u0, v0 = Calib.WorldToTex(t, 0, 0)
local u1, v1 = Calib.WorldToTex(t, 100, 0)
assert(v1 < v0 and math.abs(u1 - u0) < 1e-9, "+X should point up")
local u2, v2 = Calib.WorldToTex(t, 0, 100)
assert(u2 > u0 and math.abs(v2 - v0) < 1e-9, "+Y should point right")

-- noisy least squares with 5 points
local pts = {}
local noise = { { 1, -2 }, { -1.5, 0.5 }, { 0.3, 1.1 }, { -0.4, -0.9 }, { 0.8, 1.3 } }
local world = { { 0, 0 }, { 8000, 1000 }, { -3000, 6000 }, { 2000, -7000 }, { -6000, -2000 } }
for i, w in ipairs(world) do
    local p = gen(w[1], w[2])
    p.u, p.v = p.u + noise[i][1], p.v + noise[i][2]
    pts[i] = p
end
t = assert(Calib.Solve(pts))
near(t.scale, 0.02, 2e-4, "noisy scale"); near(t.angle, -90, 0.2, "noisy angle")
assert(t.rms < 3, "rms too large")

-- degenerate input
assert(Calib.Solve({ gen(0, 0) }) == nil)
assert(Calib.Solve({ gen(5, 5), gen(5, 5) }) == nil)

-- serialise round trip
local chunk = Calib.Serialize({ Map_Dam = pts, Empty = {} })
local back = assert(load(chunk))()
assert(#back.Map_Dam == 5 and back.Empty == nil, "round trip")
near(back.Map_Dam[2].x, pts[2].x, 0.06, "x round trip")

-- TexToWorld inverts WorldToTex
do
    local t = assert(Calib.Solve({ { x = 100, y = -50, u = 10, v = 20 }, { x = 5100, y = 3000, u = 700, v = 400 } }))
    for _, p in ipairs({ { 0, 0 }, { 1024, 512 }, { 333, 77 } }) do
        local x, y = Calib.TexToWorld(t, p[1], p[2])
        local u, v = Calib.WorldToTex(t, x, y)
        assert(math.abs(u - p[1]) < 1e-6 and math.abs(v - p[2]) < 1e-6, "TexToWorld round trip")
    end
end
-- Shift keeps rotation and scale, moves one world point onto its pixel
do
    local t = assert(Calib.Solve({ { x = 0, y = 0, u = 100, v = 100 }, { x = 1000, y = 0, u = 100, v = 130 } }))
    local s = Calib.Shift(t, { x = 500, y = 500, u = 50, v = 60 })
    local u, v = Calib.WorldToTex(s, 500, 500)
    near(u, 50, 1e-9, "shift u"); near(v, 60, 1e-9, "shift v")
    near(s.angle, t.angle, 1e-9, "shift keeps angle"); near(s.scale, t.scale, 1e-9, "shift keeps scale")
    assert(t.br == 100 and t.bi == 100, "shift does not modify the original")
end

-- shipped defaults: every map row has an exact 3-point similarity
do
    local defaults = assert(loadfile("mod/AbioticMap/Scripts/calibration_defaults.lua"))()
    local n = 0
    for row, pts in pairs(defaults) do
        local t = assert(Calib.Solve(pts), row)
        assert(t.rms < 0.2, row .. " defaults are not one similarity (rms " .. t.rms .. ")")
        assert(t.scale > 0.005 and t.scale < 0.2, row .. " implausible scale")
        n = n + 1
    end
    assert(n >= 9, "expected defaults for at least 9 maps, got " .. n)
end
print("test_calib: OK")
