#!/usr/bin/env python3
"""Build assets/data/world_map.json from Natural Earth 50m map units (public domain)
and download missing 80px country flag PNGs into data/databases/default/images_countries/.

Covers every sovereign country / football nation across all 9 scouting regions so
Youth Scouts can operate in any country worldwide and entire continents highlight cleanly.
"""
import concurrent.futures
import json
import math
import pathlib
import sqlite3
import urllib.request

URL = "https://raw.githubusercontent.com/nvkelso/natural-earth-vector/master/geojson/ne_50m_admin_0_map_units.geojson"
ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "assets" / "data" / "world_map.json"
FLAGS_DIR = ROOT / "data" / "databases" / "default" / "images_countries"
DB_PATH = ROOT / "data" / "databases" / "default" / "open_football.sqlite"

LON_MIN, LON_MAX = -168.0, 180.0
LAT_MIN, LAT_MAX = -56.0, 75.0

# Explicit regional overrides for Europe & transcontinental nations (rest use NE CONTINENT/SUBREGION)
EUROPE_REGIONS = {
    "England": "british-isles",
    "Scotland": "british-isles",
    "Wales": "british-isles",
    "Northern Ireland": "british-isles",
    "Ireland": "british-isles",
    "Norway": "north-europe",
    "Sweden": "north-europe",
    "Denmark": "north-europe",
    "Finland": "north-europe",
    "Iceland": "north-europe",
    "Faroe Islands": "north-europe",
    "France": "west-europe",
    "Germany": "west-europe",
    "Netherlands": "west-europe",
    "Belgium": "west-europe",
    "Austria": "west-europe",
    "Switzerland": "west-europe",
    "Luxembourg": "west-europe",
    "Liechtenstein": "west-europe",
    "Monaco": "west-europe",
    "Spain": "south-europe",
    "Italy": "south-europe",
    "Portugal": "south-europe",
    "Türkiye": "south-europe",
    "Greece": "south-europe",
    "Croatia": "south-europe",
    "Serbia": "south-europe",
    "Albania": "south-europe",
    "North Macedonia": "south-europe",
    "Montenegro": "south-europe",
    "Kosovo": "south-europe",
    "Slovenia": "south-europe",
    "Bosnia-Herzegovina": "south-europe",
    "Malta": "south-europe",
    "Cyprus": "south-europe",
    "San Marino": "south-europe",
    "Andorra": "south-europe",
    "Gibraltar": "south-europe",
    "Russia": "east-europe",
    "Ukraine": "east-europe",
    "Belarus": "east-europe",
    "Poland": "east-europe",
    "Czech Republic": "east-europe",
    "Slovakia": "east-europe",
    "Hungary": "east-europe",
    "Romania": "east-europe",
    "Bulgaria": "east-europe",
    "Moldova": "east-europe",
    "Estonia": "east-europe",
    "Latvia": "east-europe",
    "Lithuania": "east-europe",
    "Armenia": "east-europe",
    "Azerbaijan": "east-europe",
    "Georgia": "east-europe",
    "Kazakhstan": "east-europe",
    "Israel": "asia-pacific",
}

# Normalize Natural Earth NAME/SUBUNIT/ADMIN -> clean display name (matching DB where possible)
NE_ALIASES = {
    "United States of America": "United States",
    "Czechia": "Czech Republic",
    "Turkey": "Türkiye",
    "Macedonia": "North Macedonia",
    "N. Ireland": "Northern Ireland",
    "Northern Ireland": "Northern Ireland",
    "Taiwan": "Chinese Taipei",
    "Hong Kong": "Hongkong",
    "Republic of Serbia": "Serbia",
    "Faroe Is.": "Faroe Islands",
    "Bosnia and Herz.": "Bosnia-Herzegovina",
    "Bosnia and Herzegovina": "Bosnia-Herzegovina",
    "Côte d'Ivoire": "Cote d'Ivoire",
    "Ivory Coast": "Cote d'Ivoire",
    "Dem. Rep. Congo": "DR Congo",
    "Democratic Republic of the Congo": "DR Congo",
    "Republic of the Congo": "Congo",
    "Central African Rep.": "Central African Republic",
    "S. Sudan": "South Sudan",
    "Eq. Guinea": "Equatorial Guinea",
    "eSwatini": "Eswatini",
    "Swaziland": "Eswatini",
    "Cabo Verde": "Cape Verde",
    "W. Sahara": "Western Sahara",
    "Somaliland": "Somalia",
    "N. Cyprus": "Cyprus",
    "Dominican Rep.": "Dominican Republic",
    "South Korea": "Korea, South",
    "Republic of Korea": "Korea, South",
    "North Korea": "Korea, North",
    "Dem. Rep. Korea": "Korea, North",
    "United Arab Emirates": "United Arab Emirates",
    "Solomon Is.": "Solomon Islands",
    "Timor-Leste": "Timor-Leste",
    "Lao PDR": "Laos",
    "Brunei": "Brunei Darussalam",
    "Flemish Region": "Belgium",
    "Walloon Region": "Belgium",
    "Brussels Capital Region": "Belgium",
    "Flemish": "Belgium",
    "Walloon": "Belgium",
    "Brussels": "Belgium",
    "Federation of Bosnia and Herzegovina": "Bosnia-Herzegovina",
    "Republika Srpska": "Bosnia-Herzegovina",
    "Brcko District": "Bosnia-Herzegovina",
    "Caribbean Netherlands": None,
    "Antarctica": None,
    "Greenland": None,
    "Falkland Is.": None,
    "Fr. S. Antarctic Lands": None,
    "New Caledonia": "New Caledonia",
    "French Guiana": None,
    "Western Sahara": None,
    "Vatican": None,
    "Aland": None,
    "Guernsey": None,
    "Jersey": None,
    "Isle of Man": None,
    "Svalbard": None,
}

# ISO2 overrides where NE has "-99" or subunits share GB
ISO2_OVERRIDES = {
    "England": "gb-eng",
    "Scotland": "gb-sct",
    "Wales": "gb-wls",
    "Northern Ireland": "gb-nir",
    "France": "fr",
    "Norway": "no",
    "Kosovo": "xk",
    "Chinese Taipei": "tw",
    "Hongkong": "hk",
    "Cote d'Ivoire": "ci",
    "DR Congo": "cd",
    "Congo": "cg",
    "Korea, South": "kr",
    "Korea, North": "kp",
    "Bosnia-Herzegovina": "ba",
    "North Macedonia": "mk",
    "Türkiye": "tr",
    "Cape Verde": "cv",
    "Eswatini": "sz",
    "South Sudan": "ss",
    "Cyprus": "cy",
    "Somalia": "so",
    "Puerto Rico": "pr",
    "Gibraltar": "gi",
    "San Marino": "sm",
    "Andorra": "ad",
    "Malta": "mt",
    "Luxembourg": "lu",
    "Liechtenstein": "li",
    "Singapore": "sg",
    "Faroe Islands": "fo",
}

FALLBACK_MICROSTATES = {
    "Gibraltar": ("south-europe", "gi", -5.35, 36.14),
    "San Marino": ("south-europe", "sm", 12.46, 43.94),
    "Andorra": ("south-europe", "ad", 1.52, 42.51),
    "Malta": ("south-europe", "mt", 14.51, 35.90),
    "Luxembourg": ("west-europe", "lu", 6.13, 49.81),
    "Liechtenstein": ("west-europe", "li", 9.55, 47.14),
    "Singapore": ("asia-pacific", "sg", 103.82, 1.35),
    "Hongkong": ("asia-pacific", "hk", 114.17, 22.32),
    "Faroe Islands": ("north-europe", "fo", -6.91, 62.01),
    "Cape Verde": ("africa", "cv", -23.60, 15.12),
    "Comoros": ("africa", "km", 43.33, -11.65),
    "Mauritius": ("africa", "mu", 57.55, -20.35),
    "Seychelles": ("africa", "sc", 55.49, -4.68),
    "Sao Tome and Principe": ("africa", "st", 6.61, 0.19),
    "Bahrain": ("asia-pacific", "bh", 50.55, 26.07),
    "Maldives": ("asia-pacific", "mv", 73.22, 3.20),
    "Barbados": ("north-america", "bb", -59.54, 13.19),
    "Curacao": ("north-america", "cw", -68.99, 12.17),
    "Trinidad and Tobago": ("north-america", "tt", -61.22, 10.69),
}

# Custom zoom viewboxes [lon0, lat0, lon1, lat1] per region
REGION_BOXES = {
    "british-isles": (-11.5, 49.0, 2.5, 61.5),
    "north-europe": (-25.5, 53.5, 33.0, 72.0),
    "west-europe": (-6.5, 41.5, 18.0, 56.0),
    "south-europe": (-11.0, 34.0, 45.5, 48.0),
    "east-europe": (12.5, 38.0, 92.0, 68.5),
    "north-america": (-145.0, 6.0, -52.0, 68.0),
    "latin-america": (-84.0, -56.0, -33.0, 14.0),
    "africa": (-22.0, -36.5, 55.0, 38.5),
    "asia-pacific": (32.0, -48.0, 179.0, 55.0),
}

REGION_PINS = {
    "british-isles": (-3.0, 54.0),
    "north-europe": (15.0, 62.5),
    "west-europe": (7.5, 49.0),
    "south-europe": (13.0, 40.5),
    "east-europe": (38.0, 53.0),
    "north-america": (-100.0, 38.0),
    "latin-america": (-60.0, -16.0),
    "africa": (19.0, 4.0),
    "asia-pacific": (108.0, 22.0),
}

PIN_OVERRIDES = {
    "Russia": (40.0, 56.0),
    "United States": (-98.0, 39.5),
    "Canada": (-105.0, 56.0),
    "Mexico": (-102.0, 23.5),
    "France": (2.3, 46.6),
    "Norway": (9.5, 61.5),
    "Indonesia": (114.0, -2.0),
    "Japan": (138.5, 36.5),
    "Chile": (-71.0, -33.5),
    "Malaysia": (102.0, 4.2),
    "New Zealand": (172.5, -42.0),
    "South Africa": (24.5, -29.0),
}


def project(lon: float, lat: float) -> tuple[float, float]:
    lon_c = max(LON_MIN, min(LON_MAX, lon))
    lat_c = max(LAT_MIN, min(LAT_MAX, lat))
    x = (lon_c - LON_MIN) / (LON_MAX - LON_MIN)
    y = (LAT_MAX - lat_c) / (LAT_MAX - LAT_MIN)
    return (x, y)


def rdp(pts: list[tuple[float, float]], eps: float) -> list[tuple[float, float]]:
    if len(pts) <= 3:
        return pts
    x0, y0 = pts[0]
    x1, y1 = pts[-1]
    dx, dy = x1 - x0, y1 - y0
    denom = math.hypot(dx, dy)
    best_d = -1.0
    best_i = 0
    for i in range(1, len(pts) - 1):
        px, py = pts[i]
        d = math.hypot(px - x0, py - y0) if denom < 1e-12 else abs(dy * px - dx * py + x1 * y0 - y1 * x0) / denom
        if d > best_d:
            best_d = d
            best_i = i
    if best_d > eps:
        return rdp(pts[: best_i + 1], eps)[:-1] + rdp(pts[best_i:], eps)
    return [pts[0], pts[-1]]


def poly_area(pts: list[tuple[float, float]]) -> float:
    a = 0.0
    n = len(pts)
    for i in range(n):
        x0, y0 = pts[i]
        x1, y1 = pts[(i + 1) % n]
        a += x0 * y1 - x1 * y0
    return abs(a) * 0.5


def poly_centroid(pts: list[tuple[float, float]]) -> tuple[float, float]:
    return (sum(p[0] for p in pts) / len(pts), sum(p[1] for p in pts) / len(pts))


def clean_ring(raw_ring: list, eps: float) -> list[tuple[float, float]]:
    proj = [project(float(c[0]), float(c[1])) for c in raw_ring]
    if len(proj) < 4:
        return []
    if proj[0] == proj[-1]:
        proj = proj[:-1]
    if len(proj) < 3:
        return []
    x0, y0 = proj[0]
    far_i = max(range(1, len(proj)), key=lambda i: (proj[i][0] - x0) ** 2 + (proj[i][1] - y0) ** 2)
    simp = rdp(proj[: far_i + 1], eps)[:-1] + rdp(proj[far_i:] + [proj[0]], eps)[:-1]
    out: list[tuple[float, float]] = []
    for x, y in simp:
        qx, qy = round(x, 4), round(y, 4)
        if not out or (qx != out[-1][0] or qy != out[-1][1]):
            out.append((qx, qy))
    if len(out) >= 2 and out[0] == out[-1]:
        out.pop()
    return out if len(out) >= 3 else []


def classify_region(name: str, continent: str) -> str | None:
    if name in EUROPE_REGIONS:
        return EUROPE_REGIONS[name]
    if continent == "Africa":
        return "africa"
    if continent == "South America":
        return "latin-america"
    if continent == "North America":
        return "north-america"
    if continent in ("Asia", "Oceania"):
        return "asia-pacific"
    if continent == "Europe":
        return "east-europe"
    return None


def download_flag(iso2: str) -> tuple[str, bool]:
    dest = FLAGS_DIR / f"iso_{iso2}.png"
    if dest.exists() and dest.stat().st_size > 100:
        return (iso2, True)
    url = f"https://flagcdn.com/w80/{iso2}.png"
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "OpenFootball/1.0"})
        data = urllib.request.urlopen(req, timeout=10).read()
        if data[:4] == b"\x89PNG":
            dest.write_bytes(data)
            return (iso2, True)
    except Exception:
        pass
    return (iso2, False)


def main() -> None:
    print(f"Downloading {URL} ...")
    data = json.loads(urllib.request.urlopen(URL, timeout=30).read())

    # Load existing DB countries so we know which ones already have TM ids/flags
    db_countries: dict[str, int] = {}
    if DB_PATH.exists():
        con = sqlite3.connect(str(DB_PATH))
        for cid, cname in con.execute("SELECT id, name FROM countries").fetchall():
            db_countries[str(cname)] = int(cid)
        con.close()

    by_country: dict[str, dict] = {}
    background: list[list[list[float]]] = []

    for feat in data["features"]:
        props = feat["properties"]
        continent = props.get("CONTINENT") or ""
        if continent == "Antarctica" or props.get("ADMIN") == "Antarctica":
            continue
        geom = feat.get("geometry")
        if not geom:
            continue

        raw_name = props.get("NAME") or props.get("SUBUNIT") or props.get("ADMIN") or ""
        if raw_name in NE_ALIASES:
            canon = NE_ALIASES[raw_name]
        else:
            admin = props.get("ADMIN") or ""
            canon = NE_ALIASES.get(admin, raw_name) if admin in NE_ALIASES and raw_name not in EUROPE_REGIONS else raw_name
        if not canon:
            # Keep Greenland / Western Sahara / etc. in neutral background landmass
            raw_polys = [geom["coordinates"][0]] if geom["type"] == "Polygon" else [p[0] for p in geom["coordinates"]]
            for ring in raw_polys:
                lons = [float(c[0]) for c in ring]
                if max(lons) - min(lons) > 180.0:
                    continue
                cleaned = clean_ring(ring, 0.0028)
                if cleaned and poly_area(cleaned) >= 0.000018:
                    background.append([[p[0], p[1]] for p in cleaned])
            continue

        # Skip tiny non-sovereign dependencies unless already in DB or explicit list
        ftype = props.get("TYPE") or ""
        is_explicit = canon in EUROPE_REGIONS or canon in db_countries or canon in FALLBACK_MICROSTATES
        if not is_explicit and ftype in ("Dependency", "Lease", "Overlay", "Indeterminate"):
            raw_polys = [geom["coordinates"][0]] if geom["type"] == "Polygon" else [p[0] for p in geom["coordinates"]]
            for ring in raw_polys:
                lons = [float(c[0]) for c in ring]
                if max(lons) - min(lons) > 180.0:
                    continue
                cleaned = clean_ring(ring, 0.0028)
                if cleaned and poly_area(cleaned) >= 0.000018:
                    background.append([[p[0], p[1]] for p in cleaned])
            continue

        rid = classify_region(canon, continent)
        if not rid:
            continue

        iso2 = ISO2_OVERRIDES.get(canon, (props.get("ISO_A2_EH") or props.get("ISO_A2") or "").lower())
        if len(iso2) < 2 or iso2 == "-99":
            iso2 = ""

        raw_polys = [geom["coordinates"][0]] if geom["type"] == "Polygon" else [p[0] for p in geom["coordinates"]]
        is_euro = "europe" in rid or rid == "british-isles"
        for ring in raw_polys:
            lons = [float(c[0]) for c in ring]
            if max(lons) - min(lons) > 180.0:
                continue
            if is_euro and canon not in ("Russia", "Iceland", "Faroe Islands"):
                avg_lon = sum(lons) / len(lons)
                avg_lat = sum(float(c[1]) for c in ring) / len(ring)
                if avg_lon < -32.0 or avg_lat < 26.0:
                    continue
            if canon == "United States":
                avg_lon = sum(lons) / len(lons)
                avg_lat = sum(float(c[1]) for c in ring) / len(ring)
                if avg_lon < -165.0 and avg_lat < 30.0:
                    continue
            cleaned = clean_ring(ring, 0.0018)
            if not cleaned:
                cleaned = clean_ring(ring, 0.0004)
            if not cleaned:
                continue
            area = poly_area(cleaned)
            entry = by_country.setdefault(canon, {"region": rid, "iso2": iso2, "polys": []})
            if not entry["iso2"] and iso2:
                entry["iso2"] = iso2
            entry["polys"].append((area, cleaned))

    # Ensure fallback microstates exist
    for cname, (rid, iso2, lon, lat) in FALLBACK_MICROSTATES.items():
        if cname not in by_country or not by_country[cname]["polys"]:
            px, py = project(lon, lat)
            r = 0.0022
            diamond = [
                (round(px, 4), round(py - r, 4)),
                (round(px + r, 4), round(py, 4)),
                (round(px, 4), round(py + r, 4)),
                (round(px - r, 4), round(py, 4)),
            ]
            by_country[cname] = {"region": rid, "iso2": iso2, "polys": [(r * r * 2.0, diamond)]}

    countries_out: dict[str, dict] = {}
    need_flags: list[str] = []
    for cname in sorted(by_country.keys()):
        entry = by_country[cname]
        polys_with_area = sorted(entry["polys"], key=lambda t: t[0], reverse=True)
        biggest_area = polys_with_area[0][0]
        cx, cy = poly_centroid(polys_with_area[0][1])
        pin = [round(cx, 4), round(cy, 4)]
        if cname in PIN_OVERRIDES:
            px, py = project(*PIN_OVERRIDES[cname])
            pin = [round(px, 4), round(py, 4)]
        kept: list[list[list[float]]] = []
        for area, pts in polys_with_area[:10]:
            if len(kept) == 0 or area >= max(0.000022, biggest_area * 0.018):
                kept.append([[p[0], p[1]] for p in pts])
        iso2 = entry["iso2"]
        countries_out[cname] = {
            "region": entry["region"],
            "iso2": iso2,
            "pin": pin,
            "polys": kept,
        }
        if iso2 and cname not in db_countries:
            need_flags.append(iso2)

    regions_out: dict[str, dict] = {}
    for rid, (lon0, lat0, lon1, lat1) in REGION_BOXES.items():
        x0, y1 = project(lon0, lat0)
        x1, y0 = project(lon1, lat1)
        px, py = project(*REGION_PINS[rid])
        regions_out[rid] = {
            "box": [round(x0, 4), round(y0, 4), round(x1, 4), round(y1, 4)],
            "pin": [round(px, 4), round(py, 4)],
        }

    payload = {
        "regions": regions_out,
        "countries": countries_out,
        "background": background,
    }
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_text(json.dumps(payload, separators=(",", ":")), encoding="utf-8")

    # Download missing flags for non-DB countries in parallel
    FLAGS_DIR.mkdir(parents=True, exist_ok=True)
    ok_flags = 0
    if need_flags:
        with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
            for iso2, ok in pool.map(download_flag, sorted(set(need_flags))):
                if ok:
                    ok_flags += 1
    by_reg = {}
    for cdata in countries_out.values():
        by_reg[cdata["region"]] = by_reg.get(cdata["region"], 0) + 1
    total_polys = len(background) + sum(len(v["polys"]) for v in countries_out.values())
    print(f"Wrote {OUT} ({OUT.stat().st_size / 1024:.1f} KB, {len(countries_out)} countries, {total_polys} polys)")
    print(f"Regions: {by_reg}")
    print(f"Flags downloaded/verified for non-DB countries: {ok_flags}/{len(set(need_flags))}")


if __name__ == "__main__":
    main()
