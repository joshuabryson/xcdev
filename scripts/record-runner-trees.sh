#!/bin/bash
# Records the XCUITest runner's tree of each probe screen of the sample app, for the simulator driver's parity checks:
# Tests/IntegrationTests/RunnerTrees/<screen>.json, each the whole `xcd ui tree --all --json` envelope, with the values
# that change from run to run replaced by tokens such as <udid> (see normalize).
#   XCD=<an xcd built before plan 13a> scripts/record-runner-trees.sh <copy of Fixtures/SampleApp> [<output folder>]
# It needs an xcd built before plan 13a, which still drives simulators through the UI runner and takes `--driver`;
# XCD names it. Since plan 13a xcd drives every simulator through idb's companion and has no `--driver`, so this
# script does not work with it, nor with the installed xcd once that is 13a or later. The runner itself goes in plan
# 13b, and these trees can no longer be recorded after that.
# The copy is a git repository with a .xcdev.yml whose default device is the iPhone 18 Pro (`git init`, a commit,
# `xcd init`), driven by that xcd through the runner, which every ui command names. Photos must never have
# been answered on the copy's clone, or there is no Photos alert to record: use a new copy, or run `xcd sim erase` in
# it first. Run it again whenever the probe screens change.
# RECORD_HOOK, when set, is a command run after each tree with the screen's name as its argument, while the screen is
# as recorded; a probe can use it to read the same screen another way.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
xcd=${XCD:?set XCD to an xcd built before plan 13a, which still has the UI runner and --driver (see the header)}
copy=$(cd "${1:?usage: scripts/record-runner-trees.sh <copy of Fixtures/SampleApp> [<output folder>]}" && pwd)
out=${2:-"$root/Tests/IntegrationTests/RunnerTrees"}
mkdir -p "$out"
out=$(cd "$out" && pwd)
cd "$copy"

# Replaces, in place, what changes from run to run or names this Mac's user with a fixed token: the clone's udid, the
# home folder in front of a path in the clone, the status bar clock, and a weekday date such as the Calendar icon's
# value. It edits the text, so the rest of xcd's output stays as xcd wrote it.
normalize() {
    python3 -I - "$1" <<'PY'
import json
import re
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as file:
    text = file.read()
udid = json.loads(text)["data"]["udid"]
text = re.sub(r'"[^"]*/Library/Developer/CoreSimulator/Devices/' + re.escape(udid),
              '"<home>/Library/Developer/CoreSimulator/Devices/<udid>', text)
text = text.replace(udid, "<udid>")
text = re.sub(r'"(label|value)":"\d{1,2}:\d{2}( [AP]M)?"', r'"\1":"<clock>"', text)
days = "Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday"
text = re.sub(r'"(label|value)":"(' + days + r'), [A-Za-z]+ \d{1,2}"', r'"\1":"<date>"', text)
with open(path, "w", encoding="utf-8") as file:
    file.write(text)
PY
}

# An `xcd ui` command through the runner. `--driver` exists only in an xcd built before plan 13a, whose default driver
# of an iOS 27 iPhone was the sim agent, which would record its own trees, and which could not rotate.
ui() {
    "$xcd" ui "$@" --driver runner
}

# Writes the tree of the screen as it is now to <name>.json, and stops unless xcd answered ok. Extra arguments go to
# `xcd ui tree`. The pause lets the last animation end, so the frames are at rest.
record() {
    name=$1
    shift
    sleep 1
    ui tree --all --json "$@" > "$out/$name.json"
    grep -q '"ok":true' "$out/$name.json"
    normalize "$out/$name.json"
    echo "recorded $name"
    if [ -n "${RECORD_HOOK:-}" ]; then
        $RECORD_HOOK "$name"
    fi
}

# Shows a tab: taps its button in the tab bar, then waits for an element of that tab.
tab() {
    ui tap "label:$1" --role button > /dev/null
    ui wait "$2" > /dev/null
}

"$xcd" run -- -probeScreens
ui wait id:gearButton > /dev/null
record sample

tab Controls id:nameField
record controls-top
# One swipe reaches the end of the form today; the second makes sure, so the Presented section sits where the end of
# the form puts it, whatever drives the swipe.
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
