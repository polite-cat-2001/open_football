class_name LocaleRegistry
extends RefCounted
# Canonical registry of the 18 supported UI languages, their unique 3:2 SVG
# flags, CLDR plural rules, BiDi text flags, and OS locale matching.

const FLAG_PATH := "res://assets/ui/flags/%s.svg"
const DEFAULT_ID := "en"

const ENTRIES := [
	{
		"id": "en",
		"full_locale": "en_GB",
		"native_name": "English",
		"flag_iso": "gb",
		"rtl_text": false,
		"plural_rule": "en_like",
	},
	{
		"id": "es",
		"full_locale": "es_ES",
		"native_name": "Español",
		"flag_iso": "es",
		"rtl_text": false,
		"plural_rule": "en_like",
	},
	{
		"id": "pt-BR",
		"full_locale": "pt_BR",
		"native_name": "Português",
		"flag_iso": "br",
		"rtl_text": false,
		"plural_rule": "fr_like",
	},
	{
		"id": "fr",
		"full_locale": "fr_FR",
		"native_name": "Français",
		"flag_iso": "fr",
		"rtl_text": false,
		"plural_rule": "fr_like",
	},
	{
		"id": "de",
		"full_locale": "de_DE",
		"native_name": "Deutsch",
		"flag_iso": "de",
		"rtl_text": false,
		"plural_rule": "en_like",
	},
	{
		"id": "it",
		"full_locale": "it_IT",
		"native_name": "Italiano",
		"flag_iso": "it",
		"rtl_text": false,
		"plural_rule": "en_like",
	},
	{
		"id": "ru",
		"full_locale": "ru_RU",
		"native_name": "Русский",
		"flag_iso": "ru",
		"rtl_text": false,
		"plural_rule": "ru",
	},
	{
		"id": "tr",
		"full_locale": "tr_TR",
		"native_name": "Türkçe",
		"flag_iso": "tr",
		"rtl_text": false,
		"plural_rule": "en_like",
	},
	{
		"id": "pl",
		"full_locale": "pl_PL",
		"native_name": "Polski",
		"flag_iso": "pl",
		"rtl_text": false,
		"plural_rule": "pl",
	},
	{
		"id": "nl",
		"full_locale": "nl_NL",
		"native_name": "Nederlands",
		"flag_iso": "nl",
		"rtl_text": false,
		"plural_rule": "en_like",
	},
	{
		"id": "id",
		"full_locale": "id_ID",
		"native_name": "Bahasa Indonesia",
		"flag_iso": "id",
		"rtl_text": false,
		"plural_rule": "other_only",
	},
	{
		"id": "vi",
		"full_locale": "vi_VN",
		"native_name": "Tiếng Việt",
		"flag_iso": "vn",
		"rtl_text": false,
		"plural_rule": "other_only",
	},
	{
		"id": "zh-CN",
		"full_locale": "zh_CN",
		"native_name": "简体中文",
		"flag_iso": "cn",
		"rtl_text": false,
		"plural_rule": "other_only",
	},
	{
		"id": "ja",
		"full_locale": "ja_JP",
		"native_name": "日本語",
		"flag_iso": "jp",
		"rtl_text": false,
		"plural_rule": "other_only",
	},
	{
		"id": "ko",
		"full_locale": "ko_KR",
		"native_name": "한국어",
		"flag_iso": "kr",
		"rtl_text": false,
		"plural_rule": "other_only",
	},
	{
		"id": "ar",
		"full_locale": "ar_SA",
		"native_name": "العربية",
		"flag_iso": "sa",
		"rtl_text": true,
		"plural_rule": "ar",
	},
	{
		"id": "hi",
		"full_locale": "hi_IN",
		"native_name": "हिन्दी",
		"flag_iso": "in",
		"rtl_text": false,
		"plural_rule": "fr_like",
	},
	{
		"id": "bn",
		"full_locale": "bn_BD",
		"native_name": "বাংলা",
		"flag_iso": "bd",
		"rtl_text": false,
		"plural_rule": "fr_like",
	},
]

static var _by_id: Dictionary = {}
static var _flag_cache: Dictionary = {}


static func _ensure_index() -> void:
	if not _by_id.is_empty():
		return
	for i in ENTRIES.size():
		var item: Dictionary = ENTRIES[i]
		_by_id[str(item["id"])] = i


static func all() -> Array:
	return ENTRIES


static func count() -> int:
	return ENTRIES.size()


static func ids() -> Array[String]:
	var result: Array[String] = []
	for item in ENTRIES:
		result.append(str(item["id"]))
	return result


static func has(lang_id: String) -> bool:
	_ensure_index()
	return _by_id.has(lang_id)


static func index_of(lang_id: String) -> int:
	_ensure_index()
	if _by_id.has(lang_id):
		return int(_by_id[lang_id])
	return 0


static func entry(lang_id: String) -> Dictionary:
	_ensure_index()
	var idx := int(_by_id.get(lang_id, 0))
	return ENTRIES[idx]


static func entry_at(index: int) -> Dictionary:
	return ENTRIES[posmod(index, ENTRIES.size())]


static func is_rtl_text(lang_id: String) -> bool:
	return bool(entry(lang_id).get("rtl_text", false))


static func plural_rule(lang_id: String) -> String:
	return str(entry(lang_id).get("plural_rule", "en_like"))


static func match_os_locale(raw_locale: String) -> String:
	var cleaned := raw_locale.strip_edges()
	if cleaned.is_empty():
		return DEFAULT_ID
	cleaned = cleaned.get_slice(".", 0)
	cleaned = cleaned.get_slice("@", 0)
	cleaned = cleaned.replace("-", "_")
	var lower := cleaned.to_lower()
	if lower.is_empty():
		return DEFAULT_ID

	# Exact language_REGION / script matches first.
	for item in ENTRIES:
		var item_id := str(item["id"])
		var full := str(item["full_locale"]).to_lower()
		if lower == item_id.to_lower().replace("-", "_") or lower == full:
			return item_id

	if lower in ["zh_cn", "zh_sg", "zh_hans", "zh_hans_cn", "zh_hans_sg"]:
		return "zh-CN"
	if lower == "pt_br":
		return "pt-BR"

	# Fallback to 2-letter primary language subtag.
	var lang := lower.get_slice("_", 0)
	if lang == "pt":
		return "pt-BR"
	if lang == "zh":
		return "zh-CN"
	for item in ENTRIES:
		var item_id := str(item["id"])
		if lang == item_id.to_lower():
			return item_id
	return DEFAULT_ID


static func flag_texture(lang_id: String) -> Texture2D:
	var item := entry(lang_id)
	var iso := str(item["flag_iso"])
	if _flag_cache.has(iso):
		return _flag_cache[iso]
	var path := FLAG_PATH % iso
	var tex := load(path) as Texture2D
	_flag_cache[iso] = tex
	return tex
