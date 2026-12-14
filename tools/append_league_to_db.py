#!/usr/bin/env python3
"""Append one Transfermarkt league to the merged game database.

Only new rows are added to the leagues, clubs and players taken from the canon;
existing player rows are updated in place (the game's convention is one row per
Transfermarkt id that keeps both `team_id` and `nationalteam_id`). Nothing else
in the database is rewritten.

Usage:
  python tools/append_league_to_db.py --canon <canon-korea> --ratings <ratings.json> \
      --faces <specs.json> --db <copy of open_football.sqlite> [--apply]
"""
import argparse
import json
import re
import sqlite3
import sys
from pathlib import Path

sys.stdout.reconfigure(encoding="utf-8")


def stats_xml(stats: dict) -> str:
    parts = []
    for key in sorted(stats):
        parts.append(f"<{key}>{float(stats[key]) / 100.0:.4f}</{key}>")
    return "".join(parts)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", required=True)
    parser.add_argument("--canon", required=True)
    parser.add_argument("--ratings", required=True)
    parser.add_argument("--faces", required=True)
    parser.add_argument("--leagues", default="RSK1,RSK2")
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()

    keep = set(args.leagues.split(","))
    canon = Path(args.canon)
    clubs = json.loads((canon / "clubs.json").read_text(encoding="utf-8"))
    players = json.loads((canon / "players.json").read_text(encoding="utf-8"))
    comps = json.loads((canon / "competitions.json").read_text(encoding="utf-8"))
    ratings = json.loads(Path(args.ratings).read_text(encoding="utf-8"))
    faces = {r["id"]: r for r in json.loads(Path(args.faces).read_text(encoding="utf-8"))}

    leagues = {c["id"]: c for c in comps if c.get("id") in keep}
    clubs = [c for c in clubs if c.get("league_id") in keep]
    club_ids = {str(c["id"]) for c in clubs}
    players = [p for p in players if str(p.get("club_id") or "") in club_ids]
    country = next(iter(leagues.values()))["country"]

    connection = sqlite3.connect(args.db)
    connection.row_factory = sqlite3.Row
    existing_countries = {str(r["name"]): int(r["id"])
                          for r in connection.execute("select id, name from countries")}
    existing_leagues = {str(r["id"]) for r in connection.execute("select id from leagues")}
    existing_teams = {str(r["id"]) for r in connection.execute("select id from teams")}
    existing_players = {str(r["id"]) for r in connection.execute("select id from players")}
    template = connection.execute("select * from teams where id = 11").fetchone()

    country_id = existing_countries.get("South Korea")
    if country_id is None:
        used = set(existing_countries.values())
        country_id = int(country["id"]) if int(country["id"]) not in used else max(used) + 1

    report = {"country": 0, "leagues": 0, "teams": 0, "players_new": 0,
              "players_updated": 0, "conflicts": []}
    if not args.apply:
        print(f"dry run: country={country_id}, leagues={sorted(leagues)}, clubs={len(clubs)}, players={len(players)}")
        print("existing:", {"leagues": len(existing_leagues), "teams": len(existing_teams),
                            "players": len(existing_players)})
        print("players already present:", sum(1 for p in players if str(p["id"]) in existing_players))
        return

    if country_id not in existing_countries.values():
        connection.execute("insert into countries (id, name, flag) values (?, ?, ?)",
                           (country_id, "South Korea", f"/raster/flags/{country_id}.png"))
        report["country"] = 1
    for league_id, league in leagues.items():
        if league_id in existing_leagues:
            continue
        tier = 1 if "First" in str(league.get("tier", "")) else 2
        connection.execute(
            "insert into leagues (id, legacy_id, name, country_id, tier, tier_rank, tier_name, logo_url)"
            " values (?, null, ?, ?, ?, ?, ?, ?)",
            (league_id, league.get("name", league_id), country_id, tier, tier,
             league.get("tier", ""), league.get("logo", "")))
        report["leagues"] += 1

    for club in clubs:
        club_id = str(club["id"])
        colors = club.get("colors") or []
        stadium = club.get("stadium") or {}
        if club_id not in existing_teams:
            connection.execute(
                "insert into teams (id, league_id, country_id, name, shortname, color1, color2, colors,"
                " logo_url, career_logo, kit_url, formation_xml, formation_factory_xml, tactics_xml,"
                " tactics_factory_xml, stadium_name, stadium_seats, founded_on)"
                " values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (int(club_id), club["league_id"], country_id, club["name"],
                 club["name"][:3].upper(), colors[0] if colors else "#FFFFFF",
                 colors[1] if len(colors) > 1 else "#000000", json.dumps(colors),
                 club.get("logo", ""), f"/raster/teams_emblems/{club_id}.png",
                 f"images_teams/k_league/{club_id}", template["formation_xml"],
                 template["formation_factory_xml"], template["tactics_xml"],
                 template["tactics_factory_xml"], stadium.get("name"),
                 stadium.get("seats"), club.get("founded_on")))
            report["teams"] += 1

    order = {"GK": 0, "CB": 1, "LB": 2, "RB": 3, "DM": 4, "CM": 5, "LM": 6, "RM": 7,
             "AM": 8, "CF": 9, "ST": 10, "LW": 11, "RW": 12}
    for player in players:
        player_id = str(player["id"])
        rating = ratings.get(player_id) or {}
        face = faces.get(player_id) or {}
        stats = rating.get("stats") or {}
        overall = float(rating.get("overall") or 0.0)
        height_cm = int(player.get("height") or 0)
        role = str(rating.get("role") or "CM")
        values = {
            "team_id": int(player["club_id"]),
            "name": player.get("name"),
            "firstname": player.get("first_name"),
            "lastname": player.get("last_name"),
            "birth_date": player.get("birth_date"),
            "age": player.get("age"),
            "role": role,
            "career_role": role,
            "position": (player.get("position") or {}).get("main"),
            "position_other": json.dumps((player.get("position") or {}).get("other") or []),
            "height": f"{height_cm / 100:.2f}" if height_cm else None,
            "height_cm": height_cm,
            "weight": rating.get("weight"),
            "foot": player.get("foot") or "right",
            "strong_foot": 1 if (player.get("foot") or "right") == "right" else 0,
            "weak_foot": rating.get("weak_foot"),
            "skill_moves": rating.get("skill_moves"),
            "citizenship": json.dumps(player.get("citizenship") or []),
            "market_value": player.get("market_value"),
            "overall": overall,
            "pot": rating.get("pot"),
            "base_stat": overall / 100.0,
            "profile_xml": stats_xml(stats),
            "stats": json.dumps(stats),
            "skincolor": str(face.get("skincolor") or 2),
            "hairstyle": face.get("hairstyle") or "short01",
            "haircolor": face.get("haircolor") or "black",
            "formationorder": order.get(role, 5),
            "nationalteamformationorder": 0,
        }
        if player_id in existing_players:
            sets = ", ".join(f"{key} = ?" for key in values)
            connection.execute(f"update players set {sets} where id = ?",
                               list(values.values()) + [int(player_id)])
            report["players_updated"] += 1
        else:
            columns = ", ".join(values)
            marks = ", ".join("?" for _ in values)
            connection.execute(f"insert into players (id, {columns}) values (?, {marks})",
                               [int(player_id)] + list(values.values()))
            report["players_new"] += 1

    connection.commit()
    print(json.dumps(report, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
