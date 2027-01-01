extends SceneTree
# Headless verification for Ticket 02: PatchStore, PatchConflicts, PatchRegistry,
# and NetworkMatchAssets v1 stub (Spec §4.1-§4.5, §9, §10 Test 1).

const MINIMAL_SQLITE_ZLIB_B64 := "eNrt2s9K40AcwPEZY1p3pUZhISxFOuBFQYXiC2yVIGL3X83BHqREO0ohTd0mRffYq+/g0dfwkbx487SZMWu3B9l7+H6YJJNJ8vtN5vYLOfnZHmRaXY7GwyhTe2JVSCm+KCWEcPOtImYWi+0vKf7PFbt3n2revXBXToX34K17ycpj3gUAAAAAlETfrfr1upw2sug81tdx9FuP0+JQOegErTBQYWu/HahiUG0O+uroWxgcBh31o3P0tdXpquOgu60yHQ17s4vbKomGWoXBabh1tlj1fV9OP9ss5sbU7ty5DHbo/fixjq4m2mQwMf8N/32hYl7ixkZ/vS0tDs5chmLQ5jBPzieYBdxxKn6rLsUg6evb9Fecl969aJKN7HmviNJrFh1TbC+ZxezKqt9oyKm0E7kYTZJsPNDpW2dhbjJvw++/8mxGNVPIe88ibwAAAAAAoDyWpSPWQ51mcZT0X+v/J5E3AAAAAABQCqvSWdsIm6b4V237k8FHW/+/iLwBAAAAAIDScZ21D2GzZj8LsBoAAAAAAJQZ9T8AAAAAAOX3B9pBmjY="

var failures: Array[String] = []
var _tmp_root := ""


func _init() -> void:
	call_deferred("_run")


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		failures.append(msg)
		print("  FAIL: ", msg)


func _write_text(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	assert(f != null, "failed to open for write: " + path)
	f.store_string(text)
	f.close()


func _write_bytes(path: String, bytes: PackedByteArray) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	assert(f != null, "failed to open for write: " + path)
	f.store_buffer(bytes)
	f.close()


func _write_json(path: String, data: Dictionary) -> void:
	_write_text(path, JSON.stringify(data, "\t"))


func _write_dummy_png(path: String) -> void:
	# Valid 1x1 transparent PNG bytes.
	var img := Image.create(1, 1, false, Image.FORMAT_RGBA8)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	img.save_png(path)


func _minimal_sqlite_bytes() -> PackedByteArray:
	var z := Marshalls.base64_to_raw(MINIMAL_SQLITE_ZLIB_B64)
	return z.decompress(24576, FileAccess.COMPRESSION_DEFLATE)


func _run() -> void:
	_tmp_root = OS.get_temp_dir().path_join("of_patch_test_%d" % Time.get_ticks_usec()).simplify_path()
	DirAccess.make_dir_recursive_absolute(_tmp_root)

	_test_stub_network_match_assets()
	_test_store_cleanup_and_hash()
	_test_validation_and_multi_root_duplicates()
	_test_broken_db_fallback_and_valid_db()
	_test_conflicts_transitivity_and_merging()
	_test_layered_media_and_music_and_kits()
	await _test_two_phase_players_and_perf_124k()
	_test_apply_and_reload_and_dangling_cleanup()
	_test_tournament_names_canonical_and_overlays()

	# Clean up temp root
	PatchRegistry.set_root_override("")
	PatchStore._remove_dir_recursive(_tmp_root)

	print("----------------------------------------")
	if failures.is_empty():
		print("PASS: check_patch_registry (0 failures)")
		quit(0)
	else:
		print("FAIL: check_patch_registry (%d failures):" % failures.size())
		for f in failures:
			print("  - ", f)
		quit(1)


func _test_stub_network_match_assets() -> void:
	print("[1] NetworkMatchAssets v1 stub")
	_check(not NetworkMatchAssets.is_active(), "NetworkMatchAssets.is_active() is false in v1")
	_check(not NetworkMatchAssets.install({}), "NetworkMatchAssets.install() returns false in v1")
	NetworkMatchAssets.clear()
	_check(NetworkMatchAssets.team_crest(131) == null, "team_crest returns null")
	_check(NetworkMatchAssets.tournament_logo("ES1") == null, "tournament_logo returns null")
	_check(NetworkMatchAssets.player_face(342229) == null, "player_face returns null")
	_check(NetworkMatchAssets.kit_texture(131, "main") == null, "kit_texture returns null")


func _test_store_cleanup_and_hash() -> void:
	print("[2] PatchStore cleanup_temp_dirs & compute_file_hash16")
	var local_dir := _tmp_root.path_join("t_cleanup")
	DirAccess.make_dir_recursive_absolute(local_dir.path_join(".tmp_abandoned_123"))
	_write_text(local_dir.path_join(".tmp_abandoned_123/file.txt"), "junk")
	DirAccess.make_dir_recursive_absolute(local_dir.path_join(".bak_restored_pack_999"))
	_write_text(local_dir.path_join(".bak_restored_pack_999/patch.json"), "{}")

	PatchStore.cleanup_temp_dirs(local_dir)
	_check(not DirAccess.dir_exists_absolute(local_dir.path_join(".tmp_abandoned_123")),
		"orphaned .tmp_* directory removed")
	_check(DirAccess.dir_exists_absolute(local_dir.path_join("restored_pack")),
		"orphaned .bak_<target>_<ticks> restored when target missing")

	var sample_file := local_dir.path_join("hash_target.bin")
	_write_text(sample_file, "openfootball_hash_payload")
	var cache_path := local_dir.path_join("hash_cache.json")
	var h1 := PatchStore.compute_file_hash16(sample_file, cache_path)
	var h2 := PatchStore.compute_file_hash16(sample_file, cache_path)
	_check(h1.length() == 16 and h1 == h1.to_lower(), "hash16 is 16 lowercase hex chars: " + h1)
	_check(h1 == h2, "hash16 cache returns identical digest")
	_check(FileAccess.file_exists(cache_path), "hash_cache.json written")


func _test_validation_and_multi_root_duplicates() -> void:
	print("[3] Multi-root scanning, manifest validation, and duplicate resolution")
	var local_dir := _tmp_root.path_join("t_scan/local")
	var workshop_dir := _tmp_root.path_join("t_scan/workshop")

	# Valid overlay in workshop (v2.0.0) and same ID in local (v1.0.0) -> local MUST win
	_write_json(workshop_dir.path_join("ws_shared/patch.json"), {
		"format_version": 1, "id": "shared.pack", "name": "Workshop Shared",
		"version": "2.0.0", "type": "overlay",
	})
	_write_json(local_dir.path_join("loc_shared/patch.json"), {
		"format_version": 1, "id": "shared.pack", "name": "Local Shared",
		"version": "1.0.0", "type": "overlay",
	})

	# Duplicate ID within the SAME root: 1.10.0 beats 1.2.0 (natural semver compare)
	_write_json(local_dir.path_join("dup_a/patch.json"), {
		"format_version": 1, "id": "same.root.ver", "name": "Older",
		"version": "1.2.0", "type": "overlay",
	})
	_write_json(local_dir.path_join("dup_b/patch.json"), {
		"format_version": 1, "id": "same.root.ver", "name": "Newer",
		"version": "1.10.0", "type": "overlay",
	})

	# Duplicate ID within SAME root with EQUAL version -> lexicographically last folder wins
	_write_json(local_dir.path_join("tie_a/patch.json"), {
		"format_version": 1, "id": "same.root.tie", "name": "Tie A",
		"version": "1.0.0", "type": "overlay",
	})
	_write_json(local_dir.path_join("tie_z/patch.json"), {
		"format_version": 1, "id": "same.root.tie", "name": "Tie Z",
		"version": "1.0.0", "type": "overlay",
	})

	# Broken patches: invalid JSON, unsupported format_version, invalid id regex, invalid music_mode
	_write_text(local_dir.path_join("bad_json/patch.json"), "{broken json")
	_write_json(local_dir.path_join("bad_fmt/patch.json"), {
		"format_version": 99, "id": "bad.fmt", "name": "Future", "type": "overlay",
	})
	_write_json(local_dir.path_join("bad_id/patch.json"), {
		"format_version": 1, "id": "UPPER_BAD!", "name": "BadId", "type": "overlay",
	})
	_write_json(local_dir.path_join("bad_music/patch.json"), {
		"format_version": 1, "id": "bad.music", "name": "BadMusic",
		"type": "overlay", "music_mode": "shuffle",
	})

	PatchRegistry.set_root_override(local_dir)
	PatchRegistry.add_source_root("workshop", workshop_dir, true)
	PatchRegistry.ensure_manifest_ready()

	var by_id := PatchRegistry.patches_by_id()
	_check(str((by_id["shared.pack"] as Dictionary)["source_id"]) == "local",
		"local root beats non-local workshop root on duplicate id")
	_check(str((by_id["same.root.ver"] as Dictionary)["version"]) == "1.10.0",
		"higher semver 1.10.0 beats 1.2.0 within same root")
	_check(str((by_id["same.root.tie"] as Dictionary)["path"]).get_file() == "tie_z",
		"lexicographically last folder wins on equal version within same root")

	var dup_warnings := 0
	var error_count := 0
	for p in PatchRegistry.all_patches():
		if not str(p.get("duplicate_warning", "")).is_empty():
			dup_warnings += 1
		if str(p.get("status", "")) == "error":
			error_count += 1
	_check(dup_warnings == 3, "all 3 losing duplicates carry duplicate_warning (got %d)" % dup_warnings)
	_check(error_count == 4, "all 4 malformed patches isolated with status='error' (got %d)" % error_count)


func _test_broken_db_fallback_and_valid_db() -> void:
	print("[4] Broken DB fallback to builtin:clean + valid DB routing & kits bottom layer")
	var local_dir := _tmp_root.path_join("t_db/local")

	# Broken DB pack (corrupt sqlite file)
	_write_json(local_dir.path_join("bad_db/patch.json"), {
		"format_version": 1, "id": "db.broken", "name": "Broken DB",
		"version": "1.0.0", "type": "database",
	})
	_write_text(local_dir.path_join("bad_db/database/open_football.sqlite"), "not a sqlite file")

	# Valid DB pack with custom competitions.json & root kits.json
	_write_json(local_dir.path_join("good_db/patch.json"), {
		"format_version": 1, "id": "db.retro_2006", "name": "Retro 2006",
		"version": "1.0.0", "type": "database",
	})
	_write_bytes(local_dir.path_join("good_db/database/open_football.sqlite"), _minimal_sqlite_bytes())
	_write_json(local_dir.path_join("good_db/database/data/competitions.json"), {"competitions": {}})
	_write_json(local_dir.path_join("good_db/kits.json"), {
		"version": 1,
		"teams": {
			"131": {
				"kits": [
					{"id": "main", "shirt": "112233", "shorts": "112233", "socks": "112233"},
				],
			},
		},
	})

	# Select broken DB in load_order.json -> must fall back to builtin:clean
	PatchStore.save_order(local_dir.path_join("load_order.json"), {
		"active_database": "db.broken",
		"enabled_overlays": [],
		"conflict_resolutions": {"category_order": {}, "items": {}},
	})
	PatchRegistry.set_root_override(local_dir)
	PatchRegistry.ensure_manifest_ready()
	_check(PatchRegistry.active_database_id() == "builtin:clean",
		"broken active DB falls back to builtin:clean")
	_check(not PatchRegistry.fallback_warning().is_empty(),
		"fallback_warning populated on broken DB")
	_check(not PatchRegistry.has_database("db.broken"), "has_database('db.broken') is false")
	_check(PatchRegistry.has_database("db.retro_2006"), "has_database('db.retro_2006') is true")

	# Switch to valid DB pack
	PatchRegistry.apply_and_reload({"active_database": "db.retro_2006", "enabled_overlays": []})
	_check(PatchRegistry.active_database_id() == "db.retro_2006", "valid DB pack activates")
	_check(PatchRegistry.active_database_hash().length() == 16,
		"active_database_hash returns 16 hex chars: " + PatchRegistry.active_database_hash())
	var paths := PatchRegistry.active_database_paths("res://data")
	_check(paths.has("sqlite") and paths.has("eligibility") and paths.has("manifest") and not paths.has("kits"),
		"active_database_paths returns {sqlite, eligibility, manifest} without kits key")
	_check(str(paths["sqlite"]).ends_with("good_db/database/open_football.sqlite"),
		"active_database_paths points to active DB pack sqlite")
	_check(PatchRegistry.resolve_data_json("competitions.json").ends_with("good_db/database/data/competitions.json"),
		"resolve_data_json routes overridden JSON to active DB pack")
	_check(PatchRegistry.resolve_data_json("league_pyramids.json") == "res://assets/data/league_pyramids.json",
		"resolve_data_json falls back to res://assets/data/ for non-overridden JSON")
	var kit_specs := PatchRegistry.kit_spec_overrides()
	_check(kit_specs.has(131) and (kit_specs[131] as Dictionary).has("main"),
		"<db_pack>/kits.json loaded into kit_spec_overrides() as bottom cosmetic layer")


func _test_conflicts_transitivity_and_merging() -> void:
	print("[5] Strictly transitive 3-overlay conflicts, field merging, and kits_spec vs kits_texture")
	var local_dir := _tmp_root.path_join("t_conf/local")

	# Three overlays: patch.a (idx 0 = highest), patch.b (idx 1), patch.c (idx 2 = lowest)
	_write_json(local_dir.path_join("a/patch.json"), {
		"format_version": 1, "id": "patch.a", "name": "Patch A", "version": "1.0.0", "type": "overlay",
	})
	_write_json(local_dir.path_join("b/patch.json"), {
		"format_version": 1, "id": "patch.b", "name": "Patch B", "version": "1.0.0", "type": "overlay",
	})
	_write_json(local_dir.path_join("c/patch.json"), {
		"format_version": 1, "id": "patch.c", "name": "Patch C", "version": "1.0.0", "type": "overlay",
	})

	# Non-overlapping team fields on 131: A sets name + color1 ("a50044"), B sets stadium_name, C sets color2
	# Overlapping team field on 418: A, B, C all set name
	_write_json(local_dir.path_join("a/teams.json"), {
		"version": 1,
		"teams": {
			"131": {"name": "FC Barcelona", "color1": "a50044"},
			"418": {"name": "Real Madrid A", "shortname": "RMA"},
		},
	})
	_write_json(local_dir.path_join("b/teams.json"), {
		"version": 1,
		"teams": {
			"131": {"stadium_name": "Camp Nou"},
			"418": {"name": "Real Madrid B", "stadium_name": "Bernabeu B"},
		},
	})
	_write_json(local_dir.path_join("c/teams.json"), {
		"version": 1,
		"teams": {
			"131": {"color2": "#004d98"},
			"418": {"name": "Real Madrid C"},
		},
	})

	# Tournaments with continental aliases (UCL -> CL, CAF:champions_league -> CAF_CL) + confederations
	_write_json(local_dir.path_join("a/tournaments.json"), {
		"version": 1,
		"tournaments": {"UCL": {"name": "UEFA Champions League"}},
		"confederations": {"UEFA": "UEFA"},
	})
	_write_json(local_dir.path_join("b/tournaments.json"), {
		"version": 1,
		"tournaments": {"CL": {"short_name": "UCL"}, "CAF:champions_league": {"name": "CAF CL"}},
	})

	# Kits spec vs texture independence:
	# A gives kits.json for 131:main + 131:white; B gives kits/131/main.png (texture only!)
	# C gives kits.json for 131:main only -> conflict ONLY on kits_spec:131:main (NOT 131:white, NOT kits_texture!)
	_write_json(local_dir.path_join("a/kits.json"), {
		"version": 1,
		"teams": {"131": {"kits": [
			{"id": "main", "shirt": "A50044"},
			{"id": "white", "shirt": "FFFFFF"},
		]}},
	})
	_write_dummy_png(local_dir.path_join("b/kits/131/main.png"))
	_write_json(local_dir.path_join("c/kits.json"), {
		"version": 1,
		"teams": {"131": {"kits": [
			{"id": "main", "shirt": "004D98"},
		]}},
	})

	# Emblems conflict across all 3 overlays on team 131
	_write_dummy_png(local_dir.path_join("a/emblems/131.png"))
	_write_dummy_png(local_dir.path_join("b/emblems/131.png"))
	_write_dummy_png(local_dir.path_join("c/emblems/131.png"))

	var enabled: Array[String] = ["patch.a", "patch.b", "patch.c"]
	var resolutions := {
		"category_order": {
			"teams": ["patch.c", "patch.b", "patch.a"],
			"emblems": ["patch.b", "patch.c", "patch.a"],
		},
		"items": {
			"emblems:131": "patch.c",
		},
	}

	# Test strict transitivity and merge_priority[-1] == resolve_winner
	var cands: Array[String] = ["patch.a", "patch.b", "patch.c"]
	var w_emblem := PatchConflicts.resolve_winner("emblems", "131", cands, enabled, resolutions)
	var m_emblem := PatchConflicts.merge_priority("emblems", "131", cands, enabled, resolutions)
	_check(w_emblem == "patch.c" and m_emblem[2] == "patch.c" and m_emblem[1] == "patch.b" and m_emblem[0] == "patch.a",
		"items pin beats category_order beats enabled_overlays (emblems:131 -> C > B > A)")

	var w_emblem_other := PatchConflicts.resolve_winner("emblems", "418", cands, enabled, resolutions)
	_check(w_emblem_other == "patch.b",
		"category_order beats enabled_overlays when no item pin (emblems:418 -> B)")

	var w_kits := PatchConflicts.resolve_winner("kits_spec", "131:main", ["patch.a", "patch.c"] as Array[String], enabled, resolutions)
	_check(w_kits == "patch.a",
		"enabled_overlays TOP->BOTTOM decides when no category_order/item pin (kits_spec -> A)")

	# Load into PatchRegistry and verify compute() & actual merged outputs
	PatchStore.save_order(local_dir.path_join("load_order.json"), {
		"active_database": "builtin:clean",
		"enabled_overlays": enabled,
		"conflict_resolutions": resolutions,
	})
	PatchRegistry.set_root_override(local_dir)
	PatchRegistry.ensure_manifest_ready()

	var report := PatchConflicts.compute(PatchRegistry.patches_by_id(), enabled, resolutions)
	var team_conflicts: Dictionary = (report["categories"]["teams"] as Dictionary)["items"]
	_check(not team_conflicts.has("131"), "non-overlapping team fields on 131 produce NO conflict")
	_check(team_conflicts.has("418") and str((team_conflicts["418"] as Dictionary)["winner"]) == "patch.c",
		"overlapping team.name on 418 produces conflict won by category_order winner patch.c")

	var tourn_conflicts: Dictionary = (report["categories"]["tournaments"] as Dictionary)["items"]
	_check(tourn_conflicts.is_empty(),
		"non-overlapping tournament fields (name in A vs short_name in B on UCL/CL) produce NO conflict")

	var ks_conflicts: Dictionary = (report["categories"]["kits_spec"] as Dictionary)["items"]
	var kt_conflicts: Dictionary = (report["categories"]["kits_texture"] as Dictionary)["items"]
	_check(ks_conflicts.size() == 1 and ks_conflicts.has("131:main"),
		"kits_spec conflicts ONLY on 131:main (131:white merges cleanly)")
	_check(kt_conflicts.is_empty(),
		"kits_texture is independent from kits_spec (0 texture conflicts)")

	# Verify merged data in PatchRegistry
	var t131 := PatchRegistry.team_overlay(131)
	_check(str(t131.get("name", "")) == "FC Barcelona"
		and str(t131.get("stadium_name", "")) == "Camp Nou"
		and str(t131.get("color1", "")) == "#A50044"
		and str(t131.get("color2", "")) == "#004D98",
		"team 131 merges all non-overlapping fields & normalizes hex colors to #RRGGBB")

	var t418 := PatchRegistry.team_overlay(418)
	_check(str(t418.get("name", "")) == "Real Madrid C"
		and str(t418.get("shortname", "")) == "RMA"
		and str(t418.get("stadium_name", "")) == "Bernabeu B",
		"team 418 honors category_order for conflicting 'name' while keeping non-overlapping fields")

	var tourns := PatchRegistry.tournament_overrides()
	_check(tourns.has("CL")
		and str((tourns["CL"] as Dictionary).get("name", "")) == "UEFA Champions League"
		and str((tourns["CL"] as Dictionary).get("short_name", "")) == "UCL",
		"tournament alias UCL merges cleanly with CL across overlays")
	_check(tourns.has("CAF_CL") and str((tourns["CAF_CL"] as Dictionary).get("name", "")) == "CAF CL",
		"CAF:champions_league normalized to canonical CAF_CL")
	_check(str(PatchRegistry.confederation_overrides().get("UEFA", "")) == "UEFA",
		"confederation_overrides loaded from tournaments.json")

	var k131: Dictionary = PatchRegistry.kit_spec_overrides().get(131, {})
	_check(k131.has("main") and str((k131["main"] as Dictionary).get("shirt", "")) == "A50044" and k131.has("white"),
		"kits_spec merges per-kit (winner A for main, A's white preserved)")
	var ktex := PatchRegistry.resolve_kit_texture(131, "main")
	_check(str(ktex.get("path", "")).ends_with("b/kits/131/main.png") and int(ktex.get("mtime", 0)) > 0,
		"kits_texture resolves PNG from B alongside kits_spec from A")


func _test_layered_media_and_music_and_kits() -> void:
	print("[6] Layered resolve_media (tournament_logos _outline vs normal) and music replace/append")
	var local_dir := _tmp_root.path_join("t_media/local")

	# Top overlay: has tournaments/ES1.png (NO _outline), tournaments/GB1_outline.png + GB1.png, music replace
	_write_json(local_dir.path_join("top/patch.json"), {
		"format_version": 1, "id": "media.top", "name": "Top Media",
		"version": "1.0.0", "type": "overlay", "music_mode": "replace",
	})
	_write_dummy_png(local_dir.path_join("top/tournaments/ES1.png"))
	_write_dummy_png(local_dir.path_join("top/tournaments/GB1.png"))
	_write_dummy_png(local_dir.path_join("top/tournaments/GB1_outline.png"))
	_write_text(local_dir.path_join("top/emblems/131.jpg"), "not a png")
	_write_text(local_dir.path_join("top/music/01_top.mp3"), "mp3")

	# Lower overlay: has tournaments/ES1_outline.png, emblems/131.png, music replace
	_write_json(local_dir.path_join("bot/patch.json"), {
		"format_version": 1, "id": "media.bot", "name": "Bottom Media",
		"version": "1.0.0", "type": "overlay", "music_mode": "replace",
	})
	_write_dummy_png(local_dir.path_join("bot/tournaments/ES1_outline.png"))
	_write_dummy_png(local_dir.path_join("bot/emblems/131.png"))
	_write_text(local_dir.path_join("bot/music/01_bot.mp3"), "mp3")

	# Append overlay: music_mode = append
	_write_json(local_dir.path_join("app/patch.json"), {
		"format_version": 1, "id": "media.app", "name": "Append Music",
		"version": "1.0.0", "type": "overlay", "music_mode": "append",
	})
	_write_text(local_dir.path_join("app/music/02_bonus.mp3"), "mp3")

	var enabled: Array[String] = ["media.top", "media.bot", "media.app"]
	PatchStore.save_order(local_dir.path_join("load_order.json"), {
		"active_database": "builtin:clean",
		"enabled_overlays": enabled,
		"conflict_resolutions": {"category_order": {}, "items": {}},
	})
	PatchRegistry.set_root_override(local_dir)
	PatchRegistry.ensure_manifest_ready()

	# Critical spec check: top overlay's ES1.png MUST beat lower layer's ES1_outline.png even when prefer_outline=true!
	var es1 := PatchRegistry.resolve_media("tournament_logos", "ES1", true)
	_check(es1.ends_with("top/tournaments/ES1.png"),
		"layered resolve_media: top ES1.png beats lower ES1_outline.png (got: %s)" % es1)

	# Within same layer, _outline.png is preferred over .png when prefer_outline=true
	var gb1_out := PatchRegistry.resolve_media("tournament_logos", "GB1", true)
	var gb1_norm := PatchRegistry.resolve_media("tournament_logos", "GB1", false)
	_check(gb1_out.ends_with("top/tournaments/GB1_outline.png"),
		"same layer prefers _outline.png when prefer_outline=true")
	_check(gb1_norm.ends_with("top/tournaments/GB1.png"),
		"same layer prefers .png when prefer_outline=false")

	# Strictly .png: top/emblems/131.jpg is ignored, resolves bot/emblems/131.png
	var emb131 := PatchRegistry.resolve_media("emblems", "131")
	_check(emb131.ends_with("bot/emblems/131.png"),
		"media resolver strictly uses .png and ignores .jpg")

	# Music conflict & active_music_sources
	var conf := PatchConflicts.compute(PatchRegistry.patches_by_id(), enabled, {})
	_check((conf["categories"]["music"] as Dictionary)["count"] == 1,
		"two replace music packs register 1 music conflict")
	var mus := PatchRegistry.active_music_sources()
	var mpaths: Array = mus["paths"]
	_check(bool(mus["replace_base"]) == true and mpaths.size() == 2
		and str(mpaths[0]).ends_with("top/music/01_top.mp3")
		and str(mpaths[1]).ends_with("app/music/02_bonus.mp3"),
		"active_music_sources uses winning replace pack + append pack")


func _test_two_phase_players_and_perf_124k() -> void:
	print("[7] Two-phase init + 124,417-row players.tsv in CareerJob (< 300 ms budget)")
	var local_dir := _tmp_root.path_join("t_players/local")
	_write_json(local_dir.path_join("mega/patch.json"), {
		"format_version": 1, "id": "mega.players", "name": "Mega Players",
		"version": "1.0.0", "type": "overlay",
	})

	# Generate 124,417-row players.tsv with UTF-8 BOM, CRLF, comments, invalid lines, mononyms, and stars
	var lines := PackedStringArray()
	lines.resize(124423)
	lines[0] = "\uFEFF# Comment header"
	lines[1] = "id\tname\tfirstname\tlastname\tbirth_date"
	lines[2] = "bad_id\tIgnored\tIgn\tOred\t2000-01-01"
	lines[3] = "683840\tPedri\t\t\t2002-11-25" # mononym auto-derivation
	lines[4] = "342229\tKylian Mbappé\t\t\t1998-12-20" # full name auto-derivation
	lines[5] = "418560\t\tErling\tHaaland\tbad-date" # invalid birth_date ignored, name rebuilt
	for i in range(6, 124423):
		var pid := 1000000 + i
		lines[i] = "%d\tPlayer %d\tPlayer\tName%d\t1999-05-15" % [pid, i, i]
	_write_text(local_dir.path_join("mega/players.tsv"), "\r\n".join(lines))

	# players.json overrides players.tsv for player 342229
	_write_json(local_dir.path_join("mega/players.json"), {
		"version": 1,
		"players": {
			"342229": {"name": "Kylian Mbappé-Lottin", "birth_date": "1998-12-21"},
		},
	})

	PatchStore.save_order(local_dir.path_join("load_order.json"), {
		"active_database": "builtin:clean",
		"enabled_overlays": ["mega.players"],
		"conflict_resolutions": {"category_order": {}, "items": {}},
	})
	PatchRegistry.set_root_override(local_dir)

	# Phase 1 MUST NOT parse players.tsv
	var t0 := Time.get_ticks_msec()
	PatchRegistry.ensure_manifest_ready()
	var phase1_ms := Time.get_ticks_msec() - t0
	_check(not PatchRegistry.is_players_ready_sync(),
		"Phase 1 ensure_manifest_ready() does NOT load players.tsv (took %d ms)" % phase1_ms)

	# Phase 2 async CareerJob
	var t1 := Time.get_ticks_msec()
	PatchRegistry.start_background_players_load()
	while not PatchRegistry.is_players_load_done():
		await process_frame
	PatchRegistry.finish_background_players_load()
	var phase2_ms := Time.get_ticks_msec() - t1
	print("  info: 124k players.tsv CareerJob elapsed = %d ms" % phase2_ms)
	_check(phase2_ms < 300, "124k players.tsv CareerJob finishes within < 300 ms (got %d ms)" % phase2_ms)

	var p_pedri := PatchRegistry.player_overlay(683840)
	_check(p_pedri.size() == 4 and p_pedri[0] == "Pedri" and p_pedri[1] == "" and p_pedri[2] == "Pedri" and p_pedri[3] == "2002-11-25",
		"mononym 'Pedri' auto-derives firstname='', lastname='Pedri'")

	var p_mbappe := PatchRegistry.player_overlay(342229)
	_check(p_mbappe.size() == 4 and p_mbappe[0] == "Kylian Mbappé-Lottin" and p_mbappe[3] == "1998-12-21",
		"players.json overlays players.tsv per field")

	var p_haaland := PatchRegistry.player_overlay(418560)
	_check(p_haaland.size() == 4 and p_haaland[0] == "Erling Haaland" and p_haaland[3] == "",
		"invalid birth_date ignored while name rebuilt from firstname+lastname")

	_check(PatchRegistry.has_player_name_overrides() and PatchRegistry.iter_player_name_overrides().size() == 124420,
		"all 124,420 valid player rows indexed (got %d)" % PatchRegistry.iter_player_name_overrides().size())
	_check(PatchRegistry.has_player_birth_date_overrides() and PatchRegistry.iter_player_birth_date_overrides().size() == 124419,
		"124,419 valid birth_dates indexed (1 invalid skipped)")


func _test_apply_and_reload_and_dangling_cleanup() -> void:
	print("[8] apply_and_reload(), patches_reloaded signal, and dangling reference cleanup")
	var local_dir := _tmp_root.path_join("t_reload/local")
	_write_json(local_dir.path_join("p1/patch.json"), {
		"format_version": 1, "id": "pack.one", "name": "Pack One",
		"version": "1.0.0", "type": "overlay",
	})
	PatchRegistry.set_root_override(local_dir)
	PatchRegistry.ensure_manifest_ready()

	var received := []
	var cb := func(rev: int) -> void:
		received.append(rev)
	PatchRegistry.shared().patches_reloaded.connect(cb)

	var prev_rev := PatchRegistry.revision()
	var ok := PatchRegistry.apply_and_reload({
		"active_database": "builtin:clean",
		"enabled_overlays": ["pack.one", "deleted.ghost"],
		"conflict_resolutions": {
			"category_order": {"emblems": ["pack.one", "deleted.ghost"]},
			"items": {"emblems:1": "deleted.ghost", "emblems:2": "pack.one"},
		},
	})
	PatchRegistry.shared().patches_reloaded.disconnect(cb)

	_check(ok, "apply_and_reload returns true")
	_check(PatchRegistry.revision() == prev_rev + 1, "revision incremented monotonically")
	_check(received.size() == 1 and int(received[0]) == PatchRegistry.revision(),
		"patches_reloaded signal emitted with new revision")

	var saved := PatchStore.load_order(local_dir.path_join("load_order.json"))
	var saved_enabled: Array = saved["enabled_overlays"]
	var saved_cat: Array = (saved["conflict_resolutions"]["category_order"] as Dictionary).get("emblems", [])
	var saved_items: Dictionary = saved["conflict_resolutions"]["items"]
	_check(saved_enabled.size() == 1 and saved_enabled[0] == "pack.one",
		"dangling deleted.ghost stripped from saved enabled_overlays")
	_check(saved_cat.size() == 1 and saved_cat[0] == "pack.one",
		"dangling deleted.ghost stripped from saved category_order")
	_check(not saved_items.has("emblems:1") and str(saved_items.get("emblems:2", "")) == "pack.one",
		"dangling deleted.ghost stripped from saved items while valid pin preserved")


func _test_tournament_names_canonical_and_overlays() -> void:
	print("[9] TournamentNames canonical IDs, aliases, confederation_label, and live overlays")
	var local_dir := _tmp_root.path_join("t_tnames/local")
	DirAccess.make_dir_recursive_absolute(local_dir)
	PatchRegistry.set_root_override(local_dir)
	PatchRegistry.ensure_manifest_ready()
	TournamentNames.reload()

	# All 14 canonical continental defaults & alias normalization
	_check(TournamentNames.canonical_id("UCL") == "CL"
		and TournamentNames.canonical_id("UEFA:EL") == "EL"
		and TournamentNames.canonical_id("UECL") == "UCOL"
		and TournamentNames.canonical_id("CONMEBOL:CLI") == "CLI"
		and TournamentNames.canonical_id("libertadores") == "CLI"
		and TournamentNames.canonical_id("sudamericana") == "CS"
		and TournamentNames.canonical_id("champions_cup") == "CCL"
		and TournamentNames.canonical_id("acl_elite") == "ACLE"
		and TournamentNames.canonical_id("acl_two") == "ACL2"
		and TournamentNames.canonical_id("afc_challenge_league") == "AFCP"
		and TournamentNames.canonical_id("champions_league", "CAF") == "CAF_CL"
		and TournamentNames.canonical_id("champions_league", "OFC") == "OFC_CL"
		and TournamentNames.canonical_id("confederation_cup", "CAF") == "CAF_CC",
		"TournamentNames.canonical_id normalizes all 14 continental IDs & CAF/OFC collision")
	_check(TournamentNames.canonical_id("ES1") == "ES1" and TournamentNames.canonical_id("FAC") == "FAC",
		"leagues and domestic cups pass through canonical_id unchanged")

	_check(TournamentNames.label("CL") == "Champions Cup"
		and TournamentNames.short_label("CL") == "CC"
		and TournamentNames.label("EL") == "Europa Cup"
		and TournamentNames.label("UCOL") == "Conference Cup"
		and TournamentNames.label("ESC") == "Euro Super Cup"
		and TournamentNames.label("champions_league", "", "CAF") == "Africa Cup"
		and TournamentNames.label("champions_league", "", "OFC") == "Oceania Cup",
		"clean base TournamentNames defaults match spec §3.4")

	_check(TournamentNames.confederation_label("UEFA") == "EUROPE"
		and TournamentNames.confederation_label("conmebol") == "SOUTH AMERICA"
		and TournamentNames.confederation_label("CONCACAF") == "NORTH AMERICA"
		and TournamentNames.confederation_label("AFC") == "ASIA"
		and TournamentNames.confederation_label("CAF") == "AFRICA"
		and TournamentNames.confederation_label("OFC") == "OCEANIA"
		and TournamentNames.confederation_label("Spain") == "Spain",
		"confederation_label maps 6 codes to clean regions and preserves country names")

	# Activate overlay overriding tournaments + confederations
	_write_json(local_dir.path_join("real/patch.json"), {
		"format_version": 1, "id": "real.names", "name": "Real Names",
		"version": "1.0.0", "type": "overlay",
	})
	_write_json(local_dir.path_join("real/tournaments.json"), {
		"version": 1,
		"tournaments": {
			"CL": {"name": "UEFA Champions League", "short_name": "UCL"},
			"FAC": {"name": "FA Cup"},
			"CAF_CL": {"name": "CAF Champions League", "short_name": "CAF CL"},
		},
		"confederations": {"UEFA": "UEFA"},
	})
	PatchRegistry.apply_and_reload({"active_database": "builtin:clean", "enabled_overlays": ["real.names"]})
	_check(TournamentNames.label("UCL") == "UEFA Champions League"
		and TournamentNames.short_label("CL") == "UCL"
		and TournamentNames.label("FAC") == "FA Cup"
		and TournamentNames.label("champions_league", "", "CAF") == "CAF Champions League"
		and TournamentNames.confederation_label("UEFA") == "UEFA"
		and TournamentNames.confederation_label("AFC") == "ASIA",
		"overlay live-updates TournamentNames labels, short_labels, and confederations")
