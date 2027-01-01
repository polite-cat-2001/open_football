extends SceneTree
# Headless verification for Ticket 10: Network datapack handshake v1.
# Tests:
#   (a) Different cosmetic overlays on the same DB datapack -> no mismatch, match allowed.
#   (b) Different DB datapacks -> mismatch banner + Ready/Start/auto-transition blocks in
#       network_sides, network_lobby, network_match_hub; resume_mode hides banner.
#   (c) SWITCH DATAPACK -> apply_and_reload(draft, false) preserves ShellState.controllers,
#       clears mismatch and unblocks screens.

const MINIMAL_SQLITE_ZLIB_B64 := "eNrt2s9K40AcwPEZY1p3pUZhISxFOuBFQYXiC2yVIGL3X83BHqREO0ohTd0mRffYq+/g0dfwkbx487SZMWu3B9l7+H6YJJNJ8vtN5vYLOfnZHmRaXY7GwyhTe2JVSCm+KCWEcPOtImYWi+0vKf7PFbt3n2revXBXToX34K17ycpj3gUAAAAAlETfrfr1upw2sug81tdx9FuP0+JQOegErTBQYWu/HahiUG0O+uroWxgcBh31o3P0tdXpquOgu60yHQ17s4vbKomGWoXBabh1tlj1fV9OP9ss5sbU7ty5DHbo/fixjq4m2mQwMf8N/32hYl7ixkZ/vS0tDs5chmLQ5jBPzieYBdxxKn6rLsUg6evb9Fecl969aJKN7HmviNJrFh1TbC+ZxezKqt9oyKm0E7kYTZJsPNDpW2dhbjJvw++/8mxGNVPIe88ibwAAAAAAoDyWpSPWQ51mcZT0X+v/J5E3AAAAAABQCqvSWdsIm6b4V237k8FHW/+/iLwBAAAAAIDScZ21D2GzZj8LsBoAAAAAAJQZ9T8AAAAAAOX3B9pBmjY="

const NET_SHELL := preload("res://scripts/net/net_shell.gd")
const SIDES_SCENE := "res://scenes/network_sides.tscn"
const LOBBY_SCENE := "res://scenes/network_lobby.tscn"
const HUB_SCENE := "res://scenes/network_match_hub.tscn"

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


func _frames(count: int) -> void:
	for _i in count:
		await process_frame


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


func _minimal_sqlite_bytes() -> PackedByteArray:
	var z := Marshalls.base64_to_raw(MINIMAL_SQLITE_ZLIB_B64)
	return z.decompress(24576, FileAccess.COMPRESSION_DEFLATE)


func _cleanup_dir(path: String) -> void:
	if path.is_empty() or not DirAccess.dir_exists_absolute(path):
		return
	PatchStore._remove_dir_recursive(path)


func _run() -> void:
	_tmp_root = OS.get_temp_dir().path_join("of_net_dp_test_%d" % Time.get_ticks_usec()).simplify_path()
	DirAccess.make_dir_recursive_absolute(_tmp_root)

	# Create one cosmetic overlay and one custom DB datapack in temp patch root.
	var overlay_dir := _tmp_root.path_join("cosmetic_overlay")
	_write_text(overlay_dir.path_join("patch.json"), JSON.stringify({
		"format_version": 1,
		"id": "cosmetic_overlay",
		"name": "Cosmetic Overlay",
		"version": "1.0.0",
		"type": "overlay",
	}, "\t"))
	_write_text(overlay_dir.path_join("text/teams.json"), JSON.stringify({
		"7633": {"name": "Overlay FC"},
	}))

	var alt_db_dir := _tmp_root.path_join("alt_datapack")
	_write_text(alt_db_dir.path_join("patch.json"), JSON.stringify({
		"format_version": 1,
		"id": "alt_datapack",
		"name": "Alt Datapack",
		"version": "1.0.0",
		"type": "database",
	}, "\t"))
	var alt_db_path := alt_db_dir.path_join("database/open_football.sqlite")
	_write_bytes(alt_db_path, _minimal_sqlite_bytes())

	PatchRegistry.set_root_override(_tmp_root)
	PatchRegistry.ensure_manifest_ready()
	var base_id := PatchRegistry.active_database_id()
	var base_hash := PatchRegistry.active_database_hash()
	var alt_hash := PatchStore.compute_file_hash16(alt_db_path, _tmp_root.path_join(PatchRegistry.HASH_CACHE_FILE))
	_check(base_id == PatchRegistry.BUILTIN_DATABASE_ID, "starts on builtin base datapack")
	_check(base_hash.length() == 16, "builtin base datapack has 16-char hash: " + base_hash)
	_check(alt_hash.length() == 16 and alt_hash != base_hash, "alt datapack has distinct 16-char hash: " + alt_hash)

	# --- Scenario (a): cosmetic overlay differences do NOT cause mismatch ---
	var draft := PatchRegistry.current_load_order()
	draft["enabled_overlays"] = ["cosmetic_overlay"]
	_check(PatchRegistry.apply_and_reload(draft, false), "enabling cosmetic overlay succeeds")
	var check_same_db := NET_SHELL.check_lobby_datapack({
		"datapack_id": base_id,
		"datapack_hash": base_hash,
	})
	_check(not bool(check_same_db.get("mismatch", true)),
		"different cosmetic overlays on same DB datapack produce no mismatch")

	# --- Scenario (b): mismatched DB datapack detected & blocks all 3 screens ---
	var mismatch_lobby := {
		"datapack_id": "alt_datapack",
		"datapack_hash": alt_hash,
	}
	var check_diff := NET_SHELL.check_lobby_datapack(mismatch_lobby)
	_check(bool(check_diff.get("mismatch", false)), "different DB datapack flags mismatch")
	_check(bool(check_diff.get("can_switch", false)), "installed matching alt datapack allows SWITCH DATAPACK")
	_check(str(check_diff.get("message", "")).contains("alt_datapack")
		and str(check_diff.get("message", "")).contains(alt_hash),
		"mismatch banner message names host datapack id and hash")

	var check_missing := NET_SHELL.check_lobby_datapack({
		"datapack_id": "missing_pack",
		"datapack_hash": "deadbeef01234567",
	})
	_check(bool(check_missing.get("mismatch", false)) and not bool(check_missing.get("can_switch", true)),
		"uninstalled host datapack sets mismatch=true and can_switch=false")

	var check_wrong_hash := NET_SHELL.check_lobby_datapack({
		"datapack_id": "alt_datapack",
		"datapack_hash": "0000000000000000",
	})
	_check(bool(check_wrong_hash.get("mismatch", false)) and not bool(check_wrong_hash.get("can_switch", true)),
		"same id with different hash disables SWITCH DATAPACK")

	# Verify C++ GpfRuntimeNode.set_lobby_datapack + net_lobby()["lobby"]
	var rt := NET_SHELL.runtime(self)
	_check(rt != null and rt.has_method("set_lobby_datapack"), "GpfRuntimeNode exposes set_lobby_datapack")
	var hosted := false
	for offset in 20:
		if bool(rt.net_host(28351 + offset, "DpHost")):
			hosted = true
			break
	_check(hosted, "host server starts for datapack handshake test")
	if hosted:
		NET_SHELL.set_lobby_datapack(self, "alt_datapack", alt_hash)
		var linfo: Dictionary = NET_SHELL.lobby(self)
		var lobby_dict: Dictionary = linfo.get("lobby", {})
		_check(str(lobby_dict.get("datapack_id", "")) == "alt_datapack",
			"net_lobby()['lobby']['datapack_id'] exposes host datapack id")
		_check(str(lobby_dict.get("datapack_hash", "")) == alt_hash,
			"net_lobby()['lobby']['datapack_hash'] exposes host datapack hash")
		NET_SHELL.leave(self)

	# Verify NetworkSides screen: mismatch shows banner & blocks Ready; resume_mode hides banner
	var sides_node: Control = load(SIDES_SCENE).instantiate()
	get_root().add_child(sides_node)
	await _frames(2)
	sides_node.call("_update_datapack_check", {"is_host": false, "is_client": true}, mismatch_lobby)
	var sides_banner: PanelContainer = sides_node.get("_dp_banner")
	_check(bool(sides_node.get("_datapack_mismatch")), "NetworkSides sets _datapack_mismatch on client")
	_check(sides_banner != null and sides_banner.visible, "NetworkSides shows mismatch banner")
	var sides_btn: Button = sides_banner.get_node_or_null("Row/SwitchButton") as Button
	_check(sides_btn != null and sides_btn.visible, "NetworkSides shows SWITCH DATAPACK button")
	# resume_mode=true must never show banner or mismatch
	var resume_sides: Control = load(SIDES_SCENE).instantiate()
	resume_sides.set("resume_mode", true)
	get_root().add_child(resume_sides)
	await _frames(2)
	resume_sides.call("_update_datapack_check", {"is_host": false, "is_client": true}, mismatch_lobby)
	_check(not bool(resume_sides.get("_datapack_mismatch")),
		"NetworkSides resume_mode suppresses datapack mismatch")
	_check(resume_sides.get("_dp_banner") == null,
		"NetworkSides resume_mode does not create mismatch banner")
	resume_sides.queue_free()
	sides_node.queue_free()
	await _frames(2)

	# Verify NetworkLobby screen: mismatch shows banner & blocks Ready
	var lobby_node: Control = load(LOBBY_SCENE).instantiate()
	get_root().add_child(lobby_node)
	await _frames(2)
	lobby_node.call("_update_datapack_check", {"is_host": false, "is_client": true}, mismatch_lobby)
	var lobby_banner: PanelContainer = lobby_node.get("_dp_banner")
	_check(bool(lobby_node.get("_datapack_mismatch")), "NetworkLobby sets _datapack_mismatch")
	_check(lobby_banner != null and lobby_banner.visible, "NetworkLobby shows mismatch banner")
	lobby_node.call("_on_side_confirm", 0, {"kind": "keyboard", "device": 0})
	var lobby_sides: Array = lobby_node.get("sides")
	_check(not bool(lobby_sides[0].get("ready", true)),
		"NetworkLobby blocks side confirm while mismatched")
	lobby_node.queue_free()
	await _frames(2)

	# Verify NetworkMatchHub screen: mismatch shows banner & blocks Start without leaving
	var hub_node: Control = load(HUB_SCENE).instantiate()
	get_root().add_child(hub_node)
	await _frames(2)
	hub_node.set("_leaving", false)
	hub_node.call("_update_datapack_check", {"is_host": false, "is_client": true}, mismatch_lobby)
	var hub_banner: PanelContainer = hub_node.get("_dp_banner")
	_check(bool(hub_node.get("_datapack_mismatch")), "NetworkMatchHub sets _datapack_mismatch")
	_check(hub_banner != null and hub_banner.visible, "NetworkMatchHub shows mismatch banner")
	hub_node.call("_on_start_requested", {"kind": "keyboard", "device": 0})
	_check(not bool(hub_node.get("_start_vote")),
		"NetworkMatchHub blocks Start vote while mismatched")
	_check(not bool(hub_node.get("_leaving")),
		"NetworkMatchHub does not leave session on mismatch")
	hub_node.queue_free()
	await _frames(2)

	# --- Scenario (c): SWITCH DATAPACK preserves ShellState.controllers ---
	ShellState.set_controllers([{
		"side": "away",
		"kind": "gamepad",
		"device": 2,
		"name": "Gamepad",
	}])
	var switched := NET_SHELL.switch_to_datapack("alt_datapack")
	_check(switched, "NetShell.switch_to_datapack switches to alt_datapack")
	_check(PatchRegistry.active_database_id() == "alt_datapack",
		"active_database_id is now alt_datapack")
	_check(ShellState.controllers_configured and ShellState.controllers.size() == 1
		and str(ShellState.controllers[0].get("side", "")) == "away"
		and int(ShellState.controllers[0].get("device", -1)) == 2,
		"SWITCH DATAPACK preserves ShellState.controllers (clear_shell_state=false)")
	var check_after := NET_SHELL.check_lobby_datapack(mismatch_lobby)
	_check(not bool(check_after.get("mismatch", true)),
		"after SWITCH DATAPACK mismatch is cleared")

	# Switch back to builtin base
	_check(NET_SHELL.switch_to_datapack(PatchRegistry.BUILTIN_DATABASE_ID),
		"switching back to builtin base succeeds")
	_check(PatchRegistry.active_database_id() == PatchRegistry.BUILTIN_DATABASE_ID,
		"active_database_id restored to base")

	PatchRegistry.set_root_override("")
	ShellState.clear()
	_cleanup_dir(_tmp_root)

	if failures.is_empty():
		print("== check_patch_net_handshake: PASS ==")
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		print("== check_patch_net_handshake: FAIL ==")
	quit(0 if failures.is_empty() else 1)
