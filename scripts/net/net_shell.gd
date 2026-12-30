class_name NetShell
extends RefCounted
# Shell-side access to the one original runtime node. The C++ runtime can only
# be initialized once per process, so LAN screens bring it up without a match
# (auto_start_match = false) and reuse the same node in the match scene.

const RUNTIME_SCENE := preload("res://scenes/gpf_runtime.tscn")
const RUNTIME_GROUP := "gpf_runtime"

static var host_port := 0
static var join_address := ""
static var join_port := 0


static func set_host_port(port: int) -> void:
	host_port = port


static func set_join_endpoint(address: String, port: int) -> void:
	join_address = address.strip_edges()
	join_port = port


static func lan_ipv4() -> String:
	var best_192 := ""
	var best_10 := ""
	var best_172 := ""
	var best_other := ""
	for raw in IP.get_local_addresses():
		var addr := str(raw).strip_edges()
		if addr.is_empty() or addr.contains(":") or not addr.contains("."):
			continue
		if addr.begins_with("127.") or addr.begins_with("169.254.") or addr == "0.0.0.0":
			continue
		if addr.begins_with("192.168."):
			if best_192.is_empty():
				best_192 = addr
		elif addr.begins_with("10."):
			if best_10.is_empty():
				best_10 = addr
		elif addr.begins_with("172."):
			var parts := addr.split(".")
			if parts.size() >= 2 and parts[1].is_valid_int():
				var second := int(parts[1])
				if second >= 16 and second <= 31 and best_172.is_empty():
					best_172 = addr
					continue
			if best_other.is_empty():
				best_other = addr
		elif best_other.is_empty():
			best_other = addr
	if not best_192.is_empty():
		return best_192
	if not best_10.is_empty():
		return best_10
	if not best_172.is_empty():
		return best_172
	if not best_other.is_empty():
		return best_other
	return "127.0.0.1"


static func lobby_endpoint(tree: SceneTree) -> String:
	var info := lobby(tree)
	if info.is_empty() or not bool(info.get("active", false)):
		return ""
	if bool(info.get("is_host", false)):
		var port := host_port
		if port <= 0:
			port = int(NetworkSettings.load_host().get("port", NetworkSettings.DEFAULT_HOST_PORT))
		return "%s:%d" % [lan_ipv4(), port]
	if bool(info.get("is_client", false)):
		var addr := join_address
		var port := join_port
		if addr.is_empty() or port <= 0:
			var saved := NetworkSettings.load_join()
			if addr.is_empty():
				addr = str(saved.get("address", NetworkSettings.DEFAULT_JOIN_ADDRESS))
			if port <= 0:
				port = int(saved.get("port", NetworkSettings.DEFAULT_JOIN_PORT))
		if addr.is_empty() or port <= 0:
			return ""
		return "%s:%d" % [addr, port]
	return ""


static func runtime(tree: SceneTree) -> Node:
	if tree == null:
		return null
	var node := tree.get_first_node_in_group(RUNTIME_GROUP)
	if node == null:
		node = RUNTIME_SCENE.instantiate()
		node.set("manual_step", true)
		node.set("auto_start_match", false)
		node.add_to_group(RUNTIME_GROUP)
		tree.root.add_child(node)
	if not bool(node.is_runtime_ready()):
		node.set("auto_start_match", false)
		node.start_runtime_now()
	return node


static func active_runtime(tree: SceneTree) -> Node:
	if tree == null:
		return null
	var node := tree.get_first_node_in_group(RUNTIME_GROUP)
	if node == null or not bool(node.is_net_active()):
		return null
	return node


static func is_active(tree: SceneTree) -> bool:
	return active_runtime(tree) != null


static func leave(tree: SceneTree) -> void:
	NetworkMatchAssets.clear()
	var node := active_runtime(tree)
	if node != null:
		node.net_leave()


static func lobby(tree: SceneTree) -> Dictionary:
	var node := active_runtime(tree)
	if node == null:
		return {}
	return node.net_lobby()


static func action(tree: SceneTree, action_type, side: int = 0, value: int = 0,
		value2: int = 0) -> bool:
	var node := active_runtime(tree)
	if node == null:
		return false
	return bool(node.net_action(action_type, side, value, value2))


static func host_has_custom_visuals() -> bool:
	PatchRegistry.ensure_manifest_ready()
	if PatchRegistry.active_database_id() != PatchRegistry.BUILTIN_DATABASE_ID:
		return true
	return not PatchRegistry.enabled_overlays().is_empty()


static func set_lobby_datapack(tree: SceneTree, datapack_id: String, datapack_hash: String,
		custom_visuals: bool = false) -> void:
	var node := active_runtime(tree)
	if node != null and node.has_method("set_lobby_datapack"):
		node.call("set_lobby_datapack", datapack_id, datapack_hash, custom_visuals)


static func should_accept_host_visuals(lobby_dict: Dictionary) -> bool:
	var policy := SettingsStore.net_use_host_assets()
	if policy == "always":
		return true
	if policy == "never":
		return false
	# "auto": accept host visuals only when host has a custom DB or >= 1 active overlay.
	return bool(lobby_dict.get("host_has_custom_visuals", false))


static func build_catalog_index_bytes(catalog: TeamCatalog) -> PackedByteArray:
	if catalog == null:
		return PackedByteArray()
	var leagues_out: Array = []
	var teams_out: Array = []
	for lg in catalog.career_leagues():
		var lid := str(lg.get("id", ""))
		if lid.is_empty():
			continue
		leagues_out.append([lid, str(lg.get("name", lid)), int(lg.get("country_id", 0))])
		for tm in catalog.teams_for_league(lid):
			teams_out.append([int(tm.get("id", 0)), lid, str(tm.get("name", ""))])
	var payload := {"version": 1, "leagues": leagues_out, "teams": teams_out}
	var raw := JSON.stringify(payload).to_utf8_buffer()
	return raw.compress(FileAccess.COMPRESSION_GZIP)


static func decode_catalog_index_bytes(compressed: PackedByteArray) -> Dictionary:
	if compressed.is_empty() or compressed.size() > NetworkMatchAssets.MAX_COMPRESSED_BYTES:
		return {}
	var raw := compressed.decompress_dynamic(NetworkMatchAssets.MAX_UNCOMPRESSED_BYTES,
		FileAccess.COMPRESSION_GZIP)
	if raw.is_empty():
		return {}
	var parsed = JSON.parse_string(raw.get_string_from_utf8())
	if typeof(parsed) != TYPE_DICTIONARY:
		return {}
	return parsed as Dictionary


static func check_lobby_datapack(lobby_dict: Dictionary) -> Dictionary:
	var host_id := str(lobby_dict.get("datapack_id", "")).strip_edges()
	var host_hash := str(lobby_dict.get("datapack_hash", "")).strip_edges()
	if host_id.is_empty():
		return {
			"mismatch": false,
			"host_id": "",
			"host_hash": "",
			"can_switch": false,
			"message": "",
		}
	var local_id := PatchRegistry.active_database_id()
	var local_hash := PatchRegistry.active_database_hash()
	var id_ok := (host_id == local_id)
	var hash_ok := host_hash.is_empty() or local_hash.is_empty() or (host_hash == local_hash)
	if id_ok and hash_ok:
		return {
			"mismatch": false,
			"host_id": host_id,
			"host_hash": host_hash,
			"can_switch": false,
			"message": "",
		}
	var can_switch := _can_switch_datapack(host_id, host_hash)
	var msg := UiText.t("net.dp_banner.mismatch", {
		"id": host_id,
		"hash": host_hash if not host_hash.is_empty() else UiText.t("net.dp_banner.no_hash"),
	})
	return {
		"mismatch": true,
		"host_id": host_id,
		"host_hash": host_hash,
		"can_switch": can_switch,
		"message": msg,
	}


static func _can_switch_datapack(host_id: String, host_hash: String) -> bool:
	if not PatchRegistry.has_database(host_id):
		return false
	if host_hash.is_empty():
		return true
	var cache_path := PatchRegistry.local_patches_root().path_join(PatchRegistry.HASH_CACHE_FILE)
	if host_id == PatchRegistry.BUILTIN_DATABASE_ID:
		var base_db := TeamCatalog.new().resolve_data_root().path_join(TeamCatalog.DATABASE_RELATIVE_PATH)
		if not FileAccess.file_exists(base_db):
			return false
		return PatchStore.compute_file_hash16(base_db, cache_path) == host_hash
	var p: Dictionary = PatchRegistry.patches_by_id().get(host_id, {})
	var db_path := str(p.get("path", "")).path_join("database/open_football.sqlite")
	if not FileAccess.file_exists(db_path):
		return false
	return PatchStore.compute_file_hash16(db_path, cache_path) == host_hash


static func switch_to_datapack(datapack_id: String) -> bool:
	if not PatchRegistry.has_database(datapack_id):
		return false
	var draft := PatchRegistry.current_load_order()
	draft["active_database"] = datapack_id
	return PatchRegistry.apply_and_reload(draft, false)


static func build_datapack_banner(parent: Node, on_switch: Callable) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.name = "DatapackMismatchBanner"
	panel.visible = false
	panel.z_index = 60
	panel.set_anchors_preset(Control.PRESET_TOP_WIDE)
	panel.offset_left = 40.0
	panel.offset_right = -40.0
	panel.offset_top = 16.0
	panel.offset_bottom = 84.0
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.58, 0.14, 0.18, 0.96)
	style.border_color = Color(1.0, 0.78, 0.35, 0.95)
	style.set_border_width_all(2)
	style.content_margin_left = 18.0
	style.content_margin_right = 18.0
	style.content_margin_top = 10.0
	style.content_margin_bottom = 10.0
	panel.add_theme_stylebox_override(&"panel", style)

	var hbox := HBoxContainer.new()
	hbox.name = "Row"
	hbox.add_theme_constant_override(&"separation", 16)
	panel.add_child(hbox)

	var lbl := Label.new()
	lbl.name = "Message"
	lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lbl.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lbl.add_theme_font_override(&"font", UiTheme.inter(600))
	lbl.add_theme_font_size_override(&"font_size", 16)
	lbl.add_theme_color_override(&"font_color", Color.WHITE)
	hbox.add_child(lbl)

	var btn := Button.new()
	btn.name = "SwitchButton"
	btn.text = UiText.t("net.dp_banner.switch_btn")
	btn.custom_minimum_size = Vector2(200.0, 40.0)
	btn.add_theme_font_override(&"font", UiTheme.barlow(700))
	btn.add_theme_font_size_override(&"font_size", 18)
	btn.pressed.connect(on_switch)
	hbox.add_child(btn)

	parent.add_child(panel)
	return panel


static func update_datapack_banner(banner: PanelContainer, dp_check: Dictionary) -> void:
	if banner == null:
		return
	var mismatch := bool(dp_check.get("mismatch", false))
	banner.visible = mismatch
	if not mismatch:
		return
	var lbl := banner.get_node_or_null("Row/Message") as Label
	if lbl != null:
		lbl.text = str(dp_check.get("message", ""))
	var btn := banner.get_node_or_null("Row/SwitchButton") as Button
	if btn != null:
		btn.text = UiText.t("net.dp_banner.switch_btn")
		btn.visible = bool(dp_check.get("can_switch", false))


static func note_local_device(tree: SceneTree, kind: String, device_id: int) -> void:
	# Record the last device the peer used so the match binds it (the host's
	# NetMatchSession chooses the lobby 'device' type; the shell forwards its
	# raw input through InputSetup's slot map).
	var side := local_side_text(tree)
	if side.is_empty():
		return
	var node := runtime(tree)
	if node == null:
		return
	var slot := -1
	if kind == "gamepad" and device_id >= 0:
		slot = int(node.register_gamepad(device_id))
	if kind == "gamepad" and slot < 0:
		# The runtime refused the device: keep the match playable on the keyboard.
		kind = "keyboard"
		device_id = 0
	# Publish now: the network host creates its match in the hub, before the
	# match scene's _configure_input runs. The device is chosen here (side select).
	node.set_controller_setup([{
		"side": 1 if side == "away" else -1,
		"kind": kind,
		"slot": slot,
	}])
	ShellState.set_controllers([{
		"side": side,
		"kind": kind,
		"device": device_id,
		"name": "Gamepad" if kind == "gamepad" else "Keyboard",
	}])


static func local_side_text(tree: SceneTree) -> String:
	var info := lobby(tree)
	if info.is_empty():
		return ""
	var local_id := int(info.get("local_id", -1))
	var players: Array = info.get("lobby", {}).get("players", [])
	for player in players:
		if int(player.get("id", -1)) != local_id:
			continue
		var side := int(player.get("side", -1))
		if side == 0:
			return "home"
		if side == 1:
			return "away"
		return ""
	return ""


static func local_team_id(lobby_info: Dictionary) -> int:
	var local_id := int(lobby_info.get("local_id", -1))
	var players: Array = lobby_info.get("lobby", {}).get("players", [])
	for player in players:
		if int(player.get("id", -1)) != local_id:
			continue
		var side := int(player.get("side", -1))
		if side == 0:
			return 0
		if side == 1:
			return 1
	return -1
