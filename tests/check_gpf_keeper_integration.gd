extends SceneTree
# End-to-end integration test for goalkeeper animations, procedural arm IK,
# articulated glove wrists, and C++ hybrid deflection / distribution inside the
# real GameplayFootball runtime (GpfRuntimeNode + GpfActors + GpfKeeperIk).
#
# Run:  godot --headless --path . -s res://tests/check_gpf_keeper_integration.gd

const DATA_ROOT := "C:/Users/Egor/Desktop/projects/open_football/data"
const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")
const _Actors := preload("res://scripts/match/gpf_actors.gd")
const _Hands := preload("res://scripts/match/gpf_hands.gd")
const _Ik := preload("res://scripts/lab/keeper_arm_ik.gd")

const HOME_ID := 4941
const AWAY_ID := 4035

var failures: Array[String] = []


func _initialize() -> void:
	call_deferred("_run")


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		print("  FAIL: ", msg)
		failures.append(msg)


func _run() -> void:
	# 1. Verify all 13 Mixamo .anim clips exist in GPF data alongside originals.
	var expected_anims := [
		"deflect/idle/mixamo_diving_save_9.anim",
		"deflect/walk/mixamo_diving_save_9_fast.anim",
		"deflect/idle/mixamo_diving_save_2.anim",
		"deflect/idle/mixamo_body_block_far.anim",
		"deflect/idle/mixamo_body_block_compact_l.anim",
		"deflect/idle/mixamo_body_block_compact_r.anim",
		"deflect/idle/mixamo_catch_scoop.anim",
		"deflect/idle/mixamo_catch_middle.anim",
		"deflect/idle/mixamo_catch_head.anim",
		"deflect/idle/mixamo_catch_top_jump.anim",
		"deflect/idle/mixamo_catch_out_jump.anim",
		"pass/idle/special/mixamo_gk_pass_roll.anim",
		"highpass/idle/special/mixamo_gk_throw_overhand.anim",
		"highpass/idle/special/mixamo_gk_drop_kick.anim",
		# Existing originals still present:
		"deflect/idle/090_high_deflect_far.anim",
		"pass/idle/special/000_throw.anim",
		"highpass/idle/special/000_throw.anim",
	]
	for rel_raw in expected_anims:
		var rel := String(rel_raw)
		var full := DATA_ROOT + "/media/animations/" + rel
		_check(FileAccess.file_exists(full), "anim installed: " + rel)

	# 2. Boot real C++ runtime against DATA_ROOT (loads all animations into AnimCollection).
	var package := MatchPackageFixture.build(DATA_ROOT, HOME_ID, AWAY_ID, {"duration": 0.0})
	if package.is_empty():
		_check(false, "match package built")
		_finish()
		return

	var runtime: Node = ClassDB.instantiate("GpfRuntimeNode")
	runtime.set("manual_step", true)
	runtime.set("human_control", false)
	runtime.set("data_root", DATA_ROOT)
	runtime.set_match_package(package)
	get_root().add_child(runtime)
	runtime.start_runtime_now()
	_check(bool(runtime.is_runtime_ready()), "GpfRuntimeNode started with Mixamo anims loaded")
	if not bool(runtime.is_runtime_ready()):
		_finish()
		return

	# Step 10 ticks so everyone has active animations and bones populated.
	for _i in range(10):
		runtime.step_fixed(1)

	# 3. Spawn real GpfActors and inspect goalkeeper metadata & glove rigs.
	var actors: GpfActors = _Actors.new()
	get_root().add_child(actors)
	actors.setup(runtime)
	var ids: Array = runtime.get_player_ids()
	actors.spawn(ids)
	var poses: Dictionary = actors.apply_runtime()

	var gk_id := -1
	var field_id := -1
	for entry in ids:
		var r := String(entry.get("role", ""))
		if r == "goalkeeper" and gk_id < 0:
			gk_id = int(entry.get("id", -1))
		elif r == "player" and field_id < 0:
			field_id = int(entry.get("id", -1))

	_check(gk_id >= 0 and field_id >= 0, "found live goalkeeper (%d) and field player (%d)" % [gk_id, field_id])
	var gk_pose: Dictionary = poses.get(gk_id, {})
	var field_pose: Dictionary = poses.get(field_id, {})
	for key in ["gk_touch_frame", "gk_frame_count", "gk_retain_out", "gk_retain_in",
			"gk_drop_frame", "gk_has_ball", "gk_ball_pos", "gk_ball_vel", "gk_touch_pos",
			"gk_anim_touch_pos"]:
		_check(gk_pose.has(key), "goalkeeper pose exports " + key)
	_check(not field_pose.has("gk_touch_frame"), "field player pose omits keeper metadata")

	var gk_skel: Skeleton3D = actors.skeletons.get(gk_id)
	_check(gk_skel != null and gk_skel.get_node_or_null("GpfGloveAttachment_right/WristPivot") != null,
		"goalkeeper skeleton has articulated WristPivot glove")

	# 4. Verify live GpfKeeperIk reaches toward a deflect ball & rotates WristPivot,
	#    while wrong-way dive guard leaves arms untouched when ball is far away.
	var body_node: Node3D = actors.actor_bodies.get(gk_id)
	var model_scale: float = body_node.scale.x if body_node != null else 1.0
	var raw_pose_map := _pose_dict_from_player(gk_pose, model_scale)
	var raw_fk := _Ik.compute_fk(raw_pose_map)
	var raw_rp: Vector3 = (raw_fk["right_palm"] as Transform3D).origin

	# Close reachable deflect target (+0.20 m up, +0.18 m toward palm side)
	var near_target_w := (raw_rp + Vector3(-0.18, -0.14, 0.22)) * model_scale
	var deflect_pose := gk_pose.duplicate(true)
	deflect_pose["function"] = 9 # e_FunctionType_Deflect
	deflect_pose["frame"] = 20
	deflect_pose["gk_touch_frame"] = 20
	deflect_pose["gk_retain_out"] = ""
	deflect_pose["gk_retain_in"] = ""
	deflect_pose["gk_has_ball"] = false
	deflect_pose["gk_touch_pos"] = near_target_w
	deflect_pose["gk_ball_pos"] = near_target_w
	deflect_pose["gk_ball_vel"] = Vector3(0.0, 22.0, -2.0)

	actors.apply_pose(gk_id, deflect_pose)
	var ik_pose_map := _pose_dict_from_skeleton(gk_skel, actors.bone_indices)
	var ik_fk := _Ik.compute_fk(ik_pose_map)
	var ik_rp: Vector3 = (ik_fk["right_palm"] as Transform3D).origin
	var ik_lp: Vector3 = (ik_fk["left_palm"] as Transform3D).origin
	var target_skel := near_target_w / model_scale
	var raw_gap := minf((raw_rp - target_skel).length(), ((raw_fk["left_palm"] as Transform3D).origin - target_skel).length())
	var ik_gap := minf((ik_rp - target_skel).length(), (ik_lp - target_skel).length())
	_check(ik_gap < raw_gap - 0.08, "live deflect IK pulled glove toward ball (raw=%.3fm -> ik=%.3fm)" % [raw_gap, ik_gap])

	var wrist_r := gk_skel.get_node("GpfGloveAttachment_right/WristPivot") as Node3D
	var wrist_l := gk_skel.get_node("GpfGloveAttachment_left/WristPivot") as Node3D
	var wrist_ang := maxf(
		wrist_r.basis.get_rotation_quaternion().angle_to(Quaternion.IDENTITY),
		wrist_l.basis.get_rotation_quaternion().angle_to(Quaternion.IDENTITY)
	)
	_check(rad_to_deg(wrist_ang) > 2.0, "live deflect aimed WristPivot (%.1f deg)" % rad_to_deg(wrist_ang))

	# Wrong-way penalty dive guard: target 3.2m away -> IK must NOT pull arms across body.
	var far_pose := deflect_pose.duplicate(true)
	far_pose["gk_touch_pos"] = (raw_rp + Vector3(3.2, 0.0, 0.5)) * model_scale
	actors.apply_pose(gk_id, far_pose)
	var far_fk := _Ik.compute_fk(_pose_dict_from_skeleton(gk_skel, actors.bone_indices))
	var far_shift := ((far_fk["right_palm"] as Transform3D).origin - raw_rp).length()
	_check(far_shift < 0.02, "wrong-way dive guard kept arm natural (shift=%.4fm)" % far_shift)

	# Smooth catch ball-anchoring check: when keeper catches a ball offset from raw elbow,
	# sync_ball must render the ball between the solved IK palms (zero teleport to raw elbow).
	var catch_target_w := (raw_rp + Vector3(-0.14, -0.16, 0.20)) * model_scale
	var catch_pose := gk_pose.duplicate(true)
	catch_pose["anim"] = "test_catch_clip"
	catch_pose["function"] = 9
	catch_pose["frame"] = 18
	catch_pose["gk_touch_frame"] = 18
	catch_pose["gk_retain_out"] = "right_elbow"
	catch_pose["gk_retain_in"] = ""
	catch_pose["gk_has_ball"] = true
	catch_pose["gk_touch_pos"] = catch_target_w
	catch_pose["gk_anim_touch_pos"] = catch_target_w
	catch_pose["gk_ball_pos"] = raw_rp * model_scale # simulates C++ snapping ball to un-IK'd right_elbow
	actors.apply_pose(gk_id, catch_pose)
	actors.sync_ball({"ball_pos": raw_rp * model_scale, "ball_rot": Quaternion.IDENTITY})
	var catch_fk := _Ik.compute_fk(_pose_dict_from_skeleton(gk_skel, actors.bone_indices))
	var palm_mid_w := (((catch_fk["left_palm"] as Transform3D).origin + (catch_fk["right_palm"] as Transform3D).origin) * 0.5) * model_scale
	var rendered_ball := actors.capture_ball_transform().origin
	var ball_palm_err := (rendered_ball - palm_mid_w).length()
	_check(ball_palm_err < 0.02, "caught ball rides smoothly between solved IK gloves (err=%.4fm)" % ball_palm_err)

	# 5. Live shootout simulation: enter open play, trigger F3 shootout, step through
	#    real AI kicks, and verify our Mixamo dive clip is actually selected by C++!
	runtime.start_open_play(field_id)
	runtime.step_fixed(120)
	runtime.debug_force_shootout()
	runtime.step_fixed(5)
	var deflect_anims := {}
	var saw_mixamo_dive := false
	for _t in range(1500):
		runtime.step_fixed(2)
		var step_poses: Dictionary = actors.apply_runtime()
		for eid in step_poses:
			var p: Dictionary = step_poses[eid]
			if String(p.get("role", "")) == "goalkeeper" and int(p.get("function", 0)) == 9:
				var aname := String(p.get("anim", ""))
				deflect_anims[aname] = int(deflect_anims.get(aname, 0)) + 1
				if aname.contains("mixamo"):
					saw_mixamo_dive = true
		if saw_mixamo_dive:
			break
	var snap: Dictionary = runtime.get_snapshot()
	var bpos: Vector3 = snap.get("ball_pos", Vector3.ZERO)
	_check(is_finite(bpos.x) and is_finite(bpos.y) and is_finite(bpos.z),
		"live shootout simulation stepped cleanly (ball=%s)" % str(bpos))
	_check(saw_mixamo_dive, "C++ actually selected a Mixamo deflect clip in live shootout: %s" % str(deflect_anims.keys()))

	_finish()


func _pose_dict_from_player(player: Dictionary, model_scale: float) -> Dictionary:
	var out := {}
	for bone in player.get("bones", []):
		var bname := String(bone.get("name", ""))
		var pos: Vector3 = bone.get("pos", Vector3.ZERO)
		if bname == "player" and not is_equal_approx(model_scale, 1.0):
			pos /= model_scale
		out[bname] = {"pos": pos, "rot": bone.get("rot", Quaternion.IDENTITY)}
	return out


func _pose_dict_from_skeleton(skel: Skeleton3D, indices: Dictionary) -> Dictionary:
	var out := {}
	for bname in indices:
		var idx: int = indices[bname]
		out[String(bname)] = {
			"pos": skel.get_bone_pose_position(idx),
			"rot": skel.get_bone_pose_rotation(idx),
		}
	return out


func _finish() -> void:
	if failures.is_empty():
		print("CHECK PASS: gpf keeper integration")
		quit(0)
	else:
		print("CHECK FAIL: %d failure(s)" % failures.size())
		quit(1)
