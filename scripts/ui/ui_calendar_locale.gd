class_name UiCalendarLocale
extends RefCounted
# Regional first-day-of-week helper (CLDR territory rules). Reads the full
# locale with territory code (TranslationServer -> OS), never UiText.locale().
# Godot Time.Weekday: 0 = SUN, 1 = MON, 6 = SAT.

const WEEKDAY_NAMES := ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]

const SUN_TERRITORIES := [
	"US", "CA", "MX", "BR", "JP", "KR", "TW", "HK", "IL", "PH",
	"ZA", "TH", "CO", "PE", "VE", "GT", "HN", "NI", "PA", "PY",
	"SV", "DO", "PR", "JM", "TT", "SG", "ID", "BD", "NP", "MM",
	"LA", "KH", "ET", "KE", "ZW", "BW", "WS", "AS", "GU", "VI",
]

const SAT_TERRITORIES := [
	"AF", "DZ", "BH", "DJ", "EG", "IQ", "IR", "JO", "KW", "LY",
	"OM", "QA", "SA", "SD", "SY", "YE",
]


static func first_weekday(locale := "") -> int:
	var tag := locale.strip_edges()
	if tag.is_empty():
		var ts_locale := TranslationServer.get_locale()
		if ts_locale.contains("_") or ts_locale.contains("-"):
			tag = ts_locale
		else:
			tag = OS.get_locale()
	var territory := _extract_territory(tag)
	if territory in SUN_TERRITORIES:
		return Time.WEEKDAY_SUNDAY # 0
	if territory in SAT_TERRITORIES:
		return Time.WEEKDAY_SATURDAY # 6
	return Time.WEEKDAY_MONDAY # 1


static func weekday_order(locale := "") -> Array[int]:
	var start := first_weekday(locale)
	var out: Array[int] = []
	for offset in range(7):
		out.append((start + offset) % 7)
	return out


static func weekday_labels(locale := "") -> Array[String]:
	var out: Array[String] = []
	for day_idx in weekday_order(locale):
		out.append(UiText.upper(UiText.format_weekday(day_idx, true)))
	return out


static func _extract_territory(tag: String) -> String:
	var normalized := tag.replace("-", "_")
	var parts := normalized.split("_", false)
	for i in range(1, parts.size()):
		var token := parts[i].strip_edges().to_upper()
		# Strip encoding/variant suffix if any (e.g. "US.UTF-8" or "US@euro")
		var dot := token.find(".")
		if dot >= 0:
			token = token.substr(0, dot)
		var at := token.find("@")
		if at >= 0:
			token = token.substr(0, at)
		if token.length() == 2 and _is_alpha(token):
			return token
	return ""


static func _is_alpha(s: String) -> bool:
	for i in range(s.length()):
		var c := s.unicode_at(i)
		if c < 65 or c > 90:
			return false
	return true
