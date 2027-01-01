extends Node3D
# Scene orchestrator for the GDExtension gameplay slice. It wires the presentation
# components together and routes input to them; it owns no match or presentation state.

# The original C++ runtime can only be initialized once per process, so its node
# outlives every match scene: it is created on the first match and parked under the
# tree root while the main menu is up. A scene change therefore gives a fresh match
# without re-initializing the runtime.
const RUNTIME_SCENE := preload("res://scenes/gpf_runtime.tscn")
const RUNTIME_GROUP := "gpf_runtime"
const MAIN_MENU_SCENE := "res://scenes/main_menu.tscn"
const TEAM_SELECT_SCENE := "res://scenes/team_select.tscn"
const CAREER_HUB_SCENE := "res://scenes/career_hub.tscn"
const NETWORK_SIDES_SCENE := preload("res://scenes/network_sides.tscn")
const SUBSTITUTION_NOTICES := preload("res://scripts/match/substitution_notices.gd")
# Actors spawned per presentation frame (see _build_presentation).
const PRESENTATION_SLICE := 7
# Stadium surfaces whose material is processed/assigned per drawn frame.
const STADIUM_MATERIAL_CHUNK := 3
# Hold the READY view long enough to finish its entry animation before the
# last vote fades it out.
const RESUME_READY_DWELL_MS := 650

var runtime: Node
@onready var camera := $Camera3D
@onready var actors: GpfActors = $Actors
@onready var environment_view: GpfEnvironment = $Environment
@onready var goal_nets: GpfGoalNets = $GoalNets
@onready var camera_rig: GpfCameraRig = $CameraRig
@onready var hud: GpfHud = $Hud
@onready var replay: GpfReplay = $ReplayView
@onready var shootout: GpfShootoutView = $ShootoutView
@onready var pause_menu: GpfPauseMenu = $PauseMenu
@onready var match_over: GpfMatchOver = $MatchOver
var game_plan: GpfGamePlan
var _game_plan_layer: CanvasLayer
var shootout_order: GpfShootoutOrder
var _pending_order_active := false
var _net_order_pending := false
var _roster_ids: Array = []
var _roster_names: Dictionary = {}
var _roster_teams: Dictionary = {}
var _net_notice_ready_ms := 0
var side_select_overlay: Control
var _side_select_layer: CanvasLayer
var _net_status_layer: CanvasLayer
var _net_status_modal: UiModal
var _net_last_player_ids: Array = []
var _host_lost := false
var _side_select_closing := false
var _side_select_from_settings := false

const SET_PIECE_KEYS := {
	KEY_P: 6,
	KEY_F: 3,
	KEY_Y: 4,
	KEY_G: 2,
	KEY_O: 5,
}

var started := false
var frames := 0
var shot_path := OS.get_environment("GPF_SHOT")
var shot_frame := int(OS.get_environment("GPF_SHOT_FRAME")) if OS.get_environment("GPF_SHOT_FRAME") != "" else 120
var shot_taken := false
var demo := OS.get_environment("GPF_DEMO") != ""
# Godot joypad id -> extension-owned virtual joystick id, for the shell setup.
var input_slots: Dictionary = {}
var _net_break_seen := false
var _resume_fade_at_ms := 0
var _resume_sequence := false
var _leaving := false
var _restarting := false
var _building := false
var _sync_build := false
var _perf_on := OS.get_environment("GPF_PERF") != ""
var _perf_t := 0


func _perf(label: String) -> void:
	if not _perf_on:
		return
	var now := Time.get_ticks_usec()
	print("PERF slice ", label, " ", (now - _perf_t) / 1000.0)
	_perf_t = now


func _ready() -> void:
	_perf_t = Time.get_ticks_usec()
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and not ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.connect(_on_locale_changed)
	# The shell has no music during a match; the fade runs under the loader.
	var music := get_node_or_null("/root/UiMusic")
	if music != null:
		music.set_match_active(true)
	# The match only exists from a real shell selection: the prematch builds the
	# package. There is no built-in team pair to fall back to.
	if not ShellState.has_package():
		push_error("GpfSlice: no match package; choose teams in the shell first")
		_end_loader_now()
		_return_to_team_select.call_deferred()
		return
	# Headless checks mount this scene and count frames, so they keep the old
	# single-frame setup. Windowed yields a drawn frame between the stages below,
	# so the loader curtain keeps animating through the scene's ~0.7 s of setup.
	_sync_build = DisplayServer.get_name() == "headless"

	# The pre-match hub usually brought the runtime up already (a no-match start
	# costs ~0.2 s); acquiring here covers a direct scene load.
	runtime = acquire_runtime(get_tree(), ShellState.match_package)
	if runtime == null or not start_runtime(runtime):
		push_error("GpfRuntime failed: "
			+ (str(runtime.get_last_error()) if runtime != null else "runtime unavailable"))
		_end_loader_now()
		# Do not strand the player on an empty frozen scene.
		_return_to_team_select.call_deferred()
		return
	# The runtime scene starts manually; gamepad registration needs the original
	# input singletons, so the runtime is up before applying the setup.
	_configure_input()
	var window := get_window()
	if window != null:
		window.focus_exited.connect(_on_window_focus_lost)
	SettingsStore.apply_to_runtime(runtime)

	# Every local scene load is a new match: stop and restart so the previous
	# match's clock, score and objects cannot leak into this one. A LAN host has
	# already started its authoritative match in net_start(); attach the
	# presentation to that live match instead of restarting it under the client.
	var live_snapshot: Dictionary = runtime.get_snapshot()
	var live_net_match: bool = bool(runtime.is_net_active()) and not live_snapshot.is_empty()
	# A local build takes ~2 s. Windowed, it runs on the runtime's worker while
	# the presentation stages below fill the wait; headless checks mount this
	# scene and count frames, so they build in place (same convention as
	# UiTransition.instant).
	if not live_net_match:
		var started_build: bool = runtime.restart_match() if _sync_build \
			else runtime.restart_match_async()
		if not started_build:
			push_error("GpfRuntime failed: " + str(runtime.get_last_error()))
			_drop_loader_after_draw()
			return
		_building = not _sync_build
	# Nothing below reads match data, so it fills the wait while the worker
	# builds (first match: ~0.6 s of pitch maps) and every component is set up
	# before the first frame that could drive it. The end-of-match carrier goes
	# first: its own _process polls input every frame and expects its screens.
	match_over.setup()
	match_over.set_match(runtime, ShellState.match_package)
	_perf("startup")

	await _stage()
	# Loading the shipped glbs is its own frame: the first match's body + ball
	# decode is ~50 ms and must not share a frame with instantiation.
	GpfActors.warm()
	_perf("actors warm")
	await _stage()
	actors.setup_runtime(runtime)
	actors.set_match_kits(ShellState.match_package)
	_perf("actors setup")
	await _stage()
	actors.build_ball()
	_perf("actors ball")
	await _stage()
	actors.build_reticle()
	_perf("actors reticle")
	await _stage()
	actors.build_cards()
	_perf("actors cards")

	await _stage()
	environment_view.setup(runtime, $Sun, $FillLight)
	_perf("world environment")
	await _stage()
	environment_view.load_stadium()
	_perf("stadium load")
	await _stage()
	environment_view.setup_stadium()
	_perf("stadium instantiate")
	await _stage()
	# 31 stadium materials cost ~140 ms on the first match: a few surfaces per
	# drawn frame, then the floodlights/lighting pass.
	environment_view.begin_stadium_materials()
	while true:
		var material_more := environment_view.step_stadium_materials(STADIUM_MATERIAL_CHUNK)
		_perf("stadium materials batch")
		if _perf_on:
			print("PERF slice stadium batch ", environment_view.last_stadium_batch())
		if not material_more:
			break
		await _stage()
	environment_view.finish_stadium_materials()
	_perf("stadium materials done")

	await _stage()
	environment_view.setup_pitch_root()
	_perf("pitch root")
	await _stage()
	environment_view.load_pitch_grass()
	_perf("pitch grass")
	await _stage()
	environment_view.load_pitch_overlay()
	_perf("pitch overlay")
	await _stage()
	environment_view.begin_pitch_mesh()
	while true:
		var mesh_more := environment_view.step_pitch_mesh()
		_perf("pitch chunk")
		if not mesh_more:
			break
		await _stage()
	environment_view.finish_pitch_mesh()
	_perf("pitch mesh done")
	await _stage()
	environment_view.build_pitch_surface()
	_perf("pitch surface")
	await _stage()
	environment_view.build_track_apron()
	_perf("pitch apron")

	await _stage()
	camera_rig.setup(camera, actors)
	hud.setup_core(runtime)
	hud.set_net_client(bool(runtime.is_net_client()))
	hud.set_match_package(ShellState.match_package)
	_perf("hud scoreboard")
	await _stage()
	hud.build_overlays()
	_perf("hud overlays")
	await _stage()
	hud.build_taker_menu()
	_perf("hud taker")
	await _stage()
	# Capture refs only: the replay banner is built after the curtain, the
	# ring buffer needs nothing but the actors/camera/goal nets.
	replay.setup(runtime, camera, actors, goal_nets, hud)
	shootout.setup()
	shootout.set_scoreboard(hud.scoreboard)
	_perf("replay + shootout")
	# The pause screen, the in-match plan and the shootout order screen are
	# built on their first open; only node-level signal wiring stays here.
	match_over.advance_requested.connect(_on_match_over_advance)
	match_over.restart_requested.connect(_start_fresh_match)
	match_over.choice_made.connect(_on_end_choice)
	pause_menu.resume_requested.connect(_on_pause_resume)
	pause_menu.forfeit_requested.connect(_on_pause_forfeit)
	pause_menu.replay_requested.connect(_on_pause_replay)
	pause_menu.game_plan_requested.connect(_open_game_plan)
	pause_menu.side_select_requested.connect(_open_side_select)
	pause_menu.ready_cancelled.connect(_on_ready_cancelled)

	if _building:
		if not await _await_match_build():
			push_error("GpfRuntime failed: " + str(runtime.get_last_error()))
			_drop_loader_after_draw()
			return
	# The pitch maps are generated on their own worker (first match only): fill the
	# material before the curtain drops, or the pitch is untextured for a frame.
	# Headless checks mount this scene and count frames, so they join in place,
	# like the build above.
	if _sync_build:
		environment_view.finish_pitch_maps()
	else:
		while environment_view.is_pitch_pending():
			await get_tree().process_frame
		# Three 4K/2K maps: one ImageTexture (mipmaps + upload) per drawn frame.
		environment_view.join_pitch_maps()
		while environment_view.step_pitch_map():
			_perf("pitch map")
			await _stage()
		_perf("pitch map")
		environment_view.apply_pitch_maps()
	_perf("build + pitch maps")
	await _stage()
	# Goal nets read the live match; the in-match game plan is built lazily on
	# its first open (its construction is not needed for the match to run).
	goal_nets.setup_material(runtime)
	_perf("goal net material")
	await _stage()
	goal_nets.begin_frames(environment_view)
	_perf("goal net frames")
	await _stage()
	while goal_nets.build_next_frame():
		_perf("goal net frame mesh")
		await _stage()
	_perf("goal net frame mesh")
	goal_nets.set_frame_night(environment_view.lighting_name() == "Night")

	await _stage()
	goal_nets.build_dynamic()
	await _build_presentation()
	_perf("presentation")
	# The loader curtain (join / match start) is dropped over a built match; the
	# replay UI is only needed once the match can show a replay.
	await _drop_loader_after_draw()
	replay.build_ui()
	_perf("loader dropped")


# One drawn frame between setup stages so the loader curtain keeps animating.
# Headless keeps the synchronous setup its checks count frames on.
func _stage() -> void:
	if not _sync_build:
		await get_tree().process_frame


# The runtime builds the match on its own worker thread; wait for it across
# frames (the loader keeps drawing) and then finish the bridge side.
func _await_match_build() -> bool:
	while runtime.is_match_building():
		await get_tree().process_frame
	_building = false
	return bool(runtime.finish_match_build())


func _end_loader_now() -> void:
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("end_named", &"scene_load")


# The shell raises the loader curtain before the match is built. Drop it one
# drawn frame late: its fade-out then plays over a live picture instead of the
# shader warm-up.
func _drop_loader_after_draw() -> void:
	var busy := get_node_or_null("/root/UiBusy")
	if busy == null or not bool(busy.call("has_named", &"scene_load")):
		return
	await get_tree().process_frame
	busy.call("end_named", &"scene_load")


func _exit_tree() -> void:
	var ui_locale := get_node_or_null("/root/UiLocale")
	if ui_locale != null and ui_locale.has_signal("locale_changed") \
			and ui_locale.locale_changed.is_connected(_on_locale_changed):
		ui_locale.locale_changed.disconnect(_on_locale_changed)
	_end_loader_now()
	NetworkMatchAssets.clear()
	# The runtime node stays under the tree root for the next match; park it stopped.
	if runtime != null and is_instance_valid(runtime):
		runtime.stop_match()
	# Back in the shell: start the next track from the beginning.
	var music := get_node_or_null("/root/UiMusic")
	if music != null:
		music.set_match_active(false)


func _on_locale_changed(_lang_id: String) -> void:
	_apply_locale()


func _apply_locale() -> void:
	if hud != null:
		hud._apply_locale()
	if pause_menu != null:
		pause_menu._apply_locale()
		if pause_menu.is_open() and runtime != null and is_instance_valid(runtime) \
				and bool(runtime.is_net_active()):
			var lobby: Dictionary = runtime.net_lobby().get("lobby", {})
			if not lobby.is_empty():
				_show_resume_votes(lobby)
	if game_plan != null:
		game_plan._apply_locale()
	if shootout != null:
		shootout._apply_locale()
	if shootout_order != null:
		shootout_order._apply_locale()
	if match_over != null:
		match_over._apply_locale()
	if replay != null:
		replay._apply_locale()
	if environment_view != null:
		environment_view.refresh_ad_boards()
	if _net_status_modal != null and _net_status_modal.is_open():
		_open_host_disconnected_modal()


# The original runtime can only initialise once per process, so its node
# outlives every match scene: it is parked under the tree root and shared by the
# pre-match hub (which starts it with no match) and the match. Static because the
# hub warms it through this script before the match scene exists.
static func acquire_runtime(tree: SceneTree, package: Dictionary = {}) -> Node:
	if tree == null:
		return null
	var existing := tree.get_first_node_in_group(RUNTIME_GROUP)
	if existing != null:
		# A live LAN host match keeps the package it was started with.
		if not package.is_empty() and existing.get_snapshot().is_empty():
			existing.set_match_package(package)
		return existing
	var node: Node = RUNTIME_SCENE.instantiate()
	if not package.is_empty() and not node.set_match_package(package):
		push_error("GpfRuntime rejected the match package: " + str(node.get_last_error()))
	# The shell builds exactly one match per scene load: initialising the runtime
	# must not also start one behind our back (it would be rebuilt right after).
	node.set("auto_start_match", false)
	node.add_to_group(RUNTIME_GROUP)
	tree.root.add_child(node)
	if not node.is_inside_tree():
		node.queue_free()
		return null
	return node


# Brings the original runtime up without building a match. False leaves
# `last_error` set on the node; the caller falls back and reports it.
static func start_runtime(node: Node) -> bool:
	if node == null or not is_instance_valid(node):
		return false
	if bool(node.is_runtime_ready()):
		return true
	node.start_runtime_now()
	return bool(node.is_runtime_ready())


func _configure_input() -> void:
	# Register the shell's gamepads with the runtime and hand over the side/device
	# mapping. This must happen before restart_match(), which constructs the match
	# and its HumanGamers.
	var applied := InputSetup.apply_to_runtime(runtime, ShellState.controllers)
	input_slots = applied.get("slots", {})


# The in-match side selection can change this peer's device; rebuild the slot map
# so pad events reach the newly chosen virtual pad.
func sync_input_slots() -> void:
	_configure_input()


func _build_game_plan() -> void:
	_game_plan_layer = CanvasLayer.new()
	_game_plan_layer.name = "GamePlanLayer"
	_game_plan_layer.layer = 6
	add_child(_game_plan_layer)
	game_plan = GpfGamePlan.new()
	game_plan.name = "GamePlan"
	game_plan.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_game_plan_layer.add_child(game_plan)
	game_plan.close_requested.connect(_on_game_plan_closed)
	game_plan.setup_match(runtime, _human_teams(), _game_plan_options())


# The pause carrier node is cheap; the screen scene + its 11 lineup chips are
# ~70 ms, so it is built on the first pause/break instead of the match start.
func _ensure_pause_menu() -> void:
	if pause_menu.screen != null:
		return
	pause_menu.setup()
	pause_menu.set_match(runtime, ShellState.match_package)
	pause_menu.set_team(_pause_team(-1))
	var is_client := runtime != null and is_instance_valid(runtime) \
		and runtime.has_method("is_net_client") and bool(runtime.is_net_client())
	pause_menu.set_career_mode(_is_career_mode(), is_client)


func _is_career_mode() -> bool:
	return bool(ShellState.match_package.get("career", false))


func _is_career_host_or_local() -> bool:
	if not _is_career_mode():
		return false
	if CareerSession.pending_match.is_empty() or CareerSession.career == null:
		return false
	if runtime != null and is_instance_valid(runtime) \
			and runtime.has_method("is_net_client") and bool(runtime.is_net_client()):
		return false
	return true


func _net_local_team() -> int:
	if runtime == null or not is_instance_valid(runtime) \
			or not runtime.has_method("is_net_active") or not bool(runtime.is_net_active()) \
			or not runtime.has_method("net_lobby"):
		return -1
	return NetShell.local_team_id(runtime.net_lobby())


func _human_teams() -> Array:
	# Network sides live in the host-authoritative lobby, which is the only source
	# that follows an in-match side swap; the shell controller setup is a snapshot
	# taken when this scene loaded.
	var net_team := _net_local_team()
	if net_team >= 0:
		return [net_team]
	var teams: Array = []
	# The C++ controller setup is authoritative after an in-match side change;
	# ShellState is only the pre-match snapshot.
	if runtime != null and is_instance_valid(runtime) and runtime.has_method("get_controller_setup"):
		var setup: Array = runtime.get_controller_setup()
		for entry in setup:
			if not (entry is Dictionary):
				continue
			var side := int(entry.get("side", 0))
			if side == 0:
				continue
			var team_id := 1 if side > 0 else 0
			if not teams.has(team_id):
				teams.append(team_id)
	for controller in ShellState.controllers:
		if not teams.is_empty():
			break
		if not (controller is Dictionary):
			continue
		var team_id := 1 if str(controller.get("side", "home")) == "away" else 0
		if not teams.has(team_id):
			teams.append(team_id)
	if teams.is_empty():
		teams = [0]
	teams.sort()
	return teams


func _game_plan_options() -> Dictionary:
	return {
		"network": runtime != null and bool(runtime.is_net_active()),
		"local_two_player": _human_teams().size() >= 2,
	}


func _open_game_plan() -> void:
	if game_plan != null and game_plan.is_open():
		return
	var existing := game_plan != null
	if not existing:
		# ~30 ms of plan UI + 22 cards: only needed once the player opens it;
		# the build already applies the current match models.
		_build_game_plan()
	# A network plan is a local submenu of the shared pause. Opening it must
	# withdraw the local "continue" vote so the match cannot resume while the
	# player is editing.
	if runtime != null and bool(runtime.is_net_active()):
		runtime.net_action("setresumeready", 0, 0, 0)
	pause_menu.hide_for_submenu()
	hud.set_visible(false)
	if existing:
		# Later opens refresh the teams/options (side selection, substitutions).
		game_plan.setup_match(runtime, _human_teams(), _game_plan_options())
	game_plan.open_plan()


func _on_game_plan_closed() -> void:
	if game_plan != null:
		game_plan.close_plan()
	hud.set_visible(true)
	if pause_menu != null:
		var lineups: Dictionary = {}
		if game_plan != null:
			for team_id in [0, 1]:
				var line: Array = game_plan.planned_lineup(team_id)
				if not line.is_empty():
					lineups[team_id] = line
		pause_menu.set_plan_lineups(lineups)
		var snap: Dictionary = runtime.get_snapshot()
		if bool(snap.get("phase_break_pending", false)) \
				or bool(snap.get("phase_break", false)):
			_show_break_overlay(snap)
			return
		_ensure_pause_menu()
		pause_menu.open()


func _build_presentation() -> void:
	# The match exists now but no frame may simulate it before `started` flips:
	# the spawn is spread over frames on a rematch/second load.
	runtime.set("manual_step", true)
	var ids: Array = runtime.get_player_ids()
	var controlled := _pick_controlled(ids)
	if controlled >= 0:
		runtime.select_player(controlled)
		print("display_player_id=", controlled, " human_after_select=", runtime.get_human_player_id())
	# 22 rigged bodies is a visible stall on the first match: spawn them in
	# slices (the curtain keeps animating) and flip `started` only once the
	# whole presentation exists. Headless spawns them in one go.
	var index := 0
	while index < ids.size():
		var chunk_start := Time.get_ticks_usec()
		actors.spawn(ids.slice(index, index + PRESENTATION_SLICE))
		if _perf_on:
			print("PERF slice spawn %d-%d %d %.1f" % [index,
				mini(index + PRESENTATION_SLICE, ids.size()), ids.size(),
				(Time.get_ticks_usec() - chunk_start) / 1000.0])
		index += PRESENTATION_SLICE
		if index < ids.size():
			await _stage()
	actors.set_controlled(controlled)
	_remember_roster(ids)
	# A rejoining thin client receives the host's substitution history in its
	# first snapshots; do not replay those as fresh banners.
	_net_notice_ready_ms = Time.get_ticks_msec() + 3000 if bool(runtime.is_net_client()) else 0
	runtime.set("manual_step", false)
	started = true


func _pick_controlled(ids: Array) -> int:
	# The C++ side already selected a player for the human's gamer.
	var human := int(runtime.get_human_player_id())
	if human >= 0:
		return human
	# Thin LAN client: no local HumanGamer exists. The host snapshot marks the
	# selected player with this peer's owner id, so follow that first.
	if bool(runtime.is_net_client()):
		var info: Dictionary = runtime.net_lobby()
		var local_id := int(info.get("local_id", -1))
		for entry in ids:
			if int(entry.get("owner_id", -1)) == local_id:
				return int(entry.get("id", -1))
		# Before the first snapshot/frame: fall back to the lobby side.
		var players: Array = info.get("lobby", {}).get("players", [])
		for player in players:
			if int(player.get("id", -1)) != local_id:
				continue
			var side := int(player.get("side", -1))
			if side != 0 and side != 1:
				return -1
			for entry in ids:
				if int(entry.get("team", -1)) == side \
						and String(entry.get("role", "player")) != "goalkeeper":
					return int(entry.get("id", -1))
			return -1
	# PRE-MATCH: no selection yet. Use the configured side, not always home.
	var human_team := int(runtime.get_human_team_id())
	if human_team < 0:
		var setup: Array = runtime.get_controller_setup()
		if not setup.is_empty():
			human_team = 0 if int(setup[0].get("side", -1)) < 0 else 1
	if human_team < 0:
		return -1
	for entry in ids:
		if int(entry.get("team", -1)) == human_team and int(entry.get("id", -1)) != 0 \
				and String(entry.get("role", "player")) != "goalkeeper":
			return int(entry.get("id"))
	return -1


func _remember_roster(ids: Array) -> void:
	var roster: Array = []
	var names := {}
	var teams := {}
	for entry in ids:
		var id := int(entry.get("id", -1))
		roster.append(id)
		names[id] = str(entry.get("name", ""))
		teams[id] = int(entry.get("team", -1))
	roster.sort()
	_roster_ids = roster
	_roster_names = names
	_roster_teams = teams


func _sync_roster() -> void:
	var ids: Array = runtime.get_player_ids()
	var roster: Array = []
	for entry in ids:
		roster.append(int(entry.get("id", -1)))
	roster.sort()
	if roster == _roster_ids:
		return
	var previous_names := _roster_names
	_remember_roster(ids)
	if bool(runtime.is_net_client()) and Time.get_ticks_msec() >= _net_notice_ready_ms:
		var lines := SUBSTITUTION_NOTICES.build_lines(previous_names, _roster_names)
		if not lines.is_empty():
			var changed := SUBSTITUTION_NOTICES.changed_ids(previous_names, _roster_names)
			var teams: Array = []
			for i in mini(changed["out"].size(), changed["in"].size()):
				teams.append(int(_roster_teams.get(int(changed["in"][i]), -1)))
			hud.show_substitution_notice(lines, teams)
	actors.sync_roster(ids)


# The local human whose action is charging. The same C++ source covers open play
# and set-piece kicks (HumanController::GetChargeRatio); the penalty reticle's
# `set_piece_charge` is a separate value and must not gate this bar.
func _update_charge_bar(snap: Dictionary, poses: Dictionary) -> void:
	var ratio := float(snap.get("charge_ratio", 0.0))
	var player_id := int(snap.get("charge_player_id", -1))
	if ratio <= 0.0 or player_id < 0:
		hud.set_charge(0.0, Vector2.ZERO)
		return
	var pose: Dictionary = poses.get(player_id, {})
	var root: Vector3 = pose.get("pos", Vector3.INF)
	if not root.is_finite():
		hud.set_charge(0.0, Vector2.ZERO)
		return
	# Raw C++ (x length, y width, z height) -> the actors' world basis. Set pieces
	# anchor above the head because the close camera cuts the feet; open play
	# anchors on the ground under the player.
	var set_piece := bool(snap.get("in_set_piece", false))
	var anchor := actors.global_transform * Vector3(root.x, root.y, 2.45 if set_piece else 0.0)
	if camera.is_position_behind(anchor):
		hud.set_charge(0.0, Vector2.ZERO)
		return
	hud.set_charge(ratio, camera.unproject_position(anchor), set_piece)


func _process(delta: float) -> void:
	if not started:
		return
	if replay.is_active():
		replay.update(delta)
		return
	if demo:
		_run_demo()
	var current_ids: Array = runtime.get_human_player_ids()
	if not current_ids.is_empty():
		actors.set_controlled_ids(current_ids)
	var snap: Dictionary = runtime.get_snapshot()
	if snap.is_empty():
		return
	if bool(runtime.is_net_active()) and not _net_connection_lost(snap):
		_update_network_pause(snap)
		# The break is over once every peer voted and the host unpaused; drop
		# the bridge latch so the break overlay closes on the host too. Only
		# clear after the break was actually entered, or a freshly forced break
		# would be cancelled before the HUD can pause it.
		var break_paused := bool(snap.get("paused", false)) \
			and (bool(snap.get("phase_break", false)) \
				or bool(snap.get("phase_break_pending", false)))
		if break_paused:
			_net_break_seen = true
		if _net_break_seen and not bool(snap.get("paused", false)) \
				and not bool(snap.get("phase_break", false)):
			runtime.clear_phase_break_pending()
			_net_break_seen = false
	shootout.update(snap, delta)
	_sync_phase_break(snap)
	_sync_match_over(snap)
	_sync_shootout_order_pending(snap)
	_sync_net_order_start()
	_sync_order_plate()
	# A substitution applied at the C++ restart changes the active roster: add
	# the new bodies and drop the players who left the pitch. The thin client
	# derives its own banner from the delta (the original client applies the
	# substitution but keeps no notice book).
	_sync_roster()
	var poses := actors.apply_runtime()
	actors.sync_ball(snap)
	actors.update_referee_card(snap)
	camera_rig.update(snap)
	goal_nets.update()
	replay.record(poses)
	replay.on_snapshot(snap)
	actors.update_reticle(snap)
	actors.apply_park_visibility(snap)
	actors.set_labels_visible(not camera_rig.stadium and not replay.is_active())
	var piece := int(snap.get("set_piece_type", 0))
	if piece == 0:
		piece = int(snap.get("referee_set_piece", 0))
	var close_labels := bool(snap.get("shootout_active", false)) \
		or (bool(snap.get("in_set_piece", false)) and piece in [2, 3, 4, 6])
	actors.update_labels(camera, close_labels)
	hud.apply_snapshot(snap, actors.get_controlled(), actors.count(), camera_rig.stadium,
		environment_view.lighting_name())
	_update_charge_bar(snap, poses)

	frames += 1
	if shot_path != "" and not shot_taken and frames >= shot_frame:
		shot_taken = true
		_save_screenshot.call_deferred()
	if frames % 60 == 0:
		print("slice frame=", frames, " tick=", snap.get("tick"), " in_play=", snap.get("in_play"),
			" player=", actors.get_controlled(), " ball=", snap.get("ball_pos"))


func _input(event: InputEvent) -> void:
	if not started:
		return
	# The pad reaches every instance on the PC: only the focused window may feed
	# the match, or both peers act on the same pad.
	if (event is InputEventJoypadButton or event is InputEventJoypadMotion) \
			and not InputSetup.window_focused(self):
		# Consume it too: an unhandled pad event drives Godot's built-in ui_*
		# focus navigation in this window's pause/result menus.
		if get_viewport() != null:
			get_viewport().set_input_as_handled()
		return
	if _host_lost:
		# The host is gone: the only move left is back to the main menu.
		if event is InputEventKey:
			var lost_key := event as InputEventKey
			if lost_key.pressed and not lost_key.echo \
					and lost_key.keycode in [KEY_ENTER, KEY_KP_ENTER, KEY_SPACE, KEY_ESCAPE]:
				_return_to_main_menu()
				if get_viewport() != null:
					get_viewport().set_input_as_handled()
		elif event is InputEventJoypadButton:
			var lost_joy := event as InputEventJoypadButton
			if lost_joy.pressed and int(lost_joy.button_index) in [
					JOY_BUTTON_A, JOY_BUTTON_B, JOY_BUTTON_START]:
				_return_to_main_menu()
				if get_viewport() != null:
					get_viewport().set_input_as_handled()
		return
	if side_select_overlay != null:
		# The mirrored side-select overlay owns the input; it consumes its own
		# events, the match must not act on the same buttons.
		return
	if pause_menu != null and pause_menu.has_local_side_select():
		# The local side-select overlay is driven by UiNav; do not consume the
		# event (or Enter/Esc starve). Keep the C++ device state in sync so a
		# held direction released over the overlay does not stick afterwards.
		_forward_overlay_input(event)
		return
	var viewport := get_viewport()
	var menu_before := _menu_open()
	if event is InputEventJoypadButton:
		_handle_gamepad_button(event as InputEventJoypadButton)
		if menu_before or _menu_open() or pause_menu.is_open():
			# GUI focus navigation also listens to the D-pad; the menu already
			# consumed this event, otherwise focus skips a row.
			if viewport != null:
				viewport.set_input_as_handled()
		return
	if event is InputEventJoypadMotion:
		_handle_gamepad_motion(event as InputEventJoypadMotion)
		if game_plan != null and game_plan.is_open() or pause_menu.is_open() or menu_before:
			if viewport != null:
				viewport.set_input_as_handled()
		return
	if not (event is InputEventKey):
		return
	var key_event := event as InputEventKey
	if key_event.echo:
		return
	_handle_key(key_event)
	if menu_before or _menu_open() or pause_menu.is_open() \
			or key_event.keycode in [KEY_ESCAPE, KEY_TAB]:
		# Same double-step guard as above: a pause/game-plan key must not also
		# drive Godot's GUI focus or press the focused button.
		if viewport != null:
			viewport.set_input_as_handled()


func _other_menu_open() -> bool:
	return replay.is_active() or match_over.is_open() \
		or (shootout_order != null and shootout_order.is_open()) \
		or hud.is_taker_menu_open() \
		or side_select_overlay != null \
		or (game_plan != null and game_plan.is_open())


func _menu_open() -> bool:
	return _other_menu_open() or pause_menu.is_open()


func _can_pause() -> bool:
	if _menu_open():
		return false
	var snap: Dictionary = runtime.get_snapshot()
	return not bool(snap.get("game_over", false)) \
		and not bool(snap.get("shootout_active", false))


func _open_pause(device := -1) -> void:
	_resume_fade_at_ms = 0
	_resume_sequence = false
	_ensure_pause_menu()
	pause_menu.set_team(_pause_team(device))
	pause_menu.set_waiting("")
	pause_menu.open()
	runtime.pause_match()
	_release_sticks()
	_release_buttons()


# Phase break (original MatchPhasePage): the design-system pause screen with the
# period caption and a "begin <period>" continue tile. The runtime pauses when
# the latched break opens; a network host broadcasts that pause, a thin client
# only mirrors the host snapshot.
func _sync_phase_break(snap: Dictionary) -> void:
	var breaking := bool(snap.get("phase_break_pending", false)) \
		or bool(snap.get("phase_break", false))
	if not breaking or bool(snap.get("game_over", false)) \
			or bool(snap.get("shootout_active", false)):
		if pause_menu.is_break():
			pause_menu.dismiss()
		return
	if choice_needed(snap):
		# A level score at 90:00 is the choice screen's latch, not the period
		# break: the choice overlay pauses the match itself (see _sync_match_over).
		if pause_menu.is_break():
			pause_menu.dismiss()
		return
	if pause_menu.is_break():
		return
	# A local submenu owns the frozen match: open the break screen when it closes.
	if game_plan != null and game_plan.is_open():
		return
	if not bool(runtime.is_net_client()):
		runtime.begin_phase_break()
	_show_break_overlay(snap)


func _show_break_overlay(snap: Dictionary) -> void:
	var next_phase := int(snap.get("phase_break_next_phase", 0))
	if next_phase <= 0:
		# Thin client: the host's latch never runs here, so its match phase is
		# the period being started.
		next_phase = int(snap.get("match_phase", 0))
	_ensure_pause_menu()
	pause_menu.open_break(next_phase, _pause_team(-1))
	_release_sticks()
	_release_buttons()


# End of match and the 90:00 draw: one overlay, two screens. The result screen
# also owns the finished shootout (the C++ GameOver follows its celebration).
func _sync_match_over(snap: Dictionary) -> void:
	# PENALTIES hands the frozen match to the order screen: the draw choice is
	# closed and reopens only if the order is cancelled.
	if shootout_order != null and shootout_order.is_open():
		if match_over.is_choice():
			match_over.dismiss()
		return
	if bool(snap.get("game_over", false)):
		var caption := ""
		var series_scores := Vector2i(-1, -1)
		if bool(snap.get("shootout_active", false)):
			var s0 := int(snap.get("shootout_score0", 0))
			var s1 := int(snap.get("shootout_score1", 0))
			series_scores = Vector2i(s0, s1)
			caption = UiText.t("result.penalties_score", {"home": s0, "away": s1})
		if not match_over.is_open() or match_over.is_choice():
			match_over.open_result(caption, series_scores)
		return
	if choice_needed(snap):
		if not match_over.is_choice():
			if not bool(runtime.is_net_client()):
				runtime.begin_phase_break()
			match_over.set_choice_device(_over_device())
			match_over.open_choice()
			_release_sticks()
			_release_buttons()
		return
	if match_over.is_open():
		match_over.dismiss()


# The 120' draw parks the series in C++ (shootout_order_pending). Both peers open
# the order screen; each edits its own half and the host starts the series.
func _sync_shootout_order_pending(snap: Dictionary) -> void:
	var pending := bool(snap.get("shootout_order_pending", false))
	if not pending:
		if _pending_order_active and shootout_order != null:
			shootout_order.close_now()
			_pending_order_active = false
		return
	if (shootout_order != null and shootout_order.is_open()) \
			or side_select_overlay != null:
		return
	# Same as the pause screen: a direction held through the 120' whistle must
	# not stay held when this overlay takes the input.
	_release_sticks()
	_release_buttons()
	_open_shootout_order(true)


# A level score at the end of regulation: the C++ referee latched the extra-time
# phase break and the choice screen takes over from the period break. Static so
# the routing is testable without a live match.
static func choice_needed(snap: Dictionary) -> bool:
	if bool(snap.get("strict_rules", false)):
		return false
	var breaking := bool(snap.get("phase_break_pending", false)) \
		or bool(snap.get("phase_break", false))
	# The host's latch names the period being started; a thin client never runs
	# that latch, but its match phase already names the same period.
	var next_phase := int(snap.get("phase_break_next_phase", 0))
	if next_phase <= 0:
		next_phase = int(snap.get("match_phase", 0))
	return breaking \
		and next_phase == 3 \
		and int(snap.get("score0", 0)) == int(snap.get("score1", 0)) \
		and not bool(snap.get("game_over", false)) \
		and not bool(snap.get("shootout_active", false))


func _on_end_choice(id: String) -> void:
	match id:
		"classic":
			runtime.continue_after_phase_break()
		"penalties":
			# Irreversible: the choice menu goes away, its order screen takes over.
			match_over.dismiss()
			_release_sticks()
			_release_buttons()
			# Both peers open the order screen from this snapshot flag.
			runtime.set_shootout_order_pending(true)
			_open_shootout_order()
		"draw":
			runtime.debug_force_game_over()


# Order screen between the 90:00 PENALTIES choice and StartShootout. Local 2P
# shows both squads side by side; in a network match each peer configures its
# own half in parallel (the client sends its order to the host).
func _ensure_shootout_order() -> void:
	if shootout_order != null:
		return
	shootout_order = GpfShootoutOrder.new()
	add_child(shootout_order)
	shootout_order.setup()
	shootout_order.confirmed.connect(_on_shootout_order_confirmed)
	shootout_order.unreadied.connect(_on_shootout_order_unreadied)


func _open_shootout_order(pending := false) -> void:
	if shootout_order != null and shootout_order.is_open():
		return
	_ensure_shootout_order()
	var teams := _human_teams()
	var lists: Array = []
	for raw_team in teams:
		var team := int(raw_team)
		var entries: Array = runtime.get_shootout_order(team)
		if entries.is_empty():
			continue
		var device := _order_device(team)
		var side := "home" if team == 0 else "away"
		lists.append({
			"team": team,
			"name": _order_team_name(team),
			"crest": UiAssets.package_crest(ShellState.match_package.get(side, {})),
			"entries": entries,
			"device_kind": str(device.get("kind", "keyboard")),
			"device_id": int(device.get("device", 0)),
			"local": true,
		})
	if lists.is_empty():
		# Without a local order there is nothing to configure; only an offline
		# match may fall back to the default series, a peer must wait for start.
		if not bool(runtime.is_net_active()):
			runtime.start_shootout()
		return
	# The screen always keeps two halves. A team that is not ordered here (the
	# AI in 1P, the opponent on a net host) shows a READY plate.
	if lists.size() == 1:
		var other := 1 - int(lists[0]["team"])
		var other_entries: Array = runtime.get_shootout_order(other)
		if not other_entries.is_empty():
			var other_side := "home" if other == 0 else "away"
			lists.append({
				"team": other,
				"name": _order_team_name(other),
				"crest": UiAssets.package_crest(
					ShellState.match_package.get(other_side, {})),
				"entries": other_entries,
				"device_kind": "",
				"device_id": -1,
				# Offline the AI half is fixed; in a net match the plate waits
				# until that peer's order actually arrives.
				"ready": not bool(runtime.is_net_active()) \
					or bool(runtime.is_shootout_order_prepared(other)),
				"local": false,
			})
	lists.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a["team"]) < int(b["team"]))
	_pending_order_active = pending
	shootout_order.open_lists(lists)


func _order_device(team: int) -> Dictionary:
	for controller in ShellState.controllers:
		if not (controller is Dictionary):
			continue
		var side := "away" if str(controller.get("side", "home")) == "away" else "home"
		var side_team := 1 if side == "away" else 0
		if side_team == team:
			return {
				"kind": str(controller.get("kind", "keyboard")),
				"device": int(controller.get("device", 0)),
			}
	return {}


func _order_team_name(team: int) -> String:
	var side := "home" if team == 0 else "away"
	var name := str(ShellState.match_package.get(side, {}).get("short_name", "")).strip_edges()
	if name.is_empty():
		name = str(ShellState.match_package.get(side, {}).get("name", "")).strip_edges()
	if name.is_empty():
		name = UiText.t("match.team_fallback", {"num": team + 1})
	return name


func _on_shootout_order_confirmed(orders: Array) -> void:
	if bool(runtime.is_net_client()):
		# Each peer orders its own team; send it and wait for the host to start.
		for order in orders:
			runtime.send_shootout_order(int(order.get("team", -1)), order.get("ids", []), true)
		return
	for order in orders:
		var team := int(order.get("team", -1))
		if team < 0 or not bool(runtime.set_shootout_order(team, order.get("ids", []))):
			shootout_order.set_note(UiText.t("shootout.err.apply_order"))
			return
	if bool(runtime.is_net_active()):
		# The peer's half is configured in parallel; start once its order is in.
		_net_order_pending = true
		_sync_net_order_start()
		return
	if not bool(runtime.start_shootout()):
		shootout_order.set_note(UiText.t("shootout.err.start"))
		return
	_pending_order_active = false
	shootout_order.close_order()


# Net host: the series starts when both halves have their confirmed order.
func _sync_net_order_start() -> void:
	if not _net_order_pending or side_select_overlay != null \
			or not bool(runtime.is_net_active()) \
			or bool(runtime.is_net_client()):
		return
	if not bool(runtime.is_shootout_order_prepared(1 - _net_local_team())):
		return
	_net_order_pending = false
	runtime.start_shootout()
	shootout_order.close_order()


# The opponent plate shows READY only after that peer confirmed its order.
func _sync_order_plate() -> void:
	if shootout_order == null or not shootout_order.is_open() \
			or not bool(runtime.is_net_active()):
		return
	var own := shootout_order.local_team()
	if own < 0:
		return
	shootout_order.set_plate_ready(1 - own,
		bool(runtime.is_shootout_order_prepared(1 - own)))


# A side took its READY back: un-arm the host's start gate and clear the
# prepared flag (locally on the host, over the wire from a net client).
func _on_shootout_order_unreadied(team: int) -> void:
	_net_order_pending = false
	if bool(runtime.is_net_client()):
		runtime.send_shootout_order(team, [], false)
	else:
		runtime.set_shootout_order_prepared(team, false)


# The other window now owns the pad: zero it, or the runtime keeps the last
# stick/button state and the player keeps running with the match unfocused.
func _on_window_focus_lost() -> void:
	# Releases are harmless without a live match, and they must happen even while
	# a match is rebuilding: the runtime keeps the last button/stick state.
	_release_sticks()
	_release_buttons()


# Function states are edge-tracked too: a direction held when the pause opens
# would otherwise stay down after the side-select trip and make that arrow feel
# dead (or keep the player running).
func _release_buttons() -> void:
	for function in 18:
		runtime.set_button(function, false)
	# D-pad buttons are edge-tracked in SDL; release them too so a held
	# direction does not survive the pause/side-select trip.
	for device in input_slots:
		var slot := int(input_slots[device])
		for button in 21:
			runtime.set_gamepad_button(slot, button, false)


# Stick axes are event-driven: the runtime keeps the last value, so a stick
# pushed when the pause opens would keep running after resume. Zero them.
func _release_sticks() -> void:
	for device in input_slots:
		var slot := int(input_slots[device])
		runtime.set_gamepad_axis(slot, JOY_AXIS_LEFT_X, 0.0)
		runtime.set_gamepad_axis(slot, JOY_AXIS_LEFT_Y, 0.0)


# The lineup card shows the team of the human who opened the pause: the pad
# that pressed Start in local 2P, otherwise the first configured human (the
# keyboard in 1P).
func _pause_team(device: int) -> int:
	# A network side swap is applied by the host after this scene read the shell
	# setup, so the lobby is the live source for the local team.
	var net_team := _net_local_team()
	if net_team >= 0:
		return net_team
	# Runtime setup reflects a live network side change; ShellState would still
	# hold the side chosen in the lobby.
	if runtime != null and is_instance_valid(runtime) and runtime.has_method("get_controller_setup"):
		var setup: Array = runtime.get_controller_setup()
		var slot := int(input_slots.get(device, -1)) if device >= 0 else -1
		for entry in setup:
			if not (entry is Dictionary):
				continue
			var kind := str(entry.get("kind", "keyboard"))
			var matches := device < 0
			if not matches and kind == "gamepad" and slot >= 0 \
					and int(entry.get("slot", -1)) == slot:
				matches = true
			elif not matches and kind == "keyboard" and device == 0:
				matches = true
			if not matches:
				continue
			var side := int(entry.get("side", 0))
			if side != 0:
				return 1 if side > 0 else 0
	for controller in ShellState.controllers:
		if not (controller is Dictionary):
			continue
		if device < 0 or int(controller.get("device", -1)) == device:
			return 1 if str(controller.get("side", "home")) == "away" else 0
	return int(_human_teams()[0])


# The 90:00 choice belongs to the host / P1. A network client waits for the
# host; locally the first configured controller owns it (keyboard events arrive
# with device -1 because Godot reports 0 for both a keyboard and the first pad).
func _over_owner_ok(device: int) -> bool:
	if runtime != null and is_instance_valid(runtime) \
			and runtime.has_method("is_net_client") and bool(runtime.is_net_client()):
		return false
	for controller in ShellState.controllers:
		if not (controller is Dictionary):
			continue
		if str(controller.get("kind", "keyboard")) == "keyboard":
			return device < 0
		return device == int(controller.get("device", -1))
	return device < 0


# The device that owns the local choice (P1): a gamepad id, or -1 for keyboard.
func _over_device() -> int:
	for controller in ShellState.controllers:
		if not (controller is Dictionary):
			continue
		if str(controller.get("kind", "keyboard")) == "keyboard":
			return -1
		return int(controller.get("device", -1))
	return -1


func _on_pause_resume() -> void:
	# LAN pause is peer-equal: the host only unpauses once every peer has voted
	# (NetMatchSession::ProcessHost consumes the all-resume-ready event).
	if bool(runtime.is_net_active()):
		runtime.net_action("set_resume_ready", 0, 1, 0)
		pause_menu.set_waiting(UiText.t("pause.waiting_rival"))
		pause_menu.set_hint(UiText.t("pause.resume_vote_sent"))
		return
	if pause_menu.is_break():
		runtime.continue_after_phase_break()
		return
	runtime.resume_match()


# Back out of the READY view: withdraw the pause vote so the match cannot
# resume behind the pause menu.
func _on_ready_cancelled() -> void:
	_resume_fade_at_ms = 0
	if bool(runtime.is_net_active()):
		runtime.net_action("set_resume_ready", 0, 0, 0)
	pause_menu.set_waiting("")
	pause_menu.set_hint("")


func _update_network_pause(snap: Dictionary) -> void:
	var paused := bool(snap.get("paused", false))
	var game_over := bool(snap.get("game_over", false))
	var blocked := game_over \
		or bool(snap.get("shootout_active", false)) \
		or bool(snap.get("shootout_order_pending", false)) \
		or bool(snap.get("phase_break", false)) \
		or bool(snap.get("phase_break_pending", false))
	var info: Dictionary = runtime.net_lobby()
	var lobby: Dictionary = info.get("lobby", {})
	var side_select := bool(lobby.get("side_select", false))
	# The roster change that opens side selection is only visible as a delta:
	# remember the live list until the flag flips.
	var roster_status := ""
	var missing_peer := false
	if side_select:
		roster_status = _roster_change_status(lobby)
		# Leaving the page is blocked while a whole side is unmanned (the peer
		# left): the freed side plays as AI but the exit used to land on a dead
		# pause, so the host waits for the rejoin or confirms with READY.
		var filled := [false, false]
		for player in lobby.get("players", []):
			var side := int(player.get("side", 2))
			if side == 0 or side == 1:
				filled[side] = true
		missing_peer = not filled[0] or not filled[1]
	else:
		_net_last_player_ids = _lobby_player_ids(lobby)

	# A disconnect/join owns the screen even over the 90:00 choice, the penalty
	# order, a running shootout or the period break: the host pauses, the freed
	# side goes to AI, and every peer returns to the side page. The series order
	# lives in C++ and survives, so a rejoin can take the same team back and
	# continue it.
	if game_over and side_select_overlay != null:
		side_select_overlay.queue_free()
		side_select_overlay = null
	if side_select and not game_over:
		_net_order_pending = false
		if shootout_order != null and shootout_order.is_open():
			shootout_order.close_now()
		if pause_menu.is_open():
			pause_menu.dismiss()
		if side_select_overlay == null:
			_side_select_from_settings = false
		_ensure_side_select_overlay(roster_status, missing_peer)
		return

	# The phase break is a resume vote on every peer too: keep its overlay and
	# only refresh the vote counts.
	if pause_menu.is_break():
		if not paused:
			_resume_sequence = false
			_resume_fade_at_ms = 0
			pause_menu.dismiss()
			return
		if _resume_sequence:
			return
		_show_resume_votes(lobby)
		return

	if not paused:
		_resume_sequence = false
		_resume_fade_at_ms = 0
		if game_plan != null and game_plan.is_open():
			game_plan.close_plan()
			hud.set_visible(true)
		if pause_menu.is_open():
			pause_menu.dismiss()
		return
	if _resume_sequence:
		# Both votes are in: the READY view already faded out and the host
		# unpauses shortly. Keep the pause menu from reopening in between.
		return
	if blocked:
		if game_plan != null and game_plan.is_open():
			game_plan.close_plan()
			hud.set_visible(true)
		if pause_menu.is_open():
			pause_menu.dismiss()
		return
	if not _menu_open():
		_ensure_pause_menu()
		pause_menu.set_team(_pause_team(-1))
		pause_menu.open()
		_release_sticks()
	if not pause_menu.is_open():
		return
	_show_resume_votes(lobby)


func _show_resume_votes(lobby: Dictionary) -> void:
	var players: Array = lobby.get("players", [])
	var ready := 0
	for player in players:
		if bool(player.get("resume_ready", false)):
			ready += 1
	if pause_menu.is_ready() and not players.is_empty() and ready >= players.size():
		# Everyone voted: let the READY view finish its entry animation, then
		# fade it out on both peers ahead of the host's delayed unpause.
		var now := Time.get_ticks_msec()
		if _resume_fade_at_ms == 0:
			_resume_fade_at_ms = now + RESUME_READY_DWELL_MS
		elif now >= _resume_fade_at_ms:
			_resume_fade_at_ms = 0
			_resume_sequence = true
			pause_menu.dismiss_ready()
			return
	else:
		_resume_fade_at_ms = 0
	pause_menu.set_waiting(UiText.t("pause.waiting_rival_count",
		{"ready": ready, "total": players.size()}))
	pause_menu.set_hint(UiText.t("pause.resume_ready_hint",
		{"ready": ready, "total": players.size()}))


func _on_pause_replay() -> void:
	pause_menu.set_hint(UiText.t("pause.replay_unavailable"))


func _open_side_select() -> void:
	if side_select_overlay != null or _host_lost:
		return
	if not bool(runtime.is_net_active()):
		pause_menu.set_hint(UiText.t("pause.side_select_net_only"))
		return
	# IngamePage::GoSideSelect -> CancelResumeVote: withdraw this peer's
	# Continue vote so the match cannot resume behind the overlay.
	runtime.net_action("set_resume_ready", 0, 0, 0)
	pause_menu.hide_for_submenu()
	if not bool(runtime.net_side_select_open()):
		pause_menu.open()
		pause_menu.set_hint(UiText.t("pause.side_select_unavailable"))
		return
	_side_select_from_settings = true
	_ensure_side_select_overlay()


func _ensure_side_select_overlay(status: String = "",
		missing_peer := false) -> void:
	if side_select_overlay != null or _host_lost:
		return
	_side_select_layer = CanvasLayer.new()
	_side_select_layer.name = "SideSelectLayer"
	_side_select_layer.layer = 8
	add_child(_side_select_layer)
	var overlay: Control = NETWORK_SIDES_SCENE.instantiate()
	overlay.name = "NetworkSidesResume"
	overlay.set("resume_mode", true)
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.connect("closed", _on_side_select_closed)
	_side_select_layer.add_child(overlay)
	side_select_overlay = overlay
	overlay.call("set_missing_peer", missing_peer)
	if not status.is_empty():
		overlay.call("set_status", status)
	# Fade only the side-select content: the stage/scrim must cover the pitch from
	# the first frame, otherwise the bright 3D field flashes while it fades in.
	_fade_screen(_side_select_content(overlay), true)


func _side_select_content(overlay: Control) -> Control:
	var view := overlay.get_node_or_null("SideSelectView") if overlay != null else null
	var content := view.get_node_or_null("Design/PanelWrap") if view != null else null
	return content if content != null else overlay


func _on_side_select_closed() -> void:
	_close_side_select_overlay(true)


func _close_side_select_overlay(reopen_pause: bool) -> void:
	if _side_select_closing:
		return
	_side_select_closing = true
	var overlay := side_select_overlay
	var layer := _side_select_layer
	side_select_overlay = null
	_side_select_layer = null
	if overlay != null and is_instance_valid(overlay):
		await _fade_screen(_side_select_content(overlay), false)
		overlay.queue_free()
	if layer != null and is_instance_valid(layer):
		layer.queue_free()
	_side_select_closing = false
	if not reopen_pause or _host_lost:
		return
	var from_settings := _side_select_from_settings
	_side_select_from_settings = false
	# A commit resumed the match (nothing to show); a cancel stayed paused.
	# Return to the settings page if opened from Settings, or straight to the
	# pause root if opened by a peer disconnect/join so the host can quit or
	# resume against AI.
	var snap: Dictionary = runtime.get_snapshot()
	if bool(snap.get("paused", false)) \
			and not (match_over != null and match_over.is_choice()):
		_ensure_pause_menu()
		if from_settings:
			pause_menu.open_settings_page()
		else:
			pause_menu.set_team(_pause_team(-1))
			pause_menu.open()


func _fade_screen(target: Control, show: bool) -> void:
	if target == null or DisplayServer.get_name() == "headless":
		return
	target.pivot_offset = target.size * 0.5
	if show:
		target.modulate.a = 0.0
		target.scale = Vector2(0.96, 0.96)
	var tween := create_tween().set_parallel(true)
	tween.tween_property(target, "modulate:a", 1.0 if show else 0.0,
		0.24 if show else 0.15) \
		.set_trans(Tween.TRANS_CUBIC if show else Tween.TRANS_QUAD) \
		.set_ease(Tween.EASE_OUT if show else Tween.EASE_IN)
	tween.tween_property(target, "scale",
		Vector2.ONE if show else Vector2(0.96, 0.96), 0.24 if show else 0.15) \
		.set_trans(Tween.TRANS_CUBIC if show else Tween.TRANS_QUAD) \
		.set_ease(Tween.EASE_OUT if show else Tween.EASE_IN)
	await tween.finished


func _lobby_player_ids(lobby: Dictionary) -> Array:
	var ids: Array = []
	for player in lobby.get("players", []):
		ids.append(int(player.get("id", -1)))
	ids.sort()
	return ids


func _roster_change_status(lobby: Dictionary) -> String:
	if _net_last_player_ids.is_empty():
		return ""
	var ids := _lobby_player_ids(lobby)
	if ids == _net_last_player_ids:
		return ""
	for id in _net_last_player_ids:
		if not ids.has(id):
			return UiText.t("match.net.player_disconnected")
	for id in ids:
		if not _net_last_player_ids.has(id):
			return UiText.t("match.net.player_joined")
	return ""


func _net_connection_lost(snap: Dictionary) -> bool:
	if _host_lost:
		return true
	if not bool(runtime.is_net_client()):
		return false
	if int(snap.get("net_connection", -1)) != 0:
		return false
	_host_lost = true
	_show_host_disconnected()
	return true


func _show_host_disconnected() -> void:
	_close_side_select_overlay(false)
	pause_menu.dismiss()
	if game_plan != null and game_plan.is_open():
		game_plan.close_plan()
		hud.set_visible(true)
	if shootout_order != null and shootout_order.is_open():
		shootout_order.close_now()
	if hud != null and hud.is_taker_menu_open():
		hud.close_taker_menu(false)
	# The match is already over and the host left the lobby: there is nothing left
	# to show here, so leave with him instead of a dead-end "host disconnected"
	# note over the result screen (whose buttons the note also blocks).
	if match_over.is_open():
		_return_to_main_menu()
		return
	if _net_status_layer == null:
		_net_status_layer = CanvasLayer.new()
		_net_status_layer.name = "NetStatus"
		_net_status_layer.layer = 9
		add_child(_net_status_layer)
		_net_status_modal = UiModal.new()
		_net_status_modal.name = "HostDisconnectedModal"
		_net_status_modal.theme = UiTheme.load_or_build()
		_net_status_layer.add_child(_net_status_modal)
		_net_status_modal.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
		_net_status_modal.action_chosen.connect(func(_id: String) -> void:
			_return_to_main_menu()
		)
		_net_status_modal.closed.connect(_return_to_main_menu)
	_net_status_layer.visible = true
	_open_host_disconnected_modal()


func _open_host_disconnected_modal() -> void:
	if _net_status_modal == null:
		return
	var nav := get_node_or_null("/root/UiNav")
	var gp := nav != null and bool(nav.using_gamepad())
	_net_status_modal.open(
		UiText.t("match.net.host_disconnected_body"),
		[{"id": "menu", "label": UiText.t("match.net.main_menu"), "key": "A" if gp else "↵"}]
	)


func _handle_gamepad_button(event: InputEventJoypadButton) -> void:
	var device := int(event.device)
	var button := int(event.button_index)
	var pressed := bool(event.pressed)
	if shootout_order != null and shootout_order.is_open():
		shootout_order.handle_joy(event)
		return
	if match_over.is_open():
		if pressed and (not match_over.is_choice() or _over_owner_ok(device)):
			match_over.handle_joy(event)
		return
	# Start is the pause key and works from any pad, even one that is not
	# assigned to a side in this match.
	if pressed and button == JOY_BUTTON_START:
		# The plan's exit is its READY overlay (B / Esc); Start is unused there.
		if game_plan != null and game_plan.is_open():
			return
		if pause_menu.is_open():
			pause_menu.close()
			return
		if not _other_menu_open():
			if _can_pause():
				_open_pause(device)
			return
	if game_plan != null and game_plan.is_open():
		game_plan.handle_joy_button(event)
		return
	if pause_menu.is_open():
		# Menu consumes presses; releases go straight to the runtime so a held pad
		# button does not stay down when the match resumes.
		if pause_menu.handle_joy(event) or pressed:
			return
		if input_slots.has(device):
			runtime.set_gamepad_button(int(input_slots[device]), button, false)
		return
	# The taker's own device owns the overlay; another local player's pad must
	# keep driving its team (the runtime freezes the taker on its side).
	if hud.is_taker_menu_open():
		if hud.accepts_taker_menu_joy(device):
			hud.handle_taker_menu_joy(event)
			return
		if input_slots.has(device):
			runtime.set_gamepad_button(int(input_slots[device]), button, pressed)
		return
	if not input_slots.has(device):
		return
	var slot := int(input_slots[device])
	if _menu_open():
		if not pressed:
			return
		var keycode := -1
		match button:
			JOY_BUTTON_A, JOY_BUTTON_START:
				keycode = KEY_ENTER
			JOY_BUTTON_B:
				keycode = KEY_ESCAPE
			JOY_BUTTON_DPAD_UP:
				keycode = KEY_UP
			JOY_BUTTON_DPAD_DOWN:
				keycode = KEY_DOWN
			JOY_BUTTON_DPAD_LEFT:
				keycode = KEY_LEFT
			JOY_BUTTON_DPAD_RIGHT:
				keycode = KEY_RIGHT
		if keycode != -1:
			_handle_key(_synthetic_key(keycode))
		return
	# Back/Select opens the taker menu, same as Tab, but only from the taker's
	# own pad (the series owns its own participants, so it is left out).
	if pressed and button == JOY_BUTTON_BACK \
			and not bool(runtime.get_snapshot().get("shootout_active", false)):
		hud.toggle_taker_menu("gamepad", device)
		return
	runtime.set_gamepad_button(slot, button, pressed)


func _handle_gamepad_motion(event: InputEventJoypadMotion) -> void:
	var device := int(event.device)
	if shootout_order != null and shootout_order.is_open():
		shootout_order.handle_joy_motion(event)
		return
	if match_over.is_open():
		return
	if game_plan != null and game_plan.is_open():
		game_plan.handle_joy_motion(event)
		return
	if pause_menu.is_open():
		# PauseScreen polls the stick itself (GamepadRepeat).
		return
	if hud.is_taker_menu_open():
		if hud.accepts_taker_menu_joy(device):
			hud.handle_taker_menu_joy_motion(event)
		elif input_slots.has(device):
			runtime.set_gamepad_axis(int(input_slots[device]), int(event.axis), event.axis_value)
		return
	if not input_slots.has(device):
		return
	if _menu_open():
		return
	runtime.set_gamepad_axis(int(input_slots[device]), int(event.axis), event.axis_value)


func _synthetic_key(keycode: int) -> InputEventKey:
	var key := InputEventKey.new()
	key.keycode = keycode
	key.pressed = true
	return key


func _forward_overlay_input(event: InputEvent) -> void:
	# No set_input_as_handled(): UiNav must still see the event. This only
	# mirrors the hardware state into the paused C++ match so releases land.
	if event is InputEventKey:
		var key := event as InputEventKey
		if key.echo:
			return
		for function in SettingsStore.functions_for_key(key.keycode):
			runtime.set_button(int(function), key.pressed)
	elif event is InputEventJoypadButton:
		var joy := event as InputEventJoypadButton
		var device := int(joy.device)
		if input_slots.has(device):
			runtime.set_gamepad_button(int(input_slots[device]),
				int(joy.button_index), joy.pressed)
	elif event is InputEventJoypadMotion:
		var motion := event as InputEventJoypadMotion
		var device := int(motion.device)
		if input_slots.has(device):
			runtime.set_gamepad_axis(int(input_slots[device]),
				int(motion.axis), motion.axis_value)


func _debug_keys_enabled() -> bool:
	return hud != null and not hud.is_legacy_hidden()


func _handle_key(key_event: InputEventKey) -> void:
	if shootout_order != null and shootout_order.is_open():
		shootout_order.handle_key(key_event)
		return
	var debug_on := _debug_keys_enabled()
	if debug_on and key_event.keycode == KEY_F4:
		if key_event.pressed:
			_start_fresh_match()
		return
	if debug_on and key_event.keycode == KEY_F5:
		# Skip to the next break: the host (or a local match) pushes the clock to
		# the period end; the referee's own whistle opens the break.
		if key_event.pressed and not _menu_open() \
				and not (bool(runtime.is_net_active()) and bool(runtime.is_net_client())):
			runtime.debug_skip_to_period_end()
		return
	if match_over.is_open():
		# The end-of-match overlay is modal: the 90:00 choice is owned by P1
		# locally, the result screen takes any local device.
		if not match_over.is_choice() or _over_owner_ok(-1):
			match_over.handle_key(key_event)
		return
	if game_plan != null and game_plan.is_open():
		game_plan.handle_key(key_event)
		return
	if pause_menu.is_open():
		# Presses belong to the menu, but releases must still reach the runtime:
		# otherwise a direction held when the pause opened stays stuck down and
		# the player keeps running the wrong way after resume.
		if pause_menu.handle_key(key_event):
			return
	if replay.is_active():
		if key_event.pressed and key_event.keycode in [KEY_SPACE, KEY_ESCAPE, KEY_ENTER]:
			replay.finish()
		return
	# Alt+X toggles the dev text HUD (hidden by default) and gates all match
	# debug keys; the design-system HUD (score, banners, substitutions, hints)
	# stays on screen (ticket 10).
	if (key_event.keycode == KEY_X or key_event.physical_keycode == KEY_X) \
			and key_event.alt_pressed:
		if key_event.pressed:
			hud.toggle_legacy_hud()
		return
	if debug_on and key_event.keycode == KEY_F6:
		if key_event.pressed:
			camera_rig.toggle()
		return
	if debug_on and key_event.keycode == KEY_F7:
		if key_event.pressed:
			environment_view.regenerate_pitch()
		return
	if debug_on and key_event.keycode == KEY_F8:
		if key_event.pressed:
			environment_view.cycle_lighting()
			goal_nets.set_frame_night(environment_view.lighting_name() == "Night")
		return
	var shootout_running := bool(runtime.get_snapshot().get("shootout_active", false))
	if debug_on and key_event.keycode == KEY_F3:
		if key_event.pressed and not shootout_running:
			if hud.is_taker_menu_open():
				hud.close_taker_menu(false)
			runtime.debug_force_shootout()
		return
	# The series owns the set pieces, the taker order and the parking: ignore the debug set-piece,
	# Tab and F2 keys while it runs. Movement/action buttons MUST keep flowing to the runtime below:
	# the series needs the aim stick, the shot button and the keeper's dive stick.
	if not shootout_running:
		if debug_on and key_event.keycode == KEY_F2:
			if key_event.pressed:
				runtime.toggle_debug_park_opponents()
			return
		if key_event.keycode == KEY_TAB:
			if key_event.pressed:
				hud.toggle_taker_menu("keyboard", 0)
			return
		if hud.is_taker_menu_open():
			if hud.accepts_taker_menu_keyboard() \
					and hud.handle_taker_menu_key(key_event):
				return
			# A keyboard that does not own the overlay is another local player's
			# input and keeps flowing to the runtime below.
		if key_event.pressed and key_event.keycode == KEY_ESCAPE and _can_pause():
			_open_pause()
			return
		if debug_on and SET_PIECE_KEYS.has(key_event.keycode):
			if key_event.pressed:
				var human_team: int = runtime.get_human_team_id()
				if human_team < 0:
					human_team = 0
				var team := human_team
				if key_event.alt_pressed:
					team = 1 - human_team
				runtime.debug_force_set_piece(SET_PIECE_KEYS[key_event.keycode], team)
			return
	var functions: Array = SettingsStore.functions_for_key(key_event.keycode)
	for function in functions:
		runtime.set_button(int(function), key_event.pressed)


func _run_demo() -> void:
	if frames < 90:
		runtime.set_button(1, true)
		runtime.set_button(14, true)
	elif frames == 90:
		runtime.set_button(1, false)
		runtime.set_button(14, false)
		runtime.set_button(7, true)
	elif frames == 125:
		runtime.set_button(7, false)


func _start_fresh_match() -> void:
	# Career matches cannot be restarted once kicked off (F4 or button).
	if _is_career_mode():
		return
	# Restarting a LAN match locally would desync the peers; a rematch must go
	# back through the network lobby (ticket 18, follow-up).
	if bool(runtime.is_net_active()):
		push_warning("GpfSlice: a LAN rematch must be started from the network lobby")
		return
	# The build is async now, so a second request (F4 held, a second menu press)
	# could start a second match on top of the one being built.
	if _restarting:
		return
	_restarting = true
	# Tear down the presentation, ask C++ for a fresh match and rebuild the actors
	# from the new match's player list (F4 debug key and the end-of-match menu).
	# The build runs on the runtime's worker: the curtain stays up and animates
	# instead of freezing the frame.
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null:
		busy.call("begin_named", &"scene_load", -1, Color(-1.0, 0.0, 0.0, 0.0), true, true)
	# Nothing may tick or read the runtime while the worker builds the match.
	started = false
	# Input is dropped while `started` is false, so a button released during the
	# build would stay pressed in the runtime and leak into the new match.
	_release_sticks()
	_release_buttons()
	if replay.is_active():
		replay.finish()
	replay.reset()
	hud.reset()
	shootout.reset()
	if shootout_order != null:
		shootout_order.close_now()
	match_over.hide_now()
	# The previous match's committed plan must not leak into the new one.
	if pause_menu != null:
		pause_menu.set_plan_lineups({})
	actors.reset()
	_roster_ids = []
	_roster_names = {}
	_roster_teams = {}
	_net_notice_ready_ms = 0
	if game_plan != null:
		game_plan.clear_local_orders()
	_configure_input()
	SettingsStore.apply_to_runtime(runtime)
	var started_build: bool = runtime.restart_match() if _sync_build \
		else runtime.restart_match_async()
	if not started_build:
		push_error("GpfRuntime restart failed: " + str(runtime.get_last_error()))
		_restarting = false
		_drop_loader_after_draw()
		return
	_building = not _sync_build
	if _building and not await _await_match_build():
		push_error("GpfRuntime restart failed: " + str(runtime.get_last_error()))
		_restarting = false
		_drop_loader_after_draw()
		return
	goal_nets.update()
	await _build_presentation()
	_restarting = false
	_drop_loader_after_draw()
	print("new match: ids=", runtime.get_player_ids().size(),
		" tick=", runtime.get_tick())


func _on_match_over_advance() -> void:
	if _is_career_host_or_local():
		_finish_career_match(false)
		return
	_return_to_main_menu()


func _on_pause_forfeit() -> void:
	if _is_career_host_or_local():
		_finish_career_match(true)
		return
	_return_to_main_menu()


func _finish_career_match(is_forfeit: bool) -> void:
	if _leaving:
		return
	_leaving = true
	if replay.is_active():
		replay.finish()
	if match_over.is_open():
		match_over.dismiss()
		if match_over.is_open():
			await match_over.closed
	elif pause_menu != null and pause_menu.is_open():
		pause_menu.dismiss()
	var busy := get_node_or_null("/root/UiBusy")
	if busy != null and DisplayServer.get_name() != "headless":
		busy.call("begin_named", &"scene_load", -1, Color(-1.0, 0.0, 0.0, 0.0), true, false)
		var deadline := Time.get_ticks_usec() + 300_000
		while not bool(busy.call("is_opaque")) and Time.get_ticks_usec() < deadline:
			await get_tree().process_frame
	else:
		await get_tree().process_frame
	var report: Dictionary = {}
	if runtime != null and is_instance_valid(runtime) and runtime.has_method("get_match_report"):
		report = runtime.get_match_report()
	if runtime != null and is_instance_valid(runtime) and bool(runtime.is_net_active()):
		runtime.net_leave()
	var ctx := CareerSession.pending_match.duplicate(true)
	var pkg := ShellState.match_package.duplicate(true)
	if is_forfeit:
		CareerMatchSettlement.commit_forfeit(
			CareerSession.career, CareerSession.catalog, CareerSession.store,
			ctx, pkg, report)
	else:
		CareerMatchSettlement.commit_played(
			CareerSession.career, CareerSession.catalog, CareerSession.store,
			ctx, pkg, report)
	CareerSession.clear_pending_match()
	var transition := get_node_or_null("/root/UiTransition")
	if transition != null:
		transition.change_scene_loading_when_ready(CAREER_HUB_SCENE)
	else:
		if busy != null:
			busy.call("end_named", &"scene_load")
		get_tree().change_scene_to_file(CAREER_HUB_SCENE)


func _return_to_main_menu() -> void:
	if _leaving:
		return
	_leaving = true
	if replay.is_active():
		replay.finish()
	# Fade the end-of-match overlay out before the scene swap; an instant cut made
	# ADVANCE look like the screen just vanished.
	if match_over.is_open():
		match_over.dismiss()
		if match_over.is_open():
			await match_over.closed
	elif pause_menu != null and pause_menu.is_open():
		pause_menu.dismiss()
	# Leaving a LAN match tears the session down before the menu appears.
	if runtime != null and is_instance_valid(runtime) and bool(runtime.is_net_active()):
		runtime.net_leave()
	var transition := get_node_or_null("/root/UiTransition")
	if transition != null:
		transition.change_scene_when_ready(MAIN_MENU_SCENE)
	else:
		get_tree().change_scene_to_file(MAIN_MENU_SCENE)


func _return_to_team_select() -> void:
	if not CareerSession.pending_match.is_empty():
		CareerSession.clear_pending_match()
		if runtime != null and is_instance_valid(runtime) and bool(runtime.is_net_active()):
			runtime.net_leave()
		var transition := get_node_or_null("/root/UiTransition")
		if transition != null:
			transition.change_scene_loading(CAREER_HUB_SCENE)
		else:
			get_tree().change_scene_to_file(CAREER_HUB_SCENE)
		return
	get_tree().change_scene_to_file(TEAM_SELECT_SCENE)


func _save_screenshot() -> void:
	await RenderingServer.frame_post_draw
	var image := get_viewport().get_texture().get_image()
	var err := image.save_png(shot_path)
	print("screenshot saved=", shot_path, " err=", err)
	get_tree().quit()

