extends SceneTree
# Headless verification for:
#   1. Attacking flank cross on B / A (e_ButtonFunction_HighPass):
#      - Running down the flank with stick along touchline auto-crosses into the penalty box
#        with natural foot-driven curl.
#      - Charge scales near-post -> far-post delivery.
#      - Pulling stick explicitly backwards falls back to normal high pass away from box.
#      - Off-flank / own-half B remains a normal high pass along stick.
#   2. Lofted through pass on L1 + Y / Q + W (Switch + LongPass):
#      - Short delivery (<= 18 m): uses chip-shot animation (mixamo_chip_*) + airborne backspin arc.
#      - Long delivery (> 18 m): uses standard HighPass animation + long lofted through arc.
#   3. Set-piece cross curl (Free Kick & Corner):
#      - Run-up left/right curl bends the cross strongly (matching free-kick shot spin ~96 rad/s).
#      - Stick-Y height control (Up = lower, Down = higher) stays active on set-piece crosses.
#
# Run: godot --headless --path . -s res://tests/check_gpf_cross_and_lofted_through.gd

const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")

const BTN_UP := 0
const BTN_RIGHT := 1
const BTN_DOWN := 2
const BTN_LEFT := 3
const BTN_LONG_PASS := 4
const BTN_HIGH_PASS := 5
const BTN_SHORT_PASS := 6
const BTN_SHOT := 7
const BTN_SWITCH := 12
const BTN_SPRINT := 14

const FN_LONG_PASS := 5
const FN_HIGH_PASS := 6
const SP_FREE_KICK := 3
const SP_CORNER := 4

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("  ok: ", msg)
	else:
		failures.append(msg)
		print("  FAIL: ", msg)


func _make_runtime(seed_val: int) -> Node:
	var package := MatchPackageFixture.build("", 7633, 8590, {"duration": 0.0})
	if package.is_empty():
		_check(false, "match package built")
		return null
	var rt: Node = ClassDB.instantiate("GpfRuntimeNode")
	rt.set("manual_step", true)
	rt.set("human_control", true)
	rt.set("match_duration", 0.0)
	rt.set("seed", seed_val)
	if not bool(rt.set_match_package(package)):
		_check(false, "match package accepted: " + String(rt.get_last_error()))
		return null
	get_root().add_child(rt)
	rt.start_runtime_now()
	if not bool(rt.is_runtime_ready()):
		_check(false, "runtime ready: " + String(rt.get_last_error()))
		return null
	rt.set_controller_setup([{"side": -1, "kind": "keyboard", "slot": -1}])
	rt.restart_match()
	rt.step_fixed(30)
	return rt


func _clear_inputs(rt: Node) -> void:
	rt.set_keyboard_direction_override(false, Vector2.ZERO)
	for b in [BTN_UP, BTN_RIGHT, BTN_DOWN, BTN_LEFT, BTN_LONG_PASS, BTN_HIGH_PASS, BTN_SHORT_PASS, BTN_SHOT, BTN_SWITCH, BTN_SPRINT]:
		rt.set_button(b, false)


func _find_outfield(rt: Node, team: int, preferred_role: String = "") -> int:
	var fallback := -1
	for entry in rt.get_player_ids():
		if int(entry.get("team", -1)) != team:
			continue
		var role := String(entry.get("role", ""))
		if role == "goalkeeper":
			continue
		var pid := int(entry.get("id", -1))
		if fallback < 0:
			fallback = pid
		if not preferred_role.is_empty() and role.find(preferred_role) >= 0:
			return pid
	return fallback


func _fire_open_play_kick(
	rt: Node,
	passer_id: int,
	start_pos: Vector3,
	facing_offset: Vector3,
	aim_dir: Vector2,
	btn: int,
	charge_ticks: int,
	hold_switch: bool = false
) -> Dictionary:
	_clear_inputs(rt)
	rt.start_open_play(passer_id)
	rt.step_fixed(4)
	rt.debug_reset_solo_dribble(start_pos, facing_offset)
	rt.step_fixed(12)

	var pre: Dictionary = rt.get_dribble_debug_info()
	var prev_lt_tick := int((pre.get("last_touch", {}) as Dictionary).get("tick", -1))

	if aim_dir.length() > 0.05:
		rt.set_keyboard_direction_override(true, aim_dir.normalized())
	if hold_switch:
		rt.set_button(BTN_SWITCH, true)
		rt.step_fixed(1)
	rt.set_button(btn, true)
	rt.step_fixed(charge_ticks)
	rt.set_button(btn, false)
	if hold_switch:
		rt.set_button(BTN_SWITCH, false)

	var struck := false
	var vel := Vector3.ZERO
	var spin_z := 0.0
	var func_type := -1
	var anim_name := ""
	var selected_after := -1
	var max_z := 0.0
	var land_pos := Vector3.ZERO
	var landed := false

	for _i in 260:
		rt.step_fixed(1)
		var info: Dictionary = rt.get_dribble_debug_info()
		var lt: Dictionary = info.get("last_touch", {})
		var lt_tick := int(lt.get("tick", -1))
		var bpos: Vector3 = info.get("ball_pos_sim", Vector3.ZERO)
		var bvel: Vector3 = info.get("ball_vel", Vector3.ZERO)
		if not struck:
			if lt_tick != prev_lt_tick and lt_tick > 0:
				var lfunc := int(lt.get("function", -1))
				if int(lt.get("player_id", -1)) == passer_id and (lfunc == FN_HIGH_PASS or lfunc == FN_LONG_PASS) and bvel.length() >= 7.0:
					struck = true
					vel = bvel
					spin_z = float(info.get("ball_spin_z", 0.0))
					func_type = lfunc
					anim_name = String(lt.get("anim", ""))
					selected_after = int(rt.get_human_player_id())
					max_z = bpos.z
				prev_lt_tick = lt_tick
		else:
			if bpos.z > max_z:
				max_z = bpos.z
			if not landed and max_z > 1.0 and bpos.z <= 0.35:
				landed = true
				land_pos = bpos
				break

	_clear_inputs(rt)
	return {
		"struck": struck,
		"vel": vel,
		"v0": vel.length(),
		"v2d": Vector2(vel.x, vel.y).length(),
		"vz": vel.z,
		"spin_z": spin_z,
		"func": func_type,
		"anim": anim_name,
		"selected_after": selected_after,
		"max_z": max_z,
		"landed": landed,
		"land_pos": land_pos,
	}


func _test_flank_cross() -> void:
	print("-- 1. Attacking flank cross (B / A) --")
	var rt := _make_runtime(20270201)
	if rt == null:
		return
	var passer := _find_outfield(rt, 0, "mid")
	_check(passer >= 0, "found passer id=%d" % passer)

	# 1a. Running down LEFT wing (+Y = +26, x = +42) with stick straight along touchline (+1, 0):
	#     MUST auto-cross inward into the penalty box (vel.y < -6, vz > 5) with natural curl!
	var near_cross := _fire_open_play_kick(rt, passer, Vector3(42.0, 26.0, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, 0.0), BTN_HIGH_PASS, 8)
	_check(bool(near_cross["struck"]), "flank tap cross struck (v0=%.2f m/s, anim=%s)" % [float(near_cross["v0"]), String(near_cross["anim"])])
	_check(int(near_cross["func"]) == FN_HIGH_PASS, "flank cross fired HighPass (got %d)" % int(near_cross["func"]))
	var nv: Vector3 = near_cross["vel"]
	_check(nv.y < -6.0 and nv.z > 5.0,
		"flank cross with touchline stick (+1,0) aims inward into box & airborne (vel=%s)" % str(nv))
	_check(absf(float(near_cross["spin_z"])) >= 28.0,
		"flank cross has natural foot-driven curl (|spin_z|=%.1f >= 28 rad/s)" % absf(float(near_cross["spin_z"])))

	# 1b. Firm hold from the same wing targets deeper across the box (higher speed / further toward far post)
	var far_cross := _fire_open_play_kick(rt, passer, Vector3(42.0, 26.0, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, 0.0), BTN_HIGH_PASS, 42)
	var fv: Vector3 = far_cross["vel"]
	_check(bool(far_cross["struck"]) and fv.y < -10.0 and fv.z > 6.0,
		"firm flank cross whips deep across the box (vel=%s, spin_z=%.1f)" % [str(fv), float(far_cross["spin_z"])])
	_check(float(far_cross["v2d"]) > float(near_cross["v2d"]) + 1.5,
		"firm cross (%.2f m/s) carries deeper than tap near-post cross (%.2f m/s)" % [float(far_cross["v2d"]), float(near_cross["v2d"])])

	# 1c. Pulling stick explicitly BACKWARDS (-1, 0) from the flank MUST NOT cross into box
	var back_pass := _fire_open_play_kick(rt, passer, Vector3(42.0, 26.0, 0.0), Vector3(-0.65, 0.0, 0.0), Vector2(-1.0, 0.0), BTN_HIGH_PASS, 22)
	var bv: Vector3 = back_pass["vel"]
	_check(bool(back_pass["struck"]) and bv.x < -3.0,
		"explicit backward stick on flank plays backward high pass (vel=%s)" % str(bv))

	# 1d. Own-half central position: B stays normal high pass along stick (+1, 0)
	var mid_lob := _fire_open_play_kick(rt, passer, Vector3(-16.0, 0.0, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, 0.0), BTN_HIGH_PASS, 24)
	var mv: Vector3 = mid_lob["vel"]
	_check(bool(mid_lob["struck"]) and mv.x > 8.0 and absf(mv.y) < 8.0 and mv.z > 4.0,
		"own-half B plays normal forward high pass along stick (vel=%s)" % str(mv))

	rt.queue_free()


func _test_lofted_through_pass() -> void:
	print("-- 2. Lofted through pass (L1 + Y / Q + W) --")
	var rt := _make_runtime(20270202)
	if rt == null:
		return
	var passer := _find_outfield(rt, 0, "mid")
	_check(passer >= 0, "found passer id=%d" % passer)

	# 2a. Short lofted through pass (tap Q + W from x = -4 aimed forward at nearby runner <= 18 m):
	#     MUST fire HighPass with chip animation (mixamo_chip_*), airborne arc, soft pace.
	var short_lob := _fire_open_play_kick(rt, passer, Vector3(-4.0, 0.0, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, 0.0), BTN_LONG_PASS, 8, true)
	var sv: Vector3 = short_lob["vel"]
	var sanim := String(short_lob["anim"])
	_check(bool(short_lob["struck"]), "short Q+W struck (vel=%s, anim=%s, max_z=%.2f)" % [str(sv), sanim, float(short_lob["max_z"])])
	_check(int(short_lob["func"]) == FN_HIGH_PASS, "short Q+W runs HighPass branch (got %d)" % int(short_lob["func"]))
	_check(sv.z >= 5.0 and float(short_lob["max_z"]) >= 1.8,
		"short Q+W clears defenders airborne (vz=%.2f, max_z=%.2f)" % [sv.z, float(short_lob["max_z"])])
	_check(sanim.find("chip") >= 0,
		"short Q+W uses chip-shot animation (got '%s')" % sanim)

	# 2b. Long lofted through pass (firm hold Q + W from own half x = -22 aimed forward > 18 m):
	#     MUST fire HighPass with standard HighPass animation (NOT chip), stronger long arc.
	var long_lob := _fire_open_play_kick(rt, passer, Vector3(-22.0, 0.0, 0.0), Vector3(0.65, 0.0, 0.0), Vector2(1.0, 0.0), BTN_LONG_PASS, 44, true)
	var lv: Vector3 = long_lob["vel"]
	var lanim := String(long_lob["anim"])
	_check(bool(long_lob["struck"]), "long Q+W struck (vel=%s, anim=%s, max_z=%.2f)" % [str(lv), lanim, float(long_lob["max_z"])])
	_check(int(long_lob["func"]) == FN_HIGH_PASS, "long Q+W runs HighPass branch (got %d)" % int(long_lob["func"]))
	_check(lanim.find("chip") < 0,
		"long Q+W (> 18 m) keeps standard HighPass animation (got '%s')" % lanim)
	_check(float(long_lob["v2d"]) > float(short_lob["v2d"]) + 2.5,
		"long Q+W (%.2f m/s) travels significantly farther than short chip Q+W (%.2f m/s)" % [float(long_lob["v2d"]), float(short_lob["v2d"])])

	rt.queue_free()


func _setup_set_piece(rt: Node, sp_type: int, spot: Vector3) -> void:
	_clear_inputs(rt)
	var outfield := _find_outfield(rt, 0)
	rt.start_open_play(outfield)
	rt.step_fixed(12)
	rt.debug_set_ball(Vector3(spot.x, spot.y, 0.11), Vector3.ZERO)
	rt.step_fixed(1)
	rt.debug_force_set_piece(sp_type, 0)
	for _i in 500:
		rt.step_fixed(10)
		var snap: Dictionary = rt.get_snapshot()
		if int(snap.get("referee_set_piece", -1)) == sp_type and bool(snap.get("in_set_piece", false)):
			break
	rt.step_fixed(5)


func _fire_set_piece_cross(
	rt: Node,
	sp_type: int,
	spot: Vector3,
	charge_ticks: int,
	hold_vert_btn: int = -1,
	runup_curl_btn: int = -1,
	runup_ticks: int = 55
) -> Dictionary:
	_setup_set_piece(rt, sp_type, spot)
	var di0: Dictionary = rt.get_dribble_debug_info()
	var prev_lt := int((di0.get("last_touch", {}) as Dictionary).get("tick", -1))

	if hold_vert_btn >= 0:
		rt.set_button(hold_vert_btn, true)
	rt.set_button(BTN_HIGH_PASS, true)
	rt.step_fixed(charge_ticks)
	rt.set_button(BTN_HIGH_PASS, false)
	if hold_vert_btn >= 0:
		rt.set_button(hold_vert_btn, false)

	var launched := false
	var launch_vel := Vector3.ZERO
	var launch_pos := Vector3.ZERO
	var spin_z := 0.0
	var pos_after_1s := Vector3.ZERO
	var ticks_after_launch := 0

	for t in 260:
		if runup_curl_btn >= 0:
			rt.set_button(runup_curl_btn, t < runup_ticks and not launched)
		rt.step_fixed(1)
		var di: Dictionary = rt.get_dribble_debug_info()
		var bp: Vector3 = di.get("ball_pos_sim", Vector3.ZERO)
		var bv: Vector3 = di.get("ball_vel", Vector3.ZERO)
		var lt: Dictionary = di.get("last_touch", {})
		var lt_tick := int(lt.get("tick", -1))
		if not launched and lt_tick != prev_lt and lt_tick > 0 and bv.length() > 4.0:
			launched = true
			launch_vel = bv
			launch_pos = bp
			spin_z = float(di.get("ball_spin_z", 0.0))
			if runup_curl_btn >= 0:
				rt.set_button(runup_curl_btn, false)
		elif launched:
			ticks_after_launch += 1
			if ticks_after_launch == 100:
				pos_after_1s = bp
				break

	_clear_inputs(rt)
	# Measure signed lateral deflection relative to initial horizontal launch heading
	var dir2d := Vector2(launch_vel.x, launch_vel.y).normalized()
	var left_perp := Vector2(-dir2d.y, dir2d.x)
	var disp := Vector2(pos_after_1s.x - launch_pos.x, pos_after_1s.y - launch_pos.y)
	var lateral_bend := disp.dot(left_perp)
	return {
		"launched": launched,
		"vel": launch_vel,
		"spin_z": spin_z,
		"lateral_bend": lateral_bend,
	}


func _test_set_piece_cross_curl() -> void:
	print("-- 3. Free kick & corner cross curl + stickY height --")
	var rt := _make_runtime(20270203)
	if rt == null:
		return

	# 3a. Free kick cross from wide right (32, -20)
	var fk_spot := Vector3(32.0, -20.0, 0.0)
	var fk_base := _fire_set_piece_cross(rt, SP_FREE_KICK, fk_spot, 36, -1, -1, 0)
	var fk_left := _fire_set_piece_cross(rt, SP_FREE_KICK, fk_spot, 36, -1, BTN_LEFT, 55)
	var fk_right := _fire_set_piece_cross(rt, SP_FREE_KICK, fk_spot, 36, -1, BTN_RIGHT, 55)
	_check(bool(fk_left["launched"]) and float(fk_left["spin_z"]) >= 65.0 and float(fk_left["lateral_bend"]) >= 1.2,
		"FK cross LEFT curl: spin_z=%+.1f (>=65) bend=%+.2fm (>=+1.2m)" % [float(fk_left["spin_z"]), float(fk_left["lateral_bend"])])
	_check(bool(fk_right["launched"]) and float(fk_right["spin_z"]) <= -65.0 and float(fk_right["lateral_bend"]) <= -1.2,
		"FK cross RIGHT curl: spin_z=%+.1f (<=-65) bend=%+.2fm (<=-1.2m)" % [float(fk_right["spin_z"]), float(fk_right["lateral_bend"])])
	_check(bool(fk_base["launched"]) and absf(float(fk_base["spin_z"])) < 5.0,
		"FK cross neutral stays straight (spin_z=%+.1f)" % float(fk_base["spin_z"]))

	# 3b. Stick-Y height control stays active on FK cross (DOWN lifts higher than UP)
	var fk_up := _fire_set_piece_cross(rt, SP_FREE_KICK, fk_spot, 32, BTN_UP, -1, 0)
	var fk_down := _fire_set_piece_cross(rt, SP_FREE_KICK, fk_spot, 32, BTN_DOWN, -1, 0)
	var vz_up := (fk_up["vel"] as Vector3).z
	var vz_down := (fk_down["vel"] as Vector3).z
	_check(bool(fk_up["launched"]) and bool(fk_down["launched"]) and vz_down > vz_up + 1.8,
		"FK cross stick-Y height preserved: DOWN vz=%.2f > UP vz=%.2f + 1.8" % [vz_down, vz_up])

	# 3c. Corner kick cross curl (run-up LEFT & RIGHT)
	var corner_spot := Vector3(54.5, 35.5, 0.0)
	var c_base := _fire_set_piece_cross(rt, SP_CORNER, corner_spot, 42, -1, -1, 0)
	var c_left := _fire_set_piece_cross(rt, SP_CORNER, corner_spot, 42, -1, BTN_LEFT, 55)
	var c_right := _fire_set_piece_cross(rt, SP_CORNER, corner_spot, 42, -1, BTN_RIGHT, 55)
	_check(bool(c_left["launched"]) and float(c_left["spin_z"]) >= 65.0 and float(c_left["lateral_bend"]) >= 1.2,
		"Corner cross LEFT curl: spin_z=%+.1f (>=65) bend=%+.2fm (>=+1.2m)" % [float(c_left["spin_z"]), float(c_left["lateral_bend"])])
	_check(bool(c_right["launched"]) and float(c_right["spin_z"]) <= -65.0 and float(c_right["lateral_bend"]) <= -1.2,
		"Corner cross RIGHT curl: spin_z=%+.1f (<=-65) bend=%+.2fm (<=-1.2m)" % [float(c_right["spin_z"]), float(c_right["lateral_bend"])])
	_check(bool(c_base["launched"]) and absf(float(c_base["spin_z"])) < 5.0,
		"Corner cross neutral stays straight (spin_z=%+.1f)" % float(c_base["spin_z"]))

	rt.queue_free()


func _run() -> void:
	_test_flank_cross()
	_test_lofted_through_pass()
	_test_set_piece_cross_curl()

	if failures.is_empty():
		print("CHECK PASS: gpf_cross_and_lofted_through")
		quit(0)
	else:
		print("CHECK FAIL: gpf_cross_and_lofted_through (", failures.size(), " failures)")
		for f in failures:
			print("  - ", f)
		quit(1)
