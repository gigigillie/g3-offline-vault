#!/usr/bin/env python3
"""Build maps/places.tsv (the map search index) from GeoNames files.

Usage:
    python3 build-places.py cities500.txt admin1CodesASCII.txt  path/to/drive/maps/places.tsv

Downloads (free, CC BY 4.0): https://download.geonames.org/export/dump/
    cities500.zip        -> cities500.txt   (~200k places with population >= 500)
    admin1CodesASCII.txt -> state/province names
Output columns: name, ascii name, lat, lon, country code, region, population (sorted by population).
"""
import csv
import sys


def main():
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    cities_path, admin1_path, out_path = sys.argv[1:]

    regions = {}
    with open(admin1_path, encoding="utf-8") as f:
        for row in csv.reader(f, delimiter="\t", quoting=csv.QUOTE_NONE):
            if len(row) >= 2:
                regions[row[0]] = row[1]  # e.g. "US.WA" -> "Washington"

    places = []
    with open(cities_path, encoding="utf-8") as f:
        for row in csv.reader(f, delimiter="\t", quoting=csv.QUOTE_NONE):
            if len(row) < 15:
                continue
            name, ascii_name = row[1], row[2] or row[1]
            lat, lon, cc, admin1 = row[4], row[5], row[8], row[10]
            try:
                pop = int(row[14] or 0)
            except ValueError:
                pop = 0
            region = regions.get(f"{cc}.{admin1}", "")
            clean = lambda s: s.replace("\t", " ").replace("\n", " ")
            places.append((clean(name), clean(ascii_name), lat, lon, cc, clean(region), pop))

    places.sort(key=lambda p: -p[6])
    with open(out_path, "w", encoding="utf-8", newline="\n") as out:
        for p in places:
            out.write("\t".join(str(x) for x in p) + "\n")
    print(f"Wrote {len(places):,} places to {out_path}")


if __name__ == "__main__":
    main()
