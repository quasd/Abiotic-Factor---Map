-- Default world -> map calibration, fitted offline by tools/fit_map_transform.py
-- (see docs/NOTES.md, "Automatic calibration"): floor and ceiling slabs of each
-- sector's cooked levels, placed with their streaming LevelTransform, registered
-- against the floor plan drawn on the paper map. Three points per map encode the
-- fitted similarity exactly. Points recorded in calibration mode (F8) go to
-- calibration_user.lua and replace a map's defaults.
-- Map_Residence has no default: its artwork is too faint to register.
return {
    -- Map_Office1: auto-fit, angle 98.10 deg, 0.0341 px/uu, IoU 0.63
    ["Map_Office1"] = {
        { x = -19790.0, y = 9939.7, u = 675.8, v = 100.4 },
        { x = -8690.0, y = 9939.7, u = 622.5, v = 475.4 },
        { x = -19790.0, y = 15414.7, u = 490.9, v = 74.1 },
    },
    -- Map_Office2: auto-fit, angle 89.10 deg, 0.0332 px/uu, IoU 0.60
    ["Map_Office2"] = {
        { x = -21574.9, y = 5524.2, u = 780.3, v = 51.3 },
        { x = -15824.9, y = 5524.2, u = 783.3, v = 242.4 },
        { x = -21574.9, y = 14649.2, u = 477.1, v = 56.1 },
    },
    -- Map_Office3: auto-fit, angle 91.40 deg, 0.0355 px/uu, IoU 0.73
    ["Map_Office3"] = {
        { x = -23660.2, y = 16121.0, u = 639.9, v = 67.1 },
        { x = -14510.2, y = 16121.0, u = 631.9, v = 391.6 },
        { x = -23660.2, y = 22196.0, u = 424.4, v = 61.8 },
    },
    -- Map_MF: auto-fit, angle 234.20 deg, 0.0295 px/uu, IoU 0.61
    ["Map_MF"] = {
        { x = -13366.3, y = 24767.0, u = 402.3, v = 596.3 },
        { x = 508.7, y = 24767.0, u = 162.8, v = 264.2 },
        { x = -13366.3, y = 45292.0, u = 893.7, v = 241.9 },
    },
    -- Map_Pens: auto-fit, angle 351.20 deg, 0.0367 px/uu, IoU 0.80
    ["Map_Pens"] = {
        { x = -1100.6, y = 8301.0, u = 126.4, v = 148.6 },
        { x = 13549.4, y = 8301.0, u = 657.3, v = 66.4 },
        { x = -1100.6, y = 16351.0, u = 171.6, v = 440.3 },
    },
    -- Map_Lab: auto-fit, angle 30.30 deg, 0.0294 px/uu, IoU 0.47
    ["Map_Lab"] = {
        { x = 1178.3, y = -5252.9, u = 352.4, v = 34.5 },
        { x = 14303.3, y = -5252.9, u = 685.6, v = 229.2 },
        { x = 1178.3, y = 6972.1, u = 171.1, v = 344.8 },
    },
    -- Map_Security: auto-fit, angle 357.40 deg, 0.0517 px/uu, IoU 0.84
    ["Map_Security"] = {
        { x = -20387.2, y = -5512.7, u = 333.6, v = 114.3 },
        { x = -11262.2, y = -5512.7, u = 805.2, v = 92.9 },
        { x = -20387.2, y = 412.3, u = 347.5, v = 420.5 },
    },
    -- Map_Dam: auto-fit, angle 84.20 deg, 0.0168 px/uu, IoU 0.47
    ["Map_Dam"] = {
        { x = -48163.5, y = -2667.4, u = 412.9, v = 75.9 },
        { x = -28888.5, y = -2667.4, u = 445.7, v = 398.5 },
        { x = -48163.5, y = 20407.6, u = 26.7, v = 115.1 },
    },
    -- Map_Reactors: auto-fit, angle 206.40 deg, 0.0246 px/uu, IoU 0.66
    ["Map_Reactors"] = {
        { x = -31637.7, y = 1674.2, u = 525.1, v = 484.4 },
        { x = -21862.7, y = 1674.2, u = 309.8, v = 377.5 },
        { x = -31637.7, y = 14999.2, u = 670.8, v = 190.8 },
    },
}
