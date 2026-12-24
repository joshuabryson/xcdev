# Start here: Apple-platform work with xcd

`xcd` is the single entry point for Apple-platform work. Use it instead of `xcodebuild`, `xcrun simctl`, or Xcode: it gives
each checkout its own simulator clones and build folder, so agents working at once never collide. `xcd help` lists every
command, the project's own commands (from `.xcdev.yml`), and installed plugins.

## Your checkout

- The checkout you are in is yours, whoever made it: you, the user, or the tool that started you. xcd gives it its own
  simulator clones and build folder on its first command. The main checkout gets clones of its own too, apart from the
  user's simulators.
- Make another worktree (`xcd wt create <name>`) only when the user asks for one, then work in the path it prints.
- `xcd wt list` lists this project's worktrees, and `--all` lists those of every project xcd knows. `--sizes` adds the
  size of each one's `.xcdev/` folder. Measuring can take minutes on large build folders.
- `xcd wt remove <name>` deletes a worktree xcd made, with its simulators and build state, and keeps the branch. Run it
  only when the user asks. It refuses a worktree with uncommitted changes; `--force` loses them, so ask the user first.
  For a checkout xcd did not make, it removes only xcd's part: its simulators, build state, and registration.
- `xcd wt status` shows what xcd set up here: the checkout's name, branch, pinned Xcode, and clones. `hook=pending`
  means the project's `post-worktree-create` hook has not run in this checkout yet: it runs on the first xcd command
  that works in the checkout (any but `wt`, `config`, `context`, `doctor`, `prune`, `guide`, `help`, and `init`), once the
  branch has its own `.xcdev.yml` and the worktree has no uncommitted changes.
- A `note:` saying the branch has no `.xcdev.yml` means xcd is using the main checkout's. Its hooks don't run here until
  the branch has its own.
- A `note:` saying `post-worktree-create` hasn't run because the worktree has uncommitted changes means: ask the user.
  The hook could overwrite those changes. It runs on the first xcd command at which the worktree has none.

## Everyday commands

| Task | Command |
|---|---|
| Build | `xcd build [--device <name>] [--scheme <name>] [--warnings]`; `xcd build --clean` cleans first |
| Clean | `xcd clean` cleans this worktree's build products; `xcd clean --deep` deletes its whole DerivedData folder |
| Test | `xcd test [--only Target/Class/test()] [--skip ...]` |
| Run and watch for a crash | `xcd run [--preset <name>] [-- <app args>]`; `--env KEY=VALUE` sets an environment variable for the app; `xcd run --no-build` launches the latest build without building |
| App output or unified log | `xcd logs --app`, `xcd logs [--since 2m] [--grep <text>] [--category <name>] [--follow --for 30s]` |
| Install, launch, stop, remove | `xcd install`, `xcd launch`, `xcd terminate`, `xcd uninstall` (removes the app and its data) |
| Simulator | `xcd sim boot`, `xcd sim open`, `xcd sim erase` |
| Finish with the device | When your work on the device is finished (the change is done, committed, or the investigation is over), run `xcd sim shutdown --all`. A clone nobody has used for 10 minutes shuts itself down; the next command boots it again in about 15 seconds, with the app still installed. |
| Open in Xcode | `xcd xcode` opens this worktree's project or package in the Xcode xcd uses, for a person to work in |
| Screenshot or video | `xcd ui screenshot`, `xcd ui record start` … `xcd ui record stop` (each prints the file's path; read it); `xcd sim screenshot` and `xcd sim record start` … `xcd sim record stop` take the same captures |
| Read and drive the UI (iPhone/iPad simulators, Mac apps) | Launch the app first (`xcd run` or `xcd launch`; not needed with `--system`). `xcd ui tree` lists what is on screen with refs; `xcd ui tap <target>`; `xcd ui type <text> --into <target> [--clear] [--submit]`; `xcd ui swipe up\|down\|left\|right [--on <target>]`; `xcd ui scroll-to <target> [down\|up\|right\|left] [--in <list>]` drags a list until the element is on screen (simulators only); `xcd ui long-press <target>`; `xcd ui wait <target> [--gone]`; `xcd ui button home`; `xcd ui rotate landscape-left`; on a Mac, `xcd ui menu "File > Save…"` presses a menu item and `xcd launch --show` shows the app to a person. A target is `id:<identifier>`, `"label:<text>"`, `"label~<part>"`, `ref:e<N>` (or just `e<N>`), or `@x,y` (tap and long-press only). Read `xcd guide ui` before the first time |
| Go straight to a screen | `xcd open` lists the project's routes; `xcd open <route> [name=value …]` opens one (a link, launch arguments, or the project's script) and checks that it arrived; `xcd open '<url>'` sends any link the app handles; `--cold` lets the link start the app. Read `xcd guide deeplinks` before adding routes |
| Check your work end to end | `xcd journey run` builds the app and runs the project's journeys, each from a fresh app; run it before you say an app change is done. `xcd journey go <path>` goes to a screen. Never edit an existing journey or path without asking the user. Read `xcd guide journeys` before writing or running one |
| Device state | `xcd sim open-url <url>`, `xcd sim push --alert <text>`, `xcd sim privacy grant photos`, `xcd sim status-bar --time 9:41`, `xcd sim appearance dark`, `xcd sim text-size <size>` (Dynamic Type), `xcd sim location <lat>,<lon>`, `xcd sim pasteboard set --text <s>` (`--image` is refused on a simulator), `xcd sim addmedia <file>`; `xcd sim container` prints the folder of the app's data on this Mac: a simulator's, or a sandboxed Mac app's container |
| Format and lint what you changed | `xcd format` reformats the lines your change touched, with the project's own formatter (`xcd format --check` only lists them). Then `xcd lint` lists the findings your change introduced, with the project's own linter. `--files` widens either to the changed files, and `--all` to the project. Read `xcd guide quality` when one of them says it is not set up |
| Context for scripts | `xcd context` (prints XCD_* variables) |
| Explain a config key | `xcd config explain <key>` |
| The config's JSON Schema | `xcd config schema` prints the JSON Schema for `.xcdev.yml` |

## Reading results

- Captures go to the media folder (`ui.media.dir`, default `.xcdev-media/<worktree>/<branch>` in the main checkout;
  `$XCD_MEDIA_DIR` in scripts). Screenshot sizes are pixels; divide by the reported scale for points.
- A worktree keeps the newest 20 result bundles and logs of each kind in `.xcdev/results/` and `.xcdev/logs/`.
  Making a new one deletes older ones of its kind.
- Driving loop: `xcd ui tree` (see), an action such as `xcd ui tap …` or `xcd ui type …` (act), then verify: add
  `--tree` to the action, or run `xcd ui wait …`. An action that reports success can still have done nothing, so
  always verify. An element keeps its ref while each new tree (`xcd ui tree`, or an action with `--tree`) lists it; a
  ref whose element the newest tree leaves out is refused, and never names another element.
- Actions and `xcd ui wait` act on the app in front and any system alert over it; when the app isn't in front they
  fail, saying so (`xcd launch` or `xcd run` fixes that). While a system alert is up nothing in the app can be acted
  on, and neither can an element under the keyboard: deal with the alert or keyboard first.
- To bring an element into view, run `xcd ui scroll-to <target>`. It drags the list until a tap would land on the
  element. Its word says where the element is, such as `up` for a row above the screen. The default is `down`.
- `xcd ui swipe up` moves the finger up, which scrolls a list towards its end. Use it for a gesture, not to
  reach a row.
- `xcd ui tree --all` also lists off-screen elements. Rows a list has not built yet are in no tree.
- `xcd test` stops the device's idb companion when the run includes UI tests; the next `xcd ui` command starts it again.
- Output is compact text by default; add `--json` (or set `XCD_OUTPUT=json`) for one JSON object per command.
- `xcd help <command>` lists every option a command takes. Most commands take `--worktree <name>`, which acts on
  another worktree of the project instead of the one you are in. `xcd build`, `xcd test`, `xcd run`, `xcd clean`,
  `xcd install`, `xcd uninstall`, `xcd launch`, `xcd terminate`, `xcd open`, and `xcd xcode` take
  `--xcode <version|latest|beta|path>`, which uses that Xcode for this command only and leaves the pinned one as it is. `xcd build`, `xcd test`, and `xcd run` also take `--configuration <name>` (such as Debug or Release) and
  `--timeout <duration>` (default 30m, and 60m for `xcd test`).

## Devices

- `xcd ui tree`, the `xcd ui` actions, and `xcd ui wait` drive iPhone and iPad simulators on iOS 18 or later, and Mac
  apps. They refuse Apple Watch, Apple TV, and Apple Vision Pro simulators. `xcd ui steps` and journeys run on iOS
  simulators only.
- A Mac device (`platform: macOS` in `.xcdev.yml`) runs its app hidden, driven through Accessibility. On a Mac device,
  `xcd sim container`, `xcd sim screenshot`, and `xcd sim record` work; the other `xcd sim` commands refuse it.
  `xcd guide ui` has the Mac rules.
- A Swift package with no devices in `.xcdev.yml` builds and tests on the Mac itself.
- A phone, named by its UDID in the user's settings file, takes `xcd build`, `xcd install`, `xcd uninstall`, and
  `xcd test`. `xcd run`, `xcd launch`, `xcd terminate`, `xcd open`, `xcd logs`, `xcd sim`, `xcd ui`, and journeys
  refuse it. `xcd guide setup` says how to name one.

## When something is wrong

- Every failure ends with `next:`. Do what it says before trying anything else; when it says to ask the user, ask.
- Exit codes: 1 = the task failed (fix the code), 2 = fix the command line or config, 3 = fix the environment: do
  what `next:` says (often `xcd doctor`). `xcd help errors` lists every error code.
- Run `xcd` with `--version` to see when the binary was built (`0.1.0 (built 2026-12-19 16:20 -0800)`). Compare that time with the commit time of a fix before you report the fix missing: the binary may predate it. A binary copied without its dates shows when it was copied, which is later than when it was built.
- `xcd doctor` checks simulators, worktrees, xcd's leftovers, and the project's setup. `xcd doctor --fix` repairs only
  this project's problems, those of projects whose folders are gone, and xcd's own leftovers.
- Problems `xcd doctor` lists under "elsewhere" belong to other projects. They are not this checkout's to fix, even when
  doctor exits 0: tell the user about them, and do not act on them.
- `xcd prune` deletes orphans of this project and of projects that are gone: clones no worktree owns, and registry
  entries whose checkout is gone. It also deletes this project's results and logs beyond the newest 20 of each
  kind.
- `xcd doctor --restart-simulators` restarts CoreSimulator when it isn't answering, which shuts down every agent's
  simulators: ask the user first.
- On a slow Mac, such as a CI runner, `XCD_TIMEOUT_SCALE=4` gives every command xcd runs, and its wait for a crash
  report, four times as long. A number below 1, or anything else, leaves every limit as it is.
- `xcd doctor --grant-accessibility` and `--grant-screen-recording` put macOS's permission prompt on the person's
  screen: run one only when the user says to, as the `next:` of `permission_missing` says.

## Setting up a project

If xcd says the project has no `.xcdev.yml`, run `xcd guide setup` and follow it: `xcd init --plan`, ask the user each
decision, then `xcd init --set key=value ...`. In a project already set up, `xcd init --agents` puts xcd's block in its
AGENTS.md or CLAUDE.md.
