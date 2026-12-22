extends SceneTree
# LAN two-process career probe: child process for check_gpf_career_net_two_process.gd.
# Deliberately never instantiates TeamCatalog or reads SQLite rosters — everything
# (teams, lineups, transferred-in player, youth academy player >= 900_000_001,
# fatigue, blocked flags, match rules) comes purely from e_NetMessage_CareerPayload.
#
# Usage:
#   godot --headless --path . -s res://tests/gpf_career_net_client_probe.gd -- \
#       ADDRESS PORT RESULT_PATH MODE MARKER_BACK_READY MARKER_PLAN_READY MARKER_PLAN_DONE

var failures: Array[String] = []
var runtime: Node
var probe_result: Dictionary = {}
var match_setup: Dictionary = {}
var last_snapshot: Dictionary = {}


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() < 4:
		print("CAREER PROBE FAIL: expected ADDRESS PORT RESULT_PATH MODE")
		quit(1)
		return

	probe_result = {
		"status": "fail",
		"stage": "init",
		"address": args[0],
		"port": int(args[1]),
		"mode": args[3],
	}
	var marker_back_ready := _arg(args, 4)
	var marker_plan_ready := _arg(args, 5)
	var marker_plan_done := _arg(args, 6)
	var ok := _run(args[0], int(args[1]), args[3],
		marker_back_ready, marker_plan_ready, marker_plan_done)
	probe_result["status"] = "ok" if ok and failures.is_empty() else "fail"
	probe_result["failures"] = failures
	_write_result(args[2], probe_result)
	print("CAREER PROBE: ", probe_result["status"], " mode=", args[3], " stage=", probe_result.get("stage", ""))
	for failure in failures:
		print("CAREER PROBE FAIL: ", failure)
	if runtime != null and bool(runtime.is_net_active()):
		runtime.net_leave()
	quit(0 if probe_result["status"] == "ok" else 1)


func _arg(args: PackedStringArray, index: int) -> String:
	if index >= args.size():
		return ""
	var value := args[index]
	return "" if value == "-" else value


func _check(condition: bool, message: String) -> bool:
	if not condition:
		failures.append(message)
		print("CAREER PROBE FAIL: ", message)
	return condition


func _write_result(path: String, result: Dictionary) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return
	file.store_string(JSON.stringify(result))
	file.close()


func _write_marker(path: String, text: String) -> void:
	if path.is_empty():
		return
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file != null:
		file.store_string(text)
		file.close()


func _file_exists(path: String) -> bool:
	return not path.is_empty() and FileAccess.file_exists(path)


func _wait_until(predicate: Callable, timeout_ms: int, poll_ms: int = 40) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if bool(predicate.call()):
			return true
		OS.delay_msec(poll_ms)
	return false


func _lobby_state() -> Dictionary:
	return Dictionary(runtime.net_lobby().get("lobby", {}))


func _poll_connected() -> bool:
	var info: Dictionary = runtime.net_lobby()
	probe_result["local_id"] = info.get("local_id", -1)
	probe_result["connection"] = info.get("connection", -1)
	probe_result["reject_text"] = info.get("reject_text", "")
	return int(info.get("connection", 0)) == 3


func _poll_payload_and_career() -> bool:
	var lobby := _lobby_state()
	var payload := String(runtime.net_get_career_payload())
	return bool(lobby.get("career_mode", false)) and not payload.is_empty()


func _poll_phase(target: int) -> bool:
	return int(_lobby_state().get("phase", -1)) == target


func _poll_setup() -> bool:
	match_setup = runtime.net_take_match_setup()
	return not match_setup.is_empty()


func _poll_remote() -> bool:
	runtime.step_fixed(10)
	last_snapshot = runtime.get_snapshot()
	return int(last_snapshot.get("match_time_ms", 0)) > 0


func _poll_side_select_open() -> bool:
	runtime.step_fixed(10)
	return bool(_lobby_state().get("side_select", false))


func _poll_side_select_closed() -> bool:
	runtime.step_fixed(10)
	last_snapshot = runtime.get_snapshot()
	return not bool(_lobby_state().get("side_select", true)) \
		and not bool(last_snapshot.get("paused", true))


func _collect_squad_info(team_idx: int) -> Dictionary:
	var squad: Dictionary = runtime.get_squad(team_idx)
	var all_ids: Array = []
	var active_ids: Array = []
	var fatigue_by_id: Dictionary = {}
	for p in squad.get("players", []):
		if not (p is Dictionary):
			continue
		var pid := int(p.get("database_id", -1))
		all_ids.append(pid)
		if bool(p.get("active", false)):
			active_ids.append(pid)
		fatigue_by_id[str(pid)] = int(p.get("fatigue", -1))
	return {
		"all_ids": all_ids,
		"active_ids": active_ids,
		"fatigue_by_id": fatigue_by_id,
	}


func _run(address: String, port: int, mode: String,
		marker_back_ready: String, marker_plan_ready: String,
		marker_plan_done: String) -> bool:
	probe_result["stage"] = "runtime"
	runtime = ClassDB.instantiate("GpfRuntimeNode")
	if runtime == null:
		return _check(false, "GpfRuntimeNode is not registered")
	runtime.set("manual_step", true)
	runtime.set("human_control", false)
	runtime.set("auto_start_match", false)
	get_root().add_child(runtime)
	runtime.start_runtime_now()
	if not runtime.is_runtime_ready():
		return _check(false, "client runtime did not start: " + String(runtime.get_last_error()))

	probe_result["stage"] = "join"
	if not _check(runtime.net_join(address, port, "CareerClient"),
			"net_join failed: " + String(runtime.get_last_error())):
		return false
	if not _wait_until(_poll_connected, 15000):
		probe_result["stage"] = "connect"
		return _check(false, "client did not connect (conn=%s reject=%s)" % [
			probe_result.get("connection"), probe_result.get("reject_text")])

	var info: Dictionary = runtime.net_lobby()
	probe_result["accepted"] = bool(info.get("accepted", false))
	if not _check(bool(info.get("accepted", false)),
			"host rejected client: " + String(info.get("reject_text", ""))):
		return false

	if mode == "rejoin":
		return _run_rejoin()

	probe_result["stage"] = "career-payload"
	if not _check(_wait_until(_poll_payload_and_career, 10000),
			"client did not receive career_mode=true and CareerPayload"):
		return false

	var initial_payload := String(runtime.net_get_career_payload())
	var decoded_teams := CareerPayloadCodec.decode_teams(initial_payload)
	var decoded_lineups := CareerPayloadCodec.decode_lineups(initial_payload)
	probe_result["decoded_home_name"] = str((decoded_teams.get("home", {}) as Dictionary).get("name", ""))
	probe_result["decoded_away_name"] = str((decoded_teams.get("away", {}) as Dictionary).get("name", ""))
	probe_result["decoded_own_side"] = str(decoded_teams.get("own_side", ""))
	_check(not decoded_teams.is_empty(), "decode_teams succeeds without SQLite")
	_check(not decoded_lineups.is_empty(), "decode_lineups succeeds without SQLite")

	var home_ml: MatchLineup = decoded_lineups.get("home")
	var away_ml: MatchLineup = decoded_lineups.get("away")
	_check(home_ml != null and home_ml.is_valid(), "decoded home MatchLineup is valid")
	_check(away_ml != null and away_ml.is_valid(), "decoded away MatchLineup is valid")

	# Pick away side and ready up -> lobby must skip phase 1 (Teams) and go straight to phase 2 (Options).
	probe_result["stage"] = "sides-to-options"
	_check(runtime.net_action("set_side", 1, 1, 0), "client set_side=1 failed")
	_check(runtime.net_action("set_ready", 0, 1, 0), "client set_ready=1 failed")
	if not _check(_wait_until(_poll_phase.bind(2), 12000),
			"lobby did not skip Teams and reach phase 2 (Options), got phase=%s" % _lobby_state().get("phase", -1)):
		return false
	probe_result["phase_after_sides"] = int(_lobby_state().get("phase", -1))

	# Test VOTE_BACK_TO_SIDES (3) from Options -> back to phase 0 (Sides) with team_ready=[true,true].
	probe_result["stage"] = "back-to-sides"
	_check(runtime.net_action("hubvote", 0, 3, 0), "client VOTE_BACK_TO_SIDES failed")
	if not _check(_wait_until(_poll_phase.bind(0), 12000),
			"lobby did not return to phase 0 (Sides) on VOTE_BACK_TO_SIDES"):
		return false
	var back_lobby := _lobby_state()
	probe_result["back_team_ready"] = back_lobby.get("team_ready", [])
	probe_result["back_team_ids"] = back_lobby.get("team_ids", [])
	_check(back_lobby.get("team_ready", []) == [true, true],
		"team_ready stayed [true, true] after VOTE_BACK_TO_SIDES")
	_write_marker(marker_back_ready, "back_ok")

	# Ready up again to re-enter Options.
	probe_result["stage"] = "sides-to-options-2"
	_check(runtime.net_action("set_ready", 0, 1, 0), "client second set_ready=1 failed")
	if not _check(_wait_until(_poll_phase.bind(2), 12000),
			"lobby did not re-enter phase 2 (Options)"):
		return false

	# Set up prematch_plan_data from decoded career payload (just like network_match_hub._load_data).
	probe_result["stage"] = "prematch-plan"
	var initial_pkg := CareerPayloadCodec.decode_package(initial_payload, {})
	if not _check(not initial_pkg.is_empty(), "decode_package initial succeeds"):
		return false
	runtime.clear_prematch_plan_data()
	if not _check(bool(runtime.set_match_package(initial_pkg)), "client set_match_package initial succeeded"):
		return false
	_write_marker(marker_plan_ready, "plan_ready")

	# Wait for host to finish testing blocked PlanSwap and start match.
	if not _check(_wait_until(_file_exists.bind(marker_plan_done), 15000),
			"host did not finish blocked plan check"):
		return false

	# Capture prematch plan snapshot on client to confirm blocked swap was never broadcast.
	var own_side_idx := 0 if str(decoded_teams.get("own_side", "home")) == "home" else 1
	probe_result["prematch_own_order"] = Array(runtime.debug_get_plan_order(own_side_idx))

	# Receive MatchSetup, clear prematch_plan_data, decode FINAL career payload (no SQLite!), start match.
	probe_result["stage"] = "match-setup"
	if not _check(_wait_until(_poll_setup, 20000), "client did not receive MatchSetup"):
		return false
	probe_result["team_ids"] = match_setup.get("team_ids", [])

	probe_result["stage"] = "build-match"
	var final_payload := String(runtime.net_get_career_payload())
	runtime.clear_prematch_plan_data()
	var final_pkg := CareerPayloadCodec.decode_package(final_payload, {})
	if not _check(not final_pkg.is_empty(), "decode_package final succeeds"):
		return false
	if not _check(bool(runtime.set_match_package(final_pkg)), "client set_match_package final succeeded"):
		return false
	if not _check(bool(runtime.start_match()),
			"client start_match failed: " + String(runtime.get_last_error())):
		return false

	probe_result["stage"] = "remote-match"
	var saw_remote := _wait_until(_poll_remote, 20000)
	_check(saw_remote, "client received live remote snapshot")
	var snap := last_snapshot
	probe_result["net_active"] = bool(snap.get("net_active", false))
	probe_result["net_is_client"] = bool(snap.get("net_is_client", false))
	probe_result["strict_rules"] = bool(snap.get("strict_rules", false))
	probe_result["tick"] = int(snap.get("tick", -1))
	probe_result["match_time_ms"] = int(snap.get("match_time_ms", -1))
	probe_result["team0_name"] = String(snap.get("team0_name", ""))
	probe_result["team1_name"] = String(snap.get("team1_name", ""))
	probe_result["own_squad"] = _collect_squad_info(own_side_idx)

	_check(bool(snap.get("net_active", false)), "client snapshot net_active == true")
	_check(bool(snap.get("net_is_client", false)), "client snapshot net_is_client == true")
	_check(bool(snap.get("strict_rules", false)), "client snapshot strict_rules == true")
	_check(int(snap.get("tick", 0)) > 0, "client tick advanced")
	return failures.is_empty()


func _run_rejoin() -> bool:
	probe_result["rejoin"] = true
	probe_result["stage"] = "rejoin-setup"
	if not _check(_wait_until(_poll_setup, 20000),
			"rejoining client did not receive MatchSetup"):
		return false

	# CareerPayload MUST have arrived strictly before MatchSetup!
	var payload := String(runtime.net_get_career_payload())
	probe_result["payload_before_setup"] = not payload.is_empty()
	if not _check(not payload.is_empty(),
			"rejoining client had empty CareerPayload when MatchSetup arrived"):
		return false

	var decoded_teams := CareerPayloadCodec.decode_teams(payload)
	var own_side_idx := 0 if str(decoded_teams.get("own_side", "home")) == "home" else 1
	probe_result["stage"] = "rejoin-build"
	runtime.clear_prematch_plan_data()
	var pkg := CareerPayloadCodec.decode_package(payload, {})
	if not _check(not pkg.is_empty(), "rejoining client decoded CareerPayload without SQLite"):
		return false
	if not _check(bool(runtime.set_match_package(pkg)), "rejoining client set_match_package failed"):
		return false
	if not _check(bool(runtime.start_match()),
			"rejoining client start_match failed: " + String(runtime.get_last_error())):
		return false

	probe_result["stage"] = "rejoin-snapshot"
	if not _check(_wait_until(_poll_remote, 20000), "rejoining client received no snapshot"):
		return false
	if not _check(_wait_until(_poll_side_select_open, 15000),
			"rejoining client did not see side_select open"):
		return false
	_check(runtime.net_action("set_ready", 0, 1, 0), "rejoining client set_ready failed")
	if not _check(_wait_until(_poll_side_select_closed, 20000),
			"rejoining client did not see side_select close & resume"):
		return false

	last_snapshot = runtime.get_snapshot()
	probe_result["net_active"] = bool(last_snapshot.get("net_active", false))
	probe_result["net_is_client"] = bool(last_snapshot.get("net_is_client", false))
	probe_result["strict_rules"] = bool(last_snapshot.get("strict_rules", false))
	probe_result["tick"] = int(last_snapshot.get("tick", -1))
	probe_result["match_time_ms"] = int(last_snapshot.get("match_time_ms", -1))
	probe_result["own_squad"] = _collect_squad_info(own_side_idx)
	_check(int(probe_result["match_time_ms"]) > 0, "rejoining client has live match_time_ms")
	_check(bool(probe_result["strict_rules"]), "rejoining client has strict_rules == true")
	return failures.is_empty()
