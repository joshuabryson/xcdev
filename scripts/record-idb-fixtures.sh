#!/bin/bash
# Records idb_companion's answers on each probe screen of the sample app, for the idb driver's translation and backend
# tests: Tests/XcdevKitTests/Fixtures/Idb/<screen>/calls.json and the files it names (see scripts/idb-dump.py).
#   scripts/record-idb-fixtures.sh <copy of Fixtures/SampleApp> [<output folder>]
#   DUO=1 scripts/record-idb-fixtures.sh <copy of Fixtures/SampleApp> [<output folder>]
#   PRESENTED=1 scripts/record-idb-fixtures.sh <copy of Fixtures/SampleApp> [<output folder>]
# The copy is a repository with a .xcdev.yml whose default device is the iPhone 18 Pro (`git init`, a commit,
# `xcd init`). Photos must never have been answered on its clone, or there is no Photos alert to record: use a new
# copy, or run `xcd sim erase` in it first. Run it again whenever the probe screens change.
# The walk drives the probe screens in a fixed order through `${XCD:-xcd} ui ...`, and a keyboard screen comes last.
# With PRESENTED=1 the walk records only the Controls tab's sheet (controls-sheet), app alert (controls-alert) and
# confirmation dialog (controls-dialog), each open, and remakes no other recording.
# With DUO=1 the copy's default device must be an iPhone Duo (iOS 27.1 or later), and the walk records the sample screen
# with the hinge closed (duo-closed) and open (duo-open), turned with `xcd sim fold` of the same build, then the Photos
# alert open (duo-photos-alert-open, so Photos must never have been answered on the Duo's clone either), and the Home
# Screen open (duo-home-open) and closed (duo-home-closed).
# The recordings are made through xcd's own companion for the copy's clone, which the walk's first `ui wait` starts, on
# its known socket in the per-user temporary folder: the script starts and stops no companion of its own, since two
# companions driving one simulator was never tried. IDB_PYTHON names idb-cli's interpreter when it is not where
# Homebrew puts it.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
copy=$(cd "${1:?usage: scripts/record-idb-fixtures.sh <copy of Fixtures/SampleApp> [<output folder>]}" && pwd)
out=${2:-"$root/Tests/XcdevKitTests/Fixtures/Idb"}
mkdir -p "$out"
out=$(cd "$out" && pwd)
xcd=${XCD:-xcd}
python=${IDB_PYTHON:-$(ls -d /opt/homebrew/Cellar/idb-cli/*/libexec/bin/python3 2>/dev/null | tail -n 1)}
[ -x "$python" ] || { echo "no idb-cli interpreter found; set IDB_PYTHON" >&2; exit 1; }
cd "$copy"

# An `xcd ui` command.
ui() {
    "$xcd" ui "$@"
}

sock=
# Sets `sock` to xcd's companion's socket for the copy's booted clone, once the first `ui wait` has started it. It
# starts and stops nothing.
start_companion() {
    udid=$("$xcd" context | sed -n 's/^XCD_UDID=//p')
    [ -n "$udid" ] || { echo "xcd context named no clone" >&2; exit 1; }
    sock="$(getconf DARWIN_USER_TEMP_DIR)xcd-idb-$udid.sock"
    [ -S "$sock" ] || { echo "xcd's companion has no socket at $sock" >&2; exit 1; }
}

# Records idb's answers on the screen as it is now into <name>/. The pause lets the last animation end, so the frames
# are at rest.
record() {
    name=$1
    sleep 1
    "$python" -I "$root/scripts/idb-dump.py" "$name" "$sock" "$out/$name"
}

# Shows a tab: taps its button in the tab bar, then waits for an element of that tab.
tab() {
    ui tap "label:$1" --role button > /dev/null
    ui wait "$2" > /dev/null
}

# Scrolls the Controls tab from its top to its Presented section: two swipes put it where the end of the form puts it.
to_presented() {
    ui swipe up > /dev/null
    ui swipe up > /dev/null
    ui wait id:lastAction > /dev/null
}

# Opens what the button `$1` presents, waits for its element `$2`, records it as `$3`, then closes it with `$4` and
# waits until the closing tap has set the last action to `$5`.
present() {
    ui tap "id:$1" > /dev/null
    ui wait "$2" > /dev/null
    record "$3"
    ui tap "$4" > /dev/null
    ui wait "label:last=$5" > /dev/null
}

"$xcd" run -- -probeScreens > /dev/null
ui wait id:gearButton > /dev/null
start_companion

if [ -n "${DUO:-}" ]; then
    "$xcd" sim fold closed > /dev/null
    ui wait id:gearButton > /dev/null
    record duo-closed
    "$xcd" sim fold open > /dev/null
    ui wait id:gearButton > /dev/null
    record duo-open
    ui tap id:askPhotos > /dev/null
    ui wait --system id:kTCCServicePhotos-deny-button > /dev/null
    record duo-photos-alert-open
    ui tap --system id:kTCCServicePhotos-deny-button > /dev/null
    ui button home > /dev/null
    ui wait --system id:Settings > /dev/null
    record duo-home-open
    "$xcd" sim fold closed > /dev/null
    ui wait --system id:Settings > /dev/null
    record duo-home-closed
    exit 0
fi

if [ -n "${PRESENTED:-}" ]; then
    tab Controls id:nameField
    to_presented
    present showSheet id:sheetTitle controls-sheet id:closeSheet sheet-closed
    present showAlert label:OK controls-alert label:Cancel alert-cancel
    present showDialog label:Keep controls-dialog label:Keep keep
    exit 0
fi

record sample

tab Controls id:nameField
record controls-top
to_presented
record controls-presented

tab Touch id:touchCanvas
record touch

tab Web "label:Web button"
record web

tab Lists id:bigList
record lists

tab Touch id:touchCanvas
ui rotate landscape-left > /dev/null
record touch-landscape-left
ui rotate portrait > /dev/null

tab Sample id:askPhotos
ui tap id:askPhotos > /dev/null
ui wait id:kTCCServicePhotos-deny-button > /dev/null
record photos-alert
ui tap id:kTCCServicePhotos-deny-button > /dev/null

ui button home > /dev/null
record home

# The keyboard, last, so that the screens above stay as the walk leaves them: a new launch, the Controls tab
# at its top, and the name field tapped until the software keyboard's q key is on screen (xcd's clones type without
# auto-capitalization, so an empty name field starts the keyboard unshifted and its letter keys are lowercase).
"$xcd" terminate > /dev/null
"$xcd" launch -- -probeScreens > /dev/null
ui wait id:gearButton > /dev/null
tab Controls id:nameField
ui tap id:nameField > /dev/null
ui wait label:q > /dev/null
record keyboard
