extends SceneTree
# Headless verification for scenes/lab/physics_lab.tscn and scripts/lab/ball_physics_sim.gd.

const LAB_SCENE := preload("res://scenes/lab/physics_lab.tscn")
const Sim := preload("res://scripts/lab/ball_physics_sim.gd")


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var lab := LAB_SCENE.instantiate()
	root.add_child(lab)
	await process_frame

	var presets := Sim.get_presets()
	var failed := 0
	for i in range(presets.size()):
		lab.select_preset_by_index(i)
		var res: Dictionary = lab.get_sim_results()
		var gpf: Dictionary = res["gpf"]
		var real: Dictionary = res["realistic"]
		var name_s: String = str(presets[i]["name"])
		print("[%d] %s" % [i + 1, name_s])
		print("    GPF:  v0=%5.1f m/s (%5.1f km/h) | curl=%4.2fm | micro=%d | %s" % [
			float(gpf["launch_speed"]), float(gpf["launch_speed"]) * 3.6,
			float(gpf["max_lat_dev"]), int(gpf["micro_bounce_count"]), str(gpf["outcome"])
		])
		print("    REAL: v0=%5.1f m/s (%5.1f km/h) | curl=%4.2fm | micro=%d | %s" % [
			float(real["launch_speed"]), float(real["launch_speed"]) * 3.6,
			float(real["max_lat_dev"]), int(real["micro_bounce_count"]), str(real["outcome"])
		])
		if (gpf["positions"] as PackedVector3Array).size() < 5 or (real["positions"] as PackedVector3Array).size() < 5:
			push_error("Preset %d produced empty trajectory" % i)
			failed += 1

	# Sanity invariants on realistic physics:
	# 1. Diving header must stay realistic (< 25 m/s), while GPF explodes to ~60 m/s.
	lab.select_preset_by_index(0)
	var r0: Dictionary = lab.get_sim_results()
	if float(r0["gpf"]["launch_speed"]) < 55.0:
		push_error("Expected GPF diving header groundShot bug >= 55 m/s")
		failed += 1
	if float(r0["realistic"]["launch_speed"]) > 25.0:
		push_error("Expected realistic diving header <= 25 m/s, got %f" % float(r0["realistic"]["launch_speed"]))
		failed += 1

	# 2. Ground pass should have 0 micro-hops in realistic mode.
	lab.select_preset_by_index(6)
	var r6: Dictionary = lab.get_sim_results()
	if int(r6["realistic"]["micro_bounce_count"]) > 0:
		push_error("Expected 0 micro-hops on realistic ground pass, got %d" % int(r6["realistic"]["micro_bounce_count"]))
		failed += 1

	lab.queue_free()
	if failed > 0:
		print("FAIL (%d failures)" % failed)
		quit(1)
	else:
		print("PASS (all %d presets verified)" % presets.size())
		quit(0)
