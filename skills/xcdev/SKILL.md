---
name: xcdev
description: Build, test, run, and debug Apple-platform apps and Swift packages with the xcd command, instead of xcodebuild or simctl. Use for builds, tests, and simulators; seeing and driving an app's UI on iPhone, iPad, or Mac (taps, typing, screenshots); deep links; app logs and crashes; end-to-end journeys; formatting and linting Swift changes; and setting up a project's .xcdev.yml.
---

# xcdev

`xcd` is the single entry point for Apple-platform work. Use it for every build, test, run, simulator, and log task, not
`xcodebuild`, `xcrun simctl`, or Xcode: it gives each checkout its own simulators and build folder, so agents working
at once never collide.

## Rules

- Work in the checkout you are in. xcd sets it up on its first command; don't make another worktree unless the user
  asks.
- Before your first xcd command, run `xcd guide start`: the commands, and how to read what they print. It comes with
  the installed xcd, so it always matches it.
- Every failure ends with `next:`. Do it first; when it says to ask the user, ask.
- Before you say an app change is done, check it with `xcd journey run` (see `xcd guide journeys`).
- Before you say a change is done, run `xcd format`, then `xcd lint` (see `xcd guide quality`).
- When your work on the device is finished (the change is done, committed, or the investigation is over), run
  `xcd sim shutdown --all`. A clone nobody has used for 10 minutes shuts itself down; the next command boots it again
  in about 15 seconds, with the app still installed.
- `xcd doctor --restart-simulators` shuts down every agent's simulators: ask the user first.
- If xcd says the project has no `.xcdev.yml`, run `xcd guide setup` and follow it: `xcd init --plan`, ask the user
  each decision, then `xcd init --set key=value ...`.
- To put a build on the user's phone: `xcd build --device <phone>` then `xcd install --device <phone>`, with the phone
  named in the user settings file (`xcd guide setup`).

## What xcd does

`xcd help <command>` lists a command's options. Read the guide an area names before you first use it.

### Build, run, and test

- `xcd build` builds the app scheme in this worktree's own build folder.
- `xcd test` runs the test scheme and reports failures with file and line (`--only`, `--skip`).
- `xcd run` builds, installs, launches, and watches for a crash (`--preset <name>`, app arguments after `--`;
  `-- -<key> <value>` sets a UserDefaults key for that launch).
- `xcd install` installs the latest build. `xcd launch` launches the installed app, without building or installing.
  `xcd terminate` stops the app. `xcd uninstall` removes it and its data.
- `xcd clean` cleans this worktree's build products; `--deep` deletes its whole DerivedData folder.
- `xcd logs` shows the app's unified log (`--since 2m`, `--grep`, `--category`, `--follow --for 30s`);
  `xcd logs --app` shows what the latest launch printed.
- `xcd xcode` opens the project in Xcode, for a person to work in.

### See and drive the UI: `xcd guide ui`

- Launch the app first (`xcd run` or `xcd launch`). `xcd ui tree` lists the elements on screen, each with a ref.
- A target is `id:<identifier>` (prefer it), `"label:<text>"`, `"label~<part>"`, a ref `e<N>`, or a point `@x,y`.
- `xcd ui tap`, `xcd ui long-press`, `xcd ui type <text> --into <target>`, `xcd ui swipe up|down|left|right`,
  `xcd ui scroll-to <target> [down|up|right|left]` (drags a list until the element is on
  screen), `xcd ui button home`, and `xcd ui rotate <orientation>` act. `xcd ui wait <target>` waits for an element,
  or with `--gone` for it to go.
- An action that reports success may have done nothing: verify with `--tree` on the action, or with `xcd ui wait`.
- A tap on a sheet, full-screen cover, alert, or dialog that is still appearing is dropped, and still reported done.
  In a step file, put `pause 700ms` after the `expect` that sees it; between single commands, run `sleep 0.7` first.
- A sheet, dialog, popover, or app alert covers what is behind it: the tree marks those rows `covered`, and a tap or
  check on one fails and names the cover. Close it with its own button first. Simulators only.
- `xcd ui tree --all` lists off-screen elements; rows a list has not built are not there until scrolled to.
- To wait for something, use `xcd ui wait` or a `wait` or `expect` step, not `sleep`. Put a positive `expect` before
  `expect … gone`: without one, `gone` can pass before the app has done what the step before asked.
- `xcd ui screenshot` and `xcd ui record start` … `xcd ui record stop` print the file's path: read the file.
- `xcd ui steps <file>` runs a file of ui steps and `expect` checks in one go.
- On a Mac, `xcd ui menu "File > Save…"` presses a menu item in place of a keyboard shortcut. `isolation: suffix` in
  `.xcdev.yml` gives each worktree's Mac copy its own data.
- `xcd ui stop` stops the device's UI driver and forgets the refs. On a simulator the driver is idb's companion: when
  xcd says it is missing, ask the user to install it.

### Simulator state

- `xcd sim boot`, `xcd sim shutdown`, and `xcd sim erase` boot, shut down, and erase this worktree's clone.
- `xcd sim open` (a simulator) and `xcd launch --show` (a Mac app) put the app in front of the person and take their
  focus: use them only when the user asks to watch.
- `xcd sim open-url <url>` opens a link meant for another app, such as a page in Safari. The app's own links go
  through `xcd open`.
- `xcd sim push --alert <text>` sends a push notification. `xcd sim privacy grant|revoke|reset <service>` sets a
  permission without a prompt.
- `xcd sim status-bar --time 9:41`, `xcd sim appearance dark`, `xcd sim text-size <size>` (Dynamic Type), and
  `xcd sim location <lat>,<lon>` set how the device looks and where it is.
- `xcd sim pasteboard set --text <text>` puts text on the pasteboard. Read it with `xcd sim pasteboard get` only for
  text you put there.
- `xcd sim addmedia <file>` adds photos or videos. `xcd sim container` prints the folder of the app's data.
- `xcd sim fold open|half|closed` sets an iPhone Duo's hinge.
- `xcd sim screenshot` and `xcd sim record start` … `xcd sim record stop` take the same captures as `xcd ui`.

### Links: `xcd guide deeplinks`

- `xcd open` lists the project's routes. `xcd open <route> [name=value …]` goes straight to a screen; when the route
  has an `expect`, it checks that the screen arrived. `xcd open '<url>'` sends any link the app handles.

### Journeys: `xcd guide journeys`

- `xcd journey run` builds the app and runs every journey from a fresh app. `xcd journey go <path>` takes the app to a
  path's screen. `xcd journey list` shows each one's status and what waits for the user's approval.
- `xcd journey approve` is the user's command: ask them to run it in their own terminal. xcd alone writes
  `xcdev/journeys.lock`; commit its changes with your work. A journey command prints a `note:` when git ignores the
  lock.

### Code quality: `xcd guide quality`

- `xcd format` reformats the Swift lines your change touched. `xcd lint` lists the findings your change introduced.

### Checkouts, setup, and health

- `xcd worktree create <name>` makes another worktree, only when the user asks. `xcd worktree list` and
  `xcd worktree status` show them. `xcd worktree remove <name>` deletes one, only when the user asks; it keeps the
  branch.
- `xcd init` sets a project up (`xcd guide setup`). `xcd config show` prints the merged config,
  `xcd config explain <key>` explains a key, and `xcd config schema` prints the JSON Schema for `.xcdev.yml`.
- `~/.config/xcdev/config.yml` holds the user's own settings for every project: when xcd reports a problem with it,
  ask the user.
- `xcd context` prints the `XCD_*` variables scripts get. `xcd guide` lists the guides.
- `xcd doctor` checks simulators, worktrees, and the project, and `--fix` repairs this project's problems. Problems
  it lists under "elsewhere" belong to other projects: tell the user. `xcd prune` deletes clones no worktree owns,
  and results and logs beyond the newest 20 of each kind.
- `xcd doctor --grant-accessibility` and `--grant-screen-recording` put a macOS prompt on the person's screen: run
  them only when the user says to.
- `xcd help` also lists the project's own commands (`commands:` in `.xcdev.yml`) and plugins (`xcd-<name>` on PATH).

## Devices

- `xcd ui tree`, the `xcd ui` actions, and `xcd ui wait` drive iPhone and iPad simulators on iOS 18 or later, and Mac
  apps. They refuse Apple Watch, Apple TV, and Apple Vision Pro simulators. `xcd ui steps` and journeys run on iOS
  simulators only.
- A Mac device (`platform: macOS` in `.xcdev.yml`) runs its app hidden, driven through Accessibility. On a Mac device,
  `xcd sim container`, `xcd sim screenshot`, and `xcd sim record` work; the other `xcd sim` commands refuse it.
- A Swift package with no devices in `.xcdev.yml` builds and tests on the Mac itself.
- A phone, named by its UDID in the user's settings file, takes `xcd build`, `xcd install`, `xcd uninstall`, and
  `xcd test`. `xcd run`, `xcd launch`, `xcd terminate`, `xcd open`, `xcd logs`, `xcd sim`, `xcd ui`, and journeys
  refuse it. `xcd guide setup` says how to name one.

## Output and errors

- Output is compact text. `--json` (or `XCD_OUTPUT=json`) prints one JSON object per command.
- `--device <name>` picks a device from `.xcdev.yml`. `--worktree <name>` acts on another worktree of the project.
- Exit codes: 1 = the task failed (fix the code), 2 = fix the command line or config, 3 = fix the environment.
  `xcd help errors` lists every error code.
- Run `xcd` with `--version` to see when the binary was built. Compare that time with a fix's commit time before
  you report the fix missing: the binary may predate it. A binary copied without its dates shows when it was copied.
