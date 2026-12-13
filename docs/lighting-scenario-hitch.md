# Area change freeze: a level flagged as a lighting scenario

A note for Abiotic Factor developers, and for anyone who wants the same fix in their own mod or patch. AbioticMap has shipped this fix since 2026-12-13. It is on by default; `Config.FixLightingScenarioLevels = false` turns it off.

## Symptom

- The game freezes for 100–650 ms when you walk between the Pens and C block, or anywhere else Cascade Labs streams in or out.
- In the same frame, the game log shows:

  ```
  LogRenderer: Forcing update for all mesh draw commands: Disable SkyLight
  LogRenderer: Forcing update for all mesh draw commands: Enable SkyLight
  ```

- Game version: UE 5.4.4 build, as of 2026-12. Seen on Windows and on Linux (Proton).

The log lines point at the sky light, but the sky light is not the cause. Nothing changes the sky light at these moments. `AbioticSkylight_C` is untouched for 8–54 s before each freeze. Adding a second sky light so that the scene always has one did not help either.

## Cause

`Facility_Labs.umap` (Cascade Labs) is saved with `ULevel::bIsLightingScenario = true`.

- Only this streamed level and the persistent `Facility.umap` have the flag.
- No map in the game has built lighting (no `MapBuildData`), so the flag has no purpose.

What the engine does with the flag:

1. A streamed level finishes being made visible, or is hidden.
2. `ULevelStreaming::UpdateStreamingState` passes `LoadedLevel->bIsLightingScenario` to `FScene::OnLevelAddedToWorld` / `FScene::OnLevelRemovedFromWorld`.
3. If the flag is set, those call `UWorld::PropagateLightingScenarioChange()`. These are its only callers.
4. `PropagateLightingScenarioChange` recreates the render state of every component in the world. The "Disable SkyLight / Enable SkyLight" lines come from that, and the whole rebuild costs one long frame.

## Fix in the game (for the developers)

Clear the lighting scenario flag on `Facility_Labs` and resave the level. Only the streamed level needs it; the persistent level's flag does not trigger this path.

- Use the Levels panel's lighting scenario toggle, which sets `ULevel::bIsLightingScenario`.
- No lighting is built, so nothing should look different. Check that no other streamed level has the flag.

## Fix at runtime (for mods and patches)

Set `bIsLightingScenario = false` on the loaded streamed level before the engine reads it. The engine reads the flag only once the level has finished being added, which takes many frames, so a cheap poll is in time.

- **Which levels:** never touch the persistent level. A streaming level's `LoadedLevel` is a candidate, and so is `UWorld::CurrentLevelPendingVisibility`, the level being made visible right now.
- **When:** check again whenever a level reloads, because a fresh load brings the flag back from the package.
- **Cost:** keep it to a few property reads per tick. Don't walk all objects.

AbioticMap's version, in UE4SS Lua (`State.LevelFix` in `mod/AbioticMap/Scripts/main.lua`):

- It runs on the game thread about every 33 ms.
- Each run reads `World.CurrentLevelPendingVisibility` and the `LoadedLevel` of 8 entries of `World.StreamingLevels`, round robin.
- It clears the flag where it is set, skipping `World.PersistentLevel`.
- It checks that the write stuck, and gives up if it did not.
- It logs once per level, for example `level fix: cleared the lighting scenario flag of Facility_Labs`.

Simplified:

```lua
local function Clear(world, lv)
    if lv and lv:IsValid() and lv.bIsLightingScenario == true
            and lv:GetAddress() ~= world.PersistentLevel:GetAddress() then
        lv.bIsLightingScenario = false
    end
end

-- each tick, on the game thread
local world = playerController:GetWorld()
Clear(world, world.CurrentLevelPendingVisibility)
world.StreamingLevels:ForEach(function(_, e)   -- or a few per tick
    local s = e:get()
    if s:IsValid() then Clear(world, s.LoadedLevel) end
end)
```

A native patch can do the same in a hook on level load or add-to-world.

## Result (2026-12-12, in game)

- The fix was confirmed in the game: the log shows `Facility_Labs` cleared, and crossing between the Pens and C block no longer logs the Disable/Enable SkyLight pair or freezes.
- The only Disable/Enable SkyLight pairs left come at the main menu, at world load, and when Global Illumination is changed in the settings.
- No visual change has been seen.
