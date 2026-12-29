"""Download the OpenStreetMap extract for Cambodia into data/raw/.

Usage: python tools/fetch_osm.py [--force]

Map data (c) OpenStreetMap contributors, ODbL 1.0. Extract by Geofabrik.
"""
import hashlib
import sys
import urllib.request
from pathlib import Path

URL = "https://download.geofabrik.de/asia/cambodia/cambodia-latest.osm.pbf"
OUT = Path(__file__).resolve().parent.parent / "data" / "raw" / "cambodia.osm.pbf"


def main():
    if OUT.exists() and "--force" not in sys.argv:
        print(f"Already downloaded: {OUT} (use --force to refresh)")
        return
    OUT.parent.mkdir(parents=True, exist_ok=True)
    part = OUT.with_suffix(".part")
    digest = hashlib.md5()
    with urllib.request.urlopen(URL, timeout=60) as src, open(part, "wb") as dst:
        # "latest" redirects to a dated file; check against that file's own checksum.
        final_url = src.geturl()
        while chunk := src.read(1 << 20):
            dst.write(chunk)
            digest.update(chunk)
    with urllib.request.urlopen(final_url + ".md5", timeout=60) as r:
        expected = r.read().decode().split()[0]
    if digest.hexdigest() != expected:
        part.unlink()
        sys.exit("Checksum mismatch, download discarded. Try again.")
    part.replace(OUT)
    print(f"Saved {OUT} ({OUT.stat().st_size / 1e6:.1f} MB) from {final_url}")


if __name__ == "__main__":
    main()
