extends SceneTree
# Headless verification of human goalkeeper ball distribution under KeeperV2:
#   1. A (ShortPass) short tap (< 200 ms)  -> charges while held, releases into low grass roll (mixamo_gk_pass_roll)
#   2. A (ShortPass) hold (>= 200 ms)      -> charge bar rises on GK, releases into high overhand throw (mixamo_gk_throw_overhand)
#   3. B (HighPass) hold + release         -> charge bar rises on GK, releases into directed drop-kick / punt (mixamo_gk_drop_kick)
#   4. X (Shot) press                      -> immediate full-power drop-kick / punt straight to center (no charge wait)
#   5. Y (LongPass) press                  -> drops ball to feet, yields KeeperV2 -> Humanoid, keeper dribbles as outfield player
#   6. Held-over Y (KeeperRush) guard      -> holding Y across catch does NOT accidentally drop the ball on entering HOLDING_BALL
#
# Run:  godot --headless --path . -s res://tests/check_gpf_keeper_distribution.gd

const FIXTURE = preload("res://tests/match_package_fixture.gd")

const BTN_UP := 0
const BTN_RIGHT := 1
const BTN_DOWN := 2
const BTN_LEFT := 3
const BTN_LONG_PASS := 4   # Y
const BTN_HIGH_PASS := 5   # B
const BTN_SHORT_PASS := 6  # A
const BTN_SHOT := 7        # X

const GK_STATE_HOLDING_BALL := 7
const GK_STATE_DISTRIBUTE := 10

var _failures: Array[String] = []


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("[PASS] " + msg)
	else:
		printerr("[FAIL] " + msg)
		_failures.append(msg)


func _init() -> void:
	call_deferred("_run")


func _make_runtime(seed_val: int) -> Node:
	var pkg := FIXTURE.build("", 7633, 8590, {"duration": 0.0})
	var rt: Node = ClassDB.instantiate("GpfRuntimeNode")
	rt.set("manual_step", true)
	rt.set("human_control", true)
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
	rt.set_controller_setup([{"side": -1, "kind": "keyboard", "slot": -1}])
	rt.restart_match()
	rt.step_fixed(20)
	return rt


func _find_gk(rt: Node, team_id: int) -> int:
	for entry in rt.get_player_ids():
		if String(entry.get("role", "")) == "goalkeeper" and int(entry.get("team", -1)) == team_id:
			return int(entry.get("id", -1))
	return -1


func _clear_buttons(rt: Node) -> void:
	for b in [BTN_UP, BTN_RIGHT, BTN_DOWN, BTN_LEFT, BTN_LONG_PASS, BTN_HIGH_PASS, BTN_SHORT_PASS, BTN_SHOT]:
		rt.set_button(b, false)


func _find_outfield(rt: Node, team_id: int) -> int:
	for entry in rt.get_player_ids():
		if String(entry.get("role", "")) != "goalkeeper" and int(entry.get("team", -1)) == team_id:
			return int(entry.get("id", -1))
	return -1


func _wait_live_play(rt: Node) -> bool:
	var out0 := _find_outfield(rt, 0)
	if out0 >= 0:
		rt.start_open_play(out0)
	for _i in 200:
		rt.step_fixed(2)
		var s: Dictionary = rt.get_snapshot()
		if bool(s.get("in_play", false)) and not bool(s.get("in_set_piece", true)):
			return true
	return false


func _setup_gk_holding_ball(rt: Node, gk0: int, pre_hold_y: bool = false) -> bool:
	_clear_buttons(rt)
	if pre_hold_y:
		rt.set_button(BTN_LONG_PASS, true)
	rt.debug_set_last_touch_team(1)
	rt.debug_set_ball(Vector3(-44.0, 0.0, 0.25), Vector3(-14.0, 0.0, 2.2))
	var caught := false
	for _i in 220:
		rt.step_fixed(1)
		var s: Dictionary = rt.get_snapshot()
		if int(s.get("ball_retainer", -1)) == gk0:
			caught = true
			var p: Dictionary = rt.get_player_pose(gk0)
			if int(p.get("gk_state", -1)) == GK_STATE_HOLDING_BALL:
				# Step 2 ticks inside HOLDING_BALL so edge detectors settle cleanly
				rt.step_fixed(2)
				return true
	if caught:
		for _j in 180:
			rt.step_fixed(1)
			var p: Dictionary = rt.get_player_pose(gk0)
			if int(p.get("gk_state", -1)) == GK_STATE_HOLDING_BALL:
				rt.step_fixed(2)
				return true
	return false


func _observe_distribution_flight(rt: Node, gk0: int, max_ticks: int = 240) -> Dictionary:
	var saw_distribute := false
	var anims := {}
	var released := false
	var max_z := 0.0
	var max_x_travel := 0.0
	var release_pos := Vector3.ZERO
	var release_vel := Vector3.ZERO
	var post_release_ticks := 0
	for _i in max_ticks:
		rt.step_fixed(1)
		var s: Dictionary = rt.get_snapshot()
		var p: Dictionary = rt.get_player_pose(gk0)
		var st: int = int(p.get("gk_state", -1))
		var anim_name: String = String(p.get("anim", ""))
		if st == GK_STATE_DISTRIBUTE:
			saw_distribute = true
			if not anim_name.is_empty():
				anims[anim_name] = int(anims.get(anim_name, 0)) + 1
		var ret: int = int(s.get("ball_retainer", -1))
		var bpos: Vector3 = s.get("ball_pos", Vector3.ZERO)
		if saw_distribute and not released and ret != gk0:
			released = true
			release_pos = bpos
			release_vel = s.get("ball_vel", Vector3.ZERO)
		if released:
			post_release_ticks += 1
			max_z = maxf(max_z, bpos.z)
			max_x_travel = maxf(max_x_travel, bpos.x - release_pos.x)
			if post_release_ticks >= 90:
				break
	return {
		"saw_distribute": saw_distribute,
		"anims": anims.keys(),
		"released": released,
		"max_z": max_z,
		"max_x_travel": max_x_travel,
		"release_vel": release_vel,
	}


func _has_anim_substr(anim_list: Array, needle: String) -> bool:
	for a in anim_list:
		if String(a).contains(needle):
			return true
	return false


func _run() -> void:
	# --- 1. A (ShortPass) short tap -> low grass roll ---
	print("=== 1. A short tap (< 200ms) -> low grass roll ===")
	var rt := _make_runtime(20270101)
	if rt == null:
		quit(1)
		return
	_wait_live_play(rt)
	var gk0 := _find_gk(rt, 0)
	_check(_setup_gk_holding_ball(rt, gk0), "T1: GK0 caught ball and entered HOLDING_BALL")
	rt.set_button(BTN_RIGHT, true)
	rt.set_button(BTN_SHORT_PASS, true)
	var t1_stayed_holding := true
	var t1_max_charge := 0.0
	for _i in 8: # 80 ms tap
		rt.step_fixed(1)
		var s: Dictionary = rt.get_snapshot()
		var p: Dictionary = rt.get_player_pose(gk0)
		if int(p.get("gk_state", -1)) != GK_STATE_HOLDING_BALL:
			t1_stayed_holding = false
		if int(s.get("charge_player_id", -1)) == gk0:
			t1_max_charge = maxf(t1_max_charge, float(s.get("charge_ratio", 0.0)))
	rt.set_button(BTN_SHORT_PASS, false)
	var res_roll := _observe_distribution_flight(rt, gk0)
	rt.set_button(BTN_RIGHT, false)
	_check(t1_stayed_holding, "T1: A tap waited for button release instead of firing on press")
	_check(t1_max_charge > 0.05 and t1_max_charge < 0.28, "T1: charge_ratio visible during tap (max=%.3f)" % t1_max_charge)
	_check(_has_anim_substr(res_roll["anims"], "pass_roll"),
		"T1: A tap selected low roll anim (anims=%s)" % str(res_roll["anims"]))
	_check(bool(res_roll["released"]) and float(res_roll["max_z"]) < 0.8,
		"T1: A tap rolled ball low along turf (released=%s max_z=%.2fm)" % [str(res_roll["released"]), float(res_roll["max_z"])])
	rt.queue_free()

	# --- 2. A (ShortPass) hold (>= 200ms) -> overhand throw ---
	print("=== 2. A hold (450ms >= 200ms) -> overhand throw ===")
	rt = _make_runtime(20270102)
	_wait_live_play(rt)
	gk0 = _find_gk(rt, 0)
	_check(_setup_gk_holding_ball(rt, gk0), "T2: GK0 caught ball and entered HOLDING_BALL")
	rt.set_button(BTN_RIGHT, true)
	rt.set_button(BTN_SHORT_PASS, true)
	var t2_stayed_holding := true
	var t2_max_charge := 0.0
	for _i in 45: # 450 ms hold
		rt.step_fixed(1)
		var s: Dictionary = rt.get_snapshot()
		var p: Dictionary = rt.get_player_pose(gk0)
		if int(p.get("gk_state", -1)) != GK_STATE_HOLDING_BALL:
			t2_stayed_holding = false
		if int(s.get("charge_player_id", -1)) == gk0:
			t2_max_charge = maxf(t2_max_charge, float(s.get("charge_ratio", 0.0)))
	rt.set_button(BTN_SHORT_PASS, false)
	var res_over := _observe_distribution_flight(rt, gk0)
	rt.set_button(BTN_RIGHT, false)
	_check(t2_stayed_holding, "T2: A hold waited 450ms while charging instead of early-rolling")
	_check(t2_max_charge >= 0.55, "T2: HUD charge_ratio grew on GK0 during hold (max=%.3f)" % t2_max_charge)
	_check(_has_anim_substr(res_over["anims"], "throw_overhand"),
		"T2: A hold selected overhand throw anim (anims=%s)" % str(res_over["anims"]))
	_check(bool(res_over["released"]) and float(res_over["max_z"]) > 1.5,
		"T2: A hold threw ball high overhead (released=%s max_z=%.2fm travel=%.1fm)" % [
			str(res_over["released"]), float(res_over["max_z"]), float(res_over["max_x_travel"])])
	rt.queue_free()

	# --- 3. B (HighPass) hold + release -> charged drop-kick / punt ---
	print("=== 3. B hold (400ms) -> charged drop-kick / punt ===")
	rt = _make_runtime(20270103)
	_wait_live_play(rt)
	gk0 = _find_gk(rt, 0)
	_check(_setup_gk_holding_ball(rt, gk0), "T3: GK0 caught ball and entered HOLDING_BALL")
	rt.set_button(BTN_RIGHT, true)
	rt.set_button(BTN_HIGH_PASS, true)
	var t3_stayed_holding := true
	var t3_max_charge := 0.0
	for _i in 40: # 400 ms hold
		rt.step_fixed(1)
		var s: Dictionary = rt.get_snapshot()
		var p: Dictionary = rt.get_player_pose(gk0)
		if int(p.get("gk_state", -1)) != GK_STATE_HOLDING_BALL:
			t3_stayed_holding = false
		if int(s.get("charge_player_id", -1)) == gk0:
			t3_max_charge = maxf(t3_max_charge, float(s.get("charge_ratio", 0.0)))
	rt.set_button(BTN_HIGH_PASS, false)
	var res_b := _observe_distribution_flight(rt, gk0, 300)
	rt.set_button(BTN_RIGHT, false)
	_check(t3_stayed_holding, "T3: B hold charged cleanly until release")
	_check(t3_max_charge >= 0.45, "T3: HUD charge_ratio grew on GK0 during B hold (max=%.3f)" % t3_max_charge)
	_check(_has_anim_substr(res_b["anims"], "drop_kick"),
		"T3: B selected drop_kick (foot punt) anim (anims=%s)" % str(res_b["anims"]))
	_check(bool(res_b["released"]) and float(res_b["max_z"]) > 2.5,
		"T3: B drop-kick punted ball high (released=%s max_z=%.2fm travel=%.1fm)" % [
			str(res_b["released"]), float(res_b["max_z"]), float(res_b["max_x_travel"])])
	rt.queue_free()

	# --- 4. X (Shot) press -> immediate full-power punt to center ---
	print("=== 4. X press -> immediate full-power drop-kick to center ===")
	rt = _make_runtime(20270104)
	_wait_live_play(rt)
	gk0 = _find_gk(rt, 0)
	_check(_setup_gk_holding_ball(rt, gk0), "T4: GK0 caught ball and entered HOLDING_BALL")
	rt.set_button(BTN_SHOT, true)
	rt.step_fixed(2)
	var st_after_x: int = int(rt.get_player_pose(gk0).get("gk_state", -1))
	rt.set_button(BTN_SHOT, false)
	var res_x := _observe_distribution_flight(rt, gk0, 300)
	_check(st_after_x == GK_STATE_DISTRIBUTE, "T4: X immediately entered DISTRIBUTE without waiting for release (state=%d)" % st_after_x)
	_check(_has_anim_substr(res_x["anims"], "drop_kick"),
		"T4: X selected drop_kick anim (anims=%s)" % str(res_x["anims"]))
	var vel_x: Vector3 = res_x["release_vel"]
	_check(bool(res_x["released"]) and vel_x.x > 22.0 and absf(vel_x.y) < 5.0,
		"T4: X launched full-power punt toward center (vel=%s max_z=%.2fm)" % [str(vel_x), float(res_x["max_z"])])
	rt.queue_free()

	# --- 5. Y (LongPass) press -> drop ball to feet and dribble as outfield player ---
	print("=== 5. Y press -> drop ball to feet & dribble as outfield player ===")
	rt = _make_runtime(20270105)
	_wait_live_play(rt)
	gk0 = _find_gk(rt, 0)
	_check(_setup_gk_holding_ball(rt, gk0), "T5: GK0 caught ball and entered HOLDING_BALL")
	var start_pos: Vector3 = rt.get_player_pose(gk0).get("pos", Vector3.ZERO)
	rt.set_button(BTN_LONG_PASS, true)
	rt.step_fixed(2)
	rt.set_button(BTN_LONG_PASS, false)
	var snap_drop: Dictionary = rt.get_snapshot()
	var pose_drop: Dictionary = rt.get_player_pose(gk0)
	var humans_after_drop: Array = rt.get_human_player_ids()
	_check(int(snap_drop.get("ball_retainer", -1)) == -1, "T5: Y released ball from hands (ball_retainer == -1)")
	_check(not bool(pose_drop.get("gk_v2_active", true)), "T5: Y yielded KeeperV2 -> Humanoid (gk_v2_active == false)")
	_check(gk0 in humans_after_drop, "T5: Human still controls GK0 after dropping ball to feet (humans=%s)" % str(humans_after_drop))
	# Now dribble forward (+X) for 1.2s and confirm GK moves forward with the ball at his feet without re-grabbing it
	rt.set_button(BTN_RIGHT, true)
	var regrabbed := false
	for _d in 120:
		rt.step_fixed(1)
		if int(rt.get_snapshot().get("ball_retainer", -1)) == gk0:
			regrabbed = true
	rt.set_button(BTN_RIGHT, false)
	var end_pos: Vector3 = rt.get_player_pose(gk0).get("pos", Vector3.ZERO)
	var end_ball: Vector3 = rt.get_snapshot().get("ball_pos", Vector3.ZERO)
	_check(not regrabbed, "T5: GK did NOT re-grab ball with hands while dribbling")
	_check(end_pos.x > start_pos.x + 1.5,
		"T5: GK dribbled forward as outfield player (start_x=%.2f -> end_x=%.2f, ball_x=%.2f)" % [start_pos.x, end_pos.x, end_ball.x])
	rt.queue_free()

	# --- 6. Held-over Y (KeeperRush) guard ---
	print("=== 6. Held-over Y (KeeperRush) across catch must NOT drop ball ===")
	rt = _make_runtime(20270106)
	_wait_live_play(rt)
	gk0 = _find_gk(rt, 0)
	_check(_setup_gk_holding_ball(rt, gk0, true), "T6: GK0 caught ball while Y was already held")
	rt.step_fixed(30) # keep holding Y for 300 ms in HOLDING_BALL
	var still_retaining := int(rt.get_snapshot().get("ball_retainer", -1)) == gk0
	var still_holding := int(rt.get_player_pose(gk0).get("gk_state", -1)) == GK_STATE_HOLDING_BALL
	_check(still_retaining and still_holding,
		"T6: Held-over Y did NOT accidentally drop ball (retaining=%s holding=%s)" % [str(still_retaining), str(still_holding)])
	# Release Y, then press Y fresh -> now it MUST drop to feet!
	rt.set_button(BTN_LONG_PASS, false)
	rt.step_fixed(3)
	rt.set_button(BTN_LONG_PASS, true)
	rt.step_fixed(2)
	rt.set_button(BTN_LONG_PASS, false)
	_check(int(rt.get_snapshot().get("ball_retainer", -1)) == -1 and not bool(rt.get_player_pose(gk0).get("gk_v2_active", true)),
		"T6: Fresh Y press after release cleanly drops ball to feet")
	rt.queue_free()

	if _failures.is_empty():
		print("check_gpf_keeper_distribution PASSED")
		quit(0)
	else:
		printerr("check_gpf_keeper_distribution FAILED (%d failures)" % _failures.size())
		for f in _failures:
			printerr("  - " + f)
		quit(1)
