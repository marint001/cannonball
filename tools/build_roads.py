"""Turn the OpenStreetMap extract into road geometry the game can stream.

Usage: python tools/build_roads.py [--keep-routes]
--keep-routes reuses the routes found last time, which is quicker when only geometry changed.
Reads  data/raw/cambodia.osm.pbf, data/road_defaults.json, data/road_overrides.json
Writes data/world/index.json, data/world/map.json, data/world/tiles/*.json, data/routes/*.json

Coordinates: metres from the origin, +x east, +z south, +y up.
Map data (c) OpenStreetMap contributors, ODbL 1.0.
"""
import heapq
import json
import math
import os
import pickle
import random
import shutil
import sys
import time
from collections import Counter, defaultdict
from pathlib import Path

from osm_pbf import read_nodes, read_ways
from road_outline import BLOCK, LEVEL, NARROW_GAP, PARALLEL, field, trace

ROOT = Path(__file__).resolve().parent.parent
DATA = ROOT / "data"
PBF = DATA / "raw" / "cambodia.osm.pbf"

ORIGIN = (11.55640, 104.92820)  # Independence Monument, the public start point
SIHANOUKVILLE = (10.6096, 103.5297)  # Golden Lions roundabout
AREA = (11.38, 104.68, 11.70, 105.06)  # south, west, north, east
URBAN_RADIUS = 9000.0  # kerbs, pavements and street lights inside this distance
TILE = 1000.0

MAIN = {"motorway", "trunk", "primary", "secondary"}
DRIVABLE = MAIN | {c + "_link" for c in MAIN} | {
    "tertiary", "tertiary_link", "unclassified", "residential", "living_street", "service", "road"}
CONNECTOR_MAX = 80.0  # short links between main roads, such as median openings

CLEARANCE = 6.5  # deck height over a road below
GRADE = 0.055  # steepest ramp
TUNNEL_DEPTH = 5.4  # road surface below ground where a tunnel passes under something
TUNNEL_GRADE = 0.075
OPEN, ROOFED = 1, 2  # parts of a road below ground

OUTWARD = -1  # traced edges have the road on their right in map axes

# Strip kinds, shared with scripts/world/tile_builder.gd
WHITE, WHITE_DASH, YELLOW, YELLOW_DASH, PARAPET, DECK, SHOULDER, WALL, TUNNEL = range(9)
# Kinds of strips whose width varies
KERB, PAVEMENT, MEDIAN, ASPHALT = range(4)
PAVEMENT_WIDTH = 2.6
KERB_WIDTH = 0.25


# --- projection -------------------------------------------------------------

class Projection:
    """Transverse Mercator centred on the origin (WGS84, Krueger series)."""

    def __init__(self, lat0, lon0):
        f = 1 / 298.257223563
        n = f / (2 - f)
        self.e = math.sqrt(f * (2 - f))
        self.A = 6378137.0 / (1 + n) * (1 + n * n / 4 + n ** 4 / 64)
        self.alpha = (n / 2 - 2 * n * n / 3 + 5 * n ** 3 / 16,
                      13 * n * n / 48 - 3 * n ** 3 / 5, 61 * n ** 3 / 240)
        self.lon0 = math.radians(lon0)
        self.north0 = 0.0
        self.north0 = self(lat0, lon0)[1]

    def __call__(self, lat, lon):
        lat, dlon = math.radians(lat), math.radians(lon) - self.lon0
        s = math.sin(lat)
        t = math.sinh(math.atanh(s) - self.e * math.atanh(self.e * s))
        xi = math.atan2(t, math.cos(dlon))
        eta = math.atanh(math.sin(dlon) / math.sqrt(1 + t * t))
        x, y = eta, xi
        for j, a in enumerate(self.alpha, 1):
            x += a * math.cos(2 * j * xi) * math.sinh(2 * j * eta)
            y += a * math.sin(2 * j * xi) * math.cosh(2 * j * eta)
        return self.A * x, -(self.A * y) - self.north0


# --- small helpers ----------------------------------------------------------

def dist(a, b):
    return math.hypot(a[0] - b[0], a[1] - b[1])


def unit(a, b):
    d = dist(a, b) or 1.0
    return (b[0] - a[0]) / d, (b[1] - a[1]) / d


def number(text):
    try:
        return float(str(text).split(";")[0].replace("m", "").strip())
    except ValueError:
        return None


def smooth(t):
    t = min(1.0, max(0.0, t))
    return t * t * (3 - 2 * t)


def crossing_point(p, q, r, s):
    """Fraction along pq where it crosses rs, or None."""
    ax, ay, bx, by = q[0] - p[0], q[1] - p[1], s[0] - r[0], s[1] - r[1]
    den = ax * by - ay * bx
    if abs(den) < 1e-9:
        return None
    cx, cy = r[0] - p[0], r[1] - p[1]
    t, u = (cx * by - cy * bx) / den, (cx * ay - cy * ax) / den
    return t if 0 < t < 1 and 0 < u < 1 else None


class Grid:
    def __init__(self, size):
        self.size, self.cells = size, defaultdict(list)

    def add_segment(self, a, b, pad, item):
        s = self.size
        for i in range(int((min(a[0], b[0]) - pad) // s), int((max(a[0], b[0]) + pad) // s) + 1):
            for j in range(int((min(a[1], b[1]) - pad) // s), int((max(a[1], b[1]) + pad) // s) + 1):
                self.cells[i, j].append(item)

    def at(self, x, z):
        return self.cells.get((int(x // self.size), int(z // self.size)), ())


class Way:
    __slots__ = ("id", "tags", "nodes", "cls", "link", "oneway", "lanes", "lane_w", "hw", "surface",
                 "speed", "bridge", "layer", "kerb", "index", "samples", "roundabout", "room", "kin", "group", "open", "medians", "meets", "spots", "splits", "pit")

    def __init__(self, wid, tags, nodes):
        self.id, self.tags, self.nodes = wid, tags, nodes
        h = tags["highway"]
        self.link = h.endswith("_link")
        self.cls = h.removesuffix("_link")
        self.roundabout = tags.get("junction") in ("roundabout", "circular")
        self.oneway = tags.get("oneway") in ("yes", "1", "-1") or self.roundabout or h == "motorway"
        if tags.get("oneway") == "no":
            self.oneway = False
        if tags.get("oneway") == "-1":
            self.nodes = nodes[::-1]
        self.bridge = tags.get("bridge", "no") != "no"
        self.layer = int(number(tags.get("layer", 0)) or 0)


def inherit_lanes(chosen):
    """Where OSM has no lane count, copy it from the same road before or after this piece."""
    known = {w.id: int(number(w.tags["lanes"])) for w in chosen
             if number(w.tags.get("lanes")) and 1 <= number(w.tags["lanes"]) <= 10}
    ends = defaultdict(list)
    for w in chosen:
        for n in {w.nodes[0], w.nodes[-1]}:
            ends[n].append(w)
    found = {}
    for _ in range(6):
        fresh = {}
        for w in chosen:
            if w.id in known or w.link or w.cls not in MAIN or w.roundabout:
                continue
            hints = []
            for n in (w.nodes[0], w.nodes[-1]):
                near = [o for o in ends[n] if o is not w and o.id in known and not o.link
                        and not o.roundabout and o.cls == w.cls
                        and (o.tags.get("name") == w.tags.get("name") or not w.tags.get("name"))]
                same = [known[o.id] for o in near if o.oneway == w.oneway]
                pair = [known[o.id] for o in near if o.oneway]
                if same:
                    hints.append(max(same))
                elif not w.oneway and len(pair) == 2:  # a divided road joining into one
                    hints.append(sum(pair))
            if hints:
                fresh[w.id] = min(hints)
        known.update(fresh)
        found.update(fresh)
    return found


def estimate(way, defaults, override):
    base = defaults["classes"].get(way.cls, defaults["classes"]["other"])
    d = {**base, **defaults["link"]} if way.link else base
    lanes = override.get("lanes") or number(way.tags.get("lanes"))
    if not lanes or lanes > 10:
        lanes = d["lanes"][1 if way.oneway else 0]
    way.lanes = max(1, int(lanes))
    way.lane_w = d["lane_width"]
    width = override.get("width") or number(way.tags.get("width"))
    # Some widths in OSM describe the whole corridor, not this carriageway.
    if width and 2.5 <= width / way.lanes <= 5.0:
        way.lane_w = min(way.lane_w, (width - 0.5) / way.lanes)
        way.hw = width / 2
    else:
        way.hw = way.lanes * way.lane_w / 2 + d["shoulder"]
    s = override.get("surface") or way.tags.get("surface") or d["surface"]
    way.surface = ("concrete" if s.startswith("concrete") else
                   "dirt" if s in ("unpaved", "compacted", "dirt", "gravel", "ground", "earth") else "asphalt")
    way.speed = int(override.get("speed") or number(way.tags.get("maxspeed")) or d["speed"])


# --- routes -----------------------------------------------------------------

SPEEDS = {"motorway": 100, "trunk": 80, "primary": 60, "secondary": 50, "tertiary": 40}


def find_route(ways, xy, start, goal, use_motorway):
    graph = defaultdict(list)
    for w in ways:
        if w.cls == "motorway" and not use_motorway:
            continue
        if w.tags.get("access") in ("no", "private") or w.cls == "service":
            continue
        speed = (number(w.tags.get("maxspeed")) or SPEEDS.get(w.cls, 25)) / 3.6
        if w.cls == "motorway":
            speed = 200 / 3.6  # make this route take the expressway
        elif not use_motorway and w.tags.get("ref") == "4":
            speed = 120 / 3.6  # and this one stay on National Road 4
        for a, b in zip(w.nodes, w.nodes[1:]):
            d = dist(xy[a], xy[b])
            graph[a].append((b, d / speed, d, w))
            if not w.oneway:
                graph[b].append((a, d / speed, d, w))
    major = {n for w in ways if w.cls in MAIN and not w.link and w.cls != "motorway" for n in w.nodes}
    a = min(major, key=lambda n: dist(xy[n], start))
    b = min(major, key=lambda n: dist(xy[n], goal))
    best, prev, heap, done = {a: 0.0}, {}, [(0.0, a)], set()
    while heap:
        t, n = heapq.heappop(heap)
        if n in done:
            continue
        done.add(n)
        if n == b:
            break
        for m, cost, d, w in graph[n]:
            if t + cost < best.get(m, 1e18):
                best[m] = t + cost
                prev[m] = (n, d, w)
                heapq.heappush(heap, (t + cost, m))
    if b not in prev:
        sys.exit("No route found")
    path, used, km = [b], [], Counter()
    while path[-1] != a:
        n, d, w = prev[path[-1]]
        km[w.tags.get("ref") or w.tags.get("name:en") or w.cls] += d / 1000
        used.append(w)
        path.append(n)
    return path[::-1], used[::-1], km


# --- main steps -------------------------------------------------------------

def load():
    """Read the extract, or a cached copy of what was read from it last time."""
    cache = PBF.with_suffix(".cache")
    key = (PBF.stat().st_mtime, ORIGIN, sorted(DRIVABLE))
    saved = pickle.loads(cache.read_bytes()) if cache.exists() else (None, None)
    if saved[0] == key:
        raw, xy, coords, node_tags = saved[1]
    else:
        raw = read_ways(PBF, lambda t: t.get("highway") in DRIVABLE and t.get("area") != "yes")
        coords, node_tags = read_nodes(PBF, {n for w in raw for n in w[2]}, "highway")
        project = Projection(*ORIGIN)
        xy = {n: project(*c) for n, c in coords.items()}
        cache.write_bytes(pickle.dumps((key, (raw, xy, coords, node_tags)), protocol=5))
    ways = []
    for wid, tags, nodes in raw:
        nodes = [n for i, n in enumerate(nodes) if n in xy and (i == 0 or n != nodes[i - 1])]
        if len(nodes) > 1:
            ways.append(Way(wid, tags, nodes))
    return ways, xy, coords, node_tags, Projection(*ORIGIN)


def select(ways, xy, coords, routes, overrides):
    s, w0, n0, e = AREA

    def inside(way):
        return any(s < coords[n][0] < n0 and w0 < coords[n][1] < e for n in way.nodes)

    local = [w for w in ways if inside(w)]
    keep = {w.id for w in local if w.cls in MAIN}
    keep |= {w.id for used in routes for w in used if inside(w)}
    main_nodes = {n for w in local if w.id in keep for n in w.nodes}
    for w in local:
        length = sum(dist(xy[a], xy[b]) for a, b in zip(w.nodes, w.nodes[1:]))
        if (w.id not in keep and length < CONNECTOR_MAX and w.oneway
                and w.nodes[0] in main_nodes and w.nodes[-1] in main_nodes):
            keep.add(w.id)
        o = overrides.get(str(w.id), {})
        if o.get("include"):
            keep.add(w.id)
        if o.get("skip"):
            keep.discard(w.id)
    return [w for w in local if w.id in keep], local


def fit_dual_carriageways(chosen, xy):
    """Narrow one-way roads whose estimated width would overlap the opposite side."""
    grid = Grid(50.0)
    for w in chosen:
        if w.oneway and not w.roundabout and not w.link:
            for a, b in zip(w.nodes, w.nodes[1:]):
                grid.add_segment(xy[a], xy[b], 25, (xy[a], xy[b], w))
    narrowed = 0
    for w in chosen:
        if not w.oneway or w.roundabout or w.link:
            continue
        gaps = []
        for a, b in zip(w.nodes, w.nodes[1:]):
            p, q = xy[a], xy[b]
            u, length = unit(p, q), dist(p, q)
            for k in range(max(1, int(length // 20))):
                t = (k + 0.5) / max(1, int(length // 20))
                x, z = p[0] + (q[0] - p[0]) * t, p[1] + (q[1] - p[1]) * t
                near = None
                for r, s, o in grid.at(x, z):
                    v, sl = unit(r, s), dist(r, s)
                    if o is w or u[0] * v[0] + u[1] * v[1] > -0.94:
                        continue
                    along = (x - r[0]) * v[0] + (z - r[1]) * v[1]
                    if -5 < along < sl + 5:
                        d = abs((x - r[0]) * v[1] - (z - r[1]) * v[0])
                        if near is None or d < near[0]:
                            near = (d, o)
                if near:
                    gaps.append((near[0] - 0.6) * w.hw / (w.hw + near[1].hw))
        if gaps:
            gaps.sort()
            room = gaps[len(gaps) // 5]
            if room < w.hw:
                w.room = room
                narrowed += 1
    for w in chosen:
        room = getattr(w, "room", None)
        if room:
            w.hw = max(room, w.lanes * 2.7 / 2)
            w.lane_w = min(w.lane_w, (2 * w.hw - 0.5) / w.lanes)
    return narrowed


def add_heights(chosen, local, xy):
    """Return {node: {source: distance}}, sources. Bridge ramps follow the road network."""
    ids = {w.id for w in chosen}
    grid = Grid(100.0)
    for w in local:
        if w.cls == "service":
            continue
        for a, b in zip(w.nodes, w.nodes[1:]):
            grid.add_segment(xy[a], xy[b], 0, (a, b, w))
    sources, fresh = [], -1
    bridges = [w for w in chosen if w.bridge]
    for w in bridges:
        nodes = [w.nodes[0]]
        for a, b in zip(w.nodes, w.nodes[1:]):
            hits, seen = [], set()
            s = grid.size
            for i in range(int(min(xy[a][0], xy[b][0]) // s), int(max(xy[a][0], xy[b][0]) // s) + 1):
                for j in range(int(min(xy[a][1], xy[b][1]) // s), int(max(xy[a][1], xy[b][1]) // s) + 1):
                    for c, d, o in grid.cells.get((i, j), ()):
                        if o is w or (c, d) in seen or {a, b} & {c, d} or o.layer >= max(1, w.layer):
                            continue
                        seen.add((c, d))
                        t = crossing_point(xy[a], xy[b], xy[c], xy[d])
                        if t is not None:
                            hits.append((t, max(1, w.layer)))
            for t, layer in sorted(hits):
                xy[fresh] = tuple(xy[a][k] + (xy[b][k] - xy[a][k]) * t for k in (0, 1))
                sources.append((fresh, CLEARANCE * layer, 14.0))
                nodes.append(fresh)
                fresh -= 1
            nodes.append(b)
        w.nodes = nodes
    # Long spans without a road below (rivers, canals) rise towards the middle.
    by_node = defaultdict(list)
    for w in bridges:
        for n in (w.nodes[0], w.nodes[-1]):
            by_node[n].append(w)
    left = set(bridges)
    while left:
        group, stack = [], [left.pop()]
        while stack:
            w = stack.pop()
            group.append(w)
            for n in (w.nodes[0], w.nodes[-1]):
                for o in by_node[n]:
                    if o in left:
                        left.discard(o)
                        stack.append(o)
        edges = defaultdict(list)
        for w in group:
            for a, b in zip(w.nodes, w.nodes[1:]):
                edges[a].append((b, dist(xy[a], xy[b])))
                edges[b].append((a, dist(xy[a], xy[b])))
        d0 = dijkstra(edges, group[0].nodes[0], 1e9)
        d1 = dijkstra(edges, max(d0, key=d0.get), 1e9)
        length = max(d1.values())
        top = min(9.0, length / 2 * 0.036)
        if top < 0.4:
            continue
        middle = min(d1, key=lambda n: abs(d1[n] - length / 2))
        sources.append((middle, top, max(2.0, length / 2 - 1.5 * top / GRADE)))
    edges = defaultdict(list)
    for w in chosen:
        for a, b in zip(w.nodes, w.nodes[1:]):
            d = dist(xy[a], xy[b])
            edges[a].append((b, d))
            edges[b].append((a, d))
    reach = defaultdict(dict)
    for i, (node, top, flat) in enumerate(sources):
        for n, d in dijkstra(edges, node, flat + 1.5 * top / GRADE).items():
            reach[n][i] = d
    return reach, sources, ids


def dijkstra(edges, start, limit):
    best, heap, order = {start: 0.0}, [(0.0, 0, start)], 1
    while heap:
        d, _, n = heapq.heappop(heap)
        if d > best[n]:
            continue
        for m, c in edges[n]:
            if d + c <= limit and d + c < best.get(m, 1e18):
                best[m] = d + c
                heapq.heappush(heap, (d + c, order, m))
                order += 1
    return best


def height_between(reach, sources, a, b, s, length):
    h, ra, rb = 0.0, reach.get(a, {}), reach.get(b, {})
    for i in ra.keys() | rb.keys():
        d = min(ra.get(i, 1e9) + s, rb.get(i, 1e9) + length - s)
        _, top, flat = sources[i]
        h = max(h, top * smooth(1 - (d - flat) / (1.5 * top / GRADE)))
    return h


def continuations(chosen, xy):
    """For each way end, the point that best continues it, and that road if both agree."""
    arms = defaultdict(list)
    for w in chosen:
        last = len(w.nodes) - 1
        for i, n in enumerate(w.nodes):
            if i > 0:
                arms[n].append((w, i, -1))
            if i < last:
                arms[n].append((w, i, 1))
    choice = {}
    for n, items in arms.items():
        for w, i, step in items:
            if (i == 0 and step == 1) or (i == len(w.nodes) - 1 and step == -1):
                u, best = unit(xy[n], xy[w.nodes[i + step]]), None
                for o, j, st in items:
                    if o is w and j == i:
                        continue
                    v = unit(xy[n], xy[o.nodes[j + st]])
                    c = u[0] * v[0] + u[1] * v[1]
                    if w.oneway and o.oneway and st != -step:
                        continue
                    if c < -0.64 and (best is None or c < best[0]):
                        best = (c, o, j, st)
                if best:
                    choice[w.id, step] = (best[1], best[1].nodes[best[2] + best[3]], best[2], best[3])
    return choice, arms


def mutual(choice, w, step):
    c = choice.get((w.id, step))
    if c:
        back = choice.get((c[0].id, c[3]))
        if back and back[0] is w and c[0].oneway == w.oneway:
            return c[0]
    return None


def make_samples(chosen, xy, reach, sources, choice):
    """Smooth each centreline and store samples (x, y, z, normal x, normal z, half width, distance)."""
    for w in chosen:
        closed = w.nodes[0] == w.nodes[-1]
        head = xy[w.nodes[-2]] if closed else xy[choice[w.id, 1][1]] if (w.id, 1) in choice else None
        tail = xy[w.nodes[1]] if closed else xy[choice[w.id, -1][1]] if (w.id, -1) in choice else None
        # Extra points near the ends of long segments keep curves local to the bend.
        pts = []
        for a, b in zip(w.nodes, w.nodes[1:]):
            length = dist(xy[a], xy[b])
            cuts = [0.0] + ([12.0, length - 12.0] if length > 40 else [])
            for s in cuts:
                t = s / length
                pts.append((xy[a][0] + (xy[b][0] - xy[a][0]) * t, xy[a][1] + (xy[b][1] - xy[a][1]) * t,
                            height_between(reach, sources, a, b, s, length), a, b, s, length))
        z = w.nodes[-1]
        pts.append((*xy[z], height_between(reach, sources, w.nodes[-2], z, pts[-1][6], pts[-1][6]), 0, 0, 0, 0))

        def ghost(p, towards, inner):
            if towards is None:
                return 2 * p[0] - inner[0], 2 * p[1] - inner[1]
            d = min(1.0, 12.0 / (dist(p, towards) or 1))
            return p[0] + (towards[0] - p[0]) * d, p[1] + (towards[1] - p[1]) * d

        line = [ghost(pts[0], head, pts[1])] + pts + [ghost(pts[-1], tail, pts[-2])]
        dense = []
        for i in range(1, len(line) - 2):
            p0, p1, p2, p3 = line[i - 1:i + 3]
            length = dist(p1, p2)
            steps = max(1, math.ceil(length / 3.0))
            t1 = max(1e-3, dist(p0, p1)) ** 0.5
            t2 = t1 + max(1e-3, length) ** 0.5
            t3 = t2 + max(1e-3, dist(p2, p3)) ** 0.5
            for k in range(steps):
                f = k / steps
                t = t1 + (t2 - t1) * f
                x, zz = catmull(p0, p1, p2, p3, t1, t2, t3, t)
                # The curve does not run at an even pace, so take the height from the actual position.
                along = ((x - p1[0]) * (p2[0] - p1[0]) + (zz - p1[1]) * (p2[1] - p1[1])) / (length or 1.0)
                h = height_between(reach, sources, p1[3], p1[4], p1[5] + min(length, max(0.0, along)), p1[6])
                dense.append((x, h, zz))
        dense.append((pts[-1][0], pts[-1][2], pts[-1][1]))
        before = (line[0][0], 0, line[0][1])
        after = (line[-1][0], 0, line[-1][1])
        ends = [mutual(choice, w, 1), mutual(choice, w, -1)]
        w.kin = {w.id} | {o.id for o in ends if o}
        total, run = 0.0, [0.0]
        for a, b in zip(dense, dense[1:]):
            total += math.hypot(a[0] - b[0], a[2] - b[2])
            run.append(total)
        w.samples = []
        for i, p in enumerate(dense):
            a = dense[i - 1] if i else before
            b = dense[i + 1] if i + 1 < len(dense) else after
            if i == 0 or i + 1 == len(dense):  # equal weight either side of a join
                u, v = unit((a[0], a[2]), (p[0], p[2])), unit((p[0], p[2]), (b[0], b[2]))
                tx, tz = u[0] + v[0], u[1] + v[1]
            else:
                tx, tz = b[0] - a[0], b[2] - a[2]
            m = math.hypot(tx, tz) or 1.0
            hw = w.hw
            for o, d in zip(ends, (run[i], total - run[i])):
                if o and o.hw < w.hw and o.oneway == w.oneway:  # taper to the narrower road
                    hw = min(hw, o.hw + (w.hw - o.hw) * smooth(d / 35.0))
            w.samples.append((p[0], p[1], p[2], -tz / m, tx / m, hw, run[i]))


def catmull(p0, p1, p2, p3, t1, t2, t3, t):
    out = []
    for k in (0, 1):
        a1 = (t1 - t) / t1 * p0[k] + t / t1 * p1[k]
        a2 = (t2 - t) / (t2 - t1) * p1[k] + (t - t1) / (t2 - t1) * p2[k]
        a3 = (t3 - t) / (t3 - t2) * p2[k] + (t - t2) / (t3 - t2) * p3[k]
        b1 = (t2 - t) / t2 * a1 + t / t2 * a2
        b2 = (t3 - t) / (t3 - t1) * a2 + (t - t1) / (t3 - t1) * a3
        out.append((t2 - t) / (t2 - t1) * b1 + (t - t1) / (t2 - t1) * b2)
    return out


def widen_splits(chosen, choice):
    """Where a two-way road divides, move the two halves apart so the road does not pinch."""
    starts = defaultdict(list)
    for w in chosen:
        w.splits = set()
        for end in (0, -1):
            starts[w.nodes[end]].append((w, end))
    count = 0
    for w in chosen:
        if w.oneway or w.cls not in MAIN:
            continue
        for end in (0, -1):
            p = w.samples[end]
            q = w.samples[min(4, len(w.samples) - 1) if end == 0 else max(-5, -len(w.samples))]
            away = unit((q[0], q[2]), (p[0], p[2]))  # direction from this road into the split
            halves = []
            for o, e in starts[w.nodes[end]]:
                far = o.samples[min(8, len(o.samples) - 1) if e == 0 else max(-9, -len(o.samples))]
                if o is not w:
                    v = unit((p[0], p[2]), (far[0], far[2]))
                    halves.append((o, e, v[0] * away[0] + v[1] * away[1]))
            if len(halves) != 2 or any(not o.oneway or c < 0.75 for o, e, c in halves):
                continue
            count += 1
            w.splits.add(-end)
            for o, e, _ in halves:
                o.splits.add(-e)
                # Traffic keeps right: the half that leaves this road goes on its right side.
                side = 1 if e == 0 else -1
                rx, rz = -away[1] * side, away[0] * side
                need = max(0.0, w.hw - o.hw)
                before, seen = 0.0, set()
                while o and before < 90 and o.id not in seen:  # follow the half through its map pieces
                    seen.add(o.id)
                    samples = o.samples if e == 0 else o.samples[::-1]
                    moved = []
                    for s in samples:
                        x, z = s[0] - p[0], s[2] - p[2]
                        push = max(0.0, need - x * rx - z * rz)
                        push *= 1 - smooth((before + abs(s[6] - samples[0][6]) - 30) / 60)
                        moved.append((s[0] + rx * push, s[1], s[2] + rz * push, *s[3:]))
                    before += o.samples[-1][6]
                    o.samples = with_normals(moved if e == 0 else moved[::-1], o.samples)
                    o = mutual(choice, o, -1 if e == 0 else 1)
    return count


def level_merges(chosen):
    """Fix places where a road's surface overlaps a ramp at another height.

    Beside a ramp, the lower road moves sideways. Close to the merge it is lifted to the ramp's height.
    """
    ways_at, near = defaultdict(list), {}
    for w in chosen:
        for n in w.nodes:
            ways_at[n].append(w)
    # Graph of samples. Ends are one shared point; joins in the middle link to the nearest sample.
    links, name = defaultdict(list), {}
    for w in chosen:
        ids = [(w.index, i) for i in range(len(w.samples))]
        ids[0], ids[-1] = w.nodes[0], w.nodes[-1]
        name[w.index] = ids
        for i, (p, q) in enumerate(zip(w.samples, w.samples[1:])):
            links[ids[i]].append((ids[i + 1], q[6] - p[6]))
            links[ids[i + 1]].append((ids[i], q[6] - p[6]))
        near[w.index] = {o.index for n in w.nodes for v in ways_at[n] for m in v.nodes for o in ways_at[m]} - {w.index}
    for n, ways in ways_at.items():
        for w in ways:
            if n in (w.nodes[0], w.nodes[-1]):
                p = w.samples[0 if n == w.nodes[0] else -1]
                for o in ways:
                    if n not in (o.nodes[0], o.nodes[-1]):
                        i = min(range(len(o.samples)), key=lambda i: math.hypot(o.samples[i][0] - p[0], o.samples[i][2] - p[2]))
                        links[n].append((name[o.index][i], 0.0))
                        links[name[o.index][i]].append((n, 0.0))
    joints = {n for n in links if len(links[n]) > 2}

    def overlaps(lowest, highest):
        """(way, sample, height difference, how far the higher road reaches in, from which side)"""
        grid, out = Grid(20.0), []
        for w in chosen:
            for p, q in zip(w.samples, w.samples[1:]):
                if max(p[1], q[1]) > 0.05:
                    grid.add_segment((p[0], p[2]), (q[0], q[2]), max(p[5], q[5]), (p, q, w.index))
        for w in chosen:
            for i, p in enumerate(w.samples):
                gap, depth, from_side = 0.0, 0.0, 0
                for part in (-0.95, -0.7, -0.35, 0.0, 0.35, 0.7, 0.95):
                    off = p[5] * part
                    x, z = p[0] + p[3] * off, p[2] + p[4] * off
                    for a, b, k in grid.at(x, z):
                        if k not in near[w.index]:
                            continue
                        dx, dz = b[0] - a[0], b[2] - a[2]
                        m = dx * dx + dz * dz or 1.0
                        t = ((x - a[0]) * dx + (z - a[2]) * dz) / m
                        inside = a[5] + (b[5] - a[5]) * t - abs((x - a[0]) * dz - (z - a[2]) * dx) / math.sqrt(m)
                        g = a[1] + (b[1] - a[1]) * t - p[1]
                        if 0 <= t <= 1 and inside > 0.1 and lowest < g < highest:
                            gap = max(gap, g)
                            along = abs(dx * p[3] + dz * p[4]) / math.sqrt(m)
                            if along < 0.35:  # side by side
                                cx, cz = a[0] + dx * t - p[0], a[2] + dz * t - p[2]
                                side = 1 if cx * p[3] + cz * p[4] > 0 else -1
                                reach = p[5] - side * off + inside
                                if reach > depth:
                                    depth, from_side = reach, side
                if gap:
                    out.append((w, i, gap, depth, from_side))
        return out

    first = overlaps(0.04, 3.0)
    for _ in range(2):
        move = {}
        for w, i, gap, depth, side in sorted(overlaps(0.45, 4.5), key=lambda o: -o[3]):
            if not 0.0 < depth < 1.2 * w.samples[i][5]:
                continue
            p, amount = w.samples[i], depth + 0.5
            for n, d in dijkstra(links, name[w.index][i], 45.0).items():
                part = amount * smooth(1 - d / 45.0)
                if part > move.get(n, (0.0,))[0]:
                    move[n] = part, -side * p[3] * part, -side * p[4] * part
        for w in chosen:
            ids, total = name[w.index], w.samples[-1][6]
            if not any(n in move for n in ids):
                continue
            moved = []
            for n, p in zip(ids, w.samples):
                part = 1.0  # junctions stay where they are
                if ids[0] in joints:
                    part = min(part, smooth(p[6] / 30))
                if ids[-1] in joints:
                    part = min(part, smooth((total - p[6]) / 30))
                _, mx, mz = move.get(n, (0, 0, 0))
                moved.append((p[0] + mx * part, p[1], p[2] + mz * part, *p[3:]))
            w.samples = with_normals(moved, w.samples)
    for _ in range(3):
        lift = {}
        for w, i, gap, *_ in sorted(overlaps(0.04, 0.9), key=lambda o: -o[2]):
            start = name[w.index][i]
            if lift.get(start, 0.0) > gap - 0.02:
                continue
            ramp = max(15.0, 1.5 * gap / 0.02)
            for n, d in dijkstra(links, start, ramp).items():
                lift[n] = max(lift.get(n, 0.0), gap * smooth(1 - d / ramp))
        for w in chosen:
            if any(n in lift for n in name[w.index]):
                w.samples = [(p[0], p[1] + lift.get(n, 0.0), *p[2:]) for n, p in zip(name[w.index], w.samples)]
    return len(first), len(overlaps(0.04, 3.0))


def fit_route(path, ways):
    """Move a route line onto the middle of the finished roads it uses."""
    data = json.loads(path.read_text(encoding="utf-8"))
    grid = Grid(20.0)
    for w in ways:
        for p, q in zip(w.samples, w.samples[1:]):
            grid.add_segment((p[0], p[2]), (q[0], q[2]), 12.0, ((p[0], p[2]), (q[0], q[2]), w.oneway))
    points, old = [], data["points"]
    for a, b in zip(old, old[1:]):
        u, length = unit(a, b), dist(a, b)
        for k in range(max(1, int(length // 4))):
            s = length * k / max(1, int(length // 4))
            x, z = a[0] + u[0] * s, a[1] + u[1] * s
            best = (12.0, (x, z))
            for c, d, oneway in grid.at(x, z):
                v, m = unit(c, d), dist(c, d)
                facing = u[0] * v[0] + u[1] * v[1]
                if m > 0 and (facing if oneway else abs(facing)) > 0.8:
                    t = min(m, max(0.0, (x - c[0]) * v[0] + (z - c[1]) * v[1]))
                    q = c[0] + v[0] * t, c[1] + v[1] * t
                    best = min(best, (dist(q, (x, z)), q))
            if not points or dist(points[-1], best[1]) > 1.0 and (best[1][0] - points[-1][0]) * u[0] + (best[1][1] - points[-1][1]) * u[1] > 0:
                points.append(best[1])
    points.append(old[-1])
    line = simplify([(x, 0.0, z) for x, z in points], tol=0.3, longest=5000)
    data["points"] = [[round(p[0], 1), round(p[2], 1)] for p in line]
    dump(path, data)


def dig_tunnels(chosen, choice, arms):
    """Lower roads that pass under something. Ramps run up to the next junction at most."""
    by_id = {w.id: w for w in chosen}
    grid = Grid(50.0)
    for w in chosen:
        w.pit = None
        if w.layer >= 0 and w.tags.get("tunnel", "no") == "no":
            for a, b in zip(w.samples, w.samples[1:]):
                grid.add_segment((a[0], a[2]), (b[0], b[2]), 0, (a, b, w))
    dug = []
    for w in chosen:
        if w.tags.get("tunnel", "no") == "no":
            continue
        # The chain of pieces from the junction before the tunnel to the junction after it.
        chain = [(w, False)]
        for step in (1, -1):  # 1: before the start, -1: after the end
            o, e, seen = w, step, {w.id}
            while True:
                n = o.nodes[0 if e == 1 else -1]
                following = mutual(choice, o, e)
                if len(arms[n]) > 2 or not following or following.id in seen:
                    break
                e = -1 if following.nodes[0] == n else 1
                o = following
                seen.add(o.id)
                turned = (e == 1) if step == 1 else (e == -1)
                item = (o, not turned if step == 1 else not turned)
                chain = [item, *chain] if step == 1 else [*chain, item]
        where, run, line = {}, 0.0, []
        for o, back in chain:
            samples = o.samples[::-1] if back else o.samples
            where[o.id] = (run, back)
            line += [(run + abs(p[6] - samples[0][6]), p, o) for p in samples]
            run += o.samples[-1][6]
        crossings = []
        for (sa, a, o), (sb, b, _) in zip(line, line[1:]):
            if o is not w or sb - sa < 0.01:
                continue
            for x in (a, b):
                for c, d, other in grid.at(x[0], x[2]):
                    t = crossing_point((a[0], a[2]), (b[0], b[2]), (c[0], c[2]), (d[0], d[2]))
                    if t is not None:
                        crossings.append((sa + (sb - sa) * t, other.hw + 2.0))
        start = where[w.id][0]
        if not crossings:
            crossings = [(start + w.samples[-1][6] / 2, min(w.samples[-1][6] / 2, 12.0))]
        first, last = min(c - f for c, f in crossings), max(c + f for c, f in crossings)
        ramp = 1.5 * TUNNEL_DEPTH / TUNNEL_GRADE
        down, up = max(min(ramp, first), 20.0), max(min(ramp, run - last), 20.0)
        for o, back in chain:
            base, total = where[o.id][0], o.samples[-1][6]
            o.pit, lowered = [], []
            for p in o.samples:
                s = base + (total - p[6] if back else p[6])
                part = smooth(1 - (first - s) / down) if s < first else smooth(1 - (s - last) / up)
                y = p[1] * (1 - part) - TUNNEL_DEPTH * part  # may come straight down from a bridge
                roofed = first <= s <= last or (o is w and y < -4.9)
                o.pit.append(ROOFED if roofed else OPEN if y < -0.02 and p[1] < 0.05 or y < -0.12 else 0)
                lowered.append((p[0], y, *p[2:]))
            o.samples = lowered
        dug.append((w, 150 * TUNNEL_DEPTH / down, 150 * TUNNEL_DEPTH / up))
    return dug


def surface(w):
    """Samples as seen from the ground: an open cutting takes up space at ground level."""
    if not w.pit:
        return w.samples
    return [(p[0], 0.0, *p[2:]) if state == OPEN else p for p, state in zip(w.samples, w.pit)]


def pit_runs(w, states):
    """Stretches of a road below ground in one of the given states, joined to their neighbours."""
    run = []
    for i, p in enumerate(w.samples):
        if w.pit[i] in states:
            if not run and i:
                run.append(w.samples[i - 1])
            run.append(p)
        elif run:
            if not w.pit[i]:
                run.append(p)  # up to where the road is level with the ground again
            yield run
            run = []
    if len(run) > 1:
        yield run


def ground_pieces(outlines):
    """Cut holes out of tiles. Returns {tile: [[z0, z1, left at z0, left at z1, right at z0, right at z1]]}."""
    out = {}
    tiles = {(int(x // TILE), int(z // TILE)) for o in outlines for x, z in o}
    for i, j in tiles:
        ox, oz = i * TILE, j * TILE
        edges, levels = [], {0.0, TILE}
        for o in outlines:
            for a, b in zip(o, o[1:] + o[:1]):
                a, b = (a[0] - ox, a[1] - oz), (b[0] - ox, b[1] - oz)
                if a[1] == b[1]:
                    continue
                edges.append((a, b) if a[1] < b[1] else (b, a))
                levels.update(z for z in (a[1], b[1]) if 0 < z < TILE)
        # Edges of different holes may cross, so also split where they do.
        for k, (a, b) in enumerate(edges):
            for c, d in edges[k + 1:]:
                t = crossing_point(a, b, c, d)
                if t is not None and 0 < a[1] + (b[1] - a[1]) * t < TILE:
                    levels.add(a[1] + (b[1] - a[1]) * t)
        pieces, levels = [], sorted(levels)
        for z0, z1 in zip(levels, levels[1:]):
            if z1 - z0 < 1e-4:
                continue
            mid, cuts = (z0 + z1) / 2, []
            for a, b in edges:
                if a[1] <= mid < b[1]:
                    def at(z, a=a, b=b):
                        return min(TILE, max(0.0, a[0] + (b[0] - a[0]) * (z - a[1]) / (b[1] - a[1])))
                    cuts.append((at(mid), at(z0), at(z1), 1 if (a, b) else 0))
            cuts.sort()
            left = (0.0, 0.0)
            for k in range(0, len(cuts) - 1, 2):  # between each pair of edges is a hole
                pieces.append([z0, z1, *left, cuts[k][1], cuts[k][2]])
                left = (cuts[k + 1][1], cuts[k + 1][2])
            pieces.append([z0, z1, *left, TILE, TILE])
        out[i, j] = [[round(v, 2) for v in p] for p in pieces if max(p[4] - p[2], p[5] - p[3]) > 0.001]
    return out


def add_pits(tiles, chosen, cover):
    outlines = []
    for w in chosen:
        if not w.pit or not any(w.pit):
            continue
        for run in pit_runs(w, (OPEN,)):
            left = [(p[0] - p[3] * (p[5] + 0.3), p[2] - p[4] * (p[5] + 0.3)) for p in run]
            right = [(p[0] + p[3] * (p[5] + 0.3), p[2] + p[4] * (p[5] + 0.3)) for p in run]
            outlines.append(left + right[::-1])
            for side in (-1, 1):
                tiles.add_strip(WALL, 0.3, simplify([
                    (p[0] + side * p[3] * (p[5] + 0.15), p[1], p[2] + side * p[4] * (p[5] + 0.15), p[6]) for p in run]))
        for run in pit_runs(w, (ROOFED,)):
            tiles.add_strip(TUNNEL, 2 * w.hw + 0.3, simplify([(p[0], p[1], p[2], p[6]) for p in run]))
    for key, pieces in ground_pieces(outlines).items():
        tiles.tiles[key]["ground"] = pieces


def with_normals(points, old):
    """Recompute normals and distances after points moved; the end directions stay."""
    out, run = [], 0.0
    for i, p in enumerate(points):
        if i:
            run += math.hypot(p[0] - points[i - 1][0], p[2] - points[i - 1][2])
        if 0 < i < len(points) - 1:
            a, b = points[i - 1], points[i + 1]
            u = unit((a[0], a[2]), (b[0], b[2]))
            out.append((p[0], p[1], p[2], -u[1], u[0], p[5], run))
        else:
            out.append((p[0], p[1], p[2], old[i][3], old[i][4], p[5], run))
    return out


def road_cover(chosen):
    grid = Grid(20.0)
    for w in chosen:
        samples = surface(w)
        for p, q in zip(samples, samples[1:]):
            grid.add_segment((p[0], p[2]), (q[0], q[2]), max(p[5], q[5]), (p, q, w))
    return grid


def covered(grid, x, y, z, own, margin):
    """True if the point lies on the surface of another road at a similar height."""
    for p, q, w in grid.at(x, z):
        if own and w.id in own.kin:
            continue
        dx, dz = q[0] - p[0], q[2] - p[2]
        m = dx * dx + dz * dz
        if m < 1e-6:
            continue
        t = ((x - p[0]) * dx + (z - p[2]) * dz) / m
        if 0 <= t <= 1 and abs(p[1] + (q[1] - p[1]) * t - y) < 2.5:
            side = abs((x - p[0]) * dz - (z - p[2]) * dx) / math.sqrt(m)
            if side < p[5] + (q[5] - p[5]) * t + margin:
                return True
    return False


def find_groups(chosen, choice):
    """Pieces of the same road share a group, so only different roads get rounded corners."""
    parent = {w.id: w.id for w in chosen}

    def root(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    for w in chosen:
        w.open = [True, True]
        for end, step in ((0, 1), (1, -1)):
            o = mutual(choice, w, step)
            if o:
                parent[root(o.id)] = root(w.id)
                w.open[end] = False
        if w.nodes[0] == w.nodes[-1]:
            w.open = [False, False]
    for w in chosen:
        w.group = root(w.id)


def find_meets(chosen, arms, xy):
    """For road ends that run into another road: the direction of that road at the join, or None."""
    for w in chosen:
        w.meets = [None, None]
        for end, i in ((0, 0), (1, len(w.nodes) - 1)):
            if not w.open[end] or end in w.splits:
                continue
            n = w.nodes[i]
            mine = unit(xy[n], xy[w.nodes[1 if end == 0 else -2]])
            others = [unit(xy[n], xy[o.nodes[j + st]]) for o, j, st in arms[n] if not (o is w and j == i)]
            pairs = [(a[0] * b[0] + a[1] * b[1], a, b) for k, a in enumerate(others) for b in others[k + 1:]]
            if not pairs:
                continue
            straight, a, b = min(pairs)
            t = unit(a, b)
            if straight < -0.7 and abs(t[0] * mine[1] - t[1] * mine[0]) > 0.3:
                side = 1 if -t[1] * mine[0] + t[0] * mine[1] > 0 else -1
                w.meets[end] = (*t, -t[1] * side, t[0] * side)  # its direction, and the side this road is on


def road_shape(w):
    """Cross sections for drawing: (x, y, z, half vector x, z, half width, distance, sideways offset).

    Ends are cut along the middle of the road they meet, or run 1 m on to close hairline gaps.
    """
    pts = list(w.samples)
    for end in (0, 1):
        if w.open[end] and not w.meets[end]:
            p, sign = pts[-end], 1 if end else -1
            q = (p[0] + sign * p[4], p[1], p[2] - sign * p[3], *p[3:6], p[6] + sign)
            pts = [*pts, q] if end else [q, *pts]
    out = []
    ends = [(w.meets[end], w.samples[-end]) for end in (0, 1) if w.open[end] and w.meets[end]]
    for p in pts:
        low, high = -p[5], p[5]
        for (_, _, nx, nz), e in ends:
            if abs(p[6] - e[6]) > 30:
                continue
            here = nx * (p[0] - e[0]) + nz * (p[2] - e[2])  # above zero on this road's own side
            slope = nx * p[3] + nz * p[4]
            if abs(slope) < 1e-6:
                if here < 0:
                    high = low
            elif slope > 0:
                low = max(low, -here / slope)
            else:
                high = min(high, -here / slope)
        if high - low > 0.02:
            mid, half = (low + high) / 2, (high - low) / 2
            out.append((p[0] + p[3] * mid, p[1], p[2] + p[4] * mid, p[3] * half, p[4] * half, half, p[6], mid))
        elif out and p[6] < w.samples[-1][6] / 2:
            out = []
    return out


class Outline:
    """Knows which places are near a junction, and the road edge there."""

    def __init__(self, chosen, arms, xy, reach, sources):
        self.near = Grid(BLOCK)
        for w in chosen:
            pts = simplify(surface(w), tol=0.02)
            last = len(pts) - 2
            falls = [i for i, (p, q) in enumerate(zip(pts, pts[1:])) if abs(p[1] - q[1]) > 3 * math.hypot(p[0] - q[0], p[2] - q[2])
                     or w.pit and abs(p[1] - q[1]) > 4]  # from an open cutting into its tunnel
            # Ends inside a cutting are square: a round end would show beside the tunnel mouth.
            square = [w.open[e] or bool(w.pit and w.pit[-e] == OPEN and w.samples[-e][1] < -1) for e in (0, 1)]
            for i, (p, q) in enumerate(zip(pts, pts[1:])):
                if i in falls:
                    continue
                self.near.add_segment((p[0], p[2]), (q[0], q[2]), max(p[5], q[5]) + 9.0, (
                    p[0], p[2], q[0], q[2], p[5], q[5], p[1], q[1], w.group,
                    i == 0 and square[0] or i - 1 in falls, i == last and square[1] or i + 1 in falls, w.index, self.limits(w, p, q)))
        self.active = defaultdict(list)
        for n, items in arms.items():
            if len(items) < 3 and not (len(items) == 2 and any(
                    w.open[0 if i == 0 else 1] for w, i, _ in items if i in (0, len(w.nodes) - 1))):
                continue
            rays = []
            for w, i, step in items:
                k = i + step
                while 0 <= k + step < len(w.nodes) and dist(xy[n], xy[w.nodes[k]]) < 15:
                    k += step
                u = unit(xy[n], xy[w.nodes[k]])
                rays.append((math.atan2(u[1], u[0]), w.hw))
            rays.sort()
            size = 14.0
            for (a, wa), (b, wb) in zip(rays, rays[1:] + rays[:1]):
                gap = (b - a) % (2 * math.pi)
                if gap < 2.4:
                    size = max(size, (wa + wb + 4) / (2 * math.sin(max(gap, 0.05) / 2)) + 4)
            size = min(size, 45.0)
            y = max((sources[i][1] * smooth(1 - (d - sources[i][2]) / (1.5 * sources[i][1] / GRADE))
                     for i, d in reach.get(n, {}).items()), default=0.0)
            x, z = xy[n]
            for i in range(int((x - size) // BLOCK), int((x + size) // BLOCK) + 1):
                for j in range(int((z - size) // BLOCK), int((z + size) // BLOCK) + 1):
                    if (i, j) in self.near.cells and not self.is_active(i * BLOCK, j * BLOCK, y):
                        self.active[i, j].append(y)

    @staticmethod
    def limits(w, p, q):
        """Lines a road does not cross: the middle of each road it runs into."""
        out = []
        for end in (0, 1):
            e = w.samples[-end]
            if w.meets[end] and min(abs(p[6] - e[6]), abs(q[6] - e[6])) < 30:
                nx, nz = w.meets[end][2:]
                out.append((nx, nz, nx * e[0] + nz * e[2]))
        return tuple(out)

    def is_active(self, x, z, y):
        return any(abs(h - y) < LEVEL for h in self.active.get((int(x // BLOCK), int(z // BLOCK)), ()))

    def field(self, x, z, y):
        return field(x, z, y, self.near.at(x, z))

    def chains(self):
        jobs = [(i, j, y, self.near.cells[i, j]) for (i, j), levels in self.active.items() for y in levels]
        return trace(jobs, max(1, min(16, (os.cpu_count() or 2) - 2))), len(jobs)


def find_medians(chosen, outline):
    """For each side of each road sample, the gap to a parallel road, or None."""
    for w in chosen:
        w.medians, w.spots = {-1: [], 1: []}, None
        for p in w.samples:
            for side in (-1, 1):
                x, z = p[0] + side * p[3] * (p[5] + 0.01), p[2] + side * p[4] * (p[5] + 0.01)
                best = None
                for s in outline.near.at(x, z):
                    if s[8] == w.group:
                        continue
                    dx, dz = s[2] - s[0], s[3] - s[1]
                    m = math.hypot(dx, dz)
                    if m < 1e-6 or abs(dx * p[3] + dz * p[4]) > PARALLEL * m:  # not parallel
                        continue
                    t = ((x - s[0]) * dx + (z - s[1]) * dz) / (m * m)
                    if not -0.02 <= t <= 1.02:
                        continue
                    cx, cz = s[0] + dx * t, s[1] + dz * t
                    away = ((cx - x) * p[3] + (cz - z) * p[4]) * side
                    gap = away - (s[4] + (s[5] - s[4]) * t)
                    if away > 0 and gap > -0.6 and abs(s[6] + (s[7] - s[6]) * t - p[1]) < 0.8:
                        if best is None or gap < best[0]:
                            best = (gap, s[11])
                w.medians[side].append(best)


def simplify(points, tol=0.025, longest=60.0):
    """Drop points that a straight line between kept points already covers (Douglas-Peucker)."""
    n = len(points)
    if n < 3:
        return list(points)
    keep, last, run = {0, n - 1}, 0, 0.0
    for i in range(1, n):  # never leave more than `longest` metres without a point
        run += math.hypot(points[i][0] - points[i - 1][0], points[i][2] - points[i - 1][2])
        if run > longest:
            keep.add(i - 1)
            run = 0.0
    fixed = sorted(keep)
    stack = [(a, b) for a, b in zip(fixed, fixed[1:]) if b - a > 1]
    wide = len(points[0]) > 5
    while stack:
        i, j = stack.pop()
        a, b = points[i], points[j]
        ax, ay, az = a[0], a[1], a[2]
        dx, dy, dz = b[0] - ax, b[1] - ay, b[2] - az
        m = dx * dx + dz * dz
        worst, at = tol, 0
        root = math.sqrt(m) or 1.0
        for k in range(i + 1, j):
            p = points[k]
            x, z = p[0] - ax, p[2] - az
            if m > 1e-9:
                t = (x * dx + z * dz) / m
                off = abs(x * dz - z * dx) / root
                if not 0.0 <= t <= 1.0:
                    off = max(off, tol * 2)
            else:
                t, off = 0.0, math.hypot(x, z)
            off = max(off, abs(ay + dy * t - p[1]))
            if wide:
                off = max(off, abs(a[5] + (b[5] - a[5]) * t - p[5]))
            if off > worst:
                worst, at = off, k
        if at:
            keep.add(at)
            if at - i > 1:
                stack.append((i, at))
            if j - at > 1:
                stack.append((at, j))
    return [points[k] for k in sorted(keep)]


class Tiles:
    def __init__(self):
        self.tiles = defaultdict(lambda: {"roads": [], "raised": [], "patches": [], "strips": [], "lamps": [], "palms": [],
                                          "zebras": [], "pillars": []})

    def key(self, x, z):
        return int(x // TILE), int(z // TILE)

    def runs(self, points):
        """Split a polyline into tile-sized runs that share their end points."""
        run, key = [points[0]], None
        for a, b in zip(points, points[1:]):
            k = self.key((a[0] + b[0]) / 2, (a[2] + b[2]) / 2)
            if key is not None and k != key:
                yield key, run
                run = [a]
            key = k
            run.append(b)
        if key is not None:
            yield key, run

    def add_strip(self, kind, width, points):
        for key, run in self.runs(points):
            ox, oz = key[0] * TILE, key[1] * TILE
            flat = [round(c, 2) for p in run for c in (p[0] - ox, p[1], p[2] - oz)]
            self.tiles[key]["strips"].append([kind, round(width, 2), round(run[0][3], 1), flat])

    def add_raised(self, kind, points):
        """points: (x, y, z, half width vector x, z)"""
        for key, run in self.runs(points):
            ox, oz = key[0] * TILE, key[1] * TILE
            flat = [round(c, 2) for p in run for c in (p[0] - ox, p[1], p[2] - oz, p[3], p[4])]
            self.tiles[key]["raised"].append([kind, flat])

    def add_patch(self, kind, y, points):
        key = self.key(points[0][0], points[0][2])
        flat = [round(c, 2) for p in points[:-1] for c in (p[0] - key[0] * TILE, p[2] - key[1] * TILE)]
        if len(flat) >= 6:
            self.tiles[key]["patches"].append([kind, round(y, 2), flat])

    def add_point(self, group, x, y, z, *extra):
        key = self.key(x, z)
        self.tiles[key][group].append(
            [round(x - key[0] * TILE, 2), round(y, 2), round(z - key[1] * TILE, 2), *extra])


def build_tiles(chosen, outline, xy, node_tags):
    tiles, cover = Tiles(), road_cover(chosen)
    rng = random.Random(4)
    find_medians(chosen, outline)

    for w in chosen:
        shape = road_shape(w)
        for key, run in tiles.runs(simplify(shape)) if len(shape) > 1 else ():
            ox, oz = key[0] * TILE, key[1] * TILE
            flat = [round(c, d) for p in run for c, d in (
                (p[0] - ox, 3), (p[1], 3), (p[2] - oz, 3), (p[3], 3), (p[4], 3), (p[6], 1), (p[7], 2))]
            tiles.tiles[key]["roads"].append([w.index, flat])

        edge = w.lanes * w.lane_w / 2
        lines = []  # kind, width, offset (left is negative), is an edge line
        if w.surface != "dirt" and w.cls in MAIN:
            for k in range(1, w.lanes):
                off = -edge + k * w.lane_w
                if not w.oneway and w.lanes % 2 == 0 and k == w.lanes // 2:
                    if w.lanes >= 4:
                        lines += [(YELLOW, 0.12, off - 0.14, False), (YELLOW, 0.12, off + 0.14, False)]
                    else:
                        lines.append((YELLOW_DASH, 0.12, off, False))
                else:
                    lines.append((WHITE_DASH, 0.12, off, False))
            inset = min(edge + 0.1, w.hw - 0.25)
            lines += [(WHITE, 0.12, -inset, True), (WHITE, 0.12, inset, True)]
        for kind, width, off, is_edge in lines:
            def blocked(x, y, z, p):
                if covered(cover, x, y, z, w, 0.1):
                    return True
                if is_edge and outline.is_active(x, z, y):  # keep it only along the real edge
                    return abs(outline.field(x, z, y)[0] + p[5] - abs(scaled(off, p, w))) > 0.3
                return False
            emit(tiles, w, kind, width, lambda p: (p[0] + p[3] * scaled(off, p, w), p[2] + p[4] * scaled(off, p, w)),
                 blocked, shortest=3.0 if is_edge else 1.5)

        for side in (-1, 1):
            add_side(tiles, chosen, outline, cover, w, side)
        emit(tiles, w, DECK, 2 * w.hw, lambda p: (p[0], p[2]), lambda x, y, z, p: p[1] < 0.15)
        if not w.kerb and w.surface != "dirt":
            emit(tiles, w, SHOULDER, 2 * w.hw + 3.6, lambda p: (p[0], p[2]), lambda x, y, z, p: p[1] > 0.4 or p[1] < -0.12)
        add_props(tiles, w, cover, outline, rng, xy, node_tags)

    add_pits(tiles, chosen, cover)
    (chains, surfaces), blocks = outline.chains()
    for points, level in surfaces:  # holes between road surfaces
        if len(points) > 3 and dist(points[0], points[-1]) < 0.01 and perimeter(points) < 90.0:
            y = outline.field(*points[0], level)[2]
            tiles.add_patch(ASPHALT, y, simplify([(p[0], y, p[1]) for p in points], tol=0.05))
    for points, level in chains:
        add_edge(tiles, chosen, outline, cover, points, level)
    return tiles, len(chains), blocks


def faces(w, p, other):
    """True if road w, near the point p, also has road number `other` as its neighbour."""
    if w.spots is None:
        w.spots = defaultdict(set)
        for i, q in enumerate(w.samples):
            for side in (-1, 1):
                if w.medians[side][i]:
                    for a in (-1, 0, 1):
                        for b in (-1, 0, 1):
                            w.spots[int(q[0] // 12) + a, int(q[2] // 12) + b].add(w.medians[side][i][1])
    return other in w.spots.get((int(p[0] // 12), int(p[2] // 12)), ())


def add_side(tiles, chosen, outline, cover, w, side):
    """Kerb, pavement, median or barrier along one side of a road, away from junctions."""
    gaps = dict(zip((p[6] for p in w.samples), w.medians[side]))
    widest = 6.0 if w.kerb else 3.0

    def gap_at(p):
        g = gaps.get(p[6])
        return g[0] if g and g[0] < widest else None

    # Asphalt under narrow gaps, so nothing shows through where a median starts or ends.
    run = []
    for p in [*w.samples, None]:
        gap = gap_at(p) if p else None
        if gap is not None and gap < NARROW_GAP and p[1] > -0.12:
            off, half = p[5] + gap / 2, max(gap, 0.0) / 2 + 0.3
            run.append((p[0] + side * p[3] * off, p[1], p[2] + side * p[4] * off, p[3] * half, p[4] * half, half))
        else:
            if len(run) > 1:
                tiles.add_raised(ASPHALT, simplify(run))
            run = []

    # One median per pair of roads, drawn by the road with the lower number.
    run = []
    for p in [*w.samples, None]:
        g = gaps[p[6]] if p else None
        gap = gap_at(p) if p else None
        ok = p and gap is not None and p[1] > -0.12 and gap > 0.15 and (w.index < g[1] or not faces(chosen[g[1]], p, w.index))
        if ok:
            x, z = p[0] + side * p[3] * (p[5] + gap / 2), p[2] + side * p[4] * (p[5] + gap / 2)
            ok = not covered(cover, x, p[1], z, None, -0.05) and (
                gap < NARROW_GAP or not w.kerb or not outline.is_active(x, z, p[1]))
            if ok and run:
                a = run[-1]
                ok = not any(covered(cover, a[0] + (x - a[0]) * f, p[1], a[2] + (z - a[2]) * f, None, -0.05) for f in (0.2, 0.5, 0.8))
        if ok:
            run.append((x, p[1], z, p[3] * gap / 2, p[4] * gap / 2, gap / 2))
        else:
            if len(run) > 1:
                tiles.add_raised(MEDIAN, simplify(trim(run, 1.2)))
            run = []

    def at(p, off):
        return p[0] + side * p[3] * (p[5] + off), p[2] + side * p[4] * (p[5] + off)

    def not_here(x, y, z, p):
        return p[-1] or outline.is_active(x, z, y) or covered(cover, x, y, z, w, 0.15)

    def room(p):
        """How far the pavement may reach before it would meet another road's half of the space."""
        full = KERB_WIDTH + PAVEMENT_WIDTH
        x, z = at(p, full)
        if all(s[8] == w.group for s in outline.near.at(x, z)):
            return full
        return max(KERB_WIDTH + 0.02, min(full, (full + outline.field(x, z, p[1])[0]) / 2))

    # Samples carry a last value that says whether a median takes this side.
    marked = [(*p, gap_at(p) is not None) for p in w.samples]
    if w.kerb:
        half = KERB_WIDTH / 2
        for kind, middle, width in ((KERB, half, half), (PAVEMENT, KERB_WIDTH + PAVEMENT_WIDTH / 2, PAVEMENT_WIDTH / 2)):
            for run in clear_runs(marked, lambda p: at(p, 0.0), lambda x, y, z, p: p[1] > 0.6 or p[1] < -0.12 or not_here(x, y, z, p)):
                if kind == PAVEMENT:
                    bands = [(room(p) + KERB_WIDTH) / 2 for p in run], [(room(p) - KERB_WIDTH) / 2 for p in run]
                else:
                    bands = [middle] * len(run), [width] * len(run)
                tiles.add_raised(kind, simplify([
                    (*insert(at(p, m), p[1]), p[3] * h, p[4] * h, h) for p, m, h in zip(run, *bands)]))
    for run in clear_runs(marked, lambda p: at(p, 0.0), lambda x, y, z, p: p[1] < 0.8 or not_here(x, y, z, p)):
        tiles.add_strip(PARAPET, 0.3, simplify([(*insert(at(p, 0.15), p[1]), p[6]) for p in run]))


def trim(run, length):
    """Take a little off both ends, where the road beside it already begins."""
    if sum(math.hypot(b[0] - a[0], b[2] - a[2]) for a, b in zip(run, run[1:])) < 4 * length:
        return run
    for _ in (0, 1):
        run, left = run[::-1], length
        while left > 0:
            a, b = run[-2:]
            d = math.hypot(b[0] - a[0], b[2] - a[2])
            if d > left:
                run = [*run[:-1], tuple(q + (p - q) * left / d for p, q in zip(a, b))]
            else:
                run = run[:-1]
            left -= d
    return run


def insert(xz, y):
    return xz[0], y, xz[1]


def perimeter(points):
    return sum(dist(a, b) for a, b in zip(points, points[1:]))


def add_edge(tiles, chosen, outline, cover, points, level):
    """Build the edge traced around a junction. The road is on the left of the chain's direction."""
    closed = dist(points[0], points[-1]) < 0.01 and len(points) > 3
    length = perimeter(points)
    if length < 5.0:
        return
    if closed and length < 60.0:
        _, way, y = outline.field(*points[0], level)[:3]
        if chosen[way].kerb and y < 0.6 and length > 9.0:  # a small traffic island
            tiles.add_patch(MEDIAN, y, simplify([(p[0], y, p[1]) for p in points], tol=0.05))
        return
    kept = [(p[0], p[2]) for p in simplify([(q[0], 0.0, q[1]) for q in points], tol=0.02, longest=4.0)]
    info = []
    for i, p in enumerate(kept):
        # The direction comes from points about 1.5 m either side, which keeps bends smooth.
        a, b = p, p
        for k in range(1, 8):
            if dist(a, p) < 1.5:
                a = kept[(i - k) % (len(kept) - 1)] if closed else kept[max(i - k, 0)]
            if dist(b, p) < 1.5:
                b = kept[(i + k) % (len(kept) - 1)] if closed else kept[min(i + k, len(kept) - 1)]
        u = unit(a, b)
        nx, nz = OUTWARD * -u[1], OUTWARD * u[0]
        _, way, y = outline.field(*p, level)[:3]
        road = chosen[way] if way >= 0 else None
        if y < -0.12:
            road = None
        if min(outline.field(*p, level + 1.6)[0], outline.field(*p, level - 1.6)[0]) < -0.6:
            road = None  # not an edge: the road only leaves this height, on a ramp
            y = 0.7
        kind = PARAPET if y >= 0.8 else KERB if road and road.kerb and y <= 0.6 else None
        # Where another road is close on the far side, share the space between them.
        reach = KERB_WIDTH + PAVEMENT_WIDTH
        free = outline.field(p[0] + nx * reach, p[1] + nz * reach, level)[0]
        reach = max(KERB_WIDTH, min(reach, (reach + free) / 2))
        # Asphalt from the edge inwards until a road surface covers it.
        depth = 0.0
        while road and depth < 9.0 and not covered(cover, p[0] - nx * (depth + 0.05), y, p[1] - nz * (depth + 0.05), None, 0.0):
            depth += 0.5
        info.append((p, y, nx, nz, kind, reach, depth))

    def runs(test):
        run = []
        for q in [*info, None]:
            if q and test(q):
                run.append(q)
            else:
                if len(run) > 1:
                    yield run
                run = []

    def band(run, start, end):
        return simplify([(p[0] + nx * (s + e) / 2, y, p[1] + nz * (s + e) / 2, nx * (e - s) / 2, nz * (e - s) / 2,
                          (e - s) / 2 + 100 * i * 0) for i, (p, y, nx, nz, _, reach, depth) in enumerate(run)
                         for s, e in [(start(reach, depth), end(reach, depth))]], tol=0.04)

    for run in runs(lambda q: q[4] == KERB):
        tiles.add_raised(KERB, band(run, lambda r, d: 0.0, lambda r, d: KERB_WIDTH))
        tiles.add_raised(PAVEMENT, band(run, lambda r, d: KERB_WIDTH, lambda r, d: r + 0.01))
    for run in runs(lambda q: q[4] == PARAPET):
        tiles.add_strip(PARAPET, 0.3, simplify([(p[0] + nx * 0.15, y, p[1] + nz * 0.15, 0.0) for p, y, nx, nz, *_ in run]))
    for run in runs(lambda q: q[6] > 0.0):
        tiles.add_raised(ASPHALT, band(run, lambda r, d: -d - 0.3, lambda r, d: 0.0))


def add_props(tiles, w, cover, outline, rng, xy, node_tags):
    next_lamp, next_palm, next_pillar = 15.0, 10.0, 10.0
    for i, p in enumerate(w.samples):
        if w.pit and w.pit[i]:
            continue
        if w.kerb and p[6] > next_lamp:
            next_lamp += 35.0
            side = -1 if w.oneway else 1
            median = w.medians[side][i]
            off = min(max(median[0] / 2, 0.15), 0.8) if median else 0.8
            x, z = p[0] + side * p[3] * (p[5] + off), p[2] + side * p[4] * (p[5] + off)
            if not covered(cover, x, p[1], z, w, 0.1) and not outline.is_active(x, z, p[1]):
                tiles.add_point("lamps", x, p[1], z, round(math.atan2(-side * p[3], -side * p[4]), 2))
        if not w.kerb and p[6] > next_palm:
            next_palm += rng.uniform(25, 90)
            side, off = rng.choice((-1, 1)), p[5] + rng.uniform(5, 45)
            x, z = p[0] + side * p[3] * off, p[2] + side * p[4] * off
            if p[1] < 0.5 and not covered(cover, x, 0, z, None, 3.0):
                tiles.add_point("palms", x, 0, z, round(rng.uniform(0.75, 1.25), 2))
        if p[6] > next_pillar:
            next_pillar += 28.0
            if p[1] > 3.0 and not covered(cover, p[0], 0, p[2], w, 1.0):
                tiles.add_point("pillars", p[0], p[1], p[2])
    for n in w.nodes:
        if w.cls in MAIN and node_tags.get(n, {}).get("highway") == "crossing":
            near = min(w.samples, key=lambda p: (p[0] - xy[n][0]) ** 2 + (p[2] - xy[n][1]) ** 2)
            if not covered(cover, near[0], near[1], near[2], w, 0):
                tiles.add_point("zebras", near[0], near[1], near[2], round(near[3], 3), round(near[4], 3),
                                round(near[5], 2))


def scaled(off, p, w):
    return off * p[5] / w.hw


def clear_runs(samples, place, blocked):
    """Yield stretches of a road that are not blocked, cut exactly where blocking starts."""
    def bad(p):
        x, z = place(p)
        return blocked(x, p[1], z, p)

    run, last, last_bad = [], None, True
    for p in samples:
        now = bad(p)
        if last is not None and now != last_bad:
            good, wrong = (last, p) if now else (p, last)
            for _ in range(3):
                mid = tuple(g + (b - g) / 2 if not isinstance(g, bool) else g for g, b in zip(good, wrong))
                if bad(mid):
                    wrong = mid
                else:
                    good = mid
            run.append(good)
        if now:
            if len(run) > 1:
                yield run
            run = []
        else:
            run.append(p)
        last, last_bad = p, now
    if len(run) > 1:
        yield run


def emit(tiles, w, kind, width, place, blocked, shortest=0.0):
    for run in clear_runs(w.samples, place, blocked):
        if run[-1][6] - run[0][6] >= shortest:
            tiles.add_strip(kind, width, simplify([(place(p)[0], p[1], place(p)[1], p[6]) for p in run]))


def steps(points, tol):
    """Simplified x, z steps in whole decimetres."""
    out, last = [], (0, 0)
    for p in simplify([(q[0], 0.0, q[2]) for q in points], tol, 2000):
        here = round(p[0] * 10), round(p[2] * 10)
        out += [here[0] - last[0], here[1] - last[1]]
        last = here
    return out


def dump(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")


def main():
    if not PBF.exists():
        sys.exit("Run python tools/fetch_osm.py first")
    t0 = time.time()

    def log(*a):
        print(f"[{time.time() - t0:5.1f}s]", *a, flush=True)

    defaults = json.loads((DATA / "road_defaults.json").read_text(encoding="utf-8"))
    overrides = json.loads((DATA / "road_overrides.json").read_text(encoding="utf-8"))["ways"]
    ways, xy, coords, node_tags, project = load()
    log(f"read {len(ways)} drivable ways")

    goal, used_all = project(*SIHANOUKVILLE), []
    route_cache = PBF.with_suffix(".routes")
    if "--keep-routes" in sys.argv and route_cache.exists():
        by_id = {w.id: w for w in ways}
        used_all = [[by_id[i] for i in r] for r in json.loads(route_cache.read_text())]
    else:
        for name, title, motorway in (("nr4", "National Road 4", False), ("expressway", "Expressway", True)):
            path, used, km = find_route(ways, xy, (0, 0), goal, motorway)
            used_all.append(used)
            pts = simplify([(xy[n][0], 0.0, xy[n][1]) for n in path], tol=2.0, longest=5000)
            dump(DATA / "routes" / f"{name}.json", {
                "name": title, "km": round(sum(km.values()), 1),
                "points": [[round(p[0], 1), round(p[2], 1)] for p in pts]})
            log(f"route {name}: {sum(km.values()):.1f} km, mostly", [(k, round(v, 1)) for k, v in km.most_common(4)])
        route_cache.write_text(json.dumps([[w.id for w in r] for r in used_all]))

    chosen, local = select(ways, xy, coords, used_all, overrides)
    guessed = inherit_lanes(chosen)
    log(f"lane counts: {sum('lanes' in w.tags for w in chosen)} tagged, {len(guessed)} copied along the road, "
        f"{sum('lanes' not in w.tags and w.id not in guessed for w in chosen)} from class")
    for w in chosen:
        o = overrides.get(str(w.id), {})
        estimate(w, defaults, {"lanes": guessed.get(w.id), **o})
        mid = xy[w.nodes[len(w.nodes) // 2]]
        w.kerb = o.get("kerb", math.hypot(*mid) < URBAN_RADIUS and w.cls != "motorway" and w.surface != "dirt")
    log("selected", Counter(w.tags["highway"] for w in chosen).most_common())
    log(f"narrowed {fit_dual_carriageways(chosen, xy)} one-way roads to fit beside their opposite side")
    reach, sources, _ = add_heights(chosen, local, xy)
    log(f"{sum(w.bridge for w in chosen)} bridge ways, {len(sources)} height points")
    choice, arms = continuations(chosen, xy)
    make_samples(chosen, xy, reach, sources, choice)
    log(f"moved {widen_splits(chosen, choice)} splits apart")
    for i, w in enumerate(chosen):
        w.index = i
    log("levelled merges: {} points off before, {} after".format(*level_merges(chosen)))
    log(f"centrelines: {sum(w.samples[-1][6] for w in chosen) / 1000:.0f} km")
    for w, down, up in dig_tunnels(chosen, choice, arms):
        log(f"tunnel {w.id} {w.tags['highway']}: steepest ramps {down:.0f} % and {up:.0f} %")
    for name, used in zip(("nr4", "expressway"), used_all):
        fit_route(DATA / "routes" / f"{name}.json", [w for w in chosen if w in used])
    find_groups(chosen, choice)
    find_meets(chosen, arms, xy)
    outline = Outline(chosen, arms, xy, reach, sources)
    log(f"{len(outline.active)} blocks near junctions")
    tiles, chains, blocks = build_tiles(chosen, outline, xy, node_tags)
    log(f"traced {chains} road edges in {blocks} blocks")

    out = DATA / "world"
    if out.exists():
        shutil.rmtree(out)
    for (i, j), tile in tiles.tiles.items():
        dump(out / "tiles" / f"{i}_{j}.json", tile)
    dump(out / "index.json", {
        "attribution": "Map data (c) OpenStreetMap contributors, ODbL 1.0",
        "origin": {"lat": ORIGIN[0], "lon": ORIGIN[1], "name": "Independence Monument"},
        "tile_size": TILE,
        "tiles": sorted([i, j] for i, j in tiles.tiles),
        "roads": [{"id": w.id, "class": w.cls, "name": w.tags.get("name", ""),
                   "name_en": w.tags.get("name:en", ""), "ref": w.tags.get("ref", ""), "surface": w.surface,
                   "speed": w.speed, "lanes": w.lanes, "oneway": w.oneway, "width": round(2 * w.hw, 1), "lane_width": round(w.lane_w, 2),
                   "bridge": w.bridge} for w in chosen]})
    # Overview for the full map: every built road, and the small streets that are not built yet.
    built = {w.id for w in chosen}
    small = [w for w in local if w.id not in built and w.cls != "service"]
    dump(out / "map.json", {
        "_about": "Points are x, z in decimetres: the first is absolute, the rest are steps from the one before.",
        "main": [steps([(p[0], p[1], p[2]) for p in w.samples], 0.4) for w in chosen],
        "small": [[w.id, w.cls, w.tags.get("name", ""), w.tags.get("name:en", ""),
                   steps([(xy[n][0], 0.0, xy[n][1]) for n in w.nodes], 2.0)] for w in small]})
    size = sum(f.stat().st_size for f in out.rglob("*.json"))
    log(f"wrote {len(tiles.tiles)} tiles, {size / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
