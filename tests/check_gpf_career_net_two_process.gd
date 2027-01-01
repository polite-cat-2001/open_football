extends SceneTree
# LAN two-process career E2E check (Spec §11 Test 5, Ticket 07):
# - Host builds a career match with a transferred-in player, youth academy
#   player (>= 900_000_001), fatigued starter (62), and a blocked player.
# - Client joins over localhost without ever opening TeamCatalog/SQLite:
#   receives career_mode=true & CareerPayload, skips Teams (Sides -> Options),
#   exercises VOTE_BACK_TO_SIDES preserving team_ready=[true,true], rejects
#   blocked PlanSwap without relaying BroadcastPlanSwap, enters the match and
#   sees custom players + starting fatigue + strict_rules.
# - Client disconnects -> host opens side_select (resume_mode) and resumes vs AI.
# - Second client rejoins mid-match -> receives CareerPayload strictly BEFORE
#   MatchSetup, builds match without SQLite, resumes and sees academy player.
# - Subsequent plain net_host resets career_mode == false & empty payload.
# - Also verifies career network UI adapters' back-vote action & status text.
#
# Run:  godot --headless --path . -s res://tests/check_gpf_career_net_two_process.gd

const CLIENT_SCRIPT := "res://tests/gpf_career_net_client_probe.gd"
const PORT_FIRST := 28151
const PORT_TRIES := 20

var failures: Array[String] = []
var runtime: Node
var last_snapshot: Dictionary = {}
var client_result: Dictionary = {}
var rejoin_result: Dictionary = {}


func _init() -> void:
	_test_ui_back_vote_text()
	_run_two_process()
	print("== check_gpf_career_net_two_process: ", "PASS" if failures.is_empty() else "FAIL", " ===")
	quit(0 if failures.is_empty() else 1)


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _test_ui_back_vote_text() -> void:
	# Verify network_kit_select and network_match_hub back-vote status for VOTE_BACK_TO_SIDES.
	var kit_src := FileAccess.get_file_as_string("res://scripts/ui/network_kit_select.gd")
	var hub_src := FileAccess.get_file_as_string("res://scripts/ui/network_match_hub.gd")
	_check(kit_src.contains("VOTE_BACK_TO_SIDES") and kit_src.contains("GOING BACK TO SIDE SELECT..."),
		"network_kit_select wires VOTE_BACK_TO_SIDES and side-select status text")
	_check(hub_src.contains("VOTE_BACK_TO_SIDES") and hub_src.contains("GOING BACK TO SIDE SELECT..."),
		"network_match_hub wires VOTE_BACK_TO_SIDES and side-select status text")


func _lobby() -> Dictionary:
	return Dictionary(runtime.net_lobby().get("lobby", {}))


func _has_players(count: int) -> bool:
	return (_lobby().get("players", []) as Array).size() >= count


func _client_on_side(side: int) -> bool:
	var players: Array = _lobby().get("players", [])
	return players.size() >= 2 and int(players[1].get("side", -1)) == side


func _phase_is(phase: int) -> bool:
	return int(_lobby().get("phase", -1)) == phase


func _wait_until(predicate: Callable, timeout_ms: int, poll_ms: int = 40) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if bool(predicate.call()):
			return true
		OS.delay_msec(poll_ms)
	return false


func _poll_file_exists(path: String) -> bool:
	return FileAccess.file_exists(path)


func _poll_file_exists_stepping(path: String) -> bool:
	runtime.step_fixed(10)
	return FileAccess.file_exists(path)


func _poll_kickoff_ready() -> bool:
	runtime.step_fixed(10)
	last_snapshot = runtime.get_snapshot()
	return bool(last_snapshot.get("in_play", false)) \
		and bool(last_snapshot.get("in_set_piece", false)) \
		and int(last_snapshot.get("referee_taker", -1)) > 0


func _poll_kickoff_taken() -> bool:
	runtime.step_fixed(10)
	last_snapshot = runtime.get_snapshot()
	return bool(last_snapshot.get("in_play", false)) \
		and not bool(last_snapshot.get("in_set_piece", true))


func _poll_json_stepping(path: String, out_key: String) -> bool:
	runtime.step_fixed(10)
	if not FileAccess.file_exists(path):
		return false
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var text := f.get_as_text()
	f.close()
	var parsed = JSON.parse_string(text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return false
	if out_key == "client":
		client_result = parsed
	else:
		rejoin_result = parsed
	return true


func _poll_disconnected_side_select() -> bool:
	runtime.step_fixed(10)
	last_snapshot = runtime.get_snapshot()
	return bool(last_snapshot.get("paused", false)) \
		and bool(_lobby().get("side_select", false)) \
		and (_lobby().get("players", []) as Array).size() == 1


func _poll_unpaused() -> bool:
	runtime.step_fixed(10)
	last_snapshot = runtime.get_snapshot()
	return not bool(last_snapshot.get("paused", true))


func _poll_rejoin_all_ready() -> bool:
	runtime.step_fixed(10)
	var players: Array = _lobby().get("players", [])
	if players.size() < 2:
		return false
	for p in players:
		if not bool(p.get("ready", false)):
			return false
	return true


func _to_int_array(raw) -> Array[int]:
	var out: Array[int] = []
	if raw is Array or raw is PackedInt32Array:
		for item in raw:
			out.append(int(item))
	return out


func _write_marker(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_string(text)
		f.close()


func _host_any_port() -> int:
	for offset in PORT_TRIES:
		var port := PORT_FIRST + offset
		if runtime.net_host(port, "CareerHost"):
			return port
	return -1


func _run_two_process() -> void:
	var catalog := TeamCatalog.new()
	if not catalog.load_data_root():
		_check(false, "host catalog failed to load: " + catalog.error)
		return

	var club_id := ShellState.DEFAULT_HOME_TEAM_ID
	var other_club_id := ShellState.DEFAULT_AWAY_TEAM_ID
	var career := CareerFactory.create(catalog, club_id, "Lan Manager", 1, 7777, "none", "static")
	_check(career != null, "host CareerFactory.create succeeds")
	if career == null:
		catalog.close()
		return

	# Inject 1 transferred-in player from another club + 1 generated youth academy player (>= 900_000_001).
	var other_squad := catalog.career_squad(other_club_id, false)
	var transfer_pid_str := str((other_squad[0] as Dictionary).get("id", ""))
	var transfer_pid := int(transfer_pid_str)
	career.club_deltas[str(club_id)] = {"in": [transfer_pid_str], "out": []}
	career.club_deltas[str(other_club_id)] = {"in": [], "out": [transfer_pid_str]}

	var gen_id_str := CareerPlayers.allocate_id(career)
	var gen_id := int(gen_id_str)
	var gen_stats := {}
	for k in PlayerStats.STAT_NAMES:
		gen_stats[k] = 78
	CareerPlayers.store_generated(career, {
		"id": gen_id_str,
		"name": "Mateo Academy",
		"firstname": "Mateo",
		"lastname": "Academy",
		"birth_date": "2008-03-14",
		"role": "CM",
		"career_role": "CM",
		"height": 182,
		"height_cm": 182,
		"foot": "right",
		"strong_foot": 0,
		"skin_color": 1,
		"hair_style": "short01",
		"hair_color": "brown",
		"overall": 78.0,
		"pot": 90.0,
		"shirt_number": 55,
		"generated": true,
		"stats": gen_stats,
	})
	(career.club_deltas[str(club_id)]["in"] as Array).append(gen_id_str)
	career.player_ids.append(transfer_pid_str)
	career.player_ids.append(gen_id_str)
	career.shirt_numbers[gen_id_str] = 55

	# Pick a distinct starter to give starting fatigue 62, and a distinct player to mark injured (blocked).
	var own_roster := CareerSquad.roster(catalog, career, str(club_id), false)
	var distinct_pids: Array[String] = []
	for rp in own_roster:
		var rpid := str((rp as Dictionary).get("id", ""))
		if rpid != transfer_pid_str and rpid != gen_id_str:
			distinct_pids.append(rpid)
	var pid_blocked_str := distinct_pids[distinct_pids.size() - 1]
	var pid_blocked := int(pid_blocked_str)

	CareerCondition.ensure_player_states(career, career.player_ids)
	career.player_state[pid_blocked_str]["injury"] = {"type": "Hamstring", "until": "2026-12-15"}

	var fixture := CareerSeason.next_fixture(career)
	career.data["date"] = str(fixture.get("date", career.date))
	var ctx := CareerMatchContext.build(catalog, career, "online_host")
	_check(not ctx.is_empty(), "CareerMatchContext.build(online_host) succeeds: " + CareerMatchContext.last_error)
	if ctx.is_empty():
		catalog.close()
		return

	var own_side := str(ctx["own_side"])
	var own_side_idx := 0 if own_side == "home" else 1
	var own_lineup: MatchLineup = ctx["%s_lineup" % own_side]
	# Ensure transfer_pid and gen_id are in the starting XI so both are active on pitch!
	if not own_lineup.lineup.has(transfer_pid):
		own_lineup.swap_players(int(own_lineup.lineup[2]), transfer_pid)
	if not own_lineup.lineup.has(gen_id):
		own_lineup.swap_players(int(own_lineup.lineup[3]), gen_id)
	var pid_fatigued := int(own_lineup.lineup[4])
	(ctx["fatigue_%s" % own_side] as Dictionary)[pid_fatigued] = 62
	career.player_state[str(pid_fatigued)]["fatigue"] = 62

	var builder := MatchPackage.new()
	var opts := career.match_settings()
	var pkg := builder.build_from_career(catalog, career, ctx, {}, opts, {})
	_check(not pkg.is_empty(), "MatchPackage.build_from_career succeeds: " + builder.error)
	if pkg.is_empty():
		catalog.close()
		return

	var payload_json := CareerPayloadCodec.encode(pkg)
	_check(not payload_json.is_empty(), "CareerPayloadCodec.encode succeeds")
	var home_id := int((pkg["home"] as Dictionary)["database_id"])
	var away_id := int((pkg["away"] as Dictionary)["database_id"])

	runtime = ClassDB.instantiate("GpfRuntimeNode")
	_check(runtime != null, "host GpfRuntimeNode instantiated")
	if runtime == null:
		catalog.close()
		return
	runtime.set("manual_step", true)
	runtime.set("human_control", false)
	runtime.set("auto_start_match", false)
	get_root().add_child(runtime)
	runtime.start_runtime_now()
	if not runtime.is_runtime_ready():
		_check(false, "host runtime failed: " + String(runtime.get_last_error()))
		catalog.close()
		return

	var port := _host_any_port()
	_check(port > 0, "host bound port %d" % port)
	if port <= 0:
		catalog.close()
		return

	_check(bool(runtime.net_set_career_payload(payload_json, home_id, away_id,
		float(opts["difficulty"]), float(opts["duration"]))),
		"host net_set_career_payload succeeded")
	_check(bool(_lobby().get("career_mode", false)), "host lobby career_mode == true")

	var result_path := ProjectSettings.globalize_path("user://gpf_career_client_probe.json")
	var rejoin_path := ProjectSettings.globalize_path("user://gpf_career_rejoin_probe.json")
	var marker_back_ready := ProjectSettings.globalize_path("user://gpf_career_back_ready.txt")
	var marker_plan_ready := ProjectSettings.globalize_path("user://gpf_career_plan_ready.txt")
	var marker_plan_done := ProjectSettings.globalize_path("user://gpf_career_plan_done.txt")
	var tmp_files := [result_path, rejoin_path, marker_back_ready, marker_plan_ready, marker_plan_done]
	for path in tmp_files:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)

	var args := PackedStringArray([
		"--headless",
		"--path", ProjectSettings.globalize_path("res://"),
		"-s", CLIENT_SCRIPT,
		"--",
		"127.0.0.1", str(port), result_path, "normal",
		marker_back_ready, marker_plan_ready, marker_plan_done,
	])
	var pid := OS.create_process(OS.get_executable_path(), args)
	_check(pid > 0, "spawned career client process (pid=%d)" % pid)
	var pid2 := -1

	if pid > 0:
		_run_host_flow(port, pid, own_side_idx, transfer_pid, gen_id, pid_fatigued, pid_blocked,
			pkg, result_path, rejoin_path, marker_back_ready, marker_plan_ready, marker_plan_done)

	# Verify singleton reset on subsequent plain net_host!
	if runtime.is_net_active():
		runtime.net_leave()
	var plain_port := _host_any_port()
	_check(plain_port > 0, "subsequent plain net_host bound port %d" % plain_port)
	if plain_port > 0:
		_check(not bool(_lobby().get("career_mode", true)),
			"subsequent plain net_host resets career_mode == false")
		_check(String(runtime.net_get_career_payload()).is_empty(),
			"subsequent plain net_host clears career_payload")
		runtime.net_leave()

	if pid > 0 and OS.is_process_running(pid):
		OS.kill(pid)
	if pid2 > 0 and OS.is_process_running(pid2):
		OS.kill(pid2)
	for path in tmp_files:
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
	catalog.close()


func _run_host_flow(port: int, pid: int, own_side_idx: int, transfer_pid: int, gen_id: int,
		pid_fatigued: int, pid_blocked: int, pkg: Dictionary,
		result_path: String, rejoin_path: String,
		marker_back_ready: String, marker_plan_ready: String, marker_plan_done: String) -> void:
	if not _wait_until(_has_players.bind(2), 20000):
		_check(false, "career client never joined the lobby")
		return
	_check(true, "career client joined the lobby (dataVersion/dataHash skipped)")

	if not _wait_until(_client_on_side.bind(1), 10000):
		_check(false, "career client did not select away side")
		return
	_check(runtime.net_action("set_ready", 0, 1, 0), "host set_ready=1 accepted")

	if not _wait_until(_phase_is.bind(2), 12000):
		_check(false, "career lobby did not skip Teams to phase 2 (Options), phase=%s" % _lobby().get("phase", -1))
		return
	_check(true, "career lobby skipped Teams (Sides -> Options)")

	# Both vote VOTE_BACK_TO_SIDES (3) from Options.
	_check(runtime.net_action("hubvote", 0, 3, 0), "host VOTE_BACK_TO_SIDES accepted")
	if not _wait_until(_phase_is.bind(0), 12000):
		_check(false, "career lobby did not return to Sides on VOTE_BACK_TO_SIDES")
		return
	_check(_lobby().get("team_ready", []) == [true, true],
		"host lobby preserves team_ready=[true,true] after VOTE_BACK_TO_SIDES")
	_check(_wait_until(_poll_file_exists.bind(marker_back_ready), 12000),
		"client confirmed VOTE_BACK_TO_SIDES return")

	# Re-enter Options.
	_check(runtime.net_action("set_ready", 0, 1, 0), "host second set_ready=1 accepted")
	if not _wait_until(_phase_is.bind(2), 12000):
		_check(false, "career lobby did not re-enter Options")
		return

	# Set up host prematch_plan_data and test blocked PlanSwap rejection.
	runtime.clear_prematch_plan_data()
	_check(bool(runtime.set_match_package(pkg)), "host set_match_package succeeded")
	if not _wait_until(_poll_file_exists.bind(marker_plan_ready), 12000):
		_check(false, "client did not initialize prematch plan")
		return

	var before_ids := _to_int_array(runtime.debug_get_plan_order(own_side_idx))
	var starter_pid := int(before_ids[5]) if before_ids.size() > 5 else -1
	_check(starter_pid > 0 and before_ids.has(pid_blocked),
		"prematch plan contains starter %d and blocked player %d" % [starter_pid, pid_blocked])

	# Attempt blocked PlanSwap via net_commit_plan -> must be rejected without mutating plan or relaying!
	runtime.net_commit_plan(own_side_idx, PackedInt32Array([0, starter_pid, pid_blocked]))
	OS.delay_msec(250)
	var after_ids := _to_int_array(runtime.debug_get_plan_order(own_side_idx))
	_check(after_ids == before_ids,
		"blocked PlanSwap rejected on host (order unchanged)")
	_write_marker(marker_plan_done, "done")

	# Start the authoritative career match!
	_check(bool(runtime.net_start()), "host net_start succeeds: " + String(runtime.get_last_error()))
	if not _wait_until(_poll_kickoff_ready, 15000):
		_check(false, "host career match never reached kickoff")
		return
	var taker := int(last_snapshot.get("referee_taker", -1))
	runtime.select_player(taker)
	runtime.set_button(6, true)
	runtime.step_fixed(5)
	runtime.set_button(6, false)
	if not _wait_until(_poll_kickoff_taken, 15000):
		_check(false, "host could not take kickoff")
		return
	_check(true, "host took career match kickoff")

	# Wait for client 1 to finish verifying live snapshots, custom players, fatigue, and exit.
	if not _wait_until(_poll_json_stepping.bind(result_path, "client"), 25000):
		_check(false, "career client did not write probe JSON")
		return
	_check(str(client_result.get("status", "")) == "ok",
		"career client probe passed: " + str(client_result.get("failures", [])))
	var c_squad: Dictionary = client_result.get("own_squad", {})
	var c_active := _to_int_array(c_squad.get("active_ids", []))
	var c_all := _to_int_array(c_squad.get("all_ids", []))
	var c_fatigue: Dictionary = c_squad.get("fatigue_by_id", {})
	_check(c_active.has(transfer_pid),
		"client sees transferred-in player %d in active XI" % transfer_pid)
	_check(c_active.has(gen_id) and gen_id >= 900000001,
		"client sees youth academy player %d (>= 900_000_001) in active XI" % gen_id)
	_check(c_all.has(pid_blocked) and not c_active.has(pid_blocked),
		"client keeps blocked player %d out of active XI" % pid_blocked)
	var fat_val := int(c_fatigue.get(str(pid_fatigued), -1))
	_check(fat_val >= 55 and fat_val <= 65,
		"client sees starting fatigue ~62 for player %d (got %d)" % [pid_fatigued, fat_val])

	# Verify client prematch plan was NOT mutated by the rejected blocked swap.
	var c_prematch_ids := _to_int_array(client_result.get("prematch_own_order", []))
	_check(c_prematch_ids == before_ids,
		"blocked PlanSwap was not broadcast to client prematch plan")

	# Wait for client 1 disconnect -> host pauses and opens side_select (resume_mode).
	if not _wait_until(_poll_disconnected_side_select, 15000):
		_check(false, "host did not pause and open side_select after client disconnect")
		return
	_check(true, "host opened side_select (resume_mode) on client disconnect")
	_check(_lobby().get("team_ready", []) == [true, true],
		"host kept team_ready=[true,true] on client disconnect")

	# Host resumes match against AI!
	_check(runtime.net_action("set_ready", 0, 1, 0), "host set_ready=1 to continue vs AI")
	_check(bool(runtime.net_side_select_commit()), "host net_side_select_commit vs AI succeeded")
	if not _wait_until(_poll_unpaused, 10000):
		_check(false, "host did not unpause to continue vs AI")
		return
	var tick_before := int(last_snapshot.get("tick", 0))
	runtime.step_fixed(15)
	var tick_after := int(runtime.get_snapshot().get("tick", 0))
	_check(tick_after > tick_before,
		"host continued career match vs AI (%d -> %d)" % [tick_before, tick_after])

	# Spawn client 2 in "rejoin" mode while host match is running!
	var rejoin_args := PackedStringArray([
		"--headless",
		"--path", ProjectSettings.globalize_path("res://"),
		"-s", CLIENT_SCRIPT,
		"--",
		"127.0.0.1", str(port), rejoin_path, "rejoin", "-", "-", "-",
	])
	var pid2 := OS.create_process(OS.get_executable_path(), rejoin_args)
	_check(pid2 > 0, "spawned career rejoin client (pid=%d)" % pid2)
	if pid2 <= 0:
		return

	# Wait for host to open side_select on rejoin, ready up, and commit once both ready.
	var saw_rejoin_side := _wait_until(func() -> bool:
		runtime.step_fixed(10)
		return bool(_lobby().get("side_select", false)) and (_lobby().get("players", []) as Array).size() >= 2
	, 15000)
	_check(saw_rejoin_side, "host detected rejoining client and opened side_select")
	if saw_rejoin_side:
		runtime.net_action("set_ready", 0, 1, 0)
		if _wait_until(_poll_rejoin_all_ready, 15000):
			_check(bool(runtime.net_side_select_commit()), "host committed rejoin side_select")
		else:
			_check(false, "rejoining client never readied up in side_select")

	if not _wait_until(_poll_json_stepping.bind(rejoin_path, "rejoin"), 25000):
		_check(false, "rejoining client did not write probe JSON")
	else:
		_check(str(rejoin_result.get("status", "")) == "ok",
			"career rejoin client passed: " + str(rejoin_result.get("failures", [])))
		_check(bool(rejoin_result.get("payload_before_setup", false)),
			"rejoining client received CareerPayload strictly before MatchSetup")
		var r_active := _to_int_array((rejoin_result.get("own_squad", {}) as Dictionary).get("active_ids", []))
		_check(r_active.has(gen_id),
			"rejoining client sees youth academy player %d without SQLite" % gen_id)
		_check(r_active.has(transfer_pid),
			"rejoining client sees transferred-in player %d without SQLite" % transfer_pid)

	if OS.is_process_running(pid2):
		OS.kill(pid2)
