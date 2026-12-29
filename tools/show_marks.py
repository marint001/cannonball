"""List the road problems marked in the game (F while driving, or on the map).

Usage: python tools/show_marks.py [FILE] [--all] [--done ID ...]
FILE is optional: a road_marks.json, or a text file with what "Copy all as text" gave.
--all also lists fixed marks. --done marks problems as fixed; the game then shows them in green.

Marks may be near someone's home. Do not copy them into the repository.
"""
import argparse
import json
import os
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PBF = ROOT / "data" / "raw" / "cambodia.osm.pbf"
GAME = "Cambodia Cannonball"
SKIP = ("name", "source", "created_by")


def default_file():
    if os.name == "nt":
        base = Path(os.environ["APPDATA"]) / "Godot"
    elif sys.platform == "darwin":
        base = Path.home() / "Library/Application Support/Godot"
    else:
        base = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share")) / "godot"
    return base / "app_userdata" / GAME / "road_marks.json"


def read(path):
    """Return (whole document, True if it is the game's own file)."""
    text = path.read_text(encoding="utf-8-sig")
    try:
        return json.loads(text), True
    except json.JSONDecodeError:
        for line in text.splitlines():
            if line.strip().startswith("DATA {"):
                try:
                    return json.loads(line.strip()[5:]), False
                except json.JSONDecodeError:
                    sys.exit("The copied text is cut off. Copy it again in full.")
    sys.exit(f"{path} is damaged or not a list of marks. If it is the game's own file, try {path.name}.bak")


def write(path, doc):
    """Same steps as the game: write a new file, keep a copy, then swap."""
    fresh = path.with_name(path.name + ".new")
    fresh.write_text(json.dumps(doc, ensure_ascii=False, indent="\t"), encoding="utf-8")
    shutil.copyfile(path, path.with_name(path.name + ".bak"))
    fresh.replace(path)


def osm_tags(ids):
    if not ids or not PBF.exists():
        return {}
    from osm_pbf import read_ways
    return {i: tags for i, tags, _ in read_ways(PBF, lambda t: "highway" in t) if i in ids}


def main():
    sys.stdout.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("file", nargs="?", type=Path, default=default_file())
    parser.add_argument("--all", action="store_true", help="also list fixed marks")
    parser.add_argument("--done", nargs="+", default=[], metavar="ID", help="mark these as fixed")
    args = parser.parse_args()
    if not args.file.exists():
        sys.exit("No marks yet.")
    doc, own = read(args.file)
    marks = doc["marks"]

    if args.done:
        if not own:
            sys.exit("--done needs the game's own file, not copied text.")
        wanted = {i.upper() for i in args.done}
        missing = wanted - {m["id"] for m in marks}
        if missing:
            sys.exit(f"No mark called {', '.join(sorted(missing))}. Nothing was changed.")
        for m in marks:
            if m["id"] in wanted:
                m["status"] = "fixed"
        write(args.file, doc)
        print(f"Marked as fixed: {', '.join(sorted(wanted))}")
        return

    shown = [m for m in marks if args.all or m["status"] == "open"]
    tags = osm_tags({int(r["way"]) for m in shown for r in m["roads"]})
    print(f"{sum(m['status'] == 'open' for m in marks)} open, {len(marks)} in total")
    for m in shown:
        print(f"\n[{m['id']}] {', '.join(m['kinds']) or 'no details'}" + (" (fixed)" if m["status"] == "fixed" else ""))
        if m["note"]:
            print("  note:", m["note"].replace("\n", "\n        "))
        print(f"  middle: x={m['x']:.1f} z={m['z']:.1f}  lat/lon {m['lat']:.6f},{m['lon']:.6f}  length {m['length']:.0f} m")
        if "heading" in m:
            print(f"  marked while driving: heading {m['heading']:.0f} degrees, {m['speed']:.0f} km/h")
        for r in m["roads"]:
            way = int(r["way"])
            state = "not built" if r["small"] else f"{r['lanes']:.0f} lanes, {r['width']} m wide"
            print(f"  way {way}: {r['name_en'] or r['name'] or 'unnamed'} [{r['class']}] {state}, "
                  f"{r['from']:.0f} to {r['to']:.0f} m of {r['way_length']:.0f} m")
            if way in tags:
                print("    OSM:", ", ".join(f"{k}={v}" for k, v in tags[way].items() if not k.startswith(SKIP)))


if __name__ == "__main__":
    main()
