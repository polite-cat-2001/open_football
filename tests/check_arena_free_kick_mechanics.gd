extends SceneTree
# Headless verification for Lab Arena Free-Kick Mechanics:
#   1) Post-release run-up curl (left & right): pressing Shot with neutral stick, releasing Shot,
#      then holding Left/Right during the run-up bends the ball cleanly along a real Magnus arc
#      WITHOUT kicking off in the opposite aim-out direction.
#   2) Stick-down under-wall driven shot (low & full power): holding Down + Shot launches flat
#      along the turf (vz ~ 0) with charge-scaled speed (tap ~21 m/s -> full gauge ~36-37 m/s);
#      the wall jumps on the backswing and the ball zips cleanly UNDER the jumping wall's boots!
#   3) Stick-down latch + run-up curl combo: holding Down during charge then sweeping Left during
#      run-up keeps the thunderous flat under-wall drive while adding lateral turf spin.
# Run: godot --headless --path . -s res://tests/check_arena_free_kick_mechanics.gd

const LAB_SCENE := preload("res://scenes/lab/keeper_v2_lab.tscn")


func _fail(msg: String) -> void:
	push_error("FAIL check_arena_free_kick_mechanics: " + msg)
	quit(1)


func _setup_fk(lab: Node, rt: Node, match_spot: Vector3) -> void:
	lab.reset_arena_run(Vector3(0.0, -21.5, 0.0))
	rt.debug_set_ball(Vector3(match_spot.x, match_spot.y, 0.11), Vector3.ZERO)
	lab.ball_pos = lab._match_pos_to_lab(Vector3(match_spot.x, match_spot.y, 0.11))
	lab.start_arena_free_kick()
	# Ensure keyboard direction override is cleared so direct button inputs work cleanly
	if rt.has_method("set_keyboard_direction_override"):
		rt.set_keyboard_direction_override(false, Vector2.ZERO)


func _run_fk_shot(lab: Node, rt: Node, spot: Vector3, aim_left_ticks: int, hold_down_on_charge: bool, charge_ticks: int, runup_dir_btn: int, runup_ticks: int) -> Dictionary:
	_setup_fk(lab, rt, spot)
	var pre_col_ms := int(rt.get_dribble_debug_info().get("last_body_collision_ms", 0))
	var wall_ids: PackedInt32Array = rt.get_dribble_debug_info().get("wall_player_ids", PackedInt32Array())
	lab._arena_test_direct_cpp_input = true

	# Optional horizontal aim toward wall
	if aim_left_ticks > 0:
		rt.set_button(3, true)
		for _a in aim_left_ticks:
			lab.step_sim(0.01)
		rt.set_button(3, false)

	# Charge shot (optionally holding Down = button 2)
	if hold_down_on_charge:
		rt.set_button(2, true)
	rt.set_button(7, true)
	for _c in charge_ticks:
		lab.step_sim(0.01)
	rt.set_button(7, false)
	if hold_down_on_charge:
		rt.set_button(2, false)

	# Run-up & flight (optionally hold Left=3 or Right=1 AFTER releasing Shot!)
	var launched := false
	var launch_vel := Vector3.ZERO
	var launch_spin_z := 0.0
	var max_z := 0.0
	var goal_y := 0.0
	var goal_speed := 0.0
	var reached_goal := false
	var wall_jumped := false
	var wall_hit := false
	var wall_z_at_pass := -99.0
	var passed_wall := false
	var wall_x := 44.0
	var di0: Dictionary = rt.get_dribble_debug_info()
	if not wall_ids.is_empty():
		var wc: Vector3 = di0.get("wall_center", Vector3(44.0, 0.0, 0.0))
		wall_x = wc.x

	var last_bp := Vector3.ZERO
	for t in 260:
		# Keep keeper far off the goal line during pure trajectory / under-wall physics checks
		lab.motor.pos = Vector3(14.0, lab.GOAL_LINE_Y - 1.0, 0.0)
		lab.motor.vel = Vector3.ZERO
		if runup_dir_btn >= 0:
			rt.set_button(runup_dir_btn, t < runup_ticks and not launched)
		lab.step_sim(0.01)
		var di: Dictionary = rt.get_dribble_debug_info()
		var bv: Vector3 = di.get("ball_vel", Vector3.ZERO)
		var bp: Vector3 = di.get("ball_pos_sim", Vector3.ZERO)
		last_bp = bp
		if not bool(di.get("wall_active", true)):
			wall_jumped = true
		if int(di.get("last_body_collision_ms", 0)) != pre_col_ms:
			wall_hit = true
		if not launched and bv.length() > 3.0:
			launched = true
			launch_vel = bv
			launch_spin_z = float(di.get("ball_spin_z", 0.0))
			if runup_dir_btn >= 0:
				rt.set_button(runup_dir_btn, false)
		if launched:
			if bp.z > max_z:
				max_z = bp.z
			if not passed_wall and bp.x >= wall_x and not wall_ids.is_empty():
				passed_wall = true
				var wp: Dictionary = rt.get_player_pose(int(wall_ids[0]))
				for b in wp.get("bones", []):
					if String(b.get("name", "")) == "player":
						wall_z_at_pass = float((b.get("pos", Vector3.ZERO) as Vector3).z)
						break
			if not reached_goal and bp.x >= 54.8:
				reached_goal = true
				goal_y = bp.y
				goal_speed = bv.length()
				break

	for b in [0, 1, 2, 3, 7]:
		rt.set_button(b, false)
	lab._arena_test_direct_cpp_input = false
	return {
		"launched": launched,
		"launch_vel": launch_vel,
		"launch_spin_z": launch_spin_z,
		"max_z": max_z,
		"reached_goal": reached_goal,
		"goal_y": goal_y,
		"goal_speed": goal_speed,
		"wall_jumped": wall_jumped,
		"wall_hit": wall_hit,
		"wall_z_at_pass": wall_z_at_pass,
		"last_bp": last_bp,
		"outcome": lab.shot_outcome_text,
	}


func _initialize() -> void:
	var lab := LAB_SCENE.instantiate()
	root.add_child(lab)
	await process_frame
	if not lab.initialized:
		_fail("KeeperV2Lab did not initialize")
		return
	lab.step_sim(0.01)
	var rt: Node = lab._arena_runtime
	if rt == null:
		_fail("Arena runtime missing")
		return

	# Keep keeper out of the way in goal-line trajectory checks
	lab.motor.pos = Vector3(12.0, lab.GOAL_LINE_Y - 1.0, 0.0)

	# 1. Straight baseline free kick (22m center, ~44% charge, no curl)
	var spot_22 := Vector3(33.0, 0.0, 0.0)
	var r_straight := _run_fk_shot(lab, rt, spot_22, 0, false, 22, -1, 0)
	if not bool(r_straight["launched"]):
		_fail("Straight FK did not launch")
		return
	print("  ok [Straight 22m]: v0=%s spin_z=%.1f reached=%s goal_y=%+.2fm max_z=%.2fm wall_hit=%s last_bp=%s" % [
		str(r_straight["launch_vel"]), float(r_straight["launch_spin_z"]), str(r_straight["reached_goal"]),
		float(r_straight["goal_y"]), float(r_straight["max_z"]), str(r_straight["wall_hit"]), str(r_straight["last_bp"])
	])

	# 2. Post-release LEFT curl (button 3 held ONLY after releasing Shot, during run-up!)
	var spot_curl := Vector3(33.0, 0.0, 0.0)
	var r_base := _run_fk_shot(lab, rt, spot_curl, 0, false, 34, -1, 0)
	var r_left := _run_fk_shot(lab, rt, spot_curl, 0, false, 34, 3, 55)
	if not bool(r_left["launched"]):
		_fail("Left-curl FK did not launch")
		return
	var lv_left: Vector3 = r_left["launch_vel"]
	var spin_left := float(r_left["launch_spin_z"])
	var gy_left := float(r_left["goal_y"])
	var bend_left := gy_left - float(r_base["goal_y"])
	print("  info [Post-release LEFT curl]: v0=%s spin_z=%+.1f reached=%s goal_y=%+.2fm (base=%+.2fm base_hit=%s, bend=%+.2fm) wall_hit=%s" % [
		str(lv_left), spin_left, str(r_left["reached_goal"]), gy_left, float(r_base["goal_y"]), str(r_base["wall_hit"]), bend_left, str(r_left["wall_hit"])
	])
	if spin_left < 65.0:
		_fail("Expected strong positive spin_z (>65 rad/s) on post-release Left curl, got %.1f" % spin_left)
		return
	if not bool(r_left["reached_goal"]) or bend_left < 1.3:
		_fail("Left curl did not bend left enough at goal line (bend=%+.2fm, reached=%s, expected >+1.3m)" % [bend_left, str(r_left["reached_goal"])])
		return
	print("  ok [Post-release LEFT curl]: clean Magnus arc bend=%+.2fm!" % bend_left)

	# 3. Post-release RIGHT curl (button 1 held ONLY after releasing Shot, during run-up!)
	var r_right := _run_fk_shot(lab, rt, spot_curl, 0, false, 34, 1, 55)
	if not bool(r_right["launched"]):
		_fail("Right-curl FK did not launch")
		return
	var lv_right: Vector3 = r_right["launch_vel"]
	var spin_right := float(r_right["launch_spin_z"])
	var gy_right := float(r_right["goal_y"])
	var bend_right := gy_right - float(r_base["goal_y"])
	print("  info [Post-release RIGHT curl]: v0=%s spin_z=%+.1f reached=%s goal_y=%+.2fm (base=%+.2fm base_hit=%s, bend=%+.2fm) wall_hit=%s" % [
		str(lv_right), spin_right, str(r_right["reached_goal"]), gy_right, float(r_base["goal_y"]), str(r_base["wall_hit"]), bend_right, str(r_right["wall_hit"])
	])
	if spin_right > -65.0:
		_fail("Expected strong negative spin_z (<-65 rad/s) on post-release Right curl, got %.1f" % spin_right)
		return
	if not bool(r_right["reached_goal"]) or bend_right > -1.3:
		_fail("Right curl did not bend right enough at goal line (bend=%+.2fm, reached=%s, expected <-1.3m)" % [bend_right, str(r_right["reached_goal"])])
		return
	print("  ok [Post-release RIGHT curl]: clean Magnus arc bend=%+.2fm!" % bend_right)

	# 4. Stick-Down UNDER-WALL shot at LOW charge (~12%) vs FULL charge (100%) aimed DIRECTLY AT THE WALL!
	var spot_20 := Vector3(35.0, 0.0, 0.0)
	var r_low_soft := _run_fk_shot(lab, rt, spot_20, 14, true, 6, -1, 0)
	var r_low_full := _run_fk_shot(lab, rt, spot_20, 14, true, 55, -1, 0)
	if not bool(r_low_soft["launched"]) or not bool(r_low_full["launched"]):
		_fail("Under-wall low shot did not launch")
		return
	var spd_soft := (r_low_soft["launch_vel"] as Vector3).length()
	var spd_full := (r_low_full["launch_vel"] as Vector3).length()
	var vz_full := (r_low_full["launch_vel"] as Vector3).z
	print("  info [Under-wall SOFT 12%%]: v0=%.1fm/s vz=%.2f max_z=%.2fm wall_jumped=%s wall_hit=%s wall_z=%.3f goal_spd=%.1f" % [
		spd_soft, (r_low_soft["launch_vel"] as Vector3).z, float(r_low_soft["max_z"]),
		str(r_low_soft["wall_jumped"]), str(r_low_soft["wall_hit"]), float(r_low_soft["wall_z_at_pass"]), float(r_low_soft["goal_speed"])
	])
	print("  info [Under-wall FULL 100%%]: v0=%.1fm/s vz=%.2f max_z=%.2fm wall_jumped=%s wall_hit=%s wall_z=%.3f goal_spd=%.1f" % [
		spd_full, vz_full, float(r_low_full["max_z"]),
		str(r_low_full["wall_jumped"]), str(r_low_full["wall_hit"]), float(r_low_full["wall_z_at_pass"]), float(r_low_full["goal_speed"])
	])
	if spd_full < 34.5:
		_fail("Full-charge under-wall shot too weak: %.1f m/s (expected >=34.5 m/s)" % spd_full)
		return
	if spd_full - spd_soft < 10.0:
		_fail("Under-wall speed does not scale with charge bar (soft=%.1f, full=%.1f)" % [spd_soft, spd_full])
		return
	if absf(vz_full) > 0.15 or float(r_low_full["max_z"]) > 0.20:
		_fail("Under-wall shot lifted off turf (vz=%.2f, max_z=%.2fm)" % [vz_full, float(r_low_full["max_z"])])
		return
	if not bool(r_low_full["wall_jumped"]):
		_fail("Wall did not jump on under-wall shot")
		return
	if bool(r_low_full["wall_hit"]):
		_fail("Full-power under-wall shot collided with jumping wall! (wall_z_at_pass=%.3f)" % float(r_low_full["wall_z_at_pass"]))
		return
	if not bool(r_low_full["reached_goal"]) or float(r_low_full["goal_speed"]) < 16.0:
		_fail("Full-power under-wall shot failed to zip cleanly to goal (reached=%s spd=%.1f)" % [str(r_low_full["reached_goal"]), float(r_low_full["goal_speed"])])
		return
	print("  ok [Under-wall FULL 100%%]: thunderous %.1fm/s flat drive zipped UNDER jumping wall (wall_z=%.3f) -> %.1fm/s at goal!" % [
		spd_full, float(r_low_full["wall_z_at_pass"]), float(r_low_full["goal_speed"])
	])

	# 5. Combo: Stick-Down during charge + Left curl during run-up -> flat thunderbolt WITH turf curl!
	var r_combo := _run_fk_shot(lab, rt, spot_20, 14, true, 50, 3, 55)
	if not bool(r_combo["launched"]):
		_fail("Under-wall + curl combo did not launch")
		return
	if float(r_combo["max_z"]) > 0.20 or float(r_combo["launch_spin_z"]) < 45.0 or bool(r_combo["wall_hit"]):
		_fail("Combo failed: max_z=%.2f spin_z=%.1f wall_hit=%s" % [float(r_combo["max_z"]), float(r_combo["launch_spin_z"]), str(r_combo["wall_hit"])])
		return
	print("  ok [Under-wall + Run-up Curl]: v0=%.1fm/s max_z=%.2fm spin_z=%+.1f wall_hit=%s" % [
		(r_combo["launch_vel"] as Vector3).length(), float(r_combo["max_z"]), float(r_combo["launch_spin_z"]), str(r_combo["wall_hit"])
	])

	# 6. Sideways-with-slight-down analog stick (+0.90, -0.45) during charge MUST stay lofted over-wall curl (NEVER low under-wall!)
	_setup_fk(lab, rt, spot_curl)
	lab._arena_test_direct_cpp_input = true
	rt.set_keyboard_direction_override(true, Vector2(0.90, -0.45))
	rt.set_button(7, true)
	for _c in 24:
		lab.step_sim(0.01)
	rt.set_button(7, false)
	var diag_launched := false
	var diag_vz := 0.0
	var diag_spin := 0.0
	for _t in 140:
		lab.motor.pos = Vector3(14.0, lab.GOAL_LINE_Y - 1.0, 0.0)
		lab.step_sim(0.01)
		var di: Dictionary = rt.get_dribble_debug_info()
		var bv: Vector3 = di.get("ball_vel", Vector3.ZERO)
		if bv.length() > 3.0:
			diag_launched = true
			diag_vz = bv.z
			diag_spin = float(di.get("ball_spin_z", 0.0))
			break
	rt.set_keyboard_direction_override(false, Vector2.ZERO)
	lab._arena_test_direct_cpp_input = false
	if not diag_launched or diag_vz < 6.0 or diag_spin > -60.0:
		_fail("Sideways-ish stick (0.90,-0.45) accidentally fired low or lost curl! launched=%s vz=%.2f spin=%.1f" % [str(diag_launched), diag_vz, diag_spin])
		return
	print("  ok [Sideways-ish stick (0.90,-0.45)]: stayed LOFTED over-wall (vz=%.2f m/s) with strong right curl (spin=%.1f)" % [diag_vz, diag_spin])

	# 7. Live Keeper v2 on a 20m free kick:
	#    - Keeper MUST stand in the OPEN (far) side of goal opposite the wall (~1.3..1.7m off-centre).
	#    - A full-power (100%) driven shot UNDER the jumping wall into the near corner MUST SCORE past the live keeper!
	#    - A weak tap (15%) under the wall MUST STILL BE SAVED by the live keeper!
	_setup_fk(lab, rt, spot_20)
	var gk_start_x: float = float(lab.motor.pos.x)
	var wall_c_lab: Vector3 = lab._arena_wall_center_lab
	if gk_start_x * wall_c_lab.x >= 0.0 or absf(gk_start_x) < 0.50:
		_fail("Keeper did not take open-side free-kick stance! gk_x=%+.2f wall_x=%+.2f" % [gk_start_x, wall_c_lab.x])
		return
	lab._arena_test_direct_cpp_input = true
	# Aim directly through the wall toward the near corner (14 ticks Left) and fire FULL power under wall!
	rt.set_button(3, true)
	for _a in 14:
		lab.step_sim(0.01)
	rt.set_button(3, false)
	rt.set_button(2, true)
	rt.set_button(7, true)
	for _c in 55:
		lab.step_sim(0.01)
	rt.set_button(7, false)
	rt.set_button(2, false)
	var full_goal := false
	var full_saved := false
	for _t in 220:
		lab.step_sim(0.01)
		if lab.shot_resolved:
			full_goal = ("ГОЛ" in lab.shot_outcome_text)
			full_saved = ("СЕЙВ" in lab.shot_outcome_text)
			break
	for b in [0, 1, 2, 3, 7]:
		rt.set_button(b, false)
	lab._arena_test_direct_cpp_input = false
	print("  info [Live GK vs FULL under-wall]: gk_start_x=%+.2f wall_x=%+.2f outcome='%s'" % [gk_start_x, wall_c_lab.x, lab.shot_outcome_text])
	if not full_goal or full_saved:
		_fail("Full-power under-wall shot into near corner should score past live keeper! outcome='%s'" % lab.shot_outcome_text)
		return

	# Weak tap under wall (12% charge) -> live keeper should reach & save it!
	_setup_fk(lab, rt, spot_20)
	lab._arena_test_direct_cpp_input = true
	rt.set_button(3, true)
	for _a in 14:
		lab.step_sim(0.01)
	rt.set_button(3, false)
	rt.set_button(2, true)
	rt.set_button(7, true)
	for _c in 6:
		lab.step_sim(0.01)
	rt.set_button(7, false)
	rt.set_button(2, false)
	var weak_saved := false
	for _t in 260:
		lab.step_sim(0.01)
		if lab.shot_resolved:
			weak_saved = ("СЕЙВ" in lab.shot_outcome_text)
			break
	for b in [0, 1, 2, 3, 7]:
		rt.set_button(b, false)
	lab._arena_test_direct_cpp_input = false
	print("  info [Live GK vs SOFT under-wall]: outcome='%s'" % lab.shot_outcome_text)
	if not weak_saved:
		_fail("Weak 12%% under-wall tap should be saved by live keeper! outcome='%s'" % lab.shot_outcome_text)
		return
	print("  ok [Live GK Balance]: open-side stance (gk_x=%+.2f), 100%% under-wall SCORED, 12%% tap SAVED!" % gk_start_x)

	# 8. Live GK vs lofted dipping curled free kick into top corner: keeper MUST actively dive
	#    (NEVER freeze in STAND_WATCH thinking a topspin-dipping strike is going over the bar!).
	_setup_fk(lab, rt, spot_curl)
	lab._arena_test_direct_cpp_input = true
	rt.set_button(7, true)
	for _c in 28:
		lab.step_sim(0.01)
	rt.set_button(7, false)
	var loft_dived := false
	var loft_arch := 0
	for t in 180:
		rt.set_button(3, t < 50)
		lab.step_sim(0.01)
		var arch := int(lab.motor.plan.get("archetype", 0))
		if arch > 0 and arch != 12: # 12 = STAND_WATCH
			loft_dived = true
			loft_arch = arch
		if lab.shot_resolved:
			break
	for b in [0, 1, 2, 3, 7]:
		rt.set_button(b, false)
	lab._arena_test_direct_cpp_input = false
	print("  info [Live GK vs Lofted Curl]: dived=%s arch=%d outcome='%s'" % [str(loft_dived), loft_arch, lab.shot_outcome_text])
	if not loft_dived:
		_fail("Keeper stood watching (STAND_WATCH) on a dipping curled free kick instead of diving!")
		return
	print("  ok [Live GK vs Lofted Curl]: keeper actively read topspin dip & dived (arch=%d, outcome='%s')!" % [loft_arch, lab.shot_outcome_text])

	print("PASS check_arena_free_kick_mechanics")
	quit(0)
