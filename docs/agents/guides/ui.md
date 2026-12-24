# See and drive the app's UI

Use this guide to check your work in the running app: read what is on screen, act on it, and confirm what happened. It works on iPhone and iPad simulators running iOS 18 or later, and on Mac apps. Nothing here opens Device Hub (Simulator.app before Xcode 27), takes focus on the Mac, or (but for `--show`) brings a Mac app forward; when a person wants to watch, `xcd sim open` shows them the simulator and `xcd launch --show` the Mac app.

## The loop

1. Start the app with `xcd run` (build, install, launch) or `xcd launch`. Actions need the app in front.
2. See: `xcd ui tree` lists the elements on screen. Each row has a ref (`e1`, `e2`, …), a role, the label, the value, the identifier, and the frame in points. `xcd ui screenshot` saves a PNG and prints its path, for what the tree can't show: layout, colour, images.
3. Act: tap, type, or swipe (see Actions).
4. Verify: add `--tree` to the action to get the tree as it is afterwards, or run `xcd ui wait <target>`. An action that succeeds only means the gesture was sent. It does not mean the app reacted.

```sh
xcd run
xcd ui tree
xcd ui type "me@example.com" --into id:email
xcd ui tap "label:Sign In" --tree
xcd ui wait "label~Welcome" --timeout 10
```

## Targets

A target is one argument. Quote it when it has spaces.

| Form | Matches |
|---|---|
| `id:<identifier>` | The accessibility identifier, exactly. Prefer this: it doesn't change with the app's language. |
| `label:<text>` | The label, exactly. |
| `label~<text>` | Part of the label, in any case. |
| `ref:e<N>`, or just `e<N>` | A row of the newest tree. |
| `@x,y` | A point, in points (tap and long-press only). Nothing is checked: it taps whatever is there. |

When several elements match, the error lists them with their refs, so `e2` picks one. `--role button` or `--index 0` also narrow a match.

An element keeps its ref from one tree to the next (`xcd ui tree`, or an action with `--tree`) for as long as each tree lists it. A ref whose element the newest tree does not list is refused with `stale_ref`. Its number is not used again, so an old ref never names another element.

## Actions

| Command | What it does |
|---|---|
| `xcd ui tap <target>` | Taps the element's centre. |
| `xcd ui long-press <target> [--duration 2s]` | Presses and holds (default 1s). Refused on a Mac app. |
| `xcd ui type <text> [--into <target>] [--clear] [--submit]` | Types into the field (`--into` taps it first), or into whatever has focus. `--clear` replaces what the field holds. `--submit` presses Return. |
| `xcd ui swipe up\|down\|left\|right [--on <target>]` | Swipes from the centre of the element, or of the screen. The direction is the way the finger moves, so `up` scrolls a list towards its end. |
| `xcd ui swipe --from x,y --to x,y` | Swipes between two points. |
| `xcd ui scroll-to <target> [down\|up\|right\|left] [--in <list>]` | Drags a list until the element is where a tap would land: on screen, not covered, and not under a bar or the keyboard. The word says where the element is, so `up` looks back towards the top, while a swipe's word is the way the finger moves. `--in` names the list to drag (default: the list under the middle of the screen). `--index` counts only the matches the list has built, so give the row a label or id of its own. The default timeout is 30s. It is not a check: end a path with `wait` or `expect`. Simulators only. |
| `xcd ui button home\|action\|camera` | Presses a hardware button. `home` works on every simulator; `action` and `camera` are refused on every simulator with `platform_unsupported`, since idb's companion cannot press them. |
| `xcd ui rotate portrait\|landscape-left\|landscape-right\|portrait-upside-down` | Rotates the device. |
| `xcd ui wait <target> [--gone] [--timeout 10s]` | Waits for an element to be on screen, or to be gone. |

An action on an element waits up to `--timeout` (default 2s; 10s for `wait`) for it to exist and be reachable. Every action except `wait` takes `--tree`, which prints the tree as it is afterwards. The app is the one from the last build; `--bundle <id>` picks another, and `--system` acts on the Home Screen.

## Things to know

- **Getting to a screen.** When the project has routes, `xcd open <route>` goes there in one step, and it keeps working when the screens in between change. `xcd open` lists the routes, and `xcd guide deeplinks` explains them. When the project has a path to the screen (a step file in `xcdev/paths`), `xcd journey go <path>` relaunches the app and runs it; `xcd guide journeys` explains paths.
- **System alerts** (permission prompts) are listed at the end of the tree, marked `system`. While one is up, nothing in the app can be acted on: tap one of the alert's buttons first.
- **Covered elements.** A sheet, dialog, popover, or the app's own alert covers what is behind it. The tree marks those rows `covered`. A tap or a check on a covered element fails, and the message says what covers it. Close the cover first, with its own button. This is checked on iPhone and iPad simulators only: a Mac app's sheets are not checked.
- **The keyboard** covers the lower part of the screen, and an element under it is refused. Bring the element above the keyboard with `xcd ui scroll-to <target>`, or dismiss the keyboard first: `xcd ui type "" --submit` presses Return, which closes it in most single-line fields (and submits the field), or tap the keyboard's own Return or Done key (`xcd ui tree --all` lists the keys).
- **Off-screen elements** are not in the default tree. `xcd ui tree --all` lists them, marked `offscreen`. Rows a list or form has not built yet are not in the tree, even with `--all`. To bring an element into view, built or not, use `xcd ui scroll-to <target>`: it drags the list until the element is on screen. Use `xcd ui swipe` for a gesture, not to reach a row.
- **Typing** sends key presses to the field that has keyboard focus, with or without a keyboard on screen; the report says `by keyboard`. Check the field's value in the tree afterwards. With nothing focused there is nowhere to type, and the command fails: pass `--into <target>`. On a simulator `ui type` takes only characters on a US keyboard: letters, digits, space, the punctuation on its keys, Return, and Tab. Text with any other character (an accent, an emoji, a curly quote) is refused with `platform_unsupported` before anything is tapped or typed: the message says idb types only characters on a US keyboard and names the first character, and `next:` says to put the text on the pasteboard with `xcd sim pasteboard set --text …`, long-press the field, and tap Paste. xcd turns autocorrection and auto-capitalization off on its own clones before it boots them, so `ui type` enters exactly the text given; a clone that xcodebuild booted first keeps them on until xcd next boots it.
- **Launch arguments** of the form `-<key> <value>` set that UserDefaults key for that launch: `xcd run -- -hasSeenIntro YES`, or put them in a preset. Use them in place of `simctl spawn … defaults write`.
- **A crash** during an action is reported as `app_crashed`, with the crash report when one was written.
- **The driver** on iPhone and iPad simulators running iOS 18 or later, the iPhone Duo included, is idb's companion (`idb_companion`, from Homebrew's `meta/fb` tap); xcd starts it for the clone and stops it with `xcd ui stop`. Without it a simulator `ui` command and `xcd sim fold` fail with `tool_missing`. Installing it is the user's decision, since one of its lines trusts Meta's tap: ask the user to install it with `brew tap meta/fb`, `brew trust meta/fb`, and `brew install meta/fb/idb-companion`, and never run them yourself. Mac apps are driven through the accessibility API, as before. `xcd sim pasteboard set --image` is refused on every device: copy text with `--text`.
- **The first `xcd ui` command** starts the driver on your simulator; on a brand-new simulator the start can take minutes. Later commands take about a second.
- **`xcd test`** stops the device's idb companion when the test run includes UI tests, since it would drive the same device as the tests. The next `xcd ui` command starts it again. `xcd ui stop` stops the clone's companion and forgets its refs.
- **Device state** is set with `xcd sim`: `xcd sim open-url <url>`, `xcd sim push --alert <text>`, `xcd sim privacy grant photos`, `xcd sim pasteboard set --text <text>` (`--image` is refused on every device), `xcd sim appearance dark`, `xcd sim text-size accessibility-large` (the Dynamic Type size).
- **Shutting the clone down**: When your work on the device is finished (the change is done, committed, or the investigation is over), run `xcd sim shutdown --all`. A clone nobody has used for 10 minutes shuts itself down; the next command boots it again in about 15 seconds, with the app still installed. `xcd run --idle 1m` for a run that knows its end; `--idle off` while a person is using the clone by hand.
- **The pasteboard while Device Hub is open** is synced with the Mac's clipboard from some tens of seconds after the simulator boots, and from then on the simulator drops text that `xcd sim pasteboard set --text` sends. The command reads the pasteboard back, so it fails with `simulator_failed` and says so; it never reports text that is not there. To get text into a field, use `xcd ui type`. The pasteboard then holds what the person at the Mac copied, so read it with `xcd sim pasteboard get` only for text you put there.
- **The app's files** are in a folder on this Mac: `xcd sim container` prints the path of its data container, so `ls "$(xcd sim container)/Documents"` lists what the app saved.
- **A foldable (iPhone Duo)** opens and closes with `xcd sim fold open|half|closed`, which set the hinge to 0°, 90°, and 180°; `xcd sim fold --angle <degrees>` sets any angle from 0° to 180°. `xcd sim fold` alone reports the posture, the angle, the active display, and the orientation. The hinge goes through idb's companion, like `xcd ui`, and `xcd sim fold` waits up to 5 s for the simulator to report an angle within 5° of the one asked for, and the display that angle lights; another angle is reported `unverified`, with the angle the simulator shows. 0°, 90°, and 180° verify on both runtimes; on iOS 27.2 other angles rest about 5 % of the travel short and can report `unverified`. `xcd ui rotate` on the Duo goes through idb's companion like any device. `xcd ui screenshot` and `xcd ui record` capture the display the hinge shows. `--system` reads only what SpringBoard shows on that display. With an alert up, it reads only the alert. Nothing comes to the foreground. A device without a hinge is refused with `platform_unsupported`; a fold that fails is `posture_failed`, whose details say what the simulator showed.
- Add `--json` to any command for one JSON object: the tree's elements, or an action's `element`, `x`, `y`, and `tree`.

## Step files

A step file holds several `xcd ui` steps, and `xcd ui steps` runs them in one go.

- **A step** is one line: an `xcd ui` command without the `xcd ui`. The commands are `tap`, `long-press`, `type`, `swipe`, `scroll-to`, `button`, `rotate`, and `wait`, plus `expect`, `pause`, `open`, `preset`, and `from`.
- **Blank lines** are skipped. A line whose first non-blank character is `#` is a comment. A `#` anywhere else is text.
- **Quotes** work as in a shell: single quotes keep everything, double quotes keep everything but `\"` and `\\`, and a backslash outside quotes makes the next character literal. Nothing is expanded: no `$`, no globs, no `~`.
- **A step names an element, never a point or a ref.** A point (`@x,y`) taps whatever is there, and a ref (`e4`, `ref:e4`) belongs to one tree. Use `id:`, `label:`, or `label~`.
- **Refused when the file is read:** points, refs, `swipe --from` and `--to`, the run options (`--tree`, `--json`, `--device`, `--worktree`, `--bundle`), `-h` and `--help`, and any first word that is not a step. The steps command itself takes only `--device`, `--json`, and `--worktree`.
- **A run option's word is refused anywhere in a step line**, even as typed text, since the command would read it as the option.
- **Every problem is listed at once**, with the file and line. The command exits with 2 and `steps_invalid`. Nothing touches the simulator until the file reads cleanly.

### Checks

`expect <target> [condition]` waits until the condition holds, and fails when it does not.

| Condition | Holds when |
|---|---|
| none | The element is on screen. |
| `gone` | No element matches. |
| `value "text"` | The value is exactly the text: `expect <target> value "text"`. |
| `value~"text"` | The value contains the text, in any case. |
| `label "text"` | The label is exactly the text. |
| `enabled`, `disabled` | The element is enabled, or not. |
| `selected`, `unselected` | The element is selected, or not. |

- A text's words are its label. `value` is what a field, a switch, or a slider holds.
- `expect` takes `--role`, `--index`, `--timeout`, and `--system`.
- The default timeout is 5s (2s for an action, 10s for `wait`). Any timeout is cut to 120s.
- A state check needs exactly one match. Two matches fail as ambiguous, even when one is off screen. A covered match is set aside when there are others, and `--index` counts only matches that are not covered. A covered match still in the tree means a `gone` check is not yet met.
- Put a positive `expect` before an `expect … gone`. Without one, `gone` can pass before the app has done what the step before asked (search results gone before the search ran).
- To wait for something to appear or go, use `xcd ui wait` or a `wait` or `expect` step, not `sleep`.
- A failed check is `check_failed` (exit 1), and the message says what the element held. An ambiguous target, an alert, or a lost connection keep the ui commands' own errors.

### Pauses

`pause <duration>` waits that long, then goes on to the next step: `pause 700ms`.

- Write the unit, `ms` or `s`. A bare number is refused.
- A pause is at most 10s. To wait for something to show or go, use `wait` or `expect`.
- **Pause before you touch a view that is still appearing.** A sheet, a full-screen cover, an alert, or a confirmation dialog is in the tree, with its final frames, from the moment it starts to appear. Until it is in place, about half a second on iOS 27.3, every touch is dropped before it reaches the app. A tap sent then is reported done, and the step after it fails. Put `pause 700ms` after the `expect` that sees the view, before the step that touches it.
- A dismissal, a push, and a menu closing take touches at once. They need no pause.
- Single commands need the same wait: run `sleep 0.7` after `xcd ui wait` sees such a view, before you tap it.

### Starting state and routes

- `preset <name>` names a preset from `.xcdev.yml`. It may appear once, before any step.
- `from <path>` must be the first step line (blank and comment lines may come before it). It runs `xcdev/paths/<path>.steps` first.
- **A path** is a file `xcdev/paths/<name>.steps`. A name uses lower case letters, digits, and `-`, with `/` between folders. A path must end with a `wait` or an `expect` that shows it arrived.
- With `preset` or `from`, `xcd ui steps` relaunches the app first, with the preset.
- `open <route> [name=value ...]` goes to a route from `.xcdev.yml`. It takes a route name, never a URL.
- A route that restarts the app (one with a preset, or a launch route) may only be the first step.
- A first-step `open` runs before the other steps. One that restarts the app takes the place of the relaunch, and starts the app with the file's preset.
- An `open` after the first step sends to the running app. When the app is not running, that step fails (`app_crashed`), and the app is not started.
- A route that runs a project script is refused.

### Running

- `xcd ui steps <file>` runs the file. `-` reads the steps from stdin. It takes `--device`, `--json`, and `--worktree`.
- It runs on iOS simulators only for now: a Mac device is refused with `platform_unsupported`.
- It runs every step in one process, on one connection.
- It stops at the first failure. It shows the failing line, the error, the tree, and the path of a screenshot.
- It exits with the failing step's own code.
- A failure is one of `unreachable`, `step_failed`, `check_failed`, or `start_failed`.
- A run of `xcd ui steps` is never a journey pass.

This file signs in and checks the welcome text:

```
# sign in
type "me@example.com" --into id:email
type "hunter2" --into id:password --submit
tap "label:Sign In"
expect id:welcome
expect id:welcome label "Welcome back"
```

## On a Mac

The same loop drives the Mac build of the app, with the app hidden: `xcd run --device mac` starts it with no window on the desktop, and the loop below works on it there; the commands a Mac cannot do are listed in the bullets and refuse with a reason and an alternative. Nothing takes focus or moves the pointer. `xcd launch --device mac --show` starts it visible and in front, for a person who asks to watch: `--show` takes the person's keyboard focus at every launch, so never use it to get past something the hidden app cannot do. The bullets say what to do instead.

- **The tree** is the app's windows, sheets, popovers, and open menus, with frames in each window's own points; the first line says `running (hidden)` or `running (visible)`, the main window's title and size, and the scale. The menu bar is not in it: `xcd ui menu` lists it as paths, the Apple menu first, then the app's own menus.
- **Taps** press the element; a tap on a field focuses it. `@x,y` is refused: clicks posted to a background Mac app do not land, so name the element. A tap on a pop-up button or a menu button (a `popUpButton` or `menuButton` in the tree, such as a menu-style picker) is refused with `platform_unsupported`, since it opens the menu on the person's screen: use `xcd ui menu` for the app's commands, or set the value another way, such as a link with `xcd open`.
- **Typing** focuses the field, then posts the keys to the app; `--clear` empties it first and `--submit` presses Return. A tab in the text acts as the Tab key and moves focus on. `--clear` is the only chord there is: every other ⌘ shortcut is refused. One `ui type` takes at most 2000 characters. A field that will not take focus is `element_not_hittable`.
- **Shortcuts** go through the menu bar: `xcd ui menu "File > Save…"` presses the item; posted ⌘-chords do not reach a background app. A submenu is not an item: name one inside it. Items that act on a window (a SwiftUI `@FocusedValue` command such as Go > Today) read disabled while the app is in the background, whatever the app's state, since macOS gives a window to menu commands only in the app in front; a list with a disabled item says so in a `note:`, and pressing one says so in `next:`. Do the same thing with the window's own control (`xcd ui tree`) or a link. The Apple menu is listed but never pressed (`platform_unsupported`): its items sleep, lock, or restart the Mac, or open System Settings in front.
- **A long-press** is refused with `platform_unsupported`: it would open the element's context menu on the person's screen, hidden app or not, as a menu window that stays there until one of its items is pressed. The message reads "a long-press opens the element's context menu on the person's screen (a visible menu window until one of its items is pressed)", and `next:` says to use `xcd ui menu "<Menu> > <Item>"` for the app's commands.
- **A swipe** scrolls the enclosing scroll area one page (`up` towards the end), through its scroll bar; `--from`/`--to`, `ui button`, and `ui rotate` are refused.
- **Screenshots and recordings** take the app's main window, hidden or covered, through ScreenCaptureKit. They need the Screen Recording permission; macOS reminds the person now and then that the host app can record the screen. A recording is stills at about 5 per second, so motion looks stepped.
- **Windows the app restored** (macOS brings an app back with the windows it had) are all in the tree; the header says `windows: n` when there is more than one. When an identifier appears in more than one window, narrow it with `--index` or close the extra window. A screenshot takes the main window, and after a link can land on an empty twin of it. An app that last quit with no window comes back with none (the tree says `no windows`): open one while it stays hidden from its menus, such as `xcd ui menu "File > New Window"`, or with a link. The `next:` of `ui screenshot` names the app's own New Window item when its menus have one.
- **Permissions** belong to the app that runs xcd (the terminal, the Claude desktop app, an IDE). A missing one fails fast with `permission_missing`, naming the app, the System Settings pane, and the command that asks macOS for it: `xcd doctor --grant-accessibility` or `xcd doctor --grant-screen-recording`. That command puts the system's prompt on the person's screen, opens the pane after 20 s if the switch is still off, and waits up to 60 s for it, so run it only when the user says to, while they are at the Mac. After a Screen Recording grant, the app that runs xcd must be quit and reopened before it counts. `xcd doctor` lists a missing grant too; no other command prompts.
- **A locked screen** refuses every Mac `ui` command except `ui stop`, including `ui screenshot` and `ui record start`: `runner_failed`, "the Mac's screen is locked, so the app's windows cannot be read", `next:` "ask the user to unlock the Mac, then run the command again". Ask the user; nothing else helps.
- **System prompts** the app raises (contacts, photos, automation) belong to the person at the Mac; while one is up, reads fail with `runner_failed` saying so. Ask the user to answer it once.
- **App Nap** is off for an app xcd launches hidden (a `--show` launch adds nothing). An app started some other way while hidden answers slowly, many times slower, so start it with `xcd run` or `xcd launch`.
- **Refs** last across commands as on a simulator, and a relaunch makes them all stale (numbers start again at e1). `xcd ui stop` forgets them; there is no runner to stop.
- **The app's data** is shared under `isolation: shared`, the default for a Mac device: every worktree's build and the user's own copy have the same bundle id, so they read and write the same preferences, container, app groups, and keychain items, and each launch says so in a `note:`. Every launch xcd makes (`xcd run`, `xcd launch`, `xcd open --cold`, and `xcd open` or a link to an app that is not running) while another worktree's build of the app is running is refused with `app_in_use`, naming that worktree: ask the user, or stop it with `xcd terminate` in that worktree. A copy running from anywhere else, such as the user's own from /Applications or Xcode, never blocks a launch.
- **`isolation: suffix`** (`mac: { platform: macOS, isolation: suffix }` in `.xcdev.yml`, the user's decision) gives this worktree a re-signed copy with its own container and preferences; the keychain stays the user's whatever the mode: under the copy the file-based keychain works, and the data protection keychain needs `keychain-access-groups`, which `suffix` refuses; an app that uses app groups is refused too (the copy could not write into the group container), so `shared` is the mode for it. xcd launches the copy from `.xcdev/mac/<App>.app`, its bundle id ending in `.xcd-<worktree>` (the name lowercased, other characters as `-`; two worktrees whose names slug alike, such as `feature_login` and `feature-login`, are refused too, with `app_in_use` while the other's copy runs: rename one), re-signed for this Mac, without the hardened runtime (so its frameworks load under the ad-hoc signature), and makes it again after each build. The post-launch hook and a route script get the copy's `XCD_BUNDLE_ID` and `XCD_APP_PATH`; `xcd context` still shows the build's. The launch note says `isolation: <bundle id>`. Before anything is copied, `suffix` is refused with `config_invalid` for an app that is not signed, whose entitlements need a provisioning profile (the error names them), or that embeds app extensions (including ExtensionKit ones), XPC services, login items, test bundles, or other apps (a framework's own helper app does not count); `isolation: shared` is the way out. `xcd config explain devices.mac.isolation` says the same.
- **The app's files**: `xcd sim container --device mac` prints a sandboxed app's container, `~/Library/Containers/<bundle id>/Data` (the copy's under `suffix`), so `ls "$(xcd sim container --device mac)/Library/Application Support"` lists what the app saved. For an app that is not sandboxed it fails with `usage`, naming its defaults domain and its folders under `~/Library`.
- **The `xcd sim` state commands** (`boot`, `shutdown`, `erase`, `open`, `open-url`, `push`, `privacy`, `appearance`, `text-size`, `status-bar`, `location`, `addmedia`, `pasteboard`, `fold`) are refused on a Mac device with `platform_unsupported`, each naming its reason and the alternative; the shared one reads "device 'mac' is a macOS device and has no simulator", with `next:` pointing to `xcd ui …` after `xcd run --device mac`. `xcd sim screenshot` and `xcd sim record` are `ui screenshot` and `ui record`, and work on the Mac window.

## When something fails

Every failure ends with `next:`. Do what it says first.

| Error | Meaning | What to do |
|---|---|---|
| `element_not_found` | Nothing matched in time, or the app isn't in front. | Read `xcd ui tree`; the error names the closest labels and identifiers. |
| `element_not_hittable` | It exists but is off screen, disabled, or covered. | Scroll it into view, or deal with the alert or keyboard over it. A sheet, dialog, or popover over it: close it with its own close or cancel button. |
| `element_ambiguous` | Several elements matched. | Pick one with `ref:e<N>`, `--index`, or `--role`. |
| `stale_ref` | The newest tree does not list the ref's element, or the element has gone since. | Run `xcd ui tree` and use a ref from it. |
| `wait_timeout` | The element didn't appear (or go) in time. | With a reason, the error says what covers the element or where it is. Without one, it lists what is on screen. Check the app did what you expected. |
| `app_crashed` | The action ended the app. | Read the crash report in the error, fix the crash, then `xcd run`. |
| `runner_failed` | The UI driver (idb's companion) didn't start or stopped answering; when it stopped during an action that had already sent a touch or a key, the message says the action may or may not have happened. On a Mac: the screen is locked, or an Accessibility call timed out (a system prompt may be up). | After an action that may have happened, check with `xcd ui tree` before doing it again. Otherwise `xcd ui stop`, retry, then `xcd doctor`. On a Mac, ask the user to unlock the Mac or answer the prompt. |
| `tool_missing` | idb's companion is not installed on this Mac, or is older than 1.7.8, which xcd needs. | Ask the user to install or upgrade it, as the `next:` says. Do not install it yourself. |
| `permission_missing` | On a Mac, the app that runs xcd lacks Accessibility (or, for screenshots and recordings, Screen Recording). | Follow the `next:`: the user turns the switch on in System Settings, or, at their word, run the `xcd doctor --grant-…` command it names. `xcd doctor` lists the same. |
| `app_in_use` | On a Mac under `isolation: shared`, a launch xcd makes (`xcd run`, `xcd launch`, `xcd open --cold`, or `xcd open` of an app that is not running) found the app running from another worktree; under `isolation: suffix`, from another worktree whose name slugs alike. | Ask the user, or run `xcd terminate --device <name>` in that worktree. `isolation: suffix` gives each worktree its own copy; two worktrees whose names slug alike are refused too: rename one. |
