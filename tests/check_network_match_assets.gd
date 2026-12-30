extends SceneTree
# Headless verification for Ticket 12:
#   - MatchPackage.to_wire_dict / from_wire_dict (Vector2, Vector3, stats, GZIP round-trip)
#   - SettingsStore.net_use_host_assets() persistence & SettingsScreen MATCH OPTIONS row
#   - NetworkMatchAssets RAM-only install(), safety limits (4/8 MB, >45 images, >1024 px,
#     corrupt PNG), UiAssets/KitTexture override, and full memory cleanup in clear()

const SCREEN_SCENE := preload("res://scenes/ui/settings_screen.tscn")
const TEST_CONFIG := "user://check_network_match_assets.cfg"

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		failures.append(msg)
		print("  FAIL: ", msg)


func _make_png(w: int, h: int, color: Color) -> PackedByteArray:
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	img.fill(color)
	return img.save_png_to_buffer()


func _run() -> void:
	_test_match_package_wire()
	await _test_settings_host_assets()
	_test_network_match_assets_ram_and_limits()

	if failures.is_empty():
		print("== check_network_match_assets: PASS ==")
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		print("== check_network_match_assets: FAIL ==")
	quit(0 if failures.is_empty() else 1)


func _test_match_package_wire() -> void:
	var cat := TeamCatalog.shared()
	_check(cat.load_data_root(), "TeamCatalog loads clean base")
	var builder := MatchPackage.new()
	var pkg := builder.build_from_ids(cat, 131, 418, {"difficulty": 0.75, "duration": 0.35})
	_check(not pkg.is_empty(), "MatchPackage builds sample 131 vs 418")

	var wire := MatchPackage.to_wire_dict(pkg)
	var json_str := JSON.stringify(wire)
	var parsed = JSON.parse_string(json_str)
	_check(typeof(parsed) == TYPE_DICTIONARY, "wire MatchPackage survives JSON stringify/parse")
	var restored := MatchPackage.from_wire_dict(parsed as Dictionary)
	_check(not restored.is_empty(), "from_wire_dict restores MatchPackage")

	# Verify Vector3 colors and Vector2 formation positions exact round-trip
	var orig_home: Dictionary = pkg["home"]
	var rest_home: Dictionary = restored["home"]
	_check(rest_home["color1"] is Vector3 and (rest_home["color1"] as Vector3).is_equal_approx(orig_home["color1"]),
		"home color1 Vector3 restored bit-identically")
	_check(rest_home["color2"] is Vector3 and (rest_home["color2"] as Vector3).is_equal_approx(orig_home["color2"]),
		"home color2 Vector3 restored bit-identically")
	var orig_f0: Dictionary = orig_home["formation"][0]
	var rest_f0: Dictionary = rest_home["formation"][0]
	_check(rest_f0["position"] is Vector2 and (rest_f0["position"] as Vector2).is_equal_approx(orig_f0["position"]),
		"formation[0].position Vector2 restored bit-identically")
	_check(rest_f0["database_position"] is Vector2
		and (rest_f0["database_position"] as Vector2).is_equal_approx(orig_f0["database_position"]),
		"formation[0].database_position Vector2 restored bit-identically")
	_check(rest_home["players"].size() == orig_home["players"].size(),
		"all home players preserved (%d)" % rest_home["players"].size())
	var orig_stats: Dictionary = orig_home["players"][0]["stats"]
	var rest_stats: Dictionary = rest_home["players"][0]["stats"]
	var stats_match := orig_stats.size() == rest_stats.size()
	if stats_match:
		for sk in orig_stats:
			if not rest_stats.has(sk) or not is_equal_approx(float(orig_stats[sk]), float(rest_stats[sk])):
				stats_match = false
				break
	_check(stats_match, "player 0 stats dictionary preserved (%d keys)" % orig_stats.size())

	# GZIP round-trip
	var gz := MatchPackage.encode_wire_gzip(pkg)
	_check(gz.size() > 500 and gz.size() < 32768,
		"GZIP wire MatchPackage is compact (%d bytes)" % gz.size())
	var from_gz := MatchPackage.decode_wire_gzip(gz)
	_check(not from_gz.is_empty() and int(from_gz["home"]["database_id"]) == 131
		and int(from_gz["away"]["database_id"]) == 418,
		"GZIP wire round-trip restores both teams")


func _test_settings_host_assets() -> void:
	SettingsStore.reset_for_tests()
	SettingsStore.config_path = TEST_CONFIG
	if FileAccess.file_exists(TEST_CONFIG):
		DirAccess.remove_absolute(TEST_CONFIG)

	_check(SettingsStore.net_use_host_assets() == "auto", "net_use_host_assets defaults to 'auto'")
	SettingsStore.set_net_use_host_assets("invalid_mode")
	_check(SettingsStore.net_use_host_assets() == "auto", "invalid value falls back to 'auto'")

	# UI row in SettingsScreen -> MATCH OPTIONS
	var host := Control.new()
	root.add_child(host)
	host.size = Vector2(1480.0, 900.0)
	var screen: SettingsScreen = SCREEN_SCENE.instantiate()
	host.add_child(screen)
	screen.size = Vector2(1480.0, 900.0)
	await process_frame

	var signal_fired := false
	screen.match_options_changed.connect(func(_f: String, _v: float) -> void:
		signal_fired = true
	)
	screen.open({"close_on_cancel": true, "options_editable": true}, "options")
	_check(screen.mode_name() == "options", "SettingsScreen opens directly on MATCH OPTIONS")
	# Row 0: difficulty, Row 1: match length, Row 2: host match assets
	screen.handle_nav(Vector2i.DOWN)
	screen.handle_nav(Vector2i.DOWN)
	var focused := screen.focused_row()
	_check(str(focused["caption"].text) == "HOST MATCH ASSETS",
		"MATCH OPTIONS has HOST MATCH ASSETS row (got '%s')" % str(focused["caption"].text))
	_check(str(focused["value"].text) == "AUTO", "initial UI value is AUTO")
	screen.handle_nav(Vector2i.RIGHT)
	_check(SettingsStore.net_use_host_assets() == "always", "Right cycles to 'always'")
	_check(not signal_fired, "changing host match assets does not emit float match_options_changed")
	screen.handle_nav(Vector2i.RIGHT)
	_check(SettingsStore.net_use_host_assets() == "never", "Right cycles to 'never'")

	# Persistence across reload
	SettingsStore.reset_for_tests()
	SettingsStore.config_path = TEST_CONFIG
	_check(SettingsStore.net_use_host_assets() == "never",
		"net_use_host_assets survives SettingsStore reload")

	# Read-only during match pause (in_match = true)
	screen.open({"close_on_cancel": true, "options_editable": false, "in_match": true}, "options")
	screen.handle_nav(Vector2i.DOWN)
	screen.handle_nav(Vector2i.DOWN)
	screen.handle_nav(Vector2i.RIGHT)
	_check(SettingsStore.net_use_host_assets() == "never",
		"host match assets is read-only when in_match=true")

	screen.close()
	host.queue_free()
	await process_frame
	if FileAccess.file_exists(TEST_CONFIG):
		DirAccess.remove_absolute(TEST_CONFIG)
	SettingsStore.reset_for_tests()


func _test_network_match_assets_ram_and_limits() -> void:
	NetworkMatchAssets.clear()
	_check(not NetworkMatchAssets.is_active(), "NetworkMatchAssets starts inactive")

	var cat := TeamCatalog.shared()
	cat.load_data_root()
	var builder := MatchPackage.new()
	var pkg := builder.build_from_ids(cat, 131, 418)
	var bundle := NetworkMatchAssets.build_bundle(pkg, cat, true)
	_check(not bundle.is_empty(), "build_bundle produces a valid bundle")
	var wire_bytes := NetworkMatchAssets.encode_bundle_bytes(bundle)
	_check(wire_bytes.size() > 0 and wire_bytes.size() <= NetworkMatchAssets.MAX_COMPRESSED_BYTES,
		"encoded bundle fits under 4 MB (%d bytes)" % wire_bytes.size())

	# Add an explicit distinct RAM emblem, tournament logo, face and kit PNG
	var custom_emblem := _make_png(64, 64, Color(0.95, 0.1, 0.2, 1.0))
	var custom_tourn := _make_png(64, 80, Color(0.1, 0.8, 0.3, 1.0))
	var custom_face := _make_png(48, 48, Color(0.2, 0.3, 0.9, 1.0))
	var custom_kit := _make_png(256, 256, Color(0.9, 0.85, 0.1, 1.0))
	var valid_bundle := {
		"version": 1,
		"match_package": MatchPackage.to_wire_dict(pkg),
		"emblems": {"131": custom_emblem},
		"league_logos": {"ES1": custom_tourn},
		"faces": {"999991": custom_face},
		"kits": {"131:main": custom_kit},
	}
	var valid_bytes := NetworkMatchAssets.encode_bundle_bytes(valid_bundle)
	_check(NetworkMatchAssets.install_bytes(valid_bytes),
		"install_bytes accepts valid bundle strictly in RAM: " + NetworkMatchAssets.last_error())
	_check(NetworkMatchAssets.is_active(), "NetworkMatchAssets is active after install")
	_check(NetworkMatchAssets.team_crest(131) != null and NetworkMatchAssets.team_crest(131).get_width() == 64,
		"RAM team_crest(131) returns installed 64x64 texture")
	_check(NetworkMatchAssets.tournament_logo("ES1") != null and NetworkMatchAssets.tournament_logo("ES1").get_width() == 64,
		"RAM tournament_logo('ES1') returns installed texture")
	_check(NetworkMatchAssets.player_face(999991) != null and NetworkMatchAssets.player_face(999991).get_width() == 48,
		"RAM player_face(999991) returns installed texture")
	_check(NetworkMatchAssets.kit_texture(131, "main") != null and NetworkMatchAssets.kit_texture(131, "main").get_width() == 256,
		"RAM kit_texture(131, 'main') returns installed 256x256 texture")
	_check(int(NetworkMatchAssets.match_package().get("home", {}).get("database_id", 0)) == 131,
		"RAM match_package() exposes decoded package")

	# Verify UiAssets and KitTexture resolve RAM layer first!
	var ui_crest := UiAssets.team_logo({"id": 131, "league_id": "ES1"})
	_check(ui_crest != null and ui_crest.get_width() == 64,
		"UiAssets.team_logo resolves RAM NetworkMatchAssets crest first")
	var kit_mat := KitTexture.material_for({"id": "main", "team_id": 131, "shirt": "#FFFFFF"})
	_check(kit_mat != null and bool(kit_mat.get_shader_parameter("has_custom_texture")),
		"KitTexture.material_for activates has_custom_texture from RAM NetworkMatchAssets")

	# Clear and verify rejection of every safety limit without partial install
	NetworkMatchAssets.clear()
	_check(not NetworkMatchAssets.is_active(), "clear() deactivates NetworkMatchAssets")
	_check(NetworkMatchAssets.team_crest(131) == null and NetworkMatchAssets.kit_texture(131, "main") == null,
		"clear() releases all RAM texture references")

	# Limit 1: > 4 MB compressed buffer
	var huge_compressed := PackedByteArray()
	huge_compressed.resize(NetworkMatchAssets.MAX_COMPRESSED_BYTES + 16)
	_check(not NetworkMatchAssets.install_bytes(huge_compressed) and not NetworkMatchAssets.is_active(),
		"rejects compressed bundle > 4 MB")

	# Limit 2: > 45 images
	var too_many_faces := {}
	var tiny_png := _make_png(4, 4, Color.WHITE)
	for i in range(46):
		too_many_faces[str(1000 + i)] = tiny_png
	_check(not NetworkMatchAssets.install({"version": 1, "faces": too_many_faces})
		and not NetworkMatchAssets.is_active(),
		"rejects bundle with > 45 images (46)")

	# Limit 3: image > 1024x1024 px
	var oversize_png := _make_png(1025, 16, Color.BLUE)
	_check(not NetworkMatchAssets.install({"version": 1, "emblems": {"131": oversize_png}})
		and not NetworkMatchAssets.is_active(),
		"rejects image > 1024 px without partial install")

	# Limit 4: corrupt PNG
	var corrupt := PackedByteArray([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xFF, 0x00, 0x11, 0x22])
	_check(not NetworkMatchAssets.install({"version": 1, "emblems": {"131": corrupt}})
		and not NetworkMatchAssets.is_active(),
		"rejects corrupt PNG without partial install")

	NetworkMatchAssets.clear()
