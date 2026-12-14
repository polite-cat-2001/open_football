#!/usr/bin/env python3
"""Collect one league's clubs, squads and images from the local Transfermarkt API.

Player profiles and market values are NOT fetched separately: the squad payload
already carries name, position, birth date, nationality, height, foot, market
value and the photo URL, and the profile endpoint has hard request limits.

Usage:
  python tools/fetch_transfermarkt_league.py \
      --clubs ../transfermarkt_scrapper/data/korea_leagues.json \
      --out ../transfermarkt_scrapper/data/korea
"""
import argparse
import json
import re
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

HEADERS = {
    "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
                  "AppleWebKit/537.36 Chrome/131.0 Safari/537.36",
}


def api(base: str, path: str):
    with urllib.request.urlopen(base + path, timeout=120) as response:
        return json.loads(response.read().decode("utf-8"))


def download(url: str, target: Path) -> bool:
    if not url or target.exists():
        return False
    target.parent.mkdir(parents=True, exist_ok=True)
    try:
        request = urllib.request.Request(url, headers=HEADERS)
        with urllib.request.urlopen(request, timeout=60) as response:
            target.write_bytes(response.read())
        return True
    except (urllib.error.URLError, urllib.error.HTTPError):
        return False


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--clubs", required=True)
    parser.add_argument("--api", default="http://127.0.0.1:8001")
    parser.add_argument("--season", default="2026")
    parser.add_argument("--out", required=True)
    args = parser.parse_args()
    out = Path(args.out)
    images = out / "images"
    source = json.loads(Path(args.clubs).read_text(encoding="utf-8"))

    rosters = {"meta": {"season": args.season}, "clubs": {}, "players": {}}
    for league_id, clubs in source.get("clubs", {}).items():
        rosters["clubs"][league_id] = clubs
        for club in clubs:
            club_id = str(club["id"])
            try:
                squad = api(args.api,
                            f"/clubs/{club_id}/players?season_id={args.season}")
            except urllib.error.HTTPError as error:
                print(f"  club {club_id} failed: {error}", file=sys.stderr)
                continue
            players = squad.get("players") or []
            rosters["players"][club_id] = players
            print(f"  {club.get('name')}: {len(players)} players")
            time.sleep(0.4)

    # Images: league logo, club emblem, player photo (the URL is in the squad).
    for league_id, info in source.get("leagues", {}).items():
        download(f"https://img.a.transfermarkt.technology/logo/header/"
                 f"{league_id.lower()}.png", images / "leagues" / f"{league_id}.png")
    for club_id, players in rosters["players"].items():
        download(f"https://img.a.transfermarkt.technology/wappen/head/"
                 f"{club_id}.png", images / "emblems" / f"{club_id}.png")
        for player in players:
            player_id = str(player.get("id", ""))
            if player_id:
                download(str(player.get("imageUrl", "")),
                         images / "faces" / f"{player_id}.jpg")

    out.mkdir(parents=True, exist_ok=True)
    (out / "rosters.json").write_text(
        json.dumps(rosters, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"saved {out / 'rosters.json'}")


if __name__ == "__main__":
    main()
