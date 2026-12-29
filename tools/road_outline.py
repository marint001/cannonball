"""Finds the outer edge of roads that join, with rounded corners. Used by build_roads.py.

Around junctions the edge is where a distance field crosses zero: negative on a road, positive
beside it. Roads that meet at an angle are blended, which rounds the corner between them.
The edge is traced on a 1 m grid in 8 m blocks, in several processes.
"""
import math
from concurrent.futures import ProcessPoolExecutor

BLOCK = 8
CORNER = 8.0  # how far a rounded corner reaches along wide roads
CORNER_SMALL = 4.5
NARROW_GAP = 2.0  # parallel roads closer than this get a median strip instead of two edges
PARALLEL = 0.2  # largest sine of the angle between roads that count as side by side
LEVEL = 2.5  # roads further apart in height than this do not join

# A segment is (ax, az, bx, bz, hwa, hwb, ya, yb, group, open at a, open at b, way index, limits)


def field(x, z, y, segments):
    """Return (distance, way index, height, distance to the nearest road surface itself).

    Distances are negative on the road. The first one includes rounded corners and narrow gaps.
    """
    best = {}
    for s in segments:
        dx, dz = s[2] - s[0], s[3] - s[1]
        length = math.sqrt(dx * dx + dz * dz)
        if length < 1e-6:
            continue
        dx /= length
        dz /= length
        px, pz = x - s[0], z - s[1]
        along = px * dx + pz * dz
        side = abs(px * dz - pz * dx)
        t = min(1.0, max(0.0, along / length))
        h = s[6] + (s[7] - s[6]) * t
        if abs(h - y) > LEVEL:
            continue
        hw = s[4] + (s[5] - s[4]) * t
        over = -along if along < 0 else along - length
        if over <= 0:
            d = side - hw
        elif s[9] if along < 0 else s[10]:
            d = max(side - hw, over - 1.0)  # a free end is square
        else:
            d = math.sqrt(side * side + over * over) - hw
        for nx, nz, c in s[12]:  # does not reach past the middle of a road it runs into
            d = max(d, c - nx * x - nz * z)
        old = best.get(s[8])
        if old is None or d < old[0]:
            best[s[8]] = (d, dx, dz, hw, s[11], h)
    if not best:
        return 99.0, -1, y, 99.0
    roads = sorted(best.values())
    d, way, h = roads[0][0], roads[0][4], roads[0][5]
    for i, a in enumerate(roads):
        if a[0] > CORNER:
            break
        for b in roads[i + 1:]:
            if b[0] > CORNER + a[0]:
                break
            turn = abs(a[1] * b[2] - a[2] * b[1])
            if turn < PARALLEL and a[0] > -0.5 and a[0] + b[0] < NARROW_GAP:
                d = min(d, -0.5)
            k = (CORNER_SMALL if min(a[3], b[3]) < 3.6 else CORNER) * turn
            gap = b[0] - a[0]
            if gap < k:
                d = min(d, a[0] - (k - gap) ** 2 / (4 * k))
    return d, way, h, roads[0][0]


def _trace_block(job):
    """Pieces of the outer edge, and of the edges of bare road surfaces, in one block."""
    i, j, y, segments = job
    x0, z0 = i * BLOCK, j * BLOCK
    middle = field(x0 + BLOCK / 2, z0 + BLOCK / 2, y, segments)
    if middle[0] > BLOCK * 0.71 + 2.5 or middle[3] < -BLOCK * 0.71:
        return [], []
    grid = [[field(x0 + a, z0 + b, y, segments) for b in range(BLOCK + 1)] for a in range(BLOCK + 1)]
    return [_contour(x0, z0, [[v[k] or 1e-6 for v in row] for row in grid]) for k in (0, 3)]


def _contour(x0, z0, grid):
    """[(from key, to key, from point, to point)]"""
    out = []
    for a in range(BLOCK):
        for b in range(BLOCK):
            corners = ((a, b), (a + 1, b), (a + 1, b + 1), (a, b + 1))
            v = [grid[p][q] for p, q in corners]
            inside = [q < 0 for q in v]
            if all(inside) or not any(inside):
                continue
            leave, enter = [], []
            for k in range(4):
                m = (k + 1) % 4
                if inside[k] == inside[m]:
                    continue
                (p, q), (r, s) = corners[k], corners[m]
                t = v[k] / (v[k] - v[m])
                point = (x0 + p + (r - p) * t, z0 + q + (s - q) * t)
                key = (x0 + min(p, r), z0 + min(q, s), p == r)
                (leave if inside[k] else enter).append((k, key, point))
            for k, key, point in leave:  # join each exit to the next entry around the cell
                n = min(enter, key=lambda e: (e[0] - k) % 4)
                out.append((key, n[1], point, n[2]))
    return out


def _trace_chunk(jobs):
    return [_trace_block(job) for job in jobs]


def trace(jobs, workers):
    """Chains of points along the outer edge and along bare surfaces. jobs: [(i, j, height, segments)]"""
    size = 150
    chunks = [jobs[k:k + size] for k in range(0, len(jobs), size)]
    both = {}, {}
    with ProcessPoolExecutor(workers) as pool:
        for chunk, result in zip(chunks, pool.map(_trace_chunk, chunks)):
            for job, pieces in zip(chunk, result):
                level = round(job[2] / LEVEL)
                for links, part in zip(both, pieces):
                    for start, end, p, q in part:
                        links[(*start, level)] = ((*end, level), p, q, job[2])
    return [_join(links) for links in both]


def _join(links):
    ends = {v[0] for v in links.values()}
    chains = []
    for start in [k for k in links if k not in ends] + list(links):
        if start not in links:
            continue
        key, points, level = start, [], 0.0
        while key in links:
            key, p, q, level = links.pop(key)
            if not points:
                points.append(p)
            points.append(q)
        chains.append((points, level))
    return chains
