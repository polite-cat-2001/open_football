extends SceneTree
# Headless verification for Keeper Plasticity Lab (GpfAnimClip + KeeperArmIk + keeper_lab.tscn).

const LAB_SCENE := "res://scenes/lab/keeper_lab.tscn"


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var errors: Array[String] = []

	# 1. Verify default animation root & catalog scanning.
	var anim_root := GpfAnimClip.find_default_anim_root()
	if anim_root.is_empty():
		errors.append("find_default_anim_root() returned empty path")
	var entries := GpfAnimClip.scan_directory(anim_root)
	var deflect_entries: Array[Dictionary] = []
	for e in entries:
		if String(e["category"]) == "deflect":
			deflect_entries.append(e)
	if deflect_entries.size() < 20:
		errors.append("Expected >= 20 deflect animations, found %d" % deflect_entries.size())

	# 2. Load the full interactive lab scene & wait a frame.
	var packed := load(LAB_SCENE) as PackedScene
	if packed == null:
		errors.append("Failed to load " + LAB_SCENE)
		_finish(errors)
		return
	var lab := packed.instantiate()
	root.add_child(lab)
	await process_frame

	var initial_clip: GpfAnimClip = lab.get_current_clip()
	if initial_clip == null:
		errors.append("KeeperLab did not auto-load an initial clip")
		_finish(errors)
		return

	# 3. Verify Mirror symmetry matches Animation::Mirror().
	var mir := initial_clip.mirrored()
	if not is_equal_approx(mir.touch_pos.x, -initial_clip.touch_pos.x) or not is_equal_approx(mir.touch_pos.z, initial_clip.touch_pos.z):
		errors.append("Mirrored touch_pos mismatch: orig=%s mir=%s" % [initial_clip.touch_pos, mir.touch_pos])

	# 4. Verify IK brings glove onto shifted ball across several representative saves.
	var test_cases := [
		{"needle": "090_high_deflect_far", "offset": Vector3(0.0, 0.0, -0.25), "max_gap_cm": 5.0},
		{"needle": "090_high_deflect_far", "offset": Vector3(0.0, 0.0, 0.25), "max_gap_cm": 16.0},
		{"needle": "090_midheight_deflect_far", "offset": Vector3(0.0, 0.0, 0.30), "max_gap_cm": 5.0},
		{"needle": "090_midheight_deflect_far", "offset": Vector3(0.0, 0.0, -0.25), "max_gap_cm": 5.0},
		{"needle": "000_trunk_holdball", "offset": Vector3(0.22, 0.0, 0.20), "max_gap_cm": 5.0},
		{"needle": "000_high_holdball", "offset": Vector3(-0.20, 0.0, -0.25), "max_gap_cm": 5.0},
	]

	for tc in test_cases:
		var match_path := ""
		for e in deflect_entries:
			if String(e["name"]).ends_with(String(tc["needle"])):
				match_path = String(e["path"])
				break
		if match_path.is_empty():
			errors.append("Could not find deflect clip ending with " + String(tc["needle"]))
			continue
		if not lab.load_clip_by_path(match_path, String(tc["needle"])):
			errors.append("Failed to load clip " + match_path)
			continue

		var clip: GpfAnimClip = lab.get_current_clip()
		lab.set_ik_enabled(true)
		lab.set_target_offset(tc["offset"])
		lab.set_frame(float(clip.touch_frame))
		var stats: Dictionary = lab.get_current_stats()

		var gap_raw_cm := float(stats["gap_raw"]) * 100.0
		var gap_ik_cm := float(stats["gap_ik"]) * 100.0
		var sh_deg := float(stats["shoulder_delta_deg"])
		var el_deg := float(stats["elbow_delta_deg"])
		var torso_deg := float(stats["torso_delta_deg"])

		print("  [IK] %-26s off=%-18s raw=%.1fcm -> ik=%.1fcm  (sh=%.1f° el=%.1f° torso=%.1f° arms=%s)" % [
			tc["needle"], tc["offset"], gap_raw_cm, gap_ik_cm, sh_deg, el_deg, torso_deg, stats["active_arms"]
		])

		if gap_ik_cm > float(tc["max_gap_cm"]):
			errors.append("IK gap too large on %s (%s): raw=%.1fcm ik=%.1fcm" % [tc["needle"], tc["offset"], gap_raw_cm, gap_ik_cm])
		if gap_ik_cm >= gap_raw_cm and gap_raw_cm > 3.0:
			errors.append("IK did not improve gap on %s: raw=%.1fcm ik=%.1fcm" % [tc["needle"], gap_raw_cm, gap_ik_cm])
		if is_nan(gap_ik_cm) or is_nan(sh_deg) or is_nan(el_deg):
			errors.append("NaN detected in IK solver on " + String(tc["needle"]))

		# Verify frame 0 (outside lead window) keeps weight == 0 when touch_frame > lead_frames.
		if clip.touch_frame > int(lab.get_ik_solver().lead_frames) + 1:
			lab.set_frame(0.0)
			var f0_stats: Dictionary = lab.get_current_stats()
			if float(f0_stats["ik_weight"]) > 0.001:
				errors.append("Expected ik_weight==0 at frame 0 on %s, got %.3f" % [tc["needle"], float(f0_stats["ik_weight"])])

	lab.queue_free()
	await process_frame
	_finish(errors)


func _finish(errors: Array[String]) -> void:
	if errors.is_empty():
		print("PASS: check_keeper_lab.gd")
		quit(0)
	else:
		for err in errors:
			printerr("FAIL: " + err)
		quit(1)
