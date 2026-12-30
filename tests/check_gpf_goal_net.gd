extends SceneTree
# Headless check for the C++ NetSim bridge: both goal nets are built with the
# original topology, are mirrored into scene space, and deform when the ball
# presses a side panel.

const DATA_ROOT := ""
const MatchPackageFixture := preload("res://tests/match_package_fixture.gd")
const NODE_COUNT := 1740
const EXPECTED_INDICES := 9408
const GOAL_HALF_WIDTH := 3.7
const GOAL_DEPTH := 2.55

var failures: Array[String] = []
var runtime: Node

func _init() -> void:
	runtime = ClassDB.instantiate("GpfRuntimeNode")
	if runtime == null:
		print("CHECK FAIL: GpfRuntimeNode is not registered")
		quit(1)
		return
	runtime.set("manual_step", true)
	runtime.set("human_control", false)
	runtime.set("match_duration", 0.0)
	var package := MatchPackageFixture.build(DATA_ROOT, 7633, 8590, {"duration": 0.0})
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

	_run()

func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)

func _max_shift(a: PackedVector3Array, b: PackedVector3Array) -> float:
	var shifted := 0.0
	for i in mini(a.size(), b.size()):
		shifted = maxf(shifted, a[i].distance_to(b[i]))
	return shifted

func _bounds(points: PackedVector3Array) -> Vector3:
	var lo := Vector3(INF, INF, INF)
	var hi := Vector3(-INF, -INF, -INF)
	for p in points:
		lo = Vector3(minf(lo.x, p.x), minf(lo.y, p.y), minf(lo.z, p.z))
		hi = Vector3(maxf(hi.x, p.x), maxf(hi.y, p.y), maxf(hi.z, p.z))
	return hi - lo

func _run() -> void:
	var layout: Dictionary = runtime.get_goal_net_layout()
	_check(int(layout.get("width", 0)) == 42 and int(layout.get("height", 0)) == 14
		and int(layout.get("depth", 0)) == 14 and String(layout.get("format", "")) == "boxnet_v2",
		"goal net layout is 42x14x14 boxnet_v2")
	var topo: Dictionary = runtime.get_goal_net_topology()
	var uvs: PackedVector2Array = topo.get("uvs", PackedVector2Array())
	var indices: PackedInt32Array = topo.get("indices", PackedInt32Array())
	_check(uvs.size() == NODE_COUNT, "topology uvs count is %d (got %d)" % [NODE_COUNT, uvs.size()])
	_check(indices.size() == EXPECTED_INDICES, "topology index count is %d (got %d)" % [EXPECTED_INDICES, indices.size()])

	var edges: PackedInt32Array = runtime.get_goal_net_edges()
	var edges_valid := edges.size() > 0 and (edges.size() % 2 == 0)
	for idx in edges:
		if idx < 0 or idx >= NODE_COUNT:
			edges_valid = false
			break
	_check(edges_valid, "structural edge pairs are non-empty and within vertex range (%d)" % edges.size())

	var net0: PackedVector3Array = runtime.get_goal_net_positions(0)
	var net1: PackedVector3Array = runtime.get_goal_net_positions(1)
	_check(net0.size() == NODE_COUNT and net1.size() == NODE_COUNT, "both nets have %d nodes" % NODE_COUNT)
	var b0 := _bounds(net0)
	var b1 := _bounds(net1)
	_check(b0.x >= GOAL_DEPTH - 0.05 and b0.x <= GOAL_DEPTH + 0.20
		and b0.z >= GOAL_HALF_WIDTH * 2.0 - 0.05 and b0.z <= GOAL_HALF_WIDTH * 2.0 + 0.25,
		"goal 0 spans the box depth and width (%.2f x %.2f)" % [b0.x, b0.z])
	_check(b1.x >= GOAL_DEPTH - 0.05 and b1.x <= GOAL_DEPTH + 0.20
		and b1.z >= GOAL_HALF_WIDTH * 2.0 - 0.05 and b1.z <= GOAL_HALF_WIDTH * 2.0 + 0.25,
		"goal 1 spans the box depth and width (%.2f x %.2f)" % [b1.x, b1.z])
	_check(net0[0].x > 54.0 and net1[0].x < -54.0, "nets are mirrored onto the two goal lines")

	# Start live play, then hit the outer side panel of the +X goal so the ball
	# cannot score (and therefore cannot reset the net mid-test).
	runtime.start_open_play(1)
	runtime.step_fixed(60)
	var before: PackedVector3Array = runtime.get_goal_net_positions(1)
	runtime.debug_set_ball(Vector3(56.0, 3.9, 1.2), Vector3(0.0, -30.0, 0.0))
	runtime.step_fixed(20)
	var after: PackedVector3Array = runtime.get_goal_net_positions(1)
	_check(after.size() == before.size(), "net state survives the ball impact")
	_check(_max_shift(after, before) > 0.01, "ball impact deforms the side net")

	_check_no_tunneling()

	if failures.is_empty():
		print("CHECK PASS: goal net")
		quit(0)
	else:
		for failure in failures:
			print("CHECK FAIL: ", failure)
		quit(1)


func _check_no_tunneling() -> void:
	const GOAL_HEIGHT := 2.50
	const PITCH_HALF_W := 55.0

	# 1. Direct BoxNetSim edge-case regression: front-frame tight post/bar grazing,
	#    woodwork-skipped mouth crossing, ultra-fast thunderbolt, and keeper capsule pinch.
	var direct_cases := [
		["tight_post_x3.68", Vector3(3.68, 1.0, -0.2), Vector3(-1.5, 0.0, 28.0)],
		["tight_post_x3.69", Vector3(3.69, 1.0, -0.1), Vector3(-2.0, 0.0, 25.0)],
		["tight_bar_y2.42", Vector3(0.0, 2.42, -0.1), Vector3(0.0, -1.5, 28.0)],
		["woodwork_skip_mouth", Vector3(0.0, 1.0, 0.90), Vector3(0.0, 0.0, 25.0)],
		["thunderbolt_55ms", Vector3(0.0, 1.2, -0.3), Vector3(0.0, 0.0, 55.0)],
		["downward_ground_bar", Vector3(0.0, 0.13, -0.08), Vector3(0.0, -25.0, 32.0)],
	]
	var direct_ok := true
	for c in direct_cases:
		var cname: String = c[0]
		runtime.step_lab_net_external(Vector3(0.0, 1.0, -2.0), Vector3.ZERO, true, 0.01)
		if cname == "woodwork_skip_mouth":
			runtime.step_lab_net_external(Vector3(0.0, 1.0, -0.2), Vector3.ZERO, true, 0.01)
		var pos: Vector3 = c[1]
		var vel: Vector3 = c[2]
		var init_spd: float = vel.length()
		for _tick in range(45):
			vel.y -= 9.81 * 0.01
			if pos.y < 0.11:
				pos.y = 0.11
				if vel.y < 0.0:
					vel.y = -vel.y * 0.6
			var res: Dictionary = runtime.step_lab_net_external(pos, vel, true, 0.01)
			pos = res["pos"]
			vel = res["vel"]
			if pos.z > GOAL_DEPTH + 0.78 or (pos.z > 0.15 and absf(pos.x) > GOAL_HALF_WIDTH + 0.78) or (pos.z > 0.15 and pos.y > GOAL_HEIGHT + 0.78):
				direct_ok = false
				failures.append("net tunnel escape in direct case %s at pos=%s vel=%s" % [cname, str(pos), str(vel)])
				break
			if vel.length() > init_spd + 4.0:
				direct_ok = false
				failures.append("net velocity slingshot in direct case %s: %.1f > %.1f" % [cname, vel.length(), init_spd])
				break
	_check(direct_ok, "direct BoxNetSim edge cases (tight post/bar, woodwork skip, 55 m/s, ground bar) never tunnel or slingshot")

	# 2. Outside shot hitting outside of side net must stay outside (no false inside latch).
	runtime.step_lab_net_external(Vector3(0.0, 1.0, -2.0), Vector3.ZERO, true, 0.01)
	var out_pos := Vector3(GOAL_HALF_WIDTH + 0.35, 1.2, 1.2)
	var out_vel := Vector3(-18.0, 0.0, 0.0)
	var stayed_outside := true
	for _tick in range(25):
		var res: Dictionary = runtime.step_lab_net_external(out_pos, out_vel, true, 0.01)
		out_pos = res["pos"]
		out_vel = res["vel"]
		if out_pos.x < GOAL_HALF_WIDTH - 0.65:
			stayed_outside = false
			break
	_check(stayed_outside, "outside side-net hit stays outside goal")

	# 2b. Full-match acute-angle byline shots into outside of side net + drop onto roof net
	#     must NEVER slip through the net from outside into the goal interior.
	var outside_cases := [
		["+X_byline_zh0.15_32ms", 1, Vector3(54.0, 6.5, 0.9), (Vector3(55.15, 3.7, 0.9) - Vector3(54.0, 6.5, 0.9)).normalized() * 32.0],
		["+X_byline_zh0.25_22ms", 1, Vector3(54.5, 6.5, 0.9), (Vector3(55.25, 3.7, 0.9) - Vector3(54.5, 6.5, 0.9)).normalized() * 22.0],
		["+X_byline_zh0.25_32ms", 1, Vector3(54.8, 6.5, 0.9), (Vector3(55.25, 3.7, 0.9) - Vector3(54.8, 6.5, 0.9)).normalized() * 32.0],
		["-X_byline_zh0.25_28ms", -1, Vector3(-54.5, -6.5, 0.9), (Vector3(-55.25, -3.7, 0.9) - Vector3(-54.5, -6.5, 0.9)).normalized() * 28.0],
		["+X_over_bar_roof_drop", 1, Vector3(53.5, 0.0, 3.3), (Vector3(55.5, 0.0, 2.5) - Vector3(53.5, 0.0, 3.3)).normalized() * 22.0],
	]
	var outside_ok := true
	for oc in outside_cases:
		var oname: String = oc[0]
		var gsign: int = oc[1]
		runtime.start_open_play(1)
		runtime.debug_set_ball(oc[2], oc[3])
		for tick in range(55):
			runtime.step_fixed(1)
			if tick < 3:
				continue
			var snap: Dictionary = runtime.get_snapshot()
			var bp: Vector3 = snap["ball_pos"]
			var depth: float = bp.x * float(gsign) - PITCH_HALF_W
			if depth > 0.15 and depth < GOAL_DEPTH - 0.65 and absf(bp.y) < GOAL_HALF_WIDTH - 0.65 and bp.z < GOAL_HEIGHT - 0.65:
				outside_ok = false
				failures.append("outside shot %s leaked inside goal at pos=%s (depth=%.2f)" % [oname, str(bp), depth])
				break
	_check(outside_ok, "acute-angle outside side-net and over-bar roof shots never leak into goal")

	# 3. Full match shots into both +X and -X goals stay contained inside net.
	var match_cases := [
		["+X_45ms_back", 1, Vector3(54.8, 1.5, 1.2), Vector3(45.0, 0.0, 0.2)],
		["-X_45ms_back", -1, Vector3(-54.8, -1.5, 1.2), Vector3(-45.0, 0.0, 0.2)],
		["+X_post_in", 1, Vector3(52.0, 2.0, 1.2), (Vector3(55.0, 3.58, 1.2) - Vector3(52.0, 2.0, 1.2)).normalized() * 36.0],
		["-X_bar_in", -1, Vector3(-52.0, -1.5, 2.1), (Vector3(-55.0, -1.5, 2.38) - Vector3(-52.0, -1.5, 2.1)).normalized() * 36.0],
	]
	var match_ok := true
	for mc in match_cases:
		var mname: String = mc[0]
		var gsign: int = mc[1]
		runtime.start_open_play(1)
		runtime.debug_set_ball(mc[2], mc[3])
		for tick in range(55):
			runtime.step_fixed(1)
			if tick < 3:
				continue
			var snap: Dictionary = runtime.get_snapshot()
			var bp: Vector3 = snap["ball_pos"]
			var depth: float = bp.x * float(gsign) - PITCH_HALF_W
			if depth > GOAL_DEPTH + 0.78 or (depth > 0.25 and absf(bp.y) > GOAL_HALF_WIDTH + 0.78) or (depth > 0.25 and bp.z > GOAL_HEIGHT + 0.78):
				match_ok = false
				failures.append("match shot %s escaped net at pos=%s (depth=%.2f)" % [mname, str(bp), depth])
				break
	_check(match_ok, "full-match high-speed & woodwork shots stay contained in both goals")
