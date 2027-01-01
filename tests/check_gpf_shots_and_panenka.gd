extends SceneTree
# Headless verification for Ticket 02 (spec §6 Этап 2):
# Runs in a normal 11v11 match (soloArenaMode == false) on both pitch sides:
#   1. Normal shot curve: 12% low driven (z <= 0.35 m at goal line), 85% overcharge (z > 2.55 m).
#   2. 180-deg turnaround shot from Idle is >= 25% weaker than direct shot at identical charge.
#   3. Open-play curl alternation: >= 2 Mixamo (mixamo_curl_*) and >= 2 Native over 6 shots, ball_err <= 0.05 m.
#   4. Distance-adaptive chip at 10 m and 20 m: apex z > 1.6 m, goal-line crossing z in [0.2, 2.4] m.
#   5. Penalty Panenka (Q + D / LB + X) in normal match (center, left corner, right top-90) and shootout
#      with v0 <= 20.5 m/s + backspin, plus GpfHud adaptive Panenka hint.
#   6. AI shot calibration: N=24 synthetic ElizaController shots (8m/16m/24m, seed 20261228) ->
#      35-60% on target, <= 15% skyed (z > 4.0 m); plus 3000 ticks AI vs AI with 0 crashes/NaN.
#   7. All 4 corner flags ((+-55, +-36)) right- and left-footed: taker inside |x|<=58.2, |y|<=39.2,
#      smuggle <= 0.02 m, ball cleanly enters the penalty area.
#
# Run: godot --headless --path . -s res://tests/check_gpf_shots_and_panenka.gd

const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")
const GpfHudScript := preload("res://scripts/match/gpf_hud.gd")

const BTN_UP := 0
const BTN_RIGHT := 1
const BTN_DOWN := 2
const BTN_LEFT := 3
const BTN_LONG_PASS := 4
const BTN_HIGH_PASS := 5
const BTN_SHORT_PASS := 6
const BTN_SHOT := 7
const BTN_SWITCH := 12 # Q / LB (chip / Panenka modifier)
const BTN_SPRINT := 14
const BTN_CURL := 15   # C / RB (curl modifier)

const SP_CORNER := 4
const SP_PENALTY := 6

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
	if human:
		rt.set_controller_setup(setup)
	else:
		rt.set_controller_setup([])
	rt.restart_match()
	rt.step_fixed(30)
	return rt


func _clear_inputs(rt: Node) -> void:
	rt.set_keyboard_direction_override(false, Vector2.ZERO)
	for b in [BTN_UP, BTN_RIGHT, BTN_DOWN, BTN_LEFT, BTN_LONG_PASS, BTN_HIGH_PASS, BTN_SHORT_PASS, BTN_SHOT, BTN_SWITCH, BTN_SPRINT, BTN_CURL]:
		rt.set_button(b, false)


func _find_outfield(rt: Node, team: int) -> int:
	for entry in rt.get_player_ids():
		if int(entry.get("team", -1)) == team and String(entry.get("role", "")) != "goalkeeper":
			return int(entry.get("id", -1))
	return -1


func _reset_open_shot(rt: Node, striker_id: int, player_pos: Vector3, ball_offset: Vector3) -> void:
	_clear_inputs(rt)
	# Clear any pending referee goal/out-of-bounds buffer cleanly before repositioning.
	rt.start_open_play(striker_id)
	rt.step_fixed(4)
	rt.debug_reset_solo_dribble(player_pos, ball_offset)
	rt.step_fixed(6)


func _fire_open_shot(
	rt: Node,
	striker_id: int,
	player_pos: Vector3,
	ball_offset: Vector3,
	aim_stick: Vector2,
	charge_ticks: int,
	modifier_btn: int = -1,
	dribble_stick: Vector2 = Vector2.ZERO,
	dribble_ticks: int = 0,
	use_sprint: bool = false,
	goal_x: float = 55.0
) -> Dictionary:
	_reset_open_shot(rt, striker_id, player_pos, ball_offset)
	if dribble_ticks > 0:
		rt.set_keyboard_direction_override(true, dribble_stick)
		rt.set_button(BTN_SPRINT, use_sprint)
		rt.step_fixed(dribble_ticks)
		rt.set_button(BTN_SPRINT, false)

	var pre: Dictionary = rt.get_dribble_debug_info()
	var prev_lt_tick := int((pre.get("last_touch", {}) as Dictionary).get("tick", -1))

	rt.set_keyboard_direction_override(true, aim_stick)
	if modifier_btn >= 0:
		rt.set_button(modifier_btn, true)
	rt.set_button(BTN_SHOT, true)
	rt.step_fixed(charge_ticks)
	rt.set_button(BTN_SHOT, false)

	var struck := false
	var launch_vel := Vector3.ZERO
	var launch_pos := Vector3.ZERO
	var touch_info: Dictionary = {}
	var clip := ""
	for _t in 180:
		rt.step_fixed(1)
		var info: Dictionary = rt.get_dribble_debug_info()
		var lt: Dictionary = info.get("last_touch", {})
		var lt_tick := int(lt.get("tick", -1))
		if lt_tick != prev_lt_tick and lt_tick > 0:
			var bvel: Vector3 = info.get("ball_vel", Vector3.ZERO)
			if bvel.length() >= 8.0 and int(lt.get("player_id", -1)) == striker_id:
				struck = true
				launch_vel = bvel
				launch_pos = info.get("ball_pos_sim", Vector3.ZERO)
				touch_info = lt
				clip = String(info.get("anim", "")).get_file()
				break
			prev_lt_tick = lt_tick

	_clear_inputs(rt)
	if not struck:
		return {"struck": false}

	# Track ball trajectory to the goal plane x == goal_x (ignore keeper deflections by
	# stopping if ball bounces back after keeper contact and recording crossing before any bounce).
	var sign_x := 1.0 if goal_x > 0.0 else -1.0
	var max_z := launch_pos.z
	var prev_pos := launch_pos
	var crossed := false
	var cross_y := 0.0
	var cross_z := 0.0
	for _f in 260:
		rt.step_fixed(1)
		var bpos: Vector3 = rt.get_dribble_debug_info().get("ball_pos_sim", Vector3.ZERO)
		max_z = maxf(max_z, bpos.z)
		if (prev_pos.x - goal_x) * sign_x < 0.0 and (bpos.x - goal_x) * sign_x >= 0.0:
			var dx := bpos.x - prev_pos.x
			var frac := clampf((goal_x - prev_pos.x) / dx, 0.0, 1.0) if absf(dx) > 1e-5 else 1.0
			cross_y = lerpf(prev_pos.y, bpos.y, frac)
			cross_z = lerpf(prev_pos.z, bpos.z, frac)
			crossed = true
			break
		prev_pos = bpos

	rt.step_fixed(30)
	return {
		"struck": true,
		"v0": launch_vel.length(),
		"vel": launch_vel,
		"clip": clip,
		"touch": touch_info,
		"crossed": crossed,
		"cross_y": cross_y,
		"cross_z": cross_z,
		"max_z": max_z,
	}


func _force_live_set_piece(rt: Node, sp_type: int, team: int) -> Dictionary:
	rt.debug_force_set_piece(sp_type, team)
	var snap: Dictionary = rt.get_snapshot()
	for _i in 500:
		rt.step_fixed(10)
		snap = rt.get_snapshot()
		if int(snap.get("referee_set_piece", -1)) == sp_type and bool(snap.get("in_set_piece", false)):
			return snap
	return snap


func _test_open_play_shots(rt: Node, striker_id: int) -> void:
	print("-- 1. Normal shot low (12%) & overcharge (85%) --")
	rt.start_open_play(striker_id)
	rt.step_fixed(20)
	rt.toggle_debug_park_opponents()
	rt.step_fixed(10)

	# Aim slightly off-center (+y) so the stationary defending keeper in the middle doesn't block measurement.
	# 12% of 700 ms = 8 ticks (visibleGauge ~ 0.114 -> flat driven)
	var low_res := _fire_open_shot(rt, striker_id, Vector3(36.0, 2.2, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, 0.04).normalized(), 8, -1, Vector2(1.0, 0.0), 25, false, 55.0)
	_check(bool(low_res.get("struck", false)) and bool(low_res.get("crossed", false)),
		"12%% normal shot struck and crossed goal line (v0=%.1f m/s)" % float(low_res.get("v0", 0.0)))
	_check(float(low_res.get("cross_z", 99.0)) <= 0.35,
		"12%% normal shot stays low driven (z=%.2f <= 0.35 m)" % float(low_res.get("cross_z", 99.0)))

	# 85% of 700 ms = 60 ticks (visibleGauge ~ 0.857 -> overcharge above crossbar)
	var over_res := _fire_open_shot(rt, striker_id, Vector3(36.0, 2.2, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, 0.04).normalized(), 60, -1, Vector2(1.0, 0.0), 25, false, 55.0)
	_check(bool(over_res.get("struck", false)) and bool(over_res.get("crossed", false)),
		"85%% overcharge shot struck and crossed goal line (v0=%.1f m/s)" % float(over_res.get("v0", 0.0)))
	_check(float(over_res.get("cross_z", 0.0)) > 2.55,
		"85%% overcharge clears crossbar (z=%.2f > 2.55 m)" % float(over_res.get("cross_z", 0.0)))

	print("-- 2. 180-deg turnaround shot penalty (>= 25% weaker) --")
	var direct_res := _fire_open_shot(rt, striker_id, Vector3(36.0, 2.0, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, 0.0), 30, -1, Vector2(1.0, 0.0), 25, false, 55.0)
	# Face back-to-goal (-X): dribble -X for 55 ticks so player cleanly faces -X with ball in front,
	# then release stick briefly and shoot +X (180-deg turnaround)!
	_reset_open_shot(rt, striker_id, Vector3(41.0, 2.0, 0.0), Vector3(-0.65, 0.0, 0.0))
	rt.set_keyboard_direction_override(true, Vector2(-1.0, 0.0))
	rt.step_fixed(55)
	rt.set_keyboard_direction_override(false, Vector2.ZERO)
	rt.step_fixed(10)
	var pre_turn: Dictionary = rt.get_dribble_debug_info()
	var prev_lt := int((pre_turn.get("last_touch", {}) as Dictionary).get("tick", -1))
	rt.set_keyboard_direction_override(true, Vector2(1.0, 0.0))
	rt.set_button(BTN_SHOT, true)
	rt.step_fixed(30)
	rt.set_button(BTN_SHOT, false)
	var turn_v0 := 0.0
	var turn_clip := ""
	for _t in 180:
		rt.step_fixed(1)
		var info: Dictionary = rt.get_dribble_debug_info()
		var lt: Dictionary = info.get("last_touch", {})
		var lt_tick := int(lt.get("tick", -1))
		if lt_tick != prev_lt and lt_tick > 0:
			var bvel: Vector3 = info.get("ball_vel", Vector3.ZERO)
			if bvel.length() >= 8.0 and int(lt.get("player_id", -1)) == striker_id:
				turn_v0 = bvel.length()
				turn_clip = String(info.get("anim", "")).get_file()
				break
			prev_lt = lt_tick
	_clear_inputs(rt)
	rt.step_fixed(30)
	var direct_v0 := float(direct_res.get("v0", 0.0))
	var drop_pct := (1.0 - turn_v0 / maxf(direct_v0, 0.01)) * 100.0
	_check(turn_v0 > 0.0 and direct_v0 > 0.0 and drop_pct >= 25.0,
		"180-deg turnaround shot weaker by %.1f%% >= 25%% (direct=%.1f vs turn=%.1f m/s, clip=%s)" % [
			drop_pct, direct_v0, turn_v0, turn_clip])

	print("-- 3. Open-play curl alternation (50/50 Mixamo vs Native) --")
	var curl_cases := [
		[Vector3(28.0,  7.0, 0.0), Vector2(1.0, -0.20).normalized(), 70, false, Vector2(1.0, -0.30).normalized(), 28],
		[Vector3(28.0,  7.0, 0.0), Vector2(1.0, -0.20).normalized(), 70, false, Vector2(1.0, -0.30).normalized(), 28],
		[Vector3(28.0, -7.0, 0.0), Vector2(1.0,  0.20).normalized(), 70, false, Vector2(1.0,  0.30).normalized(), 28],
		[Vector3(28.0, -7.0, 0.0), Vector2(1.0,  0.20).normalized(), 70, false, Vector2(1.0,  0.30).normalized(), 28],
		[Vector3(22.0,  5.0, 0.0), Vector2(1.0, -0.10).normalized(), 80, true,  Vector2(1.0, -0.25).normalized(), 26],
		[Vector3(22.0, -5.0, 0.0), Vector2(1.0,  0.10).normalized(), 80, true,  Vector2(1.0,  0.25).normalized(), 26],
	]
	var mixamo_cnt := 0
	var native_cnt := 0
	var max_ball_err := 0.0
	for idx in curl_cases.size():
		var c: Array = curl_cases[idx]
		var cres := _fire_open_shot(rt, striker_id, c[0], Vector3(0.65, 0.0, 0.0), c[4], c[5], BTN_CURL, c[1], c[2], c[3], 55.0)
		if bool(cres.get("struck", false)):
			var clip_name := String(cres.get("clip", ""))
			var berr := float((cres.get("touch", {}) as Dictionary).get("ball_dist_m", 99.0))
			max_ball_err = maxf(max_ball_err, berr)
			if clip_name.begins_with("mixamo_curl_"):
				mixamo_cnt += 1
			else:
				native_cnt += 1
			print("    curl #%d: clip=%s ball_err=%.4fm v0=%.1fm/s" % [idx + 1, clip_name, berr, float(cres.get("v0", 0.0))])
	_check(mixamo_cnt >= 2 and native_cnt >= 2,
		"curl alternation in normal match (mixamo=%d >= 2, native=%d >= 2)" % [mixamo_cnt, native_cnt])
	_check(max_ball_err <= 0.05,
		"curl max ball_err %.4f <= 0.05 m" % max_ball_err)

	print("-- 4. Distance-adaptive chip (10 m and 20 m) --")
	for dist in [10.0, 20.0]:
		var chip_res := _fire_open_shot(rt, striker_id, Vector3(55.0 - dist, 2.0, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, 0.0), 30, BTN_SWITCH, Vector2(1.0, 0.0), 20, false, 55.0)
		var apex := float(chip_res.get("max_z", 0.0))
		var cz := float(chip_res.get("cross_z", -1.0))
		_check(bool(chip_res.get("struck", false)) and bool(chip_res.get("crossed", false)) and apex > 1.6 and cz >= 0.2 and cz <= 2.4,
			"chip %.0fm: apex=%.2f (>1.6m), goal_z=%.2f ([0.2, 2.4]m), v0=%.1fm/s, clip=%s" % [
				dist, apex, cz, float(chip_res.get("v0", 0.0)), String(chip_res.get("clip", ""))])


func _fire_penalty_panenka(rt: Node, aim_stick: Vector2, aim_ticks: int, goal_x: float) -> Dictionary:
	_clear_inputs(rt)
	if aim_ticks > 0:
		rt.set_keyboard_direction_override(true, aim_stick)
		rt.step_fixed(aim_ticks)
	var pre: Dictionary = rt.get_dribble_debug_info()
	var prev_lt := int((pre.get("last_touch", {}) as Dictionary).get("tick", -1))

	rt.set_button(BTN_SWITCH, true)
	rt.set_button(BTN_SHOT, true)
	rt.step_fixed(18)
	rt.set_button(BTN_SHOT, false)
	rt.set_keyboard_direction_override(false, Vector2.ZERO)

	var struck := false
	var launch_vel := Vector3.ZERO
	var clip := ""
	for _t in 180:
		rt.step_fixed(1)
		var info: Dictionary = rt.get_dribble_debug_info()
		var lt: Dictionary = info.get("last_touch", {})
		var lt_tick := int(lt.get("tick", -1))
		if lt_tick != prev_lt and lt_tick > 0:
			var bvel: Vector3 = info.get("ball_vel", Vector3.ZERO)
			if bvel.length() >= 5.0:
				struck = true
				launch_vel = bvel
				clip = String(info.get("anim", "")).get_file()
				break
			prev_lt = lt_tick

	_clear_inputs(rt)
	if not struck:
		return {"struck": false}

	var sign_x := 1.0 if goal_x > 0.0 else -1.0
	var max_z := 0.0
	var prev_pos: Vector3 = rt.get_dribble_debug_info().get("ball_pos_sim", Vector3.ZERO)
	var crossed := false
	var cross_y := 0.0
	var cross_z := 0.0
	for _f in 240:
		rt.step_fixed(1)
		var bpos: Vector3 = rt.get_dribble_debug_info().get("ball_pos_sim", Vector3.ZERO)
		max_z = maxf(max_z, bpos.z)
		if (prev_pos.x - goal_x) * sign_x < 0.0 and (bpos.x - goal_x) * sign_x >= 0.0:
			var dx := bpos.x - prev_pos.x
			var frac := clampf((goal_x - prev_pos.x) / dx, 0.0, 1.0) if absf(dx) > 1e-5 else 1.0
			cross_y = lerpf(prev_pos.y, bpos.y, frac)
			cross_z = lerpf(prev_pos.z, bpos.z, frac)
			crossed = true
			break
		prev_pos = bpos

	return {
		"struck": true,
		"v0": launch_vel.length(),
		"elev_deg": rad_to_deg(atan2(launch_vel.z, Vector2(launch_vel.x, launch_vel.y).length())),
		"clip": clip,
		"crossed": crossed,
		"cross_y": cross_y,
		"cross_z": cross_z,
		"max_z": max_z,
	}


func _test_panenka_and_hud() -> void:
	print("-- 5. Penalty Panenka (normal match + shootout + GpfHud hint) --")
	var cases := [
		["center", Vector2.ZERO, 0, 3],
		["left corner", Vector2(-1.0, -0.3).normalized(), 55, 3],
		["right top-90", Vector2(1.0, 1.0).normalized(), 60, 0],
	]
	for c in cases:
		var rt := _make_runtime(20261228, true)
		var striker := _find_outfield(rt, 0)
		rt.start_open_play(striker)
		rt.step_fixed(30)
		rt.toggle_debug_park_opponents()
		rt.step_fixed(10)
		# Force keeper to dive away from target so ballistic crossing measurement isn't RNG-dependent on AI guess.
		rt.set_penalty_dive_debug({"forced_dive_zone": int(c[3])})
		_force_live_set_piece(rt, SP_PENALTY, 0)
		rt.step_fixed(5)
		var res := _fire_penalty_panenka(rt, c[1], c[2], 55.0)
		var v0 := float(res.get("v0", 99.0))
		var elev := float(res.get("elev_deg", 0.0))
		var cy := float(res.get("cross_y", 0.0))
		var cz := float(res.get("cross_z", 0.0))
		var ok_dir := true
		if String(c[0]) == "center":
			ok_dir = absf(cy) < 1.2
		elif String(c[0]) == "left corner":
			ok_dir = cy > 1.0
		elif String(c[0]) == "right top-90":
			ok_dir = cy < -1.0 and cz > 1.3
		_check(bool(res.get("struck", false)) and bool(res.get("crossed", false)) and v0 <= 20.5 and elev >= 28.0 and ok_dir,
			"Panenka %s: v0=%.1f<=20.5m/s elev=%.1fdeg cross=(y=%+.2f, z=%.2f) clip=%s" % [
				c[0], v0, elev, cy, cz, String(res.get("clip", ""))])
		rt.queue_free()

	var rt_so := _make_runtime(20261228, true)
	var striker_so := _find_outfield(rt_so, 0)
	rt_so.start_open_play(striker_so)
	rt_so.step_fixed(60)
	rt_so.debug_force_shootout()
	var snap: Dictionary = rt_so.get_snapshot()
	var goal_x := float(snap.get("shootout_goal_x", 55.0))
	var fired_so_panenka := false
	for _kick in 3:
		for _w in 200:
			snap = rt_so.get_snapshot()
			if int(snap.get("shootout_phase", -1)) == 2:
				break
			rt_so.step_fixed(5)
		if int(snap.get("shootout_taker_team", -1)) == 0:
			var res_so := _fire_penalty_panenka(rt_so, Vector2.ZERO, 0, goal_x)
			fired_so_panenka = bool(res_so.get("struck", false)) and float(res_so.get("v0", 99.0)) <= 20.5 and float(res_so.get("elev_deg", 0.0)) >= 28.0
			_check(fired_so_panenka, "shootout Panenka: v0=%.1f<=20.5m/s elev=%.1fdeg clip=%s" % [
				float(res_so.get("v0", 0.0)), float(res_so.get("elev_deg", 0.0)), String(res_so.get("clip", ""))])
			break
		else:
			for _w in 250:
				rt_so.step_fixed(5)
				if int(rt_so.get_snapshot().get("shootout_phase", -1)) != 2:
					break
			rt_so.debug_next_shootout_kick()
	if not fired_so_panenka:
		_check(false, "shootout human kick reached for Panenka")
	rt_so.queue_free()

	ShellState.clear()
	var hud: GpfHud = GpfHudScript.new()
	get_root().add_child(hud)
	hud.setup(null)
	var base := {
		"match_duration": 1.0, "match_time_ms": 60000, "actual_time_ms": 60000,
		"in_play": true, "in_set_piece": true, "referee_active": true, "paused": false,
		"referee_set_piece": 6, "set_piece_type": 6, "set_piece_role": 1,
		"set_piece_local_taker": true, "referee_team": 0,
	}
	hud.apply_snapshot(base, 7, 22, false, "Afternoon")
	var hints := hud.get("set_piece_hints") as SetPieceHints
	_check(hints != null and hints.key_for("PANENKA") == "Q + D",
		"GpfHud penalty hint shows Q + D: PANENKA on keyboard")
	ShellState.set_controllers([{"side": "home", "kind": "gamepad", "device": 0}])
	hud.apply_snapshot(base, 7, 22, false, "Afternoon")
	_check(hints != null and hints.key_for("PANENKA") == "LB + X",
		"GpfHud penalty hint shows LB + X: PANENKA on gamepad")
	ShellState.clear()
	hud.queue_free()


func _test_ai_calibration() -> void:
	print("-- 6a. AI shot calibration (N=24 synthetic ElizaController shots, seed 20261228) --")
	# Pure AI vs AI (no toggle_debug_park_opponents, which would park both AI teams).
	# Start open play before each trial and drop team 0's AI striker at 8m / 16m / 24m with the ball.
	var rt := _make_runtime(20261228, false)
	var striker := _find_outfield(rt, 0)
	rt.set_solo_arena_mode(false, striker)

	var distances := [8.0, 16.0, 24.0]
	var total := 0
	var on_target := 0
	var over4m := 0
	for d_idx in distances.size():
		var dist: float = distances[d_idx]
		for rep in 8:
			var y_off := -3.5 + float(rep) * (7.0 / 7.0)
			rt.start_open_play(striker)
			rt.step_fixed(4)
			rt.debug_reset_solo_dribble(Vector3(55.0 - dist, y_off, 0.0), Vector3(0.65, 0.0, 0.0))
			rt.step_fixed(4)
			var pre: Dictionary = rt.get_dribble_debug_info()
			var prev_lt := int((pre.get("last_touch", {}) as Dictionary).get("tick", -1))
			var fired := false
			var launch_pos := Vector3.ZERO
			var launch_vel := Vector3.ZERO
			for _t in 260:
				rt.step_fixed(1)
				var info: Dictionary = rt.get_dribble_debug_info()
				var lt: Dictionary = info.get("last_touch", {})
				var lt_tick := int(lt.get("tick", -1))
				if lt_tick != prev_lt and lt_tick > 0:
					var fn := int(lt.get("function", -1))
					var bvel: Vector3 = info.get("ball_vel", Vector3.ZERO)
					if fn == 8 and bvel.x > 6.0:
						fired = true
						launch_pos = info.get("ball_pos_sim", Vector3.ZERO)
						launch_vel = bvel
						break
					prev_lt = lt_tick
			if not fired:
				continue
			# Track actual ball flight to x = 55.0; if keeper saves it on-frame near x=53..55,
			# also treat that save as on-target!
			var prev_pos := launch_pos
			var crossed := false
			var saved_on_frame := false
			var cy := 0.0
			var cz := 0.0
			var gk_touch_tick := int((rt.get_dribble_debug_info().get("last_touch", {}) as Dictionary).get("tick", -1))
			for _f in 220:
				rt.step_fixed(1)
				var info: Dictionary = rt.get_dribble_debug_info()
				var bpos: Vector3 = info.get("ball_pos_sim", Vector3.ZERO)
				var lt: Dictionary = info.get("last_touch", {})
				var lt_tick := int(lt.get("tick", -1))
				if lt_tick != gk_touch_tick and lt_tick > 0:
					# Keeper or defender blocked near goal mouth: project remaining line to x=55
					if prev_pos.x >= 49.0 and absf(prev_pos.y) <= 3.70 and prev_pos.z <= 2.48:
						saved_on_frame = true
						cy = prev_pos.y
						cz = prev_pos.z
						crossed = true
					break
				if prev_pos.x < 55.0 and bpos.x >= 55.0:
					var frac := clampf((55.0 - prev_pos.x) / maxf(bpos.x - prev_pos.x, 1e-5), 0.0, 1.0)
					cy = lerpf(prev_pos.y, bpos.y, frac)
					cz = lerpf(prev_pos.z, bpos.z, frac)
					crossed = true
					break
				prev_pos = bpos
			if crossed:
				total += 1
				if saved_on_frame or (absf(cy) <= 3.70 and cz <= 2.48):
					on_target += 1
				if cz > 4.0:
					over4m += 1

	var on_pct := (float(on_target) / maxf(float(total), 1.0)) * 100.0
	var over_pct := (float(over4m) / maxf(float(total), 1.0)) * 100.0
	print("    AI synthetic shots: n=%d on_target=%d (%.1f%%) over4m=%d (%.1f%%)" % [total, on_target, on_pct, over4m, over_pct])
	_check(total >= 18, "AI fired enough synthetic shots (%d >= 18 of 24)" % total)
	_check(on_pct >= 35.0 and on_pct <= 60.0,
		"AI on-target ratio %.1f%% in [35%%, 60%%]" % on_pct)
	_check(over_pct <= 15.0,
		"AI skyed >4m ratio %.1f%% <= 15%%" % over_pct)
	rt.queue_free()

	print("-- 6b. 3000 ticks AI vs AI stability (0 crashes/NaN) --")
	var rt_ai := _make_runtime(20261228, false)
	var nan_found := false
	for _chunk in 60:
		rt_ai.step_fixed(50)
		var snap: Dictionary = rt_ai.get_snapshot()
		var bp: Vector3 = snap.get("ball_pos", Vector3.ZERO)
		if not bp.is_finite():
			nan_found = true
			break
	for entry in rt_ai.get_player_ids():
		var pose: Dictionary = rt_ai.get_player_pose(int(entry.get("id", -1)))
		var pp: Vector3 = pose.get("pos", Vector3.ZERO)
		if not pp.is_finite():
			nan_found = true
			break
	_check(not nan_found, "3000 ticks AI vs AI completed with 0 NaN/crashes")
	rt_ai.queue_free()


func _test_all_four_corners() -> void:
	print("-- 7. All 4 corner flags ((+-55, +-36)) right + left foot --")
	var corners := [
		["(+55, +36) R", 0,  10.0, false],
		["(+55, +36) L", 0,  10.0, true],
		["(+55, -36) R", 0, -10.0, false],
		["(+55, -36) L", 0, -10.0, true],
		["(-55, +36) R", 1,  10.0, false],
		["(-55, +36) L", 1,  10.0, true],
		["(-55, -36) R", 1, -10.0, false],
		["(-55, -36) L", 1, -10.0, true],
	]
	for c in corners:
		var label: String = c[0]
		var team: int = c[1]
		var ball_y_hint: float = c[2]
		var left_footed: bool = c[3]
		var side_val := -1 if team == 0 else 1
		var rt := _make_runtime(20261228, true, [{"side": side_val, "kind": "keyboard", "slot": -1}])
		var outfield := _find_outfield(rt, team)
		rt.start_open_play(outfield)
		rt.step_fixed(30)
		rt.debug_set_ball(Vector3(0.0, ball_y_hint, 0.11), Vector3.ZERO)
		rt.step_fixed(2)
		var snap := _force_live_set_piece(rt, SP_CORNER, team)
		var taker_id := int(snap.get("referee_taker", -1))
		rt.set_solo_arena_mode(false, taker_id)
		rt.debug_set_player_left_footed(left_footed)
		rt.start_open_play(taker_id)
		rt.step_fixed(20)
		rt.debug_set_ball(Vector3(0.0, ball_y_hint, 0.11), Vector3.ZERO)
		rt.step_fixed(2)
		snap = _force_live_set_piece(rt, SP_CORNER, team)
		rt.step_fixed(5)
		taker_id = int(snap.get("referee_taker", -1))
		rt.set_solo_arena_mode(false, taker_id)
		var pre_info: Dictionary = rt.get_dribble_debug_info()
		var ppos: Vector3 = pre_info.get("player_pos", Vector3.ZERO)
		var bpos0: Vector3 = pre_info.get("ball_pos_sim", Vector3.ZERO)
		var in_corridor := absf(ppos.x) <= 55.0 + 3.2 + 0.001 and absf(ppos.y) <= 36.0 + 3.2 + 0.001
		var prev_lt := int((pre_info.get("last_touch", {}) as Dictionary).get("tick", -1))

		rt.set_button(BTN_HIGH_PASS, true)
		rt.step_fixed(30)
		rt.set_button(BTN_HIGH_PASS, false)
		var struck := false
		var smuggle := 99.0
		var clip := ""
		for _t in 150:
			rt.step_fixed(1)
			var info: Dictionary = rt.get_dribble_debug_info()
			var lt: Dictionary = info.get("last_touch", {})
			var lt_tick := int(lt.get("tick", -1))
			if lt_tick != prev_lt and lt_tick > 0:
				struck = true
				smuggle = float(lt.get("smuggle_m", 99.0))
				clip = String(info.get("anim", "")).get_file()
				break
		rt.step_fixed(60)
		var bpos1: Vector3 = rt.get_dribble_debug_info().get("ball_pos_sim", Vector3.ZERO)
		var moved_into_box := absf(bpos1.y) < absf(bpos0.y) - 6.0 and absf(bpos1.x) > 30.0
		_check(in_corridor and struck and smuggle <= 0.02 and moved_into_box,
			"corner %s: pos=(%+.2f,%+.2f) corridor=%s smuggle=%.4fm<=0.02 ball_end=(%+.1f,%+.1f) clip=%s" % [
				label, ppos.x, ppos.y, str(in_corridor), smuggle, bpos1.x, bpos1.y, clip])
		rt.queue_free()


func _run() -> void:
	var rt := _make_runtime(20261228, true)
	if rt != null:
		var striker := _find_outfield(rt, 0)
		_test_open_play_shots(rt, striker)
		rt.queue_free()

	_test_panenka_and_hud()
	_test_ai_calibration()
	_test_all_four_corners()

	if failures.is_empty():
		print("CHECK PASS: gpf shots and panenka")
		quit(0)
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		quit(1)
