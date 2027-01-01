extends SceneTree
# Headless verification of upgraded AI open-play shooting, empty-goal finishing,
# contextual shot types (curl, chip over rushing GK, power drive), AI free-kick zones/pause/anim
# routing (inside-foot vs power instep, curled box crosses), and rare AI Panenka penalties.
#
# Run: godot --headless --path . -s res://tests/check_gpf_ai_shots_and_fk.gd

const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")

const SP_FREE_KICK := 3
const SP_PENALTY := 6
const FN_HIGH_PASS := 6
const FN_SHOT := 8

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
	rt.set("human_control", false)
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
	rt.set_controller_setup([])
	rt.restart_match()
	rt.step_fixed(30)
	return rt


func _find_player(rt: Node, team: int, want_gk: bool) -> int:
	for entry in rt.get_player_ids():
		if int(entry.get("team", -1)) == team:
			var is_gk := String(entry.get("role", "")) == "goalkeeper"
			if is_gk == want_gk:
				return int(entry.get("id", -1))
	return -1


func _setup_live_sp(rt: Node, sp_type: int, team: int, spot: Vector3) -> Dictionary:
	var outfield := _find_player(rt, team, false)
	rt.start_open_play(outfield)
	rt.step_fixed(10)
	rt.debug_set_ball(Vector3(spot.x, spot.y, 0.11), Vector3.ZERO)
	rt.step_fixed(1)
	rt.debug_force_set_piece(sp_type, team)
	var snap: Dictionary = rt.get_snapshot()
	for _i in 500:
		rt.step_fixed(10)
		snap = rt.get_snapshot()
		if int(snap.get("referee_set_piece", -1)) == sp_type and bool(snap.get("in_set_piece", false)):
			break
	return snap


func _test_empty_goal_and_open_play_variety() -> void:
	print("-- 1. AI empty-goal finishing (GK pulled far out / behind striker) --")
	var rt := _make_runtime(20270101)
	var striker := _find_player(rt, 0, false)
	var opp_gk := _find_player(rt, 1, true)
	rt.set_solo_arena_duel_mode(true, opp_gk, striker)

	var empty_total := 0
	var empty_on_target := 0
	for rep in 12:
		var dist := 10.0 + float(rep % 4) * 5.0 # 10m, 15m, 20m, 25m
		var y_off := -4.0 + float(rep % 3) * 4.0
		var striker_pos := Vector3(55.0 - dist, y_off, 0.0)
		# Place opposing GK far out of goal (23 m off his line, off to the side) -> real empty net!
		var gk_pos := Vector3(32.0, 9.0 if (y_off <= 0.0) else -9.0, 0.0)
		rt.debug_reset_arena_duel(gk_pos, striker_pos, Vector3(0.65, 0.0, 0.0))
		rt.step_fixed(3)
		var pre_lt := int((rt.get_dribble_debug_info().get("last_touch", {}) as Dictionary).get("tick", -1))
		var launch_pos := Vector3.ZERO
		var fired := false
		for _t in 220:
			rt.step_fixed(1)
			var info: Dictionary = rt.get_dribble_debug_info()
			var lt: Dictionary = info.get("last_touch", {})
			var lt_tick := int(lt.get("tick", -1))
			if lt_tick != pre_lt and lt_tick > 0:
				if int(lt.get("function", -1)) == FN_SHOT and (info.get("ball_vel", Vector3.ZERO) as Vector3).x > 6.0:
					fired = true
					launch_pos = info.get("ball_pos_sim", Vector3.ZERO)
					break
				pre_lt = lt_tick
		if not fired:
			continue
		var prev_pos := launch_pos
		for _f in 220:
			rt.step_fixed(1)
			var bpos: Vector3 = rt.get_dribble_debug_info().get("ball_pos_sim", Vector3.ZERO)
			if prev_pos.x < 55.0 and bpos.x >= 55.0:
				var frac := clampf((55.0 - prev_pos.x) / maxf(bpos.x - prev_pos.x, 1e-5), 0.0, 1.0)
				var cy := lerpf(prev_pos.y, bpos.y, frac)
				var cz := lerpf(prev_pos.z, bpos.z, frac)
				empty_total += 1
				if absf(cy) <= 3.70 and cz <= 2.48:
					empty_on_target += 1
				break
			prev_pos = bpos
	var empty_pct := (float(empty_on_target) / maxf(float(empty_total), 1.0)) * 100.0
	_check(empty_total >= 10 and empty_pct >= 85.0,
		"AI empty-goal accuracy: %d/%d (%.1f%% >= 85%%)" % [empty_on_target, empty_total, empty_pct])

	print("-- 2a. AI chip over rushing goalkeeper (GK 8.5 m off goal line) --")
	rt.debug_set_player_stat(striker, "technical_shot", 0.90)
	rt.debug_set_player_stat(striker, "mental_calmness", 0.88)
	var chip_seen := 0
	var chip_trials := 0
	for rep in 12:
		var striker_pos := Vector3(38.0, -1.5 + float(rep % 3) * 1.5, 0.0)
		var gk_pos := Vector3(46.5, 0.0, 0.0) # 8.5 m off goal line, rushing out ahead of striker
		rt.debug_reset_arena_duel(gk_pos, striker_pos, Vector3(0.65, 0.0, 0.0))
		rt.step_fixed(3)
		var pre_lt := int((rt.get_dribble_debug_info().get("last_touch", {}) as Dictionary).get("tick", -1))
		for _t in 200:
			rt.step_fixed(1)
			var info: Dictionary = rt.get_dribble_debug_info()
			var lt: Dictionary = info.get("last_touch", {})
			var lt_tick := int(lt.get("tick", -1))
			if lt_tick != pre_lt and lt_tick > 0:
				var bv: Vector3 = info.get("ball_vel", Vector3.ZERO)
				if int(lt.get("function", -1)) == FN_SHOT and bv.x > 4.0:
					chip_trials += 1
					var clip := String(info.get("anim", "")).get_file()
					var elev := rad_to_deg(atan2(bv.z, Vector2(bv.x, bv.y).length()))
					if clip.begins_with("mixamo_chip_") or (bv.length() <= 22.0 and elev >= 26.0):
						chip_seen += 1
					break
				pre_lt = lt_tick
	_check(chip_trials >= 8 and chip_seen >= 2,
		"AI chips rushing GK: %d/%d (>= 2 chips)" % [chip_seen, chip_trials])
	rt.queue_free()

	print("-- 2b. AI open-play shot variety (half-space curl & power drive) --")
	var rt2 := _make_runtime(20270102)
	var striker2 := _find_player(rt2, 0, false)
	rt2.set_solo_arena_mode(false, striker2)
	rt2.debug_set_player_stat(striker2, "technical_shot", 0.90)
	rt2.debug_set_player_stat(striker2, "physical_shotpower", 0.88)
	var curl_seen := 0
	var power_seen := 0
	var total_open := 0
	for rep in 18:
		var is_halfspace := (rep < 12)
		# Power-drive trials start just outside 28 m so the AI strides forward at speed before blasting.
		var pos := Vector3(38.0, 7.5 if (rep % 2 == 0) else -7.5, 0.0) if is_halfspace else Vector3(26.0, 1.0, 0.0)
		rt2.start_open_play(striker2)
		rt2.step_fixed(4)
		rt2.debug_reset_solo_dribble(pos, Vector3(0.65, 0.0, 0.0))
		rt2.step_fixed(4)
		var pre_lt := int((rt2.get_dribble_debug_info().get("last_touch", {}) as Dictionary).get("tick", -1))
		for _t in 260:
			rt2.step_fixed(1)
			var info: Dictionary = rt2.get_dribble_debug_info()
			var lt: Dictionary = info.get("last_touch", {})
			var lt_tick := int(lt.get("tick", -1))
			if lt_tick != pre_lt and lt_tick > 0:
				var fn := int(lt.get("function", -1))
				var bv: Vector3 = info.get("ball_vel", Vector3.ZERO)
				if fn == FN_SHOT and bv.x > 6.0:
					total_open += 1
					var clip := String(info.get("anim", "")).get_file()
					var bspin: Vector3 = info.get("ball_rot", Vector3.ZERO)
					if clip.begins_with("mixamo_curl_") or absf(bspin.z) >= 25.0:
						curl_seen += 1
					if bv.length() >= 29.0:
						power_seen += 1
					break
				pre_lt = lt_tick
	_check(total_open >= 12 and curl_seen >= 2 and power_seen >= 2,
		"AI open-play variety (n=%d): curl=%d (>=2), power_drive>=29m/s=%d (>=2)" % [total_open, curl_seen, power_seen])
	rt2.queue_free()


func _test_ai_free_kicks_zones_pause_and_anims() -> void:
	print("-- 3. AI free kicks: pre-kick pause, direct zones (22m & 30m), flank cross, anim routing --")
	var rt := _make_runtime(20270103)

	# 3a. Prime zone (22 m, y = +-7 m so |y| > goalHalfWidth tests fixed wallSideSign)
	var prime_direct := 0
	var prime_paused := 0
	var saw_inside_foot := 0
	var saw_power_instep := 0
	for rep in 16:
		var spot := Vector3(33.0, 7.0 if (rep % 2 == 0) else -7.0, 0.0)
		var snap := _setup_live_sp(rt, SP_FREE_KICK, 0, spot)
		var taker_id := int(snap.get("referee_taker", -1))
		rt.debug_set_player_stat(taker_id, "technical_shot", 0.85)
		rt.debug_set_player_stat(taker_id, "physical_shotpower", 0.88)
		var pre_lt := int((rt.get_dribble_debug_info().get("last_touch", {}) as Dictionary).get("tick", -1))
		var kick_tick := -1
		var anim_seen := ""
		for t in 260:
			rt.step_fixed(1)
			var pose: Dictionary = rt.get_player_pose(taker_id)
			var clip := String(pose.get("anim", "")).get_file()
			if anim_seen == "" and (clip.find("setpiece_penalty_kick") != -1 or clip.find("setpiece_power_kick") != -1):
				anim_seen = clip
			var di: Dictionary = rt.get_dribble_debug_info()
			var lt: Dictionary = di.get("last_touch", {})
			var lt_tick := int(lt.get("tick", -1))
			if lt_tick != pre_lt and lt_tick > 0:
				kick_tick = t
				var fn := int(lt.get("function", -1))
				var bv: Vector3 = di.get("ball_vel", Vector3.ZERO)
				if fn == FN_SHOT and bv.x > 6.0:
					prime_direct += 1
					if anim_seen.find("setpiece_penalty_kick") != -1:
						saw_inside_foot += 1
					elif anim_seen.find("setpiece_power_kick") != -1:
						saw_power_instep += 1
				break
		# Pause (80..130 ticks) + run-up (73 ticks) -> contact should happen after >= 140 ticks.
		if kick_tick >= 130:
			prime_paused += 1

	_check(prime_direct >= 8, "prime FK (22m, y=+-7m) direct shot rate: %d/16 (>= 8)" % prime_direct)
	_check(prime_paused >= 14, "AI FK pre-run-up pause observed: %d/16 (>= 14 with kick_tick >= 130)" % prime_paused)
	_check(saw_inside_foot >= 3 and saw_power_instep >= 1,
		"AI FK anim routing uses both inside-foot (%d >= 3) and power instep (%d >= 1)" % [saw_inside_foot, saw_power_instep])

	# 3b. Long central zone (29.5 m) -> mostly crosses/passes, rare strong power drives (>= 31 m/s)
	var long_direct := 0
	var long_power_fast := 0
	var long_cross_or_pass := 0
	for rep in 16:
		var spot := Vector3(25.5, 4.0 if (rep % 2 == 0) else -4.0, 0.0)
		var snap := _setup_live_sp(rt, SP_FREE_KICK, 0, spot)
		var taker_id := int(snap.get("referee_taker", -1))
		rt.debug_set_player_stat(taker_id, "technical_shot", 0.85)
		rt.debug_set_player_stat(taker_id, "physical_shotpower", 0.90)
		var pre_lt := int((rt.get_dribble_debug_info().get("last_touch", {}) as Dictionary).get("tick", -1))
		for _t in 260:
			rt.step_fixed(1)
			var di: Dictionary = rt.get_dribble_debug_info()
			var lt: Dictionary = di.get("last_touch", {})
			var lt_tick := int(lt.get("tick", -1))
			if lt_tick != pre_lt and lt_tick > 0:
				var fn := int(lt.get("function", -1))
				var bv: Vector3 = di.get("ball_vel", Vector3.ZERO)
				if fn == FN_SHOT and bv.x > 6.0:
					long_direct += 1
					if bv.length() >= 31.0:
						long_power_fast += 1
				else:
					long_cross_or_pass += 1
				break
	_check(long_cross_or_pass >= 7 and long_direct >= 1 and long_power_fast >= 1,
		"long FK (29.5m) balanced: cross/pass=%d/16 (>=7), direct=%d (>=1), power>=31m/s=%d (>=1)" % [
			long_cross_or_pass, long_direct, long_power_fast])

	# 3c. Attacking flank FK (x = 34 m, y = +-24 m) -> packed penalty box (attackers onside + defenders) & curled crosses
	var flank_crosses := 0
	var flank_shots := 0
	var min_att_in_box := 99
	var min_def_in_box := 99
	var min_tight_pairs := 99
	var offside_box_attackers := 0
	for rep in 8:
		var spot := Vector3(34.0, 24.0 if (rep % 2 == 0) else -24.0, 0.0)
		var snap_f := _setup_live_sp(rt, SP_FREE_KICK, 0, spot)
		var taker_f := int(snap_f.get("referee_taker", -1))
		var att_in_box := 0
		var def_in_box := 0
		var deepest_def_x := -999.0
		var second_deepest_def_x := -999.0
		var att_positions: Array[Vector3] = []
		var def_positions: Array[Vector3] = []
		for entry in rt.get_player_ids():
			var pid := int(entry.get("id", -1))
			var t_id := int(entry.get("team", -1))
			var role := String(entry.get("role", ""))
			var ppos: Vector3 = rt.get_player_pose(pid).get("pos", Vector3.ZERO)
			if t_id == 1:
				if ppos.x > deepest_def_x:
					second_deepest_def_x = deepest_def_x
					deepest_def_x = ppos.x
				elif ppos.x > second_deepest_def_x:
					second_deepest_def_x = ppos.x
				if role != "goalkeeper" and ppos.x >= 38.5 and absf(ppos.y) <= 18.0:
					def_in_box += 1
					def_positions.append(ppos)
			elif t_id == 0 and pid != taker_f and role != "goalkeeper":
				if ppos.x >= 38.5 and absf(ppos.y) <= 18.0:
					att_in_box += 1
					att_positions.append(ppos)
		var tight_pairs := 0
		for ap in att_positions:
			if ap.x > second_deepest_def_x + 0.1:
				offside_box_attackers += 1
			var best_d := 999.0
			for dp in def_positions:
				best_d = minf(best_d, Vector2(ap.x - dp.x, ap.y - dp.y).length())
			if best_d <= 2.2:
				tight_pairs += 1
		min_att_in_box = mini(min_att_in_box, att_in_box)
		min_def_in_box = mini(min_def_in_box, def_in_box)
		min_tight_pairs = mini(min_tight_pairs, tight_pairs)

		var pre_lt := int((rt.get_dribble_debug_info().get("last_touch", {}) as Dictionary).get("tick", -1))
		for _t in 260:
			rt.step_fixed(1)
			var di: Dictionary = rt.get_dribble_debug_info()
			var lt: Dictionary = di.get("last_touch", {})
			var lt_tick := int(lt.get("tick", -1))
			if lt_tick != pre_lt and lt_tick > 0:
				var fn := int(lt.get("function", -1))
				if fn == FN_HIGH_PASS:
					flank_crosses += 1
				elif fn == FN_SHOT:
					flank_shots += 1
				break
	_check(min_att_in_box >= 4 and min_def_in_box >= 4 and min_tight_pairs >= 4 and offside_box_attackers == 0,
		"flank FK packs & marks penalty box: min_att=%d (>=4), min_def=%d (>=4), tight_marked=%d (>=4), offside=%d (0)" % [
			min_att_in_box, min_def_in_box, min_tight_pairs, offside_box_attackers])
	_check(flank_shots == 0 and flank_crosses >= 4,
		"attacking flank FK (x=34, y=+-24): 0 shots (%d), crosses=%d/8 (>= 4)" % [flank_shots, flank_crosses])
	rt.queue_free()


func _test_ai_penalty_panenka() -> void:
	print("-- 4. Rare AI Panenka penalty (~7% for technical/calm takers) --")
	var rt := _make_runtime(20270104)
	var panenkas := 0
	var total_pens := 0
	for _rep in 40:
		var snap := _setup_live_sp(rt, SP_PENALTY, 0, Vector3(44.0, 0.0, 0.0))
		var taker_id := int(snap.get("referee_taker", -1))
		rt.debug_set_player_stat(taker_id, "technical_shot", 0.90)
		rt.debug_set_player_stat(taker_id, "mental_calmness", 0.85)
		var pre_lt := int((rt.get_dribble_debug_info().get("last_touch", {}) as Dictionary).get("tick", -1))
		for _t in 280:
			rt.step_fixed(1)
			var di: Dictionary = rt.get_dribble_debug_info()
			var lt: Dictionary = di.get("last_touch", {})
			var lt_tick := int(lt.get("tick", -1))
			if lt_tick != pre_lt and lt_tick > 0:
				var bv: Vector3 = di.get("ball_vel", Vector3.ZERO)
				if int(lt.get("function", -1)) == FN_SHOT and bv.length() > 5.0:
					total_pens += 1
					var elev := rad_to_deg(atan2(bv.z, Vector2(bv.x, bv.y).length()))
					if bv.length() <= 20.5 and elev >= 26.0:
						panenkas += 1
					break
				pre_lt = lt_tick
	_check(total_pens >= 35 and panenkas >= 1 and panenkas <= 10,
		"AI penalty Panenka rare rate: %d/%d (in [1, 10])" % [panenkas, total_pens])
	rt.queue_free()


func _run() -> void:
	_test_empty_goal_and_open_play_variety()
	_test_ai_free_kicks_zones_pause_and_anims()
	_test_ai_penalty_panenka()

	if failures.is_empty():
		print("CHECK PASS: gpf ai shots and fk")
		quit(0)
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		quit(1)
