extends SceneTree
# Headless regression proof that AI attacking play drives forward decisively
# instead of retreating toward its own goal, takes shots when in range, and
# doesn't stall indefinitely on low-difficulty contain.
#
# Run:  godot --headless --path . -s res://tests/check_gpf_ai_attack.gd

const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")

const HOME_ID := 7633
const AWAY_ID := 8590

var failures: Array[String] = []
var runtime: Node


func _init() -> void:
	var package := MatchPackageFixture.build("", HOME_ID, AWAY_ID, {"duration": 0.5, "difficulty": 0.8})
	if package.is_empty():
		print("CHECK FAIL: match package could not be built")
		quit(1)
		return

	runtime = ClassDB.instantiate("GpfRuntimeNode")
	if runtime == null:
		print("CHECK FAIL: GpfRuntimeNode is not registered")
		quit(1)
		return
	runtime.set("manual_step", true)
	runtime.set("auto_start_match", false)
	runtime.set("human_control", true)
	runtime.set("seed", 20260101)
	if not bool(runtime.set_match_package(package)):
		print("CHECK FAIL: set_match_package failed: ", runtime.get_last_error())
		quit(1)
		return
	get_root().add_child(runtime)
	runtime.start_runtime_now()
	if not runtime.is_runtime_ready():
		print("CHECK FAIL: runtime did not start: ", runtime.get_last_error())
		quit(1)
		return

	_run()
	if failures.is_empty():
		print("CHECK PASS: gpf ai attack")
		quit(0)
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		quit(1)


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		failures.append(msg)
		print("  FAIL: ", msg)


func _measure(focus_team: int, samples: int) -> Dictionary:
	var team_players := {0: [], 1: []}
	for entry in runtime.get_player_ids():
		var t := int(entry.get("team", -1))
		var pid := int(entry.get("id", -1))
		if t == 0 or t == 1:
			team_players[t].append(pid)

	var fwd_m := 0.0
	var back_m := 0.0
	var max_back_run := 0.0
	var cur_back_run := 0.0
	var max_att_x := -100.0
	var prev_carrier := -1
	var prev_pos := Vector3.ZERO
	var passes := 0
	var prev_carrier_id_any := -1
	var prev_carrier_team := -1

	for _s in samples:
		runtime.step_fixed(10)
		var snap: Dictionary = runtime.get_snapshot()
		if not bool(snap.get("in_play", false)) or bool(snap.get("in_set_piece", false)):
			prev_carrier = -1
			cur_back_run = 0.0
			continue

		var bpos: Vector3 = snap.get("ball_pos", Vector3.ZERO)
		var best_pid := [-1, -1]
		var best_d := [999.0, 999.0]
		var best_pos := [Vector3.ZERO, Vector3.ZERO]
		for t in 2:
			for pid in team_players[t]:
				var p: Dictionary = runtime.get_player_pose(pid)
				var pos: Vector3 = p.get("pos", Vector3.ZERO)
				var d := Vector2(pos.x - bpos.x, pos.y - bpos.y).length()
				if d < best_d[t]:
					best_d[t] = d
					best_pid[t] = pid
					best_pos[t] = pos

		var last_touch := int(snap.get("last_touch_team", -1))
		var carrier_team := -1
		if last_touch == 0 and best_d[0] < 2.2 and best_d[0] < best_d[1]:
			carrier_team = 0
		elif last_touch == 1 and best_d[1] < 2.2 and best_d[1] < best_d[0]:
			carrier_team = 1

		if carrier_team != -1:
			var cid: int = best_pid[carrier_team]
			if prev_carrier_id_any != -1 and cid != prev_carrier_id_any and carrier_team == prev_carrier_team:
				passes += 1
			prev_carrier_id_any = cid
			prev_carrier_team = carrier_team

		if carrier_team != -1 and (focus_team == -1 or carrier_team == focus_team):
			var side := int(snap.get("team0_side" if carrier_team == 0 else "team1_side", -1))
			var att := -float(side)
			var cpos: Vector3 = best_pos[carrier_team]
			var cid: int = best_pid[carrier_team]
			if cpos.x * att > max_att_x:
				max_att_x = cpos.x * att
			if prev_carrier == cid:
				var prog := (cpos.x - prev_pos.x) * att
				if prog > 0.08:
					fwd_m += prog
					cur_back_run = 0.0
				elif prog < -0.08:
					back_m += -prog
					cur_back_run += -prog
					if cur_back_run > max_back_run:
						max_back_run = cur_back_run
			else:
				cur_back_run = 0.0
			prev_carrier = cid
			prev_pos = cpos
		else:
			prev_carrier = -1
			cur_back_run = 0.0

	var fsnap: Dictionary = runtime.get_snapshot()
	var back_share := (100.0 * back_m / maxf(fwd_m + back_m, 0.1))
	return {
		"fwd_m": fwd_m,
		"back_m": back_m,
		"back_share": back_share,
		"max_back_run": max_back_run,
		"max_att_x": max_att_x,
		"passes": passes,
		"shots0": int(fsnap.get("shots0", 0)),
		"shots1": int(fsnap.get("shots1", 0)),
	}


func _run() -> void:
	# 1. AI (Team 0) vs idle human (Team 1) at diff=0.8: must drive forward, no runaway retreats, and shoot.
	runtime.set_controller_setup([{"side": 1, "kind": "keyboard", "slot": -1}])
	runtime.set_match_difficulty(0.80)
	runtime.start_match()
	var s1 := _measure(0, 250) # 25s
	_check(s1["max_back_run"] < 8.0,
		"idle-human diff=0.8 has no runaway backward retreat (max_back_run=%.1fm)" % s1["max_back_run"])
	_check(s1["back_share"] < 30.0,
		"idle-human diff=0.8 dribbles predominantly forward (back_share=%.1f%%, fwd=%.1fm, back=%.1fm)" % [
			s1["back_share"], s1["fwd_m"], s1["back_m"]])
	_check(s1["max_att_x"] > 28.0,
		"idle-human diff=0.8 penetrates into attacking third (max_att_x=%.1fm)" % s1["max_att_x"])
	_check(s1["shots0"] >= 1,
		"idle-human diff=0.8 produces at least one shot (%d)" % s1["shots0"])

	# 2. AI vs AI (60s): progressive forward play with passes, shots, and minimal backward runs.
	runtime.set("human_control", false)
	runtime.set_controller_setup([])
	runtime.set("seed", 20260808)
	runtime.set_match_difficulty(0.80)
	runtime.restart_match()
	var s2 := _measure(-1, 600) # 60s
	_check(s2["max_back_run"] < 8.0,
		"AI vs AI has no runaway backward retreat (max_back_run=%.1fm)" % s2["max_back_run"])
	_check(s2["back_share"] < 30.0,
		"AI vs AI dribbles predominantly forward (back_share=%.1f%%, fwd=%.1fm, back=%.1fm)" % [
			s2["back_share"], s2["fwd_m"], s2["back_m"]])
	_check(s2["passes"] >= 10,
		"AI vs AI links attacking passes (%d)" % s2["passes"])
	_check(s2["shots0"] + s2["shots1"] >= 2,
		"AI vs AI creates multiple shots (%d:%d)" % [s2["shots0"], s2["shots1"]])

	# 3. Low-difficulty Amateur (0.40) contain does not freeze forever against a stationary human.
	runtime.set("human_control", true)
	runtime.set_controller_setup([{"side": 1, "kind": "keyboard", "slot": -1}])
	runtime.set("seed", 20260101)
	runtime.set_match_difficulty(0.40)
	runtime.restart_match()
	var s3 := _measure(0, 200) # 20s
	_check(s3["max_att_x"] > 10.0,
		"Amateur diff=0.40 reclaims ball from idle human and advances (max_att_x=%.1fm)" % s3["max_att_x"])

	# 4. Realistic pace preset (gameplay_pace = 1.0): still progressive forward play, no runaway retreats.
	runtime.set_gameplay_settings({"gameplay_pace": 1.0})
	runtime.set("human_control", false)
	runtime.set_controller_setup([])
	runtime.set("seed", 20260808)
	runtime.set_match_difficulty(0.80)
	runtime.restart_match()
	var s4 := _measure(-1, 600) # 60s
	_check(s4["max_back_run"] < 8.0,
		"Realistic pace AI vs AI has no runaway backward retreat (max_back_run=%.1fm)" % s4["max_back_run"])
	_check(s4["back_share"] < 30.0,
		"Realistic pace AI vs AI dribbles predominantly forward (back_share=%.1f%%, fwd=%.1fm, back=%.1fm)" % [
			s4["back_share"], s4["fwd_m"], s4["back_m"]])
	_check(s4["passes"] >= 8,
		"Realistic pace AI vs AI links composed attacking passes (%d)" % s4["passes"])
	# Reset pace back to arcade default before exit.
	runtime.set_gameplay_settings({"gameplay_pace": 0.0})
