extends SceneTree
# Two-process client probe for Ticket 13 (ephemeral chunked MatchBundle & CatalogIndex).
# Invoked by tests/check_gpf_net_ephemeral_assets.gd:
#   godot --headless --path . -s res://tests/gpf_net_ephemeral_client.gd -- ADDRESS PORT RESULT_PATH CLIENT_PATCH_DIR

const NET_SHELL := preload("res://scripts/net/net_shell.gd")

var failures: Array[String] = []
var runtime: Node
var res: Dictionary = {}
var _lobby: Dictionary = {}
var _cat_bytes := PackedByteArray()
var _bundle_bytes := PackedByteArray()
var _last_prog: Dictionary = {}


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 4:
		print("EPHEMERAL CLIENT FAIL: expected ADDRESS PORT RESULT_PATH CLIENT_PATCH_DIR")
		quit(1)
		return
	var address := args[0]
	var port := int(args[1])
	var result_path := args[2]
	var patch_dir := args[3]
	res = {"status": "fail", "stage": "init"}
	var ok := _run(address, port, patch_dir)
	res["status"] = "ok" if ok and failures.is_empty() else "fail"
	res["failures"] = failures
	var f := FileAccess.open(result_path, FileAccess.WRITE)
	if f != null:
		f.store_string(JSON.stringify(res))
		f.close()
	quit(0 if res["status"] == "ok" else 1)


func _check(cond: bool, msg: String) -> bool:
	if not cond:
		failures.append(msg)
		print("EPHEMERAL CLIENT FAIL: ", msg)
	return cond


func _wait_until(pred: Callable, timeout_ms: int, poll_ms: int = 30) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if bool(pred.call()):
			return true
		OS.delay_msec(poll_ms)
	return false


func _count_files_recursive(dir_path: String) -> int:
	if not DirAccess.dir_exists_absolute(dir_path):
		return 0
	var d := DirAccess.open(dir_path)
	if d == null:
		return 0
	var n := 0
	d.list_dir_begin()
	while true:
		var fn := d.get_next()
		if fn.is_empty():
			break
		if fn == "." or fn == "..":
			continue
		var full := dir_path.path_join(fn)
		if d.current_is_dir():
			n += _count_files_recursive(full)
		else:
			n += 1
	d.list_dir_end()
	return n


func _run(address: String, port: int, patch_dir: String) -> bool:
	PatchRegistry.set_root_override(patch_dir)
	PatchRegistry.ensure_manifest_ready()
	SettingsStore.reset_for_tests()
	SettingsStore.set_net_use_host_assets("auto")

	var data_root := TeamCatalog.new().resolve_data_root()
	runtime = ClassDB.instantiate("GpfRuntimeNode")
	if not _check(runtime != null, "GpfRuntimeNode instantiated"):
		return false
	runtime.set("manual_step", true)
	runtime.set("human_control", false)
	runtime.set("auto_start_match", false)
	runtime.set("data_root", data_root)
	get_root().add_child(runtime)
	runtime.start_runtime_now()
	if not _check(bool(runtime.is_runtime_ready()), "client runtime ready"):
		return false

	res["stage"] = "join"
	if not _check(bool(runtime.net_join(address, port, "EphemeralClient")), "net_join"):
		return false

	if not _check(_wait_until(func() -> bool:
		return int(runtime.net_lobby().get("connection", 0)) == 3
	, 15000), "client connected"):
		return false

	# Wait for lobby datapack metadata with host_has_custom_visuals == true
	_lobby = {}
	_check(_wait_until(func() -> bool:
		_lobby = Dictionary(runtime.net_lobby().get("lobby", {}))
		return str(_lobby.get("datapack_id", "")) == "host.custom_dp" \
			and bool(_lobby.get("host_has_custom_visuals", false))
	, 10000), "client received host_has_custom_visuals=true and datapack_id")
	res["host_has_custom_visuals"] = bool(_lobby.get("host_has_custom_visuals", false))
	res["datapack_id"] = str(_lobby.get("datapack_id", ""))

	# Verify auto policy keeps client local visuals when host is clean (host_has_custom_visuals=false)
	_check(not NET_SHELL.should_accept_host_visuals({"host_has_custom_visuals": false}),
		"auto policy preserves local cosmetics when host has no custom visuals")
	_check(NET_SHELL.should_accept_host_visuals(_lobby),
		"auto policy accepts host visuals when host_has_custom_visuals=true")

	# Wait for chunked CatalogIndex blob
	res["stage"] = "catalog_index"
	_cat_bytes = PackedByteArray()
	_check(_wait_until(func() -> bool:
		var prog: Dictionary = runtime.net_catalog_index_progress()
		if str(prog.get("state", "")) == "ready":
			_cat_bytes = runtime.net_take_catalog_index()
			return not _cat_bytes.is_empty()
		return false
	, 10000), "client received chunked CatalogIndex blob")
	var cat_idx := NET_SHELL.decode_catalog_index_bytes(_cat_bytes)
	res["catalog_leagues"] = (cat_idx.get("leagues", []) as Array).size()
	res["catalog_teams"] = (cat_idx.get("teams", []) as Array).size()
	_check(int(res["catalog_leagues"]) > 100 and int(res["catalog_teams"]) > 1000,
		"decoded CatalogIndex contains leagues and teams")

	# Wait for multi-chunk MatchBundle blob
	res["stage"] = "match_bundle"
	_bundle_bytes = PackedByteArray()
	_last_prog = {}
	_check(_wait_until(func() -> bool:
		_last_prog = runtime.net_match_bundle_progress()
		if str(_last_prog.get("state", "")) == "ready":
			_bundle_bytes = runtime.net_take_match_bundle()
			return not _bundle_bytes.is_empty()
		return false
	, 15000), "client received multi-chunk MatchBundle blob")
	res["bundle_bytes"] = _bundle_bytes.size()
	res["progress_total"] = int(_last_prog.get("total_bytes", 0))
	res["progress_received"] = int(_last_prog.get("received_bytes", 0))
	_check(_bundle_bytes.size() > 24576,
		"MatchBundle spanned multiple 24 KB chunks (%d bytes)" % _bundle_bytes.size())

	# Install into RAM-only NetworkMatchAssets
	res["stage"] = "install"
	_check(NetworkMatchAssets.install_bytes(_bundle_bytes),
		"NetworkMatchAssets.install_bytes succeeded: " + NetworkMatchAssets.last_error())
	_check(NetworkMatchAssets.is_active(), "NetworkMatchAssets is active in RAM")

	var crest := UiAssets.team_logo({"id": 131, "league_id": "ES1"})
	_check(crest != null and crest.get_width() == 128 and crest.get_height() == 128,
		"UiAssets resolves host's 128x128 custom crest from RAM")
	var kit_mat := KitTexture.material_for({"id": "main", "team_id": 131, "shirt": "#FFFFFF"})
	_check(kit_mat != null and bool(kit_mat.get_shader_parameter("has_custom_texture")),
		"KitTexture resolves host's custom PNG kit from RAM")

	var host_pkg := NetworkMatchAssets.match_package()
	_check(not host_pkg.is_empty(), "RAM MatchPackage decoded")
	_check(str(host_pkg.get("home", {}).get("name", "")) == "Host Custom FC",
		"RAM MatchPackage carries host custom club name")
	_check(bool(runtime.set_match_package(host_pkg)),
		"C++ runtime accepts wire-transferred host MatchPackage: " + str(runtime.get_last_error()))

	# Verify ZERO files were written to client's patch directory
	res["client_disk_files"] = _count_files_recursive(patch_dir)
	_check(int(res["client_disk_files"]) == 0,
		"0 host patch files written to client disk (got %d)" % int(res["client_disk_files"]))

	# Leave session and verify complete RAM cleanup
	runtime.net_leave()
	NetworkMatchAssets.clear()
	res["active_after_clear"] = NetworkMatchAssets.is_active()
	_check(not NetworkMatchAssets.is_active(), "NetworkMatchAssets inactive after leave/clear")
	_check(NetworkMatchAssets.team_crest(131) == null and NetworkMatchAssets.kit_texture(131, "main") == null,
		"RAM textures freed after clear")

	PatchRegistry.set_root_override("")
	SettingsStore.reset_for_tests()
	return failures.is_empty()
