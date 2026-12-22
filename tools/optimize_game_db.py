#!/usr/bin/env python3
"""Add data-neutral lookup and search indexes to the game SQLite database.

By default operates on `data/databases/default/open_football.sqlite` (relative
to the repository root or `--data-root`), creating the permanent `of_names`
table and the 7 search/market/strength indexes. Pass `--legacy` for the old
GameplayFootball `database.sqlite` mode.

Usage:
    python tools/optimize_game_db.py
    python tools/optimize_game_db.py --rebuild
    python tools/optimize_game_db.py --db path/to/open_football.sqlite
    python tools/optimize_game_db.py --legacy [--data-root ...]
"""

from __future__ import annotations

import argparse
import os
import sqlite3
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from of_lower import INDEX_DEFINITIONS, apply_indexes

REPO_DATA_ROOT = Path(__file__).resolve().parent.parent / "data"
LEGACY_DEFAULT_DATA = Path("C:/Users/Egor/Desktop/projects/GameplayFootball-of_port/data")
OPEN_FOOTBALL_DATABASE = "databases/default/open_football.sqlite"
LEGACY_DATABASE = "databases/default/database.sqlite"

LEGACY_INDEXES = {
    "idx_teams_league": "CREATE INDEX IF NOT EXISTS idx_teams_league ON teams(league_id)",
    "idx_leagues_country": "CREATE INDEX IF NOT EXISTS idx_leagues_country "
                           "ON leagues(country_id)",
}


def _resolve_database(args: argparse.Namespace) -> Path:
    if args.db is not None:
        return args.db
    if args.legacy:
        data_root = args.data_root or Path(
            os.environ.get("GPF_DATA_ROOT", LEGACY_DEFAULT_DATA)
        )
        return data_root / LEGACY_DATABASE
    data_root = args.data_root or REPO_DATA_ROOT
    return data_root / OPEN_FOOTBALL_DATABASE


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-root", type=Path, default=None)
    parser.add_argument("--db", type=Path, default=None)
    parser.add_argument("--rebuild", action="store_true",
                        help="Drop and recreate of_names and indexes")
    parser.add_argument("--legacy", action="store_true",
                        help="Legacy mode for GameplayFootball database.sqlite")
    args = parser.parse_args()

    database = _resolve_database(args)
    if not database.is_file():
        print(f"game database not found: {database}")
        return 1

    connection = sqlite3.connect(database)
    try:
        if args.legacy:
            for name, statement in LEGACY_INDEXES.items():
                connection.execute(statement)
                print(f"ok: {name}")
            connection.commit()
        else:
            apply_indexes(connection, rebuild=args.rebuild)
            print("ok: of_names")
            for name, _statement in INDEX_DEFINITIONS:
                print(f"ok: {name}")
    finally:
        connection.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
