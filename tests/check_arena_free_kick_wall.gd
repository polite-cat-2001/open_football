extends SceneTree
# Headless verification for Arena 1v1 Free Kick from current ball position + match-identical wall:
#   - Pressing/calling start_arena_free_kick() spots the FK where the ball currently is (not a fixed spot).
#   - Wall player count, 9.15m near-post alignment, and 0.62m spacing match TeamAIController::PrepareSetPiece.
#   - Wall rigs become visible in KeeperV2Lab and animate from C++ poses.
#   - Wall jumps as the shot arrives, stays in position (doesn't run off), and blocks direct hits.
#   - Switching foot (L) keeps the same FK spot; returning to open play / penalty / corner clears the wall.
# Run: godot --headless --path . -s res://tests/check_arena_free_kick_wall.gd

const LAB_SCENE := preload("res://scenes/lab/keeper_v2_lab.tscn")


func _fail(msg: String) -> void:
	push_error("FAIL check_arena_free_kick_wall: " + msg)
	quit(1)


func _place_arena_ball_match(lab: Node, m_pos: Vector3) -> void:
	lab.reset_arena_run(Vector3(0.0, -21.5, 0.0))
	lab._arena_runtime.debug_set_ball(Vector3(m_pos.x, m_pos.y, 0.11), Vector3.ZERO)
	lab.ball_pos = lab._match_pos_to_lab(Vector3(m_pos.x, m_pos.y, 0.11))


func _count_visible_wall_rigs(lab: Node) -> int:
	lab._render_frame(1.0)
	var vis := 0
	for wr in lab._wall_rigs:
		var wroot := wr.get("root") as Node3D
		if wroot != null and wroot.visible:
			vis += 1
	return vis


func _get_wall_positions_match(rt: Node, ids: PackedInt32Array) -> Array[Vector3]:
	var pts: Array[Vector3] = []
	for pid in ids:
		var pose: Dictionary = rt.get_player_pose(int(pid))
		for bone in pose.get("bones", []):
			if String(bone.get("name", "")) == "player":
				pts.append(bone.get("pos", Vector3.ZERO))
				break
	return pts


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

	# 1. Free kick at current ball position (~21m left of goal -> 4-man wall at 9.15m on ball->near-post)
	var spot_near := Vector3(34.5, 7.5, 0.0)
	_place_arena_ball_match(lab, spot_near)
	lab.start_arena_free_kick()
	var info1: Dictionary = rt.get_dribble_debug_info()
	var bpos1: Vector3 = info1.get("ball_pos_sim", Vector3.ZERO)
	var err1 := Vector2(bpos1.x - spot_near.x, bpos1.y - spot_near.y).length()
	if err1 > 0.15:
		_fail("FK did not start at current ball pos: expected %s got %s (err=%.3f)" % [str(spot_near), str(bpos1), err1])
		return
	var wall_ids1: PackedInt32Array = info1.get("wall_player_ids", PackedInt32Array())
	if wall_ids1.size() != 4:
		_fail("Expected 4 wall players at %.1fm, got %d" % [Vector2(55.0 - spot_near.x, spot_near.y).length(), wall_ids1.size()])
		return
	var vis1 := _count_visible_wall_rigs(lab)
	if vis1 != 4:
		_fail("Expected 4 visible wall rigs, got %d" % vis1)
		return

	var wpts1 := _get_wall_positions_match(rt, wall_ids1)
	if wpts1.size() != 4:
		_fail("Could not read all 4 wall player poses")
		return
	var avg_w := Vector3.ZERO
	for p in wpts1:
		avg_w += p
	avg_w /= 4.0
	var near_post := Vector3(55.0, 3.7, 0.0) # spot_near.y > 0 -> +goalHalfWidth
	var dir_np := Vector2(near_post.x - spot_near.x, near_post.y - spot_near.y).normalized()
	var exp_center := Vector2(spot_near.x, spot_near.y) + dir_np * 9.15
	var center_err := Vector2(avg_w.x - exp_center.x, avg_w.y - exp_center.y).length()
	if center_err > 0.35:
		_fail("Wall center mismatch: expected %s got (%.2f, %.2f) err=%.3f" % [str(exp_center), avg_w.x, avg_w.y, center_err])
		return
	var spacing01 := Vector2(wpts1[1].x - wpts1[0].x, wpts1[1].y - wpts1[0].y).length()
	if absf(spacing01 - 0.62) > 0.12:
		_fail("Wall shoulder spacing mismatch: %.3fm (expected ~0.62m)" % spacing01)
		return
	print("  ok [21.9m Left]: ball=%s wall=%d center_err=%.3fm spacing=%.3fm rigs=%d" % [
		str(Vector2(bpos1.x, bpos1.y)), wall_ids1.size(), center_err, spacing01, vis1
	])

	# 2. Foot toggle (L) must preserve the exact same custom FK spot
	lab.toggle_arena_player_foot()
	var bpos_foot: Vector3 = rt.get_dribble_debug_info().get("ball_pos_sim", Vector3.ZERO)
	if Vector2(bpos_foot.x - spot_near.x, bpos_foot.y - spot_near.y).length() > 0.15:
		_fail("Foot toggle changed FK spot: expected %s got %s" % [str(spot_near), str(bpos_foot)])
		return
	lab.toggle_arena_player_foot()
	print("  ok [Foot toggle]: spot preserved at (%.2f, %+.2f)" % [bpos_foot.x, bpos_foot.y])

	# 3. Medium distance (~33m -> 3-man wall)
	var spot_mid := Vector3(23.0, -8.0, 0.0)
	_place_arena_ball_match(lab, spot_mid)
	lab.start_arena_free_kick()
	var info2: Dictionary = rt.get_dribble_debug_info()
	var bpos2: Vector3 = info2.get("ball_pos_sim", Vector3.ZERO)
	var wall_ids2: PackedInt32Array = info2.get("wall_player_ids", PackedInt32Array())
	var vis2 := _count_visible_wall_rigs(lab)
	if Vector2(bpos2.x - spot_mid.x, bpos2.y - spot_mid.y).length() > 0.15:
		_fail("Mid FK spot mismatch: got %s" % str(bpos2))
		return
	if wall_ids2.size() != 3 or vis2 != 3:
		_fail("Expected 3 wall players & rigs at ~33m, got ids=%d rigs=%d" % [wall_ids2.size(), vis2])
		return
	print("  ok [33.0m Right]: ball=(%.2f, %+.2f) wall=%d rigs=%d" % [bpos2.x, bpos2.y, wall_ids2.size(), vis2])

	# 4. Beyond 40m (~44m -> 0 wall players, exact match rule)
	var spot_far := Vector3(11.0, 0.0, 0.0)
	_place_arena_ball_match(lab, spot_far)
	lab.start_arena_free_kick()
	var info3: Dictionary = rt.get_dribble_debug_info()
	var wall_ids3: PackedInt32Array = info3.get("wall_player_ids", PackedInt32Array())
	var vis3 := _count_visible_wall_rigs(lab)
	if wall_ids3.size() != 0 or vis3 != 0:
		_fail("Expected 0 wall players beyond 40m, got ids=%d rigs=%d" % [wall_ids3.size(), vis3])
		return
	print("  ok [44.0m Center]: wall=%d rigs=%d" % [wall_ids3.size(), vis3])

	# 5. Shoot toward the wall from 20m center -> verify wall jump fires and wall players hold their line
	var spot_shoot := Vector3(35.0, 0.0, 0.0)
	_place_arena_ball_match(lab, spot_shoot)
	lab.start_arena_free_kick()
	var init_info: Dictionary = rt.get_dribble_debug_info()
	var wall_ids_s: PackedInt32Array = init_info.get("wall_player_ids", PackedInt32Array())
	var init_wpts := _get_wall_positions_match(rt, wall_ids_s)
	var wall_was_active := bool(init_info.get("wall_active", false))
	if not wall_was_active or wall_ids_s.size() != 4:
		_fail("Expected active 4-man wall before shot")
		return

	lab._arena_test_direct_cpp_input = true
	rt.set_button(7, true)
	for _c in 22:
		lab.step_sim(0.01)
	rt.set_button(7, false)

	var jump_triggered := false
	for _t in 180:
		lab.step_sim(0.01)
		var di: Dictionary = rt.get_dribble_debug_info()
		if not bool(di.get("wall_active", true)):
			jump_triggered = true
	lab._arena_test_direct_cpp_input = false

	if not jump_triggered:
		_fail("Wall jump did not trigger when shot flew toward the wall")
		return
	var post_wpts := _get_wall_positions_match(rt, wall_ids_s)
	var max_drift := 0.0
	for i in init_wpts.size():
		var d := Vector2(post_wpts[i].x - init_wpts[i].x, post_wpts[i].y - init_wpts[i].y).length()
		max_drift = maxf(max_drift, d)
	if max_drift > 1.2:
		_fail("Wall players ran off after shot (max_drift=%.2fm)" % max_drift)
		return
	print("  ok [Wall Jump & Hold]: jump_triggered=%s max_drift=%.2fm" % [str(jump_triggered), max_drift])

	# 5b. Shoot directly into the wall (aim toward near-post wall center with low charge) -> verify physical block/collision!
	for _w in 105:
		lab.step_sim(0.01)
	_place_arena_ball_match(lab, Vector3(35.0, 0.0, 0.0))
	lab.start_arena_free_kick()
	var pre_col_ms := int(rt.get_dribble_debug_info().get("last_body_collision_ms", 0))
	lab._arena_test_direct_cpp_input = true
	# Rotate aim slightly left (button 3 = Left, toward +Y near post where the wall sits!)
	rt.set_button(3, true)
	for _a in 18:
		lab.step_sim(0.01)
	rt.set_button(3, false)
	rt.set_button(7, true)
	for _c in 18:
		lab.step_sim(0.01)
	rt.set_button(7, false)
	var wall_hit := false
	for _t in 150:
		lab.step_sim(0.01)
		var col_ms := int(rt.get_dribble_debug_info().get("last_body_collision_ms", 0))
		if col_ms != pre_col_ms:
			wall_hit = true
			break
	lab._arena_test_direct_cpp_input = false
	if not wall_hit:
		_fail("Direct low shot into the wall did not register a body-ball collision")
		return
	print("  ok [Wall Collision]: physical block/deflection detected (outcome='%s')" % lab.shot_outcome_text)

	# 6. Cleanup: reset_arena_run, start_arena_penalty, start_arena_corner must clear wall & hide rigs
	lab.reset_arena_run(Vector3(0.0, -21.5, 0.0))
	var ids_open: PackedInt32Array = rt.get_dribble_debug_info().get("wall_player_ids", PackedInt32Array())
	var vis_open := _count_visible_wall_rigs(lab)
	if not ids_open.is_empty() or vis_open != 0:
		_fail("Wall did not clear on reset_arena_run (ids=%d vis=%d)" % [ids_open.size(), vis_open])
		return

	_place_arena_ball_match(lab, spot_near)
	lab.start_arena_free_kick()
	lab.start_arena_penalty()
	var ids_pen: PackedInt32Array = rt.get_dribble_debug_info().get("wall_player_ids", PackedInt32Array())
	if not ids_pen.is_empty() or _count_visible_wall_rigs(lab) != 0:
		_fail("Wall did not clear on start_arena_penalty")
		return

	_place_arena_ball_match(lab, spot_near)
	lab.start_arena_free_kick()
	lab.start_arena_corner(0)
	var ids_cor: PackedInt32Array = rt.get_dribble_debug_info().get("wall_player_ids", PackedInt32Array())
	if not ids_cor.is_empty() or _count_visible_wall_rigs(lab) != 0:
		_fail("Wall did not clear on start_arena_corner")
		return
	print("  ok [Cleanup]: wall cleared on open play, penalty, and corner")

	print("PASS check_arena_free_kick_wall")
	quit(0)
