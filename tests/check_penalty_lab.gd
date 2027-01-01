extends SceneTree
# Headless verification for Penalty Shootout Lab (scenes/lab/penalty_lab.tscn) and
# opt-in PenaltyDiveDebugConfig A/B toggles.
# Run: godot --headless --path . -s res://tests/check_penalty_lab.gd


func _fail(msg: String) -> void:
	push_error("FAIL check_penalty_lab: " + msg)
	quit(1)


func _run_zone_sample(lab: Node, preset_id: String, zone_id: int) -> Dictionary:
	lab.apply_preset(preset_id)
	lab._forced_dive_zone = zone_id
	lab._apply_debug_config()
	var rt: Node = lab.runtime
	rt.set_manual_step(true)
	rt.debug_next_shootout_kick()

	# Wait for Aim phase (2)
	var snap: Dictionary = rt.get_snapshot()
	var waited := 0
	while waited < 800 and int(snap.get("shootout_phase", 0)) != 2:
		rt.step_fixed(2)
		waited += 2
		snap = rt.get_snapshot()
	if int(snap.get("shootout_phase", 0)) != 2:
		return {"error": "did not reach AIM"}

	# If it's the human's turn (team 0), briefly press and release shoot so the kick fires.
	if int(snap.get("shootout_taker_team", -1)) == 0:
		rt.set_button(7, true)
		rt.step_fixed(22)
		rt.set_button(7, false)

	# Step until strike (phase 3) and then 100 ticks (1.0 s) of dive
	var info0: Dictionary = rt.get_penalty_dive_debug_info()
	var start_pos: Vector3 = info0.get("keeper_pos", Vector3.ZERO)
	var prev_pos := start_pos
	var strike_seen := false
	var dive_anim := ""
	var peak_total_v := 0.0
	var peak_anim_v := 0.0
	var peak_drive_v := 0.0
	var max_dy := 0.0
	var z_at_200 := 0.0
	var drive_total := 0.0
	var smuggle_m := 0.0
	var post_ticks := 0

	for _t in 500:
		rt.step_fixed(1)
		snap = rt.get_snapshot()
		var info: Dictionary = rt.get_penalty_dive_debug_info()
		var ph := int(snap.get("shootout_phase", 0))
		if not strike_seen and ph == 3:
			strike_seen = true
		if strike_seen:
			post_ticks += 1
			var pos: Vector3 = info.get("keeper_pos", Vector3.ZERO)
			var vy := absf((pos.y - prev_pos.y) * 100.0)
			if vy > peak_total_v: peak_total_v = vy
			var av := absf(float(info.get("anim_lat_speed_mps", 0.0)))
			if av > peak_anim_v: peak_anim_v = av
			var dv := absf(float(info.get("drive_speed_mps", 0.0)))
			if dv > peak_drive_v: peak_drive_v = dv
			var dy := absf(pos.y - start_pos.y)
			if dy > max_dy: max_dy = dy
			if int(info.get("keeper_function", 0)) == 9 and dive_anim.is_empty():
				dive_anim = String(info.get("keeper_anim", "")).get_file()
				smuggle_m = float(info.get("keeper_smuggle_m", 0.0))
			if post_ticks == 20:
				z_at_200 = float(info.get("keeper_root_z", 0.0))
			drive_total = float(info.get("drive_offset_total_m", 0.0))
			if post_ticks >= 95:
				break
			prev_pos = pos
		else:
			start_pos = info.get("keeper_pos", Vector3.ZERO)
			prev_pos = start_pos

	return {
		"anim": dive_anim,
		"peak_total_v": snappedf(peak_total_v, 0.01),
		"peak_anim_v": snappedf(peak_anim_v, 0.01),
		"peak_drive_v": snappedf(peak_drive_v, 0.01),
		"max_dy": snappedf(max_dy, 0.01),
		"drive_total_m": snappedf(drive_total, 0.01),
		"smuggle_m": snappedf(smuggle_m, 0.01),
		"z_at_200": snappedf(z_at_200, 0.01),
	}


func _initialize() -> void:
	var scene := load("res://scenes/lab/penalty_lab.tscn") as PackedScene
	if scene == null:
		_fail("could not load scenes/lab/penalty_lab.tscn")
		return
	var lab := scene.instantiate()
	root.add_child(lab)
	await process_frame

	if not lab.started or lab.runtime == null:
		_fail("PenaltyLab did not start runtime")
		return

	# 1. Verify production defaults are untouched.
	var defs: Dictionary = lab.runtime.get_penalty_dive_debug()
	if not bool(defs.get("allow_mixamo", false)) \
			or bool(defs.get("skip_compact_blocks", true)) \
			or bool(defs.get("best_fit_clip", true)) \
			or bool(defs.get("ignore_forward_penalty_offset", true)) \
			or bool(defs.get("disable_synthetic_smuggle", true)) \
			or int(defs.get("drive_mode", -1)) != 0 \
			or bool(defs.get("stop_drive_on_ground", true)) \
			or bool(defs.get("fix_center_no_air_catch", true)) \
			or bool(defs.get("real_contact_save", true)) \
			or bool(defs.get("penalty_real_ik", true)) \
			or bool(defs.get("foot_save_ik", true)) \
			or bool(defs.get("fix_get_up_after_dive", true)) \
			or int(defs.get("forced_dive_zone", 0)) != -1:
		_fail("default PenaltyDiveDebugConfig mismatch: " + str(defs))
		return
	print("  ok: default PenaltyDiveDebugConfig preserves live behavior")

	# 2. Compare MidL (zone=1), LowL (zone=0), HighL (zone=2) across Current vs Legacy vs Fixed vs Pure!
	for preset in ["current", "legacy", "fixed", "pure"]:
		for z in [[0, "LowL"], [1, "MidL"], [2, "HighL"]]:
			var res := _run_zone_sample(lab, preset, int(z[0]))
			print("  [%s | %-5s] %s" % [preset.rpad(7), z[1], str(res)])
			if res.has("error") or String(res.get("anim", "")).is_empty():
				_fail("preset=%s zone=%s failed: %s" % [preset, z[1], str(res)])
				return

	# 3. Verify Fixed Mixamo eliminates compact-block theft and 8 m/s double-sliding on MidL!
	var fixed_mid := _run_zone_sample(lab, "fixed", 1)
	if String(fixed_mid["anim"]).contains("body_block_compact"):
		_fail("Fixed Mixamo still picked compact block on MidL: " + str(fixed_mid))
		return
	if float(fixed_mid["peak_total_v"]) > 5.8:
		_fail("Fixed Mixamo MidL still double-slides (peak_total_v=%.2f): %s" % [float(fixed_mid["peak_total_v"]), str(fixed_mid)])
		return

	# 4. Verify Pure Anim has zero DrivePenaltyDive offset.
	var pure_low := _run_zone_sample(lab, "pure", 0)
	if float(pure_low["drive_total_m"]) > 0.001:
		_fail("Pure Anim mode still applied DrivePenaltyDive offset: " + str(pure_low))
		return

	# 5. Verify Legacy preset selects only original 090_* clips (no Mixamo).
	var leg_mid := _run_zone_sample(lab, "legacy", 1)
	if String(leg_mid["anim"]).contains("mixamo"):
		_fail("Legacy preset selected a Mixamo clip: " + str(leg_mid))
		return

	# 6. Verify Center + wide shot with fix_center_no_air_catch does NOT trigger air-catch deflect.
	lab.apply_preset("fixed")
	lab._forced_dive_zone = 6
	lab._apply_debug_config()
	var rt_c: Node = lab.runtime
	rt_c.set_manual_step(true)
	var wide_checked := false
	var air_catch_seen := false
	for _attempt in 4:
		rt_c.debug_next_shootout_kick()
		var snap_c: Dictionary = rt_c.get_snapshot()
		var wc := 0
		while wc < 800 and int(snap_c.get("shootout_phase", 0)) != 2:
			rt_c.step_fixed(2)
			wc += 2
			snap_c = rt_c.get_snapshot()
		# Aim wide along the goal line (button 0 = Up / -Y corner) + Shoot (7) when human takes kick.
		if int(snap_c.get("shootout_taker_team", -1)) == 0:
			rt_c.set_button(0, true)
			rt_c.set_button(7, true)
			rt_c.step_fixed(26)
			rt_c.set_button(7, false)
			rt_c.step_fixed(10)
			rt_c.set_button(0, false)
		for _t in 320:
			rt_c.step_fixed(1)
			snap_c = rt_c.get_snapshot()
			if int(snap_c.get("shootout_phase", 0)) == 3:
				var inf_c: Dictionary = rt_c.get_penalty_dive_debug_info()
				var bcross: Vector3 = inf_c.get("ball_cross_pos", Vector3.ZERO)
				if bool(inf_c.get("ball_cross_valid", false)) and absf(bcross.y) > 1.7:
					wide_checked = true
					if int(inf_c.get("keeper_function", 0)) == 9:
						air_catch_seen = true
		if wide_checked:
			break
	if not wide_checked:
		_fail("Center no-air-catch test never produced a wide shot to verify")
		return
	if air_catch_seen:
		_fail("fix_center_no_air_catch still played Deflect animation on wide corner shot")
		return
	print("  ok: Center no-air-catch check (wide_checked=%s, air_catch=%s)" % [str(wide_checked), str(air_catch_seen)])

	# 7. Unit-test KeeperArmIk.solve_live_foot_save() directly on a diving pose with a low trailing ball.
	var ik_script := load("res://scripts/lab/keeper_arm_ik.gd")
	var clip_script := load("res://scripts/lab/gpf_anim_clip.gd")
	var ik: Variant = ik_script.new()
	var test_pose := {}
	for bname in clip_script.BONE_NAMES:
		test_pose[bname] = {"pos": clip_script.BONE_OFFSETS[bname], "rot": Quaternion.IDENTITY}
	test_pose["player"]["pos"] = Vector3(0.0, 0.0, -0.15)
	# Tilt body ~42 deg as if diving right, leaving left leg trailing above turf.
	test_pose["body"]["rot"] = Quaternion(Vector3(0.0, 1.0, 0.0), deg_to_rad(42.0))
	var fk_before: Dictionary = ik_script.compute_fk(test_pose)
	var th_before: Vector3 = (fk_before["left_thigh"] as Transform3D).origin
	var boot_before: Vector3 = (fk_before["left_ankle"] as Transform3D) * Vector3(0.0, -0.06, -0.06)
	var dir_leg := (boot_before - th_before).normalized()
	var target_ball := th_before + (dir_leg * 0.72 + Vector3(-0.34, -0.22, 0.20)).normalized() * 0.85
	target_ball.z = clampf(target_ball.z, 0.18, 0.95)
	var leg_res: Dictionary = ik.solve_live_foot_save(test_pose, 20.0, 20, target_ball)
	if not bool(leg_res.get("active", false)):
		_fail("solve_live_foot_save did not activate for reachable low trailing ball: " + str(leg_res))
		return
	var fk_after: Dictionary = ik_script.compute_fk(leg_res["pose"])
	var side_used := String(leg_res.get("side", "left"))
	var boot_b: Vector3 = (fk_before[side_used + "_ankle"] as Transform3D) * Vector3(0.0, -0.06, -0.06)
	var boot_a: Vector3 = (fk_after[side_used + "_ankle"] as Transform3D) * Vector3(0.0, -0.06, -0.06)
	var kn_a: Vector3 = (fk_after[side_used + "_knee"] as Transform3D).origin
	if (boot_a - target_ball).length() >= (boot_b - target_ball).length() - 0.12:
		_fail("solve_live_foot_save did not move boot closer to ball (before=%.3f, after=%.3f)" % [(boot_b - target_ball).length(), (boot_a - target_ball).length()])
		return
	if kn_a.z < 0.04 or boot_a.z < 0.01:
		_fail("solve_live_foot_save sunk leg below turf (knee.z=%.3f, boot.z=%.3f)" % [kn_a.z, boot_a.z])
		return
	print("  ok: foot_save_ik leg reach (side=%s, dist %.2f -> %.2f m, knee.z=%.2f)" % [
		side_used, (boot_b - target_ball).length(), (boot_a - target_ball).length(), kn_a.z
	])

	# 7b. Verify lay_front dive clips (090_ground_deflect_far / 090_high_deflect_far) transition into
	# 000_stand_up_from_front even when divePending is still active (no RED ALERT -> ResetPosition snap!).
	lab.apply_preset("fixed")
	lab._forced_dive_zone = 2 # HighL -> 090_high_deflect_far (83 frames, ends in lay_front before 1100ms diveUntil_ms)
	lab._apply_debug_config()
	var rt_g: Node = lab.runtime
	rt_g.set_manual_step(true)
	rt_g.debug_next_shootout_kick()
	var snap_g: Dictionary = rt_g.get_snapshot()
	var wg := 0
	while wg < 800 and int(snap_g.get("shootout_phase", 0)) != 2:
		rt_g.step_fixed(2)
		wg += 2
		snap_g = rt_g.get_snapshot()
	if int(snap_g.get("shootout_taker_team", -1)) == 0:
		rt_g.set_button(1, true)
		rt_g.set_button(7, true)
		rt_g.step_fixed(18)
		rt_g.set_button(7, false)
		rt_g.step_fixed(8)
		rt_g.set_button(1, false)
	var saw_lay_dive := false
	var saw_stand_up := false
	var saw_upright_snap := false
	var prev_rz := 0.0
	var prev_g_ph := 0
	for _t in 320:
		rt_g.step_fixed(1)
		snap_g = rt_g.get_snapshot()
		var g_ph := int(snap_g.get("shootout_phase", 0))
		if g_ph == 7 and prev_g_ph >= 3:
			break
		if g_ph >= 3:
			var inf_g: Dictionary = rt_g.get_penalty_dive_debug_info()
			var gan := String(inf_g.get("keeper_anim", "")).get_file()
			var grz := float(inf_g.get("keeper_root_z", 0.0))
			if gan.contains("090_") and gan.contains("deflect_far"):
				saw_lay_dive = true
			if gan.contains("000_stand_up_from_front"):
				saw_stand_up = true
			if saw_lay_dive and (grz - prev_rz) > 0.30:
				saw_upright_snap = true
			prev_rz = grz
		prev_g_ph = g_ph
	if saw_upright_snap:
		_fail("fix_get_up_after_dive still snapped upright after 090_* lay_front dive")
		return
	if not saw_lay_dive or not saw_stand_up:
		_fail("expected 090_* lay_front dive -> 000_stand_up_from_front (lay=%s, stand_up=%s)" % [str(saw_lay_dive), str(saw_stand_up)])
		return
	print("  ok: get-up after dive (lay_dive=%s, stand_up=%s, snap=%s)" % [str(saw_lay_dive), str(saw_stand_up), str(saw_upright_snap)])

	# 8. Verify auto-restart recovers cleanly from game_over / shootout finish.
	lab.runtime.debug_force_game_over()
	lab.runtime.debug_restart_shootout()
	lab.runtime.set_manual_step(true)
	var snap_re: Dictionary = lab.runtime.get_snapshot()
	var w := 0
	while w < 600 and int(snap_re.get("shootout_phase", 0)) != 2:
		lab.runtime.step_fixed(2)
		w += 2
		snap_re = lab.runtime.get_snapshot()
	if bool(snap_re.get("game_over", true)) or int(snap_re.get("shootout_phase", 0)) != 2:
		_fail("debug_restart_shootout failed to restart from game_over: " + str(snap_re))
		return
	print("  ok: shootout restarts cleanly after game_over")

	print("CHECK PASS: penalty_lab")
	quit(0)
