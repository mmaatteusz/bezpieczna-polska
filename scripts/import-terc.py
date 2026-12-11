"""Generate the mobile TERC dictionary from a full GUS TERC CSV export."""

import argparse
import csv
import json
from pathlib import Path


def area_name(row):
    name = row["NAZWA"]
    kind = row["NAZWA_DOD"]
    if kind == "województwo":
        return name.capitalize()
    if kind == "powiat":
        return f"powiat {name}"
    if row["GMI"]:
        kind = kind.split(",")[0]
        return f"{kind} {name}"
    return name


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    args = parser.parse_args()
    mobile = Path(__file__).resolve().parents[1] / "mobile"

    areas = {}
    with args.csv.open(encoding="utf-8-sig", newline="") as stream:
        for row in csv.DictReader(stream, delimiter=";"):
            code = "".join(row[field] for field in ("WOJ", "POW", "GMI", "RODZ"))
            if not (code.isascii() and code.isdigit() and len(code) in (2, 4, 7)):
                parser.error(f"Niepoprawny kod TERC: {code}")
            if code in areas or not row["NAZWA"].strip():
                parser.error(f"Powtórzony kod lub pusta nazwa: {code}")
            areas[code] = area_name(row)

    boundaries = json.loads(
        (mobile / "assets/poland_warning_boundaries.geojson").read_text(encoding="utf-8")
    )
    missing = {
        feature["properties"]["teryt"]
        for feature in boundaries["features"]
        if feature["properties"]["teryt"] != "PL"
    } - areas.keys()
    if missing:
        parser.error(f"Brak kodów używanych na mapie: {', '.join(sorted(missing))}")
    if not any(len(code) == 7 for code in areas):
        parser.error("Brak jednostek gminnych. Użyj pełnego eksportu TERC.")

    (mobile / "assets/poland_terc.json").write_text(
        json.dumps(areas, ensure_ascii=False, sort_keys=True, indent=2) + "\n",
        encoding="utf-8",
    )


if __name__ == "__main__":
    main()
