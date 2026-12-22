#!/usr/bin/env python3
"""Offline generator for the legally clean OpenFootball base distribution.

Prototype phase (Ticket 01):
  Implements deterministic clean-name generators for leagues, national cups,
  continental competitions, clubs, stadiums, and players (--player-names
  phonetic|random), and renders a --preview <N> report without modifying
  --source-dir or data/.

Full build phase (Ticket 11) will extend this script to emit the complete
clean SQLite database, eligibility JSON, manifest JSON, kits.json, and
sanitized assets/data/*.json files.

Usage:
  python tools/build_clean_base.py --source-dir ../open_football --preview 50
  python tools/build_clean_base.py --source-dir ../open_football --preview 50 --player-names random
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import sqlite3
import sys
import unicodedata
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
MAPS_DIR = SCRIPT_DIR / "clean_base_maps"

# ---------------------------------------------------------------------------
# Normalization & deterministic hashing helpers
# ---------------------------------------------------------------------------

def stable_hash_int(key: str) -> int:
    digest = hashlib.sha256(key.encode("utf-8")).digest()
    return int.from_bytes(digest[:8], "big")


def strip_accents(text: str) -> str:
    nfkd = unicodedata.normalize("NFKD", text or "")
    return "".join(ch for ch in nfkd if not unicodedata.combining(ch))


def norm_key(text: str) -> str:
    s = strip_accents(text).lower()
    return re.sub(r"[^a-z0-9]+", "", s)


def resolve_source_db(source_dir: Path) -> Path:
    candidates = [
        source_dir / "data" / "databases" / "default" / "open_football.sqlite",
        source_dir / "databases" / "default" / "open_football.sqlite",
        source_dir / "open_football.sqlite",
    ]
    for path in candidates:
        if path.is_file():
            return path
    raise FileNotFoundError(
        f"open_football.sqlite not found under --source-dir={source_dir} "
        f"(checked {', '.join(str(c) for c in candidates)})"
    )


def open_readonly_sqlite(db_path: Path) -> sqlite3.Connection:
    # Open strictly read-only via SQLite URI so --source-dir is never touched.
    uri = db_path.resolve().as_uri() + "?mode=ro"
    conn = sqlite3.connect(uri, uri=True)
    conn.row_factory = sqlite3.Row
    return conn


def load_maps() -> tuple[dict[str, Any], dict[str, Any], dict[str, Any]]:
    with open(MAPS_DIR / "tournaments_top.json", encoding="utf-8") as f:
        tournaments_map = json.load(f)
    with open(MAPS_DIR / "clubs_top.json", encoding="utf-8") as f:
        clubs_map = json.load(f)["clubs"]
    players_path = MAPS_DIR / "players_top.json"
    players_map = {}
    if players_path.is_file():
        with open(players_path, encoding="utf-8") as f:
            players_map = json.load(f).get("players", {})
    return tournaments_map, clubs_map, players_map


# ---------------------------------------------------------------------------
# League & Cup naming (short 1-2 words, zero real trademarks / sponsors)
# ---------------------------------------------------------------------------

COUNTRY_LANG_GROUP: dict[str, str] = {
    # English
    "England": "en", "Scotland": "en", "Wales": "en", "Northern Ireland": "en",
    "Ireland": "en", "United States": "en", "USA": "en", "Canada": "en",
    "Australia": "en", "New Zealand": "en", "South Africa": "en", "Jamaica": "en",
    "Gibraltar": "en", "Malta": "en", "Singapore": "en", "Hongkong": "en",
    "India": "en", "Nigeria": "en", "Ghana": "en", "Uganda": "en",
    # Spanish
    "Spain": "es", "Argentina": "es", "Mexico": "es", "Colombia": "es",
    "Chile": "es", "Uruguay": "es", "Paraguay": "es", "Peru": "es",
    "Ecuador": "es", "Bolivia": "es", "Venezuela": "es", "Costa Rica": "es",
    "Panama": "es", "Nicaragua": "es", "Puerto Rico": "es", "Andorra": "es",
    # Portuguese
    "Portugal": "pt", "Brazil": "pt",
    # French
    "France": "fr", "Algeria": "fr", "Morocco": "fr", "Tunisia": "fr",
    "Senegal": "fr", "Luxembourg": "fr",
    # Italian
    "Italy": "it", "San Marino": "it",
    # German
    "Germany": "de", "Austria": "de", "Switzerland": "de", "Liechtenstein": "de",
    # Dutch / Belgian
    "Netherlands": "nl", "Belgium": "nl",
    # Nordic
    "Sweden": "nord", "Norway": "nord", "Denmark": "nord", "Finland": "nord",
    "Iceland": "nord", "Faroe Islands": "nord",
    # Slavic / Central-Eastern Europe
    "Poland": "slav", "Czech Republic": "slav", "Slovakia": "slav",
    "Croatia": "slav", "Serbia": "slav", "Slovenia": "slav",
    "Bosnia and Herzegovina": "slav", "Montenegro": "slav",
    "North Macedonia": "slav", "Bulgaria": "slav", "Ukraine": "slav",
    "Russia": "slav", "Belarus": "slav", "Romania": "slav", "Moldova": "slav",
    "Hungary": "slav", "Albania": "slav", "Kosovo": "slav", "Estonia": "slav",
    "Latvia": "slav", "Lithuania": "slav", "Georgia": "slav", "Armenia": "slav",
    "Azerbaijan": "slav", "Kazakhstan": "slav",
    # Mediterranean
    "Greece": "med", "Cyprus": "med", "Türkiye": "med", "Turkey": "med",
    "Israel": "med",
}

SHORT_COUNTRY_NAMES: dict[str, str] = {
    "United States": "USA",
    "South Korea": "Korea",
    "Czech Republic": "Czechia",
    "Bosnia and Herzegovina": "Bosnia",
    "North Macedonia": "Macedonia",
    "Northern Ireland": "N. Ireland",
    "United Arab Emirates": "UAE",
    "Saudi Arabia": "Saudi",
    "South Africa": "S. Africa",
    "New Zealand": "N. Zealand",
    "Faroe Islands": "Faroe",
    "Chinese Taipei": "Taipei",
    "Türkiye": "Turkey",
    "Hongkong": "Hong Kong",
    "International": "World",
}

CARDINAL_2 = ("North", "South")
CARDINAL_3 = ("North", "Central", "South")
GROUP_LETTERS = "ABCDEFGHJKLMNPQRSTUVWXYZ"


def _short_country(country_name: str) -> str:
    c = (country_name or "").strip()
    if not c:
        return "Regional"
    return SHORT_COUNTRY_NAMES.get(c, c)


def _detect_youth_tag(orig_name: str, tier: int) -> str | None:
    m = re.search(r"\bU-?(17|18|19|20|21|23)\b", orig_name, re.I)
    if m:
        return f"U{m.group(1)}"
    if re.search(r"\bUnder\s*(18|19|20|21|23)\b", orig_name, re.I):
        num = re.search(r"(18|19|20|21|23)", orig_name).group(1)
        return f"U{num}"
    if "primavera" in orig_name.lower() or "youth" in orig_name.lower() or tier >= 100:
        return "Youth"
    return None


def generate_clean_leagues(
    leagues_rows: list[dict[str, Any]],
    tournaments_map: dict[str, Any],
) -> dict[str, dict[str, str]]:
    """Return {league_id: {'name': ..., 'short_name': ...}} for all leagues."""
    top_leagues = tournaments_map.get("leagues", {})
    result: dict[str, dict[str, str]] = {}

    # Group non-curated leagues by (country_id, tier, youth_tag) to detect collisions.
    buckets: dict[tuple[Any, int, str | None], list[dict[str, Any]]] = {}
    for row in leagues_rows:
        lid = str(row["id"])
        if lid in top_leagues:
            result[lid] = {
                "name": top_leagues[lid]["name"],
                "short_name": top_leagues[lid]["short_name"],
            }
            continue
        tier = int(row.get("tier") or 1)
        orig = str(row.get("name") or "")
        youth = _detect_youth_tag(orig, tier)
        key = (row.get("country_id"), tier, youth)
        buckets.setdefault(key, []).append(row)

    for (country_id, tier, youth), group_rows in buckets.items():
        group_rows.sort(key=lambda r: str(r["id"]))
        country_name = str(group_rows[0].get("country_name") or "")
        c_short = _short_country(country_name)

        used_names: set[str] = set()
        for idx, row in enumerate(group_rows):
            lid = str(row["id"])
            orig = str(row.get("name") or "")
            if youth:
                base = f"{c_short} {youth}"
            else:
                t_num = max(1, min(tier, 10))
                base = f"{c_short} {t_num}"

            if len(group_rows) == 1:
                name = base
            elif len(group_rows) == 2:
                ol = orig.lower()
                if "north" in ol or "nord" in ol or "norra" in ol:
                    suffix = "North"
                elif "south" in ol or "süd" in ol or "sud" in ol or "södra" in ol:
                    suffix = "South"
                else:
                    suffix = CARDINAL_2[idx]
                name = f"{base} {suffix}"
            elif len(group_rows) == 3:
                name = f"{base} {CARDINAL_3[idx]}"
            else:
                letter = GROUP_LETTERS[idx % len(GROUP_LETTERS)]
                name = f"{base} {letter}"

            # Guarantee uniqueness within bucket and != original name
            if name.lower() in used_names or norm_key(name) == norm_key(orig):
                letter = GROUP_LETTERS[idx % len(GROUP_LETTERS)]
                alt = f"{c_short} {max(1, tier)}{letter}" if not youth else f"{c_short} {youth} {letter}"
                if alt.lower() in used_names:
                    alt = f"{c_short} D{max(1, tier)}-{idx + 1}"
                name = alt
            used_names.add(name.lower())

            short_code = re.sub(r"[^A-Z0-9]", "", lid.upper())[:4] or f"L{idx+1}"
            result[lid] = {"name": name, "short_name": short_code}

    return result


def generate_clean_cups(
    competitions_json: dict[str, Any],
    tournaments_map: dict[str, Any],
) -> dict[str, dict[str, str]]:
    """Return {cup_id: {'name': ..., 'short_name': ...}} for all domestic cups."""
    top_cups = tournaments_map.get("cups", {})
    comps = competitions_json.get("competitions", {})
    result: dict[str, dict[str, str]] = {}

    by_country_kind: dict[tuple[str, str], list[tuple[str, dict[str, Any]]]] = {}
    for cid, entry in comps.items():
        if cid in top_cups:
            result[cid] = {
                "name": top_cups[cid]["name"],
                "short_name": top_cups[cid]["short_name"],
            }
            continue
        country = str(entry.get("country") or "")
        kind = str(entry.get("kind") or "cup")
        by_country_kind.setdefault((country, kind), []).append((cid, entry))

    for (country, kind), items in by_country_kind.items():
        items.sort(key=lambda x: x[0])
        c_short = _short_country(country)
        for idx, (cid, entry) in enumerate(items):
            if kind == "super_cup":
                base = f"{c_short} Supercup"
            else:
                base = f"{c_short} Cup" if idx == 0 else f"{c_short} Shield"
            if idx >= 2:
                base = f"{c_short} Cup {GROUP_LETTERS[idx]}"
            orig_label = str(entry.get("label") or "")
            if norm_key(base) == norm_key(orig_label):
                base = f"{c_short} Trophy" if kind != "super_cup" else f"{c_short} Super Shield"
            short_code = re.sub(r"[^A-Z0-9]", "", cid.upper())[:4] or "CUP"
            result[cid] = {"name": base, "short_name": short_code}

    return result


# ---------------------------------------------------------------------------
# Club & Stadium naming
# ---------------------------------------------------------------------------

# Commercial brands, sponsors, and legal forms to strip from auto-generated club names
BRAND_STOP_PATTERNS = [
    r"\bred\s+bull\b",
    r"\brb\b",
    r"\bbayer\b",
    r"\bpsv\b",
    r"\bsap\b",
    r"\bbwt\b",
    r"\bvolkswagen\b",
    r"\bvw\b",
    r"\bhonda\b",
    r"\btoyota\b",
    r"\bhyundai\b",
    r"\bsamsung\b",
    r"\bmitsubishi\b",
    r"\bgazprom\b",
    r"\blukoil\b",
    r"\bsporting\s+bet\b",
    r"\bbetsson\b",
    r"\befbet\b",
    r"\bmeridianbet\b",
    r"\bcrystalbet\b",
    r"\bbetclic\b",
    r"\bsuperbet\b",
    r"\bbetway\b",
    r"\bmcdonald'?s?\b",
    r"\ballianz\b",
    r"\bphilips\b",
    r"\btelekom\b",
    r"\badmiral\b",
    r"\btipico\b",
    r"\buniqa\b",
    r"\benerga\b",
    r"\bmol\b",
    r"\bvodafone\b",
    r"\bfly\s+emirates\b",
    r"\bemirates\b",
    r"\betihad\b",
    r"\bspotify\b",
    r"\brakuten\b",
    r"\bjeep\b",
    r"\binwi\b",
    r"\bpostnord\b",
    r"\bcaykur\b",
    r"\bçaykur\b",
]

LEGAL_TOKENS = {
    "fc", "cf", "sc", "ac", "as", "ss", "sv", "vfb", "vfl", "tsg", "tsv",
    "fsv", "spvgg", "sg", "bsc", "dsc", "ksc", "msv", "ssv", "tus", "bv",
    "fk", "sk", "nk", "gnk", "hnk", "pfk", "pfc", "cd", "ud", "sd", "ad",
    "rcd", "rc", "ca", "cr", "se", "ec", "aa", "us", "uc", "acf", "ssc",
    "cfc", "bc", "ogc", "aj", "losc", "estac", "sco", "sl", "gd", "cs",
    "rsc", "kaa", "kv", "kvc", "krc", "raal", "jk", "afc", "sfc", "if",
    "bk", "aik", "ff", "ik", "gif", "gf", "ob", "agf", "ab", "hb", "ue",
    "ce", "asd", "usd", "ssd", "vv", "rksv", "nec", "az", "ado", "pec",
    "nac", "rkc", "vvv", "sbv", "hfc", "wsg", "scr", "gak", "ks", "lks",
    "mks", "gks", "rks", "zks", "csm", "ofk", "kfc", "mfk", "fa", "club", "clube",
    "futebol", "futbol", "football", "foot-ball", "foot", "ball", "calcio",
    "deportivo", "deportiva", "deportes", "esportiu", "esportiva",
    "atletico", "atlético", "athletico", "esporte", "fotball", "fotboll",
    "fodbold", "futbolo", "akademija",
    "sport", "sociedade", "regatas", "balompie", "balompié", "de", "del",
    "da", "do", "dos", "das", "la", "le", "les", "el", "los", "las", "e",
    "y", "and", "und", "et", "der", "den", "van", "von", "zu", "al",
}

NEUTRAL_CLUB_SUFFIXES = [
    "City", "United", "Athletic", "SC", "Sporting", "Rovers", "FC", "Club",
]

STADIUM_TYPES = ("Stadium", "Arena", "Park", "Field")


def hex_to_rgb(hex_color: str) -> tuple[int, int, int] | None:
    if not hex_color:
        return None
    s = hex_color.strip().lstrip("#")
    if len(s) != 6 or not re.fullmatch(r"[0-9a-fA-F]{6}", s):
        return None
    return (int(s[0:2], 16), int(s[2:4], 16), int(s[4:6], 16))


def color_word_from_hex(hex_color: str) -> str:
    rgb = hex_to_rgb(hex_color)
    if rgb is None:
        return ""
    r, g, b = rgb
    mx = max(r, g, b)
    mn = min(r, g, b)
    if mx < 45:
        return "Black"
    if mn > 215:
        return "White"
    if mx - mn < 25:
        return "Silver" if mx > 130 else "Slate"
    if r >= g and r >= b:
        if g > 195 and b < 90:
            return "Yellow"
        if g > 140 and b < 80:
            return "Gold"
        if g > 90 and b < 80:
            return "Orange"
        if b > 140:
            return "Pink" if g > 120 else "Magenta"
        if r < 140:
            return "Claret"
        return "Red"
    if g >= r and g >= b:
        if b > 140 and r < 100:
            return "Teal"
        return "Green"
    # b is max
    if r > 120 and g < 100:
        return "Purple"
    if r > 90 and g > 155:
        return "Sky"
    if b < 130:
        return "Navy"
    return "Blue"


def _make_shortname(name: str, team_id: int) -> str:
    words = [w for w in re.split(r"[^A-Za-z]+", strip_accents(name)) if w]
    if not words:
        return f"T{team_id % 100:02d}"
    if len(words) >= 3:
        code = (words[0][0] + words[1][0] + words[2][0]).upper()
    elif len(words) == 2:
        code = (words[0][:2] + words[1][0]).upper()
    else:
        code = words[0][:3].upper()
    return (code + "XXX")[:3]


def _extract_reserve_tag(orig_name: str) -> tuple[str, str]:
    m = re.search(r"\s+(U-?(?:17|18|19|20|21|23)|II|III|IV|B)\s*$", orig_name)
    if m:
        return orig_name[: m.start()].strip(), m.group(1).replace("-", "")
    return orig_name, ""


def _strip_brands_and_legal(raw: str) -> list[str]:
    text = raw
    for pat in BRAND_STOP_PATTERNS:
        text = re.sub(pat, " ", text, flags=re.I)
    # Remove leading numeric prefixes like 1.FC, 1.FSV, 1.
    text = re.sub(r"\b\d+\.?\s*", " ", text)
    # Remove punctuation except apostrophes and hyphens inside words
    text = re.sub(r"[()\"',./&]+", " ", text)
    tokens = [t.strip("-") for t in text.split() if t.strip("-")]
    kept = [
        t for t in tokens
        if strip_accents(t).lower() not in LEGAL_TOKENS
        and not re.fullmatch(r"\d+", t)
    ]
    return kept


def generate_clean_clubs(
    teams_rows: list[dict[str, Any]],
    clubs_map: dict[str, Any],
) -> dict[int, dict[str, str]]:
    """Return {team_id: {'name': ..., 'shortname': ..., 'stadium_name': ...}}."""
    result: dict[int, dict[str, str]] = {}
    used_per_league: dict[str, set[str]] = {}

    # Sort deterministically by (league_id, id)
    sorted_teams = sorted(teams_rows, key=lambda r: (str(r["league_id"]), int(r["id"])))

    for row in sorted_teams:
        tid = int(row["id"])
        lid = str(row["league_id"])
        orig = str(row["name"] or "")
        c1 = str(row.get("color1") or "")
        c2 = str(row.get("color2") or "")
        used = used_per_league.setdefault(lid, set())

        # National teams stay real country names (spec §3.2 #4)
        if lid == "NAT":
            short = str(row.get("shortname") or _make_shortname(orig, tid))[:4].upper()
            stadium = f"{orig} National {STADIUM_TYPES[tid % len(STADIUM_TYPES)]}"
            result[tid] = {"name": orig, "shortname": short, "stadium_name": stadium}
            used.add(orig.lower())
            continue

        curated = clubs_map.get(str(tid))
        if curated:
            cname = curated["name"]
            short = curated.get("shortname") or _make_shortname(cname, tid)
        else:
            stem_raw, reserve_tag = _extract_reserve_tag(orig)
            tokens = _strip_brands_and_legal(stem_raw)

            # Pick 1-2 geographic/core tokens
            if len(tokens) >= 2:
                # Prefer the token most likely to be a place/base word (up to 2 words)
                core = " ".join(tokens[:2]) if len(tokens[0]) <= 3 else tokens[0]
            elif len(tokens) == 1:
                core = tokens[0]
            else:
                core = f"Metro {tid % 900 + 100}"

            # Clean accents slightly? Keep readable ASCII-safe or clean Unicode; keep ASCII-friendly core
            color1_w = color_word_from_hex(c1)
            color2_w = color_word_from_hex(c2)
            h = stable_hash_int(f"club:{tid}:{orig}")

            suffix_candidates: list[str] = []
            if color1_w and color1_w.lower() not in core.lower():
                suffix_candidates.append(color1_w)
            if color1_w and color2_w and color1_w != color2_w:
                suffix_candidates.append(f"{color1_w}-{color2_w}")
            for s in NEUTRAL_CLUB_SUFFIXES:
                idx = (h + NEUTRAL_CLUB_SUFFIXES.index(s)) % len(NEUTRAL_CLUB_SUFFIXES)
                cand_s = NEUTRAL_CLUB_SUFFIXES[idx]
                if cand_s not in suffix_candidates and cand_s.lower() not in core.lower():
                    suffix_candidates.append(cand_s)

            cname = ""
            for suf in suffix_candidates:
                candidate = f"{core} {suf}".strip()
                if reserve_tag:
                    candidate = f"{candidate} {reserve_tag}"
                if (
                    norm_key(candidate) != norm_key(orig)
                    and candidate.lower() not in used
                ):
                    cname = candidate
                    break

            if not cname:
                # Guaranteed unique fallback
                alt_suf = f"SC {(tid % 89) + 11}"
                cname = f"{core} {alt_suf}"
                if reserve_tag:
                    cname = f"{cname} {reserve_tag}"
                while cname.lower() in used or norm_key(cname) == norm_key(orig):
                    cname = f"{cname} X"

            short = _make_shortname(cname, tid)

        # Final uniqueness check inside league (even for curated edge cases)
        if cname.lower() in used:
            extra = color_word_from_hex(c2) or "SC"
            cname = f"{cname} {extra}"
        used.add(cname.lower())

        stadium = f"{cname} {STADIUM_TYPES[tid % len(STADIUM_TYPES)]}"
        result[tid] = {
            "name": cname,
            "shortname": short,
            "stadium_name": stadium,
        }

    return result


# ---------------------------------------------------------------------------
# Player naming: phonetic mode & random mode + deterministic birth_date shift
# ---------------------------------------------------------------------------

# 2-edit pronounceable forms for <=2-letter surnames (Levenshtein >= 2)
SHORT_SURNAME_TABLE: dict[str, tuple[str, str]] = {
    "li": ("Lino", "Lior"), "yu": ("Yuno", "Yuro"), "wu": ("Wuno", "Wura"),
    "ba": ("Balo", "Bara"), "jo": ("Jono", "Jora"), "ko": ("Kono", "Kora"),
    "ma": ("Malo", "Mano"), "he": ("Heno", "Hela"), "xu": ("Xuno", "Xuro"),
    "lu": ("Luno", "Luro"), "gu": ("Guno", "Gura"), "du": ("Duno", "Duro"),
    "hu": ("Huno", "Hura"), "su": ("Suno", "Sura"), "ni": ("Nilo", "Nino"),
    "bi": ("Bilo", "Bino"), "di": ("Dino", "Diro"), "sy": ("Syor", "Syno"),
    "ng": ("Ngon", "Ngar"), "bo": ("Bono", "Bora"), "do": ("Dono", "Dora"),
    "ho": ("Hono", "Hora"), "lo": ("Lono", "Lora"), "mo": ("Mono", "Mora"),
    "no": ("Nono", "Nora"), "po": ("Pono", "Pora"), "ro": ("Rono", "Rora"),
    "so": ("Sono", "Sora"), "to": ("Tono", "Tora"), "vo": ("Vono", "Vora"),
    "zo": ("Zono", "Zora"), "ye": ("Yeno", "Yela"), "ge": ("Geno", "Gera"),
    "ke": ("Keno", "Kera"), "le": ("Leno", "Lera"), "me": ("Meno", "Mera"),
    "ne": ("Neno", "Nera"), "pe": ("Peno", "Pera"), "re": ("Reno", "Rera"),
    "se": ("Seno", "Sera"), "te": ("Teno", "Tera"), "ve": ("Veno", "Vera"),
    "ze": ("Zeno", "Zera"), "qi": ("Qino", "Qior"), "yi": ("Yino", "Yior"),
    "ji": ("Jino", "Jior"), "xi": ("Xino", "Xior"), "fu": ("Funo", "Furo"),
    "pu": ("Puno", "Puro"), "zu": ("Zuno", "Zuro"), "sa": ("Salo", "Sano"),
    "da": ("Dalo", "Dano"), "fa": ("Falo", "Fano"), "ga": ("Galo", "Gano"),
    "ha": ("Halo", "Hano"), "ja": ("Jalo", "Jano"), "ka": ("Kalo", "Kano"),
    "la": ("Lalo", "Lano"), "na": ("Nalo", "Nano"), "pa": ("Palo", "Pano"),
    "ra": ("Ralo", "Rano"), "ta": ("Talo", "Tano"), "va": ("Valo", "Vano"),
    "wa": ("Walo", "Wano"), "ya": ("Yalo", "Yano"), "za": ("Zalo", "Zano"),
    "an": ("Arno", "Alen"), "oh": ("Ohar", "Ohan"), "im": ("Imar", "Imon"),
    "de": ("Delo", "Dera"),
}

# Multi-character pronounceable ending shifts (yield 2+ edits on their own)
SUFFIX_SWAPS: list[tuple[str, str]] = [
    ("erson", "erton"), ("ersen", "ertan"), ("sson", "ston"), ("son", "ton"),
    ("sen", "tan"), ("berg", "borg"), ("burg", "berg"), ("mann", "mert"),
    ("man", "mer"), ("ovic", "ovan"), ("evic", "evan"), ("avic", "avan"),
    ("ivic", "ivan"), ("ski", "sken"), ("sky", "sken"), ("czyk", "czak"),
    ("wicz", "wets"), ("gues", "gal"), ("quez", "cal"), ("ez", "os"), ("iz", "as"), ("az", "os"),
    ("es", "or"), ("as", "on"), ("os", "ar"), ("us", "or"),
    ("ers", "ert"), ("ess", "ert"), ("iss", "ert"), ("oss", "ort"),
    ("ado", "ero"), ("ato", "ero"), ("edo", "aro"), ("ido", "aro"),
    ("inho", "ano"), ("inha", "ino"), ("elli", "allo"), ("etti", "otto"),
    ("ini", "ano"), ("ino", "ani"), ("oni", "ano"), ("ani", "ono"),
    ("nto", "ndar"), ("ndo", "ntar"), ("ten", "tar"), ("den", "dar"),
    ("ete", "ato"), ("eto", "aro"), ("amo", "ero"), ("imo", "aro"),
    ("oui", "ari"), ("aoui", "aori"), ("ley", "lan"), ("ney", "nan"),
    ("ony", "onin"), ("any", "anin"), ("llo", "lan"), ("rro", "ran"),
    ("ygo", "igon"), ("igo", "egon"), ("ri", "ron"), ("ro", "ran"),
    ("ra", "ron"), ("li", "lon"), ("lo", "lan"), ("ni", "non"),
    ("ti", "ton"), ("ki", "kon"), ("di", "don"), ("mi", "mon"),
    ("si", "son"), ("vi", "von"), ("er", "or"), ("ar", "on"),
    ("en", "ar"), ("an", "or"), ("on", "ar"), ("in", "or"),
    ("al", "or"), ("el", "ar"), ("ic", "ak"), ("ov", "ev"),
    ("ev", "ov"), ("ey", "an"), ("ay", "on"), ("ia", "on"),
    ("ie", "an"), ("io", "an"),
]

VOWEL_CYCLE = {"a": "o", "o": "e", "e": "a", "i": "e", "u": "o", "y": "i"}
CONSONANT_SHIFT = {
    "d": "t", "t": "d", "b": "p", "p": "b", "v": "f", "f": "v",
    "g": "k", "k": "g", "z": "s", "s": "z",
    "r": "l", "l": "r", "c": "k",
}


def levenshtein(a: str, b: str) -> int:
    if a == b:
        return 0
    if not a:
        return len(b)
    if not b:
        return len(a)
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        curr = [i]
        for j, cb in enumerate(b, 1):
            cost = 0 if ca == cb else 1
            curr.append(min(curr[j - 1] + 1, prev[j] + 1, prev[j - 1] + cost))
        prev = curr
    return prev[-1]


def _preserve_case(template: str, replacement: str) -> str:
    if template.isupper():
        return replacement.upper()
    if template[:1].isupper():
        return replacement[:1].upper() + replacement[1:]
    return replacement


def _apply_internal_shift(word: str, avoid_tail: int, seed_int: int) -> str:
    """Apply one clean internal vowel or soft-consonant shift (preserving index 0)."""
    chars = list(word)
    n = len(chars)
    limit = max(2, n - avoid_tail)
    # Try changing an internal vowel first (natural sound)
    vowel_positions = [i for i in range(1, limit) if chars[i].lower() in VOWEL_CYCLE]
    if vowel_positions:
        pos = vowel_positions[seed_int % len(vowel_positions)]
        nv = VOWEL_CYCLE[chars[pos].lower()]
        chars[pos] = nv.upper() if chars[pos].isupper() else nv
        return "".join(chars)
    # Otherwise shift one internal consonant
    cons_positions = [i for i in range(1, limit) if chars[i].lower() in CONSONANT_SHIFT]
    if cons_positions:
        pos = cons_positions[seed_int % len(cons_positions)]
        nc = CONSONANT_SHIFT[chars[pos].lower()]
        chars[pos] = nc.upper() if chars[pos].isupper() else nc
        return "".join(chars)
    return word


def phonetic_mutate_word(word: str, seed_int: int) -> str:
    raw = word.strip()
    if not raw:
        return raw

    # Handle hyphenated names: mutate the final segment
    if "-" in raw:
        parts = raw.split("-")
        parts[-1] = phonetic_mutate_word(parts[-1], seed_int)
        return "-".join(parts)

    # Handle multi-word last names (e.g. "de Jong", "van Dijk", "Dos Santos"): mutate last word
    if " " in raw:
        parts = raw.split()
        parts[-1] = phonetic_mutate_word(parts[-1], seed_int)
        return " ".join(parts)

    ascii_base = strip_accents(raw)
    low = ascii_base.lower()
    orig_k = norm_key(raw)

    # Short surnames (<= 2 letters): explicit 2-edit pronounceable forms
    letters_only = re.sub(r"[^a-z]", "", low)
    if len(letters_only) <= 2:
        if letters_only in SHORT_SURNAME_TABLE:
            pair = SHORT_SURNAME_TABLE[letters_only]
            return _preserve_case(raw, pair[seed_int % len(pair)])
        tails = ("on", "ar", "in", "or", "el", "an")
        cand = ascii_base + tails[seed_int % len(tails)]
        while levenshtein(norm_key(cand), orig_k) < 2:
            cand += "o"
        return _preserve_case(raw, cand)

    # Step 1: pronounceable ending/suffix swap
    mutated = ascii_base
    swapped_len = 0
    for src, dst in SUFFIX_SWAPS:
        if low.endswith(src) and len(low) > len(src) + 1:
            cand = ascii_base[: len(ascii_base) - len(src)] + dst
            if norm_key(cand) != orig_k:
                mutated = cand
                swapped_len = len(dst)
                break

    # If no suffix matched, mutate the last vowel + add/alter ending
    if norm_key(mutated) == orig_k:
        mutated = _apply_internal_shift(ascii_base, 0, seed_int)

    # Step 2: enforce edit distance >= 2 (and >= 2-3 for longer surnames)
    min_dist = 2 if len(letters_only) < 9 else 3
    if levenshtein(norm_key(mutated), orig_k) < min_dist:
        shifted = _apply_internal_shift(mutated, swapped_len, seed_int >> 4)
        if levenshtein(norm_key(shifted), orig_k) > levenshtein(norm_key(mutated), orig_k):
            mutated = shifted

    # Step 3: if still < 2 (e.g. short 3-letter words like "Paz", "Gil", "Roy"), apply clean ending
    if levenshtein(norm_key(mutated), orig_k) < 2:
        endings = ("on", "ar", "or", "in", "en", "an")
        tail = endings[seed_int % len(endings)]
        if mutated.lower().endswith(tail[0]):
            tail = "ro" if tail != "ro" else "no"
        # Trim trailing single vowel if needed so e.g. "Paza" -> "Pazor" instead of "Pazaon"
        stem = mutated[:-1] if len(mutated) >= 4 and mutated[-1].lower() in "aeiouy" else mutated
        cand = stem + tail
        if levenshtein(norm_key(cand), orig_k) >= 2:
            mutated = cand
        else:
            mutated = mutated + tail

    # Final hard safety net: guarantee Levenshtein >= 2
    if levenshtein(norm_key(mutated), orig_k) < 2:
        mutated = mutated + ("on" if not mutated.lower().endswith("n") else "ar")

    return _preserve_case(raw, mutated)


# Regional name pools for --player-names random mode (independent common names)
RANDOM_POOLS: dict[str, tuple[list[str], list[str]]] = {
    "en": (
        ["Liam", "Noah", "Oliver", "Jack", "Harry", "George", "Charlie", "Callum", "Alfie", "Owen",
         "Ethan", "Lucas", "Mason", "Dylan", "Connor", "Ryan", "Adam", "Ben", "Sam", "Nathan",
         "Luke", "Max", "Finn", "Toby", "Ellis", "Kieran", "Declan", "Harvey", "Lewis", "Jude"],
        ["Carter", "Bennett", "Fletcher", "Turner", "Parker", "Cooper", "Ward", "Brooks", "Hayes", "Price",
         "Walsh", "Barker", "Clarke", "Palmer", "Morgan", "Hughes", "Davies", "Evans", "Edwards", "Collins",
         "Stewart", "Morris", "Rogers", "Reed", "Cook", "Bell", "Murphy", "Bailey", "Howard", "Foster",
         "Graham", "Russell", "Griffin", "Pearson", "Gibson", "Barton", "Dawson", "Houghton", "Prescott", "Thornton"],
    ),
    "es": (
        ["Mateo", "Lucas", "Hugo", "Martin", "Daniel", "Pablo", "Alejandro", "Alvaro", "Adrian", "David",
         "Mario", "Diego", "Javier", "Sergio", "Carlos", "Marcos", "Nicolas", "Iker", "Raul", "Ruben",
         "Tomas", "Andres", "Gabriel", "Victor", "Oscar", "Ivan", "Jorge", "Hector", "Bruno", "Gael"],
        ["Vargas", "Mendoza", "Castillo", "Morales", "Ortega", "Delgado", "Ramos", "Navarro", "Medina", "Aguilar",
         "Herrera", "Vega", "Campos", "Reyes", "Molina", "Serrano", "Blanco", "Suarez", "Rojas", "Cabrera",
         "Pardo", "Salazar", "Cortes", "Ibarra", "Fuentes", "Guzman", "Montoya", "Arias", "Leon", "Soler",
         "Cano", "Lozano", "Marin", "Prieto", "Calvo", "Gallego", "Vidal", "Cordero", "Romero", "Duran"],
    ),
    "pt": (
        ["Gabriel", "Lucas", "Matheus", "Pedro", "Rafael", "Gustavo", "Felipe", "Bruno", "Thiago", "Leonardo",
         "Henrique", "Caio", "Vinicius", "Diego", "Joao", "Tiago", "Diogo", "Andre", "Miguel", "Duarte",
         "Rodrigo", "Afonso", "Goncalo", "Bernardo", "Tomas", "Nuno", "Rui", "Fabio", "Danilo", "Murilo"],
        ["Ferreira", "Oliveira", "Ribeiro", "Carvalho", "Teixeira", "Moreira", "Correia", "Monteiro", "Cardoso", "Rocha",
         "Almeida", "Nogueira", "Machado", "Barbosa", "Freitas", "Batista", "Mendes", "Pinto", "Tavares", "Duarte",
         "Borges", "Vieira", "Azevedo", "Lopes", "Soares", "Moura", "Cavalcanti", "Rezende", "Peixoto", "Fonseca",
         "Siqueira", "Amaral", "Coelho", "Campos", "Guedes", "Bastos", "Sampaio", "Brito", "Furtado", "Valente"],
    ),
    "fr": (
        ["Lucas", "Leo", "Gabriel", "Raphael", "Arthur", "Louis", "Jules", "Adam", "Hugo", "Nathan",
         "Theo", "Ethan", "Tom", "Enzo", "Mathis", "Clement", "Maxime", "Antoine", "Romain", "Bastien",
         "Adrien", "Julien", "Florian", "Quentin", "Yanis", "Ilyes", "Sofiane", "Nolan", "Axel", "Corentin"],
        ["Moreau", "Laurent", "Lefevre", "Mercier", "Dupont", "Lambert", "Bonnet", "Francois", "Rousseau", "Vincent",
         "Muller", "Faure", "Andre", "Chevalier", "Gauthier", "Perrin", "Morin", "Mathieu", "Clement", "Gautier",
         "Dumont", "Lopez", "Fontaine", "Robin", "Masson", "Sanchez", "Gerard", "Nguyen", "Boyer", "Denis",
         "Lemaire", "Duval", "Joly", "Giraud", "Roux", "Vidal", "Picard", "Renard", "Marchand", "Arnaud"],
    ),
    "de": (
        ["Lukas", "Leon", "Finn", "Jonas", "Noah", "Elias", "Paul", "Ben", "Felix", "Maximilian",
         "Julian", "Tim", "Niklas", "Jan", "Moritz", "Tobias", "Fabian", "Florian", "Philipp", "Simon",
         "David", "Jakob", "Bastian", "Kevin", "Dennis", "Marcel", "Patrick", "Marco", "Stefan", "Dominik"],
        ["Weber", "Wagner", "Becker", "Schulz", "Hoffmann", "Koch", "Richter", "Klein", "Wolf", "Schroder",
         "Neumann", "Schwarz", "Braun", "Hofmann", "Zimmermann", "Hartmann", "Kruger", "Schmitt", "Werner", "Schmitz",
         "Krause", "Meier", "Lehmann", "Schmid", "Schulze", "Maier", "Kohler", "Herrmann", "Konig", "Walter",
         "Mayer", "Huber", "Kaiser", "Fuchs", "Peters", "Lang", "Scholz", "Moller", "Weiss", "Jung"],
    ),
    "it": (
        ["Leonardo", "Francesco", "Alessandro", "Lorenzo", "Mattia", "Andrea", "Gabriele", "Riccardo", "Tommaso", "Edoardo",
         "Matteo", "Federico", "Marco", "Luca", "Davide", "Simone", "Filippo", "Giacomo", "Nicolo", "Stefano",
         "Pietro", "Alberto", "Daniele", "Emanuele", "Giorgio", "Alessio", "Samuele", "Cristian", "Diego", "Mirko"],
        ["Russo", "Ferrari", "Esposito", "Bianchi", "Romano", "Colombo", "Ricci", "Marino", "Greco", "Bruno",
         "Gallo", "Conti", "De Luca", "Mancini", "Costa", "Giordano", "Rizzo", "Lombardi", "Moretti", "Barbieri",
         "Fontana", "Santoro", "Mariani", "Rinaldi", "Caruso", "Ferrara", "Galli", "Martini", "Leone", "Longo",
         "Gentile", "Martinelli", "Vitale", "Lombardo", "Serra", "Coppola", "De Santis", "D'Angelo", "Marchetti", "Parisi"],
    ),
    "nl": (
        ["Daan", "Sem", "Lucas", "Milan", "Levi", "Luuk", "Bram", "Noah", "Finn", "Thijs",
         "Jesse", "Lars", "Stijn", "Sven", "Ruben", "Max", "Tim", "Sam", "Koen", "Joris",
         "Timo", "Niels", "Wouter", "Sander", "Jeroen", "Bas", "Rik", "Tom", "Nick", "Mees"],
        ["De Vries", "Van Dijk", "Bakker", "Janssen", "Visser", "Smit", "Meijer", "De Boer", "Mulder", "De Groot",
         "Bos", "Vos", "Peters", "Hendriks", "Van Leeuwen", "Dekker", "Brouwer", "De Wit", "Dijkstra", "Smits",
         "De Graaf", "Van der Meer", "Van der Linden", "Kok", "Jacobs", "De Haan", "Vermeer", "Van den Heuvel", "Van der Veen", "Koster",
         "Kramer", "Schouten", "Van Beek", "Willems", "Van Vliet", "Hoekstra", "Maas", "Verhoeven", "Koster", "Prins"],
    ),
    "nord": (
        ["Emil", "Oskar", "William", "Oliver", "Lucas", "Liam", "Noah", "Hugo", "Elias", "Viktor",
         "Filip", "Erik", "Anton", "Axel", "Gustav", "Henrik", "Jonas", "Mikkel", "Kasper", "Anders",
         "Sander", "Magnus", "Tobias", "Kristian", "Mathias", "Niklas", "Rasmus", "Mads", "Frederik", "Simon"],
        ["Lindqvist", "Bergstrom", "Nystrom", "Holm", "Forsberg", "Soderberg", "Lund", "Engstrom", "Ek", "Wallin",
         "Solberg", "Bakke", "Hagen", "Dahl", "Nilsen", "Strand", "Moen", "Lie", "Lunde", "Aasen",
         "Madsen", "Kristensen", "Olsen", "Thomsen", "Christiansen", "Poulsen", "Johansen", "Knudsen", "Mortensen", "Vestergaard",
         "Korhonen", "Virtanen", "Makinen", "Nieminen", "Laine", "Heikkinen", "Koskinen", "Jarvinen", "Lehtonen", "Salonen"],
    ),
    "slav": (
        ["Jakub", "Mateusz", "Kacper", "Filip", "Szymon", "Jan", "Michal", "Wojciech", "Adam", "Piotr",
         "Luka", "Marko", "Ivan", "Nikola", "Stefan", "Milan", "Filip", "Tomas", "Ondrej", "Marek",
         "Artem", "Maxim", "Dmitry", "Alexey", "Andrey", "Sergey", "Denis", "Roman", "Vladislav", "Kirill"],
        ["Nowak", "Kowalski", "Wisniewski", "Wojcik", "Kowalczyk", "Kaminski", "Lewandowski", "Zielinski", "Szymanski", "Wozniak",
         "Novak", "Svoboda", "Dvorak", "Cerny", "Prochazka", "Kucera", "Vesely", "Horak", "Nemec", "Marek",
         "Kovac", "Horvat", "Babic", "Maric", "Juric", "Petrovic", "Jovanovic", "Nikolic", "Markovic", "Popovic",
         "Sokolov", "Lebedev", "Kozlov", "Morozov", "Volkov", "Alekseev", "Orlov", "Makarov", "Tarasov", "Belov"],
    ),
    "med": (
        ["Emre", "Burak", "Kerem", "Mert", "Arda", "Yusuf", "Can", "Kaan", "Enes", "Baris",
         "Nikos", "Giorgos", "Kostas", "Dimitris", "Giannis", "Petros", "Vasilis", "Christos", "Tasos", "Stelios",
         "Noam", "Ori", "Itay", "Daniel", "Ariel", "Omer", "Yoni", "Tomer", "Gal", "Lior"],
        ["Yilmaz", "Kaya", "Demir", "Celik", "Sahin", "Yildirim", "Ozturk", "Aydin", "Ozdemir", "Arslan",
         "Dogan", "Kilic", "Aslan", "Cetin", "Kara", "Koc", "Kurt", "Ozkan", "Simsek", "Polat",
         "Papadopoulos", "Nikolaou", "Georgiou", "Petrou", "Vasilakis", "Karagiannis", "Oikonomou", "Pappas", "Makris", "Stavrou",
         "Mizrahi", "Peretz", "Biton", "Dahan", "Avraham", "Friedman", "Malka", "Azulay", "Katz", "Shapiro"],
    ),
    "asia": (
        ["Haruto", "Yuto", "Sota", "Ren", "Riku", "Kaito", "Yuki", "Daiki", "Takumi", "Shota",
         "Minjun", "Seojun", "Doyun", "Jiho", "Jiwon", "Hyunwoo", "Jisung", "Donghyun", "Seungmin", "Taehyun",
         "Wei", "Hao", "Jie", "Lei", "Jun", "Yang", "Peng", "Tao", "Bo", "Chen"],
        ["Sato", "Suzuki", "Takahashi", "Tanaka", "Watanabe", "Ito", "Yamamoto", "Nakamura", "Kobayashi", "Kato",
         "Yoshida", "Yamada", "Sasaki", "Yamaguchi", "Matsumoto", "Inoue", "Kimura", "Hayashi", "Shimizu", "Mori",
         "Kwon", "Hwang", "Ahn", "Song", "Yoon", "Hong", "Jang", "Han", "Shin", "Kwak",
         "Zhang", "Wang", "Zhao", "Huang", "Zhou", "Zheng", "Liang", "Tang", "Deng", "Feng"],
    ),
    "afr_ar": (
        ["Amine", "Youssef", "Mehdi", "Karim", "Omar", "Tarek", "Sami", "Bilal", "Nabil", "Rami",
         "Moussa", "Ibrahima", "Mamadou", "Sekou", "Cheikh", "Ousmane", "Abdoulaye", "Kofi", "Kwame", "Samuel",
         "Emmanuel", "Victor", "Chidi", "Tunde", "Sadio", "Ismaila", "Pape", "Fode", "Lamine", "Bamba"],
        ["Benali", "Mansouri", "Haddad", "Khelifi", "Boudiaf", "Zidani", "Toumi", "Amrani", "Bensaid", "Cherif",
         "Diallo", "Traore", "Coulibaly", "Keita", "Kone", "Diarra", "Camara", "Cisse", "Toure", "Bamba",
         "Mensah", "Boateng", "Owusu", "Appiah", "Osei", "Asamoah", "Okafor", "Adebayo", "Balogun", "Eze",
         "Ndiaye", "Sarr", "Diop", "Gueye", "Faye", "Sylla", "Ballo", "Sanogo", "Kante", "Fofana"],
    ),
}

CITIZENSHIP_TO_POOL: dict[str, str] = {
    **COUNTRY_LANG_GROUP,
    "Japan": "asia", "South Korea": "asia", "Korea, South": "asia", "Korea, North": "asia",
    "China": "asia", "China PR": "asia", "Hongkong": "asia", "Hong Kong": "asia",
    "Macau": "asia", "Thailand": "asia",
    "Vietnam": "asia", "Indonesia": "asia", "Malaysia": "asia", "Philippines": "asia",
    "Chinese Taipei": "asia", "Cambodia": "asia", "Myanmar": "asia", "Singapore": "asia",
    "Saudi Arabia": "afr_ar", "Egypt": "afr_ar", "Morocco": "afr_ar", "Algeria": "afr_ar",
    "Tunisia": "afr_ar", "Qatar": "afr_ar", "United Arab Emirates": "afr_ar", "Jordan": "afr_ar",
    "Iraq": "afr_ar", "Iran": "afr_ar", "Oman": "afr_ar", "Lebanon": "afr_ar", "Libya": "afr_ar",
    "Senegal": "afr_ar", "Nigeria": "afr_ar", "Ghana": "afr_ar", "Cameroon": "afr_ar",
    "Cote d'Ivoire": "afr_ar", "Ivory Coast": "afr_ar", "Mali": "afr_ar", "Guinea": "afr_ar",
    "Burkina Faso": "afr_ar", "DR Congo": "afr_ar", "Ethiopia": "afr_ar", "Uganda": "afr_ar",
}


def _primary_citizenship(raw_cit: str | None) -> str:
    if not raw_cit:
        return ""
    s = raw_cit.strip()
    if s.startswith("["):
        try:
            arr = json.loads(s)
            if isinstance(arr, list) and arr:
                return str(arr[0])
        except Exception:
            pass
    return s


def shift_birth_date(birth_date: str | None, player_id: int) -> str:
    if not birth_date:
        return ""
    m = re.fullmatch(r"(\d{4})-(\d{2})-(\d{2})", birth_date.strip())
    if not m:
        return birth_date
    year = m.group(1)
    orig_m, orig_d = int(m.group(2)), int(m.group(3))
    h = stable_hash_int(f"bday:{player_id}:of_clean_v1")
    new_m = (h % 12) + 1
    new_d = ((h >> 8) % 28) + 1
    if new_m == orig_m and new_d == orig_d:
        new_d = (new_d % 28) + 1
    return f"{year}-{new_m:02d}-{new_d:02d}"


def generate_clean_player(
    row: dict[str, Any],
    mode: str,
    players_top: dict[str, Any],
    team_used_lastnames: set[str] | None = None,
) -> dict[str, str]:
    pid = int(row["id"])
    orig_name = str(row.get("name") or "").strip()
    orig_first = str(row.get("firstname") or "").strip()
    orig_last = str(row.get("lastname") or "").strip()
    orig_bday = str(row.get("birth_date") or "").strip()
    clean_bday = shift_birth_date(orig_bday, pid)

    is_mononym = (not orig_first) or (not orig_last)

    if mode == "phonetic":
        curated = players_top.get(str(pid))
        if curated:
            return {
                "name": curated["name"],
                "firstname": curated["firstname"],
                "lastname": curated["lastname"],
                "birth_date": clean_bday,
            }

        h = stable_hash_int(f"player_phon:{pid}")
        if is_mononym:
            mono_src = orig_last or orig_first or orig_name
            clean_mono = phonetic_mutate_word(mono_src, h)
            if norm_key(clean_mono) == norm_key(orig_name) or norm_key(clean_mono) == norm_key(mono_src):
                clean_mono = clean_mono + "o"
            return {
                "name": clean_mono,
                "firstname": "",
                "lastname": clean_mono,
                "birth_date": clean_bday,
            }

        clean_last = phonetic_mutate_word(orig_last, h)
        if norm_key(clean_last) == norm_key(orig_last):
            clean_last = strip_accents(orig_last) + "o"
        # Abbreviate firstname to initial (spec §3.2 #7)
        initial = strip_accents(orig_first)[:1].upper()
        clean_first = f"{initial}." if initial else ""
        clean_name = f"{clean_first} {clean_last}".strip()
        return {
            "name": clean_name,
            "firstname": clean_first,
            "lastname": clean_last,
            "birth_date": clean_bday,
        }

    # mode == "random"
    cit = _primary_citizenship(row.get("citizenship"))
    pool_key = CITIZENSHIP_TO_POOL.get(cit, "en")
    firsts, lasts = RANDOM_POOLS.get(pool_key, RANDOM_POOLS["en"])
    h = stable_hash_int(f"player_rand:{pid}")
    f_idx = h % len(firsts)
    l_idx = (h >> 16) % len(lasts)

    orig_first_n = norm_key(orig_first)
    orig_last_n = norm_key(orig_last)
    orig_name_n = norm_key(orig_name)

    clean_first = firsts[f_idx]
    for step in range(len(firsts)):
        cand = firsts[(f_idx + step) % len(firsts)]
        if norm_key(cand) != orig_first_n and norm_key(cand) != orig_name_n:
            clean_first = cand
            break

    clean_last = lasts[l_idx]
    for step in range(len(lasts)):
        cand = lasts[(l_idx + step) % len(lasts)]
        ck = norm_key(cand)
        if ck == orig_last_n or ck == orig_name_n:
            continue
        if team_used_lastnames is not None and ck in team_used_lastnames:
            continue
        clean_last = cand
        break
    else:
        # All pool surnames collided in this squad (e.g. >40 players same pool): compound cleanly
        base_l = lasts[l_idx]
        alt_l = lasts[(l_idx + 7) % len(lasts)]
        clean_last = f"{base_l}-{alt_l}"

    if team_used_lastnames is not None:
        team_used_lastnames.add(norm_key(clean_last))

    clean_name = f"{clean_first} {clean_last}".strip()
    return {
        "name": clean_name,
        "firstname": clean_first,
        "lastname": clean_last,
        "birth_date": clean_bday,
    }


# ---------------------------------------------------------------------------
# Preview report (--preview <N>)
# ---------------------------------------------------------------------------

FORBIDDEN_TRADEMARKS = [
    "premier league", "laliga", "la liga", "serie a", "série a", "serie b",
    "ligue 1", "ligue 2", "bundesliga", "eredivisie", "uefa", "fifa",
    "champions league", "europa league", "conference league", "libertadores",
    "sudamericana", "fa cup", "efl cup", "copa del rey", "dfb-pokal",
    "coppa italia", "coupe de france", "red bull", "transfermarkt",
    "efbet", "crystalbet", "meridianbet", "betway", "betclic", "superbet",
    "mcdonald", "jupiler", "croky",
]


def check_trademarks(value: str) -> list[str]:
    low = value.lower()
    hits = []
    for tm in FORBIDDEN_TRADEMARKS:
        if re.search(r"\b" + re.escape(tm) + r"\b", low):
            hits.append(tm)
    return hits


def run_preview(source_dir: Path, count: int, player_mode: str, out_report: Path | None) -> int:
    db_path = resolve_source_db(source_dir)
    tournaments_map, clubs_map, players_top = load_maps()

    comp_json_path = REPO_ROOT / "assets" / "data" / "competitions.json"
    competitions_json = {}
    if comp_json_path.is_file():
        with open(comp_json_path, encoding="utf-8") as f:
            competitions_json = json.load(f)

    conn = open_readonly_sqlite(db_path)
    try:
        cur = conn.cursor()
        league_rows = [
            dict(r)
            for r in cur.execute(
                """
                SELECT l.id, l.name, l.country_id, l.tier, l.tier_rank, c.name AS country_name
                FROM leagues l
                LEFT JOIN countries c ON l.country_id = c.id
                ORDER BY l.tier, l.tier_rank, l.id
                """
            )
        ]
        team_rows = [
            dict(r)
            for r in cur.execute(
                """
                SELECT t.id, t.league_id, t.country_id, t.name, t.shortname,
                       t.color1, t.color2, t.stadium_name, c.name AS country_name
                FROM teams t
                LEFT JOIN countries c ON t.country_id = c.id
                ORDER BY t.id
                """
            )
        ]

        clean_leagues = generate_clean_leagues(league_rows, tournaments_map)
        clean_cups = generate_clean_cups(competitions_json, tournaments_map)
        clean_clubs = generate_clean_clubs(team_rows, clubs_map)

        # Pick diverse sample of N clubs: ~20 curated top clubs + ~(N-20) auto-generated across many countries/tiers
        curated_sample_ids = [
            131, 418, 281, 985, 11, 631, 31, 148, 27, 16, 23826, 15,
            5, 46, 506, 6195, 583, 244, 610, 383, 294, 720, 409, 614, 189,
        ]
        team_by_id = {int(r["id"]): r for r in team_rows}
        sample_clubs: list[dict[str, Any]] = []
        seen_cids: set[int] = set()
        for cid in curated_sample_ids:
            if cid in team_by_id and len(sample_clubs) < min(20, count):
                sample_clubs.append(team_by_id[cid])
                seen_cids.add(cid)

        # Auto-generated clubs across diverse countries/tiers (including Red Bull / sponsor clubs!)
        auto_candidates = [
            r for r in team_rows
            if int(r["id"]) not in seen_cids
            and str(r["id"]) not in clubs_map
            and str(r["league_id"]) != "NAT"
        ]
        # Deterministically spread across countries
        auto_candidates.sort(key=lambda r: (stable_hash_int(f"sample_club:{r['id']}")))
        # Prioritize at least 2 sponsor/brand-named clubs if present in auto_candidates
        brand_auto = [
            r for r in auto_candidates
            if re.search(r"red bull|bayer|psv|rb |sap|honda|toyota|hyundai", str(r["name"]), re.I)
        ]
        picked_countries: set[str] = set()
        for r in brand_auto[:4]:
            if len(sample_clubs) < count:
                sample_clubs.append(r)
                seen_cids.add(int(r["id"]))
        for r in auto_candidates:
            if len(sample_clubs) >= count:
                break
            cid = int(r["id"])
            if cid in seen_cids:
                continue
            cn = str(r.get("country_name") or "")
            if cn not in picked_countries or len(picked_countries) >= 25:
                picked_countries.add(cn)
                sample_clubs.append(r)
                seen_cids.add(cid)

        # Pick diverse sample of N players: top stars + mononyms + <=2-letter surnames + regular players
        sample_players: list[dict[str, Any]] = []
        seen_pids: set[int] = set()

        def _add_players(query: str, limit: int) -> None:
            for r in cur.execute(query):
                if len(sample_players) >= count or limit <= 0:
                    break
                d = dict(r)
                pid = int(d["id"])
                if pid in seen_pids:
                    continue
                sample_players.append(d)
                seen_pids.add(pid)
                limit -= 1

        _add_players(
            """
            SELECT p.id, p.team_id, p.name, p.firstname, p.lastname, p.birth_date, p.citizenship,
                   t.name AS team_name
            FROM players p LEFT JOIN teams t ON p.team_id = t.id
            ORDER BY COALESCE(p.market_value, 0) DESC, COALESCE(p.overall, 0) DESC
            LIMIT 25
            """,
            min(18, count),
        )
        # Mononyms (empty firstname or empty lastname)
        _add_players(
            """
            SELECT p.id, p.team_id, p.name, p.firstname, p.lastname, p.birth_date, p.citizenship,
                   t.name AS team_name
            FROM players p LEFT JOIN teams t ON p.team_id = t.id
            WHERE (p.firstname IS NULL OR p.firstname = '' OR p.lastname IS NULL OR p.lastname = '')
              AND p.name IS NOT NULL AND p.name != ''
            ORDER BY COALESCE(p.market_value, 0) DESC, p.id ASC
            LIMIT 20
            """,
            min(10, max(0, count - len(sample_players))),
        )
        # <= 2-letter lastnames
        _add_players(
            """
            SELECT p.id, p.team_id, p.name, p.firstname, p.lastname, p.birth_date, p.citizenship,
                   t.name AS team_name
            FROM players p LEFT JOIN teams t ON p.team_id = t.id
            WHERE p.lastname IS NOT NULL AND length(trim(p.lastname)) BETWEEN 1 AND 2
              AND p.firstname IS NOT NULL AND p.firstname != ''
            ORDER BY COALESCE(p.market_value, 0) DESC, p.id ASC
            LIMIT 20
            """,
            min(10, max(0, count - len(sample_players))),
        )
        # Diverse regular players (not in players_top)
        _add_players(
            """
            SELECT p.id, p.team_id, p.name, p.firstname, p.lastname, p.birth_date, p.citizenship,
                   t.name AS team_name
            FROM players p LEFT JOIN teams t ON p.team_id = t.id
            WHERE p.firstname IS NOT NULL AND p.firstname != ''
              AND p.lastname IS NOT NULL AND length(p.lastname) >= 4
            ORDER BY (p.id * 2654435761) % 1000003
            LIMIT 40
            """,
            max(0, count - len(sample_players)),
        )

        # Audit invariants across ALL leagues, ALL clubs, and sampled players
        league_tm_hits = []
        for r in league_rows:
            lid = str(r["id"])
            hits = check_trademarks(clean_leagues[lid]["name"])
            if hits:
                league_tm_hits.append((lid, clean_leagues[lid]["name"], hits))

        cup_tm_hits = []
        for cid, cd in clean_cups.items():
            hits = check_trademarks(cd["name"])
            if hits:
                cup_tm_hits.append((cid, cd["name"], hits))

        club_same_hits = []
        club_tm_hits = []
        for r in team_rows:
            if str(r["league_id"]) == "NAT":
                continue
            tid = int(r["id"])
            cname = clean_clubs[tid]["name"]
            if norm_key(cname) == norm_key(str(r["name"])):
                club_same_hits.append((tid, r["name"], cname))
            hits = check_trademarks(cname)
            if hits:
                club_tm_hits.append((tid, cname, hits))

        # Generate players and verify invariants
        team_used: dict[int, set[str]] = {}
        player_results: list[tuple[dict[str, Any], dict[str, str]]] = []
        player_same_hits = []
        for r in sample_players:
            tid = int(r.get("team_id") or 0)
            used_set = team_used.setdefault(tid, set())
            clean_p = generate_clean_player(r, player_mode, players_top, used_set)
            player_results.append((r, clean_p))
            orig_first = str(r.get("firstname") or "").strip()
            orig_last = str(r.get("lastname") or "").strip()
            is_mono = (not orig_first) or (not orig_last)
            if is_mono:
                if norm_key(clean_p["name"]) == norm_key(str(r["name"])):
                    player_same_hits.append((r["id"], r["name"], clean_p["name"]))
            else:
                if norm_key(clean_p["lastname"]) == norm_key(orig_last):
                    player_same_hits.append((r["id"], orig_last, clean_p["lastname"]))

        # Build Markdown report
        lines: list[str] = []
        lines.append(f"# Clean Base Preview Report (`--player-names {player_mode}`)")
        lines.append("")
        lines.append(f"- Source DB (read-only): `{db_path}`")
        lines.append(
            f"- Totals checked: **{len(league_rows)} leagues**, **{len(clean_cups)} domestic cups**, "
            f"**{len(team_rows)} teams**, **{len(sample_players)} sampled players**"
        )
        lines.append(
            f"- Invariant audit: league trademarks=`{len(league_tm_hits)}`, "
            f"cup trademarks=`{len(cup_tm_hits)}`, "
            f"club unchanged=`{len(club_same_hits)}`, club trademarks=`{len(club_tm_hits)}`, "
            f"player unchanged=`{len(player_same_hits)}`"
        )
        lines.append("")

        # 1. Continental + Top-30 Leagues & Cups
        lines.append("## 1. Continental Tournaments (14)")
        lines.append("")
        lines.append("| ID | Clean Name | Short |")
        lines.append("|---|---|---|")
        for cid, entry in tournaments_map.get("continental", {}).items():
            lines.append(f"| `{cid}` | **{entry['name']}** | `{entry['short_name']}` |")
        lines.append("")

        lines.append("## 2. Top-30 Leagues & Cups (+ Regional Auto-Templates)")
        lines.append("")
        lines.append("| ID | Country | Original | Clean Name | Short | Source |")
        lines.append("|---|---|---|---|---|---|")
        league_by_id = {str(r["id"]): r for r in league_rows}
        top_league_ids = [
            "GB1", "GB2", "ES1", "ES2", "IT1", "IT2", "L1", "L2", "FR1", "FR2",
            "NL1", "PO1", "BE1", "TR1", "SC1", "GR1", "A1", "C1", "RU1", "UKR1",
            "BRA1", "ARGC", "MEXA", "MLS1", "JAP1", "RSK1", "SA1",
        ]
        for lid in top_league_ids:
            if lid in league_by_id:
                r = league_by_id[lid]
                cl = clean_leagues[lid]
                lines.append(
                    f"| `{lid}` | {r.get('country_name','')} | {r['name']} | "
                    f"**{cl['name']}** | `{cl['short_name']}` | curated |"
                )
        # Add 10 auto-generated leagues from diverse countries
        auto_leagues = [
            r for r in league_rows
            if str(r["id"]) not in tournaments_map.get("leagues", {})
            and str(r["id"]) != "NAT"
        ]
        shown_auto_countries: set[str] = set()
        added_auto = 0
        for r in auto_leagues:
            cn = str(r.get("country_name") or "")
            if cn in shown_auto_countries:
                continue
            shown_auto_countries.add(cn)
            lid = str(r["id"])
            cl = clean_leagues[lid]
            lines.append(
                f"| `{lid}` | {cn} | {r['name']} | **{cl['name']}** | `{cl['short_name']}` | auto |"
            )
            added_auto += 1
            if added_auto >= 10:
                break

        # Top domestic cups
        top_cup_ids = ["FAC", "CGB", "CDR", "CIT", "DFB", "FRC", "NLP", "POPO", "CCB", "TRP", "BRC", "ARCA"]
        comps = competitions_json.get("competitions", {})
        for cid in top_cup_ids:
            if cid in clean_cups:
                orig_c = comps.get(cid, {})
                cc = clean_cups[cid]
                lines.append(
                    f"| `{cid}` | {orig_c.get('country','')} | {orig_c.get('label','')} | "
                    f"**{cc['name']}** | `{cc['short_name']}` | cup |"
                )
        lines.append("")

        # 3. Sampled Clubs
        lines.append(f"## 3. Sampled Clubs ({len(sample_clubs)})")
        lines.append("")
        lines.append("| ID | League | Country | Original | Clean Name | Short | Clean Stadium | Src |")
        lines.append("|---|---|---|---|---|---|---|---|")
        for r in sample_clubs:
            tid = int(r["id"])
            cc = clean_clubs[tid]
            src = "top" if str(tid) in clubs_map else "auto"
            lines.append(
                f"| `{tid}` | `{r['league_id']}` | {r.get('country_name','')} | {r['name']} | "
                f"**{cc['name']}** | `{cc['shortname']}` | {cc['stadium_name']} | {src} |"
            )
        lines.append("")

        # 4. Sampled Players
        lines.append(f"## 4. Sampled Players ({len(player_results)}, mode=`{player_mode}`)")
        lines.append("")
        lines.append("| ID | Kind | Original | Clean Name | Clean First / Last | Birth Date (orig → clean) |")
        lines.append("|---|---|---|---|---|---|")
        for r, cp in player_results:
            orig_f = str(r.get("firstname") or "").strip()
            orig_l = str(r.get("lastname") or "").strip()
            if (not orig_f) or (not orig_l):
                kind = "mononym"
            elif len(orig_l) <= 2:
                kind = "short<=2"
            elif player_mode == "phonetic" and str(r["id"]) in players_top:
                kind = "top"
            else:
                kind = "auto"
            lines.append(
                f"| `{r['id']}` | {kind} | {r['name']} | **{cp['name']}** | "
                f"`{cp['firstname']}` / `{cp['lastname']}` | "
                f"`{r.get('birth_date','')}` → `{cp['birth_date']}` |"
            )
        lines.append("")

        report = "\n".join(lines)
        if out_report is not None:
            out_report.parent.mkdir(parents=True, exist_ok=True)
            out_report.write_text(report, encoding="utf-8")

        # Print safely on Windows consoles (UTF-8)
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        print(report)

        if league_tm_hits or cup_tm_hits or club_same_hits or club_tm_hits or player_same_hits:
            print("\nINVARIANT VIOLATIONS DETECTED:", file=sys.stderr)
            if league_tm_hits:
                print("  league_tm_hits:", league_tm_hits[:10], file=sys.stderr)
            if cup_tm_hits:
                print("  cup_tm_hits:", cup_tm_hits[:10], file=sys.stderr)
            if club_same_hits:
                print("  club_same_hits:", club_same_hits[:10], file=sys.stderr)
            if club_tm_hits:
                print("  club_tm_hits:", club_tm_hits[:10], file=sys.stderr)
            if player_same_hits:
                print("  player_same_hits:", player_same_hits[:10], file=sys.stderr)
            return 2
        return 0
    finally:
        conn.close()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--source-dir",
        type=Path,
        default=Path(os.environ.get("OF_REAL_SOURCE_DIR", "")),
        help="Read-only source directory containing real data/databases/default/open_football.sqlite",
    )
    parser.add_argument(
        "--player-names",
        choices=("phonetic", "random"),
        default="phonetic",
        help="Player pseudonym generation mode (default: phonetic)",
    )
    parser.add_argument(
        "--preview",
        type=int,
        default=0,
        help="Preview N clubs and N players plus top-30 leagues/cups without writing to data/",
    )
    parser.add_argument(
        "--out-report",
        type=Path,
        default=None,
        help="Optional path to also write the markdown preview report",
    )
    args = parser.parse_args()

    if not str(args.source_dir):
        parser.error("Pass --source-dir <path> or set OF_REAL_SOURCE_DIR")

    if args.preview > 0:
        return run_preview(args.source_dir, args.preview, args.player_names, args.out_report)

    print("Full clean-base build mode will be enabled in Ticket 11 after visual gate approval. Use --preview 50.")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
