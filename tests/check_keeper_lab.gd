extends SceneTree
# Headless verification for Keeper Plasticity Lab (GpfAnimClip + KeeperArmIk + keeper_lab.tscn).

const _Hands := preload("res://scripts/match/gpf_hands.gd")
const _Deflection := preload("res://scripts/lab/keeper_deflection.gd")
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

	# 5. Verify fresh full-root-motion Mixamo clips in assets/lab_anims/mixamo/ load & solve with IK.
	var lab_dir := ProjectSettings.globalize_path("res://assets/lab_anims/mixamo")
	var mixamo_cases := [
		{"file": "body_block_far.anim", "offset": Vector3(0.0, 0.0, 0.22), "max_gap_cm": 5.0},
		{"file": "body_block_compact_r.anim", "offset": Vector3(0.0, 0.0, 0.20), "max_gap_cm": 5.0},
		{"file": "body_block_compact_l.anim", "offset": Vector3(0.0, 0.0, 0.20), "max_gap_cm": 5.0},
		{"file": "diving_save_2.anim", "offset": Vector3(0.0, 0.0, 0.25), "max_gap_cm": 5.0},
		{"file": "catch_head.anim", "offset": Vector3(-0.20, 0.0, 0.16), "max_gap_cm": 5.0},
		{"file": "catch_middle.anim", "offset": Vector3(0.18, 0.0, 0.15), "max_gap_cm": 5.0},
		{"file": "catch_top_jump.anim", "offset": Vector3(0.18, 0.0, -0.18), "max_gap_cm": 5.0},
		{"file": "catch_out_jump.anim", "offset": Vector3(-0.18, 0.0, -0.18), "max_gap_cm": 5.0},
		{"file": "catch_scoop.anim", "offset": Vector3(0.18, 0.0, 0.18), "max_gap_cm": 5.0},
	]
	for mc in mixamo_cases:
		var full_path := lab_dir.path_join(String(mc["file"]))
		if not FileAccess.file_exists(full_path):
			continue
		if not lab.load_clip_by_path(full_path, "mixamo/" + String(mc["file"]).trim_suffix(".anim")):
			errors.append("Failed to load Mixamo clip " + full_path)
			continue
		var mclip: GpfAnimClip = lab.get_current_clip()
		lab.set_ik_enabled(true)
		lab.set_target_offset(mc["offset"])
		lab.set_frame(float(mclip.touch_frame))
		var mstats: Dictionary = lab.get_current_stats()
		var mgap_raw := float(mstats["gap_raw"]) * 100.0
		var mgap_ik := float(mstats["gap_ik"]) * 100.0
		print("  [MIXAMO] %-24s off=%-18s raw=%.1fcm -> ik=%.1fcm  (sh=%.1f° el=%.1f° torso=%.1f° arms=%s)" % [
			mc["file"], mc["offset"], mgap_raw, mgap_ik,
			float(mstats["shoulder_delta_deg"]), float(mstats["elbow_delta_deg"]),
			float(mstats["torso_delta_deg"]), mstats["active_arms"]
		])
		if mgap_ik > float(mc["max_gap_cm"]):
			errors.append("Mixamo IK gap too large on %s: raw=%.1fcm ik=%.1fcm" % [mc["file"], mgap_raw, mgap_ik])

	# 5b. Verify 3-zone + Top-Hand rule and flexible origin/target API on diving_save_9.
	var ds9_path := lab_dir.path_join("diving_save_9.anim")
	if FileAccess.file_exists(ds9_path):
		lab.load_clip_by_path(ds9_path, "mixamo/diving_save_9")
		var ds9: GpfAnimClip = lab.get_current_clip()
		lab.set_ik_enabled(true)
		lab.set_custom_origin(10.0, 14.0, 0.11)
		# Test progression across heights on diving_save_9: nominal -> mid-high -> top corner (+60cm)
		for dz in [0.0, 0.25, 0.45, 0.60]:
			lab.set_target_offset(Vector3(0.0, 0.0, dz))
			lab.set_frame(float(ds9.touch_frame))
			var sd: Dictionary = lab.get_current_stats()
			print("  [3-ZONE] diving_save_9 dZ=%+.2fm -> zone=%d arms=%-22s gap=%.1fcm boost=%.0fcm" % [
				dz, int(sd["ik_zone"]), sd["active_arms"], float(sd["gap_ik"]) * 100.0, float(sd["body_boost_m"]) * 100.0
			])
		lab.set_target_offset(Vector3(0.0, 0.0, 0.60))
		lab.set_frame(float(ds9.touch_frame))
		var s_top: Dictionary = lab.get_current_stats()
		if int(s_top["ik_zone"]) != 3:
			errors.append("Expected dZ=+0.60m top-corner save on diving_save_9 to use Zone 3 (1-hand top hand), got zone=%d (%s)" % [int(s_top["ik_zone"]), s_top["active_arms"]])
		lab.set_absolute_target(Vector3(-2.6, -0.8, 1.85))
		lab.set_frame(float(ds9.touch_frame))

		# 5c. Verify Hybrid Deflection & Glove Power-Through outcomes on diving_save_9.
		# Use central edge-of-box striker (0m, 14m) so shots are genuinely on target!
		lab.set_custom_origin(0.0, 14.0, 0.11)
		lab.set_deflection_mode(_Deflection.Mode.AUTO)
		lab.set_allow_power_through(true)
		var def_cases := [
			{"label": "Parry", "off": Vector3(0.20, 0.0, -0.08), "spd": 19.0, "sk": 0.85},
			{"label": "Tip Bar", "off": Vector3(0.0, 0.0, 0.50), "spd": 25.0, "sk": 0.82},
			{"label": "Tip Wide", "off": Vector3(0.0, 0.0, 0.20), "spd": 25.0, "sk": 0.78},
			{"label": "Power-Thru", "off": Vector3(0.0, 0.0, 0.55), "spd": 35.0, "sk": 0.55},
		]
		var saw_corner := false
		var saw_power_thru := false
		var saw_parry := false
		for dc in def_cases:
			lab.set_shot_speed(float(dc["spd"]))
			lab.set_gk_skill(float(dc["sk"]))
			lab.set_target_offset(dc["off"])
			lab.set_frame(float(ds9.touch_frame))
			var dr: Dictionary = lab.get_deflection_result()
			var oc := int(dr.get("outcome", -1))
			print("  [DEFLECT] %-10s spd=%2.0f sk=%.2f -> %-30s (firm=%2d%% dv=%.1f/%.1f bend=%3.0f° goal=%s)" % [
				dc["label"], float(dc["spd"]), float(dc["sk"]),
				String(dr.get("outcome_name", "?")),
				int(roundf(float(dr.get("glove_firmness", 0.0)) * 100.0)),
				float(dr.get("impulse_used", 0.0)),
				float(dr.get("impulse_budget", 0.0)),
				float(dr.get("deflect_angle_deg", 0.0)),
				str(dr.get("crosses_goal", false)),
			])
			if oc == _Deflection.Outcome.PARRY_WIDE:
				saw_parry = true
			if oc == _Deflection.Outcome.TIP_OVER or oc == _Deflection.Outcome.TIP_WIDE:
				saw_corner = true
			if oc == _Deflection.Outcome.POWERED_THROUGH and bool(dr.get("made_contact", false)) and bool(dr.get("crosses_goal", false)):
				saw_power_thru = true
		if not saw_parry:
			errors.append("Expected Parry preset to trigger PARRY_WIDE")
		if not saw_corner:
			errors.append("Expected Tip preset to trigger TIP_OVER or TIP_WIDE")
		if not saw_power_thru:
			errors.append("Expected Power-Thru preset to trigger POWERED_THROUGH (made_contact=true, crosses_goal=true)")

	# 5d. Verify all 5 user-review fixes:
	#   (1) Wider 2-hand zone on body_block_compact_l
	#   (2) Strict ground floor on gloves across dives/blocks even at negative dZ
	#   (3) No glove-into-ball penetration on catch_head / catch_middle post-catch hold
	#   (4) Per-clip realistic envelope on catch_head and catch_scoop
	#   (5) Foot grounding on catch_middle (grounded) vs genuine airtime on catch_top_jump
	var bbl_path := lab_dir.path_join("body_block_compact_l.anim")
	if FileAccess.file_exists(bbl_path):
		lab.load_clip_by_path(bbl_path, "mixamo/body_block_compact_l")
		var bbl: GpfAnimClip = lab.get_current_clip()
		lab.set_ik_enabled(true)
		var zone1_hits := 0
		for dz_bb in [-0.12, 0.0, 0.12, 0.20]:
			lab.set_target_offset(Vector3(0.0, 0.0, dz_bb))
			lab.set_frame(float(bbl.touch_frame))
			var sb: Dictionary = lab.get_current_stats()
			if int(sb["ik_zone"]) == 1:
				zone1_hits += 1
			print("  [BB-L] dZ=%+.2fm -> zone=%d arms=%-22s lp.z=%.3f rp.z=%.3f" % [
				dz_bb, int(sb["ik_zone"]), sb["active_arms"],
				(sb["left_palm_ik"] as Vector3).z, (sb["right_palm_ik"] as Vector3).z
			])
		if zone1_hits < 3:
			errors.append("Expected wide 2-hand Zone 1 corridor on body_block_compact_l (>=3 hits), got %d" % zone1_hits)

	# Ground-floor check across all diving/scoop clips (including aggressive negative dZ)
	for clip_f in ["body_block_compact_l.anim", "body_block_far.anim", "diving_save_2.anim", "diving_save_9.anim", "catch_scoop.anim"]:
		var cp := lab_dir.path_join(clip_f)
		if not FileAccess.file_exists(cp):
			continue
		lab.load_clip_by_path(cp, "mixamo/" + clip_f.trim_suffix(".anim"))
		var cc: GpfAnimClip = lab.get_current_clip()
		lab.set_target_offset(Vector3(0.0, 0.0, -0.60))
		var min_pz := 99.0
		for f_idx in range(0, cc.frame_count + 1, 10):
			lab.set_frame(float(f_idx))
			var stf: Dictionary = lab.get_current_stats()
			min_pz = minf(min_pz, minf((stf["left_palm_ik"] as Vector3).z, (stf["right_palm_ik"] as Vector3).z))
		print("  [FLOOR] %-26s min_palm_z=%.3fm" % [clip_f, min_pz])
		if min_pz < 0.020:
			errors.append("Glove clipped below turf on %s: min_palm_z=%.3fm" % [clip_f, min_pz])

	# Post-catch glove-outside-ball clearance + clip envelope check on catch_head
	var ch_path := lab_dir.path_join("catch_head.anim")
	if FileAccess.file_exists(ch_path):
		lab.load_clip_by_path(ch_path, "mixamo/catch_head")
		var ch: GpfAnimClip = lab.get_current_clip()
		lab.set_target_offset(Vector3.ZERO)
		for f_check in [ch.touch_frame, mini(ch.frame_count, ch.touch_frame + 45)]:
			lab.set_frame(float(f_check))
			var sch: Dictionary = lab.get_current_stats()
			var pdist := ((sch["left_palm_ik"] as Vector3) - (sch["right_palm_ik"] as Vector3)).length()
			print("  [GRIP] catch_head f=%d palm_dist=%.3fm" % [f_check, pdist])
			if pdist < 0.235:
				errors.append("Gloves penetrated ball on catch_head f=%d: palm_dist=%.3fm" % [f_check, pdist])
		# Envelope rejects stomach-height target on catch_head
		lab.set_absolute_target(Vector3(0.0, -0.85, 0.75))
		lab.set_frame(float(ch.touch_frame))
		var s_env: Dictionary = lab.get_current_stats()
		if not bool(s_env.get("outside_envelope", false)):
			errors.append("Expected stomach-height target (Z=0.75m) to be flagged outside catch_head envelope")

	# Foot grounding check: catch_middle grounded vs catch_top_jump genuinely airborne at peak
	var cm_path := lab_dir.path_join("catch_middle.anim")
	var ct_path := lab_dir.path_join("catch_top_jump.anim")
	if FileAccess.file_exists(cm_path) and FileAccess.file_exists(ct_path):
		var cm_clip := GpfAnimClip.load_from_file(cm_path, "catch_middle")
		var min_sole_cm := 99.0
		var max_sole_cm := -99.0
		for fi in range(0, cm_clip.frame_count + 1, 8):
			var fk_cm := KeeperArmIk.compute_fk(cm_clip.sample_pose(float(fi)))
			var lz := ((fk_cm["left_ankle"] as Transform3D) * Vector3(0.0, -0.04, -0.09)).z
			var rz := ((fk_cm["right_ankle"] as Transform3D) * Vector3(0.0, -0.04, -0.09)).z
			var low_s := minf(lz, rz)
			min_sole_cm = minf(min_sole_cm, low_s)
			max_sole_cm = maxf(max_sole_cm, low_s)
		print("  [FEET] catch_middle lowest_sole_z range=[%.3f .. %.3f]m" % [min_sole_cm, max_sole_cm])
		if min_sole_cm < -0.025 or max_sole_cm > 0.06:
			errors.append("catch_middle feet floated or sank: sole_z=[%.3f..%.3f]m" % [min_sole_cm, max_sole_cm])

		var ct_clip := GpfAnimClip.load_from_file(ct_path, "catch_top_jump")
		var fk_peak := KeeperArmIk.compute_fk(ct_clip.sample_pose(float(ct_clip.touch_frame)))
		var peak_sole := minf(
			((fk_peak["left_ankle"] as Transform3D) * Vector3(0.0, -0.04, -0.09)).z,
			((fk_peak["right_ankle"] as Transform3D) * Vector3(0.0, -0.04, -0.09)).z
		)
		print("  [FEET] catch_top_jump peak lowest_sole_z=%.3fm (airborne)" % peak_sole)
		if peak_sole < 0.30:
			errors.append("catch_top_jump lost genuine jump airtime: peak_sole=%.3fm" % peak_sole)

	# 5e. Verify Batch #2 fixes:
	#   (1) catch_middle f=154 horizontal grip (no diagonal tilt)
	#   (2) catch_middle f=27 dZ=-0.22m Dive Boost never pushes boots under turf
	#   (3) gk_miss has active ball flight + IK reach at peak jump
	if FileAccess.file_exists(cm_path):
		lab.load_clip_by_path(cm_path, "mixamo/catch_middle")
		var cm2: GpfAnimClip = lab.get_current_clip()
		lab.set_ik_enabled(true)
		lab.set_target_offset(Vector3(0.0, 0.0, 0.25))
		lab.set_frame(154.0)
		var st154: Dictionary = lab.get_current_stats()
		var lp154: Vector3 = st154["left_palm_ik"]
		var rp154: Vector3 = st154["right_palm_ik"]
		var dz_hands := absf(lp154.z - rp154.z)
		print("  [GRIP-H] catch_middle f=154 pdist=%.3fm |lp.z-rp.z|=%.3fm" % [(lp154 - rp154).length(), dz_hands])
		if dz_hands > 0.05:
			errors.append("catch_middle f=154 hands still diagonal: |lp.z-rp.z|=%.3fm" % dz_hands)

		# Exact screenshot case: f=27, dZ=-0.22m -> boots must NOT sink underground!
		lab.set_target_offset(Vector3(0.0, 0.0, -0.22))
		var solved27: Dictionary = lab.get_ik_solver().solve(cm2, 27.0, cm2.touch_pos + Vector3(0.0, 0.0, -0.22))
		var fk27 := KeeperArmIk.compute_fk(solved27["pose"])
		var sole27 := minf(
			((fk27["left_ankle"] as Transform3D) * Vector3(0.0, -0.04, -0.09)).z,
			((fk27["right_ankle"] as Transform3D) * Vector3(0.0, -0.04, -0.09)).z
		)
		print("  [BOOST-FLOOR] catch_middle f=27 dZ=-0.22m lowest_sole_z=%.3fm" % sole27)
		if sole27 < -0.01:
			errors.append("Dive Boost sank boots underground on catch_middle f=27: sole_z=%.3fm" % sole27)

	var miss_path := lab_dir.path_join("gk_miss.anim")
	if FileAccess.file_exists(miss_path):
		lab.load_clip_by_path(miss_path, "mixamo/gk_miss")
		var mc_clip: GpfAnimClip = lab.get_current_clip()
		lab.set_ik_enabled(true)
		lab.set_target_offset(Vector3.ZERO)
		lab.set_frame(float(mc_clip.touch_frame))
		var smiss: Dictionary = lab.get_current_stats()
		var dmiss: Dictionary = lab.get_deflection_result()
		print("  [GK_MISS] touch=%d gap_raw=%.1fcm -> gap_ik=%.1fcm sh=%.1f° outcome=%s goal=%s" % [
			mc_clip.touch_frame, float(smiss["gap_raw"]) * 100.0, float(smiss["gap_ik"]) * 100.0,
			float(smiss["shoulder_delta_deg"]), String(dmiss.get("outcome_name", "?")), str(dmiss.get("crosses_goal", false))
		])
		if mc_clip.touch_frame < 0:
			errors.append("gk_miss should have a valid touch_frame for ball flight & IK reach")
		if float(smiss["ik_weight"]) < 0.9:
			errors.append("gk_miss IK should be active at peak jump touch_frame")
		if not bool(dmiss.get("crosses_goal", false)) or bool(dmiss.get("made_contact", true)):
			errors.append("Expected gk_miss nominal chip to sail just over gloves into goal, got %s" % String(dmiss.get("outcome_name", "?")))
		# Lowering dZ by 22cm should allow the keeper to tip/save the chip!
		lab.set_target_offset(Vector3(0.0, 0.0, -0.22))
		lab.set_frame(float(mc_clip.touch_frame))
		var dmiss_save: Dictionary = lab.get_deflection_result()
		print("  [GK_MISS-LOW] dZ=-0.22m -> outcome=%s contact=%s" % [
			String(dmiss_save.get("outcome_name", "?")), str(dmiss_save.get("made_contact", false))
		])
		if not bool(dmiss_save.get("made_contact", false)):
			errors.append("Expected lowering dZ on gk_miss to allow keeper contact/save")

	# 5f. Verify distribution clip gk_pass_roll (hold -> release -> smooth ground roll + mirror)
	var pass_path := lab_dir.path_join("gk_pass_roll.anim")
	if FileAccess.file_exists(pass_path):
		lab.load_clip_by_path(pass_path, "mixamo/gk_pass_roll")
		var pclip: GpfAnimClip = lab.get_current_clip()
		if not pclip.is_distribution():
			errors.append("Expected gk_pass_roll to be recognized as distribution clip")
		if pclip.mirrored().incoming_retain_bone() != "left_elbow":
			errors.append("Expected mirrored gk_pass_roll incoming_retain_bone == left_elbow, got %s" % pclip.mirrored().incoming_retain_bone())
		lab.set_frame(10.0)
		var st_p0: Dictionary = lab.get_current_stats()
		var pdist0 := ((st_p0["left_palm_ik"] as Vector3) - (st_p0["right_palm_ik"] as Vector3)).length()
		var dp: Dictionary = lab.get_deflection_result()
		var p_rel := _Deflection.sample_flight(dp, 0.0)
		var p_1s := _Deflection.sample_flight(dp, 1.0)
		var roll_dist := (p_1s - p_rel).length()
		print("  [PASS-ROLL] hold_pdist=%.3fm | release=%s -> +1s=%s (rolled %.1fm, z=%.2fm)" % [
			pdist0, p_rel, p_1s, roll_dist, p_1s.z
		])
		if pdist0 < 0.24:
			errors.append("Pre-release gloves penetrated ball on gk_pass_roll: pdist=%.3fm" % pdist0)
		if roll_dist < 6.0 or p_1s.y >= p_rel.y or absf(p_1s.z - 0.11) > 0.05:
			errors.append("Expected gk_pass_roll to roll forward smoothly on grass, got dist=%.1fm p_1s=%s" % [roll_dist, p_1s])
		# Verify Pass Yaw rotationSmuggle redirects the pass cleanly toward the flank!
		lab.set_pass_yaw(45.0)
		var dp_y: Dictionary = lab.get_deflection_result()
		var v_y: Vector3 = dp_y.get("v_out", Vector3.ZERO)
		print("  [PASS-YAW] yaw=+45° v_out=(%+.1f, %+.1f, %+.1f)" % [v_y.x, v_y.y, v_y.z])
		if absf(v_y.x) < 4.0:
			errors.append("Expected Pass Yaw +45° to send roll pass diagonally sideways, got v_out=%s" % v_y)
		lab.set_pass_yaw(0.0)

	# 5f-2. Verify overhand throw distribution clip gk_throw_overhand (hold -> windup -> high arc release + mirror + Pass Yaw)
	var throw_path := lab_dir.path_join("gk_throw_overhand.anim")
	if FileAccess.file_exists(throw_path):
		lab.load_clip_by_path(throw_path, "mixamo/gk_throw_overhand")
		var tclip: GpfAnimClip = lab.get_current_clip()
		if not tclip.is_distribution():
			errors.append("Expected gk_throw_overhand to be recognized as distribution clip")
		if tclip.mirrored().incoming_retain_bone() != "left_elbow":
			errors.append("Expected mirrored gk_throw_overhand incoming_retain_bone == left_elbow, got %s" % tclip.mirrored().incoming_retain_bone())
		lab.set_frame(30.0)
		var st_t0: Dictionary = lab.get_current_stats()
		var tdist0 := ((st_t0["left_palm_ik"] as Vector3) - (st_t0["right_palm_ik"] as Vector3)).length()
		var dt_res: Dictionary = lab.get_deflection_result()
		var t_pts: PackedVector3Array = dt_res.get("flight_points", PackedVector3Array())
		var t_peak_z := 0.0
		var t_p0 := _Deflection.sample_flight(dt_res, 0.0)
		var t_p15 := _Deflection.sample_flight(dt_res, 1.5)
		for pt in t_pts:
			t_peak_z = maxf(t_peak_z, pt.z)
		var t_dist := Vector2(t_p15.x - t_p0.x, t_p15.y - t_p0.y).length()
		print("  [THROW-HIGH] hold_pdist=%.3fm | release_z=%.2fm -> peak_z=%.2fm, +1.5s dist=%.1fm" % [
			tdist0, t_p0.z, t_peak_z, t_dist
		])
		if tdist0 < 0.24:
			errors.append("Pre-release gloves penetrated ball on gk_throw_overhand: pdist=%.3fm" % tdist0)
		if t_p0.z < 1.65 or t_peak_z < 3.5 or t_dist < 22.0:
			errors.append("Expected gk_throw_overhand high long arc, got release_z=%.2f peak_z=%.2f dist=%.1f" % [t_p0.z, t_peak_z, t_dist])
		lab.set_pass_yaw(-50.0)
		var dt_y: Dictionary = lab.get_deflection_result()
		var v_ty: Vector3 = dt_y.get("v_out", Vector3.ZERO)
		if absf(v_ty.x) < 10.0:
			errors.append("Expected Pass Yaw -50° on gk_throw_overhand to throw diagonally, got v_out=%s" % v_ty)
		lab.set_pass_yaw(0.0)

	# 5f-3. Verify 3-phase drop-kick distribution clip gk_drop_kick (hold -> drop+bounce -> foot punt + mirror + Pass Yaw)
	var dk_path := lab_dir.path_join("gk_drop_kick.anim")
	if FileAccess.file_exists(dk_path):
		lab.load_clip_by_path(dk_path, "mixamo/gk_drop_kick")
		var dkclip: GpfAnimClip = lab.get_current_clip()
		if not dkclip.is_drop_kick():
			errors.append("Expected gk_drop_kick to be recognized as drop-kick clip")
		var dkm := dkclip.mirrored()
		if dkm.incoming_retain_bone() != "right_elbow" or dkm.kick_bone() != "left_ankle":
			errors.append("Expected mirrored gk_drop_kick retain=right_elbow kick=left_ankle, got %s/%s" % [dkm.incoming_retain_bone(), dkm.kick_bone()])
		lab.set_frame(20.0)
		var st_dk0: Dictionary = lab.get_current_stats()
		var dkdist0 := ((st_dk0["left_palm_ik"] as Vector3) - (st_dk0["right_palm_ik"] as Vector3)).length()
		var dkr: Dictionary = lab.get_deflection_result()
		var dk_bounce_t := float(dkr.get("drop_bounce_t", -1.0))
		var dk_pts: PackedVector3Array = dkr.get("flight_points", PackedVector3Array())
		var dk_peak_z := 0.0
		var dk_p0 := _Deflection.sample_flight(dkr, 0.0)
		var dk_p20 := _Deflection.sample_flight(dkr, 2.0)
		for pt in dk_pts:
			dk_peak_z = maxf(dk_peak_z, pt.z)
		var dk_dist := Vector2(dk_p20.x - dk_p0.x, dk_p20.y - dk_p0.y).length()
		print("  [DROP-KICK] hold_pdist=%.3fm | drop_bounce=%.2fs | strike_z=%.2fm -> peak_z=%.2fm, +2s dist=%.1fm" % [
			dkdist0, dk_bounce_t, dk_p0.z, dk_peak_z, dk_dist
		])
		if dkdist0 < 0.24:
			errors.append("Pre-drop gloves penetrated ball on gk_drop_kick: pdist=%.3fm" % dkdist0)
		# Verify ball stays flush on retaining palm through hand separation (frames 55..75, never floats mid-air!)
		var skel_dk_list := lab.find_children("*", "Skeleton3D", true, false)
		if not skel_dk_list.is_empty():
			var skel_dk := skel_dk_list[0] as Skeleton3D
			var max_dk_gap := 0.0
			for f_sep in range(55, 76):
				lab.set_frame(float(f_sep))
				var st_s: Dictionary = lab.get_current_stats()
				var el_s: Transform3D = st_s["left_elbow_tf"]
				var wn_s := skel_dk.get_node_or_null("GpfGloveAttachment_left/WristPivot") as Node3D
				var wq_s := wn_s.basis.get_rotation_quaternion() if wn_s != null else Quaternion.IDENTITY
				var palm_s: Vector3 = el_s * (_Hands.LEFT_WRIST_PIVOT + wq_s * _Hands.PALM_LOCAL_FROM_WRIST)
				var bp_s: Vector3 = lab._ball_node.position
				max_dk_gap = maxf(max_dk_gap, (bp_s - palm_s).length() - KeeperArmIk.BALL_RADIUS)
			if max_dk_gap > 0.030:
				errors.append("Ball floated off retaining palm during gk_drop_kick hand separation: max_gap=%.3fm" % max_dk_gap)
		if dk_bounce_t <= 0.10 or dk_peak_z < 6.5 or dk_dist < 40.0:
			errors.append("Expected gk_drop_kick bounce + long punt, got bounce=%.2fs peak_z=%.2f dist=%.1f" % [dk_bounce_t, dk_peak_z, dk_dist])
		lab.set_pass_yaw(40.0)
		var dk_y: Dictionary = lab.get_deflection_result()
		var v_dky: Vector3 = dk_y.get("v_out", Vector3.ZERO)
		if absf(v_dky.x) < 12.0:
			errors.append("Expected Pass Yaw +40° on gk_drop_kick to kick diagonally, got v_out=%s" % v_dky)
		lab.set_pass_yaw(0.0)

	# 5g. Verify zero wrist flickering/flipping across diving_save_9, gk_pass_roll, gk_throw_overhand & gk_drop_kick
	var skel_w := lab.find_children("*", "Skeleton3D", true, false)
	if not skel_w.is_empty():
		var sw := skel_w[0] as Skeleton3D
		for wfile in ["diving_save_9.anim", "gk_pass_roll.anim", "gk_throw_overhand.anim", "gk_drop_kick.anim"]:
			var wp := lab_dir.path_join(wfile)
			if not FileAccess.file_exists(wp):
				continue
			lab.load_clip_by_path(wp, "mixamo/" + wfile.trim_suffix(".anim"))
			var wc: GpfAnimClip = lab.get_current_clip()
			var max_w_step := 0.0
			var max_w_frame := -1
			var prev_q := {"left": Quaternion.IDENTITY, "right": Quaternion.IDENTITY}
			for f_w in range(0, mini(wc.frame_count, 200) + 1):
				lab.set_frame(float(f_w))
				for s_raw in ["left", "right"]:
					var s_name := String(s_raw)
					var wpiv := sw.get_node_or_null("GpfGloveAttachment_%s/WristPivot" % s_name) as Node3D
					if wpiv != null:
						var q := wpiv.basis.get_rotation_quaternion().normalized()
						if f_w > 0:
							var step_d := rad_to_deg((prev_q[s_name] as Quaternion).angle_to(q))
							if step_d > max_w_step:
								max_w_step = step_d
								max_w_frame = f_w
						prev_q[s_name] = q
			print("  [WRIST-SMOOTH] %-20s max_step=%.1f°/fr @f=%d" % [wfile, max_w_step, max_w_frame])
			if max_w_step > 12.0:
				errors.append("Wrist flick/jump detected on %s: max_step=%.1f°/fr @f=%d" % [wfile, max_w_step, max_w_frame])

	# 6. Verify GpfHands attaches both goalkeeper gloves and bare hands cleanly.
	var skel_found := lab.find_children("*", "Skeleton3D", true, false)
	if skel_found.is_empty():
		errors.append("No Skeleton3D found in KeeperLab")
	else:
		var skel := skel_found[0] as Skeleton3D
		if skel.get_node_or_null("GpfGloveAttachment_left") == null or skel.get_node_or_null("GpfGloveAttachment_right") == null:
			errors.append("Goalkeeper glove attachments missing on KeeperLab skeleton")
		elif skel.get_node_or_null("GpfGloveAttachment_left/WristPivot") == null or skel.get_node_or_null("GpfGloveAttachment_right/WristPivot") == null:
			errors.append("Procedural WristPivot missing inside goalkeeper glove attachments")
		_Hands.attach_to_skeleton(skel, false)
		if skel.get_node_or_null("GpfHandAttachment_left") == null or skel.get_node_or_null("GpfHandAttachment_right") == null:
			errors.append("Bare hand attachments missing after switching to field-player mode")
		_Hands.attach_to_skeleton(skel, true)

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
