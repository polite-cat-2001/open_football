extends Control

# Local adapter for SideSelectView: devices come from InputSetup and the
# confirmed sides go to ShellState. The shared view owns the layout and input.

const MAIN_MENU_SCENE := "res://scenes/main_menu.tscn"
const TEAM_SELECT_SCENE := "res://scenes/team_select.tscn"
const KIT_SELECT_SCENE := "res://scenes/kit_select.tscn"
const CAREER_HUB_SCENE := "res://scenes/career_hub.tscn"

@onready var view: SideSelectView = $SideSelectView

var participants: Array = []
var status_label: Label
var _committed := false
var _device_order: Array[String] = []
var _status_key := ""


func _ready() -> void:
	add_to_group(&"ui_shell")
	theme = UiTheme.load_or_build()
	_build_participants()
	status_label = view.status_label
	var opts := {
		"input_mode": "devices",
		"show_names": false,
		"row_layout": "stack",
		"back_label": "back" if _is_career_local() else "leave",
	}
	if _is_career_local():
		opts["teams"] = _career_teams_option()
	view.setup(_rows(), opts)
	view.row_move_requested.connect(_on_row_move)
	view.row_confirm_requested.connect(_on_row_confirm)
	view.row_cancel_requested.connect(_on_row_cancel)
	view.back_requested.connect(_leave)
	Input.joy_connection_changed.connect(_on_joy_connection_changed)
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed"):
		ui_locale.locale_changed.connect(_on_locale_changed)
	if not _is_career_local():
		_warm_catalog.call_deferred()
	# Windowed only: the crossfade hides the load, and a headless test that quits
	# with the task still running leaves shutdown errors.
	if DisplayServer.get_name() != "headless":
		var next_scene := KIT_SELECT_SCENE if _is_career_local() else TEAM_SELECT_SCENE
		ResourceLoader.load_threaded_request(next_scene, "PackedScene")


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)
	# Adopt a finished preload so its task does not linger in the loader. An
	# in-progress one is left alone: waiting here would stall the exit (up to
	# ~800 ms backing out of the kit screen right after entry).
	for path in [TEAM_SELECT_SCENE, KIT_SELECT_SCENE]:
		if ResourceLoader.load_threaded_get_status(path) \
				== ResourceLoader.THREAD_LOAD_LOADED:
			ResourceLoader.load_threaded_get(path)


func _is_career_local() -> bool:
	return not CareerSession.pending_match.is_empty() \
		and str(CareerSession.pending_match.get("mode", "")) == "local"


func _career_teams_option() -> Dictionary:
	var ctx := CareerSession.pending_match
	var home_team: Dictionary = ctx.get("home_team", {})
	var away_team: Dictionary = ctx.get("away_team", {})
	var own_side := str(ctx.get("own_side", "home"))
	return {
		"home": {
			"name": str(home_team.get("name", "")),
			"short_name": str(home_team.get("short_name", home_team.get("shortname", ""))),
			"crest": UiAssets.usable_texture(UiAssets.team_logo(home_team)),
			"own": own_side == "home",
		},
		"away": {
			"name": str(away_team.get("name", "")),
			"short_name": str(away_team.get("short_name", away_team.get("shortname", ""))),
			"crest": UiAssets.usable_texture(UiAssets.team_logo(away_team)),
			"own": own_side == "away",
		},
	}


# Team select would otherwise validate the database and scan countries on its
# first frame; the player is still choosing sides here.
func _warm_catalog() -> void:
	var catalog := TeamCatalog.shared()
	if catalog.load_data_root():
		catalog.countries()


func _build_participants() -> void:
	var devices := InputSetup.available_devices()
	var count := devices.size()
	var career_local := _is_career_local()
	var career_own_side := _side_value(str(CareerSession.pending_match.get("own_side", "home"))) \
		if career_local else -1
	var saved: Array = ShellState.controllers if (ShellState.controllers_configured and not career_local) else []
	participants.clear()
	_device_order.clear()
	for i in count:
		var device: Dictionary = devices[i]
		var side := 0
		# A lone keyboard starts on home (or on the manager's club side in career).
		# With several devices every row starts in the centre until it is moved:
		# a pre-assigned home row would otherwise block the other device's ready.
		if count == 1 and i == 0:
			side = career_own_side if career_local else -1
		for entry in saved:
			if not (entry is Dictionary):
				continue
			if str(entry.get("kind", "")) == str(device.get("kind", "")) \
					and int(entry.get("device", -1)) == int(device.get("device", -2)):
				side = _side_value(str(entry.get("side", "home")))
				break
		var participant := _make_participant(device, side, i)
		participants.append(participant)
		_device_order.append(str(participant["id"]))


func _make_participant(device: Dictionary, side: int, index: int) -> Dictionary:
	return {
		"id": _row_id(device),
		"device": int(device.get("device", 0)),
		"kind": str(device.get("kind", "keyboard")),
		"name": str(device.get("name", "Device")),
		"side": side,
		"ready": false,
		"tone_index": index,
		"row": index,
	}


# Reconciles the rows with the currently connected devices. Existing rows keep
# their side/ready and their place; a new device starts in the centre and is
# appended below the others (connection order); removed devices vanish.
func _sync_participants(devices: Array = []) -> void:
	if devices.is_empty():
		devices = InputSetup.available_devices()
	var by_id := {}
	var scan_order: Array[String] = []
	for device in devices:
		if not (device is Dictionary):
			continue
		var id := _row_id(device)
		by_id[id] = device
		scan_order.append(id)
		if not _device_order.has(id):
			_device_order.append(id)
	var ordered: Array[String] = []
	for id in _device_order:
		if by_id.has(id) and not ordered.has(id):
			ordered.append(id)
	for id in scan_order:
		if not ordered.has(id):
			ordered.append(id)
	_device_order = ordered

	var previous := {}
	for participant in participants:
		previous[str(participant["id"])] = participant
	var next: Array = []
	for i in _device_order.size():
		var id := _device_order[i]
		var device: Dictionary = by_id[id]
		var participant: Dictionary
		if previous.has(id):
			participant = previous[id]
			participant["device"] = int(device.get("device", participant["device"]))
			participant["kind"] = str(device.get("kind", participant["kind"]))
			participant["name"] = str(device.get("name", participant["name"]))
		else:
			participant = _make_participant(device, 0, i)
		participant["tone_index"] = i
		participant["row"] = i
		next.append(participant)
	participants = next
	_refresh_view()


func _on_joy_connection_changed(device: int, connected: bool) -> void:
	if _committed:
		return
	var id := _row_id({"kind": "gamepad", "device": device})
	if connected:
		if not _device_order.has(id):
			_device_order.append(id)
	else:
		_device_order.erase(id)
	_sync_participants()


func _rows() -> Array:
	var result: Array = []
	for participant in participants:
		result.append({
			"id": str(participant["id"]),
			"kind": str(participant["kind"]),
			"device": int(participant["device"]),
			"name": "",
			"side": int(participant["side"]),
			"ready": bool(participant["ready"]),
			"local": true,
			"tone_index": int(participant["tone_index"]),
		})
	return result


func _refresh_view() -> void:
	view.apply_rows(_rows())


func _on_row_move(row_id: String, delta: int, _input: Dictionary) -> void:
	var participant := _participant_by_id(row_id)
	if participant.is_empty():
		return
	var spatial := _spatial_index(int(participant["side"])) + delta
	spatial = clampi(spatial, 0, 2)
	var side := _side_from_spatial(spatial)
	if side == int(participant["side"]):
		return
	participant["side"] = side
	participant["ready"] = false
	_status_key = ""
	view.set_status("")
	_refresh_view()


func _on_row_confirm(row_id: String, _input: Dictionary) -> void:
	var participant := _participant_by_id(row_id)
	if participant.is_empty():
		return
	if int(participant["side"]) == 0:
		_status_key = "sides.choose_first"
		view.set_status(UiText.t(_status_key), true)
		return
	participant["ready"] = true
	_status_key = ""
	view.set_status("")
	_refresh_view()
	if _all_ready():
		_commit()


func _on_row_cancel(row_id: String, _input: Dictionary) -> void:
	var participant := _participant_by_id(row_id)
	if participant.is_empty():
		_leave()
		return
	if bool(participant["ready"]):
		participant["ready"] = false
		_status_key = ""
		view.set_status("")
		_refresh_view()
		return
	_leave()


func _participant_by_id(row_id: String) -> Dictionary:
	for participant in participants:
		if str(participant["id"]) == row_id:
			return participant
	return {}


func _all_ready() -> bool:
	var active := 0
	for participant in participants:
		if int(participant["side"]) == 0:
			continue
		active += 1
		if not bool(participant["ready"]):
			return false
	return active > 0


func _commit() -> void:
	if _committed:
		return
	var active: Array = []
	for participant in participants:
		if int(participant["side"]) == 0:
			continue
		active.append({
			"side": "away" if int(participant["side"]) > 0 else "home",
			"kind": str(participant["kind"]),
			"device": int(participant["device"]),
			"name": str(participant["name"]),
		})
	if active.is_empty():
		_status_key = "sides.choose_first"
		view.set_status(UiText.t(_status_key), true)
		return
	_committed = true
	ShellState.set_controllers(active)
	if _is_career_local():
		var ctx := CareerSession.pending_match
		ShellState.set_teams(ctx.get("home_team", {}), ctx.get("away_team", {}))
		UiTransition.change_scene(KIT_SELECT_SCENE)
		return
	UiTransition.change_scene(TEAM_SELECT_SCENE)


func _leave() -> void:
	if _committed:
		return
	_committed = true
	if _is_career_local():
		CareerSession.clear_pending_match()
		UiTransition.change_scene_loading(CAREER_HUB_SCENE)
		return
	UiTransition.change_scene(MAIN_MENU_SCENE)


func _row_id(device: Dictionary) -> String:
	return "%s:%d" % [str(device.get("kind", "keyboard")), int(device.get("device", 0))]


func _spatial_index(side: int) -> int:
	if side < 0:
		return 0
	if side > 0:
		return 2
	return 1


func _side_from_spatial(spatial: int) -> int:
	if spatial <= 0:
		return -1
	if spatial >= 2:
		return 1
	return 0


func _side_value(side: String) -> int:
	return 1 if side == "away" else -1


func _on_locale_changed(_lang_id: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	if view != null and not _status_key.is_empty():
		view.set_status(UiText.t(_status_key), true)
