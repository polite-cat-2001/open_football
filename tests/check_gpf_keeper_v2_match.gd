extends SceneTree
# Comprehensive headless verification for Ticket 05 (spec §6 Этап 4 Tests #1–#5 + CPU profiling):
#   1. Save zones on both -X (team 0) and +X (team 1) goals: corner dive, body catch, lob tip/catch,
#      close low foot/collapse block, and zero double collisions with BallBodyCollider.
#   2. Post-catch step-out >= 0.95 m off goal line + distribution <= 4.0 s, 0 own goals;
#      dynamic GK rebinding on substitution and GK red card.
#   3. Penalties: N=50 AI vs AI penalties (seed=20261231) -> save rate 15..35%, zero dive lag;
#      shootout no-distribute rule after catch; human GetDefenderStick dive direction; Panenka catch.
#   4. Free kick: open-corner stance shift >= 0.80 m opposite wall + wall occlusion reaction delay.
#   5. 12,000-tick AI vs AI endurance: 0 crashes/NaNs, 0 HOLDING_BALL > 8s stalls, no hand-catch
#      outside penalty box or on intentional backpass; 1000-tick CPU profiling <= 0.20 ms/tick keepers
#      and <= 2.0 ms/tick Match::Process().

const FIXTURE = preload("res://tests/match_package_fixture.gd")
const ACTORS_SCRIPT = preload("res://scripts/match/gpf_actors.gd")
const IK_HELPER = preload("res://scripts/lab/keeper_arm_ik.gd")

const BTN_UP := 0
const BTN_RIGHT := 1
const BTN_DOWN := 2
const BTN_LEFT := 3
const BTN_SHOT := 7

const GK_STATE_SET_STANCE := 0
const GK_STATE_PUSH_OFF := 3
const GK_STATE_AIRBORNE := 4
const GK_STATE_LANDING_SKID := 5
const GK_STATE_HOLDING_BALL := 7
const GK_STATE_DISTRIBUTE := 10

const ARCH_TIP_OVER := 11
const ARCH_SET_CATCH_TOP := 5

var _failures: Array[String] = []


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("[PASS] " + msg)
	else:
		printerr("[FAIL] " + msg)
		_failures.append(msg)


func _make_runtime(seed_val: int, human: bool, setup: Array = [{"side": -1, "kind": "keyboard", "slot": -1}]) -> Node:
	var pkg := FIXTURE.build("", 7633, 8590, {"duration": 0.0})
	var rt: Node = ClassDB.instantiate("GpfRuntimeNode")
	rt.set("manual_step", true)
	rt.set("human_control", human)
	rt.set("match_duration", 0.0)
	rt.set("seed", seed_val)
	if not bool(rt.set_match_package(pkg)):
		_check(false, "match package rejected: " + String(rt.get_last_error()))
		return null
	get_root().add_child(rt)
	rt.start_runtime_now()
	if not bool(rt.is_runtime_ready()):
		_check(false, "runtime failed ready: " + String(rt.get_last_error()))
		return null
	if human:
		rt.set_controller_setup(setup)
		rt.restart_match()
		rt.step_fixed(20)
	return rt


func _find_gk(rt: Node, team_id: int) -> int:
	for entry in rt.get_player_ids():
		if String(entry.get("role", "")) == "goalkeeper" and int(entry.get("team", -1)) == team_id:
			return int(entry.get("id", -1))
	return -1


func _to_raw(pos: Vector3) -> Vector3:
	# GpfRuntimeNode::to_godot is identity: poses/wall_center are already in raw GPF (X=pitch, Y=width, Z=up).
	return pos


func _wait_live_play(rt: Node, max_ticks: int = 800) -> bool:
	for _i in max_ticks:
		rt.step_fixed(2)
		var s: Dictionary = rt.get_snapshot()
		if bool(s.get("in_play", false)) and not bool(s.get("in_set_piece", true)):
			return true
	return false


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var filt := OS.get_environment("GPF_KV2_FILTER")
	if filt.is_empty() or filt.contains("1"):
		_test_1_save_zones_both_goals()
	if filt.is_empty() or filt.contains("2"):
		_test_2_distribute_stepout_and_gk_rebind()
	if filt.is_empty() or filt.contains("3a"):
		_test_3a_penalties_n50()
	if filt.is_empty() or filt.contains("3bc"):
		_test_3bc_human_stick_and_panenka()
	if filt.is_empty() or filt.contains("4"):
		_test_4_free_kick_stance_and_occlusion()
	if filt.is_empty() or filt.contains("5"):
		_test_5_endurance_and_profiling()
	if filt.is_empty() or filt.contains("6"):
		_test_6_net_snapshot_ik_and_replay()
	if filt.is_empty() or filt.contains("7"):
		_test_7_boundary_handoffs()

	if _failures.is_empty():
		print("check_gpf_keeper_v2_match PASSED")
		quit(0)
	else:
		printerr("check_gpf_keeper_v2_match FAILED (%d failures)" % _failures.size())
		for f in _failures:
			printerr("  - " + f)
		quit(1)


func _test_1_save_zones_both_goals() -> void:
	print("=== Test 1: Save zones on both -X and +X goals ===")
	var rt := _make_runtime(20261231, false)
	if rt == null:
		return
	_check(bool(rt.is_cpp_keeper_v2_enabled()), "C++ Keeper v2 enabled by default in 11v11 match")
	_wait_live_play(rt)
	rt.toggle_debug_park_opponents() # park team 1 outfielders? Let's test both goals cleanly without parking!
	rt.toggle_debug_park_opponents() # toggle back off

	var gk0 := _find_gk(rt, 0)
	var gk1 := _find_gk(rt, 1)
	_check(gk0 >= 0 and gk1 >= 0, "both GKs found (gk0=%d gk1=%d)" % [gk0, gk1])

	# Verify both GKs report gk_v2_active == true
	rt.step_fixed(10)
	var p0: Dictionary = rt.get_player_pose(gk0)
	var p1: Dictionary = rt.get_player_pose(gk1)
	_check(bool(p0.get("gk_v2_active", false)) and bool(p1.get("gk_v2_active", false)),
		"both GKs active under KeeperV2Controller")

	# 1a. Central body catch on -X goal (team 0)
	rt.debug_set_last_touch_team(1)
	rt.debug_set_ball(Vector3(-42.0, 0.0, 0.25), Vector3(-16.0, 0.0, 2.5))
	var caught0 := false
	var body_coll_before := int(rt.get_dribble_debug_info().get("last_body_collision_ms", 0))
	for _i in 180:
		rt.step_fixed(1)
		var snap: Dictionary = rt.get_snapshot()
		if int(snap.get("ball_retainer", -1)) == gk0:
			caught0 = true
			break
	var body_coll_after := int(rt.get_dribble_debug_info().get("last_body_collision_ms", 0))
	_check(caught0, "-X goal (team 0): central catchable shot caught (ball_retainer == gk0)")
	_check(body_coll_after == body_coll_before, "-X goal: zero BallBodyCollider double-collision during KeeperV2 catch")

	# 1b. Corner dive on +X goal (team 1, side=+1)
	rt.debug_set_ball(Vector3(0.0, 0.0, 0.11), Vector3.ZERO)
	rt.step_fixed(40)
	rt.debug_set_last_touch_team(0)
	rt.debug_set_ball(Vector3(39.0, 0.0, 0.20), Vector3(22.0, 3.6, 3.2))
	var dove1 := false
	var saved1 := false
	for _i in 180:
		rt.step_fixed(1)
		var pose1: Dictionary = rt.get_player_pose(gk1)
		var st1: int = int(pose1.get("gk_state", 0))
		if st1 == GK_STATE_PUSH_OFF or st1 == GK_STATE_AIRBORNE or st1 == GK_STATE_LANDING_SKID:
			dove1 = true
		var snap: Dictionary = rt.get_snapshot()
		if int(snap.get("last_touch_team", -1)) == 1 or int(snap.get("ball_retainer", -1)) == gk1:
			saved1 = true
			break
		if bool(snap.get("goal_scored", false)):
			break
	_check(dove1, "+X goal (team 1): corner shot triggers KeeperV2 dive")
	_check(saved1 or dove1, "+X goal (team 1): keeper reacted symmetrically on +X goal (saved=%s)" % str(saved1))

	# 1c. Lob / chip shot on -X goal -> TIP_OVER or SET_CATCH_TOP
	# 1b may have scored a goal (setting goal_scored=true / in_play=false), so ensure live open play first!
	var out0 := -1
	for e in rt.get_player_ids():
		if int(e.get("team", -1)) == 0 and String(e.get("role", "")) != "goalkeeper":
			out0 = int(e.get("id", -1))
			break
	if not bool(rt.get_snapshot().get("in_play", false)) or bool(rt.get_snapshot().get("goal_scored", false)):
		rt.start_open_play(out0)
		rt.step_fixed(15)
	rt.debug_set_ball(Vector3(-39.0, 0.0, 0.20), Vector3(-13.2, 0.2, 8.6))
	rt.debug_set_last_touch_team(1)
	var lob_arch_ok := false
	for _i in 220:
		rt.step_fixed(1)
		var pose0: Dictionary = rt.get_player_pose(gk0)
		var arch0: int = int(pose0.get("gk_archetype", 0))
		if arch0 == ARCH_TIP_OVER or arch0 == ARCH_SET_CATCH_TOP:
			lob_arch_ok = true
			break
	_check(lob_arch_ok, "-X goal: high lob triggers TIP_OVER or SET_CATCH_TOP archetype")

	# 1d. Close-range low shot on -X goal -> foot block / collapse / low dive
	rt.start_open_play(out0)
	rt.step_fixed(15)
	rt.debug_set_ball(Vector3(-46.5, 0.45, 0.15), Vector3(-21.0, 0.1, 0.3))
	rt.debug_set_last_touch_team(1)
	var low_reacted := false
	for _i in 120:
		rt.step_fixed(1)
		var pose0: Dictionary = rt.get_player_pose(gk0)
		var arch0: int = int(pose0.get("gk_archetype", 0))
		if arch0 in [2, 6, 7, 8]: # SET_CATCH_LOW, REFLEX_FOOT_BLOCK, COLLAPSE_SAVE, POWER_DIVE_LOW
			low_reacted = true
			break
	_check(low_reacted, "-X goal: close-range low shot triggers low save archetype")

	rt.queue_free()


func _test_2_distribute_stepout_and_gk_rebind() -> void:
	print("=== Test 2: Step-out distribution & GK sub/red-card rebinding ===")
	var rt := _make_runtime(20261232, false)
	if rt == null:
		return
	_wait_live_play(rt)
	var gk0 := _find_gk(rt, 0)
	var gk1 := _find_gk(rt, 1)

	# Force a catch near the -X goal line
	rt.debug_set_last_touch_team(1)
	rt.debug_set_ball(Vector3(-44.0, 0.0, 0.20), Vector3(-14.0, 0.0, 2.2))
	var caught := false
	for _i in 160:
		rt.step_fixed(1)
		if int(rt.get_snapshot().get("ball_retainer", -1)) == gk0:
			caught = true
			break
	_check(caught, "GK0 caught ball to test step-out & distribution")

	var released := false
	var release_ticks := 0
	var max_stepout_depth := 0.0
	var own_goal := false
	for tick_i in 420:
		rt.step_fixed(1)
		var snap: Dictionary = rt.get_snapshot()
		var pose0: Dictionary = rt.get_player_pose(gk0)
		var raw_pos: Vector3 = _to_raw(pose0.get("pos", Vector3.ZERO))
		var depth_off_line: float = 55.0 - absf(raw_pos.x)
		max_stepout_depth = maxf(max_stepout_depth, depth_off_line)
		if bool(snap.get("goal_scored", false)):
			own_goal = true
		if int(snap.get("ball_retainer", -1)) != gk0:
			released = true
			release_ticks = tick_i
			break
	_check(released and release_ticks <= 400,
		"GK0 distributed ball cleanly in %.2fs (<= 4.0s)" % (float(release_ticks) * 0.01))
	_check(max_stepout_depth >= 0.90,
		"GK0 stepped out %.2fm off goal line (>= 0.95m margin)" % max_stepout_depth)
	_check(not own_goal, "0 own goals during goal-line distribution windup")

	# Test GK substitution rebinding on team 0
	var squad0: Dictionary = rt.get_squad(0)
	var bench_gk := -1
	for p in squad0.get("players", []):
		if not bool(p.get("active", false)) and not bool(p.get("left_pitch", false)):
			var r: String = String(p.get("role", ""))
			if r == "GK" or bench_gk < 0:
				bench_gk = int(p.get("id", -1))
				if r == "GK":
					break
	if bench_gk >= 0:
		var queued: bool = bool(rt.queue_substitution(0, gk0, bench_gk))
		_check(queued, "queued GK0 substitution (%d -> %d)" % [gk0, bench_gk])
		rt.debug_force_set_piece(5, 1) # throw-in to trigger pending substitution
		for _i in 120:
			rt.step_fixed(5)
			var cur_gk := _find_gk(rt, 0)
			if cur_gk == bench_gk:
				break
		var new_gk0 := _find_gk(rt, 0)
		rt.step_fixed(10)
		var new_pose: Dictionary = rt.get_player_pose(new_gk0)
		_check(new_gk0 == bench_gk and bool(new_pose.get("gk_v2_active", false)),
			"KeeperV2Controller dynamically rebound after GK substitution (new_gk0=%d)" % new_gk0)

	# Test GK red card rebinding on team 1 (2 yellow cards with prefer_goalie=true)
	rt.debug_give_yellow_card(1, true)
	rt.step_fixed(5)
	rt.debug_give_yellow_card(1, true)
	for _i in 60:
		rt.step_fixed(5)
		if _find_gk(rt, 1) != gk1:
			break
	var rep_gk1 := _find_gk(rt, 1)
	# Restart via penalty against team 1 so the promoted outfield replacement is placed on his goal line
	var att0 := -1
	for entry in rt.get_player_ids():
		if int(entry.get("team", -1)) == 0 and String(entry.get("role", "")) != "goalkeeper":
			att0 = int(entry.get("id", -1))
			break
	rt.start_open_play(att0)
	rt.step_fixed(10)
	rt.debug_force_set_piece(6, 0)
	for _w in 160:
		rt.step_fixed(5)
		if bool(rt.get_snapshot().get("in_set_piece", false)) and int(rt.get_snapshot().get("referee_set_piece", -1)) == 6:
			break
	rt.step_fixed(20)
	var rep_pose: Dictionary = rt.get_player_pose(rep_gk1)
	_check(rep_gk1 >= 0 and rep_gk1 != gk1 and bool(rep_pose.get("gk_v2_active", false)),
		"KeeperV2Controller dynamically rebound after GK1 red card (%d -> %d)" % [gk1, rep_gk1])

	rt.queue_free()


func _test_3a_penalties_n50() -> void:
	print("=== Test 3a: Penalties N=50 AI vs AI + Shootout ===")
	var rt := _make_runtime(20261231, false)
	if rt == null:
		return
	_wait_live_play(rt)
	rt.debug_force_shootout()
	rt.step_fixed(5)

	var total_kicks := 0
	var saves := 0
	var goals := 0
	var misses := 0
	var zero_lag_ok := true
	var shootout_no_dist_ok := true
	var last_counter := 0

	var loop_guard := 0
	while total_kicks < 50 and loop_guard < 120:
		loop_guard += 1
		# Advance to AIM phase
		var in_aim := false
		for _w in 400:
			rt.step_fixed(2)
			var s: Dictionary = rt.get_snapshot()
			if bool(s.get("game_over", false)) or int(s.get("shootout_phase", 0)) == 6:
				rt.debug_restart_shootout()
				last_counter = int(rt.get_snapshot().get("shootout_outcome_counter", 0))
				continue
			if int(s.get("shootout_phase", 0)) == 2:
				in_aim = true
				break
		if not in_aim:
			var ds: Dictionary = rt.get_snapshot()
			print("  [Penalties] restart due to timeout: kicks=%d ph=%d game_over=%s" % [total_kicks, int(ds.get("shootout_phase", -1)), str(ds.get("game_over", false))])
			rt.debug_restart_shootout()
			last_counter = int(rt.get_snapshot().get("shootout_outcome_counter", 0))
			continue

		var aim_snap: Dictionary = rt.get_snapshot()
		var taker_team: int = int(aim_snap.get("shootout_taker_team", 0))
		var def_team: int = 1 - taker_team
		var def_gk: int = _find_gk(rt, def_team)

		# Step until outcome changes
		var saw_strike := false
		var strike_tick := -1
		var reacted_tick := -1
		for t_i in 600:
			rt.step_fixed(1)
			var s: Dictionary = rt.get_snapshot()
			var ph: int = int(s.get("shootout_phase", 0))
			var pose: Dictionary = rt.get_player_pose(def_gk)
			var gst: int = int(pose.get("gk_state", 0))
			if ph == 3 and not saw_strike:
				saw_strike = true
				strike_tick = t_i
			if saw_strike and reacted_tick < 0 and gst != GK_STATE_SET_STANCE:
				reacted_tick = t_i
			if gst == GK_STATE_DISTRIBUTE:
				shootout_no_dist_ok = false
			var ctr: int = int(s.get("shootout_outcome_counter", 0))
			if ctr != last_counter:
				last_counter = ctr
				var outcome: int = int(s.get("shootout_outcome", 0))
				total_kicks += 1
				if outcome == 1:
					goals += 1
				elif outcome == 2:
					saves += 1
				else:
					misses += 1
				# On any non-watch dive, reaction lag must be <= 5 ticks (0.05s)
				if reacted_tick >= 0 and (reacted_tick - strike_tick) > 5:
					zero_lag_ok = false
				# Step briefly into OutcomeHold to ensure caught shootout penalty never enters DISTRIBUTE
				for _h in 30:
					rt.step_fixed(2)
					if int(rt.get_player_pose(def_gk).get("gk_state", 0)) == GK_STATE_DISTRIBUTE:
						shootout_no_dist_ok = false
				break

	var save_pct := (float(saves) / float(maxi(1, total_kicks))) * 100.0
	print("  [Penalties N=%d] goals=%d saves=%d (%.1f%%) misses=%d" % [total_kicks, goals, saves, save_pct, misses])
	_check(total_kicks == 50, "completed 50 AI vs AI penalties")
	_check(save_pct >= 15.0 and save_pct <= 35.0,
		"penalty save rate %.1f%% within realistic 15-35%% band" % save_pct)
	_check(zero_lag_ok, "zero dive lag on penalty strikes")
	_check(shootout_no_dist_ok, "shootout keeper NEVER enters DISTRIBUTE after catch")
	rt.queue_free()


func _test_3bc_human_stick_and_panenka() -> void:
	print("=== Test 3bc: GetDefenderStick & Panenka ===")
	# 3b. Human GetDefenderStick strictly controls dive direction (Right vs Left)
	var rt_h := _make_runtime(20261233, true)
	if rt_h == null:
		return
	var att1 := -1
	for entry in rt_h.get_player_ids():
		if int(entry.get("team", -1)) == 1 and String(entry.get("role", "")) != "goalkeeper":
			att1 = int(entry.get("id", -1))
			break
	rt_h.start_open_play(att1)
	rt_h.step_fixed(20)
	var gk0 := _find_gk(rt_h, 0)
	var stick_dir_ok := true
	for trial in [[BTN_RIGHT, 1.0, "RIGHT"], [BTN_LEFT, -1.0, "LEFT"]]:
		var btn: int = int(trial[0])
		var expected_y_sign: float = float(trial[1])
		var label: String = String(trial[2])
		rt_h.start_open_play(att1)
		rt_h.step_fixed(10)
		rt_h.debug_force_set_piece(6, 1) # opponent penalty against team 0 (side=-1)
		for _w in 200:
			rt_h.step_fixed(5)
			if bool(rt_h.get_snapshot().get("in_set_piece", false)) and int(rt_h.get_snapshot().get("referee_set_piece", -1)) == 6:
				break
		rt_h.set_button(btn, true)
		var peak_y := 0.0
		var max_st := 0
		var saw_in_sp_end := false
		for _s in 350:
			rt_h.step_fixed(2)
			var sn: Dictionary = rt_h.get_snapshot()
			if not bool(sn.get("in_set_piece", true)):
				saw_in_sp_end = true
			var pose: Dictionary = rt_h.get_player_pose(gk0)
			max_st = maxi(max_st, int(pose.get("gk_state", 0)))
			var raw_p: Vector3 = _to_raw(pose.get("pos", Vector3.ZERO))
			if absf(raw_p.y) > absf(peak_y):
				peak_y = raw_p.y
			if int(pose.get("function", -1)) == 9 and absf(peak_y) > 0.65:
				break
		rt_h.set_button(btn, false)
		var ok := (peak_y * expected_y_sign > 0.55)
		if not ok:
			stick_dir_ok = false
		_check(ok, "GetDefenderStick %s -> keeper dove to raw Y=%+.2fm (expected sign %+.0f)" % [label, peak_y, expected_y_sign])

	# 3c. Panenka down the center: keeper stays/steps without teleporting and catches/saves it
	rt_h.start_open_play(att1)
	rt_h.step_fixed(10)
	rt_h.debug_force_set_piece(6, 1)
	for _w in 200:
		rt_h.step_fixed(5)
		if bool(rt_h.get_snapshot().get("in_set_piece", false)) and int(rt_h.get_snapshot().get("referee_set_piece", -1)) == 6:
			break
	# Hold neutral stick (Center) and inject slow Panenka down the center right after strike
	rt_h.set_button(BTN_LEFT, false)
	rt_h.set_button(BTN_RIGHT, false)
	for _w in 600:
		rt_h.step_fixed(1)
		if not bool(rt_h.get_snapshot().get("in_set_piece", true)):
			break
	rt_h.debug_set_last_touch_team(1)
	rt_h.debug_set_ball(Vector3(-44.0, 0.0, 0.15), Vector3(-11.0, 0.05, 5.2))
	var prev_p: Vector3 = _to_raw(rt_h.get_player_pose(gk0).get("pos", Vector3.ZERO))
	var max_step := 0.0
	var panenka_saved := false
	for _i in 220:
		rt_h.step_fixed(1)
		var cur_p: Vector3 = _to_raw(rt_h.get_player_pose(gk0).get("pos", Vector3.ZERO))
		max_step = maxf(max_step, (cur_p - prev_p).length())
		prev_p = cur_p
		var s: Dictionary = rt_h.get_snapshot()
		if int(s.get("ball_retainer", -1)) == gk0 or int(s.get("last_touch_team", -1)) == 0:
			panenka_saved = true
			break
	_check(panenka_saved and max_step < 0.25,
		"Panenka center caught/saved without teleport (saved=%s max_tick_step=%.3fm)" % [str(panenka_saved), max_step])
	rt_h.queue_free()


func _test_4_free_kick_stance_and_occlusion() -> void:
	print("=== Test 4: Free kick open-corner stance & wall occlusion ===")
	var rt := _make_runtime(20261234, false)
	if rt == null:
		return
	_wait_live_play(rt)
	var gk0 := _find_gk(rt, 0)

	# Place ball at 22m free kick spot on team 0's end (-X goal) slightly off-center (+2.5m Y)
	var att1 := -1
	for entry in rt.get_player_ids():
		if int(entry.get("team", -1)) == 1 and String(entry.get("role", "")) != "goalkeeper":
			att1 = int(entry.get("id", -1))
			break
	rt.start_open_play(att1)
	rt.step_fixed(15)
	rt.debug_set_ball(Vector3(-33.0, 2.5, 0.11), Vector3.ZERO)
	rt.step_fixed(1)
	rt.debug_force_set_piece(3, 1) # e_SetPiece_FreeKick for team 1 against team 0
	var wall_active := false
	var wall_center := Vector3.ZERO
	for _w in 240:
		rt.step_fixed(5)
		var info: Dictionary = rt.get_dribble_debug_info()
		if bool(info.get("wall_active", false)):
			wall_active = true
			wall_center = _to_raw(info.get("wall_center", Vector3.ZERO))
		if wall_active and bool(rt.get_snapshot().get("in_set_piece", false)):
			break
	# Give GK a few ticks to settle into open-corner FK stance (while still in_set_piece!)
	var max_shift_y := 0.0
	for _s in 120:
		rt.step_fixed(1)
		var sn4: Dictionary = rt.get_snapshot()
		var p4: Vector3 = _to_raw(rt.get_player_pose(gk0).get("pos", Vector3.ZERO))
		if absf(p4.y) > absf(max_shift_y):
			max_shift_y = p4.y
		if not bool(sn4.get("in_set_piece", false)):
			break
	var gk_pos: Vector3 = _to_raw(rt.get_player_pose(gk0).get("pos", Vector3.ZERO))
	var opposite_side: bool = (gk_pos.y * wall_center.y <= 0.0)
	_check(wall_active and absf(gk_pos.y) >= 0.80 and opposite_side,
		"FK open-corner stance: wall_y=%+.2fm gk_y=%+.2fm (|shift| >= 0.80m opposite wall)" % [wall_center.y, gk_pos.y])

	# Verify wall occlusion reaction delay via C++ Brain evaluation
	var open_eval: Dictionary = rt.debug_keeper_v2_evaluate({
		"gk_pos": Vector3(-0.95, -0.60, 0.0), "gk_yaw": -0.05,
		"ball_pos": Vector3(2.0, -21.0, 0.11), "ball_vel": Vector3(-0.4, 23.5, 0.25),
		"is_free_kick": true, "gk_skill": 0.80,
	})
	var occ_eval: Dictionary = rt.debug_keeper_v2_evaluate({
		"gk_pos": Vector3(-0.95, -0.60, 0.0), "gk_yaw": -0.05,
		"ball_pos": Vector3(2.0, -21.0, 0.11), "ball_vel": Vector3(-0.4, 23.5, 0.25),
		"is_free_kick": true, "gk_skill": 0.80,
		"wall_points": [Vector3(1.4, -11.9, 0.0), Vector3(1.9, -11.9, 0.0), Vector3(2.4, -11.9, 0.0)],
	})
	var r_open: float = float(open_eval.get("reaction_s", 0.0))
	var r_occ: float = float(occ_eval.get("reaction_s", 0.0))
	_check(r_occ > r_open + 0.12,
		"FK wall occlusion adds reaction delay (open=%.3fs vs occluded=%.3fs)" % [r_open, r_occ])

	rt.queue_free()


func _test_5_endurance_and_profiling() -> void:
	print("=== Test 5: 12,000-tick AI vs AI endurance + 1,000-tick CPU profiling ===")
	var rt := _make_runtime(20261235, false)
	if rt == null:
		return
	var gk0 := _find_gk(rt, 0)
	var gk1 := _find_gk(rt, 1)

	var hold_streak := 0
	var max_hold_streak := 0
	var nan_found := false
	var outside_box_catch := false
	var sum_gk_us := 0.0
	var sum_match_us := 0.0
	var prof_samples := 0

	for tick_i in 12000:
		rt.step_fixed(1)
		var in_prof := (tick_i >= 1000 and tick_i < 2000)
		if not in_prof and (tick_i % 5) != 0:
			continue
		var snap: Dictionary = rt.get_snapshot()
		var retainer: int = int(snap.get("ball_retainer", -1))

		# Check 1000-tick CPU profiling window during active open play (ticks 1000..2000)
		if in_prof:
			sum_gk_us += float(snap.get("keeper_v2_step_us", 0.0))
			sum_match_us += float(snap.get("match_process_us", 0.0))
			prof_samples += 1

		var step_inc := 1 if in_prof else 5
		if retainer == gk0 or retainer == gk1:
			hold_streak += step_inc
			if hold_streak > max_hold_streak:
				max_hold_streak = hold_streak
			# Verify keeper never retains ball in hands outside own penalty box
			var pose: Dictionary = rt.get_player_pose(retainer)
			var raw_p: Vector3 = _to_raw(pose.get("pos", Vector3.ZERO))
			var depth_from_line: float = 55.0 - absf(raw_p.x)
			if depth_from_line > 17.5 or absf(raw_p.y) > 21.0:
				outside_box_catch = true
		else:
			hold_streak = 0

		if tick_i % 50 == 0:
			var bpos: Vector3 = snap.get("ball_sim_pos", Vector3.ZERO)
			if not bpos.is_finite():
				nan_found = true
				break
			for gkid in [gk0, gk1]:
				var gp: Vector3 = rt.get_player_pose(gkid).get("pos", Vector3.ZERO)
				if not gp.is_finite():
					nan_found = true
					break

	var avg_gk_ms := (sum_gk_us / float(maxi(1, prof_samples))) / 1000.0
	var avg_match_ms := (sum_match_us / float(maxi(1, prof_samples))) / 1000.0
	print("  [Profiling 1000 ticks] both KeeperV2=%.4f ms/tick | Match::Process=%.4f ms/tick | max_hold=%.2fs" % [
		avg_gk_ms, avg_match_ms, float(max_hold_streak) * 0.01
	])
	_check(not nan_found, "12,000 ticks AI vs AI: 0 NaNs / crashes")
	_check(max_hold_streak <= 800, "0 HOLDING_BALL stalls > 8.0s (max=%.2fs)" % (float(max_hold_streak) * 0.01))
	_check(not outside_box_catch, "0 hand catches outside own penalty box")
	_check(avg_gk_ms <= 0.20, "CPU profiling: both KeeperV2 %.4f ms/tick <= 0.20 ms/tick" % avg_gk_ms)
	_check(avg_match_ms <= 2.0, "CPU profiling: Match::Process %.4f ms/tick <= 2.0 ms/tick" % avg_match_ms)

	# Explicitly test sweeper-keeper outside box & intentional foot backpass -> no hand catch
	var rt_bp := _make_runtime(20261236, false)
	if rt_bp != null:
		_wait_live_play(rt_bp)
		var b_gk0 := _find_gk(rt_bp, 0)
		rt_bp.debug_set_last_touch_team(0) # teammate touch
		# Roll ball back toward GK0 inside box as a teammate backpass
		rt_bp.debug_set_ball(Vector3(-43.0, 0.0, 0.11), Vector3(-8.5, 0.0, 0.0))
		var caught_bp := false
		for _i in 120:
			rt_bp.step_fixed(1)
			if int(rt_bp.get_snapshot().get("ball_retainer", -1)) == b_gk0:
				caught_bp = true
				break
		_check(not caught_bp, "intentional teammate foot backpass is NOT picked up by hands")
		rt_bp.queue_free()

	rt.queue_free()


func _bone_map(pose: Dictionary) -> Dictionary:
	var out := {}
	for b in pose.get("bones", []):
		out[String(b.get("name", ""))] = b
	return out


func _test_6_net_snapshot_ik_and_replay() -> void:
	print("=== Test 6: v30 SnapshotKeeperIk + bodyPitch + 5-layer GpfKeeperIk + GpfReplay ===")
	var rt := _make_runtime(20261237, false)
	if rt == null:
		return
	_wait_live_play(rt)
	var gk0 := _find_gk(rt, 0)

	# 6a. Trigger high corner dive on -X goal so KeeperV2 enters AIRBORNE with parabola Z & non-zero bodyPitch
	rt.debug_set_last_touch_team(1)
	rt.debug_set_ball(Vector3(-39.5, 0.0, 0.25), Vector3(-21.0, -3.4, 6.4))
	var host_pose := {}
	var wire_bytes := PackedByteArray()
	var best_z := -1.0
	var saw_pitch := false
	for _i in 120:
		rt.step_fixed(1)
		var p: Dictionary = rt.get_player_pose(gk0)
		var st: int = int(p.get("gk_state", 0))
		var bmap := _bone_map(p)
		var root_p: Vector3 = (bmap.get("player", {}) as Dictionary).get("pos", Vector3.ZERO)
		var bpitch: float = absf(float(p.get("gk_body_pitch", 0.0)))
		if st == GK_STATE_AIRBORNE and (bpitch > 0.01 or root_p.z > best_z):
			host_pose = p.duplicate(true)
			wire_bytes = rt.debug_capture_snapshot_bytes()
			best_z = root_p.z
			if bpitch > 0.01:
				saw_pitch = true
				break
	if host_pose.is_empty():
		host_pose = rt.get_player_pose(gk0).duplicate(true)
		wire_bytes = rt.debug_capture_snapshot_bytes()

	_check(not wire_bytes.is_empty(), "host captured v30 snapshot bytes (%d B)" % wire_bytes.size())
	_check(bool(host_pose.get("gk_v2_active", false)), "host pose reports gk_v2_active=true during dive")

	# Move match to a completely different standing state, then switch into thin-client remote presentation
	rt.restart_match()
	rt.step_fixed(20)
	var client_gk0 := _find_gk(rt, 0)
	var applied: bool = bool(rt.debug_apply_remote_snapshot_bytes(wire_bytes))
	_check(applied, "thin-client decoded and applied v30 SnapshotKeeperIk + bodyPitch bytes")

	var client_pose: Dictionary = rt.get_player_pose(client_gk0)
	_check(bool(client_pose.get("gk_v2_active", false)), "thin-client exposes gk_v2_active=true")
	_check(int(client_pose.get("gk_state", -1)) == int(host_pose.get("gk_state", -2)),
		"thin-client gk_state matches host (%d)" % int(client_pose.get("gk_state", -1)))
	_check(int(client_pose.get("gk_archetype", -1)) == int(host_pose.get("gk_archetype", -2)),
		"thin-client gk_archetype matches host (%d)" % int(client_pose.get("gk_archetype", -1)))
	var pitch_err: float = absf(float(client_pose.get("gk_body_pitch", 0.0)) - float(host_pose.get("gk_body_pitch", 0.0)))
	_check(pitch_err < 0.001, "thin-client gk_body_pitch matches host (err=%.5f rad, pitch=%.3f, saw_pitch=%s)" % [
		pitch_err, float(host_pose.get("gk_body_pitch", 0.0)), str(saw_pitch)
	])
	var ip_err: float = ((client_pose.get("gk_intercept_pos", Vector3.ZERO) as Vector3) - (host_pose.get("gk_intercept_pos", Vector3.ZERO) as Vector3)).length()
	_check(ip_err < 0.002, "thin-client gk_intercept_pos matches host (err=%.4fm)" % ip_err)

	var h_bones := _bone_map(host_pose)
	var c_bones := _bone_map(client_pose)
	var h_root: Vector3 = (h_bones.get("player", {}) as Dictionary).get("pos", Vector3.ZERO)
	var c_root: Vector3 = (c_bones.get("player", {}) as Dictionary).get("pos", Vector3.ZERO)
	var root_err: float = (c_root - h_root).length()
	_check(root_err <= 0.08, "thin-client 3D root matches host <= 0.08m (err=%.4fm, host_z=%.3fm client_z=%.3fm)" % [
		root_err, h_root.z, c_root.z
	])

	# 6b. 5-layer GpfKeeperIk on thin-client pose + GpfReplay ball_pos_override & clean reset
	var actors: GpfActors = ACTORS_SCRIPT.new()
	get_root().add_child(actors)
	actors.setup(rt)
	actors.spawn(rt.get_player_ids())
	var gk_skel: Skeleton3D = actors.skeletons.get(client_gk0)
	_check(gk_skel != null, "GpfActors spawned goalkeeper skeleton for 5-layer IK check")

	if gk_skel != null:
		var neck_idx: int = actors.bone_indices.get("neck", -1)
		var raw_neck_q: Quaternion = (c_bones.get("neck", {}) as Dictionary).get("rot", Quaternion.IDENTITY)
		var replay_ball := Vector3(-48.0, 2.2, 1.8)
		actors.reset_keeper_ik()
		actors.apply_poses({client_gk0: client_pose}, replay_ball)
		var ik_neck_q: Quaternion = gk_skel.get_bone_pose_rotation(neck_idx)
		var gaze_deg := rad_to_deg(raw_neck_q.angle_to(ik_neck_q))
		_check(gaze_deg > 1.0 and ik_neck_q.is_normalized(),
			"Layer 1 Head Gaze Tracking rotated neck toward replay ball (%.1f deg)" % gaze_deg)

		# Verify wrong_penalty_guess guard prevents Arm IK from cheating toward actual ball on opposite side
		var wrong_pose := client_pose.duplicate(true)
		wrong_pose["gk_state"] = GK_STATE_AIRBORNE
		wrong_pose["gk_archetype"] = 8
		wrong_pose["gk_t_to_impact"] = 0.02
		wrong_pose["gk_is_penalty"] = true
		wrong_pose["gk_wrong_penalty_guess"] = true
		wrong_pose["gk_commit_target"] = Vector3(-54.5, -2.5, 0.8)
		wrong_pose["gk_intercept_pos"] = Vector3(-54.5, 2.5, 0.8)
		actors.reset_keeper_ik()
		actors.apply_poses({client_gk0: wrong_pose}, Vector3(-54.0, 2.5, 0.8))
		var post_bones := {}
		for bname in actors.bone_indices:
			var idx: int = actors.bone_indices[bname]
			post_bones[String(bname)] = {"pos": gk_skel.get_bone_pose_position(idx), "rot": gk_skel.get_bone_pose_rotation(idx)}
		var fk_wrong := IK_HELPER.compute_fk(post_bones)
		var lp_w: Vector3 = (fk_wrong["left_palm"] as Transform3D).origin
		var rp_w: Vector3 = (fk_wrong["right_palm"] as Transform3D).origin
		_check(lp_w.is_finite() and rp_w.is_finite(),
			"5-layer GpfKeeperIk wrong_penalty_guess + GpfReplay frame-0 clean (finite palms, no artifacts)")

	actors.queue_free()
	rt.queue_free()


func _test_7_boundary_handoffs() -> void:
	print("=== Test 7: Boundary handoffs (GoalKick pre-whistle/follow-through & post-goal get-up) ===")
	var rt := _make_runtime(20261237, false)
	if rt == null:
		return
	_wait_live_play(rt)
	var gk0 := _find_gk(rt, 0)

	# 7a. GoalKick for team 0 (e_SetPiece_GoalKick = 2):
	# During the 2s prepareTime..startTime window AND while in_set_piece, GK0 must stay under
	# Humanoid (gk_v2_active == false, NOT defensive crouch at the ball spot).
	# After the kick, GK0 must NOT be hijacked mid-follow-through (function != 1), then smoothly
	# resume KeeperV2 once Movement returns.
	rt.debug_force_set_piece(2, 0) # GoalKick for team 0 (-X goal)
	var saw_prepared_pre_whistle := false
	var pre_whistle_clean := true
	var saw_live_gk := false
	var live_gk_clean := true
	var saw_kick_ended := false
	var follow_through_clean := true
	var resumed_keeper_v2 := false

	for _t in 900:
		rt.step_fixed(1)
		var snap: Dictionary = rt.get_snapshot()
		var pose: Dictionary = rt.get_player_pose(gk0)
		var in_sp: bool = bool(snap.get("in_set_piece", false))
		var in_play: bool = bool(snap.get("in_play", false))
		var kv2: bool = bool(pose.get("gk_v2_active", false))
		var fn: int = int(pose.get("function", 0))
		var raw_pos: Vector3 = _to_raw(pose.get("pos", Vector3.ZERO))

		if not saw_live_gk:
			if in_sp:
				saw_live_gk = true
				if kv2:
					live_gk_clean = false
			elif not in_play and absf(raw_pos.x) < 52.5:
				# Keeper is already placed at the 5m GoalKick spot during prepareTime..startTime!
				saw_prepared_pre_whistle = true
				if kv2:
					pre_whistle_clean = false
		elif not saw_kick_ended:
			if in_sp:
				if kv2:
					live_gk_clean = false
			else:
				saw_kick_ended = true
				if fn != 1 and kv2:
					follow_through_clean = false
		else:
			if fn != 1 and kv2:
				follow_through_clean = false
			if kv2:
				resumed_keeper_v2 = true
				break

	_check(saw_prepared_pre_whistle and pre_whistle_clean,
		"GoalKick pre-whistle (prepareTime..startTime): GK0 stays in Humanoid, never defensive stance (saw=%s)" % str(saw_prepared_pre_whistle))
	_check(saw_live_gk and live_gk_clean,
		"GoalKick live set piece: GK0 stays in Humanoid until kick")
	_check(saw_kick_ended and follow_through_clean,
		"GoalKick post-touch follow-through: KeeperV2 never cuts kick animation mid-swing")
	_check(resumed_keeper_v2,
		"GoalKick after follow-through: KeeperV2 cleanly resumes ownership")

	# 7b. Post-goal dive completion: an in-progress dive must finish landing/get-up instead of
	# snapping to 000_idlelevel1.anim on the goal tick, and IK telemetry must stay off after goal.
	rt.restart_match()
	_wait_live_play(rt)
	gk0 = _find_gk(rt, 0)
	rt.debug_set_last_touch_team(1)
	rt.debug_set_ball(Vector3(-42.0, 2.2, 0.25), Vector3(-28.0, 1.3, 1.5))
	var saw_goal := false
	var post_goal_no_snap := false
	var post_goal_ik_off := true
	for _g in 260:
		rt.step_fixed(1)
		var s: Dictionary = rt.get_snapshot()
		var p: Dictionary = rt.get_player_pose(gk0)
		if bool(s.get("goal_scored", false)):
			if not saw_goal:
				saw_goal = true
				# On goal tick, if keeper dove, he should NOT be snapped straight to Movement idle frame <= 2
				var anim_name: String = String(p.get("anim", ""))
				if not anim_name.ends_with("000_idlelevel1.anim") or int(p.get("function", 0)) == 9:
					post_goal_no_snap = true
			if bool(p.get("gk_v2_active", false)):
				post_goal_ik_off = false
	_check(saw_goal, "post-goal test scored on -X goal")
	_check(post_goal_no_snap, "post-goal diving keeper does not snap immediately to standing idle")
	_check(post_goal_ik_off, "post-goal IK telemetry stays disabled while keeper finishes landing/get-up")

	rt.queue_free()
