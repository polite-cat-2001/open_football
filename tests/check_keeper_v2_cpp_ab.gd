extends SceneTree

const FIXTURE = preload("res://tests/match_package_fixture.gd")
const KeeperV2Brain = preload("res://scripts/keeper_v2/keeper_v2_brain.gd")

var _failures := 0


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("[PASS] " + msg)
	else:
		printerr("[FAIL] " + msg)
		_failures += 1


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var package := FIXTURE.build("", 7633, 8590, {"duration": 0.0})
	var rt: Node = ClassDB.instantiate("GpfRuntimeNode")
	rt.set("manual_step", true)
	rt.set("human_control", false)
	rt.set("match_duration", 0.0)
	rt.set("seed", 20261231)
	var pkg_ok: bool = bool(rt.set_match_package(package))
	get_root().add_child(rt)
	rt.start_runtime_now()
	var started: bool = pkg_ok and bool(rt.is_runtime_ready())
	_check(started, "runtime started match cleanly with 8 new keeper_v2 clips")
	if not started:
		printerr("last_error: ", rt.get_last_error())
		quit(1)
		return

	# 1) Verify KeeperV2Clips binding against AnimCollection
	var summary: Dictionary = rt.debug_keeper_v2_clips_summary()
	var total: int = int(summary.get("total", 0))
	var resolved: int = int(summary.get("resolved", 0))
	var unresolved: Array = summary.get("unresolved", [])
	_check(bool(summary.get("bound", false)),
		"KeeperV2Clips bound all clips (resolved=%d/%d unresolved=%s)" % [resolved, total, str(unresolved)])
	_check(total >= 28 and resolved == total and unresolved.is_empty(),
		"clip registry >= 28 clips & 0 unresolved (total=%d)" % total)

	var clips: Dictionary = summary.get("clips", {})
	var all_finite := true
	var all_mirror_flags_ok := true
	for cid in clips.keys():
		var rec: Dictionary = clips[cid]
		if int(rec.get("anim_id", -1)) < 0:
			all_finite = false
		if not bool(rec.get("sample_finite", false)):
			all_finite = false
		if bool(rec.get("mirror", false)) != bool(rec.get("is_mirrored_flag", false)):
			all_mirror_flags_ok = false
	_check(all_finite, "all %d clips have valid anim_id >= 0 and finite SamplePoseLocal" % clips.size())
	_check(all_mirror_flags_ok, "all clips match Animation::IsMirrored() flag")

	# Verify mirrored pairs have distinct anim_ids
	for pair in [["sidestep_r", "sidestep_l"], ["dive_low_l", "dive_low_r"], ["dive_mid_r", "dive_mid_l"], ["tip_over", "tip_over_r"]]:
		var a_id: int = int((clips.get(pair[0], {}) as Dictionary).get("anim_id", -1))
		var b_id: int = int((clips.get(pair[1], {}) as Dictionary).get("anim_id", -1))
		_check(a_id >= 0 and b_id >= 0 and a_id != b_id,
			"mirrored pair %s(%d) vs %s(%d) distinct" % [pair[0], a_id, pair[1], b_id])

	for hc in ["run_fwd", "sprint_fwd"]:
		var rec_hc: Dictionary = clips.get(hc, {})
		var id0: int = int(rec_hc.get("anim_id", -1))
		var id1: int = int(rec_hc.get("anim_id_mirror", -1))
		_check(id0 >= 0 and id1 >= 0 and id0 != id1,
			"half_cycle %s resolved both orig(%d) and mirror(%d)" % [hc, id0, id1])

	# 2) 12 deterministic reference shots: C++ KeeperV2Brain vs GDScript KeeperV2Brain
	var cases: Array[Dictionary] = [
		{
			"name": "01_low_straight",
			"gk_pos": Vector3(0.0, -0.95, 0.0), "gk_yaw": 0.0,
			"ball_pos": Vector3(0.15, -16.0, 0.11), "ball_vel": Vector3(0.10, 14.5, 0.0),
			"gk_skill": 0.78,
		},
		{
			"name": "02_high_straight_fast",
			"gk_pos": Vector3(0.0, -1.05, 0.0), "gk_yaw": 0.0,
			"ball_pos": Vector3(0.0, -14.0, 0.35), "ball_vel": Vector3(0.25, 29.0, 4.4),
			"gk_skill": 0.78,
		},
		{
			"name": "03_curled_far_corner",
			"gk_pos": Vector3(0.35, -1.25, 0.0), "gk_yaw": 0.12,
			"ball_pos": Vector3(5.5, -18.5, 0.25), "ball_vel": Vector3(-10.0, 23.5, 5.8),
			"spin_z": 36.0, "topspin": 6.0, "gk_skill": 0.80,
		},
		{
			"name": "04_lob_chip",
			"gk_pos": Vector3(0.0, -2.2, 0.0), "gk_yaw": 0.0,
			"ball_pos": Vector3(0.6, -15.5, 0.15), "ball_vel": Vector3(-0.35, 13.4, 8.6),
			"gk_skill": 0.78,
		},
		{
			"name": "05_fk_over_wall_topspin",
			"gk_pos": Vector3(-0.65, -0.60, 0.0), "gk_yaw": -0.05,
			"ball_pos": Vector3(2.2, -21.5, 0.11), "ball_vel": Vector3(-2.4, 21.8, 7.6),
			"spin_z": -28.0, "topspin": 38.0, "is_free_kick": true, "gk_skill": 0.82,
		},
		{
			"name": "06_fk_under_wall_occlusion",
			"gk_pos": Vector3(-0.65, -0.60, 0.0), "gk_yaw": -0.05,
			"ball_pos": Vector3(2.0, -21.0, 0.11), "ball_vel": Vector3(-0.4, 23.5, 0.25),
			"is_free_kick": true, "gk_skill": 0.82,
			"wall_points": [
				Vector3(1.4, -11.9, 0.0), Vector3(1.85, -11.9, 0.0),
				Vector3(2.3, -11.9, 0.0), Vector3(2.75, -11.9, 0.0),
			],
		},
		{
			"name": "07_high_cross_claim",
			"gk_pos": Vector3(0.0, -1.0, 0.0), "gk_yaw": 0.0,
			"ball_pos": Vector3(14.0, -9.5, 0.25), "ball_vel": Vector3(-11.8, 5.2, 8.2),
			"gk_skill": 0.85,
		},
		{
			"name": "08_1v1_smother",
			"mode": "smother",
			"gk_pos": Vector3(0.2, -4.8, 0.0), "gk_yaw": 0.05,
			"ball_pos": Vector3(-0.35, -6.2, 0.11), "ball_vel": Vector3(0.4, 4.1, 0.0),
			"attacker_vel": Vector3(0.4, 4.1, 0.0), "gk_skill": 0.80,
		},
		{
			"name": "09_penalty_corner_guessed_right",
			"gk_pos": Vector3(0.0, 0.41, 0.0), "gk_yaw": 0.0,
			"ball_pos": Vector3(0.0, -10.45, 0.11), "ball_vel": Vector3(6.8, 24.5, 5.6),
			"is_penalty": true, "forced_penalty_zone": 2, "gk_skill": 0.82,
		},
		{
			"name": "10_penalty_wrong_side",
			"gk_pos": Vector3(0.0, 0.41, 0.0), "gk_yaw": 0.0,
			"ball_pos": Vector3(0.0, -10.45, 0.11), "ball_vel": Vector3(6.5, 25.0, 1.4),
			"is_penalty": true, "forced_penalty_zone": 11, "gk_skill": 0.82,
		},
		{
			"name": "11_penalty_center",
			"gk_pos": Vector3(0.0, 0.41, 0.0), "gk_yaw": 0.0,
			"ball_pos": Vector3(0.0, -10.45, 0.11), "ball_vel": Vector3(0.3, 21.0, 3.0),
			"is_penalty": true, "forced_penalty_zone": 6, "gk_skill": 0.80,
		},
		{
			"name": "12_penalty_panenka_center_runout",
			"gk_pos": Vector3(0.0, 0.41, 0.0), "gk_yaw": 0.0,
			"ball_pos": Vector3(0.0, -10.45, 0.11), "ball_vel": Vector3(0.45, 11.2, 6.2),
			"topspin": -22.0, "is_penalty": true, "forced_penalty_zone": 6, "gk_skill": 0.80,
		},
	]

	var max_pos_err := 0.0
	var max_t_err := 0.0
	var arch_matches := 0

	for c in cases:
		var cname: String = String(c["name"])
		var gk_pos: Vector3 = c["gk_pos"]
		var gk_yaw: float = float(c["gk_yaw"])
		var ball_pos: Vector3 = c["ball_pos"]
		var ball_vel: Vector3 = c["ball_vel"]
		var gk_skill: float = float(c.get("gk_skill", 0.78))

		# Build GDScript cfg matching wall_points -> wall_center + wall_half_width
		var gd_plan: Dictionary
		if String(c.get("mode", "save")) == "smother":
			gd_plan = KeeperV2Brain.plan_1v1_smother(gk_pos, gk_yaw, ball_pos, c["attacker_vel"], gk_skill)
		else:
			var gd_cfg: Dictionary = {
				"gk_skill": gk_skill,
				"is_penalty": bool(c.get("is_penalty", false)),
				"penalty_zone": int(c.get("forced_penalty_zone", -1)),
				"ball_spin_z": float(c.get("spin_z", 0.0)),
				"ball_topspin": float(c.get("topspin", 0.0)),
				"is_free_kick": bool(c.get("is_free_kick", false)),
			}
			if c.has("wall_points"):
				var pts: Array = c["wall_points"]
				var min_x := 1e9
				var max_x := -1e9
				var sum := Vector3.ZERO
				for p in pts:
					var pv: Vector3 = p
					sum += pv
					min_x = minf(min_x, pv.x)
					max_x = maxf(max_x, pv.x)
				gd_cfg["wall_center"] = sum / float(pts.size())
				gd_cfg["wall_half_width"] = maxf(0.45, 0.5 * (max_x - min_x) + 0.28)
			gd_plan = KeeperV2Brain.plan_save(gk_pos, gk_yaw, ball_pos, ball_vel, gd_cfg)

		var cpp_plan: Dictionary = rt.debug_keeper_v2_evaluate(c)

		var gd_valid: bool = bool(gd_plan.get("valid", false))
		var cpp_valid: bool = bool(cpp_plan.get("valid", false))
		var gd_arch: int = int(gd_plan.get("archetype", -1))
		var cpp_arch: int = int(cpp_plan.get("archetype", -2))
		var gd_ip: Vector3 = gd_plan.get("intercept_pos", Vector3.ZERO)
		var cpp_ip: Vector3 = cpp_plan.get("intercept_pos", Vector3.ZERO)
		var gd_t: float = float(gd_plan.get("t_arrival", 0.0))
		var cpp_t: float = float(cpp_plan.get("t_to_impact", 0.0))
		var gd_catch: bool = bool(gd_plan.get("want_catch", false))
		var cpp_catch: bool = bool(cpp_plan.get("want_catch", false))
		var gd_two: bool = bool(gd_plan.get("force_two_hands", false))
		var cpp_two: bool = bool(cpp_plan.get("force_two_hands", false))
		var gd_react: float = float(gd_plan.get("reaction_s", 0.0))
		var cpp_react: float = float(cpp_plan.get("reaction_s", 0.0))
		var gd_clip: String = String(gd_plan.get("clip_id", ""))
		var cpp_clip: String = String(cpp_plan.get("clip_id", ""))

		var d_pos: float = (cpp_ip - gd_ip).length()
		var d_t: float = absf(cpp_t - gd_t)
		var d_react: float = absf(cpp_react - gd_react)
		max_pos_err = maxf(max_pos_err, d_pos)
		max_t_err = maxf(max_t_err, d_t)

		var ok := gd_valid and cpp_valid and (gd_arch == cpp_arch) and (gd_clip == cpp_clip) \
			and (gd_catch == cpp_catch) and (gd_two == cpp_two) \
			and d_pos <= 0.05 and d_t <= 0.02 and d_react <= 0.01
		if gd_arch == cpp_arch:
			arch_matches += 1
		_check(ok, "A/B %s: arch=%d/%d clip=%s/%s catch=%s/%s two=%s/%s d_pos=%.4fm d_t=%.4fs d_react=%.4fs" % [
			cname, cpp_arch, gd_arch, cpp_clip, gd_clip, str(cpp_catch), str(gd_catch),
			str(cpp_two), str(gd_two), d_pos, d_t, d_react
		])

	_check(arch_matches == cases.size(),
		"100%% archetype parity across all %d reference shots (max_pos_err=%.5fm max_t_err=%.5fs)" % [
			cases.size(), max_pos_err, max_t_err
		])

	rt.queue_free()
	if _failures > 0:
		printerr("check_keeper_v2_cpp_ab FAILED with %d failure(s)" % _failures)
		quit(1)
	else:
		print("check_keeper_v2_cpp_ab PASSED")
		quit(0)
