-- Offline tests for Scripts/labels.lua (placement, projection, fade).
package.path = "mod/AbioticMap/Scripts/?.lua;" .. package.path
local Labels = require("labels")

local function near(a, b, eps) return math.abs(a - b) <= (eps or 1e-6) end
local function box(p, it) return { p.x - it.w / 2, p.y - it.h / 2, p.x + it.w / 2, p.y + it.h / 2 } end
local function overlaps(a, b) return math.min(a[3], b[3]) > math.max(a[1], b[1]) and math.min(a[4], b[4]) > math.max(a[2], b[2]) end

-- Size grows with text and font size
local w1, h1 = Labels.Size("Bob", 10)
local w2, h2 = Labels.Size("Bobbington", 10)
local w3 = Labels.Size("Bob", 20)
assert(w2 > w1 and w3 > w1 and h1 > 0 and h1 == h2, "size estimates")
assert(Labels.FitSize("A very long player name", 60, 12, 7) == 7, "long name shrinks to the minimum")
assert(Labels.FitSize("Al", 200, 12, 7) == 12, "short name keeps the maximum")

-- A single label goes below its marker, clear of it
do
    local it = { x = 0, y = 0, w = 40, h = 12, r = 10 }
    local p = Labels.Place({ it })[1]
    assert(near(p.x, 0) and near(p.y, 10 + 6), "first choice is below the marker")
end

-- Five players stacked closely: no label overlaps another label or any marker
do
    local items, obstacles = {}, {}
    local pts = { { 0, 0 }, { 6, 4 }, { -5, 8 }, { 3, -7 }, { 10, 10 } }
    for i, p in ipairs(pts) do
        items[i] = { x = p[1], y = p[2], w = 50, h = 12, r = 9 }
        obstacles[i] = Labels.Box(p[1], p[2], 18)
    end
    local placed = Labels.Place(items, { obstacles = obstacles, bounds = { -300, -300, 300, 300 } })
    for i = 1, #items do
        local bi = box(placed[i], items[i])
        for j = i + 1, #items do assert(not overlaps(bi, box(placed[j], items[j])), "labels " .. i .. "/" .. j .. " overlap") end
        for k, o in ipairs(obstacles) do assert(not overlaps(bi, o), "label " .. i .. " covers marker " .. k) end
    end
end

-- A marker at the bottom edge puts its label above, inside the bounds
do
    local it = { x = 0, y = 95, w = 40, h = 12, r = 8 }
    local p = Labels.Place({ it }, { bounds = { -100, -100, 100, 100 } })[1]
    local b = box(p, it)
    assert(b[4] <= 100 and b[2] >= -100 and p.y < 95, "label kept inside the map")
end

-- Nameplates (ABOVE): two heads at the same screen spot stack upwards
do
    local a = { x = 0, y = 0, w = 60, h = 14, r = 2, cands = Labels.ABOVE }
    local b = { x = 4, y = 1, w = 60, h = 14, r = 2, cands = Labels.ABOVE }
    local p = Labels.Place({ a, b })
    assert(p[1].y < 0 and p[2].y < p[1].y and not overlaps(box(p[1], a), box(p[2], b)), "plates stack")
end

-- Projection: camera at origin looking along +X with 90 deg FOV on 1920x1080
do
    local cam = { x = 0, y = 0, z = 0, pitch = 0, yaw = 0, fov = 90 }
    local x, y, d = Labels.Project(cam, { x = 1000, y = 0, z = 0 }, 1920, 1080)
    assert(near(x, 960) and near(y, 540) and near(d, 1000), "centre")
    x, y = Labels.Project(cam, { x = 1000, y = 1000, z = 0 }, 1920, 1080)
    assert(near(x, 1920), "45 deg right is the right edge (horizontal FOV kept)")
    x, y = Labels.Project(cam, { x = 1000, y = 0, z = 100 }, 1920, 1080)
    assert(near(y, 540 - 96), "up is up on screen")
    assert(Labels.Project(cam, { x = -10, y = 0, z = 0 }, 1920, 1080) == nil, "behind the camera")
    -- yawed 90 deg (looking +Y), pitched down 30 deg
    cam = { x = 0, y = 0, z = 0, pitch = -30, yaw = 90, fov = 90 }
    local px, py = Labels.Project(cam, { x = 0, y = 1000 * math.cos(math.rad(30)), z = -500 }, 1920, 1080)
    assert(near(px, 960, 1e-6) and near(py, 540, 1e-6), "rotated camera centre")
end

assert(Labels.Fade(100, 2500, 6000) == 1 and Labels.Fade(7000, 2500, 6000) == 0
    and near(Labels.Fade(4250, 2500, 6000), 0.5), "fade")
assert(near(Labels.Fade(50000, 2500, 6000, 0.6), 0.6) and near(Labels.Fade(4250, 2500, 6000, 0.6), 0.8), "fade floor")

-- Button layers: the layer drawn under it (layer), else its own level, else
-- for the persistent level the smallest part box around it.
do
    local W = dofile("mod/AbioticMap/Scripts/worldview.lua")
    local ls = {
        { level = "Facility#1", part = true, u0 = -1000, v0 = -1000, w = 200, h = 200, zmin = -500, zmax = 3000 },
        { level = "Facility_Office3", u0 = 0, v0 = 0, w = 50, h = 50, zmin = 2000, zmax = 3000 },
    }
    local function at(m) return ls[W.MarkerLayers(ls, 10, m)[1]].level end
    assert(at({ u = 100, v = 100, z = 2500, level = "Facility" }) == "Facility#1", "part box around it")
    assert(at({ u = 100, v = 100, z = 2500, level = "Facility", layer = "Facility_Office3" }) == "Facility_Office3",
        "layer drawn under it")
    assert(at({ u = 100, v = 100, z = 2500, level = "Facility_Office3" }) == "Facility_Office3", "own level")
    assert(at({ u = 100, v = 100, z = 2500, level = "Facility", layer = "Facility#99" }) == "Facility#1",
        "unknown layer: as before")
end

print("test_labels: OK")
