extends SceneTree

# Ticket 06 headless test (Spec §10 Test 4 — media, kits, music, reload chain).

var _failures := 0
var _reloaded_revisions: Array[int] = []


func _check(cond: bool, msg: String) -> void:
	if not cond:
		_failures += 1
		printerr("FAIL: " + msg)
	else:
		print("PASS: " + msg)


func _write_json(path: String, data: Variant) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	assert(f != null, "open failed: " + path)
	f.store_string(JSON.stringify(data, "\t"))
	f.close()


func _write_text(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	assert(f != null, "open failed: " + path)
	f.store_string(text)
	f.close()


func _write_color_png(path: String, color: Color, w: int = 8, h: int = 8) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(color)
	var err := img.save_png(path)
	assert(err == OK, "save_png failed: " + path)


func _write_minimal_mp3(path: String) -> void:
	# Valid MPEG1 Layer3 128kbps 44100Hz stereo silent frames (417 bytes/frame x 3)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var buf := PackedByteArray()
	for _frame in range(3):
		var frame := PackedByteArray()
		frame.resize(417)
		frame[0] = 0xFF
		frame[1] = 0xFB
		frame[2] = 0x90
		frame[3] = 0x04
		buf.append_array(frame)
	var f := FileAccess.open(path, FileAccess.WRITE)
	assert(f != null, "open failed: " + path)
	f.store_buffer(buf)
	f.close()


func _pixel_close(tex: Texture2D, expected: Color) -> bool:
	if tex == null:
		return false
	var img := tex.get_image()
	if img == null or img.is_empty():
		return false
	var c := img.get_pixel(0, 0)
	return absf(c.r - expected.r) < 0.05 and absf(c.g - expected.g) < 0.05 and absf(c.b - expected.b) < 0.05


func _on_patches_reloaded(rev: int) -> void:
	_reloaded_revisions.append(rev)


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var data_root := OS.get_environment("GPF_DATA_ROOT")
	if data_root.is_empty():
		data_root = ProjectSettings.globalize_path("res://data")

	var tmp_root := OS.get_user_data_dir().path_join("test_patch_t06_%d" % Time.get_ticks_msec())
	PatchStore._remove_dir_recursive(tmp_root)
	DirAccess.make_dir_recursive_absolute(tmp_root)

	# Build overlay with media, kits, music (append mode), and players.tsv (to verify Phase 1 does NOT parse it)
	var ov_dir := tmp_root.path_join("ov_media")
	_write_json(ov_dir.path_join("patch.json"), {
		"id": "ov_media",
		"name": "Media & Kits Overlay",
		"version": "1.0.0",
		"type": "overlay",
		"format_version": 1,
		"music_mode": "append",
	})
	_write_color_png(ov_dir.path_join("tournaments/ES1.png"), Color(1.0, 0.0, 0.0, 1.0))
	_write_color_png(ov_dir.path_join("emblems/131.png"), Color(0.0, 1.0, 0.0, 1.0))
	_write_color_png(ov_dir.path_join("faces/777777.png"), Color(1.0, 1.0, 0.0, 1.0))
	_write_color_png(ov_dir.path_join("kits/131/main.png"), Color(0.0, 0.5, 1.0, 1.0), 16, 16)
	_write_color_png(ov_dir.path_join("kits/888888/main.png"), Color(0.5, 0.0, 1.0, 1.0), 16, 16)
	_write_json(ov_dir.path_join("kits.json"), {
		"teams": {
			"131": {
				"kits": [
					{"id": "main", "shirt": "#123456", "shorts": "#654321", "pattern": "stripes", "pattern_color": "#ABCDEF"}
				]
			}
		}
	})
	_write_text(ov_dir.path_join("players.tsv"), "id\tname\n1\tShould Not Be Parsed In Phase 1\n")
	_write_minimal_mp3(ov_dir.path_join("music/Custom_Artist_-_Patch_Song.mp3"))
	_write_text(ov_dir.path_join("music/broken_empty.mp3"), "")

	_write_json(tmp_root.path_join("load_order.json"), {
		"version": 1,
		"active_database": "builtin:clean",
		"enabled_overlays": ["ov_media"],
		"conflict_resolutions": {"category_order": {}, "items": {}},
	})

	PatchRegistry.set_root_override(tmp_root)
	UiAssets.clear_cache(true)
	KitCatalog.clear_cache()

	# 1. UiMusic Phase 1 check (must NOT trigger players.tsv parse!)
	var ui_music_script := load("res://scripts/ui/ui_music.gd")
	var music_node: Node = ui_music_script.new()
	root.add_child(music_node)
	_check(not PatchRegistry.is_players_ready_sync(),
		"UiMusic._ready() stays in Phase 1 and does NOT parse players.tsv")
	_check(music_node.track_count() >= 1,
		"UiMusic loads external patch .mp3 in append mode (count=%d)" % music_node.track_count())
	var has_patch_song := false
	for tr in music_node._tracks:
		if str((tr as Dictionary).get("title", "")) == "Custom Artist — Patch Song":
			has_patch_song = true
	_check(has_patch_song, "UiMusic parses display_name for patch .mp3 and skips empty broken file")

	# Switch music_mode to replace and verify reload_tracks()
	_write_json(ov_dir.path_join("patch.json"), {
		"id": "ov_media",
		"name": "Media & Kits Overlay",
		"version": "1.0.0",
		"type": "overlay",
		"format_version": 1,
		"music_mode": "replace",
	})
	PatchRegistry.set_root_override(tmp_root)
	music_node.stop_for_reload()
	_check(music_node.track_count() == 0 and music_node._player.stream == null,
		"UiMusic.stop_for_reload() clears tracks and stream")
	music_node.reload_tracks()
	_check(music_node.track_count() == 1 and str(music_node._tracks[0]["title"]) == "Custom Artist — Patch Song",
		"UiMusic.reload_tracks() in replace mode keeps only patch tracks")
	music_node.queue_free()

	# 2. UiAssets layered priority
	var es1_logo := UiAssets.league_logo({"id": "ES1"})
	_check(_pixel_close(es1_logo, Color(1.0, 0.0, 0.0, 1.0)),
		"UiAssets.league_logo prefers overlay tournaments/ES1.png over base raster/tournaments_outline/ES1.png")
	var es1_tourn := UiAssets.tournament_logo("ES1")
	_check(_pixel_close(es1_tourn, Color(1.0, 0.0, 0.0, 1.0)),
		"UiAssets.tournament_logo resolves overlay tournaments/ES1.png")
	var crest_id := UiAssets.team_logo({"id": 131, "career_logo": "raster/teams_emblems/131.png"})
	_check(_pixel_close(crest_id, Color(0.0, 1.0, 0.0, 1.0)),
		"UiAssets.team_logo resolves overlay emblems/131.png via 'id'")
	var crest_pkg := UiAssets.package_crest({"database_id": 131, "career_logo": "raster/teams_emblems/131.png"})
	_check(_pixel_close(crest_pkg, Color(0.0, 1.0, 0.0, 1.0)),
		"UiAssets.package_crest resolves overlay emblems/131.png via 'database_id'")
	var face_tex := UiAssets.player_face(777777)
	_check(_pixel_close(face_tex, Color(1.0, 1.0, 0.0, 1.0)),
		"UiAssets.player_face resolves overlay faces/777777.png")

	# NAT team: without emblem override uses country flag; with explicit emblems/<id>.png uses patch emblem
	var nat_flag := UiAssets.team_logo({"id": 999999, "league_id": "NAT", "country_id": 157})
	_check(nat_flag != null and nat_flag != UiAssets.orange_fallback(),
		"UiAssets keeps country flag priority for NAT team without emblem override")
	_write_color_png(ov_dir.path_join("emblems/999999.png"), Color(0.0, 0.0, 1.0, 1.0))
	PatchRegistry.apply_and_reload({}, true)
	var nat_override := UiAssets.team_logo({"id": 999999, "league_id": "NAT", "country_id": 157})
	_check(_pixel_close(nat_override, Color(0.0, 0.0, 1.0, 1.0)),
		"UiAssets allows explicit emblems/<id>.png override for NAT team")

	# 3. KitCatalog: shared cache key, partial override preservation, auto-load + fallback texture enrichment
	KitCatalog.clear_cache()
	KitCatalog.warm_async(data_root)
	KitCatalog.warm_join()
	var kc := KitCatalog.new()
	var barca_default := kc.default_kit({"id": 131, "tm_id": "131"}, 0)
	_check(str(barca_default.get("shirt", "")).to_upper() == "123456",
		"KitCatalog.new().default_kit auto-loads kits.json and applies patch spec override")
	_check(str(barca_default.get("texture_path", "")).ends_with("kits/131/main.png") \
			and int(barca_default.get("texture_mtime", 0)) > 0,
		"KitCatalog enriches kit dict with texture_path and texture_mtime")
	var barca_kits := kc.kits_for({"id": 131, "tm_id": "131"})
	_check(barca_kits.size() >= 2,
		"Partial patch kits.json preserves remaining kits of club 131 (count=%d)" % barca_kits.size())
	var rm_kits := kc.kits_for({"id": 418, "tm_id": "418"})
	_check(not rm_kits.is_empty() and str((rm_kits[0] as Dictionary).get("shirt", "")).to_upper() != "123456",
		"Partial patch kits.json does not erase other clubs (418)")

	# Fallback default_kits branch (club absent from kits.json) STILL gets PNG texture enrichment
	var unknown_kits := kc.kits_for({"id": 888888, "color1": "#FF0000", "color2": "#0000FF"})
	_check(unknown_kits.size() == 4 \
			and str((unknown_kits[0] as Dictionary).get("texture_path", "")).ends_with("kits/888888/main.png") \
			and int((unknown_kits[0] as Dictionary).get("texture_mtime", 0)) > 0,
		"KitCatalog fallback default_kits branch enriches texture_path and texture_mtime")

	# Verify stale warm_async result is discarded on revision bump
	var rev_before := PatchRegistry.revision()
	KitCatalog._warm_path = "stale_key"
	KitCatalog._warm_revision = rev_before - 1
	KitCatalog._warm_teams = {"1": {"kits": []}}
	var dummy_kc := KitCatalog.new()
	dummy_kc._warm_finish()
	_check(not KitCatalog._file_cache.has("stale_key"),
		"KitCatalog._warm_finish discards stale revision result")

	# 4. apply_and_reload(..., clear_shell_state) + signal + active_database_name
	_check(PatchRegistry.active_database_name() == "Built-in Clean Base",
		"PatchRegistry.active_database_name() returns 'Built-in Clean Base'")
	PatchRegistry.shared().patches_reloaded.connect(_on_patches_reloaded)
	ShellState.set_controllers([{"side": "home", "kind": "gamepad", "device": 2, "name": "Pad"}])
	ShellState.set_teams({"id": 131, "name": "A"}, {"id": 418, "name": "B"})
	var ok_keep := PatchRegistry.apply_and_reload({}, false)
	_check(ok_keep and not ShellState.has_selection() and ShellState.controllers_configured \
			and int((ShellState.controllers[0] as Dictionary).get("device", -1)) == 2,
		"apply_and_reload(..., false) clears teams/kits/package but preserves ShellState.controllers")
	var ok_clear := PatchRegistry.apply_and_reload({}, true)
	_check(ok_clear and not ShellState.controllers_configured,
		"apply_and_reload(..., true) clears full ShellState including controllers")
	_check(_reloaded_revisions.size() == 2 and _reloaded_revisions[1] > _reloaded_revisions[0],
		"apply_and_reload increments revision and emits patches_reloaded signal")

	# Cleanup
	PatchRegistry.shared().patches_reloaded.disconnect(_on_patches_reloaded)
	PatchRegistry.set_root_override("")
	UiAssets.clear_cache(true)
	KitCatalog.clear_cache()
	PatchStore._remove_dir_recursive(tmp_root)

	print("=== Ticket 06 media & kits: %d failure(s) ===" % _failures)
	quit(0 if _failures == 0 else 1)
