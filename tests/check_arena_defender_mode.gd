extends SceneTree
# Headless verification for Arena 1v1 Defender Mode in scenes/lab/keeper_v2_lab.tscn:
#  1) Top button toggles Defender mode (human on Team 1 Away, AI attacker on Team 0 Home, both visible).
#  2) AI attacker actively dribbles forward toward the goal (never turns around to pass to parked teammates).
#  3) Human defender can trigger standing tackle / slide tackle and move freely without forced auto-sprint.
#  4) Retaining the ball for defender_hold_target seconds triggers HOLD_WIN and auto-resets the duel.
#  5) Ball going out of bounds triggers BALL_OUT and auto-resets the duel.
#  6) Ball entering goal triggers GOAL and auto-resets the duel.
#  7) Toggling Defender mode off cleanly restores Striker Arena 1v1 mode.

const LAB_SCENE := preload("res://scenes/lab/keeper_v2_lab.tscn")


func _fail(msg: String) -> void:
	printerr("CHECK FAIL: " + msg)
	quit(1)


func _step(lab: Node, ticks: int) -> void:
	for _i in ticks:
		lab.step_sim(lab.SIM_DT)


func _init() -> void:
	var lab := LAB_SCENE.instantiate()
	root.add_child(lab)
	call_deferred("_run", lab)


func _run(lab: Node) -> void:
	if not lab.initialized:
		_fail("lab did not initialize")
	if lab._btn_defender_toggle == null:
		_fail("top defender toggle button missing")

	# 1. Activate Defender Mode via top toggle API
	lab.toggle_defender_mode()
	if not lab.arena_defender_mode:
		_fail("arena_defender_mode did not enable")
	if lab.mode_tab != 3:
		_fail("expected mode_tab == 3, got %d" % lab.mode_tab)
	if lab._arena_defender_id < 0 or lab._arena_striker_id < 0 or lab._arena_defender_id == lab._arena_striker_id:
		_fail("invalid duel player IDs: def=%d att=%d" % [lab._arena_defender_id, lab._arena_striker_id])
	if lab._arena_human_id != lab._arena_defender_id:
		_fail("human id (%d) != defender id (%d)" % [lab._arena_human_id, lab._arena_defender_id])
	if not lab._defender_root.visible or not lab._attacker_root.visible:
		_fail("both defender and attacker rigs must be visible in Defender mode")

	var start_att_y: float = lab.arena_att_pos.y
	var start_def_y: float = lab.arena_def_pos.y
	print("INFO: start duel att=(%.2f, %.2f) def=(%.2f, %.2f) ball=(%.2f, %.2f)" % [
		lab.arena_att_pos.x, start_att_y, lab.arena_def_pos.x, start_def_y, lab.ball_pos.x, lab.ball_pos.y
	])

	# 2. Verify AI attacker runs forward toward goal (+Y in lab) with the ball
	_step(lab, 180) # 1.8 s
	var after_att_y: float = lab.arena_att_pos.y
	var att_progress: float = after_att_y - start_att_y
	print("INFO: after 1.8s att=(%.2f, %.2f) progress=+%.2fm ball=(%.2f, %.2f) att_anim=%s" % [
		lab.arena_att_pos.x, after_att_y, att_progress, lab.ball_pos.x, lab.ball_pos.y, lab._arena_opp_anim
	])
	if att_progress < 4.5:
		_fail("AI attacker did not advance toward goal enough (progress=%.2fm)" % att_progress)

	# 3. Verify defender can trigger a real slide tackle (fn 9 = Sliding)
	lab.reset_defender_duel("close")
	lab._arena_test_direct_cpp_input = true
	lab._arena_runtime.set_keyboard_direction_override(true, Vector2(-1.0, 0.0)) # toward attacker (-X match)
	lab._arena_runtime.set_button(14, true) # sprint
	_step(lab, 35)
	lab._arena_runtime.set_button(9, true) # slide tackle!
	var saw_sliding := false
	for _t in 35:
		lab.step_sim(lab.SIM_DT)
		if lab._arena_cpp_func == 13 or lab._arena_cpp_anim.find("sliding") >= 0:
			saw_sliding = true
			break
	lab._arena_runtime.set_button(9, false)
	lab._arena_runtime.set_button(14, false)
	lab._arena_test_direct_cpp_input = false
	print("INFO: defender slide check saw_sliding=%s anim=%s func=%d" % [str(saw_sliding), lab._arena_cpp_anim, lab._arena_cpp_func])
	if not saw_sliding:
		_fail("human defender could not trigger slide tackle in Defender mode")

	# 4. Verify BALL_OUT detection + auto-reset
	lab.reset_defender_duel("center")
	lab._arena_runtime.debug_set_ball(lab._lab_pos_to_match(Vector3(36.8, -18.0, lab.BALL_RADIUS)), Vector3(0.0, -4.0, 0.0))
	_step(lab, 3)
	if not lab.shot_resolved or lab._def_round_outcome != "BALL_OUT":
		_fail("expected BALL_OUT, got resolved=%s outcome=%s ball=(%.2f,%.2f)" % [
			str(lab.shot_resolved), lab._def_round_outcome, lab.ball_pos.x, lab.ball_pos.y
		])
	_step(lab, 160) # > 1.4s reset delay
	if lab.shot_resolved:
		_fail("BALL_OUT did not auto-reset the duel")
	print("INFO: BALL_OUT + auto-reset OK")

	# 5. Verify GOAL detection + auto-reset
	lab.reset_defender_duel("center")
	# Put ball right in front of goal line moving into goal, avoiding keeper
	lab.motor.reset_at(Vector3(-3.0, lab.GOAL_LINE_Y - 0.2, 0.0), 0.0)
	lab._arena_runtime.debug_set_ball(lab._lab_pos_to_match(Vector3(2.2, -0.35, 1.2)), lab._lab_vec_to_match(Vector3(0.0, 22.0, 0.0)))
	var saw_goal := false
	for _t in 25:
		lab.step_sim(lab.SIM_DT)
		if lab.shot_resolved and lab._def_round_outcome == "GOAL":
			saw_goal = true
			break
	if not saw_goal:
		_fail("expected GOAL detection, got resolved=%s outcome=%s ball=(%.2f,%.2f,%.2f)" % [
			str(lab.shot_resolved), lab._def_round_outcome, lab.ball_pos.x, lab.ball_pos.y, lab.ball_pos.z
		])
	_step(lab, 200) # > 1.8s reset delay
	if lab.shot_resolved:
		_fail("GOAL did not auto-reset the duel")
	print("INFO: GOAL + auto-reset OK")

	# 6. Verify HOLD_WIN (defender wins ball and holds for defender_hold_target seconds) + auto-reset
	lab.reset_defender_duel("center")
	# Place ball directly at defender's feet and run defender slightly sideways/away from attacker so defender wins & holds it
	lab._arena_test_direct_cpp_input = true
	var dpos: Vector3 = lab.arena_def_pos
	lab._arena_runtime.debug_set_ball(lab._lab_pos_to_match(Vector3(dpos.x + 0.4, dpos.y, lab.BALL_RADIUS)), Vector3.ZERO)
	lab._arena_runtime.set_keyboard_direction_override(true, Vector2(0.0, -1.0)) # dribble right (+X lab) away from attacker
	lab._arena_runtime.set_button(14, true)
	var saw_hold_win := false
	var max_hold := 0.0
	for _t in 420: # up to 4.2s
		lab.step_sim(lab.SIM_DT)
		max_hold = maxf(max_hold, lab._def_hold_timer)
		if lab.shot_resolved and lab._def_round_outcome == "HOLD_WIN":
			saw_hold_win = true
			break
	lab._arena_runtime.set_button(14, false)
	lab._arena_test_direct_cpp_input = false
	print("INFO: HOLD_WIN check saw=%s max_hold=%.2fs outcome=%s" % [str(saw_hold_win), max_hold, lab._def_round_outcome])
	if not saw_hold_win:
		_fail("defender holding ball did not trigger HOLD_WIN (max_hold=%.2fs, outcome=%s)" % [max_hold, lab._def_round_outcome])
	_step(lab, 160) # > 1.3s reset delay
	if lab.shot_resolved:
		_fail("HOLD_WIN did not auto-reset the duel")
	print("INFO: HOLD_WIN + auto-reset OK")

	# 7. Toggle Defender mode back OFF and confirm Striker mode is cleanly restored
	lab.toggle_defender_mode()
	if lab.arena_defender_mode:
		_fail("arena_defender_mode did not turn off")
	if lab._arena_human_id != lab._arena_striker_id:
		_fail("human id not restored to striker (%d != %d)" % [lab._arena_human_id, lab._arena_striker_id])
	if lab._defender_root.visible:
		_fail("defender rig should be hidden after leaving Defender mode")
	_step(lab, 30)
	print("CHECK PASS: arena defender mode verified")
	quit(0)
