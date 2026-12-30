extends SceneTree
# Unit test for localization core: LocaleRegistry, UiText (t, t_for, plural,
# pos, country_slug, country, upper, ltr_isolate, format_money, format_date,
# resolve_record), SettingsStore [general] language, and UiLocale headless
# isolation + reload_from_settings().
#
# Run: godot --headless --path . -s res://tests/check_localization_core.gd

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _check_eq(actual, expected, message: String) -> void:
	_check(actual == expected, "%s (actual=%s, expected=%s)" % [
		message, str(actual), str(expected)])


func _run() -> void:
	_test_registry()
	_test_os_locale_matching()
	_test_plurals()
	_test_text_helpers()
	_test_money_and_dates()
	_test_resolve_record()
	_test_settings_and_ui_locale()

	print("== check_localization_core: ",
		"PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _test_registry() -> void:
	print("-- LocaleRegistry")
	_check_eq(LocaleRegistry.count(), 18, "exactly 18 locales registered")
	var seen_ids := {}
	var seen_full := {}
	var seen_flags := {}
	for entry in LocaleRegistry.all():
		var lid := str(entry["id"])
		var full := str(entry["full_locale"])
		var iso := str(entry["flag_iso"])
		_check(not seen_ids.has(lid), "unique id: " + lid)
		_check(not seen_full.has(full), "unique full_locale: " + full)
		_check(not seen_flags.has(iso), "unique flag_iso: " + iso)
		seen_ids[lid] = true
		seen_full[full] = true
		seen_flags[iso] = true
		var tex := LocaleRegistry.flag_texture(lid)
		_check(tex != null and tex.get_width() >= 600 and tex.get_width() * 2 == tex.get_height() * 3,
			"valid 3:2 flag texture (>=600x400) for " + lid)
	_check(LocaleRegistry.is_rtl_text("ar"), "ar is rtl_text")
	_check(not LocaleRegistry.is_rtl_text("en"), "en is not rtl_text")
	_check(not LocaleRegistry.is_rtl_text("ru"), "ru is not rtl_text")


func _test_os_locale_matching() -> void:
	print("-- match_os_locale")
	_check_eq(LocaleRegistry.match_os_locale("ru_RU"), "ru", "ru_RU -> ru")
	_check_eq(LocaleRegistry.match_os_locale("ru_RU.UTF-8"), "ru", "ru_RU.UTF-8 -> ru")
	_check_eq(LocaleRegistry.match_os_locale("pt_PT"), "pt-BR", "pt_PT -> pt-BR")
	_check_eq(LocaleRegistry.match_os_locale("pt_BR"), "pt-BR", "pt_BR -> pt-BR")
	_check_eq(LocaleRegistry.match_os_locale("zh_Hans_CN"), "zh-CN", "zh_Hans_CN -> zh-CN")
	_check_eq(LocaleRegistry.match_os_locale("zh-TW"), "zh-CN", "zh-TW -> zh-CN")
	_check_eq(LocaleRegistry.match_os_locale("en_US"), "en", "en_US -> en")
	_check_eq(LocaleRegistry.match_os_locale("tr-TR"), "tr", "tr-TR -> tr")
	_check_eq(LocaleRegistry.match_os_locale("ar_EG"), "ar", "ar_EG -> ar")
	_check_eq(LocaleRegistry.match_os_locale("xx_YY"), "en", "unknown -> en")
	_check_eq(LocaleRegistry.match_os_locale(""), "en", "empty -> en")


func _test_plurals() -> void:
	print("-- CLDR plurals")
	# Russian: 1=one, 2=few, 5=many, 11=many, 21=one, 22=few, 25=many
	_check_eq(UiText.plural_form("ru", 1), "one", "ru 1 -> one")
	_check_eq(UiText.plural_form("ru", 2), "few", "ru 2 -> few")
	_check_eq(UiText.plural_form("ru", 5), "many", "ru 5 -> many")
	_check_eq(UiText.plural_form("ru", 11), "many", "ru 11 -> many")
	_check_eq(UiText.plural_form("ru", 21), "one", "ru 21 -> one")
	_check_eq(UiText.plural_form("ru", 22), "few", "ru 22 -> few")
	# Polish: 1=one, 2=few, 5=many, 21=many, 22=few
	_check_eq(UiText.plural_form("pl", 1), "one", "pl 1 -> one")
	_check_eq(UiText.plural_form("pl", 2), "few", "pl 2 -> few")
	_check_eq(UiText.plural_form("pl", 5), "many", "pl 5 -> many")
	_check_eq(UiText.plural_form("pl", 21), "many", "pl 21 -> many")
	_check_eq(UiText.plural_form("pl", 22), "few", "pl 22 -> few")
	# French / pt-BR: 0=one, 1=one, 2=other
	_check_eq(UiText.plural_form("fr_like", 0), "one", "fr_like 0 -> one")
	_check_eq(UiText.plural_form("fr_like", 1), "one", "fr_like 1 -> one")
	_check_eq(UiText.plural_form("fr_like", 2), "other", "fr_like 2 -> other")
	# Arabic: 0=zero, 1=one, 2=two, 3=few, 11=many, 100=other
	_check_eq(UiText.plural_form("ar", 0), "zero", "ar 0 -> zero")
	_check_eq(UiText.plural_form("ar", 1), "one", "ar 1 -> one")
	_check_eq(UiText.plural_form("ar", 2), "two", "ar 2 -> two")
	_check_eq(UiText.plural_form("ar", 3), "few", "ar 3 -> few")
	_check_eq(UiText.plural_form("ar", 11), "many", "ar 11 -> many")
	_check_eq(UiText.plural_form("ar", 100), "other", "ar 100 -> other")
	# English: 0=other, 1=one, 2=other
	_check_eq(UiText.plural_form("en_like", 0), "other", "en_like 0 -> other")
	_check_eq(UiText.plural_form("en_like", 1), "one", "en_like 1 -> one")
	_check_eq(UiText.plural_form("en_like", 2), "other", "en_like 2 -> other")
	# Japanese / other_only
	_check_eq(UiText.plural_form("other_only", 1), "other", "other_only 1 -> other")
	_check_eq(UiText.plural_form("other_only", 5), "other", "other_only 5 -> other")

	# End-to-end UiText.plural() with injected synthetic test catalog
	UiText.set_catalog_for_tests("ru", {
		"test.days.one": "{count} день",
		"test.days.few": "{count} дня",
		"test.days.many": "{count} дней",
		"test.days.other": "{count} дней",
		"test.hello": "Привет, {name}",
	})
	_check_eq(UiText.plural("test.days", 1, {}, "ru"), "1 день", "plural ru 1")
	_check_eq(UiText.plural("test.days", 3, {}, "ru"), "3 дня", "plural ru 3")
	_check_eq(UiText.plural("test.days", 11, {}, "ru"), "11 дней", "plural ru 11")
	_check_eq(UiText.plural("test.days", 21, {}, "ru"), "21 день", "plural ru 21")
	_check_eq(UiText.t_for("ru", "test.hello", {"name": "Ivan"}), "Привет, Ivan", "t_for ru")
	# Fallback to en for key missing in synthetic ru catalog
	_check_eq(UiText.t_for("ru", "tournament.cup.knockout"),
		"A knockout: lose and you are out.", "t_for falls back to en")
	UiText.clear_cache()


func _test_text_helpers() -> void:
	print("-- pos, country_slug, country, upper, ltr_isolate")
	var roles := ["GK", "CB", "LB", "RB", "LWB", "RWB", "DM", "CM", "LM", "RM",
		"AM", "LW", "RW", "CF", "ST"]
	for r in roles:
		_check_eq(UiText.pos(r, "en"), r, "pos en " + r)

	_check_eq(UiText.country_slug("Türkiye"), "turkiye", "slug Türkiye")
	_check_eq(UiText.country_slug("Côte d'Ivoire"), "cote_d_ivoire", "slug Côte d'Ivoire")
	_check_eq(UiText.country_slug("Bosnia-Herzegovina"), "bosnia_herzegovina", "slug Bosnia-Herzegovina")
	_check_eq(UiText.country_slug("National Teams"), "national_teams", "slug National Teams")
	_check_eq(UiText.country("Spain", "en"), "Spain", "country Spain en")
	_check_eq(UiText.country("Unknownia", "en"), "Unknownia", "country unknown silent fallback")

	_check_eq(UiText.upper("istanbul", "tr"), "İSTANBUL", "upper tr i->İ")
	_check_eq(UiText.upper("groß", "de"), "GROSS", "upper de ß->SS")
	_check_eq(UiText.upper("العربية", "ar"), "العربية", "upper ar untouched")
	_check_eq(UiText.upper("日本語", "ja"), "日本語", "upper ja untouched")
	_check_eq(UiText.upper("quick match", "en"), "QUICK MATCH", "upper en")

	_check_eq(UiText.ltr_isolate("2 - 1", "ar"), "\u20662 - 1\u2069", "ltr_isolate ar")
	_check_eq(UiText.ltr_isolate("2 - 1", "en"), "2 - 1", "ltr_isolate en no-op")


func _test_money_and_dates() -> void:
	print("-- format_money & format_date")
	_check_eq(UiText.format_money(12_500_000, false, "en"), "€12.5M", "money 12.5M")
	_check_eq(UiText.format_money(2_000_000, false, "en"), "€2M", "money 2M integer")
	_check_eq(UiText.format_money(-2_500_000, false, "en"), "-€2.5M", "money negative -€2.5M")
	_check_eq(UiText.format_money(45_000, true, "en"), "€45K/wk", "money 45K/wk")
	_check_eq(UiText.format_money(1_500_000_000, false, "en"), "€1.5B", "money 1.5B")
	_check_eq(UiText.format_money(500, false, "en"), "€500", "money 500")
	_check_eq(UiText.format_date(2026, 5, 15, true, "en"), "15 May 2026", "format_date dmy")
	_check_eq(UiText.format_date(2026, 5, 15, false, "en"), "15 May", "format_date dm")
	_check_eq(UiText.format_years(1, "en"), "1 yr", "format_years 1")
	_check_eq(UiText.format_years(3, "en"), "3 yrs", "format_years 3")
	_check_eq(UiText.format_weekday(0, true, "en"), "Sun", "format_weekday Sun")
	_check_eq(UiText.format_weekday(1, true, "en"), "Mon", "format_weekday Mon")


func _test_resolve_record() -> void:
	print("-- resolve_record (all 6 tokens + lang_id + RTL + legacy)")
	UiText.set_catalog_for_tests("en", {
		"rec.summary": "{club}: {obj} ({span}, {fee}, {dt}, {role}, {nat})",
		"rec.obj": "Finish top 4 in {league}",
		"date.days.one": "{count} day",
		"date.days.other": "{count} days",
		"date.month_short.5": "May",
		"date.fmt_dmy": "{day} {month} {year}",
		"num.million": "M",
		"num.thousand": "K",
		"num.billion": "B",
		"num.per_week": "/wk",
		"pos.GK": "GK",
		"country.spain": "Spain",
	})
	UiText.set_catalog_for_tests("ar", {
		"rec.summary": "{club}: {obj} ({span}, {fee}, {dt}, {role}, {nat})",
		"rec.obj": "أنهِ في المربع الذهبي في {league}",
		"date.days.zero": "لا أيام",
		"date.days.one": "يوم واحد",
		"date.days.two": "يومان",
		"date.days.few": "{count} أيام",
		"date.days.many": "{count} يوماً",
		"date.days.other": "{count} يوم",
		"date.month_short.5": "مايو",
		"date.fmt_dmy": "{day} {month} {year}",
		"num.million": "م",
		"num.thousand": "ألف",
		"num.billion": "مليار",
		"num.per_week": "/أسبوع",
		"pos.GK": "حارس",
		"country.spain": "إسبانيا",
	})
	var rec := {
		"body": "Legacy English Body",
		"body_key": "rec.summary",
		"body_params": {
			"club": "FC Barcelona",
			"obj": {"_k": "rec.obj", "_p": {"league": "Iberia 1"}},
			"span": {"_plural": "date.days", "_count": 14},
			"fee": {"_money": 12_500_000, "_pw": false},
			"dt": {"_date": [2026, 5, 15], "_year": true},
			"role": {"_pos": "GK"},
			"nat": {"_country": "Spain"},
		},
	}
	var en_out := UiText.resolve_record(rec, "body", "en")
	_check_eq(en_out,
		"FC Barcelona: Finish top 4 in Iberia 1 (14 days, €12.5M, 15 May 2026, GK, Spain)",
		"resolve_record en all 6 tokens")

	var ar_out := UiText.resolve_record(rec, "body", "ar")
	_check(ar_out.find("\u2066FC Barcelona\u2069") >= 0, "resolve_record ar isolates raw club name")
	_check(ar_out.find("\u2066Iberia 1\u2069") >= 0, "resolve_record ar isolates nested raw league name")
	_check(ar_out.find("14 يوماً") >= 0, "resolve_record ar resolves plural token")
	_check(ar_out.find("€12.5م") >= 0, "resolve_record ar resolves money token")
	_check(ar_out.find("15 مايو 2026") >= 0, "resolve_record ar resolves date token")
	_check(ar_out.find("حارس") >= 0, "resolve_record ar resolves pos token")
	_check(ar_out.find("إسبانيا") >= 0, "resolve_record ar resolves country token")

	var legacy := {"body": "Old raw save text"}
	_check_eq(UiText.resolve_record(legacy, "body", "ar"), "Old raw save text",
		"resolve_record legacy raw fallback")
	UiText.clear_cache()


func _test_settings_and_ui_locale() -> void:
	print("-- SettingsStore & UiLocale")
	var ui_locale := root.get_node_or_null("UiLocale")
	_check(ui_locale != null, "UiLocale autoload exists")
	if ui_locale != null:
		# Verify autoload ordering: UiLocale before UiNav and UiMusic
		var loc_idx := ui_locale.get_index()
		var nav := root.get_node_or_null("UiNav")
		var music := root.get_node_or_null("UiMusic")
		if nav != null:
			_check(loc_idx < nav.get_index(), "UiLocale registered before UiNav")
		if music != null:
			_check(loc_idx < music.get_index(), "UiLocale registered before UiMusic")
		_check_eq(ui_locale.current(), "en", "UiLocale starts on en in headless")

	var tmp_cfg := "user://test_l10n_settings_%d.cfg" % Time.get_ticks_usec()
	SettingsStore.reset_for_tests()
	SettingsStore.config_path = tmp_cfg

	_check(not SettingsStore.has_saved_language(), "no saved language initially")
	_check_eq(SettingsStore.language(), "", "empty language initially")
	_check_eq(SettingsStore.language_or_default(), "en", "language_or_default returns en")

	# Saving audio/graphics must NOT write [general] language
	SettingsStore.set_audio(0.75)
	SettingsStore.save()
	var cfg := ConfigFile.new()
	_check_eq(cfg.load(tmp_cfg), OK, "saved temp settings file")
	_check(not cfg.has_section_key("general", "language"),
		"save() omits [general] language when unset")

	# Setting language writes [general] language and reloads via UiLocale
	var emitted: Array[String] = []
	var cb := func(lang_id: String) -> void: emitted.append(lang_id)
	if ui_locale != null:
		ui_locale.locale_changed.connect(cb)
		ui_locale.set_language("pt-BR", true)
		_check_eq(ui_locale.current(), "pt-BR", "UiLocale current updated to pt-BR")
		_check_eq(UiText.locale(), "pt-BR", "UiText.locale() tracks pt-BR")
		_check_eq(emitted, ["pt-BR"], "locale_changed emitted pt-BR")

		# Reload from temp config
		ui_locale.reset_for_tests("en")
		_check_eq(ui_locale.current(), "en", "reset_for_tests returns to en")
		SettingsStore.reset_for_tests()
		SettingsStore.config_path = tmp_cfg
		ui_locale.reload_from_settings()
		_check_eq(ui_locale.current(), "pt-BR", "reload_from_settings restores pt-BR from temp cfg")

		ui_locale.locale_changed.disconnect(cb)
		ui_locale.reset_for_tests("en")

	var abs_tmp := ProjectSettings.globalize_path(tmp_cfg)
	if FileAccess.file_exists(abs_tmp):
		DirAccess.remove_absolute(abs_tmp)
	SettingsStore.reset_for_tests()
