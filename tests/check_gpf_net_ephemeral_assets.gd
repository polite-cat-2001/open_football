extends SceneTree
# Two-process integration test for Ticket 13:
# Host sends chunked CatalogIndex + multi-chunk MatchBundle (> 24 KB, with custom
# club name, PNG crest and PNG kit) over C++ protocol v30; child client process
# receives them strictly into RAM (NetworkMatchAssets), verifies UiAssets /
# KitTexture / C++ set_match_package, confirms 0 files written on client disk,
# and verifies full RAM cleanup on leave.

const NET_SHELL := preload("res://scripts/net/net_shell.gd")
const CLIENT_SCRIPT := "res://tests/gpf_net_ephemeral_client.gd"
const PORT_FIRST := 28451
const PORT_TRIES := 20

var failures: Array[String] = []
var runtime: Node


func _init() -> void:
	call_deferred("_run")


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		failures.append(msg)
		print("  FAIL: ", msg)


func _wait_until(pred: Callable, timeout_ms: int, poll_ms: int = 30) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if bool(pred.call()):
			return true
		OS.delay_msec(poll_ms)
	return false


func _make_noisy_png(w: int, h: int, seed_val: int) -> PackedByteArray:
	# High-entropy pixel pattern so compressed PNG easily exceeds 24 KB chunk size!
	var img := Image.create(w, h, false, Image.FORMAT_RGBA8)
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_val
	for y in range(h):
		for x in range(w):
			img.set_pixel(x, y, Color(
				float(rng.randi() & 255) / 255.0,
				float(rng.randi() & 255) / 255.0,
				float(rng.randi() & 255) / 255.0,
				1.0))
	return img.save_png_to_buffer()


func _run() -> void:
	var tmp_root := OS.get_temp_dir().path_join("of_ephem_%d" % Time.get_ticks_usec()).simplify_path()
	var client_patch_dir := tmp_root.path_join("client_patches")
	var result_path := tmp_root.path_join("client_result.json")
	DirAccess.make_dir_recursive_absolute(client_patch_dir)

	var cat := TeamCatalog.shared()
	_check(cat.load_data_root(), "host loads clean base catalog")
	var data_root := cat.resolve_data_root()

	runtime = ClassDB.instantiate("GpfRuntimeNode")
	_check(runtime != null, "host instantiates GpfRuntimeNode")
	runtime.set("manual_step", true)
	runtime.set("human_control", false)
	runtime.set("auto_start_match", false)
	runtime.set("data_root", data_root)
	get_root().add_child(runtime)
	runtime.start_runtime_now()
	_check(bool(runtime.is_runtime_ready()), "host runtime ready")

	var port := -1
	for offset in PORT_TRIES:
		var candidate := PORT_FIRST + offset
		if bool(runtime.net_host(candidate, "EphemHost")):
			port = candidate
			break
	_check(port > 0, "host binds port %d" % port)

	# Publish custom datapack + host_has_custom_visuals = true + cached CatalogIndex
	runtime.set_lobby_datapack("host.custom_dp", "abcdef0123456789", true)
	var idx_bytes := NET_SHELL.build_catalog_index_bytes(cat)
	_check(idx_bytes.size() > 10000 and idx_bytes.size() < 512 * 1024,
		"host built compact CatalogIndex (%d bytes)" % idx_bytes.size())
	_check(bool(runtime.net_send_catalog_index(idx_bytes)), "host queued CatalogIndex blob")

	# Spawn child client process
	var args := PackedStringArray([
		"--headless",
		"--path", ProjectSettings.globalize_path("res://"),
		"-s", CLIENT_SCRIPT,
		"--",
		"127.0.0.1", str(port), result_path, client_patch_dir,
	])
	var pid := OS.create_process(OS.get_executable_path(), args)
	_check(pid > 0, "spawned child client process (pid=%d)" % pid)

	# Wait for client to join lobby
	var joined := _wait_until(func() -> bool:
		var players: Array = runtime.net_lobby().get("lobby", {}).get("players", [])
		return players.size() >= 2
	, 15000)
	_check(joined, "client joined host lobby")

	# Build a multi-chunk (> 24 KB) MatchBundle with custom team name, 128x128 crest and 256x256 PNG kit
	if joined:
		var builder := MatchPackage.new()
		var pkg := builder.build_from_ids(cat, 131, 418)
		pkg["home"]["name"] = "Host Custom FC"
		var bundle := {
			"version": 1,
			"match_package": MatchPackage.to_wire_dict(pkg),
			"emblems": {"131": _make_noisy_png(128, 128, 131)},
			"league_logos": {},
			"kits": {"131:main": _make_noisy_png(256, 256, 418)},
			"faces": {},
		}
		var bundle_bytes := NetworkMatchAssets.encode_bundle_bytes(bundle)
		_check(bundle_bytes.size() > 40000 and bundle_bytes.size() <= NetworkMatchAssets.MAX_COMPRESSED_BYTES,
			"host encoded multi-chunk MatchBundle (%d bytes)" % bundle_bytes.size())
		_check(bool(runtime.net_send_match_bundle(bundle_bytes)),
			"host broadcast multi-chunk MatchBundle")

		# Wait for client report JSON
		var got_report := _wait_until(func() -> bool:
			return FileAccess.file_exists(result_path)
		, 25000)
		_check(got_report, "client wrote verification report")
		if got_report:
			var parsed = JSON.parse_string(FileAccess.get_file_as_string(result_path))
			var rep: Dictionary = parsed if typeof(parsed) == TYPE_DICTIONARY else {}
			_check(str(rep.get("status", "")) == "ok",
				"client report status ok (failures=%s)" % str(rep.get("failures", [])))
			_check(bool(rep.get("host_has_custom_visuals", false)),
				"client observed host_has_custom_visuals=true")
			_check(int(rep.get("bundle_bytes", 0)) == bundle_bytes.size(),
				"client received exact byte count (%d == %d)" % [
					int(rep.get("bundle_bytes", 0)), bundle_bytes.size()])
			_check(int(rep.get("client_disk_files", -1)) == 0,
				"client wrote 0 files to disk")
			_check(not bool(rep.get("active_after_clear", true)),
				"client NetworkMatchAssets cleared after leave")

	if runtime.is_net_active():
		runtime.net_leave()
	if pid > 0 and OS.is_process_running(pid):
		OS.kill(pid)
	PatchStore._remove_dir_recursive(tmp_root)

	if failures.is_empty():
		print("== check_gpf_net_ephemeral_assets: PASS ==")
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		print("== check_gpf_net_ephemeral_assets: FAIL ==")
	quit(0 if failures.is_empty() else 1)
