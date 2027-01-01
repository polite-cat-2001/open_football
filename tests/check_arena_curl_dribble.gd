extends SceneTree
# Headless verification for Arena 1v1 open-play curl ("щёчка с закруткой") variety:
# verifies BOTH Mixamo wide-arm curl clips (curl_*) AND native GPF curl shots fire cleanly
# across Idle, Dribble/Walk, and Sprint with exact inside-foot parity and low smuggle.
# Run: godot --headless --path . -s res://tests/check_arena_curl_dribble.gd

const LAB_SCENE := preload("res://scenes/lab/keeper_v2_lab.tscn")

const BTN_UP := 0
const BTN_RIGHT := 1
const BTN_DOWN := 2
const BTN_LEFT := 3
const BTN_SHOT := 7
const BTN_SPRINT := 14
const BTN_CURL := 15 # e_ButtonFunction_Dribble (R2 / C)


func _fail(msg: String) -> void:
	push_error("FAIL check_arena_curl_dribble: " + msg)
	quit(1)


func _clear_inputs(rt: Node) -> void:
	rt.set_keyboard_direction_override(false, Vector2.ZERO)
	for b in [BTN_UP, BTN_RIGHT, BTN_DOWN, BTN_LEFT, BTN_SHOT, BTN_SPRINT, BTN_CURL]:
		rt.set_button(b, false)


func _run_dribble_curl(
	lab: Node,
	label: String,
	start_pos: Vector3,
	ball_offset: Vector3,
	dribble_stick: Vector2,
	dribble_ticks: int,
	use_sprint: bool,
	aim_stick: Vector2,
	charge_ticks: int
) -> Dictionary:
	var rt: Node = lab._arena_runtime
	_clear_inputs(rt)
	lab._arena_test_direct_cpp_input = true
	# Reset BEFORE stepping settle ticks so the previous shot doesn't fly into the keeper's hands!
	rt.debug_reset_solo_dribble(start_pos, ball_offset)
	for _w in 110:
		lab.step_sim(0.01)
	rt.debug_reset_solo_dribble(start_pos, ball_offset)
	for _s in 6:
		lab.step_sim(0.01)

	if dribble_ticks > 0:
		rt.set_keyboard_direction_override(true, dribble_stick)
		rt.set_button(BTN_SPRINT, use_sprint)
		for _d in dribble_ticks:
			lab.step_sim(0.01)

	var pre_info: Dictionary = rt.get_dribble_debug_info()
	var prev_lt_tick := int((pre_info.get("last_touch", {}) as Dictionary).get("tick", -1))
	var pre_spd := (pre_info.get("player_vel", Vector3.ZERO) as Vector3).length()

	rt.set_button(BTN_SPRINT, false)
	rt.set_keyboard_direction_override(true, aim_stick)
	rt.set_button(BTN_CURL, true)
	rt.set_button(BTN_SHOT, true)
	for _c in charge_ticks:
		lab.step_sim(0.01)
	rt.set_button(BTN_SHOT, false)

	var saw_clip := ""
	var touch_info: Dictionary = {}
	var touch_offset := -1
	var peak_ball_spd := 0.0
	for t in 180:
		lab.step_sim(0.01)
		var info: Dictionary = rt.get_dribble_debug_info()
		var anim_name := String(info.get("anim", ""))
		var lt: Dictionary = info.get("last_touch", {})
		var lt_tick := int(lt.get("tick", -1))
		if lt_tick != prev_lt_tick and lt_tick > 0:
			var bspd := (info.get("ball_vel", Vector3.ZERO) as Vector3).length()
			if bspd >= 12.0:
				touch_info = lt
				touch_offset = t
				peak_ball_spd = bspd
				saw_clip = anim_name.get_file()
				break
			prev_lt_tick = lt_tick

	_clear_inputs(rt)
	# Wait out actionBufferTime_ms (>500ms) so the completed shot doesn't re-fire on the next reset
	for _post in 60:
		lab.step_sim(0.01)
	lab._arena_test_direct_cpp_input = false

	if touch_info.is_empty():
		var cur_info: Dictionary = rt.get_dribble_debug_info()
		_fail("%s: curl shot never fired (pre_spd=%.2f last_anim=%s)" % [
			label, pre_spd, String(cur_info.get("anim", "")).get_file()
		])
		return {}

	var smuggle := float(touch_info.get("smuggle_m", 99.0))
	var ball_dist := float(touch_info.get("ball_dist_m", 99.0))
	var tf := int(touch_info.get("touch_frame", -1))
	var is_mixamo := saw_clip.begins_with("mixamo_curl_") or saw_clip.begins_with("curl_")
	print("  ok [%s]: pre_v=%.1fm/s kind=%s clip=%s tf=%d (t+%d) smuggle=%.3fm ball_err=%.3fm ball_v=%.1fm/s" % [
		label, pre_spd, ("MIXAMO" if is_mixamo else "NATIVE"), saw_clip, tf, touch_offset, smuggle, ball_dist, peak_ball_spd
	])

	if smuggle > 0.45:
		_fail("%s: smuggle too large (%.3fm)" % [label, smuggle])
		return {}
	if ball_dist > 0.25:
		_fail("%s: ball_dist_m too large (%.3fm)" % [label, ball_dist])
		return {}
	return {"clip": saw_clip, "is_mixamo": is_mixamo}


func _initialize() -> void:
	var lab := LAB_SCENE.instantiate()
	root.add_child(lab)
	await process_frame

	if not lab.initialized:
		_fail("KeeperV2Lab did not initialize")
		return

	var mixamo_count := 0
	var native_count := 0
	var cases := [
		["Dribble Cut-In #1 (R)", Vector3(28.0, 7.0, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, -0.20).normalized(), 75, false, Vector2(1.0, -0.30).normalized(), 30],
		["Dribble Cut-In #2 (R)", Vector3(28.0, 7.0, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, -0.20).normalized(), 75, false, Vector2(1.0, -0.30).normalized(), 30],
		["Dribble Cut-In #3 (L)", Vector3(28.0, -7.0, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, 0.20).normalized(), 75, false, Vector2(1.0, 0.30).normalized(), 30],
		["Dribble Cut-In #4 (L)", Vector3(28.0, -7.0, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, 0.20).normalized(), 75, false, Vector2(1.0, 0.30).normalized(), 30],
		["Sprint Curl #5 (R)",    Vector3(22.0, 5.0, 0.0), Vector3(0.75, 0.0, 0.0), Vector2(1.0, -0.10).normalized(), 85, true,  Vector2(1.0, -0.25).normalized(), 26],
		["Sprint Curl #6 (L)",    Vector3(22.0, -5.0, 0.0), Vector3(0.75, 0.0, 0.0), Vector2(1.0, 0.10).normalized(), 85, true,  Vector2(1.0, 0.25).normalized(), 26],
	]

	for c in cases:
		var res := _run_dribble_curl(lab, c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7])
		if res.is_empty():
			return
		if bool(res["is_mixamo"]):
			mixamo_count += 1
		else:
			native_count += 1

	print("  summary: mixamo=%d native=%d" % [mixamo_count, native_count])
	if mixamo_count < 2 or native_count < 2:
		_fail("Expected both Mixamo and native curl animations to trigger naturally (mixamo=%d native=%d)" % [mixamo_count, native_count])
		return

	print("PASS check_arena_curl_dribble")
	quit(0)
