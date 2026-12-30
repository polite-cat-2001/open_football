extends Control

# Network adapter for SideSelectView: mirrored player rows, sides and ready are
# the host-authoritative lobby, not local devices. `resume_mode` is the in-match
# overlay (the original page opened with isInGame/resumeOnClose): it never
# leaves the session, only commits/cancels the side select and gets out.
# Back here is a local leave: the peer drops the session alone (the other peer
# keeps the lobby and can be rejoined) instead of asking LEAVE TOO/STAY.

signal closed

const NETWORK_MENU_SCENE := "res://scenes/network_menu.tscn"
const MAIN_MENU_SCENE := "res://scenes/main_menu.tscn"
const LOBBY_SCENE := "res://scenes/network_lobby.tscn"
const KIT_SCENE := "res://scenes/network_kit_select.tscn"
const CAREER_HUB_SCENE := "res://scenes/career_hub.tscn"
const MATCH_SCENE := "res://scenes/gpf_slice.tscn"
const NET_SHELL := preload("res://scripts/net/net_shell.gd")
const NETWORK_MATCH := preload("res://scripts/net/network_match.gd")

const RESUME_STATUS_SECONDS := 5.0

# Set by the in-match caller before the node enters the tree: the overlay is a
# mirrored resume page over the frozen match, not a lobby screen.
var resume_mode := false

@onready var view: SideSelectView = $SideSelectView

var participants: Array = []

var _player_ids: Array = []
var _last_device := -1
var _device_locked := false
var _guest_assigned := false
var _leaving := false
var _entering_match := false
var _saw_side_select := false
var _committed := false
var _cancel_requested := false
# A peer dropped while this in-match page is open. Leaving here used to close
# the page onto a dead pause, so the exit is blocked until the peer returns or
# the host confirms the current roster (READY commits it).
var _missing_peer := false
var _closing := false
var _status_text := ""
var _status_key := ""
var _status_until_ms := 0
var _teams_signature := ""
var _career_own_side := ""
var _datapack_mismatch := false
var _datapack_info: Dictionary = {}
var _dp_banner: PanelContainer = null


func _ready() -> void:
	add_to_group(&"ui_shell")
	theme = UiTheme.load_or_build()
	# The match scene is loaded from here in a moment; keep the heavy load off the
	# frame that raises the loader curtain.
	ResourceLoader.load_threaded_request(MATCH_SCENE)
	view.set_overlay_mode(resume_mode)
	view.setup([], {
		"input_mode": "local_player",
		"show_names": true,
		"row_layout": "stack",
		"back_label": "back" if resume_mode else "leave",
	})
	view.row_move_requested.connect(_on_row_move)
	view.row_confirm_requested.connect(_on_row_confirm)
	view.row_cancel_requested.connect(_on_row_cancel)
	view.back_requested.connect(_on_back)
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed"):
		ui_locale.locale_changed.connect(_on_locale_changed)
	if not resume_mode:
		_dp_banner = NET_SHELL.build_datapack_banner(self, _on_switch_datapack)
	var init_info := NET_SHELL.lobby(get_tree())
	var init_lobby: Dictionary = init_info.get("lobby", {})
	# A client joining an already-running match (side_select == true) waits for
	# MatchSetup: put the curtain up at once so the pre-match side select cannot
	# flash before the match takes over. For a normal pre-match lobby, skip the
	# curtain so the scene crossfade is not interrupted by a 1-frame dark flash.
	if not resume_mode and bool(init_info.get("is_client", false)) \
			and bool(init_lobby.get("side_select", false)):
		_show_connecting()
	var endpoint := NET_SHELL.lobby_endpoint(get_tree())
	if not endpoint.is_empty():
		view.set_lobby_endpoint(endpoint)
	_poll_lobby()
	if not resume_mode and DisplayServer.get_name() != "headless":
		var next_lobby_scene := KIT_SCENE if bool(init_lobby.get("career_mode", false)) \
			or not CareerSession.pending_match.is_empty() else LOBBY_SCENE
		for path in [next_lobby_scene, NETWORK_MENU_SCENE]:
			ResourceLoader.load_threaded_request(path, "PackedScene")
	set_process(true)


func _show_connecting() -> void:
	var busy := get_node_or_null("/root/UiBusy")
	if busy == null:
		return
	busy.call("begin_named", &"net_connect", -1, Color(-1.0, 0.0, 0.0, 0.0),
		true, false, _cancel_connecting)


func _hide_connecting() -> void:
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("end_named", &"net_connect")


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)
	_hide_connecting()
	for path in [KIT_SCENE, LOBBY_SCENE, NETWORK_MENU_SCENE]:
		if ResourceLoader.load_threaded_get_status(path) \
				== ResourceLoader.THREAD_LOAD_LOADED:
			ResourceLoader.load_threaded_get(path)


# The peer never reached the match, so leaving needs no vote from the host: drop
# the session and go back to the main menu behind the fading curtain.
func _cancel_connecting() -> void:
	if _leaving:
		return
	_leaving = true
	if NET_SHELL.is_active(get_tree()):
		NET_SHELL.leave(get_tree())
	for attempt in 120:
		if not is_inside_tree():
			return
		UiTransition.change_scene(MAIN_MENU_SCENE)
		await get_tree().process_frame
		if UiTransition.is_busy():
			break
	_hide_connecting()


func _rows() -> Array:
	var result: Array = []
	for i in participants.size():
		var participant: Dictionary = participants[i]
		result.append({
			"id": "player:%d" % int(participant.get("id", -1)),
			"kind": "gamepad" if int(participant.get("device", 0)) == 1 else "keyboard",
			"device": int(participant.get("device", 0)),
			"name": str(participant.get("name", "")),
			"side": int(participant.get("side", 0)),
			"ready": bool(participant.get("ready", false)),
			"local": bool(participant.get("is_local", false)),
			"tone_index": i,
		})
	return result


func _apply_rows() -> void:
	view.apply_rows(_rows())


func _poll_lobby() -> void:
	if _leaving or _entering_match or _closing:
		return
	if resume_mode:
		_poll_resume()
		return
	var info := NET_SHELL.lobby(get_tree())
	if info.is_empty() or not bool(info.get("active", false)):
		_leave()
		return
	if bool(info.get("is_client", false)) and int(info.get("connection", 0)) == 0:
		_leave()
		return

	var lobby: Dictionary = info.get("lobby", {})
	var career_mode := bool(lobby.get("career_mode", false))
	_sync_career_teams(lobby)
	_refresh_players(info, lobby)
	_assign_guest_side(info)
	_update_datapack_check(info, lobby)
	# A running match keeps the curtain up until the match scene closes it; a normal
	# pre-match lobby has nothing to wait for, so reveal this screen.
	if _datapack_mismatch or not bool(lobby.get("side_select", false)):
		_hide_connecting()

	if _datapack_mismatch:
		return

	var phase := int(lobby.get("phase", -1))
	if career_mode and phase == 2:
		_leaving = true
		_hide_connecting()
		UiTransition.change_scene_when_ready(KIT_SCENE)
		return
	if not career_mode and phase == 1:
		_leaving = true
		_hide_connecting()
		UiTransition.change_scene_when_ready(LOBBY_SCENE)
		return

	if bool(info.get("is_client", false)):
		var runtime := NET_SHELL.active_runtime(get_tree())
		if runtime != null:
			var setup: Dictionary = runtime.net_take_match_setup()
			if not setup.is_empty():
				_enter_match(setup, lobby)


func _update_datapack_check(info: Dictionary, lobby: Dictionary) -> void:
	if resume_mode or bool(info.get("is_host", false)) or bool(lobby.get("career_mode", false)):
		_datapack_mismatch = false
		_datapack_info = {}
		NET_SHELL.update_datapack_banner(_dp_banner, {"mismatch": false})
		return
	_datapack_info = NET_SHELL.check_lobby_datapack(lobby)
	_datapack_mismatch = bool(_datapack_info.get("mismatch", false))
	NET_SHELL.update_datapack_banner(_dp_banner, _datapack_info)


func _on_switch_datapack() -> void:
	var host_id := str(_datapack_info.get("host_id", ""))
	if host_id.is_empty():
		return
	if NET_SHELL.switch_to_datapack(host_id):
		_datapack_mismatch = false
		_datapack_info = {}
		NET_SHELL.update_datapack_banner(_dp_banner, {"mismatch": false})
		_poll_lobby()


# The in-match page: NetworkSideSelectBackend::Process/PollClosed. The host
# commits once every peer (spectators included) is ready; a client waits for
# the mirrored flag to clear. Leaving the connection is not an option here.
func _poll_resume() -> void:
	var info := NET_SHELL.lobby(get_tree())
	if info.is_empty() or not bool(info.get("active", false)):
		_close_resume()
		return
	if bool(info.get("is_client", false)) and int(info.get("connection", 0)) == 0:
		_close_resume()
		return

	var lobby: Dictionary = info.get("lobby", {})
	_sync_career_teams(lobby)
	_refresh_players(info, lobby)
	var side_select := bool(lobby.get("side_select", false))
	if side_select:
		_saw_side_select = true
	if _saw_side_select and not side_select:
		_close_resume()
		return
	if not side_select:
		return

	if not _committed and not _cancel_requested and bool(info.get("is_host", false)) \
			and _all_ready():
		_committed = true
		_set_status_key("net.sides.starting", 0.0)
		var runtime := NET_SHELL.active_runtime(get_tree())
		if runtime != null:
			runtime.net_side_select_commit()


func _refresh_players(info: Dictionary, lobby: Dictionary) -> void:
	var players: Array = lobby.get("players", [])
	var ids: Array = []
	var new_participants: Array = []
	var local_id := int(info.get("local_id", -1))
	for player in players:
		var id := int(player.get("id", -1))
		ids.append(id)
		new_participants.append({
			"id": id,
			"name": str(player.get("name", "")),
			"side": _net_to_side(int(player.get("side", 2))),
			"ready": bool(player.get("ready", false)),
			"device": int(player.get("device", 0)),
			"is_local": id == local_id,
		})
	participants = new_participants

	var previous_ids := _player_ids
	var roster_changed := ids != _player_ids
	_player_ids = ids
	_apply_rows()
	if resume_mode and roster_changed and not previous_ids.is_empty():
		_note_roster_change(previous_ids, ids)


func _note_roster_change(previous_ids: Array, ids: Array) -> void:
	for id in previous_ids:
		if not ids.has(id):
			_missing_peer = true
			_set_status_key("net.sides.player_disconnected", RESUME_STATUS_SECONDS)
			return
	for id in ids:
		if not previous_ids.has(id):
			_missing_peer = false
			_set_status_key("net.sides.player_joined", RESUME_STATUS_SECONDS)
			return


func set_missing_peer(missing: bool) -> void:
	_missing_peer = missing


func _all_ready() -> bool:
	# NetworkSideSelectBackend::AllReady: every player row, spectators too.
	if participants.is_empty():
		return false
	for participant in participants:
		if not bool(participant.get("ready", false)):
			return false
	return true


func set_status(text: String, seconds: float = RESUME_STATUS_SECONDS) -> void:
	_status_key = ""
	_set_status(text, seconds)


func _set_status_key(key: String, seconds: float) -> void:
	_status_key = key
	_set_status(UiText.t(key), seconds)


func _set_status(text: String, seconds: float) -> void:
	_status_text = text
	_status_until_ms = (Time.get_ticks_msec() + int(seconds * 1000.0)) if seconds > 0.0 else 0
	if view != null:
		view.set_status(text)


func _refresh_status() -> void:
	if _status_text.is_empty():
		return
	if _status_until_ms != 0 and Time.get_ticks_msec() < _status_until_ms:
		return
	_status_text = ""
	_status_key = ""
	if view != null:
		view.set_status("")


func _cancel_resume() -> void:
	# NetworkSideSelectBackend::Cancel: the host applies the sides and stays
	# paused (returning to the pause menu so it can quit or resume against AI);
	# a client asks the host and waits for the mirrored flag to clear.
	if _closing or _cancel_requested:
		return
	var info := NET_SHELL.lobby(get_tree())
	var is_host := bool(info.get("is_host", false))
	if _missing_peer and not is_host:
		# The freed side is AI-only until the peer returns; leaving here closed
		# the page onto a paused match that did not respond. Wait for the rejoin
		# or READY up to confirm the current roster and continue.
		_set_status_key("net.sides.rival_disconnected", RESUME_STATUS_SECONDS)
		return
	_cancel_requested = true
	_set_status_key("net.sides.leaving", 0.0)
	var runtime := NET_SHELL.active_runtime(get_tree())
	if runtime != null:
		runtime.net_side_select_cancel()


func _close_resume() -> void:
	if _closing:
		return
	_closing = true
	closed.emit()


func _enter_match(setup: Dictionary, lobby: Dictionary) -> void:
	if _entering_match:
		return
	var runtime := NET_SHELL.active_runtime(get_tree())
	if bool(lobby.get("career_mode", false)):
		if runtime == null:
			view.set_status(UiText.t("net.err.session_gone"), true)
			return
		var payload := String(runtime.net_get_career_payload())
		var decoded_teams := CareerPayloadCodec.decode_teams(payload)
		if decoded_teams.is_empty():
			view.set_status(CareerPayloadCodec.last_error if not CareerPayloadCodec.last_error.is_empty() else UiText.t("net.err.career_payload_missing"), true)
			return
		_sync_shell_teams(decoded_teams.get("home", {}), decoded_teams.get("away", {}))
		var local_kits := {"home": ShellState.kit_home, "away": ShellState.kit_away}
		var career_pkg := CareerPayloadCodec.decode_package(payload, local_kits)
		if career_pkg.is_empty():
			view.set_status(CareerPayloadCodec.last_error if not CareerPayloadCodec.last_error.is_empty() else UiText.t("net.err.career_payload_invalid"), true)
			return
		runtime.clear_prematch_plan_data()
		ShellState.set_match_package(career_pkg)
		if not bool(runtime.set_match_package(career_pkg)):
			view.set_status(String(runtime.get_last_error()), true)
			return
	else:
		var options := {
			"difficulty": float(lobby.get("match_difficulty", 0.8)),
			"duration": float(lobby.get("match_duration", 1.0)),
		}
		var package := NETWORK_MATCH.apply_setup(get_tree(), runtime, setup, options)
		if package.is_empty():
			view.set_status(NETWORK_MATCH.error, true)
			return
	# `UiTransition` silently drops a scene change requested while its own
	# animation is still running — a peer that joins a running match gets
	# MatchSetup in the middle of the screen fade. Without the retry the screen
	# stayed here forever: the poll and the cursor were dead, the row frozen.
	_entering_match = true
	for attempt in 120:
		if not is_inside_tree():
			return
		if UiTransition.change_scene_loading(MATCH_SCENE):
			_hide_connecting()
			return
		await get_tree().process_frame
	_entering_match = false
	_hide_connecting()
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("end_named", &"scene_load")
	view.set_status(UiText.t("net.sides.enter_failed"), true)


func _process(_delta: float) -> void:
	if resume_mode:
		_refresh_status()
	_poll_lobby()


func _local_participant() -> Dictionary:
	for participant in participants:
		if bool(participant.get("is_local", false)):
			return participant
	return {}


# A joining client takes the opponent side by default (away in normal LAN, or
# whichever side is NOT the career host's club in career mode); either player
# can still move sides on this screen afterwards.
func _assign_guest_side(info: Dictionary) -> void:
	if _guest_assigned or not bool(info.get("is_client", false)):
		return
	var local := _local_participant()
	if local.is_empty() or int(local.get("side", 0)) != 0:
		return
	var lobby: Dictionary = info.get("lobby", {})
	var target_net_side := 1
	if bool(lobby.get("career_mode", false)):
		if _career_own_side.is_empty():
			return
		target_net_side = 0 if _career_own_side == "away" else 1
	_guest_assigned = true
	NET_SHELL.action(get_tree(), "set_side", target_net_side, 0, 0)


func _on_row_move(_row_id: String, delta: int, input: Dictionary) -> void:
	if _leaving or _entering_match or _closing:
		return
	# The side control picks the device for the match; READY only confirms it.
	_device_locked = true
	_note_input(input)
	var local := _local_participant()
	if local.is_empty():
		return
	var current := int(local.get("side", 0))
	var spatial := _spatial_index(current) + delta
	spatial = clampi(spatial, 0, 2)
	var side := _side_from_spatial(spatial)
	if side == current:
		return
	NET_SHELL.action(get_tree(), "set_side", _side_to_net(side), 0, 0)


func _on_row_confirm(_row_id: String, input: Dictionary) -> void:
	if _leaving or _entering_match or _closing:
		return
	# A different device may press READY; only a side move may rebind the match.
	if not _device_locked:
		_note_input(input)
	_toggle_ready()


func _on_row_cancel(_row_id: String, _input: Dictionary) -> void:
	if _leaving or _entering_match or _closing:
		return
	if resume_mode:
		_cancel_resume()
		return
	var local := _local_participant()
	if not local.is_empty() and bool(local.get("ready", false)):
		NET_SHELL.action(get_tree(), "set_ready", 0, 0, 0)
		return
	# Not ready yet: cancel leaves the session (a ready row only un-readies).
	_leave()


func _on_back() -> void:
	if resume_mode:
		_cancel_resume()
		return
	_leave()


func _note_input(input: Dictionary) -> void:
	var kind := str(input.get("kind", "keyboard"))
	_send_device(0 if kind == "keyboard" else 1)
	NET_SHELL.note_local_device(get_tree(), kind, int(input.get("device", 0)))
	if resume_mode:
		# Mid-match side selection: rebuild the match scene's device -> slot map.
		var scene := get_tree().current_scene
		if scene != null and scene.has_method("sync_input_slots"):
			scene.call("sync_input_slots")


func _toggle_ready() -> void:
	if not resume_mode and _datapack_mismatch:
		if view != null:
			var msg := str(_datapack_info.get("message", ""))
			if msg.is_empty():
				msg = UiText.t("net.err.datapack_mismatch")
			view.set_status(msg)
		return
	var local := _local_participant()
	if local.is_empty():
		return
	NET_SHELL.action(get_tree(), "set_ready", 0, 0 if bool(local.get("ready", false)) else 1, 0)


func _send_device(device: int) -> void:
	if device == _last_device:
		return
	_last_device = device
	NET_SHELL.action(get_tree(), "set_device", 0, device, 0)


func _leave() -> void:
	if _leaving:
		return
	_leaving = true
	_hide_connecting()
	if NET_SHELL.is_active(get_tree()):
		NET_SHELL.leave(get_tree())
	if not CareerSession.pending_match.is_empty():
		CareerSession.clear_pending_match()
		UiTransition.change_scene_loading_when_ready(CAREER_HUB_SCENE)
		return
	UiTransition.change_scene_when_ready(NETWORK_MENU_SCENE)


func _sync_career_teams(lobby: Dictionary) -> void:
	if not bool(lobby.get("career_mode", false)):
		return
	var home_team: Dictionary = {}
	var away_team: Dictionary = {}
	var own_side := "home"
	if not CareerSession.pending_match.is_empty():
		home_team = CareerSession.pending_match.get("home_team", {})
		away_team = CareerSession.pending_match.get("away_team", {})
		own_side = str(CareerSession.pending_match.get("own_side", "home"))
	else:
		var runtime := NET_SHELL.active_runtime(get_tree())
		if runtime == null:
			return
		var payload := String(runtime.net_get_career_payload())
		if payload.is_empty():
			return
		var decoded := CareerPayloadCodec.decode_teams(payload)
		if decoded.is_empty():
			return
		home_team = decoded.get("home", {})
		away_team = decoded.get("away", {})
		own_side = str(decoded.get("own_side", "home"))
		_sync_shell_teams(home_team, away_team)
	if home_team.is_empty() or away_team.is_empty():
		return
	_career_own_side = own_side
	var signature := "%d|%d|%s|%s|%s" % [
		int(home_team.get("id", home_team.get("database_id", 0))),
		int(away_team.get("id", away_team.get("database_id", 0))),
		str(home_team.get("name", "")),
		str(away_team.get("name", "")),
		own_side,
	]
	if signature == _teams_signature:
		return
	_teams_signature = signature
	view.set_teams({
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
	})


func _sync_shell_teams(home: Dictionary, away: Dictionary) -> void:
	if home.is_empty() or away.is_empty():
		return
	var home_id := int(home.get("id", home.get("database_id", 0)))
	var away_id := int(away.get("id", away.get("database_id", 0)))
	if not ShellState.has_selection() \
			or int(ShellState.home_team.get("id", 0)) != home_id \
			or int(ShellState.away_team.get("id", 0)) != away_id:
		ShellState.set_teams(home, away)
	else:
		ShellState.home_team = home.duplicate(true)
		ShellState.away_team = away.duplicate(true)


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


func _net_to_side(side: int) -> int:
	if side == 0:
		return -1
	if side == 1:
		return 1
	return 0


func _side_to_net(side: int) -> int:
	if side < 0:
		return 0
	if side > 0:
		return 1
	return 2


func _on_locale_changed(_lang_id: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	if not _status_key.is_empty() and view != null:
		_status_text = UiText.t(_status_key)
		view.set_status(_status_text)

