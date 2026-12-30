extends Control
# Network adapter for KitSelectView. The lobby stays in its Options phase: every
# peer walks this local kit step and then opens the existing match-options
# screen. Kit choices are local and deliberately not synchronized, so each peer
# edits both sides here exactly like the 1P flow (home, then away).

const NETWORK_MENU_SCENE := "res://scenes/network_menu.tscn"
const SIDES_SCENE := "res://scenes/network_sides.tscn"
const LOBBY_SCENE := "res://scenes/network_lobby.tscn"
const OPTIONS_SCENE := "res://scenes/network_match_hub.tscn"
const CAREER_HUB_SCENE := "res://scenes/career_hub.tscn"
const NET_SHELL := preload("res://scripts/net/net_shell.gd")
const UI_ASSETS := preload("res://scripts/data/ui_assets.gd")

@export var data_root := ""

@onready var view: KitSelectView = $KitSelectView

var catalog := KitCatalog.new()
var team_catalog := TeamCatalog.shared()
var sides: Array = []
var sides_ready := false
var active_side := 0
var back_vote: NetworkBackVote

var _input_device := {"kind": "keyboard", "device": 0}
var _last_revision := -1
var _status := ""
var _status_key := ""
var _status_error := false
var _leaving := false
var _last_signature := ""
var _back_status := ""
var _back_status_key := ""


func _ready() -> void:
	add_to_group(&"ui_shell")
	theme = UiTheme.load_or_build()
	view.side_move_requested.connect(_on_side_move)
	view.side_confirm_requested.connect(_on_side_confirm)
	view.side_cancel_requested.connect(_on_side_cancel)
	view.back_requested.connect(_back)
	view.retry_requested.connect(_reload)
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed"):
		ui_locale.locale_changed.connect(_on_locale_changed)
	_setup_back_vote()
	_load_data()
	_poll_lobby()
	if DisplayServer.get_name() != "headless":
		for path in [OPTIONS_SCENE, SIDES_SCENE, LOBBY_SCENE, NETWORK_MENU_SCENE]:
			ResourceLoader.load_threaded_request(path, "PackedScene")
	set_process(true)


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)
	for path in [OPTIONS_SCENE, SIDES_SCENE, LOBBY_SCENE, NETWORK_MENU_SCENE]:
		if ResourceLoader.load_threaded_get_status(path) \
				== ResourceLoader.THREAD_LOAD_LOADED:
			ResourceLoader.load_threaded_get(path)


func _is_career_mode() -> bool:
	var info := NET_SHELL.lobby(get_tree())
	var lobby: Dictionary = info.get("lobby", {})
	return bool(lobby.get("career_mode", false)) or not CareerSession.pending_match.is_empty()


func _setup_back_vote() -> void:
	back_vote = NetworkBackVote.new()
	back_vote.name = "BackVote"
	_back_vote_parent().add_child(back_vote)
	back_vote.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	back_vote.setup(NetworkBackVote.VOTE_BACK_TO_SIDES if _is_career_mode() \
		else NetworkBackVote.VOTE_BACK_TO_TEAMS)
	back_vote.action_agreed.connect(_on_back_agreed)
	back_vote.state_changed.connect(_on_back_status)
	if NetShell.is_active(get_tree()):
		back_vote.clear_server_vote()


func _back_vote_parent() -> Control:
	return view.design if view != null and view.design != null else self


func _load_data() -> void:

	_status = ""
	_status_key = ""
	_status_error = false
	if not catalog.load_data_root(data_root):
		_status = catalog.error
		_status_error = true
	if _is_career_mode() or not ShellState.has_selection():
		_populate_teams_from_lobby()
	if not ShellState.has_selection():
		_status_key = "kits.err.choose_both"
		_status = UiText.t(_status_key)
		_status_error = true
		sides = [_side_model(0), _side_model(1)]
		sides_ready = true
		_refresh()
		return
	sides = [_side_model(0), _side_model(1)]
	active_side = 0
	for side in sides:
		var index := int(side["side"])
		var team: Dictionary = ShellState.home_team if index == 0 else ShellState.away_team
		side["team"] = team.duplicate(true)
		side["team_texture"] = UI_ASSETS.usable_texture(UI_ASSETS.team_logo(team))
		side["kits"] = catalog.kits_for(team)
		var selected: Dictionary = ShellState.kit_for(index)
		var kit_index := catalog.kit_index(side["kits"], str(selected.get("id", "")))
		if kit_index < 0:
			if index == 0:
				kit_index = 0
			else:
				var home_kits: Array = sides[0]["kits"]
				var home_kit: Dictionary = home_kits[clampi(int(sides[0]["kit_index"]), 0,
					home_kits.size() - 1)] if not home_kits.is_empty() else {}
				kit_index = catalog.default_away_index(side["kits"], home_kit)
		side["kit_index"] = clampi(kit_index, 0, maxi(0, (side["kits"] as Array).size() - 1))
		side["ready"] = false
	sides_ready = true
	_refresh()


func _populate_teams_from_lobby() -> void:
	if _is_career_mode():
		var home_team: Dictionary = {}
		var away_team: Dictionary = {}
		if not CareerSession.pending_match.is_empty():
			home_team = CareerSession.pending_match.get("home_team", {})
			away_team = CareerSession.pending_match.get("away_team", {})
		else:
			var runtime := NET_SHELL.active_runtime(get_tree())
			if runtime == null:
				return
			var decoded := CareerPayloadCodec.decode_teams(String(runtime.net_get_career_payload()))
			if decoded.is_empty():
				return
			home_team = decoded.get("home", {})
			away_team = decoded.get("away", {})
		if not home_team.is_empty() and not away_team.is_empty():
			var home_id := int(home_team.get("id", home_team.get("database_id", 0)))
			var away_id := int(away_team.get("id", away_team.get("database_id", 0)))
			if not ShellState.has_selection() \
					or int(ShellState.home_team.get("id", 0)) != home_id \
					or int(ShellState.away_team.get("id", 0)) != away_id:
				ShellState.set_teams(home_team, away_team)
			else:
				ShellState.home_team = home_team.duplicate(true)
				ShellState.away_team = away_team.duplicate(true)
		return
	var info := NET_SHELL.lobby(get_tree())
	var lobby: Dictionary = info.get("lobby", {})
	var ids: Array = lobby.get("team_ids", [])
	if ids.size() != 2 or int(ids[0]) <= 0 or int(ids[1]) <= 0:
		return
	if not team_catalog.load_data_root(data_root):
		return
	var home := team_catalog.team_by_id(int(ids[0]))
	var away := team_catalog.team_by_id(int(ids[1]))
	if not home.is_empty() and not away.is_empty():
		ShellState.set_teams(home, away)


func _reload() -> void:
	_last_signature = ""
	_load_data()
	if not _status_error:
		_last_revision = -1
		_poll_lobby()


func _side_model(side: int) -> Dictionary:
	return {
		"side": side,
		"team": {},
		"team_texture": null,
		"kits": [],
		"kit_index": 0,
		"ready": false,
		"live": false,
		"editable": false,
		"device": _input_device.duplicate(true),
	}


func _poll_lobby() -> void:
	if _leaving or not sides_ready:
		return
	var info := NET_SHELL.lobby(get_tree())
	if info.is_empty() or not bool(info.get("active", false)):
		_leave_session()
		return
	if bool(info.get("is_client", false)) and int(info.get("connection", 0)) == 0:
		_leave_session()
		return
	var lobby: Dictionary = info.get("lobby", {})
	var phase := int(lobby.get("phase", -1))
	if phase == 0:
		_leaving = true
		UiTransition.change_scene_when_ready(SIDES_SCENE)
		return
	if phase == 1:
		_leaving = true
		UiTransition.change_scene_when_ready(LOBBY_SCENE)
		return
	if phase != 2:
		_leave_session()
		return

	var revision := int(lobby.get("revision", -1))
	if revision != _last_revision:
		_last_revision = revision
	_apply_live_flags()
	_refresh()


func _apply_live_flags() -> void:
	for side in sides:
		var index := int(side["side"])
		var editable := not _status_error and index == active_side
		side["editable"] = editable
		side["live"] = editable and not bool(side["ready"])
		side["device"] = _input_device.duplicate(true)


func _refresh() -> void:
	if view == null:
		return
	_apply_live_flags()
	var signature := _signature()
	if signature == _last_signature:
		return
	_last_signature = signature
	view.setup(_build_state(), {
		"back_label": "back",
		"status": _effective_status(),
		"status_error": _status_error and _back_status.is_empty(),
	})


func _effective_status() -> String:
	return _back_status if not _back_status.is_empty() else _status


func _signature() -> String:
	var parts: Array[String] = [str(_status), str(_status_error), str(_back_status)]
	for side in sides:
			parts.append("%s/%d/%d/%d/%d" % [str((side["team"] as Dictionary).get("name", "")),
			(side["kits"] as Array).size(), int(side["kit_index"]),
			1 if bool(side["ready"]) else 0, 1 if bool(side["editable"]) else 0])
	return "|".join(parts)


func _build_state() -> Dictionary:
	var side_states: Array = []
	for side in sides:
		var index := int(side["side"])
		var kits: Array = side["kits"]
		var kit: Dictionary = kits[clampi(int(side["kit_index"]), 0, maxi(0, kits.size() - 1))] \
			if not kits.is_empty() else {}
		side_states.append({
			"side": index,
			"label": UiText.t("common.home") if index == 0 else UiText.t("common.away"),
			"team": {
				"name": str((side["team"] as Dictionary).get("name", "")),
				"texture": side["team_texture"],
			},
			"kits": kits,
			"kit_index": int(side["kit_index"]),
			"ready": bool(side["ready"]),
			"live": bool(side["live"]),
			"editable": bool(side["editable"]),
			"device": side["device"],
			"choices": {"kits": kits.size()},
			"kit": kit,
		})
	var home_state: Dictionary = side_states[0]
	var away_state: Dictionary = side_states[1]
	return {
		"sides": side_states,
		"preview": {
			"home": {"name": home_state["team"]["name"], "kit": home_state["kit"]},
			"away": {"name": away_state["team"]["name"], "kit": away_state["kit"]},
		},
		"status": _effective_status(),
		"status_error": _status_error and _back_status.is_empty(),
		"error": _status_error,
	}


func _note_input(input: Dictionary) -> void:
	# Side select owns the match device; kits only route their own cursor.
	_input_device = {
		"kind": str(input.get("kind", "keyboard")),
		"device": int(input.get("device", 0)),
	}


func _on_side_move(side: int, delta: int, input: Dictionary) -> void:
	_note_input(input)
	var model: Dictionary = sides[side]
	if _status_error or bool(model["ready"]) or not bool(model["live"]) or delta == 0:
		return
	var kits: Array = model["kits"]
	if kits.size() < 2:
		return
	model["kit_index"] = posmod(int(model["kit_index"]) + delta, kits.size())
	_status = ""
	_status_key = ""
	_status_error = false
	_refresh()


func _on_side_confirm(side: int, input: Dictionary) -> void:
	_note_input(input)
	var model: Dictionary = sides[side]
	if _status_error:
		_reload()
		return
	if bool(model["ready"]) or not bool(model["editable"]):
		return
	if (model["kits"] as Array).is_empty():
		_status_key = "kits.err.no_kits"
		_status = UiText.t(_status_key)
		_status_error = false
		_refresh()
		return
	model["ready"] = true
	_store_kit(side)
	_status = ""
	_status_key = ""
	_status_error = false
	if side == active_side:
		active_side = 1 - active_side
	_refresh()
	if _local_sides_ready():
		_continue()


func _on_side_cancel(side: int, input: Dictionary) -> void:
	_note_input(input)
	var model: Dictionary = sides[side]
	if bool(model["ready"]):
		model["ready"] = false
		active_side = side
		_status = ""
		_status_key = ""
		_status_error = false
		_refresh()
		return
	var other := 1 - side
	if other >= 0 and other < sides.size() and bool(sides[other]["ready"]):
		sides[other]["ready"] = false
		active_side = other
		_refresh()
		return
	_back()


func _store_kit(side: int) -> void:
	var model: Dictionary = sides[side]
	var kits: Array = model["kits"]
	if kits.is_empty():
		return
	var kit: Dictionary = kits[clampi(int(model["kit_index"]), 0, kits.size() - 1)]
	ShellState.set_kit(side, kit)


func _local_sides_ready() -> bool:
	if sides.size() != 2:
		return false
	for side in sides:
		if not bool(side["ready"]):
			return false
	return true


func _continue() -> void:
	if _leaving:
		return
	for side in 2:
		if ShellState.kit_for(int(side)).is_empty():
			var team: Dictionary = ShellState.home_team if int(side) == 0 else ShellState.away_team
			ShellState.set_kit(int(side), catalog.default_kit(team, int(side)))
	if back_vote != null:
		back_vote.withdraw()
	_leaving = true
	UiTransition.change_scene_when_ready(OPTIONS_SCENE)


func _back() -> void:
	if _leaving:
		return
	if back_vote != null:
		back_vote.request()
		return
	_status_key = "net.back.to_teams_short"
	_status = UiText.t(_status_key)
	_status_error = false
	NET_SHELL.action(get_tree(), "backtoteams", 0, 0, 0)
	_refresh()


func _on_back_agreed(action: int) -> void:
	if action == NetworkBackVote.VOTE_LEAVE_SESSION:
		_leave_session()
	elif action == NetworkBackVote.VOTE_BACK_TO_SIDES or _is_career_mode():
		_back_status_key = "net.back.to_sides"
		_back_status = UiText.t(_back_status_key)
		_refresh()
	else:
		_back_status_key = "net.back.to_teams"
		_back_status = UiText.t(_back_status_key)
		_refresh()


func _on_back_status(status: String) -> void:
	_back_status_key = ""
	_back_status = status
	_refresh()


func _on_locale_changed(_lang_id: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	if not _status_key.is_empty():
		_status = UiText.t(_status_key)
	if not _back_status_key.is_empty():
		_back_status = UiText.t(_back_status_key)
	_last_signature = ""
	_refresh()


func _leave_session() -> void:
	if _leaving:
		return
	_leaving = true
	if back_vote != null:
		back_vote.withdraw()
	if NET_SHELL.is_active(get_tree()):
		NET_SHELL.leave(get_tree())
	if not CareerSession.pending_match.is_empty():
		CareerSession.clear_pending_match()
		UiTransition.change_scene_loading_when_ready(CAREER_HUB_SCENE)
		return
	UiTransition.change_scene_when_ready(NETWORK_MENU_SCENE)


func _process(_delta: float) -> void:
	_poll_lobby()

