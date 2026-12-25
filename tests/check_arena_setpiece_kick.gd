extends SceneTree
# Headless verification for Arena 1v1 Mixamo root-motion set-piece kicks:
#   - Soft/placed (<45% charge) -> setpiece_penalty_kick.anim ("щёчка")
#   - Strong/power (>=45% charge) -> setpiece_power_kick.anim ("подъём")
# Tested across Penalty, Free Kick, and Corner — both right-footed and mirrored left-footed.
# Run: godot --headless --path . -s res://tests/check_arena_setpiece_kick.gd

const LAB_SCENE := preload("res://scenes/lab/keeper_v2_lab.tscn")


func _fail(msg: String) -> void:
	push_error("FAIL check_arena_setpiece_kick: " + msg)
	quit(1)


func _test_case(lab: Node, label: String, left_footed: bool, start_fn: Callable, kick_btn: int, charge_ticks: int, expected_stem: String) -> bool:
	# Let GPF's 1000ms lastTouchBias from the previous case decay before resetting the next set piece.
	for _w in 105:
		lab.step_sim(0.01)
	lab.set_arena_player_left_footed(left_footed)
	start_fn.call()
	var rt: Node = lab._arena_runtime
	var init_info: Dictionary = rt.get_dribble_debug_info()
	var init_ppos: Vector3 = init_info.get("player_pos", Vector3.ZERO)
	var init_bpos: Vector3 = init_info.get("ball_pos_sim", Vector3.ZERO)
	var dist_to_ball := Vector2(init_ppos.x - init_bpos.x, init_ppos.y - init_bpos.y).length()
	var prev_lt_tick := int((init_info.get("last_touch", {}) as Dictionary).get("tick", -1))

	lab._arena_test_direct_cpp_input = true
	rt.set_button(kick_btn, true)
	for _c in charge_ticks:
		lab.step_sim(0.01)
	rt.set_button(kick_btn, false)

	var saw_clip := ""
	var touch_info: Dictionary = {}
	var touch_tick_offset := -1
	for t in 160:
		lab.step_sim(0.01)
		var info: Dictionary = rt.get_dribble_debug_info()
		var anim_name := String(info.get("anim", ""))
		if anim_name.find(expected_stem) != -1 and saw_clip == "":
			saw_clip = anim_name
		var lt: Dictionary = info.get("last_touch", {})
		var lt_tick := int(lt.get("tick", -1))
		if lt_tick != prev_lt_tick and lt_tick > 0:
			touch_info = lt
			touch_tick_offset = t
			break
	lab._arena_test_direct_cpp_input = false

	if saw_clip == "":
		var cur_info: Dictionary = rt.get_dribble_debug_info()
		var snap: Dictionary = rt.get_snapshot()
		_fail("%s: expected '%s' (dist=%.3f sp_type=%d got=%s)" % [
			label, expected_stem, dist_to_ball, int(snap.get("set_piece_type", -1)), String(cur_info.get("anim", ""))
		])
		return false

	var is_mirrored := saw_clip.ends_with("_mirror")
	if left_footed != is_mirrored:
		_fail("%s: foot mismatch (left_footed=%s, clip=%s)" % [label, str(left_footed), saw_clip])
		return false

	if touch_info.is_empty():
		_fail("%s: ball was never struck within 160 ticks (clip=%s)" % [label, saw_clip])
		return false

	var touch_frame := int(touch_info.get("touch_frame", -1))
	var ball_dist := float(touch_info.get("ball_dist_m", 99.0))
	var smuggle := float(touch_info.get("smuggle_m", 99.0))
	var bvel: Vector3 = rt.get_dribble_debug_info().get("ball_vel", Vector3.ZERO)
	var bspd := bvel.length()

	print("  ok [%s]: dist=%.3fm clip=%s touch_f=%d (t+%d) ball_err=%.4fm smuggle=%.4fm ball_v=%.1fm/s" % [
		label, dist_to_ball, saw_clip.get_file(), touch_frame, touch_tick_offset, ball_dist, smuggle, bspd
	])

	if touch_frame != 73:
		_fail("%s: unexpected touch_frame=%d (expected 73)" % [label, touch_frame])
		return false
	if ball_dist > 0.05:
		_fail("%s: ball_dist_m too large (%.4fm)" % [label, ball_dist])
		return false
	if smuggle > 0.08:
		_fail("%s: smuggle_m too large (%.4fm)" % [label, smuggle])
		return false
	if bspd < 6.0:
		_fail("%s: ball did not launch cleanly (v=%.2f m/s)" % [label, bspd])
		return false
	return true


func _initialize() -> void:
	var lab := LAB_SCENE.instantiate()
	root.add_child(lab)
	await process_frame

	if not lab.initialized:
		_fail("KeeperV2Lab did not initialize")
		return

	# Verify approach side mirroring (right-footed stands on +Y left of ball; left-footed on -Y right)
	lab.set_arena_player_left_footed(false)
	lab.start_arena_penalty()
	var pos_r: Vector3 = lab._arena_runtime.get_dribble_debug_info().get("player_pos", Vector3.ZERO)
	lab.set_arena_player_left_footed(true)
	lab.start_arena_penalty()
	var pos_l: Vector3 = lab._arena_runtime.get_dribble_debug_info().get("player_pos", Vector3.ZERO)
	print("  ok [Approach Side]: R=(%.2f, %+.2f) L=(%.2f, %+.2f)" % [pos_r.x, pos_r.y, pos_l.x, pos_l.y])
	if not (pos_r.y > 0.5 and pos_l.y < -0.5):
		_fail("Taker did not mirror sides around ball: R=%s L=%s" % [str(pos_r), str(pos_l)])
		return

	# Button indices: 4=LongPass, 5=HighPass, 6=ShortPass, 7=Shot
	# Shot charge max is 700ms (70 ticks): 18 ticks (~25%) = soft щёчка; 55 ticks (~78%) = power подъём!
	if not _test_case(lab, "Penalty SOFT  R (щёчка)", false, lab.start_arena_penalty, 7, 18, "setpiece_penalty_kick"): return
	if not _test_case(lab, "Penalty POWER R (подъём)", false, lab.start_arena_penalty, 7, 55, "setpiece_power_kick"): return
	if not _test_case(lab, "Penalty SOFT  L (щёчка)", true,  lab.start_arena_penalty, 7, 18, "setpiece_penalty_kick"): return
	if not _test_case(lab, "Penalty POWER L (подъём)", true,  lab.start_arena_penalty, 7, 55, "setpiece_power_kick"): return

	if not _test_case(lab, "FreeKick SOFT  R (щёчка)", false, func() -> void: lab.start_arena_free_kick(0), 7, 18, "setpiece_penalty_kick"): return
	if not _test_case(lab, "FreeKick POWER R (подъём)", false, func() -> void: lab.start_arena_free_kick(0), 7, 55, "setpiece_power_kick"): return
	if not _test_case(lab, "FreeKick POWER L (подъём)", true,  func() -> void: lab.start_arena_free_kick(0), 7, 55, "setpiece_power_kick"): return

	if not _test_case(lab, "Corner SOFT  R (щёчка)", false, func() -> void: lab.start_arena_corner(0), 5, 25, "setpiece_penalty_kick"): return
	if not _test_case(lab, "Corner POWER L (подъём)", true,  func() -> void: lab.start_arena_corner(1), 5, 75, "setpiece_power_kick"): return
	if not _test_case(lab, "Corner ShortPass R (щёчка)", false, func() -> void: lab.start_arena_corner(0), 6, 40, "setpiece_penalty_kick"): return

	print("PASS check_arena_setpiece_kick")
	quit(0)
