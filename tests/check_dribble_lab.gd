extends SceneTree
# Headless verification for Dribble Lab (scenes/lab/dribble_lab.tscn) and opt-in
# ball-touch debug flags (verifies defaults stay OFF and measures sprint dribble
# touch gaps before/after toggles).


func _fail(msg: String) -> void:
	push_error("FAIL check_dribble_lab: " + msg)
	quit(1)


func _run_sprint_sample(lab: Node, ticks: int) -> Dictionary:
	lab._reset_dribble()
	var rt: Node = lab.runtime
	rt.set_manual_step(true)
	rt.set_button(1, true)   # Right
	rt.set_button(14, true)  # Sprint
	var gaps_sim: Array[float] = []
	var gaps_vis: Array[float] = []
	var coll_count := 0
	var anim_count := 0
	var last_tick := -1

	for i in ticks:
		rt.step_fixed(1)
		var snap: Dictionary = rt.get_snapshot()
		lab.actors.apply_runtime()
		lab.actors.sync_ball(snap)
		var info: Dictionary = rt.get_dribble_debug_info()
		var lt: Dictionary = info.get("last_touch", {})
		var t := int(lt.get("tick", -1))
		if t > 0 and t != last_tick and int(lt.get("player_id", -1)) == lab.human_id:
			last_tick = t
			if bool(lt.get("was_controlled_collision", false)):
				coll_count += 1
			else:
				anim_count += 1
			gaps_sim.append(float(lt.get("ball_dist_m", 0.0)) * 100.0)
			var sk: Skeleton3D = lab.actors.skeletons.get(lab.human_id)
			var ball_w: Vector3 = lab.actors.ball_root.global_position
			var lf: Vector3 = lab._bone_world_pos(sk, "left_ankle")
			var rf: Vector3 = lab._bone_world_pos(sk, "right_ankle")
			var dl: float = lf.distance_to(ball_w)
			var dr: float = rf.distance_to(ball_w)
			gaps_vis.append(maxf(0.0, minf(dl, dr) - 0.11) * 100.0)

	rt.set_button(1, false)
	rt.set_button(14, false)
	var avg_sim := 0.0
	for v in gaps_sim: avg_sim += v
	if not gaps_sim.is_empty(): avg_sim /= float(gaps_sim.size())
	var avg_vis := 0.0
	for v in gaps_vis: avg_vis += v
	if not gaps_vis.is_empty(): avg_vis /= float(gaps_vis.size())
	return {
		"touches": gaps_sim.size(),
		"anim": anim_count,
		"coll": coll_count,
		"avg_sim_cm": avg_sim,
		"avg_vis_cm": avg_vis,
	}


func _initialize() -> void:
	var scene := load("res://scenes/lab/dribble_lab.tscn") as PackedScene
	if scene == null:
		_fail("could not load scenes/lab/dribble_lab.tscn")
		return
	var lab := scene.instantiate()
	root.add_child(lab)
	await process_frame

	if not lab.started or lab.runtime == null:
		_fail("DribbleLab did not start runtime")
		return

	# 1. Verify only 1 footballer is visible in actors.
	if lab.actors.count() != 1:
		_fail("expected 1 visible actor in DribbleLab, got %d" % lab.actors.count())
		return

	# 2. Verify promoted game defaults are active out of the box.
	var defaults: Dictionary = lab.runtime.get_ball_touch_debug()
	if not bool(defaults.get("sync_humanoid_smoother", false)) \
			or not bool(defaults.get("fix_smuggle_discard", false)) \
			or not is_equal_approx(float(defaults.get("dribble_forward_smuggle_floor", 0.0)), 0.12) \
			or bool(defaults.get("disable_controlled_ball_collisions", true)) \
			or not bool(defaults.get("fix_turn_ball_rollout", false)) \
			or not is_equal_approx(float(defaults.get("walk_dribble_power_scale", 0.0)), 1.06) \
			or not is_equal_approx(float(defaults.get("sprint_dribble_power_scale", 0.0)), 1.32) \
			or not is_equal_approx(float(defaults.get("knock_on_multiplier", 0.0)), 1.35) \
			or not is_equal_approx(float(defaults.get("linear_friction_override", 1.0)), 0.0) \
			or not lab.actors.fix_root_z_scale:
		_fail("promoted defaults mismatch: " + str(defaults))
		return

	# 3. Game Default run
	var def_run := _run_sprint_sample(lab, 300)
	print("DRIBBLE_LAB Game Default: ", def_run)
	if int(def_run["touches"]) < 2:
		_fail("Game Default sprint dribble recorded too few touches: " + str(def_run))
		return
	if int(def_run["coll"]) != 0:
		_fail("expected 0 anim-less collisions under Game Default, got %d" % int(def_run["coll"]))
		return

	# 4. Original A/B toggle (All OFF)
	lab._sync_smoother = false
	lab._fix_root_z = false
	lab._fix_smuggle = false
	lab._forward_floor_m = 0.0
	lab._disable_ctrl_coll = false
	lab._fix_turn_rollout = false
	lab._walk_power_scale = 1.0
	lab._sprint_power_scale = 1.0
	lab._knock_on_mult = 1.35
	lab._linear_friction = 1.65
	lab._apply_fix_config()
	var orig_run := _run_sprint_sample(lab, 300)
	print("DRIBBLE_LAB All OFF (Orig): ", orig_run)
	if int(orig_run["touches"]) < 2:
		_fail("Original sprint dribble recorded too few touches: " + str(orig_run))
		return

	# Cleanup
	lab.queue_free()
	await process_frame
	print("PASS check_dribble_lab")
	quit(0)
