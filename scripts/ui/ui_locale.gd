extends Node
# Autoload `UiLocale`: single source of truth for the active UI language.
# Registered before UiNav and UiMusic so every scene sees the saved locale on
# boot. In `--headless` mode ignores user://settings.cfg so existing tests stay
# deterministic on English regardless of the developer's local settings.

signal locale_changed(lang_id: String)

var _current: String = LocaleRegistry.DEFAULT_ID


func _ready() -> void:
	if DisplayServer.get_name() == "headless":
		_apply_silent(LocaleRegistry.DEFAULT_ID)
	else:
		reload_from_settings()


func reload_from_settings() -> void:
	SettingsStore.ensure_loaded()
	var target := SettingsStore.language() if SettingsStore.has_saved_language() \
		else LocaleRegistry.DEFAULT_ID
	_apply_silent(target)


func current() -> String:
	return _current


func is_rtl_text() -> bool:
	return LocaleRegistry.is_rtl_text(_current)


func set_language(lang_id: String, persist := true) -> void:
	var valid := lang_id if LocaleRegistry.has(lang_id) else LocaleRegistry.DEFAULT_ID
	var entry := LocaleRegistry.entry(valid)
	_current = valid
	TranslationServer.set_locale(str(entry["full_locale"]))
	if persist:
		SettingsStore.set_language(valid)
		SettingsStore.save()
	locale_changed.emit(valid)


func reset_for_tests(lang_id := "en") -> void:
	var valid := lang_id if LocaleRegistry.has(lang_id) else LocaleRegistry.DEFAULT_ID
	_apply_silent(valid)


func _apply_silent(lang_id: String) -> void:
	var valid := lang_id if LocaleRegistry.has(lang_id) else LocaleRegistry.DEFAULT_ID
	var entry := LocaleRegistry.entry(valid)
	_current = valid
	TranslationServer.set_locale(str(entry["full_locale"]))
