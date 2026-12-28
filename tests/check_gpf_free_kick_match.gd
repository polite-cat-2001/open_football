extends SceneTree
# Headless verification for Ticket 03 (spec §6 Этап 3):
# Runs in a normal 11v11 match (soloArenaMode == false), testing both pitch sides (team 0 & team 1):
#   1. Lofted over-wall FK from 22 m (~45% charge): clears jumping wall (z > 2.25 m at wall plane)
#      and dips under the crossbar (z < 2.45 m at goal line).
#   2. Low under-wall FK (stick strictly down): travels on grass (z <= 0.25 m at wall plane) under
#      the jumping wall without collision; on ShortPass from 22 m wall does NOT jump.
#   3. Run-up curl (stick held sideways AFTER releasing Shot): Magnus lateral bend >= 1.2 m.
#   4. NetHIDDevice analog cone + Snapshot relay + GpfHud FK hints & LOW SHOT badge:
#      - (0, -0.9, 0) -> setPieceLowShot == true (host -> Snapshot -> client)
#      - (0.85, -0.35, 0) with digital Down bit set -> setPieceLowShot == false
#   5. Soft skill spread (seed 20261229, 22 m, N=20): tech=0.25 has non-zero variance with
#      yaw <= 1.2 deg and elev <= 0.85 deg; tech=1.0 has yaw <= 0.35 deg.
#   6. AI direct free kicks (ElizaController, 22 m, seed 20261230, N=30): among direct shots,
#      >= 60% over-wall curling, >= 1 low under-wall (tech >= 0.65), 0 shots away from goal.
#
# Run: godot --headless --path . -s res://tests/check_gpf_free_kick_match.gd

const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")
const GpfHudScript := preload("res://scripts/match/gpf_hud.gd")

const BTN_UP := 0
const BTN_RIGHT := 1
const BTN_DOWN := 2
const BTN_LEFT := 3
const BTN_HIGH_PASS := 5
const BTN_SHORT_PASS := 6
const BTN_SHOT := 7

const SP_FREE_KICK := 3
const FN_SHOT := 8
const FN_SPECIAL := 14

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		failures.append(msg)
		print("  FAIL: ", msg)


func _make_runtime(seed_val: int, human: bool, setup: Array = [{"side": -1, "kind": "keyboard", "slot": -1}]) -> Node:
	var package := MatchPackageFixture.build("", 7633, 8590, {"duration": 0.0})
	if package.is_empty():
		_check(false, "match package built")
		return null
	var rt: Node = ClassDB.instantiate("GpfRuntimeNode")
	rt.set("manual_step", true)
	rt.set("human_control", human)
	rt.set("match_duration", 0.0)
	rt.set("seed", seed_val)
	if not bool(rt.set_match_package(package)):
		_check(false, "match package accepted: " + String(rt.get_last_error()))
		return null
	get_root().add_child(rt)
	rt.start_runtime_now()
	if not bool(rt.is_runtime_ready()):
		_check(false, "runtime ready: " + String(rt.get_last_error()))
		return null
	rt.set_controller_setup(setup if human else [])
	rt.restart_match()
	rt.step_fixed(30)
	return rt


func _clear_inputs(rt: Node) -> void:
	rt.set_keyboard_direction_override(false, Vector2.ZERO)
	for b in [BTN_UP, BTN_RIGHT, BTN_DOWN, BTN_LEFT, BTN_HIGH_PASS, BTN_SHORT_PASS, BTN_SHOT]:
		rt.set_button(b, false)


func _find_outfield(rt: Node, team: int) -> int:
	for entry in rt.get_player_ids():
		if int(entry.get("team", -1)) == team and String(entry.get("role", "")) != "goalkeeper":
			return int(entry.get("id", -1))
	return -1


func _setup_live_fk(rt: Node, team: int, spot: Vector3) -> Dictionary:
	_clear_inputs(rt)
	var outfield := _find_outfield(rt, team)
	rt.start_open_play(outfield)
	rt.step_fixed(15)
	rt.debug_set_ball(Vector3(spot.x, spot.y, 0.11), Vector3.ZERO)
	rt.step_fixed(1)
	rt.debug_force_set_piece(SP_FREE_KICK, team)
	var snap: Dictionary = rt.get_snapshot()
	for _i in 500:
		rt.step_fixed(10)
		snap = rt.get_snapshot()
		if int(snap.get("referee_set_piece", -1)) == SP_FREE_KICK and bool(snap.get("in_set_piece", false)):
			break
	rt.step_fixed(5)
	return snap


func _fire_fk(
	rt: Node,
	team: int,
	spot: Vector3,
	aim_btn: int,
	aim_ticks: int,
	hold_down: bool,
	kick_btn: int,
	charge_ticks: int,
	runup_btn: int = -1,
	runup_ticks: int = 0
) -> Dictionary:
	var snap := _setup_live_fk(rt, team, spot)
	var di0: Dictionary = rt.get_dribble_debug_info()
	var wall_ids: PackedInt32Array = di0.get("wall_player_ids", PackedInt32Array())
	var wall_center: Vector3 = di0.get("wall_center", Vector3(42.0, 0.0, 0.0))
	var pre_col_ms := int(di0.get("last_body_collision_ms", 0))
	var prev_lt := int((di0.get("last_touch", {}) as Dictionary).get("tick", -1))

	if aim_btn >= 0 and aim_ticks > 0:
		rt.set_button(aim_btn, true)
		rt.step_fixed(aim_ticks)
		rt.set_button(aim_btn, false)

	if hold_down:
		rt.set_button(BTN_DOWN, true)
	rt.set_button(kick_btn, true)
	rt.step_fixed(charge_ticks)
	rt.set_button(kick_btn, false)
	if hold_down:
		rt.set_button(BTN_DOWN, false)

	var attack_sign := 1.0 if team == 0 else -1.0
	var goal_x := 55.0 * attack_sign
	var launched := false
	var launch_vel := Vector3.ZERO
	var wall_jumped := false
	var wall_any_special := false
	var wall_hit := false
	var passed_wall := false
	var wall_ball_z := -1.0
	var reached_goal := false
	var goal_y := 0.0
	var goal_z := 0.0
	var prev_pos: Vector3 = rt.get_dribble_debug_info().get("ball_pos_sim", Vector3.ZERO)

	for t in 260:
		if runup_btn >= 0:
			rt.set_button(runup_btn, t < runup_ticks and not launched)
		rt.step_fixed(1)
		var di: Dictionary = rt.get_dribble_debug_info()
		var bp: Vector3 = di.get("ball_pos_sim", Vector3.ZERO)
		var bv: Vector3 = di.get("ball_vel", Vector3.ZERO)
		var lt: Dictionary = di.get("last_touch", {})
		var lt_tick := int(lt.get("tick", -1))
		if not wall_any_special:
			for wid in wall_ids:
				var wp: Dictionary = rt.get_player_pose(int(wid))
				if int(wp.get("function", -1)) == FN_SPECIAL:
					wall_any_special = true
					wall_jumped = true
					break
		if int(di.get("last_body_collision_ms", 0)) != pre_col_ms:
			wall_hit = true
		if not launched and lt_tick != prev_lt and lt_tick > 0 and bv.length() > 3.0:
			launched = true
			launch_vel = bv
			if runup_btn >= 0:
				rt.set_button(runup_btn, false)
		if launched:
			if not passed_wall and (prev_pos.x - wall_center.x) * attack_sign < 0.0 and (bp.x - wall_center.x) * attack_sign >= 0.0:
				var dx_w := (bp.x - prev_pos.x) * attack_sign
				var frac_w := clampf(((wall_center.x - prev_pos.x) * attack_sign) / maxf(dx_w, 1e-5), 0.0, 1.0)
				wall_ball_z = lerpf(prev_pos.z, bp.z, frac_w)
				passed_wall = true
			if not reached_goal and (prev_pos.x - goal_x) * attack_sign < 0.0 and (bp.x - goal_x) * attack_sign >= 0.0:
				var dx_g := (bp.x - prev_pos.x) * attack_sign
				var frac_g := clampf(((goal_x - prev_pos.x) * attack_sign) / maxf(dx_g, 1e-5), 0.0, 1.0)
				goal_y = lerpf(prev_pos.y, bp.y, frac_g)
				goal_z = lerpf(prev_pos.z, bp.z, frac_g)
				reached_goal = true
				break
		prev_pos = bp

	_clear_inputs(rt)
	return {
		"launched": launched,
		"launch_vel": launch_vel,
		"wall_jumped": wall_jumped,
		"wall_hit": wall_hit,
		"passed_wall": passed_wall,
		"wall_ball_z": wall_ball_z,
		"reached_goal": reached_goal,
		"goal_y": goal_y,
		"goal_z": goal_z,
		"wall_count": wall_ids.size(),
	}


func _test_over_wall_and_under_wall_and_curl() -> void:
	print("-- 1. Lofted over-wall FK from 22 m (team 0 & team 1) --")
	for side_cfg in [[0, -1, Vector3(33.0, 0.0, 0.0)], [1, 1, Vector3(-33.0, 0.0, 0.0)]]:
		var team: int = side_cfg[0]
		var side_val: int = side_cfg[1]
		var spot: Vector3 = side_cfg[2]
		var rt := _make_runtime(20261229, true, [{"side": side_val, "kind": "keyboard", "slot": -1}])
		# Free-kick ~45-50% charge (26 ticks) aimed over the wall into the corner (away from GK)
		# so it crosses x = +-55.0 cleanly under the crossbar.
		var res := _fire_fk(rt, team, spot, BTN_LEFT, 20, false, BTN_SHOT, 26)
		_check(bool(res["launched"]) and bool(res["passed_wall"]) and bool(res["reached_goal"])
			and float(res["wall_ball_z"]) > 2.25 and float(res["goal_z"]) < 2.45 and bool(res["wall_jumped"]),
			"team %d over-wall 22m: wall_z=%.2f(>2.25) goal_z=%.2f(<2.45) jumped=%s v0=%.1fm/s" % [
				team, float(res["wall_ball_z"]), float(res["goal_z"]), str(res["wall_jumped"]), (res["launch_vel"] as Vector3).length()])
		rt.queue_free()

	print("-- 2. Low under-wall FK vs ShortPass (22 m) --")
	var rt2 := _make_runtime(20261229, true)
	# Aim slightly left toward the wall (+Y near-post wall at spot (33, 0)) and fire low driven shot!
	var res_low := _fire_fk(rt2, 0, Vector3(33.0, 0.0, 0.0), BTN_LEFT, 12, true, BTN_SHOT, 45)
	_check(bool(res_low["launched"]) and bool(res_low["passed_wall"]) and float(res_low["wall_ball_z"]) <= 0.25
		and bool(res_low["wall_jumped"]) and not bool(res_low["wall_hit"]),
		"under-wall low FK: wall_z=%.2f(<=0.25) jumped=%s hit=%s v0=%.1fm/s" % [
			float(res_low["wall_ball_z"]), str(res_low["wall_jumped"]), str(res_low["wall_hit"]), (res_low["launch_vel"] as Vector3).length()])

	# ShortPass from 22 m: wall MUST NOT jump!
	var res_pass := _fire_fk(rt2, 0, Vector3(33.0, 0.0, 0.0), -1, 0, false, BTN_SHORT_PASS, 20)
	_check(bool(res_pass["launched"]) and not bool(res_pass["wall_jumped"]),
		"ShortPass 22m keeps wall grounded (launched=%s wall_jumped=%s)" % [
			str(res_pass["launched"]), str(res_pass["wall_jumped"])])
	rt2.queue_free()

	print("-- 3. Run-up curl (>= 1.2 m Magnus bend) --")
	var rt3 := _make_runtime(20261229, true)
	var r_base := _fire_fk(rt3, 0, Vector3(33.0, 0.0, 0.0), -1, 0, false, BTN_SHOT, 34, -1, 0)
	var r_left := _fire_fk(rt3, 0, Vector3(33.0, 0.0, 0.0), -1, 0, false, BTN_SHOT, 34, BTN_LEFT, 55)
	var r_right := _fire_fk(rt3, 0, Vector3(33.0, 0.0, 0.0), -1, 0, false, BTN_SHOT, 34, BTN_RIGHT, 55)
	var bend_l := float(r_left["goal_y"]) - float(r_base["goal_y"])
	var bend_r := float(r_right["goal_y"]) - float(r_base["goal_y"])
	_check(bool(r_left["reached_goal"]) and bend_l >= 1.2,
		"run-up LEFT curl bends left by %+.2f m (>= +1.2 m)" % bend_l)
	_check(bool(r_right["reached_goal"]) and bend_r <= -1.2,
		"run-up RIGHT curl bends right by %+.2f m (<= -1.2 m)" % bend_r)
	rt3.queue_free()


func _test_nethid_and_hud() -> void:
	print("-- 4. NetHIDDevice analog cone + Snapshot relay + GpfHud FK hints --")
	var rt := _make_runtime(20261229, true)
	_setup_live_fk(rt, 0, Vector3(33.0, 0.0, 0.0))

	# Pure down analog (0, -0.9, 0) -> activates low shot on host, survives Snapshot, arrives on client.
	var res_down: Dictionary = rt.debug_test_net_fk_input(Vector3(0.0, -0.9, 0.0), 0)
	_check(bool(res_down.get("host_low_shot", false)) and bool(res_down.get("snapshot_low_shot", false))
		and bool(res_down.get("client_low_shot", false)),
		"NetHIDDevice (0, -0.9, 0) sets low_shot=true (host=%s snap=%s client=%s)" % [
			str(res_down.get("host_low_shot")), str(res_down.get("snapshot_low_shot")), str(res_down.get("client_low_shot"))])

	# Diagonal (0.85, -0.35, 0) EVEN WITH digital Down bit (1 << 2) set -> MUST NOT activate low shot!
	var res_diag: Dictionary = rt.debug_test_net_fk_input(Vector3(0.85, -0.35, 0.0), 1 << BTN_DOWN)
	_check(not bool(res_diag.get("host_low_shot", true)) and not bool(res_diag.get("snapshot_low_shot", true))
		and absf(float(res_diag.get("btn_down_val", 0.0)) - 0.35) < 0.02,
		"NetHIDDevice (0.85, -0.35, 0) + Down bit -> low_shot=false, down_val=%.2f" % float(res_diag.get("btn_down_val", 0.0)))
	rt.queue_free()

	# GpfHud adaptive hints + LOW SHOT badge
	ShellState.clear()
	var hud: GpfHud = GpfHudScript.new()
	get_root().add_child(hud)
	hud.setup(null)
	var base := {
		"match_duration": 1.0, "match_time_ms": 60000, "actual_time_ms": 60000,
		"in_play": true, "in_set_piece": true, "referee_active": true, "paused": false,
		"referee_set_piece": 3, "set_piece_type": 3, "set_piece_role": 1,
		"set_piece_local_taker": true, "referee_team": 0,
		"set_piece_low_shot": false, "set_piece_curl": 0.0,
	}
	hud.apply_snapshot(base, 7, 22, false, "Afternoon")
	var hints := hud.get("set_piece_hints") as SetPieceHints
	_check(hints != null and hints.key_for("UNDER WALL") == "DOWN" and hints.key_for("CURL ON RUN-UP") == "LEFT/RIGHT"
		and not hints.has_hint("ACTIVE"),
		"GpfHud FK keyboard hints show DOWN/LEFT/RIGHT without LOW SHOT badge when off")
	base["set_piece_low_shot"] = true
	hud.apply_snapshot(base, 7, 22, false, "Afternoon")
	_check(hints != null and hints.key_for("ACTIVE") == "LOW SHOT",
		"GpfHud FK highlights LOW SHOT badge when set_piece_low_shot == true")
	ShellState.set_controllers([{"side": "home", "kind": "gamepad", "device": 0}])
	hud.apply_snapshot(base, 7, 22, false, "Afternoon")
	_check(hints != null and hints.key_for("UNDER WALL") == "LS DOWN" and hints.key_for("CURL ON RUN-UP") == "LS L/R",
		"GpfHud FK adapts hints to gamepad (LS DOWN / LS L/R)")
	ShellState.clear()
	hud.queue_free()


func _test_soft_spread() -> void:
	print("-- 5. Soft skill spread (seed 20261229, 22 m, N=20 per skill) --")
	for cfg in [[0.25, 1.20, 0.85, true], [1.0, 0.35, 0.40, false]]:
		var skill: float = cfg[0]
		var max_yaw_deg_lim: float = cfg[1]
		var max_elev_deg_lim: float = cfg[2]
		var require_var: bool = cfg[3]
		var rt := _make_runtime(20261229, true)
		var yaws: Array[float] = []
		var elevs: Array[float] = []
		for _rep in 20:
			var snap := _setup_live_fk(rt, 0, Vector3(33.0, 0.0, 0.0))
			var taker_id := int(snap.get("referee_taker", -1))
			rt.debug_set_player_stat(taker_id, "technical_shot", skill)
			var pre_lt := int((rt.get_dribble_debug_info().get("last_touch", {}) as Dictionary).get("tick", -1))
			rt.set_button(BTN_SHOT, true)
			rt.step_fixed(23)
			rt.set_button(BTN_SHOT, false)
			for _t in 140:
				rt.step_fixed(1)
				var di: Dictionary = rt.get_dribble_debug_info()
				var lt: Dictionary = di.get("last_touch", {})
				var lt_tick := int(lt.get("tick", -1))
				var bv: Vector3 = di.get("ball_vel", Vector3.ZERO)
				if lt_tick != pre_lt and lt_tick > 0 and bv.length() > 8.0:
					yaws.append(rad_to_deg(atan2(bv.y, bv.x)))
					elevs.append(rad_to_deg(atan2(bv.z, Vector2(bv.x, bv.y).length())))
					break
			_clear_inputs(rt)

		var yaw_sum := 0.0
		var elev_sum := 0.0
		for v in yaws: yaw_sum += v
		for v in elevs: elev_sum += v
		var yaw_mean := yaw_sum / maxf(float(yaws.size()), 1.0)
		var elev_mean := elev_sum / maxf(float(elevs.size()), 1.0)
		var max_dyaw := 0.0
		var max_delev := 0.0
		var min_yaw := 999.0
		var max_yaw := -999.0
		for v in yaws:
			max_dyaw = maxf(max_dyaw, absf(v - yaw_mean))
			min_yaw = minf(min_yaw, v)
			max_yaw = maxf(max_yaw, v)
		for v in elevs:
			max_delev = maxf(max_delev, absf(v - elev_mean))
		var yaw_span := max_yaw - min_yaw
		_check(yaws.size() == 20 and max_dyaw <= max_yaw_deg_lim and max_delev <= max_elev_deg_lim
			and (not require_var or yaw_span > 0.05),
			"FK spread tech=%.2f (n=%d): max_dyaw=%.2fdeg<=%.2f max_delev=%.2fdeg<=%.2f span=%.2fdeg" % [
				skill, yaws.size(), max_dyaw, max_yaw_deg_lim, max_delev, max_elev_deg_lim, yaw_span])
		rt.queue_free()


func _test_ai_direct_free_kicks() -> void:
	print("-- 6. AI direct free kicks (ElizaController, 22 m, seed 20261230, N=30) --")
	var rt := _make_runtime(20261230, false)
	var direct_shots := 0
	var over_wall := 0
	var low_under := 0
	var wrong_way := 0
	for rep in 30:
		var spot := Vector3(33.0, 4.0 if (rep % 2 == 0) else -4.0, 0.0)
		var snap := _setup_live_fk(rt, 0, spot)
		var taker_id := int(snap.get("referee_taker", -1))
		rt.debug_set_player_stat(taker_id, "technical_shot", 0.85)
		var pre_lt := int((rt.get_dribble_debug_info().get("last_touch", {}) as Dictionary).get("tick", -1))
		for _t in 180:
			rt.step_fixed(1)
			var di: Dictionary = rt.get_dribble_debug_info()
			var lt: Dictionary = di.get("last_touch", {})
			var lt_tick := int(lt.get("tick", -1))
			if lt_tick != pre_lt and lt_tick > 0:
				var fn := int(lt.get("function", -1))
				var bv: Vector3 = di.get("ball_vel", Vector3.ZERO)
				if fn == FN_SHOT and bv.length() > 5.0:
					direct_shots += 1
					if bv.x <= 0.0:
						wrong_way += 1
					if bv.z <= 0.25:
						low_under += 1
					elif bv.z > 2.0:
						over_wall += 1
				break
	var over_pct := (float(over_wall) / maxf(float(direct_shots), 1.0)) * 100.0
	print("    AI FK summary (30 trials): direct=%d over_wall=%d (%.1f%%) low_under=%d wrong_way=%d" % [
		direct_shots, over_wall, over_pct, low_under, wrong_way])
	_check(direct_shots >= 14, "AI consistently chooses direct FK shots (%d >= 14 of 30)" % direct_shots)
	_check(over_pct >= 60.0, "AI over-wall curling share %.1f%% >= 60%%" % over_pct)
	_check(low_under >= 1, "AI fires at least 1 low under-wall FK (%d >= 1)" % low_under)
	_check(wrong_way == 0, "0 AI free kicks fired away from goal (got %d)" % wrong_way)
	rt.queue_free()


func _run() -> void:
	_test_over_wall_and_under_wall_and_curl()
	_test_nethid_and_hud()
	_test_soft_spread()
	_test_ai_direct_free_kicks()

	if failures.is_empty():
		print("CHECK PASS: gpf free kick match")
		quit(0)
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		quit(1)
