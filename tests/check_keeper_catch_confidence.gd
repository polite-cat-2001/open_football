extends SceneTree
# Headless verification & reproduction suite for Keeper V2 standing catch confidence:
# Ensures mixamo_catch_scoop, mixamo_catch_middle, mixamo_catch_head, and mixamo_catch_top_jump:
#   1. Are ONLY selected when the keeper has genuine certainty of catching the ball cleanly
#      (never for PARRY_CLOSE, never for fast/wide/contested shots, never when a striker rounds the GK).
#   2. Always switch to appropriate active saves (parry_close, parry_side, tip_over, collapse, dive, foot block)
#      when clean catch certainty is not met.
#   3. If a standing catch is invalidated mid-clip (e.g. sudden deflection or striker touch away),
#      abort cleanly instead of playing the empty-handed ball-cradle tail.
#   4. Still cleanly trigger and catch genuine calm straight shots across all 4 height bands.

const FIXTURE = preload("res://tests/match_package_fixture.gd")

const STANDING_CATCH_CLIPS := {
	"mixamo_catch_scoop.anim": 68,
	"mixamo_catch_middle.anim": 28,
	"mixamo_catch_head.anim": 36,
	"mixamo_catch_top_jump.anim": 72,
}

var _failures: Array[String] = []


func _check(cond: bool, msg: String) -> void:
	if cond:
		print("[PASS] " + msg)
	else:
		printerr("[FAIL] " + msg)
		_failures.append(msg)


func _make_arena_runtime(seed_val: int) -> Dictionary:
	var pkg := FIXTURE.build("", 7633, 8590, {"duration": 0.0})
	var rt: Node = ClassDB.instantiate("GpfRuntimeNode")
	rt.set("auto_start_match", false)
	rt.set("manual_step", true)
	rt.set("human_control", false)
	rt.set("match_duration", 0.0)
	rt.set("seed", seed_val)
	if not bool(rt.set_match_package(pkg)):
		_check(false, "match package rejected: " + String(rt.get_last_error()))
		return {}
	get_root().add_child(rt)
	rt.start_runtime_now()
	if not bool(rt.is_runtime_ready()):
		_check(false, "runtime failed ready: " + String(rt.get_last_error()))
		return {}
	rt.restart_match()
	rt.step_fixed(20)
	var gk_id := -1
	var striker_id := -1
	for e in rt.get_player_ids():
		var team := int(e.get("team", -1))
		var role := String(e.get("role", ""))
		if team == 1 and role == "goalkeeper":
			gk_id = int(e.get("id", -1))
		elif team == 0 and role != "goalkeeper" and striker_id < 0:
			striker_id = int(e.get("id", -1))
	return {"rt": rt, "gk": gk_id, "striker": striker_id}


func _reset_cannon(ctx: Dictionary, ball_pos: Vector3, ball_vel: Vector3) -> void:
	var rt: Node = ctx["rt"]
	rt.set_solo_arena_duel_mode(true, ctx["striker"], ctx["gk"])
	rt.set_cpp_keeper_v2_enabled(true)
	rt.debug_reset_arena_duel(Vector3(22.0, -14.0, 0.0), Vector3(53.5, 0.0, 0.0), Vector3(-16.0, 0.0, 0.0))
	rt.step_fixed(18)
	rt.debug_set_last_touch_team(0)
	rt.debug_set_ball(ball_pos, ball_vel)


func _run_cannon_shot(ctx: Dictionary, label: String, ball_pos: Vector3, ball_vel: Vector3, ticks: int = 220) -> Dictionary:
	_reset_cannon(ctx, ball_pos, ball_vel)
	var rt: Node = ctx["rt"]
	var gk_id: int = ctx["gk"]
	var clips_seen: Array[String] = []
	var archs_seen: Array[int] = []
	var standing_catch_clip := ""
	var max_frame_without_catch := -1
	var caught := false
	var goal := false
	var deflected := false
	var prev_bv := ball_vel

	for _t in ticks:
		rt.step_fixed(1)
		var snap: Dictionary = rt.get_snapshot()
		var pose: Dictionary = rt.get_player_pose(gk_id)
		var anim := String(pose.get("anim", "")).get_file()
		var fr := int(pose.get("frame", 0))
		var arch := int(pose.get("gk_archetype", 0))
		var held := (int(snap.get("ball_retainer", -1)) == gk_id)
		var bv: Vector3 = snap.get("ball_vel", Vector3.ZERO)

		if not anim.is_empty() and not clips_seen.has(anim):
			clips_seen.append(anim)
		if arch > 1 and not archs_seen.has(arch):
			archs_seen.append(arch)
		if held:
			caught = true
		if bool(snap.get("goal_scored", false)):
			goal = true
		var bp: Vector3 = snap.get("ball_pos", Vector3.ZERO)
		var gkp: Vector3 = pose.get("pos", Vector3.ZERO)
		if not caught and prev_bv.x > 3.0 and bv.x < prev_bv.x - 4.0 and (bp - gkp).length() < 3.0:
			deflected = true
		if STANDING_CATCH_CLIPS.has(anim):
			standing_catch_clip = anim
			if not caught and fr > max_frame_without_catch:
				max_frame_without_catch = fr
		prev_bv = bv

	var touch_f := int(STANDING_CATCH_CLIPS.get(standing_catch_clip, 999))
	var empty_cradle := (not standing_catch_clip.is_empty()) and (not caught) and (max_frame_without_catch > touch_f + 12)
	print("  [%s] caught=%s deflected=%s goal=%s archs=%s clips=%s maxEmptyF=%d" % [
		label, str(caught), str(deflected), str(goal), str(archs_seen), str(clips_seen), max_frame_without_catch
	])
	return {
		"caught": caught,
		"deflected": deflected,
		"goal": goal,
		"clips": clips_seen,
		"archs": archs_seen,
		"standing_clip": standing_catch_clip,
		"max_empty_frame": max_frame_without_catch,
		"empty_cradle": empty_cradle,
	}


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var ctx := _make_arena_runtime(20261229)
	if ctx.is_empty():
		quit(1)
		return

	print("=== 1. Non-catch / uncertain shots MUST NOT play standing catch clips ===")
	var uncertain_cases := [
		{"name": "Hard chest shot (Preset 1)",       "pos": Vector3(39.0,  0.00, 0.35), "vel": Vector3(21.0,  0.00, 3.6)},
		{"name": "Hard chest slightly off-center",   "pos": Vector3(39.0,  0.55, 0.30), "vel": Vector3(22.5,  0.10, 3.2)},
		{"name": "Fast high off-center shot",        "pos": Vector3(39.0,  0.65, 0.25), "vel": Vector3(21.5,  0.20, 6.2)},
		{"name": "Fast low off-center shot",         "pos": Vector3(41.0,  0.55, 0.15), "vel": Vector3(19.5,  0.18, 0.2)},
		{"name": "Glancing medium shot past body",   "pos": Vector3(41.0, -0.75, 0.25), "vel": Vector3(17.0, -0.30, 2.2)},
		{"name": "Close point-blank chest rocket",   "pos": Vector3(47.0,  0.35, 0.30), "vel": Vector3(23.0,  0.15, 2.1)},
		{"name": "High fast shot above head",        "pos": Vector3(40.0,  0.10, 0.25), "vel": Vector3(23.5,  0.10, 6.5)},
	]
	for c in uncertain_cases:
		var r := _run_cannon_shot(ctx, c["name"], c["pos"], c["vel"])
		var bad_clip := (not String(r["standing_clip"]).is_empty()) and (not bool(r["caught"]))
		_check(not bad_clip, "%s: no false standing catch clip when uncaught (clip=%s)" % [c["name"], r["standing_clip"]])
		_check(not bool(r["empty_cradle"]), "%s: no empty-handed cradle tail" % c["name"])

	print("=== 2. Sudden mid-flight deflection / redirection after standing catch begins ===")
	_reset_cannon(ctx, Vector3(44.0, 0.0, 0.14), Vector3(11.5, 0.0, 0.0))
	var rt: Node = ctx["rt"]
	var gk_id: int = ctx["gk"]
	var triggered_scoop := false
	var diverted := false
	var max_f_after_divert := -1
	var exited_cleanly := false
	for _t in 260:
		rt.step_fixed(1)
		var pose: Dictionary = rt.get_player_pose(gk_id)
		var snap: Dictionary = rt.get_snapshot()
		var anim := String(pose.get("anim", "")).get_file()
		var fr := int(pose.get("frame", 0))
		var st := int(pose.get("gk_state", 0))
		var bp: Vector3 = snap.get("ball_pos", Vector3.ZERO)
		if anim == "mixamo_catch_scoop.anim":
			triggered_scoop = true
			if not diverted and fr >= 22:
				# Suddenly deflect ball sideways past the keeper (as if a striker tapped it around him!)
				rt.debug_set_ball(bp + Vector3(0.0, 1.35, 0.0), Vector3(8.5, 4.5, 0.1))
				diverted = true
			elif diverted:
				max_f_after_divert = maxi(max_f_after_divert, fr)
		elif diverted and (st == 0 or st == 1 or st == 8 or anim == "mixamo_gk_idle.anim" or anim.begins_with("mixamo_body_block") or anim.begins_with("mixamo_diving")):
			exited_cleanly = true
			break
	print("  [Deflected mid-scoop] triggered=%s diverted=%s maxF=%d exited=%s" % [
		str(triggered_scoop), str(diverted), max_f_after_divert, str(exited_cleanly)
	])
	_check(triggered_scoop and diverted, "Deflection test: scoop started and ball was diverted sideways")
	_check(exited_cleanly and max_f_after_divert <= 82, "Deflection test: aborted standing scoop before empty cradle (maxF=%d)" % max_f_after_divert)

	print("=== 3. 1v1 Striker rounding / dribbling past GK MUST NOT trigger standing catch clips ===")
	rt.set_solo_arena_duel_mode(true, ctx["striker"], ctx["gk"])
	rt.set_cpp_keeper_v2_enabled(true)
	rt.debug_reset_arena_duel(Vector3(45.5, 0.3, 0.0), Vector3(53.5, 0.0, 0.0), Vector3(-7.4, 0.3, 0.0))
	rt.step_fixed(10)
	# Simulate striker knocking ball past the keeper's side while running around him (1v1 round)
	rt.debug_set_last_touch_team(0)
	rt.debug_set_ball(Vector3(49.5, 0.6, 0.12), Vector3(6.8, 3.4, 0.0))
	var round_bad_clip := ""
	var round_caught := false
	for _t in 140:
		rt.step_fixed(1)
		var snap: Dictionary = rt.get_snapshot()
		var pose: Dictionary = rt.get_player_pose(gk_id)
		var anim := String(pose.get("anim", "")).get_file()
		if int(snap.get("ball_retainer", -1)) == gk_id:
			round_caught = true
		if STANDING_CATCH_CLIPS.has(anim) and not round_caught:
			round_bad_clip = anim
	_check(round_bad_clip.is_empty() or round_caught, "1v1 round-the-GK: no uncaught standing catch clip (clip=%s caught=%s)" % [round_bad_clip, str(round_caught)])

	print("=== 4. Clean calm straight shots SHOULD still catch cleanly with standing catch clips ===")
	var clean_cases := [
		{"name": "Calm ground scoop (Preset 2)",  "pos": Vector3(39.0, 0.0, 0.14), "vel": Vector3(11.5, 0.0, 0.0), "want_clip": "mixamo_catch_scoop.anim",    "ticks": 340},
		{"name": "Calm chest catch",              "pos": Vector3(45.0, 0.0, 0.25), "vel": Vector3(13.0, 0.0, 4.6), "want_clip": "mixamo_catch_middle.anim",   "ticks": 220},
		{"name": "Calm head catch",               "pos": Vector3(45.0, 0.0, 0.25), "vel": Vector3(13.0, 0.0, 5.4), "want_clip": "mixamo_catch_head.anim",     "ticks": 220},
		{"name": "Calm high jump catch",          "pos": Vector3(43.0, 0.0, 0.25), "vel": Vector3(13.5, 0.0, 6.4), "want_clip": "mixamo_catch_top_jump.anim", "ticks": 220},
	]
	for c in clean_cases:
		var r := _run_cannon_shot(ctx, c["name"], c["pos"], c["vel"], int(c["ticks"]))
		_check(bool(r["caught"]), "%s: cleanly caught" % c["name"])
		_check(String(r["standing_clip"]) == String(c["want_clip"]), "%s: used expected clip %s (got %s)" % [c["name"], c["want_clip"], r["standing_clip"]])

	print("=== 5. High chip lob (SHOT #4 repro): GK jumps AT MOST ONCE, never double-jumps into empty air ===")
	rt.set_solo_arena_duel_mode(true, ctx["striker"], ctx["gk"])
	rt.set_cpp_keeper_v2_enabled(true)
	rt.debug_reset_arena_duel(Vector3(22.0, -14.0, 0.0), Vector3(49.01, -5.19, 0.0), Vector3(-16.0, 0.0, 0.0))
	rt.step_fixed(4)
	# Inject the exact chip shot from user telemetry (gk rushed out, high diagonal lob over GK)
	rt.debug_set_last_touch_team(0)
	rt.debug_set_ball(Vector3(45.595, -8.715, 0.111), Vector3(6.374, 7.798, 9.271))
	var dive_launches := 0
	var prev_gst := -1
	var chip_clips: Array[String] = []
	for _t in 260:
		rt.step_fixed(1)
		var pose: Dictionary = rt.get_player_pose(gk_id)
		var gst := int(pose.get("gk_state", 0))
		var anim := String(pose.get("anim", "")).get_file()
		if not anim.is_empty() and not chip_clips.has(anim):
			chip_clips.append(anim)
		if gst == 3 and prev_gst != 3:
			dive_launches += 1
		prev_gst = gst
		if bool(rt.get_snapshot().get("goal_scored", false)):
			break
	print("  [Chip lob SHOT #4] dive_launches=%d clips=%s" % [dive_launches, str(chip_clips)])
	_check(dive_launches <= 1, "Chip lob SHOT #4: GK jumps at most once (dive_launches=%d <= 1)" % dive_launches)

	print("=== 5b. Dangerous near-miss shot (~1.0m wide) dives dramatically; clearly wide shot (>2.2m) watches ===")
	var r_near := _run_cannon_shot(ctx, "Dangerous near-miss (~1.0m wide)", Vector3(39.0, -2.5, 0.25), Vector3(22.0, -2.8, 3.2), 180)
	_check(not Array(r_near["archs"]).is_empty(), "Dangerous near-miss (~1.0m wide): GK dives toward post (archs=%s)" % str(r_near["archs"]))
	_check(String(r_near["standing_clip"]).is_empty(), "Dangerous near-miss: never plays standing catch clip (clip=%s)" % r_near["standing_clip"])

	var r_wide := _run_cannon_shot(ctx, "Clearly wide shot (Preset 7)", Vector3(35.0, -2.0, 0.25), Vector3(22.0, -3.8, 3.2), 180)
	_check(Array(r_wide["archs"]).is_empty(), "Clearly wide shot (Preset 7): GK calmly watches without diving (archs=%s)" % str(r_wide["archs"]))

	print("=== 5c. Hard high shot over stepped-out GK: NEVER flies backward in a sideways top-corner dive pose ===")
	rt.set_solo_arena_duel_mode(true, ctx["striker"], ctx["gk"])
	rt.set_cpp_keeper_v2_enabled(true)
	rt.debug_reset_arena_duel(Vector3(22.0, -14.0, 0.0), Vector3(50.5, 0.0, 0.0), Vector3(-16.0, 0.0, 0.0))
	rt.step_fixed(4)
	# Hard high shot blasted straight over a keeper who stepped ~4.5m off the line
	rt.debug_set_last_touch_team(0)
	rt.debug_set_ball(Vector3(38.0, 0.0, 0.25), Vector3(25.0, 0.45, 7.6))
	var saw_sideways_high_back := false
	var max_back_air_m := 0.0
	var air_start_x := -999.0
	var over_clips: Array[String] = []
	for _t in 150:
		rt.step_fixed(1)
		var pose: Dictionary = rt.get_player_pose(gk_id)
		var gst := int(pose.get("gk_state", 0))
		var arch := int(pose.get("gk_archetype", 0))
		var anim := String(pose.get("anim", "")).get_file()
		var gp: Vector3 = pose.get("pos", Vector3.ZERO)
		if not anim.is_empty() and not over_clips.has(anim):
			over_clips.append(anim)
		if gst == 4: # AIRBORNE
			if air_start_x < 0.0:
				air_start_x = gp.x
			max_back_air_m = maxf(max_back_air_m, gp.x - air_start_x)
			if arch == 10 and (gp.x - air_start_x) > 1.15:
				saw_sideways_high_back = true
		elif air_start_x > 0.0 and gst != 4:
			air_start_x = -999.0
	print("  [Hard shot over stepped-out GK] maxBackAir=%.2fm sidewaysHighBack=%s clips=%s" % [max_back_air_m, str(saw_sideways_high_back), str(over_clips)])
	_check(not saw_sideways_high_back and max_back_air_m <= 1.25, "Hard shot over stepped-out GK: no backward-flying sideways dive (maxBackAir=%.2fm)" % max_back_air_m)

	ctx["rt"].queue_free()

	print("=== 6. 11v11 AI-vs-AI live match sweep (2000 ticks): zero empty-handed standing catch cradles ===")
	var pkg := FIXTURE.build("", 7633, 8590, {"duration": 0.0})
	var m_rt: Node = ClassDB.instantiate("GpfRuntimeNode")
	m_rt.set("manual_step", true)
	m_rt.set("human_control", false)
	m_rt.set("match_duration", 0.0)
	m_rt.set("seed", 20270101)
	m_rt.set_match_package(pkg)
	get_root().add_child(m_rt)
	m_rt.start_runtime_now()
	var gks: Array[int] = []
	for e in m_rt.get_player_ids():
		if String(e.get("role", "")) == "goalkeeper":
			gks.append(int(e.get("id", -1)))
	var empty_cradle_hits := 0
	for _t in 2000:
		m_rt.step_fixed(1)
		var snap: Dictionary = m_rt.get_snapshot()
		var ret := int(snap.get("ball_retainer", -1))
		for gid in gks:
			var pose: Dictionary = m_rt.get_player_pose(gid)
			var anim := String(pose.get("anim", "")).get_file()
			var fr := int(pose.get("frame", 0))
			if STANDING_CATCH_CLIPS.has(anim) and ret != gid:
				var tf := int(STANDING_CATCH_CLIPS[anim])
				if fr > tf + 12:
					empty_cradle_hits += 1
					if empty_cradle_hits <= 5:
						print("  [EMPTY_CRADLE] gk=%d anim=%s f=%d (touch=%d)" % [gid, anim, fr, tf])
	_check(empty_cradle_hits == 0, "11v11 2000-tick sweep: 0 empty-handed standing catch cradle ticks (got %d)" % empty_cradle_hits)
	m_rt.queue_free()

	if _failures.is_empty():
		print("check_keeper_catch_confidence PASSED")
		quit(0)
	else:
		printerr("check_keeper_catch_confidence FAILED (%d failures)" % _failures.size())
		for f in _failures:
			printerr("  - " + f)
		quit(1)
