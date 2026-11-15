# See and drive the app's UI

Use this guide to check your work in the running app: read what is on screen, act on it, and confirm what happened. It works on iPhone and iPad simulators running iOS 17 or later, and on Mac apps. Nothing here opens Device Hub (Simulator.app before Xcode 27), takes focus on the Mac, or (but for `--show`) brings a Mac app forward; when a person wants to watch, `xcd sim open` shows them the simulator and `xcd launch --show` the Mac app.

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
| `xcd ui button home\|action\|camera` | Presses a hardware button. `home` works everywhere; the others only on devices that have them. |
| `xcd ui rotate portrait\|landscape-left\|landscape-right\|portrait-upside-down` | Rotates the device. |
| `xcd ui wait <target> [--gone] [--timeout 10s]` | Waits for an element to be on screen, or to be gone. |

An action on an element waits up to `--timeout` (default 2s; 10s for `wait`) for it to exist and be reachable. Every action except `wait` takes `--tree`, which prints the tree as it is afterwards. The app is the one from the last build; `--bundle <id>` picks another, and `--system` acts on the Home Screen.

## Things to know

- **Getting to a screen.** When the project has routes, `xcd open <route>` goes there in one step, and it keeps working when the screens in between change. `xcd open` lists the routes, and `xcd guide deeplinks` explains them.
- **System alerts** (permission prompts) are listed at the end of the tree, marked `system`. While one is up, nothing in the app can be acted on: tap one of the alert's buttons first.
- **The keyboard** covers the lower part of the screen, and an element under it is refused. Scroll the element up with `xcd ui swipe up`, or dismiss the keyboard first: `xcd ui type "" --submit` presses Return, which closes it in most single-line fields (and submits the field), or tap the keyboard's own Return or Done key (`xcd ui tree --all` lists the keys).
- **Off-screen elements** are not in the default tree. `xcd ui tree --all` lists them, marked `offscreen`. Swipe, then read the tree again.
- **Typing** sends key presses to the field that has keyboard focus, with or without a keyboard on screen; the report says `by keyboard`. Only when no keyboard comes up and the simulator can't say what has focus is the text pasted instead, which replaces the device's pasteboard (`by paste`). Check the field's value in the tree afterwards. With nothing focused there is nowhere to type, and the command fails: pass `--into <target>`.
- **A crash** during an action is reported as `app_crashed`, with the crash report when one was written.
- **The driver** is xcd's own agent on iPhone and iPad simulators running iOS 27 or later, and an XCUITest runner on the iPhone Duo and on older runtimes. `--driver runner` chooses XCUITest on any `xcd ui` command (and on `xcd open`, for its arrival check); `--driver agent` where the agent cannot drive is refused with `platform_unsupported`. Only one of them runs for a device: choosing one stops the other, so going back and forth between `--driver runner` and the agent costs a couple of seconds at each switch, and the agent's refs start over each time. The agent does not yet take text outside the US keyboard (accented letters, other scripts, emoji), `rotate`, or the `action` and `camera` buttons, and `xcd sim pasteboard set --image` always uses the runner: use `--driver runner` for those for now.
- **The first `xcd ui` command** starts the driver on your simulator. With the runner, it first builds a small runner once per Xcode (about 30 seconds), and on a brand-new simulator the start can take minutes. Later commands take about a second.
- **`xcd test`** stops the runner and the agent when the test run includes UI tests, since they would drive the same device as the tests. The next `xcd ui` command starts it again. `xcd ui stop` stops both; `--driver agent` or `--driver runner` stops one.
- **Device state** is set with `xcd sim`: `xcd sim open-url <url>`, `xcd sim push --alert <text>`, `xcd sim privacy grant photos`, `xcd sim pasteboard set --text <text>` or `--image <file>`, `xcd sim appearance dark`, `xcd sim text-size accessibility-large` (the Dynamic Type size).
- **Shutting the clone down**: When your work on the device is finished (the change is done, committed, or the investigation is over), run `xcd sim shutdown --all`. A clone nobody has used for 10 minutes shuts itself down; the next command boots it again in about 15 seconds, with the app still installed. `xcd run --idle 1m` for a run that knows its end; `--idle off` while a person is using the clone by hand.
- **The pasteboard while Device Hub is open** is synced with the Mac's clipboard from some tens of seconds after the simulator boots, and from then on the simulator drops text that `xcd sim pasteboard set --text` sends. The command reads the pasteboard back, so it fails with `simulator_failed` and says so; it never reports text that is not there. To get text into a field, use `xcd ui type`. The pasteboard then holds what the person at the Mac copied, so read it with `xcd sim pasteboard get` only for text you put there.
- **The app's files** are in a folder on this Mac: `xcd sim container` prints the path of its data container, so `ls "$(xcd sim container)/Documents"` lists what the app saved.
- **A foldable (iPhone Duo)** opens and closes with `xcd sim fold open|half|closed`; `xcd sim fold --angle <degrees>` sets any angle, though the simulator confirms only 0°, 90°, and 180°, so another angle is reported `unverified`. After an unverified angle the next read may still show the last confirmed posture. `xcd sim fold` alone reports the posture, the active display, and the orientation. `xcd ui rotate` on it goes through the same pose pipeline, since the Duo ignores the runner's rotation; `portrait-upside-down` is not available there. Both wait up to 5 s for the simulator to report the change: `xcd sim fold` says `unverified` when only the display agreed and no hinge line confirmed the angle, and a rotation the simulator does not report fails with `posture_failed`. Nothing comes to the foreground. A device without a hinge is refused with `platform_unsupported`; a route that fails is `posture_failed`, whose details name the step.
- Add `--json` to any command for one JSON object: the tree's elements, or an action's `element`, `x`, `y`, and `tree`.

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
| `element_not_hittable` | It exists but is off screen, disabled, or covered. | Scroll it into view, or deal with the alert or keyboard over it. |
| `element_ambiguous` | Several elements matched. | Pick one with `ref:e<N>`, `--index`, or `--role`. |
| `stale_ref` | The newest tree does not list the ref's element, or the element has gone since. | Run `xcd ui tree` and use a ref from it. |
| `wait_timeout` | The element didn't appear (or go) in time. | The error lists what is on screen. Check the app did what you expected. |
| `app_crashed` | The action ended the app. | Read the crash report in the error, fix the crash, then `xcd run`. |
| `runner_failed` | The runner didn't start or stopped answering. On a Mac: the screen is locked, or an Accessibility call timed out (a system prompt may be up). | `xcd ui stop`, retry, then `xcd doctor`. On a Mac, ask the user to unlock the Mac or answer the prompt. |
| `permission_missing` | On a Mac, the app that runs xcd lacks Accessibility (or, for screenshots and recordings, Screen Recording). | Follow the `next:`: the user turns the switch on in System Settings, or, at their word, run the `xcd doctor --grant-…` command it names. `xcd doctor` lists the same. |
| `app_in_use` | On a Mac under `isolation: shared`, a launch xcd makes (`xcd run`, `xcd launch`, `xcd open --cold`, or `xcd open` of an app that is not running) found the app running from another worktree; under `isolation: suffix`, from another worktree whose name slugs alike. | Ask the user, or run `xcd terminate --device <name>` in that worktree. `isolation: suffix` gives each worktree its own copy; two worktrees whose names slug alike are refused too: rename one. |
