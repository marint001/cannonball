"""Turn the OpenStreetMap extract into road geometry the game can stream.

Usage: python tools/build_roads.py [--keep-routes]
--keep-routes reuses the routes found last time, which is quicker when only geometry changed.
Reads  data/raw/cambodia.osm.pbf, data/road_defaults.json, data/road_overrides.json
Writes data/world/index.json, data/world/tiles/*.json, data/routes/*.json

Coordinates: metres from the origin, +x east, +z south, +y up.
Map data (c) OpenStreetMap contributors, ODbL 1.0.
"""
import heapq
import json
import math
import pickle
import random
import shutil
import sys
import time
from collections import Counter, defaultdict
from pathlib import Path

from osm_pbf import read_nodes, read_ways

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

# Strip kinds, shared with scripts/world/tile_builder.gd
WHITE, WHITE_DASH, YELLOW, YELLOW_DASH, KERB, PAVEMENT, PARAPET, DECK = range(8)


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
                 "speed", "bridge", "layer", "kerb", "index", "samples", "roundabout", "room", "kin")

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
    best, heap = {start: 0.0}, [(0.0, start)]
    while heap:
        d, n = heapq.heappop(heap)
        if d > best[n]:
            continue
        for m, c in edges[n]:
            if d + c <= limit and d + c < best.get(m, 1e18):
                best[m] = d + c
                heapq.heappush(heap, (d + c, m))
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
        if back and back[0] is w:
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
                h = height_between(reach, sources, p1[3], p1[4], p1[5] + length * f, p1[6])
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


def road_cover(chosen):
    grid = Grid(20.0)
    for w in chosen:
        for p, q in zip(w.samples, w.samples[1:]):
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


def junction_fills(chosen, arms, xy, reach, sources):
    """Round the corners where roads meet. Returns [(way, polygon, arc)], corner circles."""
    fills, corners = [], Grid(20.0)
    for n, items in arms.items():
        if len(items) < 3:
            continue
        rays = []
        for w, i, step in items:
            # Look a little way along the arm, past any tiny first segment.
            p, k = xy[n], i + step
            while 0 <= k + step < len(w.nodes) and dist(p, xy[w.nodes[k]]) < 8:
                k += step
            u = unit(p, xy[w.nodes[k]])
            rays.append((math.atan2(u[1], u[0]), u, w, dist(p, xy[w.nodes[k]])))
        rays.sort(key=lambda r: r[0])
        h = max((sources[i][1] * smooth(1 - (d - sources[i][2]) / (1.5 * sources[i][1] / GRADE))
                 for i, d in reach.get(n, {}).items()), default=0.0)
        # A disc covers the wedges between road ends that meet at an angle.
        widest = sorted(rays, key=lambda r: -r[2].hw)
        r = widest[1][2].hw
        disc = [(xy[n][0] + r * math.cos(k * math.pi / 10), xy[n][1] + r * math.sin(k * math.pi / 10))
                for k in range(21)]
        fills.append((widest[1][2], h, xy[n], disc, False))
        for (a0, u, w, la), (a1, v, o, lb) in zip(rays, rays[1:] + rays[:1]):
            gap = (a1 - a0) % (2 * math.pi)
            if not math.radians(40) < gap < math.radians(150):
                continue
            # Edge of w on the side towards o, and edge of o towards w.
            s = math.sin(gap)
            cu, cv = o.hw / s, w.hw / s
            corner = (xy[n][0] + u[0] * cu + v[0] * cv, xy[n][1] + u[1] * cu + v[1] * cv)
            radius = 4.0 if min(w.hw, o.hw) < 3.5 else 8.0
            t = min(radius / math.tan(gap / 2), 14.0, max(1.0, la - cu), max(1.0, lb - cv))
            p = (corner[0] + u[0] * t, corner[1] + u[1] * t)
            q = (corner[0] + v[0] * t, corner[1] + v[1] * t)
            arc = []
            for k in range(7):  # quadratic curve through both tangent points
                f = k / 6
                arc.append(((1 - f) ** 2 * p[0] + 2 * f * (1 - f) * corner[0] + f * f * q[0],
                            (1 - f) ** 2 * p[1] + 2 * f * (1 - f) * corner[1] + f * f * q[1]))
            fills.append((w if w.hw >= o.hw else o, h, corner, arc, w.kerb and o.kerb))
            corners.add_segment(corner, corner, t, (corner, t, h))
    return fills, corners


def simplify(points, tol=0.025, longest=60.0):
    """Drop points that a straight line between kept points already covers."""
    keep, i, n = [0], 0, len(points)
    while i < n - 1:
        j = i + 1
        while j + 1 < n and _straight(points, i, j + 1, tol, longest):
            j += 1
        keep.append(j)
        i = j
    return [points[k] for k in keep]


def _straight(points, i, j, tol, longest):
    a, b = points[i], points[j]
    dx, dy, dz = b[0] - a[0], b[1] - a[1], b[2] - a[2]
    m = dx * dx + dz * dz
    if m > longest * longest or m < 1e-9:
        return m < 1e-9
    step = max(1, (j - i) // 8)
    for k in range(i + 1, j, step):
        p = points[k]
        t = ((p[0] - a[0]) * dx + (p[2] - a[2]) * dz) / m
        if (abs((p[0] - a[0]) * dz - (p[2] - a[2]) * dx) / math.sqrt(m) > tol
                or abs(a[1] + dy * t - p[1]) > tol):
            return False
    return True


class Tiles:
    def __init__(self):
        self.tiles = defaultdict(lambda: {"roads": [], "fills": [], "strips": [], "lamps": [], "palms": [],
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

    def add_point(self, group, x, y, z, *extra):
        key = self.key(x, z)
        self.tiles[key][group].append(
            [round(x - key[0] * TILE, 2), round(y, 2), round(z - key[1] * TILE, 2), *extra])


def build_tiles(chosen, arms, xy, node_tags, reach, sources):
    tiles, cover = Tiles(), road_cover(chosen)
    fills, corners = junction_fills(chosen, arms, xy, reach, sources)
    rng = random.Random(4)

    def near_corner(x, y, z):
        return any((x - c[0]) ** 2 + (z - c[1]) ** 2 < t * t and abs(h - y) < 2.5
                   for c, t, h in corners.at(x, z))

    for w in chosen:
        for key, run in tiles.runs(simplify(w.samples)):
            ox, oz = key[0] * TILE, key[1] * TILE
            flat = [round(c, 3) for p in run
                    for c in (p[0] - ox, p[1], p[2] - oz, p[3] * p[5], p[4] * p[5])]
            tiles.tiles[key]["roads"].append([w.index, flat])

        edge = w.lanes * w.lane_w / 2
        lines = []  # kind, width, offset (left is negative), trim at corners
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
            if not w.link or w.cls == "motorway":
                inset = min(edge + 0.1, w.hw - 0.2)
                lines += [(WHITE, 0.12, -inset, True), (WHITE, 0.12, inset, True)]
        # Walk the full road at 3 m steps, so lines stop exactly where another road begins.
        for kind, width, off, trim in lines:
            emit(tiles, w, kind, width,
                 lambda p, off=off: (p[0] + p[3] * scaled(off, p, w), p[2] + p[4] * scaled(off, p, w)),
                 lambda x, y, z, p, trim=trim: covered(cover, x, y, z, w, 0.1) or (trim and near_corner(x, y, z)))
        for side in (-1, 1):
            if w.kerb:
                emit(tiles, w, KERB, 0.25,
                     lambda p: (p[0] + side * p[3] * (p[5] + 0.12), p[2] + side * p[4] * (p[5] + 0.12)),
                     lambda x, y, z, p: p[1] > 0.6 or covered(cover, x, y, z, w, 0.3) or near_corner(x, y, z))
                if side == 1 or not w.oneway:  # pavement on the outer side only
                    emit(tiles, w, PAVEMENT, 2.4,
                         lambda p: (p[0] + side * p[3] * (p[5] + 1.45), p[2] + side * p[4] * (p[5] + 1.45)),
                         lambda x, y, z, p: p[1] > 0.6 or covered(cover, x, y, z, w, 1.5) or near_corner(x, y, z))
            emit(tiles, w, PARAPET, 0.3,
                 lambda p: (p[0] + side * p[3] * (p[5] + 0.1), p[2] + side * p[4] * (p[5] + 0.1)),
                 lambda x, y, z, p: p[1] < 0.8 or covered(cover, x, y, z, w, 0.2))
        emit(tiles, w, DECK, 2 * w.hw, lambda p: (p[0], p[2]), lambda x, y, z, p: p[1] < 0.15)

        # Props
        next_lamp, next_palm, next_pillar = 15.0, 10.0, 10.0
        for p in w.samples:
            if w.kerb and p[6] > next_lamp:
                next_lamp += 35.0
                side = -1 if w.oneway else 1
                x, z = p[0] + side * p[3] * (p[5] + 0.6), p[2] + side * p[4] * (p[5] + 0.6)
                if not covered(cover, x, p[1], z, w, 0.4) and not near_corner(x, p[1], z):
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
        for i, n in enumerate(w.nodes):
            if w.cls in MAIN and node_tags.get(n, {}).get("highway") == "crossing":
                near = min(w.samples, key=lambda p: (p[0] - xy[n][0]) ** 2 + (p[2] - xy[n][1]) ** 2)
                if not covered(cover, near[0], near[1], near[2], w, 0):
                    tiles.add_point("zebras", near[0], near[1], near[2], round(near[3], 3), round(near[4], 3),
                                    round(near[5], 2))

    for w, h, corner, arc, kerb in fills:
        key = tiles.key(*corner)
        ox, oz = key[0] * TILE, key[1] * TILE
        flat = [round(c, 3) for p in [corner, *arc] for c in (p[0] - ox, p[1] - oz)]
        tiles.tiles[key]["fills"].append([w.index, round(h, 3), flat])
        if kerb and h < 0.6:
            pts = [(p[0], h, p[1], 0.0) for p in arc
                   if not covered(cover, p[0], h, p[1], None, -0.05)]
            if len(pts) == len(arc):
                tiles.add_strip(KERB, 0.25, pts)
    return tiles


def scaled(off, p, w):
    return off * p[5] / w.hw


def emit(tiles, w, kind, width, place, blocked):
    run = []
    for p in w.samples:
        x, z = place(p)
        if blocked(x, p[1], z, p):
            if len(run) > 1:
                tiles.add_strip(kind, width, simplify(run))
            run = []
        else:
            run.append((x, p[1], z, p[6]))
    if len(run) > 1:
        tiles.add_strip(kind, width, simplify(run))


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
    for i, w in enumerate(chosen):
        w.index = i
    log(f"centrelines: {sum(w.samples[-1][6] for w in chosen) / 1000:.0f} km")
    tiles = build_tiles(chosen, arms, xy, node_tags, reach, sources)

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
                   "speed": w.speed, "lanes": w.lanes, "oneway": w.oneway} for w in chosen]})
    size = sum(f.stat().st_size for f in out.rglob("*.json"))
    log(f"wrote {len(tiles.tiles)} tiles, {size / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
