class_name KeeperV2Clips
extends RefCounted
# Normalized goalkeeper animation library for Keeper v2.
# Loads untrimmed Mixamo clips (including gk_idle & gk_sidestep) plus key GPF clips,
# tags explicit biomechanics phase frames (pushoff, takeoff, touch, landing, getup),
# separates pose from baked horizontal root motion, and provides smooth 14-bone pose blending.

const MIXAMO_DIR := "res://assets/lab_anims/mixamo"
const GPF_DEFLECT_IDLE := "res://gpf_data/media/animations/deflect/idle"
const GPF_SPECIAL_IDLE := "res://gpf_data/media/animations/movement_special/idle/special"
const GPF_TEMPLATES := "res://gpf_data/media/animations/templates"
const GPF_SHOT_WALK := "res://gpf_data/media/animations/shot/walk"

# Clip metadata registry: id -> Dictionary
var entries: Dictionary = {}


func load_all() -> bool:
	entries.clear()
	var specs: Array[Dictionary] = [
		# Locomotion & Idle
		{
			"id": "idle", "path": MIXAMO_DIR + "/gk_idle.anim",
			"category": "idle", "mirror": false, "dive_sign": 0, "loop": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 462, "getup": 462,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "idle_ball", "path": MIXAMO_DIR + "/gk_idle_ball.anim",
			"category": "idle_ball", "mirror": false, "dive_sign": 0, "loop": true,
			"pushoff": 0, "takeoff": 0, "touch": 1, "landing": 333, "getup": 333,
			"is_catch": true, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "sidestep_r", "path": MIXAMO_DIR + "/gk_sidestep.anim",
			"category": "sidestep", "mirror": false, "dive_sign": -1, "loop": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 50, "getup": 50,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 2.90,
		},
		{
			"id": "sidestep_l", "path": MIXAMO_DIR + "/gk_sidestep.anim",
			"category": "sidestep", "mirror": true, "dive_sign": 1, "loop": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 50, "getup": 50,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 2.90,
		},
		# 8-Way Goalkeeper Jog / Repositioning Loops (60 fps Mixamo -> 100 Hz)
		{
			"id": "jog_strafe_r", "path": MIXAMO_DIR + "/gk_jog_strafe_r.anim",
			"category": "jog", "mirror": false, "dive_sign": -1, "loop": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 72, "getup": 72,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 2.05,
		},
		{
			"id": "jog_strafe_l", "path": MIXAMO_DIR + "/gk_jog_strafe_r.anim",
			"category": "jog", "mirror": true, "dive_sign": 1, "loop": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 72, "getup": 72,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 2.05,
		},
		{
			"id": "jog_back", "path": MIXAMO_DIR + "/gk_jog_back.anim",
			"category": "jog", "mirror": false, "dive_sign": 0, "loop": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 78, "getup": 78,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 2.05,
		},
		# Native GPF forward run cycles (0.24s half-step seamlessly mirrored into 0.48s left+right stride!)
		{
			"id": "run_fwd", "path": GPF_TEMPLATES + "/dribbleD000.anim",
			"category": "jog", "mirror": false, "dive_sign": 0, "loop": true, "half_cycle": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 48, "getup": 48,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 3.95,
		},
		{
			"id": "sprint_fwd", "path": GPF_TEMPLATES + "/walkD000.anim",
			"category": "jog", "mirror": false, "dive_sign": 0, "loop": true, "half_cycle": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 48, "getup": 48,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 4.65,
		},
		{
			"id": "jog_fwd_diag_l", "path": MIXAMO_DIR + "/gk_jog_fwd_diag.anim",
			"category": "jog", "mirror": false, "dive_sign": 1, "loop": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 83, "getup": 83,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 2.35,
		},
		{
			"id": "jog_fwd_diag_r", "path": MIXAMO_DIR + "/gk_jog_fwd_diag.anim",
			"category": "jog", "mirror": true, "dive_sign": -1, "loop": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 83, "getup": 83,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 2.35,
		},
		{
			"id": "jog_back_diag_r", "path": MIXAMO_DIR + "/gk_jog_back_diag.anim",
			"category": "jog", "mirror": false, "dive_sign": -1, "loop": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 72, "getup": 72,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 2.00,
		},
		{
			"id": "jog_back_diag_l", "path": MIXAMO_DIR + "/gk_jog_back_diag.anim",
			"category": "jog", "mirror": true, "dive_sign": 1, "loop": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 72, "getup": 72,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 2.00,
		},
		# Standing / Jumping Catches
		{
			"id": "catch_scoop", "path": MIXAMO_DIR + "/catch_scoop.anim",
			"category": "catch_low", "mirror": false, "dive_sign": 0, "loop": false,
			"pushoff": 10, "takeoff": 18, "touch": 68, "landing": 120, "getup": 140,
			"is_catch": true, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "catch_middle", "path": MIXAMO_DIR + "/catch_middle.anim",
			"category": "catch_mid", "mirror": false, "dive_sign": 0, "loop": false,
			"pushoff": 0, "takeoff": 4, "touch": 28, "landing": 85, "getup": 105,
			"is_catch": true, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "catch_head", "path": MIXAMO_DIR + "/catch_head.anim",
			"category": "catch_head", "mirror": false, "dive_sign": 0, "loop": false,
			"pushoff": 0, "takeoff": 8, "touch": 36, "landing": 80, "getup": 95,
			"is_catch": true, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "catch_top_jump", "path": MIXAMO_DIR + "/catch_top_jump.anim",
			"category": "catch_high", "mirror": false, "dive_sign": 0, "loop": false,
			"pushoff": 14, "takeoff": 36, "touch": 72, "landing": 110, "getup": 135,
			"is_catch": true, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "catch_out_jump", "path": MIXAMO_DIR + "/catch_out_jump.anim",
			"category": "cross", "mirror": false, "dive_sign": 0, "loop": false,
			"pushoff": 24, "takeoff": 68, "touch": 112, "landing": 152, "getup": 175,
			"is_catch": true, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "tip_over", "path": MIXAMO_DIR + "/gk_miss.anim",
			"category": "tip_over", "mirror": false, "dive_sign": 1, "loop": false,
			"pushoff": 12, "takeoff": 28, "touch": 56, "landing": 92, "getup": 120,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "tip_over_r", "path": MIXAMO_DIR + "/gk_miss.anim",
			"category": "tip_over", "mirror": true, "dive_sign": -1, "loop": false,
			"pushoff": 12, "takeoff": 28, "touch": 56, "landing": 92, "getup": 120,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		# Standing Close Parries / Punches (for fast uncatchable shots straight at or near torso/head!)
		{
			"id": "parry_close_l", "path": GPF_DEFLECT_IDLE + "/000_high_deflect_close.anim",
			"category": "parry_close", "mirror": false, "dive_sign": 1, "loop": false,
			"pushoff": 0, "takeoff": 4, "touch": 12, "landing": 30, "getup": 38,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "parry_close_r", "path": GPF_DEFLECT_IDLE + "/000_high_deflect_close.anim",
			"category": "parry_close", "mirror": true, "dive_sign": -1, "loop": false,
			"pushoff": 0, "takeoff": 4, "touch": 12, "landing": 30, "getup": 38,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "parry_side_r", "path": GPF_DEFLECT_IDLE + "/000_high_deflect_sideclose.anim",
			"category": "parry_close", "mirror": false, "dive_sign": -1, "loop": false,
			"pushoff": 4, "takeoff": 12, "touch": 29, "landing": 48, "getup": 58,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "parry_side_l", "path": GPF_DEFLECT_IDLE + "/000_high_deflect_sideclose.anim",
			"category": "parry_close", "mirror": true, "dive_sign": 1, "loop": false,
			"pushoff": 4, "takeoff": 12, "touch": 29, "landing": 48, "getup": 58,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		# Compact Collapse Saves (untrimmed: starts standing at z=-0.09, collapses smoothly, gets up!)
		{
			"id": "collapse_l", "path": MIXAMO_DIR + "/body_block_compact_l.anim",
			"category": "collapse", "mirror": false, "dive_sign": 1, "loop": false,
			"pushoff": 8, "takeoff": 22, "touch": 68, "landing": 78, "getup": 148,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "collapse_r", "path": MIXAMO_DIR + "/body_block_compact_r.anim",
			"category": "collapse", "mirror": false, "dive_sign": -1, "loop": false,
			"pushoff": 8, "takeoff": 22, "touch": 70, "landing": 80, "getup": 146,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		# Low Far Power Dives (untrimmed body_block_far: start right at explosive crouch-push, full getup!)
		{
			"id": "dive_low_l", "path": MIXAMO_DIR + "/body_block_far.anim",
			"category": "dive_low", "mirror": false, "dive_sign": 1, "loop": false,
			"pushoff": 16, "takeoff": 32, "touch": 70, "landing": 84, "getup": 165,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "dive_low_r", "path": MIXAMO_DIR + "/body_block_far.anim",
			"category": "dive_low", "mirror": true, "dive_sign": -1, "loop": false,
			"pushoff": 16, "takeoff": 32, "touch": 70, "landing": 84, "getup": 165,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		# Mid / High Power Dives (untrimmed diving_save_9: z0=-0.18, explosive leap + full getup!)
		{
			"id": "dive_mid_r", "path": MIXAMO_DIR + "/diving_save_9.anim",
			"category": "dive_mid", "mirror": false, "dive_sign": -1, "loop": false,
			"pushoff": 4, "takeoff": 18, "touch": 58, "landing": 102, "getup": 175,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "dive_mid_l", "path": MIXAMO_DIR + "/diving_save_9.anim",
			"category": "dive_mid", "mirror": true, "dive_sign": 1, "loop": false,
			"pushoff": 4, "takeoff": 18, "touch": 58, "landing": 102, "getup": 175,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		# High Top-Corner Dives (Mixamo diving_save_9 with upward flight parabola + athletic diagonal torso arc)
		{
			"id": "dive_high_mixamo_r", "path": MIXAMO_DIR + "/diving_save_9.anim",
			"category": "dive_high", "mirror": false, "dive_sign": -1, "loop": false,
			"pushoff": 4, "takeoff": 18, "touch": 58, "landing": 102, "getup": 175,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 30.0,
		},
		{
			"id": "dive_high_mixamo_l", "path": MIXAMO_DIR + "/diving_save_9.anim",
			"category": "dive_high", "mirror": true, "dive_sign": 1, "loop": false,
			"pushoff": 4, "takeoff": 18, "touch": 58, "landing": 102, "getup": 175,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 30.0,
		},
		# Legacy High Dive option (for A/B comparison, chains cleanly into stand_up_from_front!)
		{
			"id": "dive_high_gpf_r", "path": GPF_DEFLECT_IDLE + "/090_high_deflect_far.anim",
			"category": "dive_high_gpf", "mirror": false, "dive_sign": -1, "loop": false,
			"pushoff": 4, "takeoff": 14, "touch": 31, "landing": 68, "getup": 83,
			"is_catch": false, "needs_getup": true, "body_pitch_bias": 0.0,
		},
		{
			"id": "dive_high_gpf_l", "path": GPF_DEFLECT_IDLE + "/090_high_deflect_far.anim",
			"category": "dive_high_gpf", "mirror": true, "dive_sign": 1, "loop": false,
			"pushoff": 4, "takeoff": 14, "touch": 31, "landing": 68, "getup": 83,
			"is_catch": false, "needs_getup": true, "body_pitch_bias": 0.0,
		},
		# External Get-Up clip (for any clip ending in lay_front)
		{
			"id": "getup_front", "path": GPF_SPECIAL_IDLE + "/000_stand_up_from_front.anim",
			"category": "getup", "mirror": false, "dive_sign": 0, "loop": false,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 0, "getup": 0,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		# Goalkeeper Ball Distribution (trimmed gpf_data clips whose exact extension,football
		# release frames are 74 for pass_roll and 90 for throw_overhand — matching main match!)
		{
			"id": "throw_roll", "path": "res://gpf_data/media/animations/pass/idle/special/mixamo_gk_pass_roll.anim",
			"category": "distribute", "mirror": false, "dive_sign": 0, "loop": false,
			"pushoff": 0, "takeoff": 0, "touch": 74, "landing": 135, "getup": 135,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		{
			"id": "throw_overhand", "path": "res://gpf_data/media/animations/highpass/idle/special/mixamo_gk_throw_overhand.anim",
			"category": "distribute", "mirror": false, "dive_sign": 0, "loop": false,
			"pushoff": 0, "takeoff": 0, "touch": 90, "landing": 155, "getup": 155,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0,
		},
		# Arena Outfield Attacker Clips (for playable 1v1 FIFA Practice Arena mode in lab)
		{
			"id": "att_idle", "path": GPF_TEMPLATES + "/idleD000.anim",
			"category": "att", "mirror": false, "dive_sign": 0, "loop": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 24, "getup": 24,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 0.0,
		},
		{
			"id": "att_dribble", "path": GPF_TEMPLATES + "/dribbleD000.anim",
			"category": "att", "mirror": false, "dive_sign": 0, "loop": true, "half_cycle": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 48, "getup": 48,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 4.20,
		},
		{
			"id": "att_sprint", "path": GPF_TEMPLATES + "/sprintD000.anim",
			"category": "att", "mirror": false, "dive_sign": 0, "loop": true, "half_cycle": true,
			"pushoff": 0, "takeoff": 0, "touch": -1, "landing": 48, "getup": 48,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 6.95,
		},
		{
			"id": "att_kick", "path": GPF_SHOT_WALK + "/010_short.anim",
			"category": "att", "mirror": false, "dive_sign": 0, "loop": false,
			"pushoff": 0, "takeoff": 0, "touch": 23, "landing": 56, "getup": 56,
			"is_catch": false, "needs_getup": false, "body_pitch_bias": 0.0, "natural_speed": 4.0,
		},
	]

	var cache: Dictionary = {}
	for sp in specs:
		var raw_path: String = String(sp["path"])
		var abs_path := ProjectSettings.globalize_path(raw_path)
		if not FileAccess.file_exists(abs_path):
			push_warning("KeeperV2Clips: missing anim " + raw_path)
			continue
		var base_clip: GpfAnimClip
		if cache.has(abs_path):
			base_clip = cache[abs_path]
		else:
			base_clip = GpfAnimClip.load_from_file(abs_path)
			if base_clip == null:
				continue
			cache[abs_path] = base_clip
		var final_clip: GpfAnimClip = base_clip.mirrored() if bool(sp["mirror"]) else base_clip
		var rec := sp.duplicate()
		rec["clip"] = final_clip
		var is_half := bool(sp.get("half_cycle", false))
		if is_half:
			rec["clip_mirror"] = final_clip.mirrored()
			rec["half_len"] = maxi(1, final_clip.frame_count - 1)
			rec["frame_count"] = maxi(2, (final_clip.frame_count - 1) * 2 + 1)
		else:
			rec["frame_count"] = maxi(1, final_clip.frame_count)
		# Precompute root XY at frame 0 and takeoff for clean motion-warping delta extraction
		var p0 := final_clip.sample_pose(0.0)
		var pt := final_clip.sample_pose(float(sp["takeoff"]))
		var pl := final_clip.sample_pose(float(mini(int(sp["landing"]), final_clip.frame_count - 1)))
		var pe := final_clip.sample_pose(float(maxi(0, final_clip.frame_count - 1)))
		rec["root0"] = p0["player"]["pos"] as Vector3
		rec["root_takeoff"] = pt["player"]["pos"] as Vector3
		rec["root_landing"] = pl["player"]["pos"] as Vector3
		rec["root_end"] = pe["player"]["pos"] as Vector3
		entries[String(sp["id"])] = rec

	return entries.has("idle") and entries.has("dive_mid_r") and entries.has("dive_low_l")


func get_entry(clip_id: String) -> Dictionary:
	return entries.get(clip_id, entries.get("idle", {}))


# Samples a clip with linear drift stripped:
# - For loop clips (idle, sidestep, jog), subtracts ONLY linear cycle drift so authentic
#   pelvis weight-shift sway stays intact and planted feet never skate on ice!
# - For one-shot actions (dives, catches, getups), strips horizontal XY so ballistic/skid physics owns it.
func sample_pose_local(clip_id: String, frame_f: float) -> Dictionary:
	var rec := get_entry(clip_id)
	if rec.is_empty():
		return _neutral_pose()
	var clip: GpfAnimClip = rec["clip"]
	var is_loop := bool(rec["loop"])
	var is_half := bool(rec.get("half_cycle", false))
	if is_half:
		var hlen := float(maxi(1, int(rec.get("half_len", clip.frame_count - 1))))
		var f2 := fposmod(frame_f, hlen * 2.0)
		var use_mirror := (f2 >= hlen)
		var sub_f := (f2 - hlen) if use_mirror else f2
		var src_clip: GpfAnimClip = rec["clip_mirror"] if use_mirror else clip
		var pose_h := src_clip.sample_pose(sub_f)
		var raw_h: Vector3 = pose_h["player"]["pos"]
		var r0h: Vector3 = rec.get("root0", Vector3.ZERO)
		var r1h: Vector3 = rec.get("root_end", Vector3.ZERO)
		if use_mirror:
			r0h = Vector3(-r0h.x, r0h.y, r0h.z)
			r1h = Vector3(-r1h.x, r1h.y, r1h.z)
		var lin_h := r0h.lerp(r1h, sub_f / hlen)
		pose_h["player"]["pos"] = Vector3(raw_h.x - lin_h.x, raw_h.y - lin_h.y, raw_h.z)
		return pose_h
	var fc := float(maxi(1, clip.frame_count - 1))
	var f := fposmod(frame_f, fc) if is_loop else clampf(frame_f, 0.0, fc)
	var pose := clip.sample_pose(f)
	var raw_root: Vector3 = pose["player"]["pos"]
	if is_loop:
		var r0: Vector3 = rec.get("root0", Vector3.ZERO)
		var r1: Vector3 = rec.get("root_end", Vector3.ZERO)
		var lin := r0.lerp(r1, f / fc)
		pose["player"]["pos"] = Vector3(raw_root.x - lin.x, raw_root.y - lin.y, raw_root.z)
	else:
		pose["player"]["pos"] = Vector3(0.0, 0.0, raw_root.z)
	return pose


func sample_authored_root(clip_id: String, frame_f: float) -> Vector3:
	var rec := get_entry(clip_id)
	if rec.is_empty():
		return Vector3.ZERO
	var clip: GpfAnimClip = rec["clip"]
	var fc := float(maxi(1, clip.frame_count - 1))
	var f := fposmod(frame_f, fc) if bool(rec["loop"]) else clampf(frame_f, 0.0, fc)
	var pose := clip.sample_pose(f)
	return pose["player"]["pos"] as Vector3


static func blend_poses(pose_a: Dictionary, pose_b: Dictionary, alpha: float) -> Dictionary:
	var t := clampf(alpha, 0.0, 1.0)
	if t <= 0.0001:
		return clone_pose(pose_a)
	if t >= 0.9999:
		return clone_pose(pose_b)
	var out := {}
	for bname in GpfAnimClip.BONE_NAMES:
		var a: Dictionary = pose_a.get(bname, {"pos": GpfAnimClip.BONE_OFFSETS[bname], "rot": Quaternion.IDENTITY})
		var b: Dictionary = pose_b.get(bname, {"pos": GpfAnimClip.BONE_OFFSETS[bname], "rot": Quaternion.IDENTITY})
		var qa: Quaternion = a["rot"]
		var qb: Quaternion = b["rot"]
		if qa.dot(qb) < 0.0:
			qb = -qb
		out[bname] = {
			"pos": (a["pos"] as Vector3).lerp(b["pos"] as Vector3, t),
			"rot": qa.slerp(qb, t).normalized(),
		}
	return out


static func clone_pose(src: Dictionary) -> Dictionary:
	var copy := {}
	for k in src.keys():
		copy[k] = {
			"pos": src[k]["pos"],
			"rot": src[k]["rot"],
		}
	return copy


static func _neutral_pose() -> Dictionary:
	var p := {}
	for bname in GpfAnimClip.BONE_NAMES:
		p[bname] = {"pos": GpfAnimClip.BONE_OFFSETS[bname], "rot": Quaternion.IDENTITY}
	return p
