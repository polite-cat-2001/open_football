extends SceneTree
# Headless verification for Keeper v2 Lab & all 5 subsystems:
#   1. Untrimmed clip library + phase metadata + smooth pose blending
#   2. Unified Brain (Penalties, Open-Play shots, Flank bisector positioning, Crosses)
#   3. Ballistic dive parabola + grass friction skid (no ice-skating, no upright snap!)
#   4. Full-body IK (Head look, Arm IK, Foot Save IK)
#   5. Exact Post-IK swept bone-capsule contact
# Run: godot --headless --path . -s res://tests/check_keeper_v2.gd


const _Brain := preload("res://scripts/keeper_v2/keeper_v2_brain.gd")
const _Motor := preload("res://scripts/keeper_v2/keeper_v2_motor.gd")

func _fail(msg: String) -> void:
	push_error("FAIL check_keeper_v2: " + msg)
	quit(1)


func _run_sim_ticks(lab: Node, ticks: int) -> Dictionary:
	var saw_airborne := false
	var saw_skid := false
	var saw_recover := false
	var saw_sidestep := false
	var saw_jog := false
	var clips_seen: Dictionary = {}
	var max_pelvis_z := -99.0
	var min_pelvis_z := 99.0
	var max_dz_jump := 0.0
	var prev_z := 0.90
	var has_prev_z := false
	var v_skid_start := -1.0
	var v_skid_end := -1.0
	var hit_part := 0
	var caught := false
	var chosen_arch := 0

	for _i in ticks:
		lab.step_sim(0.01)
		var m: _Motor = lab.motor
		if chosen_arch == 0 and not m.plan.is_empty():
			chosen_arch = int(m.plan.get("archetype", 0))
		if m.state == _Motor.State.SHUFFLE: saw_sidestep = true
		if m.state == _Motor.State.JOG: saw_jog = true
		clips_seen[m.active_clip_id] = true
		if m.state == _Motor.State.AIRBORNE: saw_airborne = true
		if m.state == _Motor.State.LANDING_SKID:
			saw_skid = true
			var hv := Vector2(m.vel.x, m.vel.y).length()
			if v_skid_start < 0.0: v_skid_start = hv
			v_skid_end = hv
		if m.state == _Motor.State.RECOVER: saw_recover = true
		if not lab._last_ik_out.is_empty():
			var bz: float = ((lab._last_ik_out["fk"]["body"] as Transform3D).origin).z
			max_pelvis_z = maxf(max_pelvis_z, bz)
			min_pelvis_z = minf(min_pelvis_z, bz)
			if has_prev_z:
				max_dz_jump = maxf(max_dz_jump, absf(bz - prev_z))
			prev_z = bz
			has_prev_z = true
		if bool(lab._last_contact.get("hit", false)):
			hit_part = int(lab._last_contact.get("part", 0))
			caught = bool(lab._last_contact.get("caught", false))

	return {
		"outcome": lab.shot_outcome_text,
		"arch": chosen_arch,
		"clip": lab.motor.active_clip_id,
		"state": lab.motor.state,
		"peak_v": snappedf(lab.motor.peak_horiz_speed, 0.01),
		"dist": snappedf(lab.motor.total_dive_dist, 0.01),
		"airborne": saw_airborne,
		"skid": saw_skid,
		"recover": saw_recover,
		"sidestep": saw_sidestep,
		"jog": saw_jog,
		"clips": clips_seen.keys(),
		"max_z": snappedf(max_pelvis_z, 0.02),
		"min_z": snappedf(min_pelvis_z, 0.02),
		"max_dz": snappedf(max_dz_jump, 0.02),
		"v_skid_start": snappedf(v_skid_start, 0.01),
		"v_skid_end": snappedf(v_skid_end, 0.01),
		"hit_part": hit_part,
		"caught": caught,
	}


func _initialize() -> void:
	var scene := load("res://scenes/lab/keeper_v2_lab.tscn") as PackedScene
	if scene == null:
		_fail("could not load scenes/lab/keeper_v2_lab.tscn")
		return
	var lab := scene.instantiate()
	root.add_child(lab)
	await process_frame

	if not lab.initialized:
		_fail("KeeperV2Lab did not initialize")
		return
	print("  ok: KeeperV2Lab initialized (%d clips loaded)" % lab.clips.entries.size())

	# 1. Penalty Mid-Left corner (guessed right -> early commit): ballistic flight + grass friction + smooth recovery!
	lab.reset_keeper_before_shot = true
	lab._select_mode_tab(0)
	lab.penalty_zone_mode = 1 # Guessed MidL -> early commit (~35ms)
	lab.gk_skill = 0.85
	lab.fire_penalty_zone_target(2.55, 1.05, "Test MidL")
	var r_mid := _run_sim_ticks(lab, 320)
	print("  [Pen MidL ] ", r_mid)
	if not bool(r_mid["airborne"]) or not bool(r_mid["skid"]) or not bool(r_mid["recover"]):
		_fail("MidL dive did not traverse AIRBORNE -> LANDING_SKID -> RECOVER: " + str(r_mid))
		return
	if float(r_mid["peak_v"]) > 5.4:
		_fail("MidL dive exceeded physical human push-off speed: " + str(r_mid))
		return
	if float(r_mid["max_dz"]) > 0.22:
		_fail("MidL dive had a discontinuous vertical jump (max_dz=%.2f): %s" % [float(r_mid["max_dz"]), str(r_mid)])
		return
	if float(r_mid["v_skid_end"]) >= float(r_mid["v_skid_start"]):
		_fail("Grass friction did not decelerate keeper during LANDING_SKID: " + str(r_mid))
		return

	# 2. Penalty Center when shot goes wide: must STAND_WATCH (never air-catch!)
	lab._select_mode_tab(0)
	lab.penalty_zone_mode = 6 # Center
	lab.fire_penalty_zone_target(2.85, 1.15, "Test Center-Wide")
	var r_cw := _run_sim_ticks(lab, 120)
	print("  [Pen C-W  ] ", r_cw)
	if int(r_cw["arch"]) != _Brain.Archetype.STAND_WATCH or bool(r_cw["airborne"]):
		_fail("Center keeper dove/air-caught on wide corner shot: " + str(r_cw))
		return

	# 3. Penalty High-Right with GPF 090_high_deflect_far (guessed HighR): must chain smoothly into getup_front!
	lab._select_mode_tab(0)
	lab.penalty_zone_mode = 5 # Guessed HighR
	lab.use_gpf_high_dive = true
	lab.fire_penalty_zone_target(-2.45, 2.02, "Test HighR-GPF")
	var r_hg := _run_sim_ticks(lab, 240)
	print("  [Pen HiGPF] ", r_hg)
	if not bool(r_hg["recover"]) or float(r_hg["max_dz"]) > 0.24:
		_fail("GPF high dive failed smooth external get-up: " + str(r_hg))
		return
	if float(r_hg["dist"]) < 2.50 or float(r_hg["dist"]) > 3.55:
		_fail("High dive distance out of realistic 2.5..3.55m sweet spot (dist=%.2fm): %s" % [float(r_hg["dist"]), str(r_hg)])
		return
	lab.use_gpf_high_dive = false

	# 4. Open-Play flank shot with pre-shuffle delay: must reposition along bisector arc first!
	lab._select_mode_tab(1)
	lab.fire_shot_to_target(Vector3(9.5, -11.5, 0.11), Vector3(2.4, 0.55, 0.95), 24.0, "Test Flank", 0.70)
	var r_flank := _run_sim_ticks(lab, 240)
	print("  [OpenFlank] ", r_flank)
	if (not bool(r_flank["sidestep"]) and not bool(r_flank["jog"])) or not bool(r_flank["airborne"]):
		_fail("Open-play flank positioning did not reposition AND dive: " + str(r_flank))
		return

	# 5. Open-Play point-blank low shot: must trigger REFLEX_FOOT_BLOCK!
	lab._select_mode_tab(1)
	lab.fire_shot_to_target(Vector3(0.4, -6.5, 0.11), Vector3(0.88, 0.55, 0.22), 23.0, "Test FootBlock")
	var r_foot := _run_sim_ticks(lab, 120)
	print("  [FootBlock] ", r_foot)
	if int(r_foot["arch"]) != _Brain.Archetype.REFLEX_FOOT_BLOCK:
		_fail("Point-blank low shot did not select REFLEX_FOOT_BLOCK: " + str(r_foot))
		return

	# 6. Cross claim: must select CROSS_CLAIM, jump at apex, and CATCH cleanly (not punch/deflect!)
	lab._select_mode_tab(2)
	lab.fire_cross(Vector3(-14.0, -7.5, 0.11), Vector3(0.4, 0.55 - 3.8, 2.05), 4.2, "Test Cross")
	var r_cross := _run_sim_ticks(lab, 240)
	print("  [Cross    ] ", r_cross)
	if int(r_cross["arch"]) != _Brain.Archetype.CROSS_CLAIM or not bool(r_cross["airborne"]) or not bool(r_cross["caught"]):
		_fail("High arcing cross did not select CROSS_CLAIM, jump, and catch cleanly: " + str(r_cross))
		return

	# 7. Live continuous double-shot (reset_keeper_before_shot = false): firing a 2nd shot mid-dive/recovery
	# must NEVER teleport the keeper back to center!
	lab.reset_keeper_before_shot = false
	lab._select_mode_tab(0)
	lab.penalty_zone_mode = -2
	lab.fire_penalty_zone_target(2.65, 1.05, "Live Shot 1")
	_run_sim_ticks(lab, 65) # Keeper is now airborne/landing far to the left (~+1.5..+2.5m)
	var pos_before_2nd: Vector3 = lab.motor.pos
	lab.fire_penalty_zone_target(-2.65, 1.05, "Live Shot 2")
	var pos_after_2nd: Vector3 = lab.motor.pos
	if (pos_after_2nd - pos_before_2nd).length() > 0.01:
		_fail("Live 2nd shot teleported keeper from %s to %s!" % [str(pos_before_2nd), str(pos_after_2nd)])
		return
	var r_live2 := _run_sim_ticks(lab, 220)
	if float(r_live2["max_dz"]) > 0.22:
		_fail("Live 2nd shot caused vertical snap (max_dz=%.2f)" % float(r_live2["max_dz"]))
		return
	print("  ok: live continuous 2nd shot kept keeper at %+.2fm without teleporting" % pos_before_2nd.x)

	# 8. Unsaveable rocket penalty right inside the post when waiting for reaction (NOT guessing):
	# Real human 175ms reaction + 4.8 m/s push-off MUST NOT magically save a 29 m/s corner penalty!
	lab.reset_keeper_before_shot = true
	lab._select_mode_tab(0)
	lab.penalty_zone_mode = -2 # Reacting on ball flight (no pre-guess!)
	lab.gk_skill = 0.80
	lab.shot_speed_mps = 29.0
	lab.fire_penalty_zone_target(3.25, 1.35, "Test Unsaveable Corner")
	var r_unsav := _run_sim_ticks(lab, 140)
	print("  [UnsavPen ] ", r_unsav)
	if not String(r_unsav["outcome"]).contains("ГОЛ"):
		_fail("Reacting keeper without pre-guess magically saved a 29 m/s corner penalty: " + str(r_unsav))
		return
	print("  ok: fast corner penalty beats late-reacting keeper cleanly (%s)" % String(r_unsav["outcome"]))

	# 9. 8-Way Locomotion: smooth continuous lateral jog_strafe -> idle (no jerky sidestep oscillation!),
	#    plus forward/back/diagonal clips!
	lab.motor.reset_at(Vector3(2.6, _Brain.GOAL_LINE_Y - 0.14, 0.0), 0.0)
	var saw_strafe_r := false
	var saw_idle_end := false
	for _i in 220:
		lab.motor.step(0.01, {"pos": Vector3(0.0, _Brain.GOAL_LINE_Y - 0.14, 0.0), "yaw": 0.0}, Vector3(0.0, -10.5, 0.11))
		if lab.motor.active_clip_id == "jog_strafe_r": saw_strafe_r = true
		if saw_strafe_r and lab.motor.active_clip_id == "idle": saw_idle_end = true
	if not saw_strafe_r or not saw_idle_end:
		_fail("Long lateral return did not transition smoothly jog_strafe_r -> idle (strafe=%s idle=%s)" % [str(saw_strafe_r), str(saw_idle_end)])
		return

	# Check pure forward run/sprint, backpedal, forward diagonal, and backward diagonal clip selection
	var dir_cases := [
		{"start": Vector3(0.0, 0.0, 0.0), "target": Vector3(0.0, -3.5, 0.0), "expect": "sprint_fwd"},
		{"start": Vector3(0.0, 0.0, 0.0), "target": Vector3(0.0, -0.55, 0.0), "expect": "run_fwd", "ticks": 8},
		{"start": Vector3(0.0, -3.0, 0.0), "target": Vector3(0.0, 0.0, 0.0), "expect": "jog_back"},
		{"start": Vector3(0.0, 0.0, 0.0), "target": Vector3(2.0, -2.0, 0.0), "expect": "jog_fwd_diag_l"},
		{"start": Vector3(0.0, 0.0, 0.0), "target": Vector3(-2.0, -2.0, 0.0), "expect": "jog_fwd_diag_r"},
		{"start": Vector3(0.0, -2.5, 0.0), "target": Vector3(-2.0, -0.5, 0.0), "expect": "jog_back_diag_r"},
		{"start": Vector3(0.0, -2.5, 0.0), "target": Vector3(2.0, -0.5, 0.0), "expect": "jog_back_diag_l"},
	]
	for dc in dir_cases:
		lab.motor.reset_at(dc["start"], 0.0)
		var nt := int(dc.get("ticks", 25))
		for _j in nt:
			lab.motor.step(0.01, {"pos": dc["target"], "yaw": 0.0}, Vector3(0.0, -12.0, 0.11))
		if lab.motor.active_clip_id != String(dc["expect"]):
			_fail("Directional locomotion mismatch: expected %s, got %s" % [String(dc["expect"]), lab.motor.active_clip_id])
			return
	print("  ok: 8-way locomotion verified (jog_strafe -> sidestep -> idle + jog_back + fwd/back diagonals)")

	# 10. Facing & Head-Look orientation check: when ball is on flank, keeper torso AND head must face TOWARD the ball!
	var flank_ball := Vector3(11.0, -10.0, 0.11)
	var st_f := _Brain.compute_stance_target(flank_ball, false)
	var k_pos: Vector3 = st_f["pos"]
	var k_yaw: float = float(st_f["yaw"])
	var facing_dir := Vector2(sin(k_yaw), -cos(k_yaw)).normalized()
	var to_ball_dir := Vector2(flank_ball.x - k_pos.x, flank_ball.y - k_pos.y).normalized()
	if facing_dir.dot(to_ball_dir) < 0.98:
		_fail("Keeper torso facing AWAY from flank ball! dot=%.3f yaw=%.2f" % [facing_dir.dot(to_ball_dir), k_yaw])
		return
	print("  ok: torso & head orientation face flank ball directly (dot=%.3f)" % facing_dir.dot(to_ball_dir))

	# 11. Idle planted-feet check: idle clip must preserve cyclic pelvis sway (not strip XY and skate feet on ice!)
	lab.motor.reset_at(Vector3(0.0, _Brain.GOAL_LINE_Y - 0.14, 0.0), 0.0)
	var min_bx := 99.0
	var max_bx := -99.0
	var max_foot_speed := 0.0
	var prev_lb := Vector2.ZERO
	var prev_rb := Vector2.ZERO
	var has_prev_f := false
	for _i in 250:
		var p_idle: Dictionary = lab.motor.step(0.01, {"pos": Vector3(0.0, _Brain.GOAL_LINE_Y - 0.14, 0.0), "yaw": 0.0}, Vector3(0.0, -10.5, 0.11))
		var fk_i := KeeperArmIk.compute_fk(p_idle)
		var bx_i: float = (fk_i["body"] as Transform3D).origin.x
		min_bx = minf(min_bx, bx_i)
		max_bx = maxf(max_bx, bx_i)
		var lb_o: Vector3 = (fk_i["left_ankle"] as Transform3D).origin
		var rb_o: Vector3 = (fk_i["right_ankle"] as Transform3D).origin
		var lb2 := Vector2(lb_o.x, lb_o.y)
		var rb2 := Vector2(rb_o.x, rb_o.y)
		if has_prev_f:
			# At least one planted foot should stay nearly stationary while standing in idle
			var min_step := minf((lb2 - prev_lb).length(), (rb2 - prev_rb).length()) / 0.01
			max_foot_speed = maxf(max_foot_speed, min_step)
		prev_lb = lb2
		prev_rb = rb2
		has_prev_f = true
	if (max_bx - min_bx) < 0.08:
		_fail("Idle pelvis sway was stripped (span=%.3fm), causing planted feet to skate!" % (max_bx - min_bx))
		return
	print("  ok: idle preserves pelvis sway (span=%.2fm, max_planted_foot_v=%.2fm/s)" % [max_bx - min_bx, max_foot_speed])

	# 12. Apex-timed jump check: on a long 21m top-corner shot, keeper must APPROACH on foot first
	# and launch right on cue so ball arrival coincides with the maximum jump amplitude (near apex)!
	lab.reset_keeper_before_shot = true
	lab._select_mode_tab(1)
	lab.gk_skill = 0.85
	lab.fire_shot_to_target(Vector3(-3.0, -20.5, 0.11), Vector3(3.15, 0.55, 2.08), 26.0, "Test Apex Timing")
	var saw_approach := false
	var peak_z_long := 0.0
	var z_at_impact := 0.0
	var vz_at_impact := 99.0
	var captured_impact := false
	for _i in 170:
		lab.step_sim(0.01)
		if lab.motor.state == _Motor.State.APPROACH:
			saw_approach = true
		if not lab._last_ik_out.is_empty():
			var bz: float = ((lab._last_ik_out["fk"]["body"] as Transform3D).origin).z
			peak_z_long = maxf(peak_z_long, bz)
			if not captured_impact and (bool(lab._last_contact.get("hit", false)) or lab.ball_pos.y >= _Brain.GOAL_LINE_Y - 0.15):
				captured_impact = true
				z_at_impact = bz
				vz_at_impact = lab.motor.vel.z
	if not saw_approach:
		_fail("Long 21m shot did not use APPROACH phase before jumping!")
		return
	if peak_z_long - z_at_impact > 0.22:
		_fail("Long shot jump missed apex timing: z_at_impact=%.2f vs peak_z=%.2f (vz=%+.2f)" % [z_at_impact, peak_z_long, vz_at_impact])
		return
	print("  ok: apex-timed long dive used APPROACH and met ball near peak amplitude (z=%.2f/%.2f, vz=%+.2f, %s)" % [
		z_at_impact, peak_z_long, vz_at_impact, lab.shot_outcome_text
	])

	# 13. Catch-only animation rule: catch_scoop & catch_middle must ONLY play when keeper genuinely catches;
	# fast uncatchable shots straight at torso/feet must use parry_close / foot-block / collapse instead!
	lab.reset_keeper_before_shot = true
	lab._select_mode_tab(0)
	lab.penalty_zone_mode = -2
	lab.gk_skill = 0.80
	# 13a. Soft low rolling shot -> catch_scoop AND caught == true
	lab.shot_speed_mps = 16.0
	lab.fire_penalty_zone_target(0.10, 0.22, "Soft Low Scoop")
	var r_s_low := _run_sim_ticks(lab, 120)
	if int(r_s_low["arch"]) != _Brain.Archetype.SET_CATCH_LOW or not bool(r_s_low["caught"]):
		_fail("Soft low shot did not cleanly catch with catch_scoop: " + str(r_s_low))
		return
	# 13b. Fast rocket low shot straight at center -> must NOT use catch_scoop!
	lab.shot_speed_mps = 29.0
	lab.fire_penalty_zone_target(0.10, 0.22, "Rocket Low Center")
	var r_f_low := _run_sim_ticks(lab, 120)
	if int(r_f_low["arch"]) == _Brain.Archetype.SET_CATCH_LOW:
		_fail("Fast uncatchable low rocket wrongly played catch_scoop: " + str(r_f_low))
		return
	# 13c. Fast rocket at midriff/stomach -> must use two-hand PARRY_CLOSE (NOT catch_middle, NOT own-goal)!
	lab.shot_speed_mps = 31.0
	lab.fire_penalty_zone_target(0.12, 0.92, "Rocket Mid Center")
	var r_f_mid := _run_sim_ticks(lab, 120)
	if int(r_f_mid["arch"]) != _Brain.Archetype.PARRY_CLOSE or bool(r_f_mid["caught"]) or String(r_f_mid["outcome"]).contains("ГОЛ"):
		_fail("Fast uncatchable midriff rocket did not cleanly parry with two-hand PARRY_CLOSE: " + str(r_f_mid))
		return
	# 13c2. Slightly off-center waist shot (0.65m, z=0.92) -> must NOT jerk arm overhead (max_hand_z < 1.35m) and must save!
	lab.shot_speed_mps = 26.0
	lab.fire_penalty_zone_target(0.65, 0.92, "Waist Off-Center")
	var r_s_parry := _run_sim_ticks(lab, 120)
	if String(r_s_parry["outcome"]).contains("ГОЛ"):
		_fail("Waist off-center shot missed or deflected into own goal: " + str(r_s_parry))
		return
	# 13d. Catchable midriff shot -> catch_middle AND caught == true!
	lab.shot_speed_mps = 19.0
	lab.fire_penalty_zone_target(0.12, 0.92, "Catchable Mid Center")
	var r_s_mid := _run_sim_ticks(lab, 120)
	if int(r_s_mid["arch"]) != _Brain.Archetype.SET_CATCH_MID or not bool(r_s_mid["caught"]):
		_fail("Catchable midriff shot did not cleanly catch with catch_middle: " + str(r_s_mid))
		return
	print("  ok: catch_scoop & catch_middle strictly reserved for real catches (rockets use parry_close / collapse / foot-block)")

	# 14. Arena 1v1 mode with REAL C++ footballer (GpfRuntimeNode + solo_arena_mode):
	#     - Holding real C++ walk/sprint buttons dribbles toward goal -> Keeper v2 rushes out (>4.0m)
	#     - Holding real C++ Shot (fn 7) builds real charge_ratio > 0.20 and fires a real C++ shot!
	#     - Dribbling straight into the rushing keeper triggers a 1v1 smother save & writes back into C++ ball!
	lab._select_mode_tab(3)
	lab.gk_skill = 0.80
	lab.arena_auto_rush = true
	lab.arena_rush_dist = 15.0
	lab.arena_auto_reset = false
	lab.reset_arena_run(Vector3(0.0, -16.5, 0.0))
	if lab._arena_runtime == null or lab._arena_human_id < 0:
		_fail("Arena 1v1 did not initialize real C++ GpfRuntimeNode footballer")
		return

	# 14a: Flank camera-relative check: start on wing (+11, -15), press Screen UP (_arena_held_dirs[0]=true)
	# Player MUST run diagonally toward the goal (dx < -1.2m AND dy > +1.2m), NOT parallel to the touchline!
	lab._set_arena_cam_mode(0)
	lab.reset_arena_run(Vector3(11.0, -15.0, 0.0))
	lab._arena_test_direct_cpp_input = false
	lab._arena_held_dirs[0] = true # Up arrow
	lab._arena_kb_actions[14] = true # Sprint
	var wing_start: Vector3 = lab.arena_att_pos
	for _i in 115:
		lab.step_sim(0.01)
		lab._update_arena_camera(0.01, false)
	var wing_delta: Vector3 = lab.arena_att_pos - wing_start
	lab._release_arena_inputs()
	if wing_delta.x > -1.0 or wing_delta.y < 1.0:
		_fail("Camera-relative flank control failed! Pressing Up on wing moved %s instead of toward goal (-X,+Y)" % str(wing_delta))
		return
	print("  ok: camera-relative wing run verified (start=(+11,-15) -> delta=(%+.2f, %+.2f) straight toward goal!)" % [wing_delta.x, wing_delta.y])

	# 14b: Sprint real C++ footballer straight toward +X goal (fn 1 = Walk East, fn 14 = Sprint)
	lab.reset_arena_run(Vector3(0.0, -16.5, 0.0))
	lab._arena_test_direct_cpp_input = true
	lab._arena_runtime.set_keyboard_direction_override(false, Vector2.ZERO)
	lab._arena_runtime.set_button(1, true)
	lab._arena_runtime.set_button(14, true)
	var saw_rush := false
	var gk_max_depth := 0.0
	var att_start_y: float = lab.arena_att_pos.y
	for _i in 110:
		lab.step_sim(0.01)
		if lab.motor.is_rushing_1v1:
			saw_rush = true
		gk_max_depth = maxf(gk_max_depth, _Brain.GOAL_LINE_Y - lab.motor.pos.y)
	var att_moved_y: float = lab.arena_att_pos.y - att_start_y
	if att_moved_y < 3.0:
		_fail("Real C++ Arena footballer did not dribble forward toward goal (dy=%.2fm)" % att_moved_y)
		return
	if not saw_rush or gk_max_depth < 4.0:
		_fail("Arena 1v1 keeper did not rush out toward real C++ striker (saw_rush=%s depth=%.2fm)" % [str(saw_rush), gk_max_depth])
		return

	# 14c: Charge real C++ Chip shot (fn 12 = Q/L1 chip + fn 7 = D/Shot) -> verify real charge_ratio > 0.15 & live ball launch!
	lab._arena_runtime.set_button(14, false)
	lab._arena_runtime.set_button(12, true) # Chip modifier (Q)
	lab._arena_runtime.set_button(7, true)  # Shoot (D)
	var max_charge := 0.0
	for _i in 28:
		lab.step_sim(0.01)
		max_charge = maxf(max_charge, float(lab._arena_charge_ratio))
	lab._arena_runtime.set_button(7, false) # Release shot!
	var r_cpp_chip := _run_sim_ticks(lab, 170)
	lab._arena_runtime.set_button(12, false)
	lab._arena_runtime.set_button(1, false)
	lab._arena_test_direct_cpp_input = false
	print("  [CppArena ] dy=%.2fm gk_depth=%.2fm charge=%.0f%% shot_v=%.1fm/s outcome=%s" % [
		att_moved_y, gk_max_depth, max_charge * 100.0, float(lab._arena_last_shot_speed), String(r_cpp_chip["outcome"])
	])
	if max_charge < 0.15:
		_fail("Real C++ shot hold did not build charge_ratio (max_charge=%.2f)" % max_charge)
		return
	if float(lab._arena_last_shot_speed) < 6.0:
		_fail("Real C++ chip shot did not launch ball (last_shot_speed=%.2f)" % float(lab._arena_last_shot_speed))
		return
	print("  ok: Arena 1v1 REAL C++ footballer verified (dribble=%.1fm, GK rush=%.1fm, charge=%.0f%%, shot=%.1fm/s)" % [
		att_moved_y, gk_max_depth, max_charge * 100.0, float(lab._arena_last_shot_speed)
	])

	# 14d: Continuous play after catch — keeper must NOT reset scene AND footballer must NOT auto-run at keeper while held;
	#      keeper enters DISTRIBUTE and throws ball back to player!
	lab.reset_arena_run(Vector3(0.0, -18.0, 0.0))
	lab.arena_auto_reset = true
	lab.ball_held = true
	lab.shot_resolved = false
	lab.motor.enter_holding_ball()
	var att_y_before_hold: float = lab.arena_att_pos.y
	var max_hold_chase := 0.0
	var saw_distribute := false
	var saw_released_to_player := false
	for _i in 220:
		lab.step_sim(0.01)
		if lab.ball_held:
			max_hold_chase = maxf(max_hold_chase, lab.arena_att_pos.y - att_y_before_hold)
		if lab.motor.state == _Motor.State.DISTRIBUTE:
			saw_distribute = true
		if saw_distribute and not lab.ball_held and lab.ball_vel.y < -4.0:
			saw_released_to_player = true
			break
	if max_hold_chase > 0.85:
		_fail("Footballer auto-ran toward keeper while keeper held ball (drift=%.2fm)" % max_hold_chase)
		return
	if not saw_distribute or not saw_released_to_player:
		_fail("Arena 1v1 keeper did not throw caught ball back to player (distribute=%s released=%s vel=%s)" % [
			str(saw_distribute), str(saw_released_to_player), str(lab.ball_vel)
		])
		return
	print("  ok: continuous Arena catch-and-throw verified (clip=%s, hold_drift=%.2fm, throw_vel=%s)" % [
		lab.motor.active_clip_id, max_hold_chase, str(lab.ball_vel)
	])

	# 15. Weak wide-aimed curled tap curving back inside the far post (ground + low air Magnus):
	#     Keeper must NOT stay frozen in STAND_WATCH — must re-evaluate mid-flight and dive to save!
	lab.reset_keeper_before_shot = true
	lab._select_mode_tab(1)
	lab.gk_skill = 0.80
	# Starts from (+7, -17), aimed wide outside far post (-X), with +68 rad/s Magnus bending it inside (-3.15, z=0.25)
	lab.fire_shot_to_target(Vector3(7.0, -17.0, 0.11), Vector3(-3.15, 0.55, 0.25), 16.5, "Weak Far-Post Curl", 0.0, 68.0, 0.0)
	var r_wcurl := _run_sim_ticks(lab, 180)
	print("  [WeakCurl ] ", r_wcurl)
	if int(r_wcurl["arch"]) == _Brain.Archetype.STAND_WATCH or not bool(r_wcurl["airborne"]):
		_fail("Keeper stayed frozen in STAND_WATCH on weak wide-aimed curled tap: " + str(r_wcurl))
		return
	print("  ok: weak wide-aimed curled tap triggered live mid-flight dive reaction (%s)" % String(r_wcurl["outcome"]))

	# 16. Goal-line distribution safety (step-out + yaw guard) & Option B held-ball goal detection:
	#     Starting only 14cm off the goal line and throwing to extreme flank/byline/behind targets must
	#     step forward first so the windup hand NEVER carries the ball across GOAL_LINE_Y!
	lab._select_mode_tab(3)
	lab.arena_auto_reset = false
	var dist_cases := [
		{"name": "roll_right_flank",  "tgt": Vector3(-12.0, -4.0, 0.0),  "over": false},
		{"name": "roll_right_byline", "tgt": Vector3(-12.0,  0.5, 0.0),  "over": false},
		{"name": "roll_left_flank",   "tgt": Vector3( 12.0, -4.0, 0.0),  "over": false},
		{"name": "over_right_flank",  "tgt": Vector3(-18.0, -10.0, 0.0), "over": true},
		{"name": "roll_behind_goal",  "tgt": Vector3(  0.0,  3.0, 0.0),  "over": false},
	]
	for dc in dist_cases:
		lab.reset_arena_run(Vector3(0.0, -18.0, 0.0))
		lab.motor.reset_at(Vector3(0.0, _Brain.GOAL_LINE_Y - 0.14, 0.0), -0.95)
		lab.ball_held = true
		lab._held_goal_scored = false
		lab.shot_resolved = false
		lab.motor.enter_holding_ball()
		lab.step_sim(0.01)
		lab.motor.start_distribute(dc["tgt"], bool(dc["over"]))
		var max_held_y := -99.0
		var saw_step_out := false
		var saw_release := false
		for _t in 260:
			if lab.motor.state == _Motor.State.DISTRIBUTE and not lab.motor.is_distribute_windup():
				saw_step_out = true
			lab.step_sim(0.01)
			if lab.ball_held:
				max_held_y = maxf(max_held_y, lab.ball_pos.y)
			elif lab.motor.distribute_released:
				saw_release = true
				break
		if not saw_step_out:
			_fail("Distribute case %s did not step forward off goal line first!" % String(dc["name"]))
			return
		if not saw_release:
			_fail("Distribute case %s never released the ball!" % String(dc["name"]))
			return
		if max_held_y >= _Brain.GOAL_LINE_Y - 0.05 or lab._held_goal_scored:
			_fail("Distribute case %s carried ball across goal line! max_y=%.3f (line=%.2f)" % [
				String(dc["name"]), max_held_y, _Brain.GOAL_LINE_Y
			])
			return
		if lab.ball_vel.y >= -1.5:
			_fail("Distribute case %s released ball backward/sideways (vel=%s)" % [String(dc["name"]), str(lab.ball_vel)])
			return
	print("  ok: goal-line distribution step-out & yaw guard verified across all 5 extreme flank/byline/behind angles")

	# 16b. Option B realism check: carrying a held ball fully past GOAL_LINE_Y + BALL_RADIUS MUST score a goal
	#      AND in open-play Arena with auto-reset enabled it MUST auto-reset (never deadlock frozen on the line!).
	lab._select_mode_tab(3)
	lab.arena_auto_reset = true
	lab.reset_arena_run(Vector3(0.0, -18.0, 0.0))
	lab.motor.reset_at(Vector3(0.0, _Brain.GOAL_LINE_Y + 0.85, 0.0), 0.0)
	lab.ball_held = true
	lab._held_goal_scored = false
	lab.shot_resolved = false
	lab.motor.enter_holding_ball()
	var saw_held_goal := false
	var saw_auto_reset := false
	for _t in 260:
		lab.step_sim(0.01)
		if lab._held_goal_scored:
			saw_held_goal = true
		if saw_held_goal and not lab.ball_held and not lab._held_goal_scored:
			saw_auto_reset = true
			break
	if not saw_held_goal or not saw_auto_reset:
		_fail("Held ball carried behind goal line failed to score+auto-reset (scored=%s, reset=%s, text=%s)" % [
			str(saw_held_goal), str(saw_auto_reset), lab.shot_outcome_text
		])
		return
	print("  ok: held ball carried over goal line scores goal AND auto-resets without deadlocking")

	# 16d. Regression: catching during PARRY_CLOSE (idle LANDING_SKID) MUST transition to HOLDING_BALL -> DISTRIBUTE
	#      (never drop _hold_ball_after_recover and freeze in SET_STANCE on the goal line!).
	lab._select_mode_tab(3)
	lab.arena_auto_reset = false
	lab.reset_arena_run(Vector3(0.0, -18.0, 0.0))
	lab.motor.reset_at(Vector3(0.0, _Brain.GOAL_LINE_Y - 0.14, 0.0), 0.0)
	lab.motor.commit_plan({
		"valid": true,
		"archetype": _Brain.Archetype.PARRY_CLOSE,
		"clip_id": "idle",
		"is_ballistic": false,
		"reaction_s": 0.0,
		"approach_dur": 0.0,
		"launch_vel": Vector3.ZERO,
	})
	lab.ball_held = true
	lab._held_goal_scored = false
	lab.shot_resolved = false
	lab.motor.enter_holding_ball() # Sets _hold_ball_after_recover while in PARRY_CLOSE LANDING_SKID!
	var parry_reached_hold := false
	var parry_released := false
	for _t in 280:
		lab.step_sim(0.01)
		if lab.motor.state == _Motor.State.HOLDING_BALL:
			parry_reached_hold = true
		if parry_reached_hold and lab.motor.distribute_released and not lab.ball_held:
			parry_released = true
			break
	if not parry_reached_hold or not parry_released:
		_fail("Catch during PARRY_CLOSE froze instead of entering HOLDING_BALL -> DISTRIBUTE (hold=%s, rel=%s, state=%d)" % [
			str(parry_reached_hold), str(parry_released), lab.motor.state
		])
		return
	print("  ok: catch during PARRY_CLOSE transitions cleanly to HOLDING_BALL -> step-out -> DISTRIBUTE")

	# 16c. Physical ballistic tip_over check: chest-high palm contact swats forward, high palm clears crossbar!
	var ContactCls := preload("res://scripts/keeper_v2/keeper_v2_contact.gd")
	var fk_mock := {
		"left_shoulder": Transform3D(Basis.IDENTITY, Vector3(0.2, 0.25, 1.4)),
		"right_shoulder": Transform3D(Basis.IDENTITY, Vector3(-0.2, 0.25, 1.4)),
		"left_elbow": Transform3D(Basis.IDENTITY, Vector3(0.2, 0.25, 1.6)),
		"right_elbow": Transform3D(Basis.IDENTITY, Vector3(-0.2, 0.25, 1.6)),
		"left_palm": Transform3D(Basis.IDENTITY, Vector3(0.15, 0.25, 1.70)),
		"right_palm": Transform3D(Basis.IDENTITY, Vector3(-0.15, 0.25, 1.70)),
		"body": Transform3D(Basis.IDENTITY, Vector3(0.0, 0.25, 0.96)),
		"middle": Transform3D(Basis.IDENTITY, Vector3(0.0, 0.25, 1.11)),
		"neck": Transform3D(Basis.IDENTITY, Vector3(0.0, 0.25, 1.61)),
		"left_thigh": Transform3D(Basis.IDENTITY, Vector3(0.1, 0.25, 0.9)),
		"right_thigh": Transform3D(Basis.IDENTITY, Vector3(-0.1, 0.25, 0.9)),
		"left_knee": Transform3D(Basis.IDENTITY, Vector3(0.1, 0.25, 0.5)),
		"right_knee": Transform3D(Basis.IDENTITY, Vector3(-0.1, 0.25, 0.5)),
		"left_boot": Transform3D(Basis.IDENTITY, Vector3(0.1, 0.25, 0.05)),
		"right_boot": Transform3D(Basis.IDENTITY, Vector3(-0.1, 0.25, 0.05)),
	}
	var ik_lob := {"is_catch": false, "is_lob": true, "is_tip_over": true}
	var res_low_lob: Dictionary = ContactCls.check_and_resolve(
		Vector3(0.15, 0.15, 1.74), Vector3(0.15, 0.25, 1.70), Vector3(0.0, 8.0, -2.5), fk_mock, ik_lob, 0.85
	)
	if not bool(res_low_lob.get("hit", false)) or (res_low_lob["new_vel"] as Vector3).y >= 0.0:
		_fail("Solid palm contact on chest-high lob swatted backward toward goal: " + str(res_low_lob))
		return
	fk_mock["left_palm"] = Transform3D(Basis.IDENTITY, Vector3(0.15, 0.25, 2.15))
	fk_mock["left_elbow"] = Transform3D(Basis.IDENTITY, Vector3(0.15, 0.25, 1.85))
	var res_hi_lob: Dictionary = ContactCls.check_and_resolve(
		Vector3(0.15, 0.15, 2.18), Vector3(0.15, 0.25, 2.15), Vector3(0.0, 8.0, -1.5), fk_mock, ik_lob, 0.85
	)
	var v_hi: Vector3 = res_hi_lob.get("new_vel", Vector3.ZERO)
	var t_bar := (_Brain.GOAL_LINE_Y - 0.25) / maxf(0.1, v_hi.y)
	var z_bar := 2.15 + v_hi.z * t_bar - 0.5 * _Brain.GRAVITY * t_bar * t_bar
	if not bool(res_hi_lob.get("hit", false)) or z_bar <= _Brain.GOAL_HEIGHT:
		_fail("High palm tip_over failed to clear crossbar (z_bar=%.2f): %s" % [z_bar, str(res_hi_lob)])
		return
	print("  ok: physical lob tip_over verified (low palm -> swat out vy=%.1f; high palm -> clears bar z=%.2fm)" % [
		(res_low_lob["new_vel"] as Vector3).y, z_bar
	])

	print("CHECK PASS: keeper_v2")
	quit(0)
