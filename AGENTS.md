# xcdev

Read CONTRIBUTING.md before you change anything.

## Overrides

- Commits: commit only when the user says "commit", even on a feature branch. Leave work uncommitted and offer the
  commit as its own choice.

## Approved

- 2026-12-05: an `xcdTests` test target for the `xcd` command target, so a unit test can check how a step line
  becomes an action (`StepCommands.parse`) without a simulator.
