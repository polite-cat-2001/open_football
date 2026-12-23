extends Node
# Autoload `UiLocale`: single source of truth for the active UI language.
# Registered before UiNav and UiMusic so every scene sees the saved locale on
# boot. In `--headless` mode ignores user://settings.cfg so existing tests stay
# deterministic on English regardless of the developer's local settings.

signal locale_changed(lang_id: String)

var _current: String = LocaleRegistry.DEFAULT_ID


func _ready() -> void:
	var tree := get_tree()
	if tree != null and not tree.node_added.is_connected(_on_node_added):
		tree.node_added.connect(_on_node_added)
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
	_pin_ltr_layout()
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
	_pin_ltr_layout()


func _on_node_added(node: Node) -> void:
	if node is Control:
		var parent := node.get_parent()
		if parent == null or not (parent is Control):
			(node as Control).layout_direction = Control.LAYOUT_DIRECTION_LTR


func _pin_ltr_layout() -> void:
	# Spec §2: keep LTR UI geometry across all 18 languages (including ar),
	# while HarfBuzz/ICU shapes Arabic text right-to-left inside labels.
	var tree := get_tree()
	if tree == null or tree.root == null:
		return
	for child in tree.root.get_children():
		_pin_subtree_ltr(child)


func _pin_subtree_ltr(node: Node) -> void:
	if node is Control:
		(node as Control).layout_direction = Control.LAYOUT_DIRECTION_LTR
		return
	if node is CanvasLayer or node is SubViewport:
		for child in node.get_children():
			_pin_subtree_ltr(child)
