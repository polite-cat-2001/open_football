#!/usr/bin/env python3
"""Validate localization catalogues in assets/data/locales/*.json.

Checks implemented (spec §9.2):
  1. Valid UTF-8 JSON without BOM + mojibake detection.
  2. Scalar keys and CLDR plural groups match en.json with exact suffix sets.
  3. Named {param} placeholders match en.json (no printf %s/%d/%f).
  4. All countries in data/databases/default/open_football.sqlite exist as
     country.<slug> in en.json (and therefore every checked locale).
  5. Narrow-slot grapheme budgets (pos.* <= 4 + 15 unique codes,
     stats.short.* / table.col.* <= 6, menu.tab.* / plan.tab.* <= 22).
  6. 100% TTF cmap coverage for all 15 non-CJK locales across both Barlow and
     Inter fallback chains (zero tofu).
  7. Brand leak check (forbids trademarked league/publisher names).
  8. Optional --audit-hardcoded scan over scripts/{ui,match,career}/.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import sqlite3
import struct
import sys
import unicodedata
from typing import Dict, Iterable, List, Set, Tuple

ROOT = pathlib.Path(__file__).resolve().parent.parent
LOCALES_DIR = ROOT / "assets" / "data" / "locales"
FONTS_DIR = ROOT / "assets" / "ui" / "fonts"
DB_PATH = ROOT / "data" / "databases" / "default" / "open_football.sqlite"

LOCALE_RULES: Dict[str, str] = {
    "en": "en_like",
    "es": "en_like",
    "pt-BR": "fr_like",
    "fr": "fr_like",
    "de": "en_like",
    "it": "en_like",
    "ru": "ru",
    "tr": "en_like",
    "pl": "pl",
    "nl": "en_like",
    "id": "other_only",
    "vi": "other_only",
    "zh-CN": "other_only",
    "ja": "other_only",
    "ko": "other_only",
    "ar": "ar",
    "hi": "fr_like",
    "bn": "fr_like",
}

ALL_LOCALES: List[str] = list(LOCALE_RULES.keys())
CJK_LOCALES: Set[str] = {"zh-CN", "ja", "ko"}

PLURAL_SUFFIXES: Dict[str, Tuple[str, ...]] = {
    "en_like": ("one", "other"),
    "fr_like": ("one", "other"),
    "ru": ("one", "few", "many", "other"),
    "pl": ("one", "few", "many", "other"),
    "ar": ("zero", "one", "two", "few", "many", "other"),
    "other_only": ("other",),
}

ALL_PLURAL_SUFFIXES: Set[str] = {"zero", "one", "two", "few", "many", "other"}

POSITION_CODES: Tuple[str, ...] = (
    "GK", "CB", "LB", "RB", "LWB", "RWB",
    "DM", "CM", "LM", "RM", "AM",
    "LW", "RW", "CF", "ST",
)

ASCII_FOLD: Dict[str, str] = {
    "á": "a", "à": "a", "â": "a", "ã": "a", "ä": "a", "å": "a",
    "Á": "a", "À": "a", "Â": "a", "Ã": "a", "Ä": "a", "Å": "a",
    "é": "e", "è": "e", "ê": "e", "ë": "e",
    "É": "e", "È": "e", "Ê": "e", "Ë": "e",
    "í": "i", "ì": "i", "î": "i", "ï": "i", "ı": "i", "İ": "i",
    "Í": "i", "Ì": "i", "Î": "i", "Ï": "i",
    "ó": "o", "ò": "o", "ô": "o", "õ": "o", "ö": "o", "ø": "o",
    "Ó": "o", "Ò": "o", "Ô": "o", "Õ": "o", "Ö": "o", "Ø": "o",
    "ú": "u", "ù": "u", "û": "u", "ü": "u",
    "Ú": "u", "Ù": "u", "Û": "u", "Ü": "u",
    "ý": "y", "ÿ": "y", "Ý": "y",
    "ñ": "n", "Ñ": "n",
    "ç": "c", "ć": "c", "č": "c", "Ç": "c", "Ć": "c", "Č": "c",
    "ğ": "g", "Ğ": "g",
    "ş": "s", "š": "s", "Ş": "s", "Š": "s",
    "ž": "z", "Ž": "z",
    "ł": "l", "Ł": "l",
    "đ": "d", "Đ": "d",
    "ß": "ss",
    "æ": "ae", "Æ": "ae",
    "œ": "oe", "Œ": "oe",
}

PARAM_RE = re.compile(r"\{([a-zA-Z0-9_]+)\}")
PRINTF_RE = re.compile(r"(?<!%)%(?:[0-9.]*[sdf])")
MOJIBAKE_RE = re.compile(
    r"(?:\ufffd|Ã[\x80-\xbf]|â€[™“”–—]|Ð[\x80-\xbf]Ñ|Ñ[\x80-\xbf]Ð)"
)

FORBIDDEN_BRANDS = [
    re.compile(r"\bFIFA\b", re.IGNORECASE),
    re.compile(r"\bUEFA\b", re.IGNORECASE),
    re.compile(r"\bPremier League\b", re.IGNORECASE),
    re.compile(r"\bLa\s*Liga\b", re.IGNORECASE),
    re.compile(r"\bBundesliga\b", re.IGNORECASE),
    re.compile(r"\bSerie A\b", re.IGNORECASE),
    re.compile(r"\bLigue 1\b", re.IGNORECASE),
    re.compile(r"\bChampions League\b", re.IGNORECASE),
    re.compile(r"\bEuropa League\b", re.IGNORECASE),
    re.compile(r"\bEA Sports\b", re.IGNORECASE),
    re.compile(r"\bKonami\b", re.IGNORECASE),
    re.compile(r"\beFootball\b", re.IGNORECASE),
]

IGNORED_CMAP_CODEPOINTS: Set[int] = (
    {0x09, 0x0A, 0x0D, 0x20, 0x00A0, 0xFEFF}
    | set(range(0x200B, 0x2010))
    | set(range(0x2066, 0x206A))
)


def country_slug(english_name: str) -> str:
    folded = "".join(ASCII_FOLD.get(ch, ch) for ch in english_name).lower()
    slug = re.sub(r"[^a-z0-9]+", "_", folded).strip("_")
    return slug


def grapheme_len(text: str) -> int:
    # Approximate grapheme cluster count: count non-combining, non-format chars.
    count = 0
    for ch in text:
        cat = unicodedata.category(ch)
        if cat in ("Mn", "Me", "Cf"):
            continue
        count += 1
    return count


def read_ttf_cmap(path: pathlib.Path) -> Set[int]:
    data = path.read_bytes()
    num_tables = struct.unpack_from(">H", data, 4)[0]
    cmap_off = None
    for i in range(num_tables):
        off = 12 + i * 16
        tag = data[off : off + 4]
        if tag == b"cmap":
            cmap_off = struct.unpack_from(">I", data, off + 8)[0]
            break
    if cmap_off is None:
        raise ValueError(f"No cmap table in {path}")

    num_subtables = struct.unpack_from(">H", data, cmap_off + 2)[0]
    subtables: List[Tuple[int, int, int]] = []
    for i in range(num_subtables):
        off = cmap_off + 4 + i * 8
        pid, eid, rel = struct.unpack_from(">HHI", data, off)
        subtables.append((pid, eid, cmap_off + rel))

    codepoints: Set[int] = set()
    for pid, eid, st_off in subtables:
        if pid not in (0, 3):
            continue
        fmt = struct.unpack_from(">H", data, st_off)[0]
        if fmt == 4:
            seg_count = struct.unpack_from(">H", data, st_off + 6)[0] // 2
            end_off = st_off + 14
            start_off = end_off + seg_count * 2 + 2
            delta_off = start_off + seg_count * 2
            range_off = delta_off + seg_count * 2
            for s in range(seg_count):
                end_c = struct.unpack_from(">H", data, end_off + s * 2)[0]
                start_c = struct.unpack_from(">H", data, start_off + s * 2)[0]
                delta = struct.unpack_from(">h", data, delta_off + s * 2)[0]
                ro = struct.unpack_from(">H", data, range_off + s * 2)[0]
                if start_c == 0xFFFF and end_c == 0xFFFF:
                    continue
                for cp in range(start_c, end_c + 1):
                    if ro == 0:
                        gid = (cp + delta) & 0xFFFF
                    else:
                        glyph_ptr = range_off + s * 2 + ro + (cp - start_c) * 2
                        if glyph_ptr + 2 > len(data):
                            continue
                        gid = struct.unpack_from(">H", data, glyph_ptr)[0]
                        if gid != 0:
                            gid = (gid + delta) & 0xFFFF
                    if gid != 0:
                        codepoints.add(cp)
        elif fmt == 12:
            num_groups = struct.unpack_from(">I", data, st_off + 12)[0]
            grp_off = st_off + 16
            for g in range(num_groups):
                start_c, end_c, start_gid = struct.unpack_from(
                    ">III", data, grp_off + g * 12
                )
                for cp in range(start_c, end_c + 1):
                    if start_gid + (cp - start_c) != 0:
                        codepoints.add(cp)
    return codepoints


def load_font_chains() -> Tuple[Set[int], Set[int]]:
    arabic = read_ttf_cmap(FONTS_DIR / "NotoSansArabicUI-Variable.ttf")
    devanagari = read_ttf_cmap(FONTS_DIR / "NotoSansDevanagari-Variable.ttf")
    bengali = read_ttf_cmap(FONTS_DIR / "NotoSansBengali-Variable.ttf")
    shared = arabic | devanagari | bengali

    barlow = (
        read_ttf_cmap(FONTS_DIR / "SofiaSansCondensed-Variable.ttf")
        | read_ttf_cmap(FONTS_DIR / "BarlowCondensed-Bold.ttf")
        | shared
    )
    inter = read_ttf_cmap(FONTS_DIR / "Inter-Variable.ttf") | shared
    return barlow, inter


def load_locale_file(lang_id: str, errors: List[str]) -> Dict[str, str]:
    path = LOCALES_DIR / f"{lang_id}.json"
    if not path.exists():
        errors.append(f"[{lang_id}] missing file {path.relative_to(ROOT)}")
        return {}
    raw_bytes = path.read_bytes()
    if raw_bytes.startswith(b"\xef\xbb\xbf"):
        errors.append(f"[{lang_id}] file has UTF-8 BOM")
    try:
        raw_text = raw_bytes.decode("utf-8")
    except UnicodeDecodeError as exc:
        errors.append(f"[{lang_id}] invalid UTF-8: {exc}")
        return {}
    try:
        data = json.loads(raw_text)
    except json.JSONDecodeError as exc:
        errors.append(f"[{lang_id}] invalid JSON: {exc}")
        return {}
    if not isinstance(data, dict):
        errors.append(f"[{lang_id}] root JSON must be an object")
        return {}

    out: Dict[str, str] = {}
    for k, v in data.items():
        if k == "_comment":
            continue
        if not isinstance(v, str):
            errors.append(f"[{lang_id}] key '{k}' value must be string, got {type(v).__name__}")
            continue
        if v == "":
            errors.append(f"[{lang_id}] key '{k}' has empty string value")
        if MOJIBAKE_RE.search(v):
            errors.append(f"[{lang_id}] key '{k}' contains suspected mojibake: {v!r}")
        if PRINTF_RE.search(v):
            errors.append(f"[{lang_id}] key '{k}' contains forbidden printf placeholder: {v!r}")
        for pat in FORBIDDEN_BRANDS:
            if pat.search(v):
                errors.append(f"[{lang_id}] key '{k}' contains forbidden brand term ({pat.pattern}): {v!r}")
        out[k] = v
    return out


def split_en_keys(en_data: Dict[str, str]) -> Tuple[Set[str], Dict[str, Set[str]]]:
    plural_bases: Set[str] = set()
    for key in en_data:
        if key.endswith(".one"):
            base = key[:-4]
            if f"{base}.other" in en_data:
                plural_bases.add(base)

    scalar_keys: Set[str] = set()
    plural_params: Dict[str, Set[str]] = {b: set() for b in plural_bases}
    for key, val in en_data.items():
        dot = key.rfind(".")
        if dot > 0:
            base, suffix = key[:dot], key[dot + 1 :]
            if base in plural_bases and suffix in ALL_PLURAL_SUFFIXES:
                plural_params[base].update(PARAM_RE.findall(val))
                continue
        scalar_keys.add(key)
    return scalar_keys, plural_params


def check_db_countries(en_data: Dict[str, str], errors: List[str]) -> None:
    if not DB_PATH.exists():
        return
    con = sqlite3.connect(DB_PATH)
    try:
        rows = con.execute("SELECT name FROM countries ORDER BY name").fetchall()
    finally:
        con.close()
    for (name,) in rows:
        slug = country_slug(str(name))
        key = f"country.{slug}"
        if key not in en_data:
            errors.append(f"[en] missing DB country key '{key}' for country '{name}'")
    if "country.national_teams" not in en_data:
        errors.append("[en] missing required key 'country.national_teams'")


def check_budgets(lang_id: str, data: Dict[str, str], errors: List[str]) -> None:
    pos_values: Dict[str, str] = {}
    for key, val in data.items():
        if key.startswith("pos."):
            code = key[4:]
            glen = grapheme_len(val)
            if glen > 4:
                errors.append(f"[{lang_id}] '{key}'='{val}' exceeds 4 graphemes ({glen})")
            if code in POSITION_CODES:
                pos_values[code] = val
        elif key.startswith("stats.short.") or key.startswith("table.col."):
            glen = grapheme_len(val)
            if glen > 6:
                errors.append(f"[{lang_id}] '{key}'='{val}' exceeds 6 graphemes ({glen})")
        elif key.startswith("menu.tab.") or key.startswith("plan.tab."):
            glen = grapheme_len(val)
            if glen > 22:
                errors.append(f"[{lang_id}] '{key}'='{val}' exceeds 22 graphemes ({glen})")

    if len(pos_values) == len(POSITION_CODES):
        seen: Dict[str, str] = {}
        for code, val in pos_values.items():
            norm = val.casefold()
            if norm in seen:
                errors.append(
                    f"[{lang_id}] duplicate position code '{val}' for pos.{seen[norm]} and pos.{code}"
                )
            else:
                seen[norm] = code


def check_cmap(
    lang_id: str,
    data: Dict[str, str],
    barlow_cmap: Set[int],
    inter_cmap: Set[int],
    errors: List[str],
) -> None:
    if lang_id in CJK_LOCALES:
        return
    missing_barlow: Dict[int, str] = {}
    missing_inter: Dict[int, str] = {}
    for key, val in data.items():
        for ch in val:
            cp = ord(ch)
            if cp in IGNORED_CMAP_CODEPOINTS:
                continue
            if cp not in barlow_cmap and cp not in missing_barlow:
                missing_barlow[cp] = key
            if cp not in inter_cmap and cp not in missing_inter:
                missing_inter[cp] = key
    for cp, key in sorted(missing_barlow.items()):
        errors.append(
            f"[{lang_id}] Barlow chain missing U+{cp:04X} ({chr(cp)!r}) used in '{key}'"
        )
    for cp, key in sorted(missing_inter.items()):
        errors.append(
            f"[{lang_id}] Inter chain missing U+{cp:04X} ({chr(cp)!r}) used in '{key}'"
        )


def check_locale_against_en(
    lang_id: str,
    data: Dict[str, str],
    en_data: Dict[str, str],
    en_scalars: Set[str],
    en_plurals: Dict[str, Set[str]],
    errors: List[str],
) -> None:
    rule = LOCALE_RULES[lang_id]
    req_suffixes = set(PLURAL_SUFFIXES[rule])

    # Partition locale keys into scalar vs plural forms for known bases.
    loc_scalars: Set[str] = set()
    loc_plurals: Dict[str, Set[str]] = {}
    for key in data:
        dot = key.rfind(".")
        if dot > 0:
            base, suffix = key[:dot], key[dot + 1 :]
            if base in en_plurals and suffix in ALL_PLURAL_SUFFIXES:
                loc_plurals.setdefault(base, set()).add(suffix)
                continue
        loc_scalars.add(key)

    missing_scalars = sorted(en_scalars - loc_scalars)
    extra_scalars = sorted(loc_scalars - en_scalars)
    for k in missing_scalars:
        errors.append(f"[{lang_id}] missing scalar key '{k}'")
    for k in extra_scalars:
        errors.append(f"[{lang_id}] extra scalar key '{k}'")

    for k in sorted(en_scalars & loc_scalars):
        en_p = set(PARAM_RE.findall(en_data[k]))
        loc_p = set(PARAM_RE.findall(data[k]))
        if en_p != loc_p:
            errors.append(
                f"[{lang_id}] placeholder mismatch in '{k}': expected {sorted(en_p)}, got {sorted(loc_p)}"
            )

    for base, en_p in sorted(en_plurals.items()):
        got_suffixes = loc_plurals.get(base, set())
        missing_s = sorted(req_suffixes - got_suffixes)
        extra_s = sorted(got_suffixes - req_suffixes)
        if missing_s:
            errors.append(
                f"[{lang_id}] plural base '{base}' ({rule}) missing suffixes: {missing_s}"
            )
        if extra_s:
            errors.append(
                f"[{lang_id}] plural base '{base}' ({rule}) extra suffixes: {extra_s}"
            )
        for suffix in sorted(got_suffixes & req_suffixes):
            full_key = f"{base}.{suffix}"
            loc_p = set(PARAM_RE.findall(data[full_key]))
            unknown = loc_p - en_p
            if unknown:
                errors.append(
                    f"[{lang_id}] unknown placeholder(s) {sorted(unknown)} in '{full_key}'"
                )
            missing_req = en_p - loc_p
            if suffix in ("zero", "one", "two"):
                missing_req.discard("count")
            if missing_req:
                errors.append(
                    f"[{lang_id}] missing placeholder(s) {sorted(missing_req)} in '{full_key}'"
                )


def audit_hardcoded() -> int:
    scan_dirs = [ROOT / "scripts" / "ui", ROOT / "scripts" / "match", ROOT / "scripts" / "career"]
    ui_patterns = [
        re.compile(r'\.text\s*=\s*"([^"]+)"'),
        re.compile(r'set_copy\(\s*"([^"]+)"'),
        re.compile(r'draw_string\([^,\n]+,[^,\n]+,\s*"([^"]+)"'),
        re.compile(r'set_status\(\s*"([^"]+)"'),
    ]
    ignore_re = re.compile(r'^[\d\s:/.\-+%€|·×•—–?()\[\]#!]+$')
    findings: List[str] = []
    for base in scan_dirs:
        if not base.exists():
            continue
        for gd in sorted(base.rglob("*.gd")):
            if gd.name in ("ui_lab.gd", "ui_harness.gd"):
                continue
            rel = gd.relative_to(ROOT).as_posix()
            for lineno, line in enumerate(gd.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
                stripped = line.strip()
                if stripped.startswith("#"):
                    continue
                if "UiText." in line or "LocaleRegistry." in line:
                    continue
                for pat in ui_patterns:
                    for m in pat.finditer(line):
                        lit = m.group(1).strip()
                        if not lit or ignore_re.match(lit) or len(lit) <= 1:
                            continue
                        findings.append(f"{rel}:{lineno}: {lit!r}")
    print(f"Hardcoded UI literal audit: {len(findings)} candidate(s)")
    for f in findings[:200]:
        print(" ", f)
    if len(findings) > 200:
        print(f"  ... and {len(findings) - 200} more")
    return 0


def main(argv: List[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Validate OpenFootball locale JSON files.")
    parser.add_argument(
        "--locales",
        default="",
        help="Comma-separated list of locale ids to validate (default: all 18).",
    )
    parser.add_argument(
        "--audit-hardcoded",
        action="store_true",
        help="Scan scripts/{ui,match,career} for hardcoded UI string literals.",
    )
    args = parser.parse_args(argv)

    if args.audit_hardcoded:
        return audit_hardcoded()

    if args.locales.strip():
        target_locales = [x.strip() for x in args.locales.split(",") if x.strip()]
        unknown = [x for x in target_locales if x not in LOCALE_RULES]
        if unknown:
            print(f"Unknown locale id(s): {unknown}", file=sys.stderr)
            return 1
    else:
        target_locales = list(ALL_LOCALES)

    errors: List[str] = []
    en_data = load_locale_file("en", errors)
    if not en_data:
        for e in errors:
            print("ERROR:", e)
        return 1

    en_scalars, en_plurals = split_en_keys(en_data)
    check_db_countries(en_data, errors)
    barlow_cmap, inter_cmap = load_font_chains()

    for lang_id in target_locales:
        data = en_data if lang_id == "en" else load_locale_file(lang_id, errors)
        if not data:
            continue
        if lang_id != "en":
            check_locale_against_en(lang_id, data, en_data, en_scalars, en_plurals, errors)
        check_budgets(lang_id, data, errors)
        check_cmap(lang_id, data, barlow_cmap, inter_cmap, errors)

    if errors:
        print(f"check_locales: FAIL ({len(errors)} error(s))")
        for e in errors[:100]:
            print("  -", e)
        if len(errors) > 100:
            print(f"  ... and {len(errors) - 100} more")
        return 1

    print(
        f"check_locales: PASS ({len(target_locales)} locale(s), "
        f"{len(en_scalars)} scalar keys, {len(en_plurals)} plural bases)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
