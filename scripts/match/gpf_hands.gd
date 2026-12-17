class_name GpfHands
extends RefCounted
# Procedural sculpted goalkeeper gloves and field-player hands attached to the
# 14-bone GPF Skeleton3D (`left_elbow` / `right_elbow`).
#
# In GPF local elbow space:
#   -Z = down the forearm toward fingertips (wrist ~ -0.245, stump tip ~ -0.327)
#   -X (left) / +X (right) = inward palm face (palms face each other when raised forward)
#   -Y = thumb side (points upward when elbows bend forward to catch a ball)

const LEFT_PALM_OFFSET := Vector3(0.012, -0.003, -0.350)
const RIGHT_PALM_OFFSET := Vector3(-0.012, -0.003, -0.350)
const LEFT_WRIST_PIVOT := Vector3(0.012, -0.002, -0.275)
const RIGHT_WRIST_PIVOT := Vector3(-0.012, -0.002, -0.275)
const PALM_LOCAL_FROM_WRIST := Vector3(0.0, -0.001, -0.075) # palm center relative to WristPivot

const TAG_GLOVE := "GpfGloveAttachment"
const TAG_HAND := "GpfHandAttachment"

# Process-wide cached meshes and glove materials (built once per run).
static var _glove_cuff_meshes := {} # "left" / "right" -> ArrayMesh (2 surfaces: cuff, strap)
static var _glove_palm_meshes := {} # "left" / "right" -> ArrayMesh (2 surfaces: backhand, latex palm) — pivoted at wrist!
static var _hand_meshes := {}       # "left" / "right" -> ArrayMesh (1 surface: skin)
static var _mat_cuff: StandardMaterial3D = null
static var _mat_strap: StandardMaterial3D = null
static var _mat_backhand: StandardMaterial3D = null
static var _mat_latex: StandardMaterial3D = null


static func attach_to_skeleton(
	skeleton: Skeleton3D,
	is_goalkeeper: bool,
	skin_material: Material = null
) -> void:
	if skeleton == null:
		return
	clear_from_skeleton(skeleton)
	_ensure_resources()

	for side_raw in ["left", "right"]:
		var side := String(side_raw)
		var bone_name := side + "_elbow"
		var idx := skeleton.find_bone(bone_name)
		if idx < 0:
			continue
		var attach := BoneAttachment3D.new()
		attach.name = ("%s_%s" % [TAG_GLOVE if is_goalkeeper else TAG_HAND, side])
		attach.bone_name = bone_name
		skeleton.add_child(attach)

		if is_goalkeeper:
			var cuff_mi := MeshInstance3D.new()
			cuff_mi.name = "CuffMesh"
			cuff_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			cuff_mi.mesh = _glove_cuff_meshes[side]
			cuff_mi.set_surface_override_material(0, _mat_cuff)
			cuff_mi.set_surface_override_material(1, _mat_strap)
			attach.add_child(cuff_mi)

			var wrist := Node3D.new()
			wrist.name = "WristPivot"
			wrist.position = LEFT_WRIST_PIVOT if side == "left" else RIGHT_WRIST_PIVOT
			attach.add_child(wrist)

			var palm_mi := MeshInstance3D.new()
			palm_mi.name = "Mesh"
			palm_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			palm_mi.mesh = _glove_palm_meshes[side]
			palm_mi.set_surface_override_material(0, _mat_backhand)
			palm_mi.set_surface_override_material(1, _mat_latex)
			wrist.add_child(palm_mi)
		else:
			var mi := MeshInstance3D.new()
			mi.name = "Mesh"
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
			mi.mesh = _hand_meshes[side]
			if skin_material != null:
				mi.set_surface_override_material(0, skin_material)
			attach.add_child(mi)


static func reset_wrists(skeleton: Skeleton3D) -> void:
	if skeleton == null:
		return
	for side_raw in ["left", "right"]:
		var wrist := _get_wrist_pivot(skeleton, String(side_raw))
		if wrist != null:
			wrist.basis = Basis.IDENTITY


static func set_wrist_rotation(skeleton: Skeleton3D, side: String, q: Quaternion) -> void:
	var wrist := _get_wrist_pivot(skeleton, side)
	if wrist != null:
		wrist.basis = Basis(q.normalized())


# Procedurally rotates the glove WristPivot in local elbow space so the white latex palm faces
# `desired_normal_raw` (in raw GPF coordinates), with smooth singularity-free clamping so the
# wrist NEVER flips across ±180° or waves unnaturally during a dive.
static func aim_wrist_normal(
	skeleton: Skeleton3D,
	side: String,
	elbow_tf_raw: Transform3D,
	desired_normal_raw: Vector3,
	weight: float = 1.0,
	cup_rad: float = 0.0,
	max_twist_deg: float = 42.0
) -> Quaternion:
	var wrist := _get_wrist_pivot(skeleton, side)
	var w := clampf(weight, 0.0, 1.0)
	if w <= 1e-4 or desired_normal_raw.length_squared() < 1e-5:
		if wrist != null:
			wrist.basis = Basis.IDENTITY
		return Quaternion.IDENTITY

	var side_sign := 1.0 if side == "left" else -1.0
	var base_palm_normal := Vector3(-side_sign, 0.0, 0.0)

	# Transform desired palm normal into local elbow space.
	var local_dir := (elbow_tf_raw.basis.inverse() * desired_normal_raw.normalized()).normalized()

	# 1. Singularity-free forearm twist around local Z.
	# Using atan2 with smooth back-hemisphere fade guarantees zero ±180° flips!
	# For one-handed overhand throws, callers can pass max_twist_deg=85° to allow natural forearm supination.
	var xy_len := Vector2(local_dir.x, local_dir.y).length()
	var xy_fade := clampf((xy_len - 0.05) / 0.25, 0.0, 1.0)
	var twist_rad := 0.0
	if xy_fade > 0.001:
		var fwd_comp := local_dir.x * base_palm_normal.x # >0 when desired normal is on palm side
		var side_comp := local_dir.y * base_palm_normal.x # perpendicular component in XY
		var sup_w := clampf((max_twist_deg - 45.0) / 35.0, 0.0, 1.0)
		var ff_base := clampf((fwd_comp / xy_len + 0.55) / 1.10, 0.0, 1.0)
		var ff_sup := clampf((fwd_comp / xy_len + 0.85) / 0.85, 0.0, 1.0)
		var front_fade := lerpf(ff_base, ff_sup, sup_w)
		var denom_floor := lerpf(0.35, 0.08, sup_w) * xy_len
		var raw_twist := atan2(side_comp, maxf(denom_floor, fwd_comp))
		var max_tw := deg_to_rad(clampf(max_twist_deg, 15.0, 88.0))
		twist_rad = clampf(raw_twist, -max_tw, max_tw) * front_fade * xy_fade

	var q_twist := Quaternion(Vector3(0.0, 0.0, 1.0), twist_rad)
	var dir_after_twist := q_twist.inverse() * local_dir

	# 2. Calm anatomical wrist flexion/extension around local Y (-34° .. +34°).
	var forward_z := clampf(dir_after_twist.z, -0.65, 0.65)
	var flex_from_dir := asin(forward_z) * 0.55 * side_sign
	var total_flex := clampf(flex_from_dir + cup_rad * side_sign, deg_to_rad(-34.0), deg_to_rad(34.0))
	var q_flex := Quaternion(Vector3(0.0, 1.0, 0.0), total_flex)

	var final_q := Quaternion.IDENTITY.slerp((q_twist * q_flex).normalized(), w).normalized()
	if wrist != null:
		wrist.basis = Basis(final_q)
	return final_q


# Computes the exact raw-GPF position of a ball resting flush against the outside of the
# white latex palm (accounting for current WristPivot rotation!).
static func compute_ball_on_palm_raw(
	side: String,
	elbow_tf_raw: Transform3D,
	wrist_q: Quaternion,
	ball_radius: float = 0.11,
	pad_offset: float = 0.018
) -> Vector3:
	var side_sign := 1.0 if side == "left" else -1.0
	var wrist_pos_local := LEFT_WRIST_PIVOT if side == "left" else RIGHT_WRIST_PIVOT
	var palm_normal_local := Vector3(-side_sign, 0.0, 0.0)
	var ball_in_wrist := PALM_LOCAL_FROM_WRIST + palm_normal_local * (ball_radius + pad_offset)
	var ball_in_elbow := wrist_pos_local + wrist_q * ball_in_wrist
	return elbow_tf_raw * ball_in_elbow


static func _get_wrist_pivot(skeleton: Skeleton3D, side: String) -> Node3D:
	if skeleton == null:
		return null
	var attach := skeleton.get_node_or_null("%s_%s" % [TAG_GLOVE, side])
	if attach == null:
		return null
	return attach.get_node_or_null("WristPivot") as Node3D


static func update_skin_material(skeleton: Skeleton3D, skin_material: Material) -> void:
	if skeleton == null or skin_material == null:
		return
	for side in ["left", "right"]:
		var attach := skeleton.get_node_or_null("%s_%s" % [TAG_HAND, side])
		if attach == null:
			continue
		var mi := attach.get_node_or_null("Mesh") as MeshInstance3D
		if mi != null:
			mi.set_surface_override_material(0, skin_material)


static func clear_from_skeleton(skeleton: Skeleton3D) -> void:
	if skeleton == null:
		return
	for prefix in [TAG_GLOVE, TAG_HAND]:
		for side in ["left", "right"]:
			var node := skeleton.get_node_or_null("%s_%s" % [prefix, side])
			if node != null:
				skeleton.remove_child(node)
				node.queue_free()


static func _ensure_resources() -> void:
	if _mat_cuff == null:
		_mat_cuff = StandardMaterial3D.new()
		_mat_cuff.albedo_color = Color(0.11, 0.13, 0.17)
		_mat_cuff.roughness = 0.82

		_mat_strap = StandardMaterial3D.new()
		_mat_strap.albedo_color = Color(0.92, 0.94, 0.96)
		_mat_strap.roughness = 0.55

		_mat_backhand = StandardMaterial3D.new()
		_mat_backhand.albedo_color = Color(0.10, 0.78, 0.92) # crisp modern keeper accent
		_mat_backhand.roughness = 0.45

		_mat_latex = StandardMaterial3D.new()
		_mat_latex.albedo_color = Color(0.96, 0.97, 0.96) # grippy white latex palm
		_mat_latex.roughness = 0.68

	if _glove_cuff_meshes.is_empty():
		var l_pair := _build_glove_parts(1.0)
		var r_pair := _build_glove_parts(-1.0)
		_glove_cuff_meshes["left"] = l_pair["cuff"]
		_glove_palm_meshes["left"] = l_pair["palm"]
		_glove_cuff_meshes["right"] = r_pair["cuff"]
		_glove_palm_meshes["right"] = r_pair["palm"]

	if _hand_meshes.is_empty():
		_hand_meshes["left"] = _build_hand_mesh(1.0)
		_hand_meshes["right"] = _build_hand_mesh(-1.0)


# side_sign: +1.0 for left elbow (forearm center at +0.012 X, palm faces -X),
#            -1.0 for right elbow (forearm center at -0.012 X, palm faces +X).
# Returns {"cuff": ArrayMesh (fixed on forearm), "palm": ArrayMesh (pivoted at wrist z=-0.275)}.
static func _build_glove_parts(side_sign: float) -> Dictionary:
	var cuff_mesh := ArrayMesh.new()
	var palm_mesh := ArrayMesh.new()
	var cx := 0.012 * side_sign
	var cy := -0.002
	var wz := -0.275
	var palm_dir := -side_sign # inward normal toward palm

	# --- FIXED CUFF MESH (in elbow space) ---
	# Surface 0: Dark neoprene inner glove sleeve & cuff (-0.215 .. -0.334) + wrist joint ball.
	var st_cuff := SurfaceTool.new()
	st_cuff.begin(Mesh.PRIMITIVE_TRIANGLES)
	_add_tapered_tube(st_cuff, Vector3(cx, cy, -0.215), Vector3(cx, cy, -0.285),
		Vector2(0.042, 0.046), Vector2(0.045, 0.052), 16, true, false)
	_add_tapered_tube(st_cuff, Vector3(cx, cy, -0.285), Vector3(cx, cy, -0.334),
		Vector2(0.045, 0.052), Vector2(0.026, 0.040), 16, false, true)
	# Rounded neoprene wrist-joint sphere so bending the glove never exposes a gap.
	_add_ellipsoid(st_cuff, Vector3(cx, cy, wz), Vector3(0.036, 0.048, 0.034), 12, 8)
	st_cuff.generate_normals()
	st_cuff.commit(cuff_mesh)

	# Surface 1: White velcro wrist strap band snugly wrapping the cuff.
	var st_strap := SurfaceTool.new()
	st_strap.begin(Mesh.PRIMITIVE_TRIANGLES)
	_add_tapered_tube(st_strap, Vector3(cx, cy, -0.238), Vector3(cx, cy, -0.270),
		Vector2(0.048, 0.053), Vector2(0.049, 0.055), 16, true, true)
	st_strap.generate_normals()
	st_strap.commit(cuff_mesh)

	# --- ARTICULATED PALM/HAND MESH (in WristPivot local space, origin at (cx, cy, wz)) ---
	# Surface 0: Colored padded backhand shell + 4 fingers + thumb.
	var st_back := SurfaceTool.new()
	st_back.begin(Mesh.PRIMITIVE_TRIANGLES)
	_add_tapered_tube(st_back,
		Vector3(-palm_dir * 0.012, 0.0, -0.268 - wz),
		Vector3(-palm_dir * 0.012, 0.0, -0.360 - wz),
		Vector2(0.036, 0.052), Vector2(0.026, 0.054), 14, true, true)
	_add_ellipsoid(st_back, Vector3(-palm_dir * 0.012, 0.0, -0.332 - wz),
		Vector3(0.028, 0.055, 0.052), 12, 8)
	var finger_specs := [
		# [y_off, length, radius]
		[-0.035, 0.068, 0.0140], # index
		[-0.011, 0.076, 0.0145], # middle
		[ 0.013, 0.071, 0.0140], # ring
		[ 0.035, 0.056, 0.0125], # pinky
	]
	for spec in finger_specs:
		var fy: float = float(spec[0])
		var flen: float = float(spec[1])
		var frad: float = float(spec[2])
		var base := Vector3(-palm_dir * 0.004, fy, -0.358 - wz)
		var tip := base + Vector3(palm_dir * 0.016, 0.0, -flen)
		_add_capsule(st_back, base, tip, frad, frad * 0.85, 10)
	var th_base := Vector3(palm_dir * 0.006, -0.042, -0.296 - wz)
	var th_tip := th_base + Vector3(palm_dir * 0.024, -0.038, -0.058)
	_add_capsule(st_back, th_base, th_tip, 0.017, 0.014, 10)
	st_back.generate_normals()
	st_back.commit(palm_mesh)

	# Surface 1: White grippy latex palm + continuous wrist overlap + inner finger pads.
	var st_palm := SurfaceTool.new()
	st_palm.begin(Mesh.PRIMITIVE_TRIANGLES)
	_add_tapered_tube(st_palm,
		Vector3(palm_dir * 0.013, 0.0, -0.270 - wz),
		Vector3(palm_dir * 0.013, 0.0, -0.360 - wz),
		Vector2(0.034, 0.050), Vector2(0.024, 0.052), 14, true, true)
	_add_ellipsoid(st_palm, Vector3(palm_dir * 0.013, 0.0, -0.334 - wz),
		Vector3(0.025, 0.053, 0.050), 12, 8)
	for spec in finger_specs:
		var fy: float = float(spec[0])
		var flen: float = float(spec[1])
		var frad: float = float(spec[2]) * 0.90
		var base := Vector3(palm_dir * 0.006, fy, -0.360 - wz)
		var tip := base + Vector3(palm_dir * 0.016, 0.0, -flen * 0.96)
		_add_capsule(st_palm, base, tip, frad, frad * 0.82, 8)
	var th_p_base := Vector3(palm_dir * 0.014, -0.042, -0.300 - wz)
	var th_p_tip := th_p_base + Vector3(palm_dir * 0.024, -0.036, -0.054)
	_add_capsule(st_palm, th_p_base, th_p_tip, 0.0145, 0.012, 8)
	st_palm.generate_normals()
	st_palm.commit(palm_mesh)

	return {"cuff": cuff_mesh, "palm": palm_mesh}


static func _build_hand_mesh(side_sign: float) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	var cx := 0.012 * side_sign
	var cy := -0.002
	var palm_dir := -side_sign

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	# Continuous wrist-to-palm bridge covering the entire forearm stump (-0.245 .. -0.345).
	_add_tapered_tube(st, Vector3(cx, cy, -0.248), Vector3(cx, cy, -0.295),
		Vector2(0.032, 0.036), Vector2(0.038, 0.044), 12, true, false)
	_add_tapered_tube(st, Vector3(cx, cy, -0.295), Vector3(cx + palm_dir * 0.002, cy, -0.356),
		Vector2(0.038, 0.044), Vector2(0.020, 0.042), 12, false, true)

	# Slim natural palm pad.
	_add_ellipsoid(st, Vector3(cx + palm_dir * 0.002, cy, -0.332),
		Vector3(0.022, 0.043, 0.042), 10, 7)

	# 4 natural relaxed fingers (slightly cupped inward).
	var finger_specs := [
		[-0.028, 0.056, 0.0085], # index
		[-0.009, 0.064, 0.0090], # middle
		[ 0.010, 0.059, 0.0085], # ring
		[ 0.027, 0.046, 0.0075], # pinky
	]
	for spec in finger_specs:
		var fy: float = cy + float(spec[0])
		var flen: float = float(spec[1])
		var frad: float = float(spec[2])
		var base := Vector3(cx + palm_dir * 0.002, fy, -0.354)
		var tip := base + Vector3(palm_dir * 0.018, 0.0, -flen)
		_add_capsule(st, base, tip, frad, frad * 0.72, 8)

	# Natural thumb pointing forward (-Y) and slightly inward.
	var th_base := Vector3(cx + palm_dir * 0.006, cy - 0.034, -0.302)
	var th_tip := th_base + Vector3(palm_dir * 0.020, -0.030, -0.046)
	_add_capsule(st, th_base, th_tip, 0.011, 0.0085, 8)

	st.generate_normals()
	st.commit(mesh)
	return mesh


# ---------------------------------------------------------------------------
# Lightweight procedural geometry primitives
# ---------------------------------------------------------------------------

static func _add_tapered_tube(
	st: SurfaceTool,
	p0: Vector3,
	p1: Vector3,
	r0: Vector2,
	r1: Vector2,
	segs: int,
	cap0: bool,
	cap1: bool
) -> void:
	var axis := (p1 - p0)
	if axis.length_squared() < 1e-8:
		return
	var z_dir := axis.normalized()
	var x_dir := Vector3(1.0, 0.0, 0.0)
	if absf(z_dir.dot(x_dir)) > 0.95:
		x_dir = Vector3(0.0, 1.0, 0.0)
	var y_dir := z_dir.cross(x_dir).normalized()
	x_dir = y_dir.cross(z_dir).normalized()

	for i in range(segs):
		var a0 := TAU * float(i) / float(segs)
		var a1 := TAU * float(i + 1) / float(segs)
		var c0 := cos(a0); var s0 := sin(a0)
		var c1 := cos(a1); var s1 := sin(a1)

		var v00 := p0 + x_dir * (c0 * r0.x) + y_dir * (s0 * r0.y)
		var v01 := p0 + x_dir * (c1 * r0.x) + y_dir * (s1 * r0.y)
		var v10 := p1 + x_dir * (c0 * r1.x) + y_dir * (s0 * r1.y)
		var v11 := p1 + x_dir * (c1 * r1.x) + y_dir * (s1 * r1.y)

		_add_tri(st, v00, v11, v10)
		_add_tri(st, v00, v01, v11)

		if cap0:
			_add_tri(st, p0, v01, v00)
		if cap1:
			_add_tri(st, p1, v10, v11)


static func _add_ellipsoid(st: SurfaceTool, center: Vector3, radii: Vector3, u_segs: int, v_segs: int) -> void:
	for iv in range(v_segs):
		var phi0 := PI * float(iv) / float(v_segs)
		var phi1 := PI * float(iv + 1) / float(v_segs)
		for iu in range(u_segs):
			var th0 := TAU * float(iu) / float(u_segs)
			var th1 := TAU * float(iu + 1) / float(u_segs)

			var p00 := _ellipsoid_pt(center, radii, phi0, th0)
			var p01 := _ellipsoid_pt(center, radii, phi0, th1)
			var p10 := _ellipsoid_pt(center, radii, phi1, th0)
			var p11 := _ellipsoid_pt(center, radii, phi1, th1)

			if iv > 0:
				_add_tri(st, p00, p10, p01)
			if iv < v_segs - 1:
				_add_tri(st, p01, p10, p11)


static func _ellipsoid_pt(center: Vector3, radii: Vector3, phi: float, theta: float) -> Vector3:
	var sp := sin(phi)
	return center + Vector3(
		radii.x * sp * cos(theta),
		radii.y * sp * sin(theta),
		radii.z * cos(phi)
	)


static func _add_capsule(st: SurfaceTool, p0: Vector3, p1: Vector3, r0: float, r1: float, segs: int) -> void:
	_add_tapered_tube(st, p0, p1, Vector2(r0, r0), Vector2(r1, r1), segs, false, false)
	_add_ellipsoid(st, p0, Vector3(r0, r0, r0), segs, 5)
	_add_ellipsoid(st, p1, Vector3(r1, r1, r1), segs, 5)


static func _add_tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	# Outward winding (Godot front-face is CW when looking at front).
	st.set_uv(Vector2(0.5, 0.5))
	st.add_vertex(a)
	st.set_uv(Vector2(0.5, 0.5))
	st.add_vertex(c)
	st.set_uv(Vector2(0.5, 0.5))
	st.add_vertex(b)
