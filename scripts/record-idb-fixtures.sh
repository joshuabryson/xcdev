#!/bin/bash
# Records idb_companion's answers on each probe screen of the sample app, for the idb driver's translation and backend
# tests: Tests/XcdevKitTests/Fixtures/Idb/<screen>/calls.json and the files it names (see scripts/idb-dump.py).
#   scripts/record-idb-fixtures.sh <copy of Fixtures/SampleApp> [<output folder>]
#   DUO=1 scripts/record-idb-fixtures.sh <copy of Fixtures/SampleApp> [<output folder>]
# The copy is set up as scripts/record-runner-trees.sh says (`git init`, a commit, `xcd init`, the iPhone 18 Pro as the
# default device, Photos never answered on its clone). The walk drives the same screens, in the same order, as that
# script, through `${XCD:-xcd} ui … ${XCD_UI_FLAGS:-}`, so each recording is of a screen with a saved runner tree; a
# keyboard screen comes last. Use XCD_UI_FLAGS="--driver runner" with a build that still has the UI runner.
# With DUO=1 the copy's default device must be an iPhone Duo (iOS 27.1 or later), and the walk records the sample screen
# with the hinge closed (duo-closed) and open (duo-open), turned with `xcd sim fold` of the same build.
# One companion serves the copy's clone for the whole walk, on a socket in the per-user temporary folder; it is stopped
# when the script ends. IDB_COMPANION and IDB_PYTHON name the companion and idb-cli's interpreter when they are not
# where Homebrew puts them. RUNNER_OUT, when set, is a folder that also gets the runner's tree of each screen
# (`xcd ui tree --all --json`, as xcd wrote it), to compare the two reads of one screen.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
copy=$(cd "${1:?usage: scripts/record-idb-fixtures.sh <copy of Fixtures/SampleApp> [<output folder>]}" && pwd)
out=${2:-"$root/Tests/XcdevKitTests/Fixtures/Idb"}
mkdir -p "$out"
out=$(cd "$out" && pwd)
xcd=${XCD:-xcd}
companion=${IDB_COMPANION:-$(command -v idb_companion || echo /opt/homebrew/bin/idb_companion)}
python=${IDB_PYTHON:-$(ls -d /opt/homebrew/Cellar/idb-cli/*/libexec/bin/python3 2>/dev/null | tail -n 1)}
[ -x "$companion" ] || { echo "no idb_companion at $companion; set IDB_COMPANION" >&2; exit 1; }
[ -x "$python" ] || { echo "no idb-cli interpreter found; set IDB_PYTHON" >&2; exit 1; }
cd "$copy"

# An `xcd ui` command, with the flags that pick its driver.
ui() {
    # shellcheck disable=SC2086
    "$xcd" ui "$@" ${XCD_UI_FLAGS:-}
}

companion_pid=
sock=
# Starts one companion for the copy's booted clone and waits for its socket, up to 10 s.
start_companion() {
    udid=$("$xcd" context | sed -n 's/^XCD_UDID=//p')
    [ -n "$udid" ] || { echo "xcd context named no clone" >&2; exit 1; }
    sock="$(getconf DARWIN_USER_TEMP_DIR)idb-rec-$udid.sock"
    rm -f "$sock"
    mkdir -p "$copy/.xcdev"
    "$companion" --udid "$udid" --grpc-domain-sock "$sock" --terminate-offline true --idle-shutdown-time 900 \
        --log-file-path "$copy/.xcdev/idb-companion.log" --log-level info > /dev/null 2>&1 &
    companion_pid=$!
    for _ in $(seq 1 100); do
        [ -S "$sock" ] && return 0
        sleep 0.1
    done
    echo "idb_companion did not open $sock within 10 s; see $copy/.xcdev/idb-companion.log" >&2
    exit 1
}

stop_companion() {
    if [ -n "$companion_pid" ]; then
        kill "$companion_pid" 2> /dev/null || true
        wait "$companion_pid" 2> /dev/null || true
    fi
    [ -z "$sock" ] || rm -f "$sock"
}
trap stop_companion EXIT

# Records idb's answers on the screen as it is now into <name>/. Extra arguments go to the runner's tree when RUNNER_OUT
# is set. The pause lets the last animation end, so the frames are at rest.
record() {
    name=$1
    shift
    sleep 1
    "$python" -I "$root/scripts/idb-dump.py" "$name" "$sock" "$out/$name"
    if [ -n "${RUNNER_OUT:-}" ]; then
        mkdir -p "$RUNNER_OUT"
        ui tree --all --json "$@" > "$RUNNER_OUT/$name.json"
    fi
}

# Shows a tab: taps its button in the tab bar, then waits for an element of that tab.
tab() {
    ui tap "label:$1" --role button > /dev/null
    ui wait "$2" > /dev/null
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
    "$xcd" sim fold closed > /dev/null
    exit 0
fi

record sample

tab Controls id:nameField
record controls-top
# As in scripts/record-runner-trees.sh: two swipes put the Presented section where the end of the form puts it.
ui swipe up > /dev/null
ui swipe up > /dev/null
ui wait id:lastAction > /dev/null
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
record home --system

# The keyboard, last, so that the screens above stay as the runner's walk leaves them: a new launch, the Controls tab
# at its top, and the name field tapped until the software keyboard's Q key is on screen (an empty name field starts
# the keyboard shifted, so its letter keys are capitals).
"$xcd" terminate > /dev/null
"$xcd" launch -- -probeScreens > /dev/null
ui wait id:gearButton > /dev/null
tab Controls id:nameField
ui tap id:nameField > /dev/null
ui wait label:Q > /dev/null
record keyboard
