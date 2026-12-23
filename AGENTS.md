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
- 2026-12-17: xcd keeps the newest 20 results and logs of each kind in a worktree's `.xcdev/results/` and
  `.xcdev/logs/`. Making a new one deletes up to 3 older ones of its kind; the doctor check `results`, which
  `xcd prune` runs, deletes the rest, and reports a worktree only when some of them are over a week old. The app
  log `.xcdev/app.json` names, and anything changed in the last hour, are kept. New: `ArtifactRetention`,
  `ResultsCheck`, and the doctor action `delete_old_results`.
- 2026-12-18: a `pause <duration>` step line (a new `Step.pause` case in XcdevKit), so a step file can let a sheet,
  full-screen cover, alert, or dialog finish appearing before it touches it. Taps stay as fast as before; a
  still-screen check before every touch was measured and declined.
- 2026-12-19: on iPhone and iPad simulators, an app element listed before an overlay the app presented (a sheet's,
  dialog's or popover's `PopoverDismissRegion`, or an in-app alert) is covered: taps, `expect` and `ui wait` treat
  it as out of reach and say what covers it. New: `CoverRule`, `DeviceDriving.marksCovers`, `TreeElement.covered`
  (`ui tree` tag `covered`, and `"covered"` on every JSON row), and `RunnerFailure.reason`. Also: `xcd --version`
  adds the binary's build time; `xcd journey list` and `approve` reports gain `notes`, for the note when git
  ignores `xcdev/journeys.lock`; the warning record notes which files a build or run compiled
  (`RecordedFile.byBuild`).
- 2026-12-22: a `scroll-to <target>` step line and `xcd ui scroll-to <target> [down|up|right|left] [--in <list>]`,
  which drag a list until the element is where a tap would land; nothing scrolls unless a file or a person asks. The
  word says where the element is, unlike `ui swipe`'s. Each drag is a stopping drag: its last 30 points move slowly,
  so the list stops where the finger lifts (`ui swipe` is unchanged). New: `StepAction.scrollTo`, `ScrollRequest`,
  `ScrollDirection`, `ScrollStop`, `RunnerEngine.scrollTo`, `RunnerProtocol.scrollPath`, `ActionResult.drags`,
  `RunnerFailure.scroll`, `UIService.scrollTo`, `ScrollOptions`, `UIActionReport.drags`, `Touch.stoppingDrag`, and
  `DeviceDriving.stoppingDrag`.
