class_name UiText
extends RefCounted
# Flat text catalogue per locale: assets/data/locales/<lang_id>.json.
# Supports named `{param}` interpolation, CLDR integer plurals, localized
# position codes and country names, locale-safe uppercasing, Arabic BiDi
# isolation, unified money/date formatters, and structured career save records.

const PATH := "res://assets/data/locales/%s.json"
const FALLBACK := "en"

const LRI := "\u2066"
const PDI := "\u2069"

const NON_CASED_LOCALES := ["ar", "zh-CN", "ja", "ko", "hi", "bn"]

const ASCII_FOLD := {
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

static var _catalogs: Dictionary = {}
static var _warned_keys: Dictionary = {}


static func locale() -> String:
	return LocaleRegistry.match_os_locale(TranslationServer.get_locale())


static func clear_cache() -> void:
	_catalogs.clear()
	_warned_keys.clear()


static func set_catalog_for_tests(lang_id: String, entries: Dictionary) -> void:
	_catalogs[lang_id] = entries.duplicate(true)


static func t(key: String, values: Dictionary = {}) -> String:
	return t_for(locale(), key, values)


static func t_for(lang_id: String, key: String, values: Dictionary = {}) -> String:
	var target := lang_id if LocaleRegistry.has(lang_id) else locale()
	var text := _lookup(target, key)
	if text.is_empty() and target != FALLBACK:
		text = _lookup(FALLBACK, key)
	if text.is_empty():
		var warn_id := "%s:%s" % [target, key]
		if not _warned_keys.has(warn_id):
			_warned_keys[warn_id] = true
			push_warning("UiText: missing key %s (%s)" % [key, target])
		return key
	return text.format(values) if not values.is_empty() else text


static func plural_form(rule: String, count: int) -> String:
	var n := absi(count)
	match rule:
		"en_like":
			return "one" if n == 1 else "other"
		"fr_like":
			return "one" if (n == 0 or n == 1) else "other"
		"ru":
			var mod10 := n % 10
			var mod100 := n % 100
			if mod10 == 1 and mod100 != 11:
				return "one"
			if mod10 >= 2 and mod10 <= 4 and not (mod100 >= 12 and mod100 <= 14):
				return "few"
			return "many"
		"pl":
			if n == 1:
				return "one"
			var mod10 := n % 10
			var mod100 := n % 100
			if mod10 >= 2 and mod10 <= 4 and not (mod100 >= 12 and mod100 <= 14):
				return "few"
			return "many"
		"ar":
			if n == 0:
				return "zero"
			if n == 1:
				return "one"
			if n == 2:
				return "two"
			var mod100 := n % 100
			if mod100 >= 3 and mod100 <= 10:
				return "few"
			if mod100 >= 11 and mod100 <= 99:
				return "many"
			return "other"
		"other_only":
			return "other"
		_:
			return "one" if n == 1 else "other"


static func plural(key_base: String, count: int, values: Dictionary = {},
		lang_id := "") -> String:
	var target := lang_id if not lang_id.is_empty() else locale()
	if not LocaleRegistry.has(target):
		target = FALLBACK
	var rule := LocaleRegistry.plural_rule(target)
	var form := plural_form(rule, count)
	var params := values.duplicate()
	if not params.has("count"):
		params["count"] = count

	var text := _lookup(target, "%s.%s" % [key_base, form])
	if text.is_empty() and form != "other":
		text = _lookup(target, "%s.other" % key_base)
	if text.is_empty() and target != FALLBACK:
		var en_form := plural_form("en_like", count)
		text = _lookup(FALLBACK, "%s.%s" % [key_base, en_form])
		if text.is_empty() and en_form != "other":
			text = _lookup(FALLBACK, "%s.other" % key_base)
	if text.is_empty():
		var full_key := "%s.%s" % [key_base, form]
		var warn_id := "%s:%s" % [target, full_key]
		if not _warned_keys.has(warn_id):
			_warned_keys[warn_id] = true
			push_warning("UiText: missing plural key %s (%s)" % [full_key, target])
		return full_key
	return text.format(params)


static func pos(role_code: String, lang_id := "") -> String:
	var code := role_code.strip_edges().to_upper()
	if code.is_empty():
		return ""
	var target := lang_id if not lang_id.is_empty() else locale()
	if not LocaleRegistry.has(target):
		target = FALLBACK
	var key := "pos.%s" % code
	var text := _lookup(target, key)
	if text.is_empty() and target != FALLBACK:
		text = _lookup(FALLBACK, key)
	return text if not text.is_empty() else code


static func country_slug(english_name: String) -> String:
	var folded := ""
	for i in english_name.length():
		var ch := english_name.substr(i, 1)
		folded += str(ASCII_FOLD.get(ch, ch))
	folded = folded.to_lower()
	var out := ""
	var prev_us := false
	for i in folded.length():
		var code := folded.unicode_at(i)
		var is_alnum := (code >= 97 and code <= 122) or (code >= 48 and code <= 57)
		if is_alnum:
			out += folded.substr(i, 1)
			prev_us = false
		elif not prev_us and not out.is_empty():
			out += "_"
			prev_us = true
	while out.ends_with("_"):
		out = out.substr(0, out.length() - 1)
	return out


static func country(english_name: String, lang_id := "") -> String:
	if english_name.is_empty():
		return ""
	var slug := country_slug(english_name)
	if slug.is_empty():
		return english_name
	var target := lang_id if not lang_id.is_empty() else locale()
	if not LocaleRegistry.has(target):
		target = FALLBACK
	var key := "country.%s" % slug
	var text := _lookup(target, key)
	if text.is_empty() and target != FALLBACK:
		text = _lookup(FALLBACK, key)
	return text if not text.is_empty() else english_name


static func upper(text: String, lang_id := "") -> String:
	var target := lang_id if not lang_id.is_empty() else locale()
	if target == "tr":
		return text.replace("i", "İ").replace("ı", "I").to_upper()
	if target == "de":
		return text.replace("ß", "SS").to_upper()
	if target in NON_CASED_LOCALES:
		return text
	return text.to_upper()


static func ltr_isolate(text: String, lang_id := "") -> String:
	var target := lang_id if not lang_id.is_empty() else locale()
	if LocaleRegistry.is_rtl_text(target):
		return LRI + text + PDI
	return text


static func format_money(amount: int, per_week := false, lang_id := "") -> String:
	var target := lang_id if not lang_id.is_empty() else locale()
	if not LocaleRegistry.has(target):
		target = FALLBACK
	var sign_prefix := "-" if amount < 0 else ""
	var abs_val := absi(amount)
	var body := ""
	if abs_val >= 1_000_000_000:
		body = "%s€%.1f%s" % [sign_prefix, float(abs_val) / 1_000_000_000.0,
			t_for(target, "num.billion")]
	elif abs_val >= 1_000_000:
		var m := float(abs_val) / 1_000_000.0
		var suffix := t_for(target, "num.million")
		if absf(m - roundf(m)) >= 0.05:
			body = "%s€%.1f%s" % [sign_prefix, m, suffix]
		else:
			body = "%s€%d%s" % [sign_prefix, int(roundf(m)), suffix]
	elif abs_val >= 1_000:
		body = "%s€%d%s" % [sign_prefix, int(roundf(float(abs_val) / 1_000.0)),
			t_for(target, "num.thousand")]
	else:
		body = "%s€%d" % [sign_prefix, abs_val]
	if per_week:
		body += t_for(target, "num.per_week")
	return body


static func format_month(month_1_to_12: int, short := true, lang_id := "") -> String:
	var m := clampi(month_1_to_12, 1, 12)
	var target := lang_id if not lang_id.is_empty() else locale()
	var prefix := "date.month_short" if short else "date.month_full"
	return t_for(target, "%s.%d" % [prefix, m])


static func format_weekday(weekday_0_sun_to_6_sat: int, short := true,
		lang_id := "") -> String:
	var w := posmod(weekday_0_sun_to_6_sat, 7)
	var target := lang_id if not lang_id.is_empty() else locale()
	var prefix := "date.weekday_short" if short else "date.weekday_full"
	return t_for(target, "%s.%d" % [prefix, w])


static func format_date(year: int, month: int, day: int, include_year := true,
		lang_id := "") -> String:
	var target := lang_id if not lang_id.is_empty() else locale()
	var month_str := format_month(month, true, target)
	var key := "date.fmt_dmy" if include_year else "date.fmt_dm"
	return t_for(target, key, {"day": day, "month": month_str, "year": year})


static func format_years(years: int, lang_id := "") -> String:
	return plural("date.years", years, {}, lang_id)


static func resolve_record(record: Dictionary, field: String, lang_id := "") -> String:
	var target := lang_id if not lang_id.is_empty() else locale()
	if not LocaleRegistry.has(target):
		target = FALLBACK
	var key := str(record.get(field + "_key", ""))
	if key.is_empty():
		return str(record.get(field, ""))
	var raw_params = record.get(field + "_params", {})
	var resolved := _resolve_params(raw_params, target) if raw_params is Dictionary else {}
	return t_for(target, key, resolved)


static func _resolve_params(params: Dictionary, target: String) -> Dictionary:
	var out: Dictionary = {}
	var rtl := LocaleRegistry.is_rtl_text(target)
	for k in params:
		var v = params[k]
		if v is Dictionary:
			out[k] = _resolve_token(v as Dictionary, target)
		elif v is String:
			out[k] = ltr_isolate(v, target) if rtl else v
		else:
			out[k] = v
	return out


static func _resolve_token(token: Dictionary, target: String) -> String:
	if token.has("_k"):
		var sub_p = token.get("_p", {})
		var resolved_p := _resolve_params(sub_p, target) if sub_p is Dictionary else {}
		return t_for(target, str(token["_k"]), resolved_p)
	if token.has("_plural"):
		var sub_p = token.get("_p", {})
		var resolved_p := _resolve_params(sub_p, target) if sub_p is Dictionary else {}
		return plural(str(token["_plural"]), int(token.get("_count", 0)), resolved_p, target)
	if token.has("_money"):
		return format_money(int(token["_money"]), bool(token.get("_pw", false)), target)
	if token.has("_date"):
		var arr = token["_date"]
		if arr is Array and arr.size() >= 3:
			return format_date(int(arr[0]), int(arr[1]), int(arr[2]),
				bool(token.get("_year", true)), target)
		return ""
	if token.has("_pos"):
		return pos(str(token["_pos"]), target)
	if token.has("_country"):
		return country(str(token["_country"]), target)
	return str(token)


static func _lookup(language: String, key: String) -> String:
	if not _catalogs.has(language):
		_catalogs[language] = {}
		var path := PATH % language
		if FileAccess.file_exists(path):
			var raw = JSON.parse_string(FileAccess.get_file_as_string(path))
			if raw is Dictionary:
				_catalogs[language] = raw
	return str((_catalogs[language] as Dictionary).get(key, ""))
