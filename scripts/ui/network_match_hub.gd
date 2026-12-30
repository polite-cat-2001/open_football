extends Control
# Network adapter for the shared MatchHubView. The lobby owns the teams, the
# sides and the kickoff options; the host alone edits the options and starts.
# The client mirrors the lobby snapshot and waits for MatchSetup.

const MAIN_MENU_SCENE := "res://scenes/main_menu.tscn"
const NETWORK_MENU_SCENE := "res://scenes/network_menu.tscn"
const SIDES_SCENE := "res://scenes/network_sides.tscn"
const LOBBY_SCENE := "res://scenes/network_lobby.tscn"
const KIT_SCENE := "res://scenes/network_kit_select.tscn"
const CAREER_HUB_SCENE := "res://scenes/career_hub.tscn"
const MATCH_SCENE := "res://scenes/gpf_slice.tscn"
const NET_SHELL := preload("res://scripts/net/net_shell.gd")
const NETWORK_MATCH := preload("res://scripts/net/network_match.gd")

@export var data_root := ""

@onready var view: MatchHubView = $MatchHubView

var catalog := TeamCatalog.shared()
var kit_catalog := KitCatalog.new()

var home_lineup: MatchLineup
var away_lineup: MatchLineup
var back_vote: NetworkBackVote

var _host := false
var _local_id := -1
var _lobby: Dictionary = {}
var _status := ""
var _status_key := ""
var _back_status := ""
var _back_status_key := ""
var _leaving := false
var _match_started := false
var _last_revision := -1
var _start_vote := false
var _last_options: Dictionary = {}
var _plan_team := -1
var _career_mode := false
var _career_competition := ""
var _datapack_mismatch := false
var _datapack_info: Dictionary = {}
var _dp_banner: PanelContainer = null
var _bundle_sync_status := ""
var _bundle_sync_key := ""
var _bundle_sync_params: Dictionary = {}
var _bundle_sent_sig := ""
var _bundle_received := false
var _bundle_failed := false


func _ready() -> void:
	var init_info := NET_SHELL.lobby(get_tree())
	_lobby = init_info.get("lobby", {})
	_host = bool(init_info.get("is_host", false))
	_local_id = int(init_info.get("local_id", -1))
	_career_mode = bool(_lobby.get("career_mode", false)) or not CareerSession.pending_match.is_empty()
	view.start_requested.connect(_on_start_requested)
	view.back_requested.connect(_on_back_requested)
	view.game_plan_requested.connect(_on_game_plan_requested)
	view.options_requested.connect(_on_options_requested)
	view.lineup_changed.connect(_on_lineups_changed)
	view.option_changed.connect(_on_option_changed)
	view.exit_requested.connect(_on_exit_requested)
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed"):
		ui_locale.locale_changed.connect(_on_locale_changed)
	_setup_back_vote()
	_dp_banner = NET_SHELL.build_datapack_banner(self, _on_switch_datapack)
	_load_data()
	# START MATCH is a few seconds away at best: load the heavy match scene in the
	# background now, so the curtain does not freeze on it. Also warm neighbouring
	# shell screens so back/exit swaps crossfade smoothly.
	ResourceLoader.load_threaded_request(MATCH_SCENE)
	if DisplayServer.get_name() != "headless":
		for path in [KIT_SCENE, SIDES_SCENE, LOBBY_SCENE, MAIN_MENU_SCENE, NETWORK_MENU_SCENE]:
			ResourceLoader.load_threaded_request(path, "PackedScene")
	_poll_lobby()
	set_process(true)


func _is_career_host() -> bool:
	return _career_mode and _host \
		and not CareerSession.pending_match.is_empty() \
		and CareerSession.career != null


func _setup_back_vote() -> void:
	back_vote = NetworkBackVote.new()
	back_vote.name = "BackVote"
	_back_vote_parent().add_child(back_vote)
	back_vote.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	back_vote.setup(NetworkBackVote.VOTE_BACK_TO_SIDES if _career_mode \
		else NetworkBackVote.VOTE_BACK_TO_TEAMS)
	back_vote.action_agreed.connect(_on_back_agreed)
	back_vote.state_changed.connect(_on_back_status)
	if NetShell.is_active(get_tree()):
		back_vote.clear_server_vote()


func _back_vote_parent() -> Control:
	return view.design if view != null and view.design != null else self


func _load_data() -> void:
	kit_catalog.load_data_root(data_root)
	if _career_mode:
		if not _load_career_data():
			_leave_session()
			return
		_apply_plan_team()
		_ensure_network_package(true)
		return
	var info := NET_SHELL.lobby(get_tree())
	if not info.is_empty():
		_update_datapack_check(info, info.get("lobby", {}))
		if _datapack_mismatch:
			return
	if not catalog.load_data_root(data_root):
		_leave_session()
		return
	if not _populate_teams_from_lobby():
		_leave_session()
		return
	var home_squad := catalog.load_squad(int(ShellState.home_team.get("id", 0)))
	var away_squad := catalog.load_squad(int(ShellState.away_team.get("id", 0)))
	if home_squad.is_empty() or away_squad.is_empty():
		_leave_session()
		return
	home_lineup = MatchLineup.from_squad(home_squad)
	away_lineup = MatchLineup.from_squad(away_squad)
	_apply_plan_team()
	_ensure_network_package()


func _load_career_data() -> bool:
	if not CareerSession.pending_match.is_empty():
		var ctx := CareerSession.pending_match
		var home_team: Dictionary = ctx.get("home_team", {})
		var away_team: Dictionary = ctx.get("away_team", {})
		if home_team.is_empty() or away_team.is_empty():
			return false
		_sync_shell_teams(home_team, away_team)
		home_lineup = ctx.get("home_lineup") as MatchLineup
		away_lineup = ctx.get("away_lineup") as MatchLineup
		_career_competition = str(ctx.get("competition_name", ""))
		return home_lineup != null and away_lineup != null
	var runtime := NET_SHELL.active_runtime(get_tree())
	if runtime == null:
		return false
	var payload := String(runtime.net_get_career_payload())
	if payload.is_empty():
		return false
	var decoded_teams := CareerPayloadCodec.decode_teams(payload)
	var decoded_lineups := CareerPayloadCodec.decode_lineups(payload)
	var decoded_pkg := CareerPayloadCodec.decode_package(payload, {
		"home": ShellState.kit_home,
		"away": ShellState.kit_away,
	})
	if decoded_teams.is_empty() or decoded_lineups.is_empty() or decoded_pkg.is_empty():
		return false
	_sync_shell_teams(decoded_teams.get("home", {}), decoded_teams.get("away", {}))
	home_lineup = decoded_lineups.get("home") as MatchLineup
	away_lineup = decoded_lineups.get("away") as MatchLineup
	var fmeta: Dictionary = decoded_pkg.get("fixture_meta", {})
	_career_competition = str(fmeta.get("competition_name", ""))
	return home_lineup != null and away_lineup != null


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


# The hub opens before the first lobby poll, so the local id/side are unknown
# then. Rebuild the plan once the poll reveals the peer's side; both peers used
# to fall back to HOME and edit the same team.
func _apply_plan_team() -> void:
	if home_lineup == null or away_lineup == null:
		return
	var team := _local_team()
	if team == _plan_team:
		return
	_plan_team = team
	view.setup_game_plan(home_lineup, away_lineup, [team], {
		"network": true,
		"local_two_player": false,
	})


func _ensure_network_package(reset_plan: bool = false) -> Dictionary:
	var runtime := NET_SHELL.runtime(get_tree())
	if runtime == null:
		return {}
	if _career_mode:
		if not reset_plan:
			_sync_plan_lineups(runtime)
		var career_pkg: Dictionary = {}
		if not CareerSession.pending_match.is_empty() and CareerSession.career != null:
			var builder := MatchPackage.new()
			var cat := CareerSession.catalog if CareerSession.catalog != null else catalog
			if cat != null and data_root != "":
				cat.load_data_root(data_root)
			career_pkg = builder.build_from_career(cat, CareerSession.career,
				CareerSession.pending_match,
				{"home": home_lineup, "away": away_lineup},
				_lobby_options(),
				{"home": ShellState.kit_home, "away": ShellState.kit_away})
			if career_pkg.is_empty():
				_status = builder.error
				return {}
		else:
			var payload := String(runtime.net_get_career_payload())
			career_pkg = CareerPayloadCodec.decode_package(payload, {
				"home": ShellState.kit_home,
				"away": ShellState.kit_away,
			})
			if career_pkg.is_empty():
				_status = CareerPayloadCodec.last_error
				return {}
		if reset_plan:
			runtime.clear_prematch_plan_data()
		ShellState.set_match_package(career_pkg)
		if not bool(runtime.set_match_package(career_pkg)):
			_status = runtime.get_last_error()
		return career_pkg
	var ids: Array = _lobby.get("team_ids", [])
	if ids.size() != 2:
		return {}
	_sync_plan_lineups(runtime)
	var builder := MatchPackage.new()
	if not catalog.load_data_root(data_root):
		_status = catalog.error
		return {}
	var package := builder.build(catalog, ShellState.home_team, ShellState.away_team,
		_lobby_options(), {"home": home_lineup, "away": away_lineup},
		{"home": ShellState.kit_home, "away": ShellState.kit_away})
	if package.is_empty():
		_status = builder.error
		return {}
	ShellState.set_match_package(package)
	if not bool(runtime.set_match_package(package)):
		_status = runtime.get_last_error()
	elif _host:
		_broadcast_match_bundle(runtime, package)
	return package


func _broadcast_match_bundle(runtime: Node, package: Dictionary) -> void:
	if runtime == null or not runtime.has_method("net_send_match_bundle"):
		return
	var sig := "%d:%d:%d:%s" % [
		int(package.get("home", {}).get("database_id", 0)),
		int(package.get("away", {}).get("database_id", 0)),
		int(_lobby.get("revision", -1)),
		str(package.get("home", {}).get("kit", {}).get("id", "")) + "/" + str(package.get("away", {}).get("kit", {}).get("id", "")),
	]
	if sig == _bundle_sent_sig:
		return
	_bundle_sent_sig = sig
	var bundle := NetworkMatchAssets.build_bundle(package, catalog, true)
	if bundle.is_empty():
		return
	var bytes := NetworkMatchAssets.encode_bundle_bytes(bundle)
	if not bytes.is_empty():
		runtime.call("net_send_match_bundle", bytes)


func _sync_plan_lineups(runtime) -> void:
	# The opponent's edits reach the runtime's shared pre-match MatchData via
	# PlanSwap/Scheme/Role. Mirror them into the local lineup model so the
	# package carries the same opponent. The local side keeps its own model:
	# writing the runtime plan back here would clobber a just-made edit before
	# the host's broadcast arrives.
	if runtime == null or not runtime.has_method("debug_get_plan"):
		return
	var local_team := _local_team()
	if local_team != 0:
		home_lineup.apply_plan(runtime.debug_get_plan(0))
	if local_team != 1:
		away_lineup.apply_plan(runtime.debug_get_plan(1))


func _populate_teams_from_lobby() -> bool:
	var info := NET_SHELL.lobby(get_tree())
	if info.is_empty():
		return false
	_lobby = info.get("lobby", {})
	var ids: Array = _lobby.get("team_ids", [])
	if ids.size() != 2 or int(ids[0]) <= 0 or int(ids[1]) <= 0:
		return false
	if ShellState.has_selection() \
			and int(ShellState.home_team.get("id", 0)) == int(ids[0]) \
			and int(ShellState.away_team.get("id", 0)) == int(ids[1]):
		return true
	var home := catalog.team_by_id(int(ids[0]))
	var away := catalog.team_by_id(int(ids[1]))
	if home.is_empty() or away.is_empty():
		return false
	ShellState.set_teams(home, away)
	return true


func _poll_lobby() -> void:
	if _leaving or _match_started:
		return
	var info := NET_SHELL.lobby(get_tree())
	if info.is_empty() or not bool(info.get("active", false)):
		_leave_session()
		return
	if bool(info.get("is_client", false)) and int(info.get("connection", 0)) == 0:
		_leave_session()
		return
	_lobby = info.get("lobby", {})
	_host = bool(info.get("is_host", false))
	_local_id = int(info.get("local_id", -1))
	_update_datapack_check(info, _lobby)
	_apply_plan_team()
	var phase := int(_lobby.get("phase", -1))
	if phase == 0:
		_leaving = true
		NetworkMatchAssets.clear()
		if back_vote != null:
			back_vote.withdraw()
		UiTransition.change_scene_when_ready(SIDES_SCENE)
		return
	if phase == 1:
		_leaving = true
		NetworkMatchAssets.clear()
		if back_vote != null:
			back_vote.withdraw()
		UiTransition.change_scene_when_ready(LOBBY_SCENE)
		return
	if phase != 2:
		_leave_session()
		return
	if not _host:
		_poll_host_bundle()
	if _datapack_mismatch and not _bundle_received:
		return
	var options := _lobby_options()
	if not _last_options.is_empty() and options != _last_options and _start_vote:
		# Host-side option changes invalidate a previous confirmation.
		_withdraw_start_vote()
	_last_options = options
	var revision := int(_lobby.get("revision", -1))
	if revision != _last_revision:
		_last_revision = revision
		_refresh_state()
	if _host and not _match_started and int(_lobby.get("hub_vote", 0)) == 2:
		_start_host()
	if not _host:
		var runtime := NET_SHELL.active_runtime(get_tree())
		if runtime != null:
			var setup: Dictionary = runtime.net_take_match_setup()
			if not setup.is_empty():
				_start_client(setup)


func _update_datapack_check(info: Dictionary, lobby: Dictionary) -> void:
	if bool(info.get("is_host", false)) or _career_mode or bool(lobby.get("career_mode", false)):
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
		_last_revision = -1
		NET_SHELL.update_datapack_banner(_dp_banner, {"mismatch": false})
		_load_data()
		_refresh_state()


func _refresh_state() -> void:
	if home_lineup == null or away_lineup == null:
		return
	var options := _lobby_options()
	ShellState.set_match_options(options)
	var sides: Array = []
	for index in 2:
		var team: Dictionary = ShellState.home_team if index == 0 else ShellState.away_team
		var lineup: MatchLineup = home_lineup if index == 0 else away_lineup
		var owner := _owner_for_side(index)
		var rating: Dictionary = TeamRatings.from_players(lineup.players) if _career_mode \
			else catalog.load_team_rating(int(team.get("id", 0)))
		sides.append({
			"side": index,
			"label": UiText.t("common.home") if index == 0 else UiText.t("common.away"),
			"team": {
				"name": str(team.get("name", "")),
				"texture": UiAssets.usable_texture(UiAssets.team_logo(team)),
				"rating": rating,
			},
			"lineup": MatchHubState.lineup_rows(lineup),
			"kit": MatchHubState.kit_for_side(kit_catalog, index, team),
			"device": _controller_for_side(index),
			"owner": owner,
		})
	var status := _back_status
	if status.is_empty():
		status = _bundle_sync_status
	if status.is_empty():
		status = _status
	var votes := _start_vote_count()
	var peers := _peer_count()
	if status.is_empty():
		status = UiText.t("net.hub.waiting_other") if _start_vote else \
			(UiText.t("net.hub.start_when_ready") if _host else UiText.t("net.hub.waiting_host"))
	var start_label := UiText.t("hub.starting") if _match_started else \
		UiText.t("net.hub.start_match_votes", {"votes": votes, "peers": peers})
	if _start_vote and not _match_started:
		start_label = UiText.t("net.hub.waiting_other")
	var competition_label := _career_competition if _career_mode \
		else MatchHubState.competition_name(catalog, ShellState.home_team, ShellState.away_team)
	view.setup({
		"meta": {
			"competition": competition_label,
			"difficulty": options["difficulty"],
			"duration": options["duration"],
		},
		"sides": sides,
		"options": {
			"difficulty": options["difficulty"],
			"duration": options["duration"],
			"editable": _host and not _match_started,
		},
		"flags": {
			"can_start": not _match_started and not _datapack_mismatch,
			"can_manage": true,
			"can_options": true,
			"network": true,
			"settings_sides": false,
			"host": _host,
			"client": not _host,
			"local_two_player": false,
			"start_label": start_label,
			"start_votes": votes,
			"start_votes_needed": peers,
		},
		"status": status,
		"status_error": false,
		"error": false,
	}, {"back_label": "back"})


func _lobby_options() -> Dictionary:
	return {
		"difficulty": float(_lobby.get("match_difficulty", 0.8)),
		"duration": float(_lobby.get("match_duration", 1.0)),
	}


func _owner_for_side(side: int) -> String:
	for player in _lobby.get("players", []):
		if int(player.get("side", -1)) != side:
			continue
		var name := str(player.get("name", ""))
		if int(player.get("id", -1)) == _local_id:
			return UiText.t("sides.you_name", {"name": UiText.ltr_isolate(name)})
		return name
	return ""


func _controller_for_side(side: int) -> Dictionary:
	for controller in ShellState.controllers:
		if controller is Dictionary and _side_index(controller) == side:
			return (controller as Dictionary).duplicate(true)
	return {
		"kind": "keyboard",
		"device": 0,
		"name": "Keyboard",
		"side": "home" if side == 0 else "away",
	}


func _side_index(controller: Dictionary) -> int:
	return 1 if str(controller.get("side", "home")) == "away" else 0


func _on_start_requested(_input: Dictionary) -> void:
	if _match_started or _datapack_mismatch:
		return
	if _start_vote:
		_withdraw_start_vote()
		return
	_start_vote = true
	NET_SHELL.action(get_tree(), "hubvote", 0, 2, 0)
	_refresh_state()


func _withdraw_start_vote() -> void:
	if _match_started:
		return
	if _start_vote:
		_start_vote = false
		NET_SHELL.action(get_tree(), "hubvote", 0, 0, 0)
		_refresh_state()


func _start_vote_count() -> int:
	var count := 0
	for player in _lobby.get("players", []):
		if int(player.get("hub_vote", 0)) == 2:
			count += 1
	return count


func _peer_count() -> int:
	var players: Array = _lobby.get("players", [])
	return maxi(1, players.size())


func _local_team() -> int:
	for player in _lobby.get("players", []):
		if int(player.get("id", -1)) == _local_id:
			return 0 if int(player.get("side", 0)) == 0 else 1
	return 0


func _start_host() -> void:
	var info := NET_SHELL.lobby(get_tree())
	var lobby: Dictionary = info.get("lobby", _lobby)
	var ids: Array = lobby.get("team_ids", [])
	var runtime := NET_SHELL.active_runtime(get_tree())
	if runtime == null:
		_status_key = "net.err.session_gone"
		_status = UiText.t(_status_key)
		_refresh_state()
		return
	if back_vote != null:
		back_vote.withdraw()
	# The package (and its pre-match MatchData) was built when the hub opened;
	# plan swaps have been applied to it. In career mode we rebuild and republish
	# the final payload right before net_start() so clients & rejoins receive all
	# prematch edits.
	if _is_career_host():
		_sync_plan_lineups(runtime)
		var final_pkg := _ensure_network_package(true)
		if final_pkg.is_empty():
			_refresh_state()
			return
		var payload_json := CareerPayloadCodec.encode(final_pkg)
		if payload_json.is_empty():
			_status = CareerPayloadCodec.last_error
			_refresh_state()
			return
		var opts := _lobby_options()
		var home_id := int((final_pkg.get("home", {}) as Dictionary).get("database_id", 0))
		var away_id := int((final_pkg.get("away", {}) as Dictionary).get("database_id", 0))
		if not bool(runtime.net_set_career_payload(payload_json, home_id, away_id,
				float(opts["difficulty"]), float(opts["duration"]))):
			_status = String(runtime.get_last_error())
			_refresh_state()
			return
	else:
		_ensure_network_package()
	# net_start() builds the authoritative match on this thread (~2 s): raise the
	# loader before it, not only around the scene swap.
	await _raise_match_loader()
	if not is_inside_tree() or _leaving:
		_drop_match_loader()
		return
	if not bool(runtime.net_start()):
		_status = runtime.get_last_error()
		_drop_match_loader()
		_refresh_state()
		return
	_match_started = true
	if not UiTransition.change_scene_loading(MATCH_SCENE):
		_drop_match_loader()


func _start_client(setup: Dictionary) -> void:
	if _match_started:
		return
	var runtime := NET_SHELL.active_runtime(get_tree())
	if _career_mode:
		await _raise_match_loader()
		if not is_inside_tree() or _leaving:
			_drop_match_loader()
			return
		if runtime == null:
			_status_key = "net.err.session_gone"
			_status = UiText.t(_status_key)
			_refresh_state()
			_drop_match_loader()
			return
		runtime.clear_prematch_plan_data()
		var payload := String(runtime.net_get_career_payload())
		var career_pkg := CareerPayloadCodec.decode_package(payload, {
			"home": ShellState.kit_home,
			"away": ShellState.kit_away,
		})
		if career_pkg.is_empty():
			if CareerPayloadCodec.last_error.is_empty():
				_status_key = "net.err.career_payload_invalid"
				_status = UiText.t(_status_key)
			else:
				_status_key = ""
				_status = CareerPayloadCodec.last_error
			_refresh_state()
			_drop_match_loader()
			return
		ShellState.set_match_package(career_pkg)
		if not bool(runtime.set_match_package(career_pkg)):
			_status = String(runtime.get_last_error())
			_refresh_state()
			_drop_match_loader()
			return
		_match_started = true
		if not UiTransition.change_scene_loading(MATCH_SCENE):
			_drop_match_loader()
		return
	# If an ephemeral host MatchPackage arrived via NetworkMatchBundle, prefer it.
	if NetworkMatchAssets.is_active() and not NetworkMatchAssets.match_package().is_empty():
		var host_pkg := NetworkMatchAssets.match_package()
		ShellState.set_match_package(host_pkg)
		if runtime != null:
			runtime.set_match_package(host_pkg)
	else:
		# Rebuild from the host-applied plan so this peer fields the same lineup.
		_ensure_network_package()
	await _raise_match_loader()
	if not is_inside_tree() or _leaving:
		_drop_match_loader()
		return
	if runtime == null or not ShellState.has_package():
		var package := NETWORK_MATCH.apply_setup(get_tree(), runtime, setup, _lobby_options(),
			data_root)
		if package.is_empty():
			_status = NETWORK_MATCH.error
			_refresh_state()
			_drop_match_loader()
			return
	_match_started = true
	if not UiTransition.change_scene_loading(MATCH_SCENE):
		_drop_match_loader()


func _raise_match_loader() -> void:
	var busy := get_node_or_null("/root/UiBusy")
	if busy == null:
		return
	busy.call("begin_named", &"scene_load", -1, Color(-1.0, 0.0, 0.0, 0.0), true, true)
	# net_start()/apply_setup() below hold the main thread: yield one frame in
	# windowed mode so the instant full-opacity curtain actually paints first.
	if DisplayServer.get_name() == "headless":
		return
	await get_tree().process_frame


func _drop_match_loader() -> void:
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("end_named", &"scene_load")


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)
	if not _match_started:
		_drop_match_loader()
	for path in [KIT_SCENE, SIDES_SCENE, LOBBY_SCENE, MAIN_MENU_SCENE, NETWORK_MENU_SCENE]:
		if ResourceLoader.load_threaded_get_status(path) \
				== ResourceLoader.THREAD_LOAD_LOADED:
			ResourceLoader.load_threaded_get(path)


func _on_back_requested(_input: Dictionary) -> void:
	if _match_started:
		return
	_withdraw_start_vote()
	if back_vote != null:
		back_vote.withdraw()
	_leaving = true
	NetworkMatchAssets.clear()
	UiTransition.change_scene_when_ready(KIT_SCENE)


func _on_back_agreed(action: int) -> void:
	if action == NetworkBackVote.VOTE_LEAVE_SESSION:
		_leave_session()
	elif action == NetworkBackVote.VOTE_BACK_TO_SIDES or _career_mode:
		_back_status_key = "net.back.to_sides"
		_back_status = UiText.t(_back_status_key)
		_refresh_state()
	else:
		_back_status_key = "net.back.to_teams"
		_back_status = UiText.t(_back_status_key)
		_refresh_state()


func _on_back_status(status: String) -> void:
	_back_status_key = ""
	_back_status = status
	_refresh_state()


func _on_locale_changed(_lang_id: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	if not _status_key.is_empty():
		_status = UiText.t(_status_key)
	if not _back_status_key.is_empty():
		_back_status = UiText.t(_back_status_key)
	if not _bundle_sync_key.is_empty():
		_bundle_sync_status = UiText.t(_bundle_sync_key, _bundle_sync_params)
	_refresh_state()


func _on_game_plan_requested() -> void:
	# Entering the plan (or any hub submenu) invalidates this peer's kickoff
	# confirmation; it must press Start again after leaving.
	_withdraw_start_vote()


func _on_options_requested() -> void:
	_withdraw_start_vote()


func _on_lineups_changed() -> void:
	_withdraw_start_vote()
	_refresh_state()


func _on_option_changed(field: String, value: float) -> void:
	if not _host:
		return
	_withdraw_start_vote()
	if _is_career_host():
		CareerSession.career.set_match_setting(field, value)
		if CareerSession.career.autosave and CareerSession.store != null:
			CareerSession.store.save(CareerSession.career)
		else:
			CareerSession.options_dirty = true
	var field_index := 0 if field == "difficulty" else 1
	_lobby["match_difficulty" if field == "difficulty" else "match_duration"] = value
	NET_SHELL.action(get_tree(), "set_match_options", 0, field_index,
		int(round(value * 1000.0)))
	_refresh_state()


func _on_exit_requested() -> void:
	if _match_started:
		return
	_withdraw_start_vote()
	if back_vote != null:
		back_vote.withdraw()
	_leaving = true
	call_deferred("_do_exit_to_main_menu")


func _do_exit_to_main_menu() -> void:
	NetworkMatchAssets.clear()
	if NET_SHELL.is_active(get_tree()):
		NET_SHELL.leave(get_tree())
	if not CareerSession.pending_match.is_empty():
		CareerSession.clear_pending_match()
		UiTransition.change_scene_loading_when_ready(CAREER_HUB_SCENE)
		return
	UiTransition.change_scene_when_ready(MAIN_MENU_SCENE)


func _leave_session() -> void:
	if _leaving:
		return
	_leaving = true
	NetworkMatchAssets.clear()
	if back_vote != null:
		back_vote.withdraw()
	call_deferred("_do_leave_session")


func _do_leave_session() -> void:
	NetworkMatchAssets.clear()
	if NET_SHELL.is_active(get_tree()):
		NET_SHELL.leave(get_tree())
	if not CareerSession.pending_match.is_empty():
		CareerSession.clear_pending_match()
		UiTransition.change_scene_loading_when_ready(CAREER_HUB_SCENE)
		return
	UiTransition.change_scene_when_ready(NETWORK_MENU_SCENE)


func _poll_host_bundle() -> void:
	var runtime := NET_SHELL.active_runtime(get_tree())
	if runtime == null or not runtime.has_method("net_match_bundle_progress"):
		return
	var prog: Dictionary = runtime.call("net_match_bundle_progress")
	var st := str(prog.get("state", "idle"))
	var rec := int(prog.get("received_bytes", 0))
	var tot := int(prog.get("total_bytes", 0))
	if st == "receiving":
		var params := {"received": maxi(1, rec / 1024), "total": maxi(1, tot / 1024)}
		var msg := UiText.t("net.hub.assets_syncing", params)
		if msg != _bundle_sync_status:
			_bundle_sync_key = "net.hub.assets_syncing"
			_bundle_sync_params = params
			_bundle_sync_status = msg
			_refresh_state()
		return
	if st == "timeout" or st == "error":
		if not _bundle_failed:
			_bundle_failed = true
			_bundle_sync_key = "net.hub.assets_sync_failed"
			_bundle_sync_params = {}
			_bundle_sync_status = UiText.t(_bundle_sync_key)
			_refresh_state()
		return
	if st == "ready" and runtime.has_method("net_take_match_bundle"):
		var raw: PackedByteArray = runtime.call("net_take_match_bundle")
		if raw.is_empty():
			return
		var decoded := NetworkMatchAssets.decode_bundle_bytes(raw)
		if decoded.is_empty():
			_bundle_failed = true
			_bundle_sync_key = "net.hub.assets_rejected"
			_bundle_sync_params = {}
			_bundle_sync_status = UiText.t(_bundle_sync_key)
			_refresh_state()
			return
		var accept_visuals := NET_SHELL.should_accept_host_visuals(_lobby)
		if not accept_visuals:
			decoded["emblems"] = {}
			decoded["league_logos"] = {}
			decoded["kits"] = {}
			decoded["faces"] = {}
		# Only activate RAM layer if visuals were accepted or DB datapacks differ.
		if accept_visuals or _datapack_mismatch:
			if NetworkMatchAssets.install(decoded):
				_bundle_received = true
				_bundle_sync_key = ""
				_bundle_sync_params = {}
				_bundle_sync_status = ""
				var host_pkg := NetworkMatchAssets.match_package()
				if not host_pkg.is_empty():
					ShellState.set_match_package(host_pkg)
					runtime.set_match_package(host_pkg)
				_refresh_state()
			else:
				_bundle_failed = true
				_bundle_sync_key = "net.hub.assets_rejected"
				_bundle_sync_params = {}
				_bundle_sync_status = UiText.t(_bundle_sync_key)
				_refresh_state()
		else:
			_bundle_received = true
			_bundle_sync_key = ""
			_bundle_sync_params = {}
			_bundle_sync_status = ""
			_refresh_state()


func _process(_delta: float) -> void:
	_poll_lobby()

