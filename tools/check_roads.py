"""Checks the generated roads for things a driver would hit or fall into.

Usage: python tools/check_roads.py
Every road is followed lane by lane. Reports barriers and kerbs standing on a lane, and steep steps.
Prints map positions (x, z) that tests/world_view.gd can show.
"""
import json
import math
from collections import defaultdict
from pathlib import Path

WORLD = Path(__file__).resolve().parent.parent / "data" / "world"
KERB, PAVEMENT, MEDIAN, ASPHALT = range(4)
PARAPET, WALL = 4, 7
CELL = 10.0


def main():
    index = json.loads((WORLD / "index.json").read_text(encoding="utf-8"))
    solids, roads, surfaces = defaultdict(list), [], defaultdict(list)
    size = index["tile_size"]
    for i, j in index["tiles"]:
        t = json.loads((WORLD / "tiles" / f"{i}_{j}.json").read_text(encoding="utf-8"))
        ox, oz = i * size, j * size

        def add(kind, a, b, ha, hb):
            for x in range(int(min(a[0], b[0]) // CELL) - 0, int(max(a[0], b[0]) // CELL) + 1):
                for z in range(int(min(a[2], b[2]) // CELL), int(max(a[2], b[2]) // CELL) + 1):
                    solids[x, z].append((kind, a, b, ha, hb))

        for kind, flat in t["raised"]:
            if kind != ASPHALT:
                pts = [((flat[k] + ox, flat[k + 1], flat[k + 2] + oz), math.hypot(flat[k + 3], flat[k + 4]))
                       for k in range(0, len(flat), 5)]
                for (a, ha), (b, hb) in zip(pts, pts[1:]):
                    add(kind, a, b, ha, hb)
        for kind, width, _, flat in t["strips"]:
            if kind == PARAPET:
                pts = [(flat[k] + ox, flat[k + 1], flat[k + 2] + oz) for k in range(0, len(flat), 3)]
                for a, b in zip(pts, pts[1:]):
                    add("barrier", a, b, width / 2, width / 2)
            elif kind == WALL:  # both sides of an open cutting; they stand 0.9 m above the ground
                pts = [(flat[k] + ox, 0.0, flat[k + 2] + oz) for k in range(0, len(flat), 3) if flat[k + 1] < -0.1]
                for a, b in zip(pts, pts[1:]):
                    add("cutting wall", a, b, width / 2, width / 2)
        for number, flat in t["roads"]:
            roads.append((number, [(flat[k] + ox, flat[k + 1], flat[k + 2] + oz, flat[k + 3], flat[k + 4])
                                   for k in range(0, len(flat), 7)]))
    for number, pts in roads:
        for a, b in zip(pts, pts[1:]):
            wide = max(math.hypot(*a[3:]), math.hypot(*b[3:]))
            for x in range(int((min(a[0], b[0]) - wide) // CELL), int((max(a[0], b[0]) + wide) // CELL) + 1):
                for z in range(int((min(a[2], b[2]) - wide) // CELL), int((max(a[2], b[2]) + wide) // CELL) + 1):
                    surfaces[x, z].append((number, a, b))
    found, metres = defaultdict(list), 0.0
    for number, pts in roads:
        info = index["roads"][number]
        for p, q in zip(pts, pts[1:]):
            length = math.hypot(q[0] - p[0], q[2] - p[2])
            metres += length
            if length > 2.0 and abs(q[1] - p[1]) / length > 0.12:
                found["steep"].append((info, p[0], p[2]))
            for k in range(max(1, int(length // 2))):
                f = (k + 0.5) / max(1, int(length // 2))
                c = [p[n] + (q[n] - p[n]) * f for n in range(5)]
                for off in (-0.6, -0.3, 0.0, 0.3, 0.6):  # stay off the outer edge, where kerbs belong
                    x, y, z = c[0] + c[3] * off, c[1], c[2] + c[4] * off
                    for other, a, b in surfaces[int(x // CELL), int(z // CELL)]:
                        dx, dz = b[0] - a[0], b[2] - a[2]
                        m = dx * dx + dz * dz
                        if other == number or m < 1e-6:
                            continue
                        t = ((x - a[0]) * dx + (z - a[2]) * dz) / m
                        # Another road's surface 0.3 to 3 m above this lane: a ledge to drive into.
                        if 0 <= t <= 1 and 0.3 < a[1] + (b[1] - a[1]) * t - y < 3.0:
                            wide = math.hypot(a[3] + (b[3] - a[3]) * t, a[4] + (b[4] - a[4]) * t)
                            if abs((x - a[0]) * dz - (z - a[2]) * dx) / math.sqrt(m) < wide - 0.3:
                                found["ledge"].append((info, x, z))
                    for kind, a, b, ha, hb in solids.get((int(x // CELL), int(z // CELL)), ()):
                        dx, dz = b[0] - a[0], b[2] - a[2]
                        m = dx * dx + dz * dz
                        if m < 1e-6:
                            continue
                        t = ((x - a[0]) * dx + (z - a[2]) * dz) / m
                        if 0 <= t <= 1 and abs(a[1] + (b[1] - a[1]) * t - y) < 1.2:
                            if abs((x - a[0]) * dz - (z - a[2]) * dx) / math.sqrt(m) < ha + (hb - ha) * t:
                                name = {KERB: "kerb", PAVEMENT: "pavement", MEDIAN: "median"}.get(kind, kind)
                                found[name].append((info, x, z))
    print(f"Checked {metres / 1000:.0f} km of road")
    for name, items in found.items():
        places = {}
        for info, x, z in items:
            places.setdefault((round(x / 25), round(z / 25)), (info, x, z))
        print(f"{name} on the road: {len(places)} places")
        for info, x, z in list(places.values())[:12]:
            print(f"  {x:.0f},{z:.0f}  way {info['id']}  {info['name_en'] or info['class']}")


if __name__ == "__main__":
    main()
