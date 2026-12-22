#!/usr/bin/env python3
"""Export developer's real football data into a valid OpenFootball patch folder.

Supports two modes:
  --type overlay   (default) Dogfooding cosmetic overlay patch: tournaments.json,
                   teams.json, players.tsv, kits.json, emblems/, tournaments/,
                   faces/, music/ (music_mode="replace" when music included).
  --type database  Full DB datapack: database/open_football.sqlite, eligibility,
                   manifest, database/data/*.json + root cosmetics.

Source directory (--source-dir / OF_REAL_SOURCE_DIR) is opened strictly read-only.

Usage:
  python tools/export_real_patch.py --source-dir ../open_football --out /tmp/real_overlay
  python tools/export_real_patch.py --source-dir ../open_football --out /tmp/real_db --type database
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import sqlite3
from pathlib import Path
from typing import Any

RUNTIME_DATA_JSONS = [
    "competitions.json",
    "confederations.json",
    "league_regulations.json",
    "league_pyramids.json",
    "continental_2026.json",
    "europe_2026_27.json",
    "club_coefficients.json",
    "country_coefficients.json",
    "intl_calendar.json",
]

REAL_CONTINENTAL_NAMES: dict[str, dict[str, str]] = {
    "CL":     {"name": "UEFA Champions League", "short_name": "UCL"},
    "EL":     {"name": "UEFA Europa League", "short_name": "UEL"},
    "UCOL":   {"name": "UEFA Conference League", "short_name": "UECL"},
    "ESC":    {"name": "UEFA Super Cup", "short_name": "USC"},
    "CLI":    {"name": "Copa Libertadores", "short_name": "LIB"},
    "CS":     {"name": "Copa Sudamericana", "short_name": "SUD"},
    "RECO":   {"name": "Recopa Sudamericana", "short_name": "REC"},
    "CCL":    {"name": "CONCACAF Champions Cup", "short_name": "CCC"},
    "ACLE":   {"name": "AFC Champions League Elite", "short_name": "ACLE"},
    "ACL2":   {"name": "AFC Champions League Two", "short_name": "ACL2"},
    "AFCP":   {"name": "AFC Challenge League", "short_name": "AFCP"},
    "CAF_CL": {"name": "CAF Champions League", "short_name": "CAF CL"},
    "CAF_CC": {"name": "CAF Confederation Cup", "short_name": "CAF CC"},
    "OFC_CL": {"name": "OFC Champions League", "short_name": "OFC CL"},
}

REAL_CONFEDERATIONS: dict[str, str] = {
    "UEFA": "UEFA",
    "CONMEBOL": "CONMEBOL",
    "CONCACAF": "CONCACAF",
    "AFC": "AFC",
    "CAF": "CAF",
    "OFC": "OFC",
}


def resolve_data_dir(source_dir: Path) -> Path:
    if (source_dir / "data" / "databases" / "default" / "open_football.sqlite").is_file():
        return source_dir / "data"
    if (source_dir / "databases" / "default" / "open_football.sqlite").is_file():
        return source_dir
    raise FileNotFoundError(f"open_football.sqlite not found under {source_dir}")


def open_readonly_sqlite(db_path: Path) -> sqlite3.Connection:
    uri = db_path.resolve().as_uri() + "?mode=ro"
    conn = sqlite3.connect(uri, uri=True)
    conn.row_factory = sqlite3.Row
    return conn


def normalize_hex(val: Any) -> str:
    if not val:
        return ""
    s = str(val).strip().lstrip("#")
    if len(s) == 6 and re.fullmatch(r"[0-9a-fA-F]{6}", s):
        return "#" + s.upper()
    return ""


def sha256_16(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()[:16].lower()


def place_file(src: Path, dst: Path, mode: str) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    if dst.exists() or dst.is_symlink():
        dst.unlink()
    if mode == "hardlink":
        try:
            os.link(src, dst)
            return
        except OSError:
            pass
    elif mode == "symlink":
        try:
            os.symlink(src.resolve(), dst)
            return
        except OSError:
            pass
    shutil.copy2(src, dst)


def copy_png_dir(src_dir: Path, dst_dir: Path, link_mode: str, suffix: str = "") -> int:
    if not src_dir.is_dir():
        return 0
    dst_dir.mkdir(parents=True, exist_ok=True)
    count = 0
    for src in sorted(src_dir.glob("*.png")):
        if suffix:
            dst_name = f"{src.stem}{suffix}.png"
        else:
            dst_name = src.name
        place_file(src, dst_dir / dst_name, link_mode)
        count += 1
    return count


def copy_mp3_dir(src_dir: Path, dst_dir: Path, link_mode: str) -> int:
    if not src_dir.is_dir():
        return 0
    mp3s = sorted(src_dir.glob("*.mp3"))
    if not mp3s:
        return 0
    dst_dir.mkdir(parents=True, exist_ok=True)
    for src in mp3s:
        place_file(src, dst_dir / src.name, link_mode)
    return len(mp3s)


def export_patch(
    source_dir: Path,
    out_dir: Path,
    patch_type: str,
    patch_id: str,
    patch_name: str,
    version: str,
    link_mode: str,
    include_faces: bool,
    include_music: bool,
    include_emblems: bool,
) -> int:
    data_dir = resolve_data_dir(source_dir)
    db_dir = data_dir / "databases" / "default"
    db_path = db_dir / "open_football.sqlite"
    assets_dir = source_dir / "assets" if (source_dir / "assets").is_dir() else Path(__file__).resolve().parent.parent / "assets"

    out_dir.mkdir(parents=True, exist_ok=True)

    conn = open_readonly_sqlite(db_path)
    try:
        cur = conn.cursor()

        # 1. tournaments.json (real leagues + real domestic cups + 14 real continental + confederations)
        tournaments: dict[str, dict[str, str]] = {}
        for cid, entry in REAL_CONTINENTAL_NAMES.items():
            tournaments[cid] = dict(entry)

        comp_path = assets_dir / "data" / "competitions.json"
        if comp_path.is_file():
            with open(comp_path, encoding="utf-8") as f:
                comp_data = json.load(f)
            for cid, entry in comp_data.get("competitions", {}).items():
                lbl = str(entry.get("label", "")).strip()
                if lbl:
                    tournaments[str(cid)] = {"name": lbl}

        for row in cur.execute("SELECT id, name FROM leagues ORDER BY id"):
            lid = str(row["id"]).strip()
            lname = str(row["name"] or "").strip()
            if lid and lname:
                tournaments[lid] = {"name": lname}

        with open(out_dir / "tournaments.json", "w", encoding="utf-8") as f:
            json.dump(
                {"version": 1, "tournaments": tournaments, "confederations": REAL_CONFEDERATIONS},
                f,
                ensure_ascii=False,
                indent=2,
            )

        # 2. teams.json & players.tsv (essential for overlay mode; optional/helpful for database mode)
        teams_count = 0
        players_count = 0
        if patch_type == "overlay":
            teams_map: dict[str, dict[str, str]] = {}
            for row in cur.execute(
                "SELECT id, league_id, name, shortname, stadium_name, color1, color2 FROM teams ORDER BY id"
            ):
                if str(row["league_id"]) == "NAT":
                    continue
                entry: dict[str, str] = {}
                for col in ("name", "shortname", "stadium_name"):
                    v = str(row[col] or "").strip()
                    if v:
                        entry[col] = v
                c1 = normalize_hex(row["color1"])
                c2 = normalize_hex(row["color2"])
                if c1:
                    entry["color1"] = c1
                if c2:
                    entry["color2"] = c2
                if entry:
                    teams_map[str(row["id"])] = entry
            teams_count = len(teams_map)
            with open(out_dir / "teams.json", "w", encoding="utf-8") as f:
                json.dump({"version": 1, "teams": teams_map}, f, ensure_ascii=False, indent=2)

            with open(out_dir / "players.tsv", "w", encoding="utf-8", newline="\n") as f:
                f.write("id\tname\tfirstname\tlastname\tbirth_date\n")
                for row in cur.execute(
                    "SELECT id, name, firstname, lastname, birth_date FROM players ORDER BY id"
                ):
                    pid = int(row["id"])
                    pname = str(row["name"] or "").replace("\t", " ").replace("\n", " ").replace("\r", "").strip()
                    pfirst = str(row["firstname"] or "").replace("\t", " ").replace("\n", " ").replace("\r", "").strip()
                    plast = str(row["lastname"] or "").replace("\t", " ").replace("\n", " ").replace("\r", "").strip()
                    pbday = str(row["birth_date"] or "").strip()
                    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", pbday):
                        pbday = ""
                    if pname or pfirst or plast or pbday:
                        f.write(f"{pid}\t{pname}\t{pfirst}\t{plast}\t{pbday}\n")
                        players_count += 1
    finally:
        conn.close()

    # 3. Database payload (for --type database)
    if patch_type == "database":
        out_db_dir = out_dir / "database"
        out_db_dir.mkdir(parents=True, exist_ok=True)
        place_file(db_path, out_db_dir / "open_football.sqlite", link_mode)
        elig = db_dir / "open_football_eligibility.json"
        if elig.is_file():
            place_file(elig, out_db_dir / "open_football_eligibility.json", link_mode)
        manifest_payload = {
            "base_kind": "custom_real",
            "base_hash": sha256_16(db_path),
            "sqlite_size": db_path.stat().st_size,
        }
        with open(out_db_dir / "open_football_manifest.json", "w", encoding="utf-8") as f:
            json.dump(manifest_payload, f, ensure_ascii=False, indent=2)

        out_data_json = out_db_dir / "data"
        out_data_json.mkdir(parents=True, exist_ok=True)
        for fname in RUNTIME_DATA_JSONS:
            src_j = assets_dir / "data" / fname
            if src_j.is_file():
                place_file(src_j, out_data_json / fname, link_mode)

    # 4. Kits spec
    kits_src = db_dir / "kits.json"
    if kits_src.is_file():
        place_file(kits_src, out_dir / "kits.json", link_mode)

    # 5. Media (strictly .png for emblems/tournaments/faces, .mp3 for music)
    emblems_count = 0
    tourn_logos_count = 0
    faces_count = 0
    music_count = 0
    if include_emblems:
        emblems_count = copy_png_dir(data_dir / "raster" / "teams_emblems", out_dir / "emblems", link_mode)
        tourn_logos_count += copy_png_dir(data_dir / "raster" / "tournaments", out_dir / "tournaments", link_mode)
        tourn_logos_count += copy_png_dir(
            data_dir / "raster" / "tournaments_outline", out_dir / "tournaments", link_mode, suffix="_outline"
        )
    if include_faces:
        faces_count = copy_png_dir(assets_dir / "faces", out_dir / "faces", link_mode)
    if include_music:
        music_count = copy_mp3_dir(assets_dir / "music", out_dir / "music", link_mode)

    # 6. patch.json manifest
    manifest = {
        "format_version": 1,
        "id": patch_id,
        "name": patch_name,
        "version": version,
        "author": "Local Dev",
        "description": "Local real-world data exported from read-only source directory for patch system dogfooding.",
        "type": patch_type,
        "music_mode": "replace" if music_count > 0 else "append",
        "compatible_datapacks": ["*"],
    }
    with open(out_dir / "patch.json", "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)

    print(
        f"Exported {patch_type} patch '{patch_id}' -> {out_dir}\n"
        f"  tournaments={len(tournaments)}, teams={teams_count}, players={players_count}, "
        f"emblems={emblems_count}, tournament_logos={tourn_logos_count}, faces={faces_count}, music={music_count}"
    )
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--source-dir",
        type=Path,
        default=Path(os.environ.get("OF_REAL_SOURCE_DIR", "")),
        help="Read-only source directory with real data/ and assets/",
    )
    parser.add_argument("--out", type=Path, required=True, help="Destination patch folder")
    parser.add_argument("--type", dest="patch_type", choices=("overlay", "database"), default="overlay")
    parser.add_argument("--id", dest="patch_id", default="")
    parser.add_argument("--name", dest="patch_name", default="")
    parser.add_argument("--version", default="1.0.0")
    parser.add_argument("--link-mode", choices=("hardlink", "symlink", "copy"), default="hardlink")
    parser.add_argument("--no-faces", action="store_true", help="Skip exporting assets/faces/*.png")
    parser.add_argument("--no-music", action="store_true", help="Skip exporting assets/music/*.mp3")
    parser.add_argument("--no-emblems", action="store_true", help="Skip exporting emblems/ and tournaments/ PNGs")
    args = parser.parse_args()

    if not str(args.source_dir):
        parser.error("Pass --source-dir <path> or set OF_REAL_SOURCE_DIR")

    pid = args.patch_id or ("dev.real_overlay" if args.patch_type == "overlay" else "dev.real_database")
    pname = args.patch_name or (
        "Real Names, Logos & Media (Overlay)" if args.patch_type == "overlay" else "Real World Database Pack"
    )
    return export_patch(
        source_dir=args.source_dir,
        out_dir=args.out,
        patch_type=args.patch_type,
        patch_id=pid,
        patch_name=pname,
        version=args.version,
        link_mode=args.link_mode,
        include_faces=not args.no_faces,
        include_music=not args.no_music,
        include_emblems=not args.no_emblems,
    )


if __name__ == "__main__":
    raise SystemExit(main())
