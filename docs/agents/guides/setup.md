# Set up xcd in a project

Use this guide when a project has no `.xcdev.yml`, or when the user wants to change how xcd builds, tests, and runs it. You run the commands and talk to the user; xcd never prompts.

## Steps

1. Run `xcd init --plan`. It detects the project, its schemes and platforms, and the simulators and Xcode versions on this Mac, then prints the decisions to make. It writes nothing in the project. Add `--json` to get `{detected, decisions: [{key, ask, options, recommended, reason}]}`. It reads the project files, so it usually takes a second or two. If they don't say which platform the app builds for (say, SDKROOT is set by an expression), it asks xcodebuild instead, using Swift packages Xcode or `xcd build` already resolved for the project; only when there are none does xcodebuild fetch them, which can take a minute. xcd removes the empty folders xcodebuild creates in the project, but when xcodebuild has to resolve packages for a project that has no Package.resolved, it may add one.
2. Ask the user one decision at a time. Lead with the recommendation and its reason, for example: "Which iPhone should agents build and test on by default? I recommend iPhone 18 Pro, the newest installed." The `ask` text can be relayed as-is.
3. Skip any decision the user wants left at the default: don't pass it to `--set`, and it gets its recommendation.
4. When the user asks what a setting means, run `xcd config explain <key>` (for example `xcd config explain xcode`) and answer from it. `xcd config explain` with no key lists every key.
5. Apply the answers with `xcd init --set <key>=<value> …`. Quote values that contain spaces: `xcd init --set devices.default="iPhone 17 Pro" xcode=system`. To take every recommendation, run `xcd init --defaults`. If a `.xcdev.yml` already exists, add `--force` to replace it. A `--force` re-run takes every recommendation again, `agents` included: in a project with neither AGENTS.md nor CLAUDE.md it makes them unless you pass `--set agents=none`; `xcd init --agents` changes only the block.
6. Finish with `xcd config show`, and check that it matches what the user chose. Then run `xcd doctor`: it checks that the configured Xcode, device types, and runtimes are installed, and every problem it reports says what to do.

Commit the files `xcd init` names on its `commit` line: `.xcdev.yml`, and the others it changed or made. It adds `.xcdev/` (per-worktree build state) and `.xcdev.local.yml` (per-machine overrides) to `.gitignore`.

`xcd init` also writes xcd's block, a few rules every agent in the project reads that point to `xcd guide start`, into the project's AGENTS.md and CLAUDE.md (or `.claude/CLAUDE.md`), each one it has. The block sits between two marker lines after the file's own lines, and nothing outside the markers is changed. A CLAUDE.md that imports AGENTS.md (`@AGENTS.md`) is left to the import. When the project has neither file, `xcd init --plan` lists one more decision, `agents`: `both` (recommended) makes AGENTS.md with the block and a CLAUDE.md that imports it; `AGENTS.md` or `CLAUDE.md` makes that one; `none` makes neither. In a project already set up, `xcd init --agents` writes only the block (with `--set agents=…` when the project has neither file). When a file already mentions xcd outside the block, `init` warns: show the user those lines and ask which to keep. Later, `xcd doctor` reports a block that differs from the installed xcd's, and `xcd doctor --fix` rewrites it.

Two of the decisions are `lint.tool` and `format.tool`: which linter `xcd lint` runs, and which formatter `xcd format` runs. `xcd init` recommends SwiftLint when the project has a `.swiftlint.yml`, and a formatter when the project has that formatter's config file (`.swiftformat` for SwiftFormat, `.swift-format` for Apple's swift-format) and not the other's. Otherwise it recommends `none`, so that taking the defaults never turns on a tool nobody chose. Either way `init` writes a `lint:` and a `format:` section, and the choices are the user's. `xcd guide quality` covers both commands.

If the project has a `.swiftlint.yml` that would let SwiftLint search `.xcdev/`, `xcd init` also adds `.xcdev` to its `excluded` list and says so; commit that change too. SwiftLint searches hidden folders, so without the entry every build that runs it also lints the build folder and the package checkouts, which can add minutes. When `xcd init` reports this as a `warning:` instead, it left the file alone: add the entry by hand, or run `xcd doctor --fix`. A project that starts using SwiftLint later gets the same message as a `note:` in the output of `xcd build`, `xcd run`, and `xcd test`.

## What each section of .xcdev.yml is for

| Section | What it controls | Change it when |
|---|---|---|
| `project` | The .xcworkspace, .xcodeproj, or Package.swift that xcd builds. | The repo has several, or the project moved. |
| `xcode` | Which Xcode builds this project. Absent means the Xcode selected with xcode-select. | The project needs a specific Xcode version. |
| `schemes` | The schemes `xcd build`/`run` (`app`) and `xcd test` (`test`) use. | The project has several app or test schemes. |
| `defaultDevice` | The device commands use without `--device`. | Most work targets a different device. |
| `devices` | Named simulators, `mac`, and phones. Each worktree gets its own clone of each simulator, made on first use. A phone (`udid`) is used only when named. A watch device's `pairWith` names the device under `devices` it pairs with. | The app needs another device type, a paired watch, or a pinned runtime. |
| `presets` | Named launch arguments and environment for `xcd run --preset`. | The app has launch modes agents reuse. |
| `worktrees` | Where `xcd wt create` puts new worktrees. | The default `../<project>.worktrees` doesn't suit the repo. |
| `logs` | `maxFollow`, the longest `xcd logs --follow` may stream. | Agents need longer log streams. |
| `build` | `skipMacroValidation`: builds and tests run package macros without Xcode's approval. | The project takes a package with macros by URL, and the user trusts its macros. |
| `ui` | Where screenshots and recordings go (`media.dir`) and how long they can record (`record.maxDuration`). | The app needs a custom capture folder or different recording limits. |
| `commands` | Project commands, run as `xcd <name>`. | The project has scripts agents should run with the worktree's context. |
| `hooks` | Scripts run at `post-worktree-create`, `pre-build`, `post-launch`, and `pre-worktree-remove`. | Worktrees need bootstrapping, code generation, or permissions after launch. |
| `deeplinks` | The links the app can open, by name (`routes`), and text they share (`vars`). `xcd open` lists and opens them (`xcd guide deeplinks`). | The app handles links or launch arguments that take an agent straight to a screen. |
| `lint` | The project's linter (`tool`), or its own lint command (`run`). `xcd lint` runs it on the Swift files a change touched. | The project uses SwiftLint or has a lint script, or to say it has no linter (`tool: none`). |
| `format` | The project's formatter (`tool`), or its own format command (`run`, with `check` for a run that only reports). `xcd format` runs it on the Swift code a change touched. | The project uses SwiftFormat or Apple's swift-format or has a format script, or to say it has no formatter (`tool: none`). |
| `sim` | `idle`: how long a booted clone may go without an xcd command before it shuts itself down (default `10m`; `off` keeps it booted). `--idle` on `run`, `test`, and `sim boot` overrides it for one command. | The user wants simulators to stay booted longer, or shut down sooner, or never. |

Per-machine overrides go in `.xcdev.local.yml`, which is merged over `.xcdev.yml`.

## Project commands, plugins, and hooks

- **A project command** is an entry under `commands:`, run as `xcd <name> [args…]`. Its `run` is a shell command,
  run from the worktree root with the worktree's `XCD_*` variables set; the extra arguments are added at its end.
  `description` is the line `xcd help` shows for it. `needs: [device]` makes sure the device's clone exists and is
  booted first. `needs: [build]` builds first when there is no successful build. The device is `defaultDevice`, or
  `$XCD_DEVICE` when it is set. `timeout` is the longest it may run, such as `10m`.

```yaml
commands:
  seed-db:
    description: "Load fixture data"
    run: ./scripts/seed.sh
    needs: [device]
```

- **A plugin** is an executable named `xcd-<name>` on PATH, run as `xcd <name>` with the arguments that follow.
  `xcd help` shows the first line it prints when run with `--xcd-describe`, which it gets 3 seconds to do. In a
  project it runs with the worktree's `XCD_*` variables; outside one, with `XCD_OUTPUT` only.
- **Which one runs**: a built-in command wins over a project command of the same name, and a project command wins over
  a plugin.
- **Hooks** run from the worktree root with the worktree's `XCD_*` variables set, and their output goes to
  `.xcdev/logs/`. A hook that exits non-zero stops the command with `hook_failed`. When `post-worktree-create` fails
  during `xcd wt create`, the new worktree is rolled back. `post-launch` also gets `XCD_UDID` and `XCD_BUNDLE_ID`.
- `xcd context` prints the `XCD_*` variables for this worktree.

## Your own settings for every project

The user's own `~/.config/xcdev/config.yml` (`$XCDEV_HOME/config.yml` when `XCDEV_HOME` is set) holds defaults for every project xcd runs in, such as a hook a tool installed once needs. xcd merges it first, then `.xcdev.yml`, then `.xcdev.local.yml`. Each later file wins, so the project always wins over the user's file.

- It may hold `version` (1, optional), `xcode`, `worktrees.root`, `logs.maxFollow`, `sim.idle`, `ui.media.dir`, `ui.record.maxDuration`, the hooks `post-worktree-create`, `pre-build`, and `pre-worktree-remove`, and phones under `devices` (an entry holding `udid` alone). Any other setting is a `config_invalid` error that names the file. `hooks.post-launch` is refused even when empty: journeys fingerprint it from the project's `.xcdev.yml`, so it goes there.
- A project hook of the same name replaces the user's. To switch a user hook off in one project, set it to `""` in that project's `.xcdev.local.yml`, for example `hooks: { pre-build: "" }`.
- On a branch with no `.xcdev.yml` of its own, xcd uses the main checkout's without the project's hooks. The user's hooks still run there, except one the project also sets, and except `post-worktree-create`, which follows the project's: in a checkout xcd first meets on such a branch, it waits until the branch has its own `.xcdev.yml`; `xcd wt create` of such a branch runs neither the project's nor the user's.
- Paths in it mean what they mean in `.xcdev.yml`: relative to the project root, and hooks run from the worktree. Use absolute paths, or `~/` for `worktrees.root` and `ui.media.dir`.
- `xcd config show` lists the files merged on its `# merged:` line.
- The file is the user's own. Never edit it: when xcd reports a problem with it, or with a hook it sets, ask the user.

A phone is named once, in the user file: `devices: { phone: { udid: <UDID> } }`. `xcrun devicectl list devices` prints the UDID, with (UDID) after it. A device name set in both the user file and a project file is refused. xcd builds, installs, uninstalls, and tests on a phone: `xcd build --device phone`, then `xcd install --device phone`. `run`, `launch`, `terminate`, `open`, `logs`, `sim`, `ui`, and `journey` refuse a phone. `xcd context` and hooks show its UDID as `XCD_UDID`. Every worktree shares the phone, so the last install wins. The build is signed with the project's own team; a phone Xcode has never run an app on fails with a signing error. A phone that isn't connected is `device_unavailable`; `xcd test` also needs it unlocked.
