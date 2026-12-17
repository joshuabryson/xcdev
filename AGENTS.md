# xcdev

Read CONTRIBUTING.md before you change anything.

## Overrides

- Commits: commit only when the user says "commit", even on a feature branch. Leave work uncommitted and offer the
  commit as its own choice.

## Approved

- 2026-12-05: an `xcdTests` test target for the `xcd` command target, so a unit test can check how a step line
  becomes an action (`StepCommands.parse`) without a simulator.
- 2026-12-17: `xcd wt list` measures no folder sizes unless `--sizes` is given, so it runs no `du`: the text has no
  `disk=` and the JSON no `diskBytes`. `--sizes` gives the old output. `WorktreeService.listDetails` takes
  `sizes:`, false by default.
