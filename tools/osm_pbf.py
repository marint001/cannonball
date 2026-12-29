"""Small reader for OpenStreetMap .pbf files. Standard library only.

Reads what the road builder needs: tagged ways, node positions and node tags.
Format: https://wiki.openstreetmap.org/wiki/PBF_Format
"""
import struct
import zlib


def _varint(buf, pos):
    result = shift = 0
    while True:
        b = buf[pos]
        pos += 1
        result |= (b & 0x7F) << shift
        if b < 0x80:
            return result, pos
        shift += 7


def _fields(buf):
    """Yield (field number, value) for one protobuf message."""
    pos, end = 0, len(buf)
    while pos < end:
        key, pos = _varint(buf, pos)
        wire = key & 7
        if wire == 0:
            val, pos = _varint(buf, pos)
        elif wire == 2:
            size, pos = _varint(buf, pos)
            val = buf[pos:pos + size]
            pos += size
        elif wire == 1:
            val, pos = buf[pos:pos + 8], pos + 8
        elif wire == 5:
            val, pos = buf[pos:pos + 4], pos + 4
        else:
            raise ValueError(f"unsupported wire type {wire}")
        yield key >> 3, val


def _packed(buf):
    out, cur, shift = [], 0, 0
    for b in buf:
        cur |= (b & 0x7F) << shift
        if b < 0x80:
            out.append(cur)
            cur = shift = 0
        else:
            shift += 7
    return out


def _deltas(buf):
    """Packed, zigzag-encoded, delta-coded integers."""
    out, total = [], 0
    for v in _packed(buf):
        total += (v >> 1) ^ -(v & 1)
        out.append(total)
    return out


def _blocks(path):
    with open(path, "rb") as f:
        while head := f.read(4):
            header = dict(_fields(f.read(struct.unpack(">I", head)[0])))
            blob = dict(_fields(f.read(header[3])))
            if bytes(header[1]) != b"OSMData":
                continue
            yield zlib.decompress(blob[3]) if 3 in blob else bytes(blob[1])


def _split(block):
    """Return (strings, groups, granularity, lat offset, lon offset)."""
    strings, groups, gran, lat0, lon0 = [], [], 100, 0, 0
    for num, val in _fields(block):
        if num == 1:
            strings = [bytes(v).decode("utf-8", "replace") for n, v in _fields(val) if n == 1]
        elif num == 2:
            groups.append(val)
        elif num == 17:
            gran = val
        elif num == 19:
            lat0 = val - (1 << 64) if val >> 63 else val
        elif num == 20:
            lon0 = val - (1 << 64) if val >> 63 else val
    return strings, groups, gran, lat0, lon0


def read_ways(path, keep):
    """Return [(id, tags, node ids)] for ways where keep(tags) is true."""
    ways = []
    for block in _blocks(path):
        strings, groups, *_ = _split(block)
        for group in groups:
            for num, val in _fields(group):
                if num != 3:
                    continue
                way = dict(_fields(val))
                if 2 not in way:
                    continue
                tags = {strings[k]: strings[v] for k, v in zip(_packed(way[2]), _packed(way[3]))}
                if keep(tags):
                    ways.append((way[1], tags, _deltas(way[8])))
    return ways


def read_nodes(path, wanted, tag_key=None):
    """Return ({id: (lat, lon)}, {id: tags}) for the wanted node ids.

    Tags are returned only for wanted nodes that carry tag_key.
    """
    coords, tagged = {}, {}
    for block in _blocks(path):
        strings, groups, gran, lat0, lon0 = _split(block)
        for group in groups:
            for num, val in _fields(group):
                if num != 2:
                    continue
                dense = dict(_fields(val))
                ids = _deltas(dense[1])
                hits = [i for i, n in enumerate(ids) if n in wanted]
                if not hits:
                    continue
                lats, lons = _deltas(dense[8]), _deltas(dense[9])
                for i in hits:
                    coords[ids[i]] = ((lat0 + gran * lats[i]) * 1e-9, (lon0 + gran * lons[i]) * 1e-9)
                if tag_key and 10 in dense:
                    kv, i, node = _packed(dense[10]), 0, 0
                    while i < len(kv):
                        tags = {}
                        while kv[i]:
                            tags[strings[kv[i]]] = strings[kv[i + 1]]
                            i += 2
                        i += 1
                        if tag_key in tags and ids[node] in wanted:
                            tagged[ids[node]] = tags
                        node += 1
    return coords, tagged
