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
