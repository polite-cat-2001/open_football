extends SceneTree
# Headless match verification for dual XPBD BoxNetSim goal nets:
#   1. Shot into goal 1 (raw +X): deforms >= 0.35 m, contained, speed drops >= 65% in 0.40s, goal 0 sleeps.
#   2. Mirror shot into goal 0 (raw -X): identical criteria for goal 0, goal 1 sleeps.
#   3. GpfGoalNets + GpfReplay playback: non-zero deformation and unit vertex normals on replay frames.
#   4. Thin-client ApplyRemoteSnapshot: local net deforms from snapshot ball, ball stays host-driven,
#      and 55 m kickoff teleport resets tracking without displacement spike (delta_disp <= 0.02 m).
#   5. CPU profiling: sleeping nets <= 0.02 ms/tick, active impact <= 0.25 ms/tick.

const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")
const GpfGoalNetsScript := preload("res://scripts/match/gpf_goal_nets.gd")
const PITCH_HALF_W := 55.0
const NET_DEPTH := 2.55

var failures: Array[String] = []
var runtime: Node


func _init() -> void:
	runtime = ClassDB.instantiate("GpfRuntimeNode")
	if runtime == null:
		print("CHECK FAIL: GpfRuntimeNode is not registered")
		quit(1)
		return
	runtime.set("manual_step", true)
	runtime.set("human_control", false)
	runtime.set("seed", 20261228)
	runtime.set("match_duration", 0.0)
	var package := MatchPackageFixture.build("", 7633, 8590, {"duration": 0.0})
	if package.is_empty():
		print("CHECK FAIL: match package could not be built")
		quit(1)
		return
	if not runtime.set_match_package(package):
		print("CHECK FAIL: match package rejected: ", runtime.get_last_error())
		quit(1)
		return
	get_root().add_child(runtime)
	runtime.start_runtime_now()
	if not runtime.is_runtime_ready():
		print("CHECK FAIL: runtime did not start: ", runtime.get_last_error())
		quit(1)
		return

	_run()


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		failures.append(msg)
		print("  FAIL: ", msg)


func _run() -> void:
	# 1. Shot into goal 1 (raw +X)
	runtime.start_open_play(1)
	runtime.step_fixed(10)
	var v0 := Vector3(28.0, 1.5, 1.4)
	var speed0 := v0.length()
	runtime.debug_set_ball(Vector3(54.2, 0.0, 1.2), v0)
	var peak_disp1 := 0.0
	var max_ball_x1 := -INF
	var settled_ball_x1 := 0.0
	var opp_slept_all1 := true
	var speed_after_040s_1 := speed0
	var active_usec_sum := 0.0
	var active_ticks := 0
	for t in 60:
		runtime.step_fixed(1)
		var snap: Dictionary = runtime.get_snapshot()
		var bp: Vector3 = snap.get("ball_sim_pos", Vector3.ZERO)
		var bv: Vector3 = snap.get("ball_vel", Vector3.ZERO)
		var m0: Dictionary = runtime.get_goal_net_mesh(0)
		var m1: Dictionary = runtime.get_goal_net_mesh(1)
		peak_disp1 = maxf(peak_disp1, float(m1.get("max_disp", 0.0)))
		max_ball_x1 = maxf(max_ball_x1, bp.x)
		if not bool(m0.get("sleeping", false)):
			opp_slept_all1 = false
		if t == 39:
			speed_after_040s_1 = bv.length()
			settled_ball_x1 = bp.x
		active_usec_sum += float(m0.get("step_usec", 0.0)) + float(m1.get("step_usec", 0.0))
		active_ticks += 1
	var drop1 := 1.0 - (speed_after_040s_1 / maxf(speed0, 0.001))
	var active_ms := (active_usec_sum / float(maxi(1, active_ticks))) * 0.001
	print("  [diag] Goal 1 (+X): peak_disp=%.3f m, max_x=%.2f m, x@0.4s=%.2f m, speed_drop=%.1f%%, avg_step=%.3f ms" % [
		peak_disp1, max_ball_x1, settled_ball_x1, drop1 * 100.0, active_ms
	])
	_check(peak_disp1 >= 0.35, "goal 1 deforms >= 0.35 m (%.3f m)" % peak_disp1)
	_check(max_ball_x1 <= PITCH_HALF_W + NET_DEPTH + peak_disp1 + 0.15 and settled_ball_x1 <= PITCH_HALF_W + NET_DEPTH + 0.15,
		"goal 1 contains ball without tunneling (max=%.2f m, @0.4s=%.2f m)" % [max_ball_x1, settled_ball_x1])
	_check(drop1 >= 0.65, "goal 1 slows ball by >= 65%% in 0.40s (%.1f%%)" % (drop1 * 100.0))
	_check(opp_slept_all1, "goal 0 remains sleeping during goal 1 shot")
	_check(active_ms <= 0.25, "active net step CPU <= 0.25 ms/tick (%.3f ms)" % active_ms)

	# 2. Mirror shot into goal 0 (raw -X)
	runtime.start_open_play(1)
	runtime.step_fixed(10)
	var v0_m := Vector3(-28.0, -1.5, 1.4)
	var speed0_m := v0_m.length()
	runtime.debug_set_ball(Vector3(-54.2, 0.0, 1.2), v0_m)
	var peak_disp0 := 0.0
	var min_ball_x0 := INF
	var settled_ball_x0 := 0.0
	var opp_slept_all0 := true
	var speed_after_040s_0 := speed0_m
	for t in 60:
		runtime.step_fixed(1)
		var snap: Dictionary = runtime.get_snapshot()
		var bp: Vector3 = snap.get("ball_sim_pos", Vector3.ZERO)
		var bv: Vector3 = snap.get("ball_vel", Vector3.ZERO)
		var m0: Dictionary = runtime.get_goal_net_mesh(0)
		var m1: Dictionary = runtime.get_goal_net_mesh(1)
		peak_disp0 = maxf(peak_disp0, float(m0.get("max_disp", 0.0)))
		min_ball_x0 = minf(min_ball_x0, bp.x)
		if not bool(m1.get("sleeping", false)):
			opp_slept_all0 = false
		if t == 39:
			speed_after_040s_0 = bv.length()
			settled_ball_x0 = bp.x
	var drop0 := 1.0 - (speed_after_040s_0 / maxf(speed0_m, 0.001))
	print("  [diag] Goal 0 (-X): peak_disp=%.3f m, min_x=%.2f m, x@0.4s=%.2f m, speed_drop=%.1f%%" % [
		peak_disp0, min_ball_x0, settled_ball_x0, drop0 * 100.0
	])
	_check(peak_disp0 >= 0.35, "goal 0 deforms >= 0.35 m (%.3f m)" % peak_disp0)
	_check(min_ball_x0 >= -(PITCH_HALF_W + NET_DEPTH + peak_disp0 + 0.15) and settled_ball_x0 >= -(PITCH_HALF_W + NET_DEPTH + 0.15),
		"goal 0 contains ball without tunneling (min=%.2f m, @0.4s=%.2f m)" % [min_ball_x0, settled_ball_x0])
	_check(drop0 >= 0.65, "goal 0 slows ball by >= 65%% in 0.40s (%.1f%%)" % (drop0 * 100.0))
	_check(opp_slept_all0, "goal 1 remains sleeping during goal 0 shot")

	# 3. GpfGoalNets + GpfReplay record/playback (120 frames)
	var goal_nets: Node3D = GpfGoalNetsScript.new()
	get_root().add_child(goal_nets)
	goal_nets.setup_material(runtime)
	goal_nets.build_dynamic()
	var mat := goal_nets.goal_net_material as ShaderMaterial
	_check(mat != null and bool(mat.get_shader_parameter("use_vertex_normal")) and bool(mat.get_shader_parameter("use_pristine_grid")),
		"GpfGoalNets shader enables use_vertex_normal and use_pristine_grid")

	runtime.start_open_play(1)
	goal_nets.update()
	var rest_pos1: PackedVector3Array = goal_nets.get_positions()[1].duplicate()
	runtime.debug_set_ball(Vector3(54.2, 0.0, 1.2), Vector3(28.0, 0.5, 1.3))
	var recorded_frames: Array = []
	for _f in 120:
		runtime.step_fixed(1)
		goal_nets.update()
		recorded_frames.append(goal_nets.get_positions())
	# Find peak deformed frame
	var peak_frame_idx := 0
	var peak_frame_shift := 0.0
	for fi in recorded_frames.size():
		var pts: PackedVector3Array = recorded_frames[fi][1]
		var s := 0.0
		for k in mini(pts.size(), rest_pos1.size()):
			s = maxf(s, pts[k].distance_to(rest_pos1[k]))
		if s > peak_frame_shift:
			peak_frame_shift = s
			peak_frame_idx = fi
	# Playback: first apply frame 0, then peak frame via apply_positions() (triggers _compute_smooth_normals)
	goal_nets.apply_positions(recorded_frames[0])
	goal_nets.apply_positions(recorded_frames[peak_frame_idx])
	var replay_mesh := (goal_nets.goal_net_meshes[1] as MeshInstance3D).mesh as ArrayMesh
	var surf_arrays := replay_mesh.surface_get_arrays(0)
	var replay_verts: PackedVector3Array = surf_arrays[Mesh.ARRAY_VERTEX]
	var replay_norms: PackedVector3Array = surf_arrays[Mesh.ARRAY_NORMAL]
	var norms_valid := replay_norms.size() == replay_verts.size() and replay_norms.size() > 0
	for n in replay_norms:
		if absf(n.length() - 1.0) > 0.05:
			norms_valid = false
			break
	_check(peak_frame_shift >= 0.30, "GpfReplay captured deformed net frame (%.3f m)" % peak_frame_shift)
	_check(norms_valid, "GpfGoalNets replay apply_positions computes valid unit smooth normals (%d)" % replay_norms.size())
	goal_nets.queue_free()

	# 4. Thin-client ApplyRemoteSnapshot presentation + 55 m teleport guard
	runtime.start_open_play(1)
	runtime.step_fixed(2)
	var sim_t := int(runtime.get_snapshot().get("tick", 0)) * 10 + 100
	# Prime tracking at x=53.8 (outside goal line, moving into goal 1 at 26 m/s)
	runtime.debug_apply_remote_ball_snapshot(Vector3(53.8, 0.0, 1.2), sim_t)
	var tc_peak_disp := 0.0
	var tc_ball_match := true
	var cur_x := 53.8
	for _s in 24:
		sim_t += 10
		cur_x = minf(cur_x + 0.26, 57.55)
		var target_pos := Vector3(cur_x, 0.0, 1.2)
		runtime.debug_apply_remote_ball_snapshot(target_pos, sim_t)
		var snap: Dictionary = runtime.get_snapshot()
		var got_pos: Vector3 = snap.get("ball_sim_pos", Vector3.ZERO)
		if got_pos.distance_to(target_pos) > 0.01:
			tc_ball_match = false
		var m1: Dictionary = runtime.get_goal_net_mesh(1)
		tc_peak_disp = maxf(tc_peak_disp, float(m1.get("max_disp", 0.0)))
	# Now teleport ball 55 m back to center kickoff
	var disp_before_tp := float(runtime.get_goal_net_mesh(1).get("max_disp", 0.0))
	sim_t += 10
	runtime.debug_apply_remote_ball_snapshot(Vector3(0.0, 0.0, 0.11), sim_t)
	var disp_after_tp := float(runtime.get_goal_net_mesh(1).get("max_disp", 0.0))
	var delta_tp := disp_after_tp - disp_before_tp
	print("  [diag] Thin-client: peak_disp=%.3f m, tp_before=%.3f m, tp_after=%.3f m, delta=%.4f m" % [
		tc_peak_disp, disp_before_tp, disp_after_tp, delta_tp
	])
	_check(tc_peak_disp >= 0.25, "thin-client local net deforms >= 0.25 m (%.3f m)" % tc_peak_disp)
	_check(tc_ball_match, "thin-client ball position stays equal to host snapshot")
	_check(delta_tp <= 0.02, "thin-client 55m teleport causes no displacement spike (delta=%.4f m)" % delta_tp)

	# 5. Profiling: 500 ticks at center pitch -> both nets sleeping, <= 0.02 ms/tick
	runtime.start_open_play(1)
	runtime.debug_set_ball(Vector3(0.0, 0.0, 0.11), Vector3.ZERO)
	var both_sleeping := true
	var sleep_usec_sum := 0.0
	for _p in 500:
		runtime.step_fixed(1)
		var m0: Dictionary = runtime.get_goal_net_mesh(0)
		var m1: Dictionary = runtime.get_goal_net_mesh(1)
		if not bool(m0.get("sleeping", false)) or not bool(m1.get("sleeping", false)):
			both_sleeping = false
		sleep_usec_sum += float(m0.get("step_usec", 0.0)) + float(m1.get("step_usec", 0.0))
	var sleep_ms := (sleep_usec_sum / 500.0) * 0.001
	print("  [diag] Midfield 500 ticks: both_sleeping=%s, avg_step=%.4f ms/tick" % [str(both_sleeping), sleep_ms])
	_check(both_sleeping, "both goal nets stay sleeping during 500 midfield ticks")
	_check(sleep_ms <= 0.02, "sleeping net step CPU <= 0.02 ms/tick (%.4f ms)" % sleep_ms)

	if failures.is_empty():
		print("CHECK PASS: gpf goal nets match")
		quit(0)
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		quit(1)
