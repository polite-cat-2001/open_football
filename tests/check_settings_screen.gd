extends SceneTree
# Headless check for the shared SettingsScreen + SettingsStore: category grid,
# slider persistence, keyboard rebinding and the C++ gameplay value mapping.

const SCREEN_SCENE := preload("res://scenes/ui/settings_screen.tscn")
const TEST_CONFIG := "user://check_settings_store.cfg"

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _key(code: int) -> InputEventKey:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = true
	return event


func _run() -> void:
	SettingsStore.reset_for_tests()
	SettingsStore.config_path = TEST_CONFIG
	if FileAccess.file_exists(TEST_CONFIG):
		DirAccess.remove_absolute(TEST_CONFIG)

	var host := Control.new()
	root.add_child(host)
	host.size = Vector2(1480.0, 900.0)
	var screen: SettingsScreen = SCREEN_SCENE.instantiate()
	host.add_child(screen)
	screen.size = Vector2(1480.0, 900.0)
	await process_frame
	screen.open({})
	_check(screen.mode_name() == "menu", "settings opens on the category grid")

	# 8th tile (LANGUAGE) uses wide == false and Right skips disabled SIDE SELECTION [6].
	var tiles: Array = screen.get("_tiles")
	_check(tiles.size() == 8, "settings grid has 8 tiles including LANGUAGE")
	_check(not (tiles[0] as BentoTile).wide and not (tiles[7] as BentoTile).wide,
		"all settings tiles use 1x1 layout (wide == false)")
	_check((tiles[6] as BentoTile).disabled and not (tiles[7] as BentoTile).disabled,
		"SIDE SELECTION disabled by default while LANGUAGE is enabled")
	# Move from Gameplay [0] -> Camera [4] -> Match Options [5] -> Right skips [6] -> Language [7]
	screen.handle_nav(Vector2i.DOWN)
	screen.handle_nav(Vector2i.RIGHT)
	screen.handle_nav(Vector2i.RIGHT)
	_check(int(screen.get("_tile_index")) == 7,
		"Right from MATCH OPTIONS skips disabled SIDE SELECTION to LANGUAGE")
	screen.handle_nav(Vector2i.LEFT)
	_check(int(screen.get("_tile_index")) == 5,
		"Left from LANGUAGE skips disabled SIDE SELECTION back to MATCH OPTIONS")
	screen.handle_nav(Vector2i.RIGHT)
	screen.handle_confirm()
	await process_frame
	var lang_layer := screen.get_node_or_null("LanguageOverlayLayer") as CanvasLayer
	_check(lang_layer != null and lang_layer.layer == 9,
		"LANGUAGE tile opens overlay on CanvasLayer layer 9")
	_check(screen.get("_grid").visible, "category grid stays visible behind language scrim")
	screen.dismiss()
	_check(screen.get_node_or_null("LanguageOverlayLayer") == null,
		"dismiss() synchronously frees LanguageOverlayLayer via close_immediate()")
	screen.open({})
	screen.handle_nav(Vector2i.UP)
	screen.handle_nav(Vector2i.LEFT)
	screen.handle_nav(Vector2i.LEFT)
	screen.handle_nav(Vector2i.LEFT)

	# Gameplay: row 0 is the Game Pace selector (Realistic / Arcade), row 1 is short-pass direction assist.
	screen.handle_nav(Vector2i.DOWN)
	screen.handle_nav(Vector2i.UP)
	screen.handle_confirm()
	_check(screen.mode_name() == "gameplay", "Gameplay tile opens its sliders")
	_check(SettingsStore.game_pace() == "realistic", "default game pace is realistic")
	screen.handle_nav(Vector2i.RIGHT)
	_check(SettingsStore.game_pace() == "arcade", "Right toggles game pace to arcade")
	_check(is_equal_approx(float(SettingsStore.gameplay_for_runtime()["gameplay_pace"]), 0.0),
		"arcade pace maps to gameplay_pace = 0.0")
	screen.handle_nav(Vector2i.LEFT)
	_check(SettingsStore.game_pace() == "realistic", "Left toggles game pace back to realistic")
	_check(is_equal_approx(float(SettingsStore.gameplay_for_runtime()["gameplay_pace"]), 1.0),
		"realistic pace maps to gameplay_pace = 1.0")
	screen.handle_nav(Vector2i.DOWN)
	var before := float(SettingsStore.gameplay()["shortpass_direction"])
	screen.handle_nav(Vector2i.RIGHT)
	var after := float(SettingsStore.gameplay()["shortpass_direction"])
	_check(after > before, "Right raises the focused slider")
	for i in 12:
		screen.handle_nav(Vector2i.DOWN)
	_check(screen.scroll_offset() > 0.0,
		"the one-column slider list scrolls to reach the last row")
	_check(str(screen.focused_row()["caption"].text) == "GOALKEEPER SKILL",
		"the last gameplay row is reachable")
	screen.handle_cancel()
	_check(screen.mode_name() == "menu", "Esc returns to the grid")

	# Controls -> keyboard: rebind the walk-north key to K.
	screen.handle_nav(Vector2i.RIGHT)
	screen.handle_confirm()
	_check(screen.mode_name() == "controls", "Controls tile opens")
	screen.handle_confirm()
	_check(screen.mode_name() == "keyboard", "Keyboard opens the key list")
	screen.handle_confirm()
	_check(screen.is_capturing(), "Enter starts key capture")
	var music := root.get_node_or_null("UiMusic")
	if music != null:
		_check(not music.shortcuts_enabled(),
			"key capture blocks the music shortcut")
	screen.handle_key(_key(KEY_K))
	_check(SettingsStore.key_for_function(0) == KEY_K, "the key binding is stored")
	_check(SettingsStore.functions_for_key(KEY_K).has(0),
		"the slice lookup maps the new key to walk north")
	if music != null:
		_check(music.shortcuts_enabled(),
			"ending key capture re-enables the music shortcut")

	# Gamepad defaults still map onto the C++ controller-button encoding.
	var buttons := SettingsStore.gamepad_buttons()
	_check(SettingsStore.controller_label(int(buttons[0])) == "A1-",
		"the left stick up default survives the encoding round trip")

	# Opened directly from the main menu at a page: the audio page has both
	# volumes and Esc closes the whole screen instead of dropping to the grid.
	screen.open({"close_on_cancel": true}, "audio")
	_check(screen.mode_name() == "audio", "open() can jump straight to a page")
	_check(str(screen.focused_row()["caption"].text) == "MASTER VOLUME",
		"the audio page starts with the master volume")
	screen.handle_nav(Vector2i.DOWN)
	_check(str(screen.focused_row()["caption"].text) == "MUSIC VOLUME",
		"the audio page has a music volume row")
	var music_before := SettingsStore.music_volume()
	screen.handle_nav(Vector2i.RIGHT)
	var music_after := SettingsStore.music_volume()
	_check(music_after > music_before, "Right raises the music volume")
	screen.handle_cancel()
	_check(not screen.is_open(), "Esc closes a directly opened settings page")
	_check(FileAccess.file_exists(TEST_CONFIG), "closing writes the config file")

	# Match-option defaults live in settings.cfg; the hub overrides its copy.
	var defaults := SettingsStore.match_options()
	_check(absf(float(defaults["difficulty"]) - MatchPackage.DEFAULT_DIFFICULTY) < 0.001,
		"match difficulty defaults to PRO (0.75)")
	_check(absf(float(defaults["duration"]) - MatchPackage.DEFAULT_DURATION) < 0.001,
		"match length defaults to the package length")
	_check(MatchPackage.difficulty_label(0.25) == "NOVICE"
		and MatchPackage.difficulty_label(0.50) == "AMATEUR"
		and MatchPackage.difficulty_label(0.75) == "PRO"
		and MatchPackage.difficulty_label(1.00) == "LEGEND",
		"all 4 difficulty presets map to NOVICE / AMATEUR / PRO / LEGEND")
	# Cycle through presets in Match Options page.
	screen.open({"options": defaults, "options_editable": true}, "options")
	var diff_row := screen.focused_row()
	_check(str(diff_row.get("kind", "")) == "choice" and str(diff_row["value"].text) == "PRO",
		"difficulty row renders as preset choice starting at PRO")
	screen.handle_nav(Vector2i.RIGHT)
	_check(str(screen.focused_row()["value"].text) == "LEGEND",
		"Right steps PRO -> LEGEND")
	screen.handle_nav(Vector2i.RIGHT)
	_check(str(screen.focused_row()["value"].text) == "NOVICE",
		"Right wraps LEGEND -> NOVICE")
	screen.handle_nav(Vector2i.RIGHT)
	_check(str(screen.focused_row()["value"].text) == "AMATEUR",
		"Right steps NOVICE -> AMATEUR")
	screen.handle_cancel()
	SettingsStore.set_match_option("difficulty", -0.2)
	_check(absf(float(SettingsStore.match_options()["difficulty"]) - 0.0) < 0.001,
		"match difficulty clamps at lower bound 0.0")
	SettingsStore.set_match_option("difficulty", 0.25)
	_check(absf(float(SettingsStore.match_options()["difficulty"]) - 0.25) < 0.001,
		"match difficulty can be lowered to NOVICE (0.25) from the main menu")
	SettingsStore.save()

	# Persistence: reload from disk and see the edited values again.
	SettingsStore.reset_for_tests()
	SettingsStore.config_path = TEST_CONFIG
	_check(SettingsStore.key_for_function(0) == KEY_K, "the key binding survives a reload")
	_check(absf(float(SettingsStore.gameplay()["shortpass_direction"]) - after) < 0.001,
		"the slider value survives a reload")
	_check(absf(float(SettingsStore.music_volume()) - music_after) < 0.001,
		"the music volume survives a reload")
	_check(absf(float(SettingsStore.match_options()["difficulty"]) - 0.25) < 0.001,
		"the match-option default survives a reload")

	var runtime_values := SettingsStore.gameplay_for_runtime()
	_check(is_equal_approx(float(runtime_values["gameplay_shot_curlspin"]),
		SettingsStore.GAMEPLAY_DEFAULTS["curl_spin"] * SettingsStore.CURL_SPIN_MAX),
		"curl spin reaches C++ scaled 0..200")
	_check(is_equal_approx(float(runtime_values["gameplay_shot_curlaimout"]),
		SettingsStore.GAMEPLAY_DEFAULTS["curl_aim"] * SettingsStore.CURL_AIM_MAX),
		"curl aim reaches C++ in radians")
	_check(is_equal_approx(float(runtime_values["gameplay_goalkeeperskill"]), 0.5),
		"goalkeeper skill reaches C++ at default 0.5")

	# A config written before the movement half existed keeps its actions and
	# gains the fixed movement entries in front.
	SettingsStore.reset_for_tests()
	var legacy := ConfigFile.new()
	legacy.set_value("gamepad", "function0", 4)
	legacy.save(TEST_CONFIG)
	SettingsStore.config_path = TEST_CONFIG
	var migrated := SettingsStore.gamepad_functions()
	_check(migrated.size() == 18, "legacy function config grows to 18 entries")
	_check(int(migrated[0]) == 0 and int(migrated[1]) == 1 and int(migrated[4]) == 4,
		"legacy actions shift to index 4, movement defaults stay in front")

	DirAccess.remove_absolute(TEST_CONFIG)
	SettingsStore.reset_for_tests()

	print("== check_settings_screen: ", "PASS" if failures.is_empty() else "FAIL", " ==")
	quit(0 if failures.is_empty() else 1)
