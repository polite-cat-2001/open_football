extends SceneTree
# Deterministic 1-to-1 gameplay parity gate for the standalone GPF core.
# Modes:
#   default (Windows x64/MSVC): strict 0.000000 comparison against golden JSON
#   --record / GPF_PARITY_RECORD=1: record golden JSON
#   --invariants / GPF_PARITY_INVARIANTS=1: cross-platform invariant checks

const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")
const GOLDEN_PATH := "res://tests/fixtures/gpf_core_parity_golden.json"
const SCHEMA_VERSION := 1
const SEED_AI := 20260808
const SEED_SETPIECES := 20260809
const NET_NODE_COUNT := 1740

var mode := "verify"
var runtime: Node
var failures: Array[String] = []
var diff_count := 0
const MAX_DIFF_REPORT := 20

func _init() -> void:
	_parse_mode()
	runtime = ClassDB.instantiate("GpfRuntimeNode")
	if runtime == null:
		print("CHECK FAIL: GpfRuntimeNode is not registered")
		quit(1)
		return
	runtime.set("manual_step", true)
	runtime.set("human_control", false)
	runtime.set("seed", SEED_AI)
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

	var recorded := _run_all()
	if not failures.is_empty():
		for f in failures:
			print("CHECK FAIL: ", f)
		quit(1)
		return

	if mode == "record":
		if not _save_golden(recorded):
			quit(1)
			return
		print("PARITY RECORD OK: wrote ", GOLDEN_PATH, " animation_hash=", recorded["animation_hash"])
		quit(0)
		return

	var golden_text := _load_golden_text()
	if golden_text.is_empty():
		print("CHECK FAIL: failed to load golden file ", GOLDEN_PATH)
		quit(1)
		return
	var parsed_golden: Variant = JSON.parse_string(golden_text)
	if typeof(parsed_golden) != TYPE_DICTIONARY:
		print("CHECK FAIL: golden file is not a JSON object ", GOLDEN_PATH)
		quit(1)
		return
	var golden: Dictionary = parsed_golden

	if mode == "invariants":
		_verify_invariants(recorded, golden)
	else:
		_verify_strict(recorded, golden, golden_text)

	if failures.is_empty() and diff_count == 0:
		print("CHECK PASS: gpf_core_parity (", mode, ") animation_hash=", recorded["animation_hash"])
		quit(0)
	else:
		for f in failures:
			print("CHECK FAIL: ", f)
		if diff_count > 0:
			print("CHECK FAIL: total strict mismatches = ", diff_count)
		quit(1)

func _parse_mode() -> void:
	if OS.get_environment("GPF_PARITY_RECORD") == "1":
		mode = "record"
	elif OS.get_environment("GPF_PARITY_INVARIANTS") == "1":
		mode = "invariants"
	var all_args := PackedStringArray()
	all_args.append_array(OS.get_cmdline_args())
	all_args.append_array(OS.get_cmdline_user_args())
	for arg in all_args:
		if arg == "--record":
			mode = "record"
		elif arg == "--invariants":
			mode = "invariants"

func _check(cond: bool, msg: String) -> void:
	if not cond:
		failures.append(msg)

func _is_hex40(s: String) -> bool:
	if s.length() != 40:
		return false
	for i in s.length():
		var c := s.unicode_at(i)
		var is_digit := c >= 48 and c <= 57
		var is_lower := c >= 97 and c <= 102
		var is_upper := c >= 65 and c <= 70
		if not (is_digit or is_lower or is_upper):
			return false
	return true

func _vec3_arr(v: Vector3) -> Array:
	return [v.x, v.y, v.z]

func _quat_arr(q: Quaternion) -> Array:
	return [q.x, q.y, q.z, q.w]

func _sha256_vec3_array(points: PackedVector3Array) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(points.to_byte_array())
	return ctx.finish().hex_encode()

func _sorted_player_ids() -> Array:
	var raw: Array = runtime.get_player_ids()
	var ids: Array = []
	for entry in raw:
		ids.append(int(entry.get("id", -1)))
	ids.sort()
	return ids

func _first_team_player_id(team_id: int, role_filter: String = "") -> int:
	var raw: Array = runtime.get_player_ids()
	var best := -1
	for entry in raw:
		if int(entry.get("team", -9)) != team_id:
			continue
		if role_filter != "" and String(entry.get("role", "")) != role_filter:
			continue
		var pid := int(entry.get("id", -1))
		if pid >= 0 and (best < 0 or pid < best):
			best = pid
	return best

func _extract_bones(pose: Dictionary) -> Array:
	var out: Array = []
	var bones: Array = pose.get("bones", [])
	for b in bones:
		out.append({
			"name": String(b.get("name", "")),
			"pos": _vec3_arr(b.get("pos", Vector3.ZERO)),
			"rot": _quat_arr(b.get("rot", Quaternion.IDENTITY)),
		})
	return out

func _capture_ai_sample(sorted_ids: Array, home_bone_id: int, away_bone_id: int) -> Dictionary:
	var snap: Dictionary = runtime.get_snapshot()
	var actors: Array = []
	var home_bones: Array = []
	var away_bones: Array = []
	for pid in sorted_ids:
		var pose: Dictionary = runtime.get_player_pose(pid)
		actors.append({
			"id": int(pose.get("id", pid)),
			"team": int(pose.get("team", -1)),
			"role": String(pose.get("role", "")),
			"pos": _vec3_arr(pose.get("pos", Vector3.ZERO)),
			"anim": String(pose.get("anim", "")),
			"frame": int(pose.get("frame", 0)),
			"function": int(pose.get("function", 0)),
		})
		if pid == home_bone_id:
			home_bones = _extract_bones(pose)
		elif pid == away_bone_id:
			away_bones = _extract_bones(pose)
	return {
		"tick": int(snap.get("tick", 0)),
		"match_phase": int(snap.get("match_phase", 0)),
		"in_play": bool(snap.get("in_play", false)),
		"in_set_piece": bool(snap.get("in_set_piece", false)),
		"set_piece_type": int(snap.get("set_piece_type", 0)),
		"score0": int(snap.get("score0", 0)),
		"score1": int(snap.get("score1", 0)),
		"ball_retainer": int(snap.get("ball_retainer", -1)),
		"referee_taker": int(snap.get("referee_taker", -1)),
		"ball_pos": _vec3_arr(snap.get("ball_pos", Vector3.ZERO)),
		"ball_sim_pos": _vec3_arr(snap.get("ball_sim_pos", Vector3.ZERO)),
		"ball_rot": _quat_arr(snap.get("ball_rot", Quaternion.IDENTITY)),
		"ball_vel": _vec3_arr(snap.get("ball_vel", Vector3.ZERO)),
		"actors": actors,
		"bones": {
			"home": home_bones,
			"away": away_bones,
		},
	}

func _run_scenario_ai() -> Dictionary:
	var sorted_ids := _sorted_player_ids()
	var home_bone_id := _first_team_player_id(0)
	var away_bone_id := _first_team_player_id(1)
	_check(home_bone_id >= 0 and away_bone_id >= 0, "scenario_ai: team players found")
	var samples: Array = []
	for step_idx in 120:
		runtime.step_fixed(25)
		samples.append(_capture_ai_sample(sorted_ids, home_bone_id, away_bone_id))
	return {
		"seed": SEED_AI,
		"samples": samples,
	}

func _reset_inputs() -> void:
	runtime.set_move(0.0, 0.0)
	for btn in range(0, 16):
		runtime.set_button(btn, false)

func _prepare_setpiece_open_play() -> int:
	_reset_inputs()
	runtime.set("human_control", true)
	runtime.set("seed", SEED_SETPIECES)
	if not runtime.restart_match():
		_check(false, "scenario_setpieces: restart_match failed: " + runtime.get_last_error())
		return -1
	var home_outfield := _first_team_player_id(0, "player")
	_check(home_outfield >= 0, "scenario_setpieces: home outfield player exists")
	if home_outfield < 0:
		return -1
	runtime.start_open_play(home_outfield)
	runtime.step_fixed(120)
	var snap: Dictionary = runtime.get_snapshot()
	_check(bool(snap.get("in_play", false)), "scenario_setpieces: open play active after 120 ticks")
	return home_outfield

func _wait_for_setpiece(sp_type: int, team_id: int) -> Dictionary:
	runtime.debug_force_set_piece(sp_type, team_id)
	var snap: Dictionary = {}
	for _i in 500:
		runtime.step_fixed(10)
		snap = runtime.get_snapshot()
		if bool(snap.get("in_set_piece", false)) and int(snap.get("set_piece_type", -1)) == sp_type:
			return snap
	return {}

func _capture_sp_sample(keeper_id: int = -1) -> Dictionary:
	var snap: Dictionary = runtime.get_snapshot()
	var entry := {
		"tick": int(snap.get("tick", 0)),
		"in_play": bool(snap.get("in_play", false)),
		"in_set_piece": bool(snap.get("in_set_piece", false)),
		"set_piece_type": int(snap.get("set_piece_type", 0)),
		"score0": int(snap.get("score0", 0)),
		"score1": int(snap.get("score1", 0)),
		"ball_pos": _vec3_arr(snap.get("ball_pos", Vector3.ZERO)),
		"ball_sim_pos": _vec3_arr(snap.get("ball_sim_pos", Vector3.ZERO)),
		"ball_vel": _vec3_arr(snap.get("ball_vel", Vector3.ZERO)),
	}
	if keeper_id >= 0:
		var kpose: Dictionary = runtime.get_player_pose(keeper_id)
		entry["keeper_pos"] = _vec3_arr(kpose.get("pos", Vector3.ZERO))
		entry["keeper_anim"] = String(kpose.get("anim", ""))
		entry["keeper_frame"] = int(kpose.get("frame", 0))
		entry["keeper_function"] = int(kpose.get("function", 0))
	return entry

func _run_setpiece_penalty() -> Dictionary:
	if _prepare_setpiece_open_play() < 0:
		return {}
	var away_keeper := _first_team_player_id(1, "goalkeeper")
	var snap := _wait_for_setpiece(6, 0)
	_check(not snap.is_empty(), "scenario_setpieces.penalty: reached in_set_piece")
	if snap.is_empty():
		return {}
	var kpose: Dictionary = runtime.get_player_pose(away_keeper)
	var ready_tick := int(snap.get("tick", 0))
	var aim := _vec3_arr(snap.get("set_piece_aim_point", Vector3.ZERO))
	var taker := int(snap.get("set_piece_taker", -1))
	var ready_keeper := {
		"id": away_keeper,
		"pos": _vec3_arr(kpose.get("pos", Vector3.ZERO)),
		"anim": String(kpose.get("anim", "")),
	}
	runtime.set_move(0.6, 0.0)
	runtime.set_button(7, true)
	runtime.step_fixed(25)
	runtime.set_button(7, false)
	runtime.set_move(0.0, 0.0)
	var samples: Array = []
	for _i in 8:
		runtime.step_fixed(25)
		samples.append(_capture_sp_sample(away_keeper))
	return {
		"ready_tick": ready_tick,
		"aim": aim,
		"taker": taker,
		"keeper_ready": ready_keeper,
		"samples": samples,
	}

func _run_setpiece_generic(label: String, sp_type: int, move_x: float, move_y: float,
		button_idx: int, hold_ticks: int) -> Dictionary:
	if _prepare_setpiece_open_play() < 0:
		return {}
	var snap := _wait_for_setpiece(sp_type, 0)
	_check(not snap.is_empty(), "scenario_setpieces." + label + ": reached in_set_piece")
	if snap.is_empty():
		return {}
	var ready_tick := int(snap.get("tick", 0))
	runtime.set_move(move_x, move_y)
	runtime.set_button(button_idx, true)
	runtime.step_fixed(hold_ticks)
	runtime.set_button(button_idx, false)
	runtime.set_move(0.0, 0.0)
	var samples: Array = []
	for _i in 6:
		runtime.step_fixed(25)
		samples.append(_capture_sp_sample(-1))
	return {
		"ready_tick": ready_tick,
		"samples": samples,
	}

func _max_net_shift(a: PackedVector3Array, b: PackedVector3Array) -> float:
	var shifted := 0.0
	for i in mini(a.size(), b.size()):
		shifted = maxf(shifted, a[i].distance_to(b[i]))
	return shifted

func _run_goal_net() -> Dictionary:
	_reset_inputs()
	runtime.set("human_control", true)
	runtime.set("seed", SEED_SETPIECES)
	if not runtime.restart_match():
		_check(false, "scenario_setpieces.goal_net: restart_match failed")
		return {}
	var home_outfield := _first_team_player_id(0, "player")
	runtime.start_open_play(home_outfield)
	runtime.step_fixed(60)
	var before0: PackedVector3Array = runtime.get_goal_net_positions(0)
	var before1: PackedVector3Array = runtime.get_goal_net_positions(1)
	runtime.debug_set_ball(Vector3(56.0, 3.9, 1.2), Vector3(0.0, -30.0, 0.0))
	runtime.step_fixed(20)
	var after0: PackedVector3Array = runtime.get_goal_net_positions(0)
	var after1: PackedVector3Array = runtime.get_goal_net_positions(1)
	_check(after0.size() == NET_NODE_COUNT and after1.size() == NET_NODE_COUNT,
		"goal_net: both nets have %d nodes" % NET_NODE_COUNT)
	var shift0 := _max_net_shift(after0, before0)
	var shift1 := _max_net_shift(after1, before1)
	var max_shift := maxf(shift0, shift1)
	var active_net := after1 if shift1 >= shift0 else after0
	var sampled_nodes: Array = []
	if active_net.size() > 0:
		for i in 16:
			var idx := int(floor(float(i) * float(active_net.size() - 1) / 15.0))
			sampled_nodes.append({
				"index": idx,
				"pos": _vec3_arr(active_net[idx]),
			})
	return {
		"net0_count": after0.size(),
		"net1_count": after1.size(),
		"net0_sha256": _sha256_vec3_array(after0),
		"net1_sha256": _sha256_vec3_array(after1),
		"max_shift": max_shift,
		"sampled_nodes": sampled_nodes,
	}

func _run_all() -> Dictionary:
	var anim_hash: String = runtime.debug_get_animation_hash()
	_check(_is_hex40(anim_hash), "debug_get_animation_hash() returns 40-char hex SHA-1 (got '%s')" % anim_hash)
	var scenario_ai := _run_scenario_ai()
	var penalty := _run_setpiece_penalty()
	var free_kick := _run_setpiece_generic("free_kick", 3, 0.8, 0.2, 5, 20)
	var corner := _run_setpiece_generic("corner", 4, 0.0, 0.7, 5, 20)
	var throw_in := _run_setpiece_generic("throw_in", 5, 0.5, 0.0, 6, 15)
	var goal_net := _run_goal_net()
	return {
		"schema_version": SCHEMA_VERSION,
		"animation_hash": anim_hash,
		"scenario_ai": scenario_ai,
		"scenario_setpieces": {
			"seed": SEED_SETPIECES,
			"penalty": penalty,
			"free_kick": free_kick,
			"corner": corner,
			"throw_in": throw_in,
			"goal_net": goal_net,
		},
	}

func _save_golden(data: Dictionary) -> bool:
	var abs_path := ProjectSettings.globalize_path(GOLDEN_PATH)
	var dir_path := abs_path.get_base_dir()
	var mk_err := DirAccess.make_dir_recursive_absolute(dir_path)
	if mk_err != OK and mk_err != ERR_ALREADY_EXISTS:
		print("CHECK FAIL: cannot create dir ", dir_path, " err=", mk_err)
		return false
	var f := FileAccess.open(GOLDEN_PATH, FileAccess.WRITE)
	if f == null:
		print("CHECK FAIL: cannot open ", GOLDEN_PATH, " for write")
		return false
	f.store_string(JSON.stringify(data))
	f.close()
	return true

func _load_golden_text() -> String:
	if not FileAccess.file_exists(GOLDEN_PATH):
		return ""
	return FileAccess.get_file_as_string(GOLDEN_PATH)

func _record_diff(path: String, actual: Variant, expected: Variant) -> void:
	diff_count += 1
	if diff_count <= MAX_DIFF_REPORT:
		if typeof(actual) == TYPE_FLOAT or typeof(expected) == TYPE_FLOAT:
			var fa := float(actual)
			var fe := float(expected)
			print("  DIFF at ", path, ": actual=", String.num_scientific(fa), " (f32=", PackedFloat32Array([fa]).to_byte_array().hex_encode(), ") expected=", String.num_scientific(fe), " (f32=", PackedFloat32Array([fe]).to_byte_array().hex_encode(), ")")
		else:
			print("  DIFF at ", path, ": actual=", actual, " expected=", expected)

func _numbers_equal(actual: Variant, expected: Variant) -> bool:
	var ta := typeof(actual)
	var te := typeof(expected)
	if ta == TYPE_INT and te == TYPE_INT:
		return int(actual) == int(expected)
	if (ta == TYPE_INT or ta == TYPE_FLOAT) and (te == TYPE_INT or te == TYPE_FLOAT):
		var fa := float(actual)
		var fe := float(expected)
		if fa == fe:
			return true
		# Godot JSON.stringify outputs float64 via 14-digit formatting; float32 values
		# from C++ Vector3/Quaternion widened to float64 round-trip losslessly in float32.
		var pa := PackedFloat32Array([fa])
		var pe := PackedFloat32Array([fe])
		return pa[0] == pe[0] and pa.to_byte_array() == pe.to_byte_array()
	return false

func _compare_strict(path: String, actual: Variant, expected: Variant) -> void:
	var ta := typeof(actual)
	var te := typeof(expected)
	if ta == TYPE_DICTIONARY and te == TYPE_DICTIONARY:
		var da: Dictionary = actual
		var de: Dictionary = expected
		if da.size() != de.size():
			_record_diff(path + ".size", da.size(), de.size())
		for k in de.keys():
			if not da.has(k):
				_record_diff(path + "." + str(k), "<missing>", de[k])
			else:
				_compare_strict(path + "." + str(k), da[k], de[k])
		return
	if ta == TYPE_ARRAY and te == TYPE_ARRAY:
		var aa: Array = actual
		var ae: Array = expected
		if aa.size() != ae.size():
			_record_diff(path + ".size", aa.size(), ae.size())
			return
		for i in ae.size():
			_compare_strict("%s[%d]" % [path, i], aa[i], ae[i])
		return
	if ta == TYPE_BOOL and te == TYPE_BOOL:
		if bool(actual) != bool(expected):
			_record_diff(path, actual, expected)
		return
	if ta == TYPE_STRING and te == TYPE_STRING:
		if String(actual).replace("\\", "/") != String(expected).replace("\\", "/"):
			_record_diff(path, actual, expected)
		return
	if (ta == TYPE_INT or ta == TYPE_FLOAT) and (te == TYPE_INT or te == TYPE_FLOAT):
		if not _numbers_equal(actual, expected):
			_record_diff(path, actual, expected)
		return
	_record_diff(path + " (type)", "%s:%s" % [ta, actual], "%s:%s" % [te, expected])

func _verify_strict(actual: Dictionary, golden: Dictionary, golden_text: String) -> void:
	var actual_text := JSON.stringify(actual)
	var expected_text := golden_text.strip_edges().replace("\\\\", "/")
	if actual_text == expected_text:
		return
	# Structural diff for actionable error reporting. Parse actual_text through
	# the same JSON parser so Godot's JSON.parse_string quirk on tiny exponents
	# (e-14..e-16) does not produce false positives alongside real diffs.
	var actual_parsed: Variant = JSON.parse_string(actual_text)
	if typeof(actual_parsed) == TYPE_DICTIONARY:
		_compare_strict("root", actual_parsed, golden)
	else:
		_compare_strict("root", actual, golden)
	if diff_count == 0:
		# A difference existed in the serialized text (e.g. beyond JSON.parse_string
		# precision); locate and report the first differing offset.
		var min_len := mini(actual_text.length(), expected_text.length())
		var first_diff := min_len
		for i in min_len:
			if actual_text.unicode_at(i) != expected_text.unicode_at(i):
				first_diff = i
				break
		var start := maxi(0, first_diff - 40)
		_record_diff("json_offset[%d]" % first_diff,
			actual_text.substr(start, 100),
			expected_text.substr(start, 100))

func _is_finite_vec(arr: Array) -> bool:
	for v in arr:
		var f := float(v)
		if is_nan(f) or is_inf(f):
			return false
	return true

func _in_stadium_bounds(pos: Array, dead_ball_rollout: bool = false) -> bool:
	if pos.size() < 3:
		return false
	var x := float(pos[0])
	var y := float(pos[1])
	var z := float(pos[2])
	var max_x := 110.0 if dead_ball_rollout else 65.0
	var max_y := 75.0 if dead_ball_rollout else 45.0
	return absf(x) <= max_x and absf(y) <= max_y and z >= -1.0 and z <= 40.0

func _verify_invariants(actual: Dictionary, golden: Dictionary) -> void:
	# 1. Exact animation hash match
	_check(String(actual.get("animation_hash", "")) == String(golden.get("animation_hash", "")),
		"invariant 1: animation_hash matches golden")

	# 2 & 3. 3000 ticks AI-vs-AI: no NaN/Inf and all coordinates within stadium bounds
	var ai_samples: Array = actual.get("scenario_ai", {}).get("samples", [])
	_check(ai_samples.size() == 120, "invariant 2: 120 AI samples recorded")
	var finite_ok := true
	var bounds_ok := true
	for s in ai_samples:
		for key in ["ball_pos", "ball_sim_pos", "ball_rot", "ball_vel"]:
			if not _is_finite_vec(s.get(key, [])):
				finite_ok = false
		var dead_roll := not bool(s.get("in_play", true))
		if not _in_stadium_bounds(s.get("ball_pos", []), dead_roll):
			bounds_ok = false
		if not _in_stadium_bounds(s.get("ball_sim_pos", []), dead_roll):
			bounds_ok = false
		for a in s.get("actors", []):
			var apos: Array = a.get("pos", [])
			if not _is_finite_vec(apos):
				finite_ok = false
			if not _in_stadium_bounds(apos):
				bounds_ok = false
		var bones_dict: Dictionary = s.get("bones", {})
		for side_key in ["home", "away"]:
			var blist: Array = bones_dict.get(side_key, [])
			if blist.size() != 14:
				_check(false, "invariant 2: expected 14 bones for " + side_key + ", got " + str(blist.size()))
			for b in blist:
				if not _is_finite_vec(b.get("pos", [])) or not _is_finite_vec(b.get("rot", [])):
					finite_ok = false
	_check(finite_ok, "invariant 2: no NaN/Inf in ball, actors, or bones")
	_check(bounds_ok, "invariant 3: ball and all actors stay within stadium bounds")

	# 4. All 4 set pieces entered in_set_piece and kicked
	var sp: Dictionary = actual.get("scenario_setpieces", {})
	for sp_name in ["penalty", "free_kick", "corner", "throw_in"]:
		var entry: Dictionary = sp.get(sp_name, {})
		var sp_samples: Array = entry.get("samples", [])
		_check(int(entry.get("ready_tick", 0)) > 0 and sp_samples.size() >= 6,
			"invariant 4: %s entered set piece and produced samples" % sp_name)
		if sp_samples.size() >= 2:
			var first_pos: Array = sp_samples[0].get("ball_pos", [0.0, 0.0, 0.0])
			var moved := false
			for s in sp_samples:
				var p: Array = s.get("ball_pos", [0.0, 0.0, 0.0])
				var dist := Vector3(p[0], p[1], p[2]).distance_to(Vector3(first_pos[0], first_pos[1], first_pos[2]))
				if dist > 0.05 or bool(s.get("in_play", false)):
					moved = true
					break
			_check(moved, "invariant 4: %s executed kick (ball moved or play resumed)" % sp_name)

	# 5. Goal net deformation (max_shift > 0.01, exact 1274 nodes)
	var net: Dictionary = sp.get("goal_net", {})
	_check(int(net.get("net0_count", 0)) == NET_NODE_COUNT and int(net.get("net1_count", 0)) == NET_NODE_COUNT,
		"invariant 5: both goal nets have %d nodes" % NET_NODE_COUNT)
	_check(float(net.get("max_shift", 0.0)) > 0.01,
		"invariant 5: goal net deformed (max_shift=%f > 0.01)" % float(net.get("max_shift", 0.0)))
