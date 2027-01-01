extends SceneTree
# Headless check for Ticket 01: per-save career settings, from_save() round-trip
# of all SEASON save blocks, SettingsScreen career mode AUTOSAVE toggle,
# _autosave() vs _save(), and UNSAVED CHANGES exit modal in CareerHub.

const HUB_PATH := "res://scenes/career_hub.tscn"
const SETTINGS_PATH := "res://scenes/ui/settings_screen.tscn"
const TEST_CONFIG := "user://check_career_settings.cfg"

var failures: Array[String] = []
var _directory := ""


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _cleanup_dir(path: String) -> void:
	var abs_dir := ProjectSettings.globalize_path(path)
	if not DirAccess.dir_exists_absolute(abs_dir):
		return
	var d := DirAccess.open(path)
	if d != null:
		d.list_dir_begin()
		var name := d.get_next()
		while not name.is_empty():
			if not d.current_is_dir():
				d.remove(name)
			name = d.get_next()
		d.list_dir_end()
	DirAccess.remove_absolute(abs_dir)


func _run() -> void:
	var ui_transition := root.get_node_or_null("UiTransition")
	if ui_transition != null:
		ui_transition.instant = true
	var ui_nav := root.get_node_or_null("UiNav")
	SettingsStore.reset_for_tests()
	SettingsStore.config_path = TEST_CONFIG
	if FileAccess.file_exists(TEST_CONFIG):
		DirAccess.remove_absolute(TEST_CONFIG)
	_directory = "user://check_career_settings_%d" % Time.get_ticks_usec()
	CareerSaveStore.root_override = _directory
	CareerSession.clear()
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_directory))

	var catalog := TeamCatalog.new()
	_check(catalog.load_data_root(), "catalog opens: " + catalog.error)
	if not catalog.is_loaded():
		_finish()
		return

	var clubs := catalog.all_teams_for_league("GB1")
	_check(not clubs.is_empty(), "GB1 has clubs")
	var club_id := int(clubs[0]["id"])
	var career := CareerFactory.create(catalog, club_id, "Test Boss", 189, 12345)
	_check(career != null, "CareerFactory.create returns career")

	# 1. Default per-save settings on creation
	_check(career.data.has("settings"), "new career initializes settings block")
	var ms := career.match_settings()
	_check(absf(float(ms["difficulty"]) - MatchPackage.DEFAULT_DIFFICULTY) < 0.001,
		"default difficulty is PRO (0.75)")
	_check(absf(float(ms["duration"]) - MatchPackage.DEFAULT_DURATION) < 0.001,
		"default duration matches MatchPackage.DEFAULT_DURATION")
	_check(career.autosave == true, "default autosave is true")

	# Clamping
	career.set_match_setting("difficulty", 0.2)
	_check(absf(float(career.match_settings()["difficulty"]) - 0.2) < 0.001,
		"difficulty accepts values below 0.6")
	career.set_match_setting("difficulty", -0.2)
	_check(absf(float(career.match_settings()["difficulty"]) - 0.0) < 0.001,
		"difficulty clamps at lower bound 0.0")
	career.set_match_setting("difficulty", 1.5)
	_check(absf(float(career.match_settings()["difficulty"]) - 1.0) < 0.001,
		"difficulty clamps at upper bound 1.0")
	career.set_match_setting("difficulty", 0.85)

	# 2. Legacy v2 save without settings block: lazy read without mutation
	var legacy_raw := career.to_save()
	legacy_raw.erase("settings")
	var legacy := Career.from_save(legacy_raw)
	_check(legacy != null, "legacy v2 save without settings loads")
	var legacy_ms := legacy.match_settings()
	_check(absf(float(legacy_ms["difficulty"]) - MatchPackage.DEFAULT_DIFFICULTY) < 0.001,
		"legacy match_settings falls back to SettingsStore default")
	_check(legacy.autosave == true, "legacy autosave falls back to true")
	_check(not legacy.data.has("settings"),
		"lazy getters do not mutate legacy career.data")

	# 3. Full from_save() round-trip with all SEASON blocks (via JSON parse/stringify)
	career.data["match_events"] = {
		"r01-00": {
			"own": true,
			"goals": [
				{"m": 18, "t": "h", "p": "101", "a": "102", "pen": false},
				{"m": 104, "t": "a", "p": "201", "a": "", "pen": true},
			],
			"cards": [
				{"m": 41, "t": "h", "p": "103", "k": "y"},
				{"m": 88, "t": "a", "p": "204", "k": "yr"},
			],
			"gk": {"h": "100", "a": "200"},
			"subs": [{"m": 67, "t": "h", "in": "112", "out": "102"}],
			"injuries": [{"m": 54, "t": "a", "p": "205", "kind": "Ankle"}],
			"lineups": {
				"h": {"formation": "4-3-3", "xi": ["100", "101", "102"]},
				"a": {"formation": "4-4-2", "xi": ["200", "201", "204"]},
			},
			"et": {"home": 0, "away": 1},
			"pens": null,
			"decided_by": "et",
		},
		"r01-01": {
			"goals": [{"m": 33, "t": "h", "p": "301", "a": "302", "pen": false}],
			"cards": [{"m": 70, "t": "a", "p": "401", "k": "r"}],
			"gk": {"h": "300", "a": "400"},
		},
	}
	career.data["competition_player_stats"] = {
		"GB1": {
			"301": {
				"club_id": "11",
				"apps": 5, "starts": 4, "minutes": 390, "goals": 3, "assists": 2,
				"yellow": 1, "red": 0, "clean_sheets": 0, "goals_conceded": 0,
			},
		},
	}
	career.data["world_leagues"] = {
		"2026-07-07": {
			"ES1": {
				"simulated_through": "2026-09-15",
				"league_club_ids": ["131", "418"],
				"schedule": [
					{"id": "r01-00", "round": 1, "date": "2026-08-16", "home": "131", "away": "418",
						"stage": "regular", "stage_round": 1, "group": -1},
				],
				"stages_generated": {"regular": "fixtures"},
				"results": {
					"r01-00": {"home": 2, "away": 1, "et": {"home": 1, "away": 0},
						"pens": {"home": 4, "away": 3}, "decided_by": "pens"},
				},
				"match_events": {
					"r01-00": {
						"goals": [{"m": 22, "t": "h", "p": "501", "a": "502", "pen": false}],
						"cards": [],
						"gk": {"h": "500", "a": "600"},
					},
				},
				"player_stats": {
					"501": {
						"club_id": "131", "apps": 1, "starts": 1, "minutes": 90,
						"goals": 1, "assists": 0, "yellow": 0, "red": 0,
						"clean_sheets": 0, "goals_conceded": 0,
					},
				},
			},
		},
	}
	career.data["world_league_rosters"] = {
		"ES1": ["131", "418"],
	}
	career.data["world_pyramid_rolled"] = {
		"Spain": 2026,
	}
	career.data["world_leagues_archive"] = {
		"2026-07-07": {
			"ES1": {
				"league_id": "ES1",
				"table": [
					{"club_id": "131", "club_name": "Barcelona", "position": 1, "played": 38,
						"won": 28, "drawn": 6, "lost": 4, "goals_for": 85, "goals_against": 29,
						"goal_difference": 56, "points": 90},
				],
				"stages": {
					"regular": {
						"kind": "league",
						"tables": [[
							{"club_id": "131", "club_name": "Barcelona", "position": 1,
								"played": 38, "won": 28, "drawn": 6, "lost": 4,
								"goals_for": 85, "goals_against": 29, "goal_difference": 56, "points": 90},
						]],
					},
				},
				"decided": {"playoff_final": {"winner": "131", "loser": "418"}},
				"leaders": {
					"goals": [{"player_id": "501", "name": "Striker", "club_id": "131",
						"apps": 36, "minutes": 3180, "value": 29}],
					"clean_sheets": [{"player_id": "500", "name": "Keeper", "club_id": "131",
						"apps": 38, "minutes": 3420, "value": 21, "ga": 24}],
				},
			},
		},
	}

	var before_dict := career.to_save()
	var json_text := JSON.stringify(before_dict)
	var parsed = JSON.parse_string(json_text)
	var reloaded := Career.from_save(parsed)
	_check(reloaded != null, "from_save loads career with all SEASON blocks")
	var after_dict := reloaded.to_save()
	_check(after_dict == before_dict, "to_save() == from_save(json).to_save() exact round-trip")
	_check(Career.from_save(before_dict).to_save() == before_dict,
		"Career.from_save(career.to_save()).to_save() == career.to_save()")
	_check(after_dict["world_pyramid_rolled"]["Spain"] is int, "world_pyramid_rolled normalized to int")
	_check(after_dict["match_events"]["r01-00"]["goals"][0]["m"] is int, "match_events minute normalized to int")
	_check(after_dict["competition_player_stats"]["GB1"]["301"]["goals_conceded"] is int,
		"competition_player_stats normalized to int")

	# 4. SettingsScreen career mode slot _tiles[6] -> AUTOSAVE toggle
	var host := Control.new()
	root.add_child(host)
	host.size = Vector2(1920.0, 1080.0)
	var screen: SettingsScreen = (load(SETTINGS_PATH) as PackedScene).instantiate()
	screen.set_anchors_preset(Control.PRESET_TOP_LEFT)
	host.add_child(screen)
	screen.size = Vector2(1920.0, 1080.0)
	await process_frame

	var toggled_values: Array = []
	screen.autosave_toggled.connect(func(v: bool) -> void: toggled_values.append(v))
	screen.open({
		"career": true,
		"close_on_cancel": false,
		"options": {"difficulty": 0.85, "duration": MatchPackage.DEFAULT_DURATION, "editable": true},
		"autosave": true,
	})
	_check(screen._tiles[6].title == "AUTOSAVE", "slot 6 title is AUTOSAVE in career mode")
	_check(not screen._tiles[6].disabled, "slot 6 is enabled in career mode")
	_check(screen._tiles[6]._badge_label.text == "ON", "slot 6 badge starts ON")

	# Navigate to tile 6 (row 1, col 2) and confirm once
	screen.handle_nav(Vector2i.DOWN)
	screen.handle_nav(Vector2i.RIGHT)
	screen.handle_nav(Vector2i.RIGHT)
	screen.handle_confirm()
	_check(screen.mode_name() == "menu", "confirming AUTOSAVE stays on menu (no subpage)")
	_check(toggled_values.size() == 1 and toggled_values[0] == false,
		"single confirm toggles AUTOSAVE to false exactly once")
	_check(screen._tiles[6]._badge_label.text == "OFF", "slot 6 badge updates to OFF")
	screen.handle_confirm()
	_check(toggled_values.size() == 2 and toggled_values[1] == true,
		"second confirm toggles AUTOSAVE back to true")
	screen.dismiss()
	screen.open({"side_select_available": false})
	_check(screen._tiles[6].title == "SIDE SELECTION",
		"closing career mode restores slot 6 to SIDE SELECTION")
	_check(screen._tiles[6].disabled, "SIDE SELECTION disabled when unavailable")
	host.queue_free()
	await process_frame

	# 5. CareerHub _autosave() vs _save(), double-input guard, and exit modal
	var store := CareerSaveStore.new(_directory)
	var hub_career := CareerFactory.create(catalog, club_id, "Hub Boss", 189, 54321)
	_check(store.save(hub_career), "initial save succeeds")
	CareerSession.career = hub_career
	CareerSession.catalog = catalog
	CareerSession.store = store

	change_scene_to_file(HUB_PATH)
	for _i in 12:
		await process_frame
	var hub := current_scene
	_check(hub != null and hub.name == "CareerHub", "CareerHub scene loads")

	# Open settings in hub, toggle AUTOSAVE OFF via UiNav + simultaneous key event (no double toggle)
	hub.open_settings()
	_check(hub.is_settings_open(), "CareerHub opens SettingsScreen")
	hub._on_nav_moved(Vector2i.DOWN)
	hub._on_nav_moved(Vector2i.RIGHT)
	hub._on_nav_moved(Vector2i.RIGHT)
	var enter_ev := InputEventKey.new()
	enter_ev.keycode = KEY_ENTER
	enter_ev.pressed = true
	hub._input(enter_ev) # must be ignored because not is_capturing()
	hub._on_nav_confirmed()
	_check(hub_career.autosave == false,
		"AUTOSAVE toggled OFF exactly once with _input guard")
	_check(not hub.is_dirty(), "toggling AUTOSAVE calls _save() and clears _dirty")

	# Verify saved on disk with autosave == false
	var loaded_after_toggle := store.load_career(hub_career.id)
	_check(loaded_after_toggle != null and loaded_after_toggle.autosave == false,
		"autosave = false was persisted immediately to disk")

	# Close settings
	hub._on_nav_cancelled()
	_check(not hub.is_settings_open(), "Esc closes SettingsScreen in CareerHub")

	# With autosave == false, _autosave() sets _dirty = true, returns true, does NOT write disk
	var disk_updated_before := loaded_after_toggle.updated_at
	hub_career.data["date"] = "2026-07-02"
	var auto_ok: bool = hub._autosave()
	_check(auto_ok == true, "_autosave() returns true when autosave is OFF")
	_check(hub.is_dirty() == true, "_autosave() marks _dirty = true when OFF")
	var disk_check := store.load_career(hub_career.id)
	_check(disk_check.date != "2026-07-02" and disk_check.updated_at == disk_updated_before,
		"_autosave() with OFF does not write to disk")

	# Transfers _on_changed must also not bypass autosave
	hub.transfers_view._career = hub_career
	hub.transfers_view._on_changed()
	var disk_check2 := store.load_career(hub_career.id)
	_check(disk_check2.date != "2026-07-02",
		"CareerTransfersView._on_changed() does not bypass AUTOSAVE = OFF")

	# Exit when dirty and autosave == false opens UNSAVED CHANGES modal
	hub._exit()
	_check(hub.exit_modal().is_open(), "Esc exit with dirty + autosave OFF opens exit modal")
	_check(ui_nav != null and ui_nav.is_modal(), "exit modal pushes onto UiNav modal stack")
	hub._on_nav_cancelled()
	_check(not hub.exit_modal().is_open(), "Esc cancels exit modal")
	_check(ui_nav != null and not ui_nav.is_modal(), "closing exit modal pops UiNav modal stack")

	# Manual _save() writes to disk and clears _dirty
	_check(hub._save() == true, "manual _save() succeeds")
	_check(not hub.is_dirty(), "manual _save() clears _dirty")
	var disk_check3 := store.load_career(hub_career.id)
	_check(disk_check3.date == "2026-07-02", "manual _save() writes changes to disk")

	# When not dirty and autosave == false, _exit() does NOT open modal (exits cleanly)
	hub._exit()
	_check(not hub.exit_modal().is_open(),
		"Esc exit when not dirty + autosave OFF exits without opening modal")
	for _i in 30:
		await process_frame
	_finish()


func _finish() -> void:
	if not _directory.is_empty():
		_cleanup_dir(_directory)
	if FileAccess.file_exists(TEST_CONFIG):
		DirAccess.remove_absolute(TEST_CONFIG)
	CareerSaveStore.root_override = ""
	CareerSession.clear()
	if failures.is_empty():
		print("== check_career_settings: PASS (0 failures) ==")
		quit(0)
	else:
		print("== check_career_settings: FAIL (%d failures) ==" % failures.size())
		quit(1)
