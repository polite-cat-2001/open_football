class_name GpfActors
extends Node3D
# Presentation of the match actors: one skinned body per C++ actor, the ball and the
# nameplates. Owns the raw-C++ -> world basis (the node transform in gpf_slice.tscn).
# Nothing here reads game state on its own: the orchestrator feeds snapshots/poses in.

const _Hands := preload("res://scripts/match/gpf_hands.gd")
const _KeeperIk := preload("res://scripts/match/gpf_keeper_ik.gd")
const BODY_SCENE := "res://assets/models/gpf_fullbody.glb"
const BALL_SCENE := "res://assets/models/gpf_ball.glb"
const BALL_TEXTURE := "res://assets/gpf/media/objects/balls/ball.jpg"

const TEAM_COLORS := {
	0: Color(0.12, 0.28, 0.95),
	1: Color(0.95, 0.15, 0.12),
	-1: Color(0.95, 0.8, 0.15),
}
const NAMEPLATE_NORMAL_COLOR := Color(0.90, 0.94, 1.0)
const NAMEPLATE_CONTROLLED_COLOR := Color(1.0, 0.84, 0.18)
const NAMEPLATE_HEIGHT := 2.25
const NAMEPLATE_FONT_SIZE := 15
const NAMEPLATE_FONT_SIZE_SET_PIECE := 18
const NAMEPLATE_OUTLINE_SIZE := 3
const NAMEPLATE_OUTLINE_SIZE_SET_PIECE := 4
const NAMEPLATE_OUTLINE_COLOR := Color(0.0, 0.0, 0.0, 0.88)
const NAMEPLATE_SHADOW_COLOR := Color(0.0, 0.0, 0.0, 0.45)

# Player look. The snapshot only has team + last name, so skin/hair/height are
# looked up in the package's squad rows under that key.
const SKIN_PATH := "res://assets/models/players/skin%02d.png"
const HAIR_PATH := "res://assets/models/players/hair/%s.png"
# Keepers and officials wear their own fullbody textures, authored for the same
# UV layout as the kit atlas (humanoidbase.cpp:109-133).
const ROLE_KIT_PATHS := {
	"goalkeeper": "res://assets/models/players/goalie_kit.png",
	"official": "res://assets/models/players/referee_kit.png",
}
const HAIR_STYLES := ["bald", "short01", "short02", "medium01", "medium02", "long01"]
const HAIR_COLORS := ["black", "blonde", "brown", "darkblonde", "red"]
# The original's base model is 1.92 m and it scales it by height / 1.92
# (humanoidbase.cpp:102,312-314).
const DEFAULT_HEIGHT := 1.92
const DEFAULT_APPEARANCE := {
	"skin_color": 1,
	"hair_style": "short01",
	"hair_color": "darkblonde",
	"height": 1.8,
}

# Referee card prop. The original draws media/objects/officials/{yellow,red}card.ase
# (a 0.1104 x 0.02 x 0.1539 m box, plain-coloured textures) at the elbow bone.
# The bridge relays that geometry's exact transform, so this is the same prop.
const REFEREE_CARD_SIZE := Vector3(0.1104, 0.02, 0.1539)
# Officials::Put() puts the card *centre* 0.25 m down the forearm; the hand
# then grips it near the middle and the card hangs at the wrist. Shift the prop
# one card length further along that axis so the hand holds its lower edge and
# the card is shown above the hand, as in the original broadcast view.
const REFEREE_CARD_GRIP := REFEREE_CARD_SIZE.z
const YELLOW_CARD_COLOR := Color(0.929, 0.929, 0.0)
const RED_CARD_COLOR := Color(0.753, 0.0, 0.0)

var body_scene: PackedScene
var ball_root: Node3D
var referee_card_root: Node3D
var yellow_card: MeshInstance3D
var red_card: MeshInstance3D
var skeletons: Dictionary = {}
var bone_indices: Dictionary = {}
var actors: Array = []
var actor_bodies: Dictionary = {}
var player_labels: Dictionary = {}

var controlled_id := -1
var controlled_ids: Dictionary = {}
var labels_visible := true
var fix_root_z_scale := true
var team_kits: Dictionary = {}

var _appearance: Dictionary = {}
var _skin_materials: Dictionary = {}
var _hair_materials: Dictionary = {}
var _role_kits: Dictionary = {}
var _runtime: Node
var _reticle: MeshInstance3D
var _nameplates_layer: CanvasLayer
var _label_anchors: Dictionary = {}
var _camera: Camera3D
var _labels_close := false
var _keeper_ik: _KeeperIk = _KeeperIk.new()
var _was_holding_ball: bool = false
var _last_held_ball_pos: Vector3 = Vector3.ZERO
var _ball_release_offset: Vector3 = Vector3.ZERO
var _ball_release_frames: int = 0

# Immutable presentation resources: the shipped glbs, the ball material and the
# card prop never change between matches, so the process loads them once (a
# second match used to spend ~78 ms re-loading them). Bodies, kits, skin and hair
# stay per instance below.
static var _body_source: PackedScene = null
static var _ball_source: PackedScene = null
static var _ball_material: StandardMaterial3D = null
static var _card_mesh: BoxMesh = null
static var _card_materials := {}
static var _reticle_mesh: TorusMesh = null
static var _reticle_material: StandardMaterial3D = null
static var _nameplate_font_cache: Font = null


func setup(runtime: Node) -> void:
	setup_runtime(runtime)
	build_ball()
	build_props()


# Staged form for gpf_slice: the ball instancing and the prop meshes are cheap
# but not free on the first match, so each gets its own drawn frame.
func setup_runtime(runtime: Node) -> void:
	_runtime = runtime
	warm()
	body_scene = _body_source


func build_ball() -> void:
	_build_ball()


func build_props() -> void:
	build_reticle()
	build_cards()


func build_reticle() -> void:
	_build_reticle()


func build_cards() -> void:
	_build_referee_cards()


# Loads the shipped scenes and the ball texture into the process caches without
# building anything. gpf_slice calls it on its own frame: the first match's body
# + ball decode is ~50 ms, too much to share a stage with the instances.
static func warm() -> void:
	if _body_source == null:
		_body_source = load(BODY_SCENE) as PackedScene
	if _ball_source == null:
		_ball_source = load(BALL_SCENE) as PackedScene
	_ball_override_material()


func set_match_kits(package: Dictionary) -> void:
	team_kits.clear()
	_appearance.clear()
	for side in 2:
		var team: Dictionary = package.get("home" if side == 0 else "away", {})
		var kit = team.get("kit", {})
		if kit is Dictionary and not (kit as Dictionary).is_empty():
			team_kits[side] = (kit as Dictionary).duplicate(true)
		for player in team.get("players", []):
			var style := String(player.get("hair_style", "short01"))
			# Same rule as the C++ package loader (gpf_runtime_node.cpp:138-141):
			# a height outside 1.4..2.3 m falls back to 1.8.
			var height := float(player.get("height", 1.8))
			if height < 1.4 or height > 2.3:
				height = 1.8
			# shortcut: two players with the same surname in one squad collide;
			# team + last name is enough today.
			_appearance["%d|%s" % [side, String(player.get("last_name", ""))]] = {
				"skin_color": int(player.get("skin_color", 1)),
				"hair_style": style if HAIR_STYLES.has(style) else "short01",
				"hair_color": String(player.get("hair_color", "darkblonde")),
				"height": height,
			}
	for entry in actors:
		var body: Node3D = actor_bodies.get(int(entry.get("id", -1)))
		if body != null and is_instance_valid(body):
			_apply_kit(body, entry)
			_apply_appearance(body, entry)


# Officials carry neither team nor a name and the snapshot has no appearance
# fields, so they fall back to DEFAULT_APPEARANCE.
func appearance_for(entry: Dictionary) -> Dictionary:
	var key := "%d|%s" % [int(entry.get("team", -1)), String(entry.get("name", ""))]
	return _appearance.get(key, DEFAULT_APPEARANCE)


func count() -> int:
	return actors.size()


func reset() -> void:
	for body in actor_bodies.values():
		if body != null and is_instance_valid(body):
			body.queue_free()
	for label in player_labels.values():
		if label != null and is_instance_valid(label):
			label.queue_free()
	skeletons.clear()
	bone_indices.clear()
	actors.clear()
	actor_bodies.clear()
	player_labels.clear()
	_label_anchors.clear()
	controlled_id = -1
	controlled_ids.clear()
	labels_visible = true
	_labels_close = false
	if _nameplates_layer != null and is_instance_valid(_nameplates_layer):
		_nameplates_layer.visible = true
	_keeper_ik.reset()
	_was_holding_ball = false
	_last_held_ball_pos = Vector3.ZERO
	_ball_release_offset = Vector3.ZERO
	_ball_release_frames = 0
	if ball_root != null:
		ball_root.transform = Transform3D.IDENTITY
	update_referee_card({})


func get_controlled() -> int:
	return controlled_id


func set_controlled(id: int) -> void:
	set_controlled_ids([id] if id >= 0 else [])


func set_controlled_ids(ids: Array) -> void:
	controlled_ids.clear()
	for raw_id in ids:
		var id := int(raw_id)
		if id >= 0:
			controlled_ids[id] = true
	controlled_id = int(ids[0]) if not ids.is_empty() else -1


func spawn(ids: Array) -> void:
	for entry in ids:
		_spawn_entry(entry)


# Reconcile the presentation with the runtime's active player list. Used after a
# substitution: the player who left the pitch loses his body, the substitute
# gets a fresh one with his own nameplate and kit colour.
func sync_roster(ids: Array) -> void:
	var wanted: Dictionary = {}
	for entry in ids:
		wanted[int(entry.get("id", -1))] = entry

	for id in actor_bodies.keys():
		if wanted.has(int(id)):
			continue
		var body: Node3D = actor_bodies[int(id)]
		if body != null and is_instance_valid(body):
			body.queue_free()
		var old_label: Label = player_labels.get(int(id))
		if old_label != null and is_instance_valid(old_label):
			old_label.queue_free()
		skeletons.erase(id)
		actor_bodies.erase(id)
		player_labels.erase(id)
		_label_anchors.erase(id)
		for index in range(actors.size() - 1, -1, -1):
			if int((actors[index] as Dictionary).get("id", -2)) == int(id):
				actors.remove_at(index)

	for entry in ids:
		var id := int(entry.get("id", -1))
		if id < 0 or actor_bodies.has(id):
			continue
		_spawn_entry(entry)
	refresh_labels()


func _spawn_entry(entry: Dictionary) -> void:
	var id := int(entry.get("id", -1))
	if id < 0:
		return
	var body: Node3D = body_scene.instantiate()
	add_child(body)
	var found := body.find_children("*", "Skeleton3D", true, false)
	if found.is_empty():
		body.queue_free()
		return
	var skeleton := found[0] as Skeleton3D
	if bone_indices.is_empty():
		for i in skeleton.get_bone_count():
			bone_indices[skeleton.get_bone_name(i)] = i
	_Hands.attach_to_skeleton(skeleton, String(entry.get("role", "")) == "goalkeeper")
	_apply_kit(body, entry)
	_apply_appearance(body, entry)
	skeletons[id] = skeleton
	actor_bodies[id] = body
	_build_nameplate(body, id, entry)
	actors.append(entry)


func reset_keeper_ik() -> void:
	_keeper_ik.reset()
	_was_holding_ball = false
	_last_held_ball_pos = Vector3.ZERO
	_ball_release_offset = Vector3.ZERO
	_ball_release_frames = 0


func apply_runtime() -> Dictionary:
	_keeper_ik.begin_frame()
	var poses := {}
	for entry in actors:
		var id := int(entry.get("id", -1))
		var pose: Dictionary = _runtime.get_player_pose(id)
		if pose.is_empty():
			continue
		apply_pose(id, pose)
		poses[id] = pose
	return poses


func apply_poses(poses: Dictionary, ball_pos_override: Variant = null) -> void:
	_keeper_ik.begin_frame()
	for id in poses:
		apply_pose(int(id), poses[id], ball_pos_override)


func apply_pose(id: int, player: Dictionary, ball_pos_override: Variant = null) -> void:
	var skeleton: Skeleton3D = skeletons.get(id)
	if skeleton == null:
		return
	var body: Node3D = actor_bodies.get(id)
	var model_scale: float = body.scale.x if body != null else 1.0
	var bones: Array = player.get("bones", [])
	for bone in bones:
		var name: String = bone.get("name", "")
		var idx: int = bone_indices.get(name, -1)
		if idx < 0:
			continue
		var position: Vector3 = bone.get("pos", Vector3.ZERO)
		# The root bone carries the world position; the body scale shrinks the
		# model only, exactly like the original scales vertices, not the actor
		# (humanoidbase.cpp:312-314,426).
		if name == "player" and not is_equal_approx(model_scale, 1.0):
			if fix_root_z_scale:
				position.x /= model_scale
				position.y /= model_scale
			else:
				position /= model_scale
		skeleton.set_bone_pose_position(idx, position)
		skeleton.set_bone_pose_rotation(idx, bone.get("rot", Quaternion.IDENTITY))
	if String(player.get("role", "")) == "goalkeeper":
		_keeper_ik.apply(id, player, skeleton, bone_indices, model_scale, ball_pos_override)
	if player_labels.has(id):
		var pos: Vector3 = player.get("pos", Vector3.ZERO)
		_label_anchors[id] = Vector3(pos.x, pos.y, NAMEPLATE_HEIGHT * model_scale)


func sync_ball(snap: Dictionary) -> void:
	if ball_root == null:
		return
	var ball_rot: Quaternion = snap.get("ball_rot", Quaternion.IDENTITY)
	var raw_pos: Vector3 = snap.get("ball_pos", Vector3.ZERO)
	if _keeper_ik.has_held_ball():
		var held_pos := _keeper_ik.get_held_ball_pos()
		_last_held_ball_pos = held_pos
		_was_holding_ball = true
		_ball_release_frames = 0
		_ball_release_offset = Vector3.ZERO
		ball_root.transform = Transform3D(Basis(ball_rot), held_pos)
		return
	if _was_holding_ball:
		_was_holding_ball = false
		var delta := _last_held_ball_pos - raw_pos
		if delta.length() <= 0.45:
			_ball_release_offset = delta
			_ball_release_frames = 6
		else:
			_ball_release_offset = Vector3.ZERO
			_ball_release_frames = 0
	var final_pos := raw_pos
	if _ball_release_frames > 0:
		var t := float(_ball_release_frames) / 6.0
		final_pos += _ball_release_offset * (t * t)
		_ball_release_frames -= 1
	ball_root.transform = Transform3D(Basis(ball_rot), final_pos)


# The bridge relays the two card props the original Officials::Put() positions
# (host: GetCurrentCardState; thin client: relayed SetRemoteCardState). This is
# a pure renderer of those transforms: no text parsing, no host-only state.
func update_referee_card(snap: Dictionary) -> void:
	if yellow_card == null or red_card == null:
		return
	var cards: Dictionary = snap.get("referee_cards", {})
	_apply_referee_card(yellow_card, cards.get("yellow", {}))
	_apply_referee_card(red_card, cards.get("red", {}))


func _apply_referee_card(card: MeshInstance3D, state: Dictionary) -> void:
	# `raised` is the bridge's presentation hint: the original card is also
	# placed during the showcard clip's down frames; hide those so the card is
	# only seen in the raised-hand part of the animation.
	card.visible = bool(state.get("visible", false)) and bool(state.get("raised", true))
	if not card.visible:
		return
	var basis := Basis(state.get("rot", Quaternion.IDENTITY))
	var pos: Vector3 = state.get("pos", Vector3.ZERO)
	card.transform = Transform3D(
		basis,
		pos + basis * Vector3(0.0, 0.0, -REFEREE_CARD_GRIP)
	)


func capture_ball_transform() -> Transform3D:
	if ball_root == null:
		return Transform3D.IDENTITY
	return ball_root.transform


func apply_ball_transform(transform: Transform3D) -> void:
	if ball_root != null:
		ball_root.transform = transform


func set_labels_visible(value: bool) -> void:
	var changed := labels_visible != value
	labels_visible = value
	if _nameplates_layer != null and is_instance_valid(_nameplates_layer):
		_nameplates_layer.visible = labels_visible
	if changed:
		refresh_labels()


func update_labels(camera: Camera3D = null, close_view: bool = false) -> void:
	if camera != null:
		_camera = camera
	if _labels_close != close_view:
		_labels_close = close_view
		_apply_label_sizing()
	refresh_labels()


func set_reticle_visible(value: bool) -> void:
	if _reticle != null:
		_reticle.visible = value


func update_reticle(snap: Dictionary) -> void:
	if _reticle == null:
		return
	var role := int(snap.get("set_piece_role", 0))
	var type := int(snap.get("presentation_type", 0))
	var aim: Vector3 = snap.get("set_piece_aim_point", Vector3.ZERO)
	var show := role == 1 and type == 6 and aim.length() > 0.01
	_reticle.visible = show
	if show:
		_reticle.position = aim


func apply_park_visibility(snap: Dictionary) -> void:
	var parked := bool(snap.get("debug_park_opponents", false))
	var human_team: int = _runtime.get_human_team_id()
	for entry in actors:
		var id := int(entry.get("id", -1))
		var body: Node3D = actor_bodies.get(id)
		if body == null:
			continue
		var hide: bool = parked and String(entry.get("role", "")) == "player" \
			and (human_team < 0 or int(entry.get("team", -1)) != human_team)
		body.visible = not hide


func refresh_labels() -> void:
	if _nameplates_layer != null and is_instance_valid(_nameplates_layer):
		_nameplates_layer.visible = labels_visible
	var cam := _resolve_camera()
	var viewport := get_viewport() if is_inside_tree() else null
	var view_size := viewport.get_visible_rect().size if viewport != null else Vector2.ZERO
	for id in player_labels:
		var label: Label = player_labels[id]
		if label == null or not is_instance_valid(label):
			continue
		var controlled := controlled_ids.has(id)
		label.modulate = NAMEPLATE_CONTROLLED_COLOR if controlled \
			else NAMEPLATE_NORMAL_COLOR
		label.z_index = 1 if controlled else 0
		var body: Node3D = actor_bodies.get(id)
		if not labels_visible or body == null or not body.visible \
				or cam == null or not _label_anchors.has(id):
			label.visible = false
			continue
		var world_pos: Vector3 = global_transform * (_label_anchors[id] as Vector3)
		if cam.is_position_behind(world_pos):
			label.visible = false
			continue
		var screen_pos: Vector2 = cam.unproject_position(world_pos)
		if not screen_pos.is_finite():
			label.visible = false
			continue
		var label_size := label.size
		if label_size.x <= 0.0 or label_size.y <= 0.0:
			label_size = label.get_combined_minimum_size()
			label.size = label_size
		var pos := Vector2(
			roundf(screen_pos.x - label_size.x * 0.5),
			roundf(screen_pos.y - label_size.y)
		)
		if view_size.x > 0.0 and view_size.y > 0.0 and (
			pos.x + label_size.x < 0.0 or pos.x > view_size.x
			or pos.y + label_size.y < 0.0 or pos.y > view_size.y
		):
			label.visible = false
			continue
		label.position = pos
		label.visible = true


func _resolve_camera() -> Camera3D:
	if _camera != null and is_instance_valid(_camera):
		return _camera
	if is_inside_tree():
		var viewport := get_viewport()
		if viewport != null:
			return viewport.get_camera_3d()
	return null


func _build_ball() -> void:
	if _ball_source == null:
		_ball_source = load(BALL_SCENE) as PackedScene
	if _ball_source == null:
		push_warning("Could not load " + BALL_SCENE)
		return
	ball_root = _ball_source.instantiate()
	if ball_root is GeometryInstance3D:
		ball_root.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	var material := _ball_override_material()
	for mesh in ball_root.find_children("*", "MeshInstance3D", true, false):
		mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		if material != null:
			mesh.material_override = material
	add_child(ball_root)


static func _ball_override_material() -> StandardMaterial3D:
	if _ball_material == null:
		var texture := load(BALL_TEXTURE) as Texture2D
		if texture == null:
			return null
		_ball_material = StandardMaterial3D.new()
		_ball_material.albedo_texture = texture
		_ball_material.roughness = 0.35
		_ball_material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	return _ball_material


func _build_referee_cards() -> void:
	referee_card_root = Node3D.new()
	referee_card_root.name = "RefereeCards"
	add_child(referee_card_root)
	yellow_card = _build_referee_card("YellowCard", YELLOW_CARD_COLOR)
	red_card = _build_referee_card("RedCard", RED_CARD_COLOR)


func _build_referee_card(card_name: String, color: Color) -> MeshInstance3D:
	if _card_mesh == null:
		_card_mesh = BoxMesh.new()
		_card_mesh.size = REFEREE_CARD_SIZE
	if not _card_materials.has(color):
		var material := StandardMaterial3D.new()
		material.albedo_color = color
		material.roughness = 0.75
		_card_materials[color] = material
	var card := MeshInstance3D.new()
	card.name = card_name
	card.mesh = _card_mesh
	card.material_override = _card_materials[color]
	card.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	card.visible = false
	referee_card_root.add_child(card)
	return card


func _build_reticle() -> void:
	_reticle = MeshInstance3D.new()
	_reticle.name = "PenaltyReticle"
	if _reticle_mesh == null:
		_reticle_mesh = TorusMesh.new()
		_reticle_mesh.inner_radius = 0.22
		_reticle_mesh.outer_radius = 0.32
		_reticle_mesh.rings = 24
		_reticle_mesh.ring_segments = 8
	_reticle.mesh = _reticle_mesh
	if _reticle_material == null:
		_reticle_material = StandardMaterial3D.new()
		_reticle_material.albedo_color = Color(1.0, 0.85, 0.15)
		_reticle_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_reticle_material.no_depth_test = true
	_reticle.material_override = _reticle_material
	_reticle.rotation = Vector3(0, 0, PI / 2.0)
	_reticle.visible = false
	add_child(_reticle)


func _ensure_nameplates_layer() -> CanvasLayer:
	if _nameplates_layer == null or not is_instance_valid(_nameplates_layer):
		_nameplates_layer = CanvasLayer.new()
		_nameplates_layer.name = "NameplatesLayer"
		# Layer 0 renders natively in 2D above the 3D scene (bypassing FXAA and
		# ACES tonemapping) while staying beneath HudOverlay (1) and every menu.
		_nameplates_layer.layer = 0
		_nameplates_layer.visible = labels_visible
		add_child(_nameplates_layer)
	return _nameplates_layer


static func _nameplate_font() -> Font:
	if _nameplate_font_cache == null:
		_nameplate_font_cache = UiTheme.barlow(700)
	return _nameplate_font_cache


func _label_font_size() -> int:
	return NAMEPLATE_FONT_SIZE_SET_PIECE if _labels_close else NAMEPLATE_FONT_SIZE


func _label_outline_size() -> int:
	return NAMEPLATE_OUTLINE_SIZE_SET_PIECE if _labels_close else NAMEPLATE_OUTLINE_SIZE


func _apply_label_sizing() -> void:
	var font_size := _label_font_size()
	var outline_size := _label_outline_size()
	for label in player_labels.values():
		var item := label as Label
		if item == null or not is_instance_valid(item):
			continue
		item.add_theme_font_size_override("font_size", font_size)
		item.add_theme_constant_override("outline_size", outline_size)
		item.size = item.get_combined_minimum_size()


func _build_nameplate(body: Node3D, id: int, entry: Dictionary) -> void:
	if String(entry.get("role", "")) == "official":
		return
	var layer := _ensure_nameplates_layer()
	var label := Label.new()
	label.name = "Nameplate%d" % id
	label.text = String(entry.get("name", ""))
	if label.text.is_empty():
		label.text = "#%d" % id
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var font := _nameplate_font()
	if font != null:
		label.add_theme_font_override("font", font)
	label.add_theme_font_size_override("font_size", _label_font_size())
	label.add_theme_color_override("font_color", Color.WHITE)
	label.add_theme_color_override("font_outline_color", NAMEPLATE_OUTLINE_COLOR)
	label.add_theme_constant_override("outline_size", _label_outline_size())
	label.add_theme_color_override("font_shadow_color", NAMEPLATE_SHADOW_COLOR)
	label.add_theme_constant_override("shadow_offset_x", 0)
	label.add_theme_constant_override("shadow_offset_y", 1)
	label.add_theme_constant_override("shadow_outline_size", 2)
	label.modulate = NAMEPLATE_NORMAL_COLOR
	label.visible = false
	layer.add_child(label)
	label.size = label.get_combined_minimum_size()
	player_labels[id] = label
	_label_anchors[id] = Vector3(0.0, 0.0, NAMEPLATE_HEIGHT * body.scale.x)


# The kit is picked by role first: the original gives every keeper and official
# their own fullbody texture, and only field players wear the team kit.
func _apply_kit(body: Node3D, entry: Dictionary) -> void:
	var role := String(entry.get("role", ""))
	if ROLE_KIT_PATHS.has(role):
		_apply_role_kit(body, role)
		return
	var team := int(entry.get("team", -1))
	var kit = team_kits.get(team, {})
	if kit is Dictionary and not (kit as Dictionary).is_empty():
		if KitTexture.apply_to_body(body, kit):
			return
	KitTexture.apply_color_to_body(body, TEAM_COLORS.get(team, Color.WHITE))


func _apply_role_kit(body: Node3D, role: String) -> void:
	for mesh in body.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := mesh as MeshInstance3D
		if mesh_instance == null or mesh_instance.mesh == null:
			continue
		for surface in mesh_instance.mesh.get_surface_count():
			var source: Material = mesh_instance.mesh.surface_get_material(surface)
			if source == null or source.resource_name != "gpf_kit":
				continue
			mesh_instance.set_surface_override_material(surface,
				_role_kit_material(role, source))


# Cache one material per role, like the skin/hair overrides: duplicate the shipped
# gpf_kit material (double-sided, filtering) and swap only the texture.
func _role_kit_material(role: String, source: Material) -> Material:
	if not _role_kits.has(role):
		var material := source.duplicate() as StandardMaterial3D
		if material == null:
			return source
		var texture := load(ROLE_KIT_PATHS[role]) as Texture2D
		if texture != null:
			material.albedo_texture = texture
		_role_kits[role] = material
	return _role_kits[role]


# Skin and hair are recoloured by swapping the glb material's albedo texture, the
# same way the original does it, and all six hairstyles ship in one glb where the
# player wears exactly one.
func _apply_appearance(body: Node3D, entry: Dictionary) -> void:
	var look := appearance_for(entry)
	body.scale = Vector3.ONE * (float(look["height"]) / DEFAULT_HEIGHT)
	var hair_node := "part_hair_" + String(look["hair_style"])
	var skin_override: Material = null
	for mesh in body.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := mesh as MeshInstance3D
		if mesh_instance == null or mesh_instance.mesh == null:
			continue
		var node_name := String(mesh_instance.name)
		if node_name.begins_with("part_hair_"):
			mesh_instance.visible = node_name == hair_node
			if not mesh_instance.visible:
				continue
		for surface in mesh_instance.mesh.get_surface_count():
			var source: Material = mesh_instance.mesh.surface_get_material(surface)
			if source == null:
				continue
			match source.resource_name:
				"gpf_skin", "gpf_arm", "gpf_knee":
					var mat := _skin_material(int(look["skin_color"]), source)
					mesh_instance.set_surface_override_material(surface, mat)
					if source.resource_name == "gpf_skin" or skin_override == null:
						skin_override = mat
				"gpf_hair":
					mesh_instance.set_surface_override_material(surface,
						_hair_material(String(look["hair_color"]), source))
	if skin_override != null:
		var found := body.find_children("*", "Skeleton3D", true, false)
		if not found.is_empty():
			_Hands.update_skin_material(found[0] as Skeleton3D, skin_override)


# The override keeps every property of the shipped glb material (normal map,
# double-sided, filtering, flags) and swaps only the albedo texture, like the
# original swaps the diffuse resource. Keyed by source material name + skin
# index so gpf_arm (arm_normal) and gpf_knee (knee_normal) keep their own
# normal maps separate from gpf_skin.
func _skin_material(index: int, source: Material) -> Material:
	index = clampi(index, 1, 4)
	var key := "%s|%d" % [source.resource_name, index]
	if not _skin_materials.has(key):
		var material := source.duplicate() as StandardMaterial3D
		if material == null:
			return source
		material.albedo_texture = load(SKIN_PATH % index) as Texture2D
		_skin_materials[key] = material
	return _skin_materials[key]


func _hair_material(color_name: String, source: Material) -> Material:
	if not HAIR_COLORS.has(color_name):
		color_name = String(DEFAULT_APPEARANCE["hair_color"])
	if not _hair_materials.has(color_name):
		var material := source.duplicate() as StandardMaterial3D
		if material == null:
			return source
		material.albedo_texture = load(HAIR_PATH % color_name) as Texture2D
		# Hair is a thin open shell: a single-sided source must not hide its
		# inner faces, while an already double-sided source is left as shipped.
		if material.cull_mode == BaseMaterial3D.CULL_BACK:
			material.cull_mode = BaseMaterial3D.CULL_DISABLED
		_hair_materials[color_name] = material
	return _hair_materials[color_name]
