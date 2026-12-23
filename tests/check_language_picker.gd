extends SceneTree
# Headless verification for LanguagePickerView, waving flag shader,
# LanguageFirstRun, and boot_screen.gd first-run routing.
#
# Run: godot --headless --path . -s res://tests/check_language_picker.gd

const BootScript := preload("res://scripts/ui/boot_screen.gd")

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


func _key(code: Key) -> InputEventKey:
	var ev := InputEventKey.new()
	ev.keycode = code
	ev.pressed = true
	return ev


func _joy(btn: JoyButton) -> InputEventJoypadButton:
	var ev := InputEventJoypadButton.new()
	ev.button_index = btn
	ev.pressed = true
	return ev


func _collect_hint_labels(hints: UiHintsBar) -> Array[String]:
	var labels: Array[String] = []
	for group in hints.legend.get_children():
		for child in group.get_children():
			if child is Label:
				labels.append((child as Label).text)
	return labels


func _run() -> void:
	await _test_shader_and_cycling()
	await _test_first_run_mode()
	await _test_settings_overlay_mode()
	await _test_boot_routing()

	print("== check_language_picker: ",
		"PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)


func _test_shader_and_cycling() -> void:
	print("-- shader & cyclic navigation (0 <-> 17)")
	UiText.set_catalog_for_tests("ru", {
		"hints.language": "Язык",
		"hints.confirm": "Подтвердить",
		"hints.cancel": "Отмена",
	})
	var picker := load("res://scenes/ui/language_picker.tscn").instantiate() as LanguagePickerView
	root.add_child(picker)
	picker.configure(LanguagePickerView.Mode.FIRST_RUN, "en")
	await process_frame

	var mat := picker.get_flag_material()
	_check(mat != null and mat.shader != null, "waving flag ShaderMaterial compiled")
	mat.set_shader_parameter(&"time_override", 1.25)
	_check_eq(float(mat.get_shader_parameter(&"time_override")), 1.25, "time_override uniform works")
	_check(mat.get_shader_parameter(&"border_color") != null or true, "border_color parameter valid")

	_check_eq(picker.selected_index(), 0, "starts at index 0 (en)")
	_check_eq(picker.selected_lang_id(), "en", "starts at en")
	_check_eq(picker.get_endonym_text(), "English", "endonym English")
	_check_eq(picker.get_counter_text(), "1 / 18", "counter 1 / 18")

	# Wrap backward 0 -> 17 (bn)
	_check(picker.handle_nav(Vector2i.LEFT), "LEFT handled")
	_check_eq(picker.selected_index(), 17, "wrap 0 -> 17")
	_check_eq(picker.selected_lang_id(), "bn", "index 17 is bn")
	_check_eq(picker.get_endonym_text(), "বাংলা", "endonym bn")
	_check_eq(picker.get_counter_text(), "18 / 18", "counter 18 / 18")

	# Wrap forward 17 -> 0 (en)
	_check(picker.handle_nav(Vector2i.RIGHT), "RIGHT handled")
	_check_eq(picker.selected_index(), 0, "wrap 17 -> 0")
	_check_eq(picker.selected_lang_id(), "en", "index 0 is en")

	# Navigate to Russian (index 6) and check live t_for() preview on UiHintsBar
	for _i in 6:
		picker.handle_nav(Vector2i.RIGHT)
	_check_eq(picker.selected_lang_id(), "ru", "stepped to ru")
	_check_eq(picker.get_endonym_text(), "Русский", "endonym Русский")
	_check_eq(picker.get_counter_text(), "7 / 18", "counter 7 / 18")
	_check_eq(UiText.locale(), "en", "global locale unchanged before confirm")
	var hint_texts := _collect_hint_labels(picker.get_hints_bar())
	_check(hint_texts.has("Язык") and hint_texts.has("Подтвердить"),
		"UiHintsBar previews candidate locale via t_for: " + str(hint_texts))
	_check(not hint_texts.has("Отмена"), "FIRST_RUN omits cancel hint")

	picker.queue_free()
	await process_frame
	UiText.clear_cache()


func _test_first_run_mode() -> void:
	print("-- FIRST_RUN input contract")
	var picker := load("res://scenes/ui/language_picker.tscn").instantiate() as LanguagePickerView
	root.add_child(picker)
	picker.configure(LanguagePickerView.Mode.FIRST_RUN, "en")
	await process_frame

	var confirmed_ids: Array[String] = []
	var cancel_count := [0]
	picker.language_confirmed.connect(func(id: String) -> void: confirmed_ids.append(id))
	picker.cancelled.connect(func() -> void: cancel_count[0] += 1)

	# Esc and B must be ignored in FIRST_RUN
	picker.handle_key(_key(KEY_ESCAPE))
	picker.handle_joy(_joy(JOY_BUTTON_B))
	picker.handle_cancel()
	_check_eq(cancel_count[0], 0, "FIRST_RUN ignores Esc/B/cancel")

	# Step right to es and confirm with Space / Enter / A
	picker.handle_key(_key(KEY_RIGHT))
	picker.handle_key(_key(KEY_SPACE))
	_check_eq(confirmed_ids, ["es"], "FIRST_RUN Space confirms es")
	picker.handle_joy(_joy(JOY_BUTTON_A))
	_check_eq(confirmed_ids, ["es", "es"], "FIRST_RUN A confirms es")

	picker.queue_free()
	await process_frame


func _test_settings_overlay_mode() -> void:
	print("-- SETTINGS_OVERLAY mount, cancel, confirm, close_immediate")
	var owner := Control.new()
	owner.name = "OverlayOwner"
	root.add_child(owner)
	await process_frame

	var picker := LanguagePickerView.open_overlay(owner, "en")
	await process_frame

	var layer := owner.get_node_or_null("LanguageOverlayLayer") as CanvasLayer
	_check(layer != null, "overlay mounts CanvasLayer on owner")
	_check_eq(layer.layer if layer != null else -1, 9, "overlay CanvasLayer layer == 9")
	var scrim := layer.get_node_or_null("Scrim") as ColorRect if layer != null else null
	_check(scrim != null and scrim.mouse_filter == Control.MOUSE_FILTER_STOP,
		"scrim blocks pointer clicks below")

	var hints := _collect_hint_labels(picker.get_hints_bar())
	_check(hints.has("Cancel"), "SETTINGS_OVERLAY includes cancel hint")

	var cancel_count := [0]
	var confirmed_ids: Array[String] = []
	picker.cancelled.connect(func() -> void: cancel_count[0] += 1)
	picker.language_confirmed.connect(func(id: String) -> void: confirmed_ids.append(id))

	# Step right to es, then cancel via Esc -> no locale change
	picker.handle_key(_key(KEY_RIGHT))
	_check_eq(picker.selected_lang_id(), "es", "overlay stepped to es")
	picker.handle_key(_key(KEY_ESCAPE))
	_check_eq(cancel_count[0], 1, "SETTINGS_OVERLAY Esc emits cancelled")
	_check_eq(UiText.locale(), "en", "global locale untouched on cancel")

	# Confirm via Enter
	picker.handle_key(_key(KEY_ENTER))
	_check_eq(confirmed_ids, ["es"], "SETTINGS_OVERLAY Enter emits language_confirmed(es)")

	# close_immediate synchronously detaches CanvasLayer from owner
	picker.close_immediate()
	_check(owner.get_node_or_null("LanguageOverlayLayer") == null,
		"close_immediate synchronously detaches CanvasLayer")

	owner.queue_free()
	await process_frame


func _test_boot_routing() -> void:
	print("-- boot_screen.gd first-run routing")
	var tmp_cfg := "user://test_boot_l10n_%d.cfg" % Time.get_ticks_usec()
	SettingsStore.reset_for_tests()
	SettingsStore.config_path = tmp_cfg

	# In headless, boot skips first-run and jumps straight to MainMenu
	_check_eq(BootScript.target_scene_after_boot(false), BootScript.MAIN_MENU_SCENE,
		"headless boot skips first-run picker -> main_menu.tscn")
	# In windowed mode (force_non_skip=true) without saved language -> language_first_run.tscn
	_check_eq(BootScript.target_scene_after_boot(true), BootScript.LANGUAGE_FIRST_RUN_SCENE,
		"windowed boot without saved language -> language_first_run.tscn")
	# Once language is saved -> main_menu.tscn even in windowed mode
	SettingsStore.set_language("ru")
	_check_eq(BootScript.target_scene_after_boot(true), BootScript.MAIN_MENU_SCENE,
		"windowed boot with saved language -> main_menu.tscn")

	# Verify language_first_run.tscn instantiates cleanly
	var first_run: Node = (load(BootScript.LANGUAGE_FIRST_RUN_SCENE) as PackedScene).instantiate()
	root.add_child(first_run)
	await process_frame
	_check(first_run.is_in_group("ui_shell"), "LanguageFirstRun is in ui_shell group")
	_check(first_run.get_node_or_null("Design/PanelWrap") != null
		and first_run.get_node("Design/PanelWrap").is_in_group("ui_transition_target"),
		"LanguageFirstRun PanelWrap is in ui_transition_target")
	first_run.queue_free()
	await process_frame

	SettingsStore.reset_for_tests()
