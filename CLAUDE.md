# Rules

- Game performance must not suffer. Frame rate comes first: no new stutter or hitches.
  - Keep per-frame work tiny. Throttle polling and skip widget calls whose value did not change.
  - Do not walk all objects (`FindAllOf`) in hot paths.
  - Check the mod's slow-task and hitch log lines after a change.
  - If a feature cannot be made cheap, leave it out.
