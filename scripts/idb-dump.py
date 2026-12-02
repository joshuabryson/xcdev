"""Records idb_companion's answers for the screen on a simulator now, for the idb driver's translation and backend tests.

    <idb-cli's python> -I scripts/idb-dump.py <screen> <socket> <out folder>

Run with idb-cli's own interpreter (/opt/homebrew/Cellar/idb-cli/<version>/libexec/bin/python3), which has grpclib and
idb.grpc; it is never part of the build. scripts/record-idb-fixtures.sh runs it once per screen. Every call goes over
one connection to the companion serving <socket>. The out folder is emptied, then gets calls.json, an array of
    {"call": "accessibility_info" | "describe" | "list_apps" | "get_orientation",
     "request": <the request as protobuf JSON>, "file": "<name>.ax.json" | "<name>.pb.json"}
and each file it names: an accessibility read's file is the reply's `json` string as the companion wrote it, any other
call's file is the whole reply as protobuf JSON. The clone's udid is replaced by <udid>, and this Mac's home folder by
<home>, in every file. Exits non-zero, naming the call, on any error, except a point read that finds no element, which
is left out (see Recorder.points).

The reads (backend AX_CORESIMULATOR and client CLIENT_TYPE_XCTEST unless named):
    full             NESTED, the default keys plus `placeholder`: everything idb says about each element
    complete         COMPLETE, the lookup keys: the read the driver makes, with its provenance and screen
    lookup           NESTED, the lookup keys
    front            COMPLETE, the key `pid` only: the cheapest read that names the front app
    point-<n>        COMPLETE, the lookup keys, at the centre of each of up to 12 named elements of `complete`
    web-bridge       (web only) COMPLETE, the lookup keys, backend AXBRIDGE_PERSISTENT with no client: the page
    web-point-<n>    (web only) as point-<n>, at the centre of each element of the page
    live             (the Duo's SpringBoard screens only) COMPLETE, the lookup keys, with no client: the tree
                     SpringBoard builds live, which xcd reads on a foldable in place of the one it stored
The Duo's SpringBoard screens (duo-home-*, duo-photos-alert-*) have no point reads: xcd never makes one of SpringBoard,
and on the open Duo they miss.
"""

import asyncio
import json
import os
import sys

from google.protobuf import json_format
from grpclib.client import Channel
from idb.grpc.idb_grpc import CompanionServiceStub
from idb.grpc.idb_pb2 import (
    AccessibilityInfoRequest,
    GetOrientationRequest,
    ListAppsRequest,
    Point,
    TargetDescriptionRequest,
)

R = AccessibilityInfoRequest

# The companion's default key set (an empty `keys`), in the order it is asked for here.
DEFAULT_KEYS = ["AXLabel", "AXFrame", "AXValue", "AXUniqueId", "type", "role", "subrole", "role_description", "title",
                "help", "custom_actions", "content_required", "enabled", "frame", "traits", "pid"]
FULL_KEYS = DEFAULT_KEYS + ["placeholder"]
# Everything xcd's tree takes from an element, the placeholder among them.
LOOKUP_KEYS = ["AXLabel", "AXUniqueId", "AXValue", "placeholder", "frame", "type", "subrole", "enabled", "traits", "pid"]
FRONT_KEYS = ["pid"]
# The Duo's screens with SpringBoard in front.
DUO_SPRINGBOARD = ("duo-home", "duo-photos-alert")
MAX_POINTS = 12


def read_request(fmt, keys, point=None, backend=R.AX_CORESIMULATOR, client=R.CLIENT_TYPE_XCTEST):
    request = R(format=fmt, backend=backend, client_type=client)
    request.keys.extend(keys)
    if point is not None:
        request.point.CopyFrom(Point(x=point[0], y=point[1]))
    return request


def elements(document):
    """Every element of a read, depth first: a NESTED read is a list of roots, a COMPLETE one holds them in `elements`."""
    roots = document["elements"] if isinstance(document, dict) and "elements" in document else document
    out = []

    def walk(node):
        out.append(node)
        for child in node.get("children") or []:
            walk(child)

    for root in roots if isinstance(roots, list) else [roots]:
        walk(root)
    return out


def centre(element, screen):
    """The centre of an element's frame, or None when it has no size or its centre is off the screen."""
    frame = element.get("frame") or {}
    width, height = frame.get("width") or 0, frame.get("height") or 0
    if width <= 0 or height <= 0:
        return None
    x, y = frame["x"] + width / 2, frame["y"] + height / 2
    if not (0 <= x < screen["width"] and 0 <= y < screen["height"]):
        return None
    return round(x, 3), round(y, 3)


def is_scroll_bar(element):
    # A scroll bar is hidden while nothing scrolls, and a point read there finds no element.
    return "scroll bar" in (element.get("label") or "")


def named_points(document, screen, only=None):
    """Centres of the named elements, in the order they are tried: leaves before containers, identified before
    labelled, otherwise in the read's order, each name and each centre once."""
    candidates = [e for e in elements(document) if (e.get("identifier") or e.get("label")) and not is_scroll_bar(e)]
    if only is not None:
        candidates = [e for e in candidates if only(e)]
    candidates.sort(key=lambda e: (1 if e.get("children") else 0, 0 if e.get("identifier") else 1))
    points, names = [], []
    for element in candidates:
        point = centre(element, screen)
        name = (element.get("identifier"), element.get("label"))
        if point is not None and point not in points and name not in names:
            points.append(point)
            names.append(name)
    return points


class Recorder:
    def __init__(self, stub, out):
        self.stub = stub
        self.out = out
        self.udid = None
        self.calls = []

    def write(self, name, text):
        if self.udid:
            text = text.replace(self.udid, "<udid>")
        # A path into the clone's folder (an image's identifier in the Photos alert, say) starts with this Mac's home
        # folder; the companion writes its slashes as \/.
        home = os.path.expanduser("~")
        text = text.replace(home.replace("/", "\\/") + "\\/", "<home>\\/").replace(home + "/", "<home>/")
        with open(os.path.join(self.out, name), "w", encoding="utf-8") as file:
            file.write(text)

    def entry(self, call, request, file):
        self.calls.append({"call": call, "request": json_format.MessageToDict(request), "file": file})

    async def read(self, name, request):
        try:
            reply = await self.stub.accessibility_info(request)
        except Exception as error:  # noqa: BLE001
            raise SystemExit(f"idb-dump: accessibility_info {name} failed: {error}")
        self.write(f"{name}.ax.json", reply.json)
        self.entry("accessibility_info", request, f"{name}.ax.json")
        return json.loads(reply.json)

    async def points(self, prefix, points, limit=MAX_POINTS):
        """A point read at each point in turn, recorded as <prefix>-1, -2, …, until `limit` are recorded. A point where
        the companion finds no element (a status bar item under an alert, say) answers with an error, which calls.json
        has no place for, so it is left out and named on stderr."""
        recorded = 0
        for point in points:
            if limit is not None and recorded == limit:
                break
            request = read_request(R.COMPLETE, LOOKUP_KEYS, point=point)
            try:
                reply = await self.stub.accessibility_info(request)
            except Exception as error:  # noqa: BLE001
                if "No accessibility element at" in str(error):
                    print(f"idb-dump: {prefix} at {point}: no element there, left out", file=sys.stderr)
                    continue
                raise SystemExit(f"idb-dump: accessibility_info {prefix} at {point} failed: {error}")
            recorded += 1
            name = f"{prefix}-{recorded}"
            self.write(f"{name}.ax.json", reply.json)
            self.entry("accessibility_info", request, f"{name}.ax.json")

    async def call(self, call, name, request):
        try:
            reply = await getattr(self.stub, call)(request)
        except Exception as error:  # noqa: BLE001
            raise SystemExit(f"idb-dump: {call} {name} failed: {error}")
        self.write(f"{name}.pb.json", json_format.MessageToJson(reply, indent=1) + "\n")
        self.entry(call, request, f"{name}.pb.json")
        return reply


async def record(screen, socket, out):
    channel = Channel(path=socket)
    stub = CompanionServiceStub(channel)
    recorder = Recorder(stub, out)
    try:
        # describe first: it names the udid that every file then hides.
        description = await stub.describe(TargetDescriptionRequest())
        recorder.udid = description.target_description.udid or None
        await recorder.read("full", read_request(R.NESTED, FULL_KEYS))
        complete = await recorder.read("complete", read_request(R.COMPLETE, LOOKUP_KEYS))
        await recorder.read("lookup", read_request(R.NESTED, LOOKUP_KEYS))
        await recorder.read("front", read_request(R.COMPLETE, FRONT_KEYS))
        await recorder.call("describe", "describe", TargetDescriptionRequest())
        await recorder.call("list_apps", "list-apps", ListAppsRequest())
        await recorder.call("get_orientation", "orientation", GetOrientationRequest())
        screen_size = complete["screen"]
        if screen.startswith(DUO_SPRINGBOARD):
            await recorder.read("live", read_request(R.COMPLETE, LOOKUP_KEYS, client=R.CLIENT_TYPE_UNSPECIFIED))
        else:
            await recorder.points("point", named_points(complete, screen_size))
        if screen == "web":
            bridge = await recorder.read("web-bridge", read_request(
                R.COMPLETE, LOOKUP_KEYS, backend=R.AXBRIDGE_PERSISTENT, client=R.CLIENT_TYPE_UNSPECIFIED))
            web = named_points(bridge, screen_size, only=lambda e: "WebContent" in (e.get("traits") or []))
            if not web:
                raise SystemExit("idb-dump: the bridge read holds no web content")
            await recorder.points("web-point", web, limit=None)
    finally:
        channel.close()
    recorder.write("calls.json", json.dumps(recorder.calls, indent=1) + "\n")
    return len(recorder.calls)


def main():
    if len(sys.argv) != 4:
        raise SystemExit("usage: idb-dump.py <screen> <socket> <out folder>")
    screen, socket, out = sys.argv[1:]
    os.makedirs(out, exist_ok=True)
    for name in os.listdir(out):
        if name.endswith(".json"):
            os.remove(os.path.join(out, name))
    count = asyncio.run(record(screen, socket, out))
    print(f"recorded {screen}: {count} calls")


if __name__ == "__main__":
    main()
