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
import datetime
import hashlib
import json
import os
import re
import shutil
import sqlite3
import sys
import unicodedata
from pathlib import Path
from typing import Any

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
MAPS_DIR = SCRIPT_DIR / "clean_base_maps"
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import build_team_eligibility
import of_lower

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
    "mks", "gks", "rks", "zks", "csm", "ofk", "kfc", "mfk", "fa", "kf",
    "nd", "es", "rfc", "asc", "ifk", "il", "umf", "cska", "ska", "cfr",
    "fcv", "acsc", "lnz", "imt", "mtk", "eto", "ae", "aek", "paok", "ofi",
    "pas", "fcsb", "lask", "wac", "wks", "ksp", "bks", "mzks", "cwks",
    "kfum", "hif", "dif", "rfk", "gfk", "sfk", "zfk", "kfk", "tj", "vfr",
    "vfc", "vfv", "fv", "tv", "djk", "asv", "bsv", "csv", "esv", "gsv",
    "hsv", "ksv", "lsv", "nsv", "rsv", "usv", "vsv", "wsv", "gsd", "apd",
    "pol", "osk", "uta", "aif", "is", "tc", "te", "vsc", "bvsc", "dvsc",
    "ftc", "ute", "zte", "hd", "jef", "usm", "js", "mc", "rs", "far",
    "ess", "css", "cab", "sa", "hk", "kr", "ka", "fh", "ibv", "ia", "nsi",
    "ak", "bfc", "fci", "sv", "spg",
    "club", "clube", "futebol", "futbol", "football", "foot-ball", "foot",
    "ball", "calcio", "deportivo", "deportiva", "deportes", "esportiu",
    "esportiva", "atletico", "atlético", "athletico", "esporte", "fotball",
    "fotboll", "fodbold", "fodboldklub", "futbolo", "akademija", "akademia",
    "akademie", "academia", "sport", "sports", "sociedade", "sociedad",
    "societa", "regatas", "balompie", "balompié", "associacao", "asociacion",
    "agrupacion", "agrupacao", "gremio", "uniao", "union", "unie", "sporting",
    "racing", "olympique", "olympic", "stade", "real", "royal", "koninklijke",
    "inter", "internacional", "internazionale", "athletic", "sportivo",
    "sportiva", "sportif", "sportive", "sportverein", "spielvereinigung",
    "turnverein", "rasenballsport", "ballspielverein", "boldklub", "boldklubben",
    "idrettslag", "idrottsforening", "palloseura", "jalkapalloklubi",
    "jalkapalloseura", "voetbal", "voetbalclub", "voetbalvereniging",
    "labdarugo", "nogometni", "fudbalski", "futbolni", "futbolnyi",
    "pilkarski", "klub", "klubu", "klubi", "klubb", "klubben", "verein",
    "girondins", "elite",
    "de", "del", "da", "do", "dos", "das", "la", "le", "les", "el", "los",
    "las", "e", "y", "and", "und", "et", "der", "van", "von", "zu",
}

# Club society / brand / historical prefixes that precede a city name (stripped
# ONLY while at least one other token remains, so the city survives).
CLUB_BRAND_PREFIXES = {
    # Post-Soviet / Russia / Ukraine / Belarus / CIS
    "dinamo", "dynamo", "spartak", "sparta", "slavia", "slovan",
    "lokomotiv", "lokomotiva", "lokomotive", "torpedo", "zenit", "rubin",
    "fakel", "baltika", "akron", "akhmat", "rodina", "krylya", "sovetov",
    "rotor", "shinnik", "neftekhimik", "tekstilshchik", "kamaz", "enisey",
    "yenisey", "ural", "volga", "veles", "sokol", "chernomorets", "chornomorets",
    "arsenal", "shakhtar", "shakhter", "shakhtyor", "karpaty", "kolos",
    "kryvbas", "veres", "bukovyna", "vorskla", "zorya", "metalist", "obolon",
    "polissya", "epitsentr", "livyi", "bereg", "metallurg", "metalurg",
    "neftchi", "naft", "traktor", "tractor", "khimik", "avangard", "zvezda",
    "luch", "vityaz", "chaika", "chayka", "stroitel", "energia", "energie",
    "energetik", "druzhba", "mashuk", "salyut", "salut", "iskra", "meteor",
    "kristall", "almaz", "gornyak", "belshina", "naftan", "neman", "isloch",
    "bate", "kairat", "ordabasy", "tobol", "zhetysu", "kaisar", "kyzylzhar",
    "qarabag", "sabah", "sabail", "zira", "turan", "pakhtakor", "bunyodkor",
    "nasaf", "navbahor", "sheriff", "zimbru", "petrocub", "milsami",
    "pyunik", "ararat", "urartu", "noah", "alashkert", "shirak",
    "zalgiris", "riteriai", "suduva", "banga", "flora", "levadia", "kalju",
    # Germany / Austria / Switzerland
    "arminia", "eintracht", "borussia", "werder", "hertha", "holstein",
    "greuther", "fortuna", "hansa", "alemannia", "preussen", "waldhof",
    "viktoria", "victoria", "erzgebirge", "jahn", "kickers", "wacker",
    "sturm", "rapid", "austria", "admira", "blau-weiss", "rot-weiss",
    "schwarz-weiss", "grasshopper", "servette", "young", "boys",
    # Poland / Czechia / Slovakia
    "gornik", "jagiellonia", "korona", "lech", "legia", "motor", "piast",
    "pogon", "radomiak", "rakow", "slask", "widzew", "wieczysta", "wisla",
    "stal", "zaglebie", "miedz", "arka", "lechia", "ruch", "polonia",
    "odra", "chrobry", "termalica", "sandecja", "puszcza", "podbeskidzie",
    "resovia", "hutnik", "banik", "bohemians", "dukla", "sigma", "zbrojovka",
    "artis",
    # Balkans / Romania / Bulgaria / Hungary / Greece / Turkey
    "hajduk", "slaven", "belupo", "partizan", "radnicki", "radnik",
    "vojvodina", "zeleznicar", "zeljeznicar", "macva", "mladost", "napredak",
    "javor", "proleter", "metalac", "kolubara", "zrinjski", "borac", "sloboda",
    "olimpija", "sutjeska", "buducnost", "vardar", "shkendija", "rabotnicki",
    "arda", "botev", "cherno", "more", "dunav", "levski", "ludogorets",
    "septemvri", "beroe", "pirin", "hebar", "etar", "corvinul", "universitatea",
    "politehnica", "farul", "petrolul", "otelul", "sepsi", "gloria",
    "csikszereda", "unirea", "viitorul", "astra", "chindia", "concordia",
    "aris", "atromitos", "iraklis", "apollon", "asteras", "panathinaikos",
    "olympiacos", "olympiakos", "genclerbirligi", "omonia", "anorthosis",
    # Netherlands / Belgium / Portugal / Italy / Spain / France
    "excelsior", "heracles", "feyenoord", "ajax", "willem", "cambuur",
    "cercle", "estrela", "academico", "academica", "juventus", "virtus",
    "audace", "nuova", "vis", "aurora", "oud-heverlee", "zulte",
    # Japan
    "avispa", "cerezo", "fagiano", "gamba", "sanfrecce", "v-varen", "vissel",
    "jubilo", "montedio", "roasso", "vegalta", "ventforet", "zweigen",
    "sagan", "albirex", "consadole", "renofa", "thespakusatsu", "giravanz",
    "gainare", "kataller", "vanraure", "kamatamare", "tegevajaro",
    # Israel / Middle East / Americas / Scandinavia
    "hapoel", "maccabi", "beitar", "ironi", "sektzia", "bnei",
    "kfum-kameratene", "kameratene", "red", "star",
    "universidad", "independiente", "estudiantes", "gimnasia", "defensa",
    "talleres", "instituto", "huracan", "argentinos", "central",
}

# Club nickname suffixes that follow a city name (stripped while len(tokens) > 1).
CLUB_NICKNAME_SUFFIXES = {
    "united", "city", "town", "rovers", "wanderers", "albion", "county",
    "forest", "palace", "hotspur", "rangers", "thistle", "wednesday",
    "argyle", "orient", "victory", "glory", "roar", "phoenix", "jets",
    "sounders", "timbers", "galaxy", "fire", "rapids", "crew", "revolution",
    "earthquakes", "whitecaps", "impact", "steelers", "bluewings", "motors",
    "citizen", "antlers", "reysol", "frontale", "sanga", "zelvia",
    "hollyhock", "grampus", "s-pulse", "verdy", "marinos", "diamonds",
    "stars", "arrows", "chiefs", "pirates", "sundowns", "tigers", "lions",
    "eagles", "wolves", "bears", "dragons", "spartacus", "praia",
    "juniors", "boys", "youth", "amateurs", "park", "vale", "villa",
    "harriers", "alexandra", "stanley", "dons", "mariners", "shrimps",
    "warriors", "knights", "kings", "royals", "saints", "angels", "devils",
    "bulls", "hawks", "falcons", "sharks", "dolphins", "panthers", "cougars",
    "wildcats", "raiders", "strikers", "dynamite", "lightning", "thunder",
    "storm", "wave", "breakers", "force", "fury", "spirit", "pride", "reign",
    "courage", "current", "thorns", "loons", "f", "old",
    "kickers", "central", "fortuna", "universidad",
    "red", "black", "white", "blue", "green", "yellow", "gold",
}

# Countries where "<City> <ClubNickname>" (city-first) is the dominant naming order.
CITY_FIRST_COUNTRIES = {
    "england", "scotland", "wales", "northern ireland", "ireland",
    "united states", "canada", "australia", "new zealand", "south africa",
    "korea, south", "south korea", "china", "india", "malaysia",
    "singapore", "thailand", "indonesia", "vietnam", "philippines",
    "hong kong", "nigeria", "ghana", "kenya", "zambia", "zimbabwe",
}

# Leading words that belong to a two-word city name (e.g. "Nizhniy Novgorod",
# "Novi Sad", "St. Gallen", "Naberezhnye Chelny", "Kryvyi Rig", "Mlada Boleslav").
MULTI_WORD_CITY_PREFIXES = {
    "st", "st.", "saint", "sainte", "sankt", "san", "santa", "santo", "sao",
    "sf", "sf.", "novi", "novy", "new", "nizhniy", "nizhny", "veliky",
    "velikiy", "velika", "veliko", "naberezhnye", "kryvyi", "krivoy",
    "belo", "porto", "rio", "las", "los", "kuala", "ho", "tel", "beer",
    "kiryat", "mlada", "hradec", "ceske", "banska", "dunajska", "zlate",
    "stara", "targu", "piatra", "miercurea", "sfantu", "den", "bad",
    "neu", "alt", "ober", "unter", "gross", "klein", "west", "east",
    "north", "south", "upper", "lower", "great", "little", "mount",
    "fort", "port", "cape", "hong", "buenos", "costa", "puerto",
    "ciudad", "villa", "valle", "monte", "campo", "ponta", "vila",
    "nova", "novo", "alta", "alto", "baja", "sierra", "cabo", "playa",
    "isla", "banja", "siroki", "gornji", "donji", "sremska", "backa",
    "bielsko", "gorzow", "zielona", "jelenia", "nowy", "stary", "nowa",
    "stalowa", "ruda", "tarnowskie", "jastrzebie", "milton", "crystal",
    "salt", "kansas", "la", "le", "el",
}

CITY_DEMONYM_MAP = {
    "grazer": "Graz",
    "karlsruher": "Karlsruhe",
    "wolfsberger": "Wolfsberg",
    "hamburger": "Hamburg",
    "chemnitzer": "Chemnitz",
    "hallescher": "Halle",
    "dresdner": "Dresden",
    "berliner": "Berlin",
    "wiener": "Vienna",
    "munchner": "Munich",
    "nurnberger": "Nuremberg",
    "frankfurter": "Frankfurt",
    "kolner": "Koln",
    "linzer": "Linz",
    "salzburger": "Salzburg",
    "aachener": "Aachen",
    "bielefelder": "Bielefeld",
    "stuttgarter": "Stuttgart",
    "wurzburger": "Wurzburg",
    "debreceni": "Debrecen",
    "paksi": "Paks",
    "zalaegerszegi": "Zalaegerszeg",
    "szombathelyi": "Szombathely",
    "kecskemeti": "Kecskemet",
    "gyori": "Gyor",
    "fehervari": "Fehervar",
    "diosgyori": "Miskolc",
    "sint-truidense": "Sint-Truiden",
    "aalesunds": "Aalesund",
    "halmstads": "Halmstad",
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
    s = orig_name.strip()
    if re.match(r"^Jong\s+", s, flags=re.I):
        return re.sub(r"^Jong\s+", "", s, flags=re.I).strip(), "U21"
    m = re.search(
        r"\s+(U-?(?:17|18|19|20|21|22|23)|Sub-?(?:17|18|19|20|21|22|23)|II|III|IV|B|C|2|Reserves?|Primavera)\s*$",
        s,
        flags=re.I,
    )
    if m:
        tag = m.group(1).replace("-", "")
        low = tag.lower()
        if low.startswith("sub"):
            tag = "U" + tag[3:]
        elif low in ("reserve", "reserves"):
            tag = "B"
        elif low == "primavera":
            tag = "U19"
        elif low == "2":
            tag = "II"
        else:
            tag = tag.upper()
        return s[: m.start()].strip(), tag
    return s, ""


def _normalize_city_token(token: str) -> str:
    low = strip_accents(token).lower()
    if low in CITY_DEMONYM_MAP:
        return CITY_DEMONYM_MAP[low]
    # Turkish "-spor" clubs (Alanyaspor -> Alanya, Konyaspor -> Konya, Rizespor -> Rize)
    if low.endswith("spor") and len(token) >= 7:
        return token[:-4]
    # Slash-separated club names like "Bodø/Glimt" -> keep the city half ("Bodø")
    if "/" in token:
        left = token.split("/", 1)[0].strip()
        if len(left) >= 3:
            return left
    # "-Sport" hyphenated suffix like "Lausanne-Sport" -> "Lausanne"
    if low.endswith("-sport") and len(token) > 8:
        return token[:-6]
    return token


def _strip_brands_and_legal(raw: str) -> list[str]:
    text = raw
    # Strip short 2-3 letter state/region abbreviations like (PA), (SP), (SdE),
    # while keeping real city names in parentheses like (Río Cuarto), (Chivilcoy).
    text = re.sub(r"\(\s*[A-Za-z]{2,3}\s*\)", " ", text)
    text = re.sub(r"\bolympic\b", "Olympia", text, flags=re.I)
    for pat in BRAND_STOP_PATTERNS:
        text = re.sub(pat, " ", text, flags=re.I)
    # Remove leading/standalone numeric prefixes & founding years (1.FC, 1899, 1904, 05, 96)
    text = re.sub(r"\b\d+\.?\s*", " ", text)
    # Remove punctuation except apostrophes, hyphens, and slashes inside words
    text = re.sub(r"[()\"',.&]+", " ", text)
    tokens = [t.strip("-") for t in text.split() if t.strip("-")]
    kept: list[str] = []
    for t in tokens:
        t = _normalize_city_token(t)
        low = strip_accents(t).lower()
        if not t or low in LEGAL_TOKENS or re.fullmatch(r"\d+", t):
            continue
        kept.append(t)
    return kept


def _extract_city_core(tokens: list[str], country_name: str, tid: int) -> str:
    if not tokens:
        return f"Metro {tid % 900 + 100}"
    work = list(tokens)
    # Strip trailing/leading 2-4 letter ALL-CAPS club acronyms (FCO, HSC, AF, SAD, VTK, PSM, SHB, etc.)
    while len(work) > 1 and re.fullmatch(r"[A-Z]{2,4}", work[-1]):
        work.pop()
    while len(work) > 1 and re.fullmatch(r"[A-Z]{2,4}", work[0]):
        work.pop(0)
    # Strip trailing English/world nickname suffixes while another token remains
    while len(work) > 1 and strip_accents(work[-1]).lower() in CLUB_NICKNAME_SUFFIXES:
        work.pop()
    # Strip leading sports-society / club-brand words while another token remains
    while len(work) > 1 and strip_accents(work[0]).lower() in CLUB_BRAND_PREFIXES:
        work.pop(0)
    # One more pass in case stripping exposed another trailing acronym/suffix
    while len(work) > 1 and (
        re.fullmatch(r"[A-Z]{2,4}", work[-1])
        or strip_accents(work[-1]).lower() in CLUB_NICKNAME_SUFFIXES
    ):
        work.pop()
    if len(work) == 1:
        return work[0]
    city_first = strip_accents(country_name).lower() in CITY_FIRST_COUNTRIES
    if city_first:
        if strip_accents(work[0]).lower() in MULTI_WORD_CITY_PREFIXES:
            return f"{work[0]} {work[1]}"
        return work[0]
    # City-last convention (Russia, Eastern/Central/Southern/Northern Europe, Balkans, Japan, LatAm, etc.)
    if strip_accents(work[-2]).lower() in MULTI_WORD_CITY_PREFIXES:
        return f"{work[-2]} {work[-1]}"
    return work[-1]


def generate_clean_clubs(
    teams_rows: list[dict[str, Any]],
    clubs_map: dict[str, Any],
) -> dict[int, dict[str, str]]:
    """Return {team_id: {'name': ..., 'shortname': ..., 'stadium_name': ...}}."""
    result: dict[int, dict[str, str]] = {}
    used_per_league: dict[str, set[str]] = {}

    # Sort deterministically by (league_id, id)
    sorted_teams = sorted(teams_rows, key=lambda r: (str(r["league_id"]), int(r["id"])))

    # Index curated parent club names by normalized original name so reserve/youth
    # sides (e.g. "Hertha BSC II", "Arsenal FC U21", "Juventus Primavera") inherit
    # their parent's curated city name automatically.
    curated_by_orig: dict[str, dict[str, str]] = {}
    for row in sorted_teams:
        tid_s = str(int(row["id"]))
        if tid_s in clubs_map:
            key = norm_key(str(row.get("name") or ""))
            if key:
                curated_by_orig[key] = clubs_map[tid_s]
            stem_k = norm_key(" ".join(_strip_brands_and_legal(str(row.get("name") or ""))))
            if stem_k and stem_k not in curated_by_orig:
                curated_by_orig[stem_k] = clubs_map[tid_s]

    for row in sorted_teams:
        tid = int(row["id"])
        lid = str(row["league_id"])
        orig = str(row["name"] or "")
        country_name = str(row.get("country_name") or "")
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
        if not curated:
            stem_raw_chk, reserve_tag_chk = _extract_reserve_tag(orig)
            if reserve_tag_chk:
                parent_cur = curated_by_orig.get(norm_key(stem_raw_chk))
                if not parent_cur:
                    parent_cur = curated_by_orig.get(
                        norm_key(" ".join(_strip_brands_and_legal(stem_raw_chk)))
                    )
                if parent_cur:
                    curated = {
                        "name": f"{parent_cur['name']} {reserve_tag_chk}",
                        "shortname": parent_cur.get("shortname", ""),
                    }
        if curated:
            cname = curated["name"]
            short = curated.get("shortname") or _make_shortname(cname, tid)
        else:
            stem_raw, reserve_tag = _extract_reserve_tag(orig)
            tokens = _strip_brands_and_legal(stem_raw)
            core = _extract_city_core(tokens, country_name, tid)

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


# ---------------------------------------------------------------------------
# Full Clean-Base Build (Ticket 11)
# ---------------------------------------------------------------------------

RUNTIME_ASSET_JSONS: tuple[str, ...] = (
    "competitions.json",
    "confederations.json",
    "league_regulations.json",
    "league_pyramids.json",
    "continental_2026.json",
    "europe_2026_27.json",
    "club_coefficients.json",
    "country_coefficients.json",
    "intl_calendar.json",
)

EDITORIAL_EXACT_KEYS = frozenset({
    "source",
    "source_name",
    "basis",
    "notes",
    "allocation_rule",
    "traps",
    "title_holders",
    "conflicts",
    "missing",
    "selection",
    "confidence",
})

UEFA_CUP_SLOT_MIGRATION: dict[str, tuple[str | None, str | None]] = {
    "England": ("FAC", "CGB"),
    "Italy": ("CIT", None),
    "Spain": ("CDR", None),
    "Germany": ("DFB", None),
    "France": ("FRC", None),
    "Portugal": ("POPO", None),
}

CONF_COMP_CANONICAL: dict[tuple[str, str], str] = {
    ("conmebol", "libertadores"): "CLI",
    ("conmebol", "sudamericana"): "CS",
    ("afc", "acl_elite"): "ACLE",
    ("afc", "acl_two"): "ACL2",
    ("afc", "afc_challenge_league"): "AFCP",
    ("caf", "champions_league"): "CAF_CL",
    ("caf", "confederation_cup"): "CAF_CC",
    ("concacaf", "champions_cup"): "CCL",
    ("ofc", "champions_league"): "OFC_CL",
}


def _is_editorial_key(key: str) -> bool:
    lk = key.lower()
    if lk.startswith("_"):
        return True
    if lk in EDITORIAL_EXACT_KEYS:
        return True
    if lk.startswith("quote"):
        return True
    if "note" in lk:
        return True
    return False


def _strip_editorial(obj: Any) -> Any:
    if isinstance(obj, dict):
        return {
            k: _strip_editorial(v)
            for k, v in obj.items()
            if not _is_editorial_key(str(k))
        }
    if isinstance(obj, list):
        return [_strip_editorial(v) for v in obj]
    return obj


def _sanitize_intl_label(label: str) -> str:
    s = (label or "").strip()
    if not s:
        return "International Window"
    year_m = re.search(r"\b(20\d{2})\b", s)
    year_s = f" {year_m.group(1)}" if year_m else ""
    sl = s.lower()
    if "world cup" in sl or "fifa" in sl:
        return f"World Finals{year_s}"
    if "uefa euro" in sl or "euro 20" in sl:
        return f"European Finals{year_s}"
    if "africa cup of nations" in sl or "afcon" in sl or "caf" in sl:
        return f"African Finals{year_s}"
    if "gold cup" in sl or "concacaf" in sl:
        return f"North American Finals{year_s}"
    if "asian cup" in sl or "afc" in sl:
        suffix = " (final stage)" if "final stage" in sl else ""
        return f"Asian Finals{year_s}{suffix}"
    if "copa america" in sl or "copa américa" in sl or "conmebol" in sl:
        return f"South American Finals{year_s}"
    if "olympic" in sl:
        return f"Summer Games{year_s}"
    return s


def sanitize_runtime_jsons(
    source_assets_data: Path,
    out_assets_data: Path,
    tournaments_map: dict[str, Any],
    clean_cups: dict[str, dict[str, str]],
) -> dict[str, int]:
    """Sanitize all 9 runtime assets/data/*.json files strictly per Spec §3.1."""
    out_assets_data.mkdir(parents=True, exist_ok=True)
    continental_names = tournaments_map.get("continental", {})
    written: dict[str, int] = {}

    for fname in RUNTIME_ASSET_JSONS:
        src_path = source_assets_data / fname
        if not src_path.is_file():
            raise FileNotFoundError(f"Missing runtime JSON in source: {src_path}")
        raw = json.loads(src_path.read_text(encoding="utf-8"))

        if fname == "competitions.json":
            cleaned = _strip_editorial(raw)
            comps = cleaned.get("competitions", {})
            for cid, entry in comps.items():
                if isinstance(entry, dict) and cid in clean_cups:
                    entry["label"] = clean_cups[cid]["name"]
            cleaned["competitions"] = comps

        elif fname == "confederations.json":
            cleaned = _strip_editorial(raw)
            # UEFA cup_slots migration to main_cup_id / second_cup_id + clean extras
            uefa = cleaned.get("uefa", {})
            if isinstance(uefa, dict):
                cup_slots = uefa.get("cup_slots")
                if isinstance(cup_slots, list):
                    for slot in cup_slots:
                        if not isinstance(slot, dict):
                            continue
                        assoc = str(slot.get("association") or slot.get("country") or "")
                        if assoc in UEFA_CUP_SLOT_MIGRATION:
                            m_id, s_id = UEFA_CUP_SLOT_MIGRATION[assoc]
                            slot["main_cup_id"] = m_id
                            slot["second_cup_id"] = s_id
                        slot.pop("main_cup", None)
                        slot.pop("second_cup", None)
                elif isinstance(cup_slots, dict):
                    for country, slot in cup_slots.items():
                        if not isinstance(slot, dict):
                            continue
                        if country in UEFA_CUP_SLOT_MIGRATION:
                            m_id, s_id = UEFA_CUP_SLOT_MIGRATION[country]
                            slot["main_cup_id"] = m_id
                            slot["second_cup_id"] = s_id
                        slot.pop("main_cup", None)
                        slot.pop("second_cup", None)
                coeffs = uefa.get("coefficients", [])
                if isinstance(coeffs, list):
                    for item in coeffs:
                        if isinstance(item, dict) and "extra" in item:
                            ex = str(item.get("extra") or "")
                            item["extra"] = "+1 (EPS)" if "EPS" in ex else None
            # Clean continental competition names for non-UEFA blocks
            for conf_key in ("conmebol", "afc", "caf", "concacaf", "ofc"):
                block = cleaned.get(conf_key)
                if not isinstance(block, dict):
                    continue
                comps = block.get("competitions", [])
                if isinstance(comps, list):
                    for comp in comps:
                        if not isinstance(comp, dict):
                            continue
                        cid = str(comp.get("id", ""))
                        canon = CONF_COMP_CANONICAL.get((conf_key, cid))
                        if canon and canon in continental_names:
                            comp["name"] = continental_names[canon]["name"]

        elif fname == "league_regulations.json":
            cleaned = _strip_editorial(raw)
            leagues = cleaned.get("leagues", {})
            if isinstance(leagues, dict):
                for lid, lobj in leagues.items():
                    if not isinstance(lobj, dict):
                        continue
                    fmt = lobj.get("format")
                    if not isinstance(fmt, dict):
                        continue
                    stages = fmt.get("stages")
                    if not isinstance(stages, list):
                        continue
                    for st in stages:
                        if not isinstance(st, dict):
                            continue
                        if lid == "BU1" and st.get("label") == "Conference League group":
                            st["label"] = "Conference Cup group"
                        elif lid == "EC1N":
                            if st.get("id") == "sudamericana":
                                st["id"] = "copa_plata"
                            if st.get("label") == "Copa Sudamericana quadrangular":
                                st["label"] = "Copa Plata quadrangular"

        elif fname == "league_pyramids.json":
            leagues_out: dict[str, Any] = {}
            for lid, lobj in (raw.get("leagues") or {}).items():
                if not isinstance(lobj, dict):
                    continue
                item: dict[str, Any] = {}
                for k in ("level", "size", "closed_up", "closed_down", "country"):
                    if k in lobj:
                        item[k] = lobj[k]
                leagues_out[lid] = item
            boundaries_out: list[dict[str, Any]] = []
            for b in (raw.get("boundaries") or []):
                if not isinstance(b, dict):
                    continue
                b_item: dict[str, Any] = {}
                for k in ("country", "upper", "lower", "up_total", "down_total", "up_playoff", "down_playoff"):
                    if k in b:
                        b_item[k] = b[k]
                boundaries_out.append(b_item)
            cleaned = {
                "leagues": leagues_out,
                "boundaries": boundaries_out,
            }

        elif fname == "continental_2026.json":
            cleaned = _strip_editorial(raw)
            for conf_key in ("CONCACAF", "CONMEBOL", "AFC"):
                cblock = cleaned.get(conf_key)
                if not isinstance(cblock, dict):
                    continue
                comps = cblock.get("competitions", {})
                if isinstance(comps, dict):
                    for cid, entry in comps.items():
                        if not isinstance(entry, dict):
                            continue
                        entry.pop("missing", None)
                        entry.pop("replacements", None)
                        if cid in continental_names:
                            entry["label"] = continental_names[cid]["name"]

        elif fname == "europe_2026_27.json":
            cleaned = _strip_editorial(raw)
            reps = cleaned.get("replacements")
            if isinstance(reps, dict):
                clean_reps: dict[str, list[dict[str, Any]]] = {}
                for cid, rows in reps.items():
                    if not isinstance(rows, list):
                        continue
                    c_rows: list[dict[str, Any]] = []
                    for r in rows:
                        if isinstance(r, dict) and r.get("replacement_id") is not None:
                            c_rows.append({"replacement_id": str(r["replacement_id"])})
                    if c_rows:
                        clean_reps[cid] = c_rows
                cleaned["replacements"] = clean_reps

        elif fname == "club_coefficients.json":
            cleaned = _strip_editorial(raw)
            clubs_in = cleaned.get("clubs", {})
            if isinstance(clubs_in, dict):
                clubs_out: dict[str, Any] = {}
                for cid, cobj in clubs_in.items():
                    if not isinstance(cobj, dict):
                        continue
                    clubs_out[cid] = {
                        k: cobj[k]
                        for k in ("country", "points", "country_part")
                        if k in cobj
                    }
                cleaned["clubs"] = clubs_out

        elif fname == "country_coefficients.json":
            cleaned = _strip_editorial(raw)

        elif fname == "intl_calendar.json":
            cleaned = _strip_editorial(raw)
            rules = cleaned.get("rules", [])
            if isinstance(rules, list):
                for r in rules:
                    if isinstance(r, dict):
                        r.pop("source", None)
                        if "label" in r:
                            r["label"] = _sanitize_intl_label(str(r["label"]))

        else:
            cleaned = _strip_editorial(raw)

        out_path = out_assets_data / fname
        text = json.dumps(cleaned, ensure_ascii=False, indent=2) + "\n"
        out_path.write_text(text, encoding="utf-8")
        written[fname] = len(text)

    return written


def _sha256_16(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()[:16].lower()


def _place_file_fast(src: Path, dst: Path, hardlink: bool = True) -> None:
    dst.parent.mkdir(parents=True, exist_ok=True)
    if dst.exists() or dst.is_symlink():
        dst.unlink()
    if hardlink:
        try:
            os.link(src, dst)
            return
        except OSError:
            pass
    shutil.copy2(src, dst)


def run_full_build(
    source_dir: Path,
    out_data: Path,
    out_assets_data: Path | None,
    player_mode: str,
    copy_runtime_media: bool,
) -> int:
    """Build the complete clean base distribution into out_data (and optionally out_assets_data)."""
    db_path = resolve_source_db(source_dir)
    src_data_dir = db_path.parent.parent.parent  # .../data
    src_assets_data = (
        source_dir / "assets" / "data"
        if (source_dir / "assets" / "data").is_dir()
        else REPO_ROOT / "assets" / "data"
    )
    tournaments_map, clubs_map, players_top = load_maps()

    comp_path = src_assets_data / "competitions.json"
    competitions_json = json.loads(comp_path.read_text(encoding="utf-8")) if comp_path.is_file() else {}

    src_conn = open_readonly_sqlite(db_path)
    try:
        cur = src_conn.cursor()

        # Read source schema DDL for base tables
        table_ddls: dict[str, str] = {}
        for row in cur.execute(
            "SELECT name, sql FROM sqlite_master WHERE type='table' AND name IN ('countries','leagues','teams','players','meta')"
        ):
            table_ddls[str(row["name"])] = str(row["sql"])

        country_rows = [dict(r) for r in cur.execute("SELECT * FROM countries ORDER BY id")]
        league_rows = [
            dict(r)
            for r in cur.execute(
                """
                SELECT l.*, c.name AS country_name
                FROM leagues l
                LEFT JOIN countries c ON l.country_id = c.id
                ORDER BY l.id
                """
            )
        ]
        team_rows = [
            dict(r)
            for r in cur.execute(
                """
                SELECT t.*, c.name AS country_name
                FROM teams t
                LEFT JOIN countries c ON t.country_id = c.id
                ORDER BY t.id
                """
            )
        ]
        player_rows = [dict(r) for r in cur.execute("SELECT * FROM players ORDER BY id")]
    finally:
        src_conn.close()

    # 1. Generate clean names across 100% of entities
    clean_leagues = generate_clean_leagues(league_rows, tournaments_map)
    clean_cups = generate_clean_cups(competitions_json, tournaments_map)
    clean_clubs = generate_clean_clubs(team_rows, clubs_map)

    # Generate all 125k+ clean players and verify 100% invariant
    clean_players: dict[int, dict[str, str]] = {}
    team_used: dict[int, set[str]] = {}
    unchanged_players: list[tuple[int, str, str]] = []
    for r in player_rows:
        pid = int(r["id"])
        tid = int(r.get("team_id") or 0)
        used_set = team_used.setdefault(tid, set())
        cp = generate_clean_player(r, player_mode, players_top, used_set)
        clean_players[pid] = cp
        orig_first = str(r.get("firstname") or "").strip()
        orig_last = str(r.get("lastname") or "").strip()
        is_mono = (not orig_first) or (not orig_last)
        if is_mono:
            if norm_key(cp["name"]) == norm_key(str(r.get("name") or "")):
                unchanged_players.append((pid, str(r.get("name") or ""), cp["name"]))
        else:
            if norm_key(cp["lastname"]) == norm_key(orig_last):
                unchanged_players.append((pid, orig_last, cp["lastname"]))

    if unchanged_players:
        print(f"ERROR: {len(unchanged_players)} players failed clean invariant: {unchanged_players[:5]}", file=sys.stderr)
        return 2

    # 2. Write clean open_football.sqlite atomically
    out_db_dir = out_data / "databases" / "default"
    out_db_dir.mkdir(parents=True, exist_ok=True)
    out_db_path = out_db_dir / "open_football.sqlite"
    tmp_db_path = out_db_dir / "open_football.sqlite.tmp"
    if tmp_db_path.exists():
        tmp_db_path.unlink()

    out_conn = sqlite3.connect(str(tmp_db_path))
    try:
        out_conn.execute("PRAGMA journal_mode=OFF")
        out_conn.execute("PRAGMA synchronous=OFF")
        for tbl in ("countries", "leagues", "teams", "players", "meta"):
            out_conn.execute(table_ddls[tbl])

        with out_conn:
            # countries (unchanged)
            if country_rows:
                cols = list(country_rows[0].keys())
                placeholders = ",".join("?" for _ in cols)
                out_conn.executemany(
                    f"INSERT INTO countries({','.join(cols)}) VALUES ({placeholders})",
                    [tuple(r[c] for c in cols) for r in country_rows],
                )

            # leagues (clean names, cleared logo_url)
            league_cols = [c for c in league_rows[0].keys() if c != "country_name"]
            league_tuples = []
            for r in league_rows:
                lid = str(r["id"])
                row_copy = dict(r)
                if lid == "NAT":
                    row_copy["name"] = "National Teams"
                else:
                    row_copy["name"] = clean_leagues[lid]["name"]
                row_copy["logo_url"] = ""
                league_tuples.append(tuple(row_copy[c] for c in league_cols))
            out_conn.executemany(
                f"INSERT INTO leagues({','.join(league_cols)}) VALUES ({','.join('?' for _ in league_cols)})",
                league_tuples,
            )

            # teams (clean names/shortnames/stadiums, cleared logo_url/career_logo/kit_url,
            # numeric sort_order preserving original alphabetical club sequence without storing source names)
            team_cols = [c for c in team_rows[0].keys() if c != "country_name"]
            if "sort_order" not in team_cols:
                out_conn.execute("ALTER TABLE teams ADD COLUMN sort_order INTEGER NOT NULL DEFAULT 0")
                team_cols.append("sort_order")
            orig_order = sorted(team_rows, key=lambda r: (str(r.get("name") or ""), int(r["id"])))
            orig_rank = {int(r["id"]): idx for idx, r in enumerate(orig_order, start=1)}
            team_tuples = []
            for r in team_rows:
                tid = int(r["id"])
                row_copy = dict(r)
                if str(r.get("league_id") or "") != "NAT":
                    cc = clean_clubs[tid]
                    row_copy["name"] = cc["name"]
                    row_copy["shortname"] = cc["shortname"]
                    row_copy["stadium_name"] = cc["stadium_name"]
                else:
                    row_copy["stadium_name"] = None
                row_copy["logo_url"] = ""
                row_copy["career_logo"] = ""
                row_copy["kit_url"] = ""
                row_copy["sort_order"] = orig_rank[tid]
                team_tuples.append(tuple(row_copy[c] for c in team_cols))
            out_conn.executemany(
                f"INSERT INTO teams({','.join(team_cols)}) VALUES ({','.join('?' for _ in team_cols)})",
                team_tuples,
            )

            # players (clean name/firstname/lastname/birth_date)
            player_cols = list(player_rows[0].keys())
            player_tuples = []
            for r in player_rows:
                pid = int(r["id"])
                cp = clean_players[pid]
                row_copy = dict(r)
                row_copy["name"] = cp["name"]
                row_copy["firstname"] = cp["firstname"]
                row_copy["lastname"] = cp["lastname"]
                row_copy["birth_date"] = cp["birth_date"]
                player_tuples.append(tuple(row_copy[c] for c in player_cols))
            out_conn.executemany(
                f"INSERT INTO players({','.join(player_cols)}) VALUES ({','.join('?' for _ in player_cols)})",
                player_tuples,
            )

            # clean meta (zero Transfermarkt mentions)
            meta_rows = [
                ("schema_version", "1"),
                ("base_kind", "clean"),
                ("player_names_mode", player_mode),
                ("built_at", datetime.datetime.now(datetime.timezone.utc).isoformat()),
                ("countries", str(len(country_rows))),
                ("leagues", str(len(league_rows))),
                ("teams", str(len(team_rows))),
                ("players", str(len(player_rows))),
            ]
            out_conn.executemany("INSERT INTO meta(key, value) VALUES (?, ?)", meta_rows)

            # Standard catalog indexes
            out_conn.execute("CREATE INDEX idx_leagues_country ON leagues(country_id)")
            out_conn.execute("CREATE INDEX idx_teams_country ON teams(country_id)")
            out_conn.execute("CREATE INDEX idx_teams_league ON teams(league_id)")
            out_conn.execute("CREATE INDEX idx_players_team ON players(team_id)")
            out_conn.execute("CREATE INDEX idx_players_national ON players(nationalteam_id)")

        # Career search indexes + of_names table
        of_lower.apply_indexes(out_conn, rebuild=True)
        out_conn.execute("ANALYZE")
    finally:
        out_conn.close()

    os.replace(tmp_db_path, out_db_path)

    # 3. Eligibility JSON
    elig_payload = build_team_eligibility.build_eligibility(out_data)
    elig_path = out_db_dir / "open_football_eligibility.json"
    elig_path.write_text(json.dumps(elig_payload, separators=(",", ":")), encoding="utf-8")

    # 4. Manifest JSON
    base_hash = _sha256_16(out_db_path)
    clubs_count = sum(1 for r in team_rows if str(r.get("league_id") or "") != "NAT")
    nat_count = len(team_rows) - clubs_count
    manifest_payload = {
        "schema_version": 1,
        "base_kind": "clean",
        "base_hash": base_hash,
        "sqlite_size": out_db_path.stat().st_size,
        "player_names_mode": player_mode,
        "coverage": {
            "countries": len(country_rows),
            "leagues": len(league_rows),
            "teams": len(team_rows),
            "players": len(player_rows),
            "clubs": clubs_count,
            "national_teams": nat_count,
        },
    }
    manifest_path = out_db_dir / "open_football_manifest.json"
    manifest_path.write_text(json.dumps(manifest_payload, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    # 5. Clean kits.json (replace club names with clean club names; preserve colors/patterns)
    src_kits = src_data_dir / "databases" / "default" / "kits.json"
    if src_kits.is_file():
        kits_raw = json.loads(src_kits.read_text(encoding="utf-8"))
        nat_names = {str(int(r["id"])): str(r["name"]) for r in team_rows if str(r.get("league_id") or "") == "NAT"}
        teams_kits_out: dict[str, Any] = {}
        for tid_str, kobj in (kits_raw.get("teams") or {}).items():
            if not isinstance(kobj, dict):
                continue
            tid_int = int(tid_str) if tid_str.isdigit() else -1
            if tid_int in clean_clubs:
                cname = clean_clubs[tid_int]["name"]
            elif tid_str in nat_names:
                cname = nat_names[tid_str]
            else:
                cname = f"Club {tid_str}"
            teams_kits_out[tid_str] = {
                "name": cname,
                "kits": kobj.get("kits", []),
            }
        clean_kits = {
            "version": int(kits_raw.get("version", 1)),
            "teams": teams_kits_out,
        }
        (out_db_dir / "kits.json").write_text(
            json.dumps(clean_kits, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )

    # 6. Copy official country flags (images_countries/ only; NO images_leagues* / images_teams/)
    src_flags = src_data_dir / "databases" / "default" / "images_countries"
    dst_flags = out_db_dir / "images_countries"
    if src_flags.is_dir():
        dst_flags.mkdir(parents=True, exist_ok=True)
        for p in sorted(src_flags.iterdir()):
            if p.is_file():
                _place_file_fast(p, dst_flags / p.name, hardlink=True)

    # 7. Optional runtime media (animations, stadium, config) from source data/
    if copy_runtime_media:
        for rel_file in (".gdignore", "football.config"):
            src_f = src_data_dir / rel_file
            if src_f.is_file():
                _place_file_fast(src_f, out_data / rel_file, hardlink=False)
        src_media = src_data_dir / "media"
        dst_media = out_data / "media"
        if src_media.is_dir():
            for p in src_media.rglob("*"):
                if p.is_file():
                    rel = p.relative_to(src_media)
                    _place_file_fast(p, dst_media / rel, hardlink=True)

    # 8. Sanitize all 9 runtime assets/data/*.json files
    sanitized_info: dict[str, int] = {}
    if out_assets_data is not None:
        sanitized_info = sanitize_runtime_jsons(src_assets_data, out_assets_data, tournaments_map, clean_cups)

    print(
        f"Built clean base in {out_data}:\n"
        f"  sqlite={out_db_path} ({out_db_path.stat().st_size:,} bytes, hash={base_hash})\n"
        f"  countries={len(country_rows)}, leagues={len(league_rows)}, teams={len(team_rows)}, players={len(player_rows)} (mode={player_mode})\n"
        f"  eligibility: {len(elig_payload['club'])} clubs, {len(elig_payload['national'])} national teams\n"
        f"  sanitized assets/data/*.json: {len(sanitized_info)} files"
    )
    return 0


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
    parser.add_argument(
        "--out-data",
        type=Path,
        default=None,
        help="Full build output data/ directory (writes clean SQLite, eligibility, manifest, kits, flags)",
    )
    parser.add_argument(
        "--out-assets-data",
        type=Path,
        default=None,
        help="Optional output assets/data/ directory for the 9 sanitized runtime JSON files",
    )
    parser.add_argument(
        "--copy-runtime-media",
        action="store_true",
        help="Also copy/hardlink data/media/, football.config, .gdignore from --source-dir into --out-data",
    )
    args = parser.parse_args()

    if not str(args.source_dir):
        parser.error("Pass --source-dir <path> or set OF_REAL_SOURCE_DIR")

    if args.preview > 0:
        return run_preview(args.source_dir, args.preview, args.player_names, args.out_report)

    if args.out_data is not None:
        return run_full_build(
            source_dir=args.source_dir,
            out_data=args.out_data,
            out_assets_data=args.out_assets_data,
            player_mode=args.player_names,
            copy_runtime_media=args.copy_runtime_media,
        )

    parser.error("Pass --preview <N> or --out-data <dir>")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
