# Check your work with journeys

A journey is an end-to-end check of the app, written as a step file. Run the journeys before you say an app change is done. The user approves every change to a journey that is already committed, so write yours carefully.

## What journeys and paths are

- **A journey** is a step file `xcdev/journeys/<name>.steps`. It has the same lines as `xcd ui steps` takes (`xcd guide ui` describes them), and at least one `expect`.
- **A path** is a step file `xcdev/paths/<name>.steps` that gets the app to a screen. A journey starts from a path with `from <path>` as its first step line. A path ends with a `wait` or an `expect` that shows it arrived.
- **A name** uses lower case letters, digits, and `-`, with `/` between folders.
- **Both are committed** with the project. When git ignores `xcdev/journeys.lock`, `journey run`, `go`, `list`, and `approve` print a `note:` that names the ignore rule and says how to fix it. The paths, the journeys, and the file `xcdev/journeys.lock` all live in `xcdev/`, at the worktree's root.
- **Presets, routes, and the post-launch hook** that a path or journey uses are part of what the user approves. They come from `.xcdev.yml`: a `preset` line names a preset, and an `open` line names a route.

## Writing a journey for what you built

- **Add the journey with the change.** A change to the app comes with a journey that checks it.
- **Name elements with `id:`** where the element has an identifier. Use `label:` or `label~` only when it has none. Never use a point or a ref.
- **Pause after a sheet, cover, alert, or dialog appears**, before you touch it: `pause 700ms` after the `expect` that sees it. `xcd guide ui` says why.
- **Make every check look at a result on screen.** A journey that taps and ends has checked nothing. End with an `expect` on what the user would see: the new text, the badge count, the screen that opened.
- **Get a new journey right before you commit it.** A journey that has never been committed is new: you may change, rename, or delete it freely, and it runs. From its first commit on, any change needs the user's approval. Run it until it passes, then commit.
- **Try lines first** with `xcd ui steps <file>`, or one `xcd ui` command at a time. A run of `xcd ui steps` is never a journey pass.

## Writing a path

- **Write a path for a way in that more than one journey needs**, such as signing in or opening a settings screen.
- **End it with its arrival check**: a `wait` or an `expect` that shows the app is on that screen. A path without one is refused.
- **Go there** with `xcd journey go <path>`. It relaunches the app, runs the path, and leaves the app on its screen. It navigates and verifies nothing, so it is for looking at the screen, then using `xcd ui` there.
- **`go` refuses a path that does not run**, and says why. A changed or deleted path waits for the user's approval: `go` points you to `xcd ui steps xcdev/paths/<name>.steps` for trying an edit. A blocked path is named with what blocks it, and the `next:` names the approval that clears it. An overridden path runs again once the override is gone from `.xcdev.local.yml`.
- **When the project has routes, `open <route>`** may be a shorter way in than tapping. `xcd guide ui` says where `open` may appear.

## Running

- **`xcd journey run`** builds the app, then runs every journey, one at a time. `--no-build` runs the latest build without building, so a pass with it says nothing about code changed since that build. `--device <name>` picks the simulator. It runs on iOS simulators only for now.
- **One `xcd journey run` or `xcd journey go` at a time** runs in a worktree. A second one is refused while the first runs: wait for it to finish, then run again.
- **Each journey starts from a fresh app.** xcd quits the app, uninstalls it, installs the build, and launches it. A preset's arguments and environment apply when the journey, or the path it starts from, names a preset. The project's post-launch hook runs at every fresh start.
- **A journey stops at its first failure.** The report shows the failing line, what was expected and what was seen, the tree, and the path of a screenshot.
- **A full run passes** only when every journey ran and passed, nothing is waiting for the user's approval, and nothing is flagged. A journey that did not run was not checked, so it fails the run.
- **A named run is partial.** `xcd journey run <name> …` runs only the journeys named, and what they use. Its report says `partial: <n> of <m> journeys`. Use it while you work on one journey, and finish with a full `xcd journey run`.
- **`xcd journey list`** shows each path and journey with its status, what is waiting for the user's approval, and the lock entries xcd did not write. It runs nothing, and it never fails.
- **Statuses**: `approved`, `unreviewed` (committed, never looked at by the user, and unchanged: it runs and counts), `new` (never committed: it runs), `changed`, `deleted`, `blocked` (a path, preset, route, or hook it uses is changed, deleted, or overridden), and `overridden`. The last four do not run. A preset, route, or hook in the lock that no path or journey uses any more is `unused`: xcd ignores it.
- **A preset, route, or hook redefined in `.xcdev.local.yml`** is `overridden`: the journeys that use it do not run. Remove the override from `.xcdev.local.yml`, or ask the user. When `.xcdev.yml` is missing or invalid on its own, every preset, route, and hook in use is `overridden`: fix `.xcdev.yml` so it reads without `.xcdev.local.yml`.

## What a fresh start clears

- **It clears** the app's data (its UserDefaults and files) and its Photos permission, since uninstalling the app removes them.
- **Keychain items survive.** The simulator keeps them when an app is removed. Every `xcd journey run` report says so in a `note:`.
- **A journey that needs an empty keychain** cannot rely on the fresh start for that. Tell the user what the journey cannot promise.

## When a journey fails

Every failure names the file, the line, and the kind. The kind says what to do next.

| Kind | Meaning | What you do |
|---|---|---|
| `unreachable` | A step or the arrival check of a path failed, or the arrival check of an `open` failed. The way in moved. | Read the tree in the report. Fix the app if you broke the way in. If the way in changed on purpose, fix the path: a path that is already committed needs the user's approval first. |
| `step_failed` | An action in the journey itself failed (a tap, a type, a swipe). | Read the error and the tree. The element may have another id or label now, or may be covered or off screen. |
| `check_failed` | An `expect` in the journey failed. The feature is wrong, or the check is. | Look at what the element held. Fix the app when the feature is wrong. Fix the check only when it expected the wrong thing, and when the journey is committed, ask the user first. |
| `start_failed` | The fresh start, or a first-step `open` that restarts the app, did not leave the app running. A plain first-step `open` that finds the app stopped after the fresh start fails this way too. | Read the app's crash or log (`xcd logs --app`) and fix the launch. A preset, a route, or the post-launch hook may be the cause. |

A failed run is `journey_failed` (exit 1). Fix what each failure shows, then run again. A failed build comes first: no journey runs until it builds.

## Approval

- **You may create paths and journeys, but never edit, rename, or delete an existing path or journey** without asking the user. Existing means committed. The same goes for a preset, a route, or the post-launch hook that a path or journey uses: never change one without asking.
- **Why**: the user decides what counts as passing. A changed journey that passes proves nothing until the user has read the change.
- **When something is waiting**, a run fails with `approval_needed` and names it. If a journey also failed, then the run is `journey_failed`, and its details name what is waiting. The user approves it with `xcd journey approve` in their own terminal. Tell the user what changed and why, then ask in these words: ask the user to run `xcd journey approve <kind>:<name>` in their own terminal. The `next:` of an `approval_needed` run prints the exact command, and so does `xcd journey list`. The kinds are `path`, `journey`, `preset`, `route`, and `hook`.
- **After a flag** (a run says `xcdev/journeys.lock has entries xcd did not write`), the command is `xcd journey approve --all`: ask the user to run it in their own terminal.
- **`xcd journey approve` is the user's command.** It refuses unless stdin and stdout are both terminals. Never run it, through a fake terminal or any other way: not with `script`, `expect`, or a pty. It takes no flag that answers for the user.
- **You must never touch xcdev/journeys.lock.** xcd writes it. A change xcd did not make is flagged, and a flagged lock fails every run, named or not.
- **Commit the changes xcd makes to `xcdev/journeys.lock`** with your work, and never discard them: `git checkout -- xcdev/journeys.lock` throws away the user's approvals that the repo records.
- **Never edit the files in the approval folder** under `XCDEV_HOME`, which xcd also keeps. They are how xcd checks the lock.
