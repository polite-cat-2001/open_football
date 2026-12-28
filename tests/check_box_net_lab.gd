extends SceneTree
# Headless verification for the two-way coupled European-box goal net (BoxNetSim)
# and the deterministic 100 Hz replay point-cache scrubber in keeper_v2_lab.

const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")
const LAB_SCENE := preload("res://scenes/lab/keeper_v2_lab.tscn")

var failures: Array[String] = []
var runtime: Node = null


func _init() -> void:
	call_deferred("_run_all")


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		failures.append(msg)
		print("  FAIL: ", msg)


func _panel_max_disp(cur: PackedVector3Array, eq: PackedVector3Array, start_idx: int, count: int) -> float:
	var m := 0.0
	var end_idx := mini(cur.size(), mini(eq.size(), start_idx + count))
	for i in range(start_idx, end_idx):
		m = maxf(m, cur[i].distance_to(eq[i]))
	return m


func _run_all() -> void:
	# Use ONE single LAB_SCENE instance (which owns GpfRuntimeNode) so gpf_core's process-wide
	# Scene3D singleton is never torn down and recreated mid-test.
	var lab: Node = LAB_SCENE.instantiate()
	get_root().add_child(lab)
	await process_frame
	_check(bool(lab.get("initialized")), "keeper_v2_lab initialized cleanly")
	runtime = lab.get("_arena_runtime")
	if runtime == null or not runtime.is_runtime_ready():
		print("CHECK FAIL: lab arena runtime not ready")
		quit(1)
		return

	runtime.set_lab_net_enabled(true)
	runtime.set_lab_net_capsules([])

	var layout: Dictionary = runtime.get_lab_net_layout()
	var w_div := int(layout.get("width", 0))
	var h_div := int(layout.get("height", 0))
	var d_div := int(layout.get("depth", 0))
	_check(w_div == 42 and h_div == 14 and d_div == 14, "box net layout is 42x14x14")

	var back_n := (w_div + 1) * (h_div + 1)
	var top_n := (w_div + 1) * (d_div + 1)
	var side_n := (d_div + 1) * (h_div + 1)
	var left_start := back_n + top_n
	var right_start := left_start + side_n

	var eq_mesh: Dictionary = runtime.get_lab_net_mesh()
	var eq_pts: PackedVector3Array = eq_mesh.get("positions", PackedVector3Array())
	var eq_sag := float(eq_mesh.get("headline_sag", 99.0))
	print("  [diag] equilibrium headline sag = %.1f cm (verts=%d)" % [eq_sag * 100.0, eq_pts.size()])
	_check(eq_sag >= 0.01 and eq_sag <= 0.16, "rest headline sag is crisp and realistic (%.1f cm)" % (eq_sag * 100.0))

	# 1. Center back-net 28 m/s thunderbolt
	runtime.reset_lab_net()
	runtime.debug_set_ball(Vector3(54.5, 0.0, 1.25), Vector3(28.0, 0.0, 0.0))
	var peak_pocket := 0.0
	var max_ball_x := 0.0
	var min_ball_vx_after_hit := 0.0
	var hit_seen := false
	var side_wave_peak := 0.0
	var late_wave_disp := 0.0
	var hit_x := 0.0
	var final_x := 0.0
	for tick in 260:
		runtime.step_fixed(1)
		var info: Dictionary = runtime.get_dribble_debug_info()
		var bp: Vector3 = info.get("ball_pos_sim", Vector3.ZERO)
		var bv: Vector3 = info.get("ball_vel", Vector3.ZERO)
		var mesh: Dictionary = runtime.get_lab_net_mesh()
		var pts: PackedVector3Array = mesh.get("positions", PackedVector3Array())
		var md := float(mesh.get("max_disp", 0.0))
		peak_pocket = maxf(peak_pocket, md)
		max_ball_x = maxf(max_ball_x, bp.x)
		if bp.x > 57.3 and not hit_seen:
			hit_seen = true
			hit_x = bp.x
		if hit_seen and bv.x < min_ball_vx_after_hit:
			min_ball_vx_after_hit = bv.x
		var sd := maxf(_panel_max_disp(pts, eq_pts, left_start, side_n),
				_panel_max_disp(pts, eq_pts, right_start, side_n))
		side_wave_peak = maxf(side_wave_peak, sd)
		if tick == 90:
			late_wave_disp = md
		final_x = bp.x
	var roll_back := hit_x - final_x
	print("  [diag] CENTER 28 m/s: pocket=%.1f cm, maxBallDepth=%.2f m, reboundVx=%.2f m/s, rollBack=%.2f m, sideWave=%.1f cm, wave@0.9s=%.1f cm" % [
		peak_pocket * 100.0, max_ball_x - 55.0, -min_ball_vx_after_hit, roll_back, side_wave_peak * 100.0, late_wave_disp * 100.0
	])
	_check(peak_pocket >= 0.30 and peak_pocket <= 0.95, "center shot creates deep realistic pocket (%.1f cm)" % (peak_pocket * 100.0))
	_check(max_ball_x <= 55.0 + 2.55 + 0.95, "center shot does not tunnel through back net")
	_check(-min_ball_vx_after_hit >= 1.5 and -min_ball_vx_after_hit <= 8.5, "physical recoil speed without trampoline or dead stop (%.2f m/s)" % (-min_ball_vx_after_hit))
	_check(roll_back >= 1.0, "ball keeps rolling physically after hitting back net (%.2f m)" % roll_back)
	_check(side_wave_peak >= 0.04, "center shot transmits visible wave into side panels (%.1f cm)" % (side_wave_peak * 100.0))

	# 2. Oblique side-net inside shot -> slides along side net into corner & launches waves across back panel
	runtime.reset_lab_net()
	runtime.debug_set_ball(Vector3(54.8, 1.4, 1.15), Vector3(20.0, 14.0, 0.5))
	var side_back_wave := 0.0
	var side_opp_wave := 0.0
	var side_max_y := 0.0
	var side_roll_pos0 := Vector3.ZERO
	var side_roll_pos1 := Vector3.ZERO
	for tick in 240:
		runtime.step_fixed(1)
		var info: Dictionary = runtime.get_dribble_debug_info()
		var bp: Vector3 = info.get("ball_pos_sim", Vector3.ZERO)
		side_max_y = maxf(side_max_y, bp.y)
		var mesh: Dictionary = runtime.get_lab_net_mesh()
		var pts: PackedVector3Array = mesh.get("positions", PackedVector3Array())
		side_back_wave = maxf(side_back_wave, _panel_max_disp(pts, eq_pts, 0, back_n))
		side_opp_wave = maxf(side_opp_wave, _panel_max_disp(pts, eq_pts, left_start, side_n))
		if tick == 45:
			side_roll_pos0 = bp
		if tick == 200:
			side_roll_pos1 = bp
	var side_roll_dist := Vector2(side_roll_pos1.x - side_roll_pos0.x, side_roll_pos1.y - side_roll_pos0.y).length()
	print("  [diag] SIDE-NET oblique: maxY=%.2f m, backWave=%.1f cm, oppSideWave=%.1f cm, postHitRoll=%.2f m" % [
		side_max_y, side_back_wave * 100.0, side_opp_wave * 100.0, side_roll_dist
	])
	_check(side_max_y < 4.45, "oblique side-net shot stays contained by right net")
	_check(side_back_wave >= 0.12, "side-net hit propagates strong wave into back panel (%.1f cm)" % (side_back_wave * 100.0))
	_check(side_roll_dist >= 0.85, "ball slides & rolls physically after corner hit instead of dying dead (%.2f m)" % side_roll_dist)

	# 3. Top-corner ("девятка") shot -> no headline collapse
	runtime.reset_lab_net()
	runtime.debug_set_ball(Vector3(54.5, 2.75, 2.05), Vector3(26.0, 2.5, 0.8))
	var max_hl_sag := 0.0
	var top_pocket := 0.0
	for tick in 180:
		runtime.step_fixed(1)
		var mesh: Dictionary = runtime.get_lab_net_mesh()
		max_hl_sag = maxf(max_hl_sag, float(mesh.get("headline_sag", 0.0)))
		top_pocket = maxf(top_pocket, float(mesh.get("max_disp", 0.0)))
	print("  [diag] TOP-CORNER: pocket=%.1f cm, peakCenterHeadlineSag=%.1f cm" % [top_pocket * 100.0, max_hl_sag * 100.0])
	_check(top_pocket >= 0.22, "top-corner shot creates clear pocket (%.1f cm)" % (top_pocket * 100.0))
	_check(max_hl_sag <= 0.38, "top-corner shot does not collapse rear headline (%.1f cm)" % (max_hl_sag * 100.0))

	# 4. Outside side-net hit -> never tunnels inside, visibly ripples net
	runtime.reset_lab_net()
	runtime.debug_set_ball(Vector3(56.2, 4.15, 1.2), Vector3(0.0, -24.0, 0.0))
	var out_min_y := 99.0
	var out_peak_disp := 0.0
	for tick in 80:
		runtime.step_fixed(1)
		var info: Dictionary = runtime.get_dribble_debug_info()
		var bp: Vector3 = info.get("ball_pos_sim", Vector3.ZERO)
		out_min_y = minf(out_min_y, bp.y)
		var mesh: Dictionary = runtime.get_lab_net_mesh()
		out_peak_disp = maxf(out_peak_disp, float(mesh.get("max_disp", 0.0)))
	print("  [diag] OUTSIDE side-net: minBallY=%.2f m (post at 3.70), netDisp=%.1f cm" % [out_min_y, out_peak_disp * 100.0])
	_check(out_min_y >= 3.10, "outside side-net shot does not tunnel into goal (minY=%.2f m)" % out_min_y)
	_check(out_peak_disp >= 0.08, "outside side-net shot visibly ripples net (%.1f cm)" % (out_peak_disp * 100.0))

	# 5. Lab Replay Point-Cache Determinism check (reusing the same lab instance)
	# Force keeper to guess LowLeft so the right-side penalty actually impacts the net.
	lab.set("penalty_zone_mode", 0)
	lab.call("fire_penalty_zone_target", 2.4, 1.2, "Replay Test")
	for _t in 140:
		lab.call("step_sim", 0.01)
	var ring: Array = lab.get("_replay_ring")
	_check(ring.size() >= 100, "lab recorded 100 Hz replay frames (%d)" % ring.size())

	# Find peak net displacement frame in ring
	var peak_idx := 0
	var peak_d := 0.0
	for i in ring.size():
		var d := float((ring[i] as Dictionary).get("net_max_disp", 0.0))
		if d > peak_d:
			peak_d = d
			peak_idx = i
	print("  [diag] LAB REPLAY: peak_idx=%d, peak_disp=%.1f cm" % [peak_idx, peak_d * 100.0])
	_check(peak_d >= 0.12, "lab penalty hit deformed C++ BoxNetSim (%.1f cm)" % (peak_d * 100.0))

	lab.call("enter_replay_mode")
	_check(bool(lab.get("replay_mode")), "entered lab replay mode")
	var live_pts: PackedVector3Array = (ring[peak_idx] as Dictionary).get("net_pts", PackedVector3Array())
	# Scrub forward past peak, then backward to exact peak_idx
	lab.call("_render_replay_frame", float(mini(ring.size() - 1, peak_idx + 40)))
	lab.call("_render_replay_frame", float(peak_idx))
	var replay_pts: PackedVector3Array = lab.get("_dyn_net_last_pts")
	var max_err := 0.0
	for k in mini(live_pts.size(), replay_pts.size()):
		max_err = maxf(max_err, live_pts[k].distance_to(replay_pts[k]))
	_check(replay_pts.size() == live_pts.size() and max_err < 1e-6,
		"replay scrub reproduces exact live net pose (err=%.6f m)" % max_err)
	lab.call("exit_replay_mode")
	_check(not bool(lab.get("replay_mode")), "exited lab replay mode cleanly")

	lab.queue_free()
	await process_frame

	if failures.is_empty():
		print("CHECK PASS: box net lab + replay")
		quit(0)
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		quit(1)
