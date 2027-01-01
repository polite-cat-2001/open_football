class_name KitPreview3D
extends Node3D
# Static broadcast-camera diorama for the kit-select middle column. It uses the
# same body model and the same kit atlas as the match, so changing a kit in the
# carousel changes what the players wear here too. The scene is deliberately
# small and static: pitch + 22 bodies + ball, no stadium, no simulation.

const BODY_SCENE := "res://assets/models/gpf_fullbody.glb"
const BALL_SCENE := "res://assets/models/gpf_ball.glb"
const BALL_TEXTURE := "res://assets/gpf/media/objects/balls/ball.jpg"
const GRASS_TEXTURE := "res://assets/gpf/media/textures/pitch/seamlessgrass08.png"
const PITCH_SHADER := "res://shaders/kit_preview_pitch.gdshader"
const SKIN_PATH := "res://assets/models/players/skin%02d.png"
const HAIR_PATH := "res://assets/models/players/hair/%s.png"
# The field plane uses a GPU shader with anisotropic mipmapped grass and
# screen-space anti-aliased lines; the surrounding plane keeps the world edge
# out of frame.
const GROUND_SIZE := 800.0
const PITCH_SIZE := Vector2(68.0, 105.0)
const PLAYER_SCALE := 1.3
const ACTOR_BASIS := Basis(
	Vector3(-1.0, 0.0, 0.0),
	Vector3(0.0, 0.0, 1.0),
	Vector3(0.0, 1.0, 0.0)
)
const BALL_POSITION := Vector3(13.5, -0.45, 0.11)

static var _pitch_material_cache: ShaderMaterial
static var _ground_material_cache: ShaderMaterial
static var _ball_material_cache: StandardMaterial3D
static var _skin_materials := {}
static var _hair_materials := {}
# Keep the glb sources alive for the whole process: letting the last preview drop
# them makes Godot purge the PackedScene, and the next preview reloads it (~78 ms).
static var _body_source: PackedScene
static var _ball_source: PackedScene
# One diorama for the whole process: a root-parked SubViewport + 22 dressed
# bodies. A fresh 320x240 World3D per kit screen cost ~46 ms on every entry.
static var _shared_viewport: SubViewport
static var _shared_preview: KitPreview3D
static var _prewarm_started := false

const PREVIEW_SIZE := Vector2i(320, 240)
const NEUTRAL_KIT := {
	"shirt": "#ffffff", "shorts": "#ffffff", "socks": "#ffffff",
	"pattern": "plain", "pattern_color": "#ffffff",
}


static func set_preloaded_scenes(body: PackedScene, ball: PackedScene) -> void:
	if body != null and _body_source == null:
		_body_source = body
	if ball != null and _ball_source == null:
		_ball_source = ball


# Process-wide one-shot warm-up from the main menu: create the shared diorama,
# build all 22 bodies and draw a couple of frames behind the menu's first draw.
# Headless loads the shared sources but creates no 3D, so tests stay cheap.
static func prewarm(parent: Node) -> bool:
	if _prewarm_started:
		return false
	_prewarm_started = true
	_body_packed()
	_ball_packed()
	KitShirt3D.warm()
	if DisplayServer.get_name() == "headless" or parent == null or parent.get_tree() == null:
		return false
	var viewport := shared_viewport(parent)
	if viewport == null:
		return false
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_freeze_after_frames(viewport)
	return true


# Time-sliced boot warm-up: creates the shared diorama and spawns the 22 bodies
# across frames within `budget_ms` so UiBusy keeps animating at 60+ FPS.
static func prewarm_async(parent: Node, budget_ms := 4.0) -> bool:
	if _prewarm_started:
		return false
	_prewarm_started = true
	_body_packed()
	_ball_packed()
	KitShirt3D.warm()
	if DisplayServer.get_name() == "headless" or parent == null or parent.get_tree() == null:
		return false
	if _shared_viewport != null and is_instance_valid(_shared_viewport):
		return false
	var tree := parent.get_tree()
	var host := Node.new()
	host.name = "KitPreviewHost"
	tree.root.add_child(host)
	if not host.is_inside_tree():
		host.queue_free()
		return false
	var viewport := SubViewport.new()
	viewport.name = "KitPreviewShared"
	viewport.size = PREVIEW_SIZE
	viewport.own_world_3d = true
	viewport.msaa_3d = Viewport.MSAA_4X
	viewport.positional_shadow_atlas_size = 0
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	viewport.disable_3d = false
	host.add_child(viewport)
	var preview := KitPreview3D.new()
	preview.name = "Preview3D"
	viewport.add_child(preview)
	preview.set_kits(NEUTRAL_KIT, NEUTRAL_KIT)
	_shared_viewport = viewport
	_shared_preview = preview
	await preview._build_async(tree, budget_ms)
	if is_instance_valid(viewport):
		viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
		_freeze_after_frames(viewport)
	return true


static func shared_preview(parent: Node) -> KitPreview3D:
	_ensure_shared(parent)
	return _shared_preview


static func shared_viewport(parent: Node) -> SubViewport:
	_ensure_shared(parent)
	return _shared_viewport


# Parked under the tree root: scene changes and freeing a kit screen never destroy
# it, and it is freed only with the tree at exit.
static func _ensure_shared(parent: Node) -> void:
	if _shared_viewport != null and is_instance_valid(_shared_viewport):
		return
	var tree := parent.get_tree() if parent != null else null
	if tree == null:
		return
	var host := Node.new()
	host.name = "KitPreviewHost"
	tree.root.add_child(host)
	if not host.is_inside_tree():
		host.queue_free()
		return
	var viewport := SubViewport.new()
	viewport.name = "KitPreviewShared"
	viewport.size = PREVIEW_SIZE
	viewport.own_world_3d = true
	viewport.msaa_3d = Viewport.MSAA_4X
	viewport.positional_shadow_atlas_size = 0
	viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED
	viewport.disable_3d = false
	host.add_child(viewport)
	var preview := KitPreview3D.new()
	preview.name = "Preview3D"
	viewport.add_child(preview)
	preview.set_kits(NEUTRAL_KIT, NEUTRAL_KIT)
	preview._build()
	_shared_viewport = viewport
	_shared_preview = preview


static func is_prewarmed() -> bool:
	return _prewarm_started


static func _freeze_after_frames(viewport: SubViewport) -> void:
	var tree := viewport.get_tree()
	for _frame in 3:
		await tree.process_frame
	if is_instance_valid(viewport):
		viewport.render_target_update_mode = SubViewport.UPDATE_DISABLED


static func _body_packed() -> PackedScene:
	if _body_source == null:
		_body_source = load(BODY_SCENE) as PackedScene
		if _body_source == null:
			push_warning("KitPreview3D: could not load " + BODY_SCENE)
	return _body_source


static func _ball_packed() -> PackedScene:
	if _ball_source == null:
		_ball_source = load(BALL_SCENE) as PackedScene
	return _ball_source

# Captured mid-match action keyframes from GameplayFootball's .anim clips
# (13 joint rotations + root pelvis Z offset so planted feet stay on the turf).
# Freeze-framing these gives the preview the look of a live match paused mid-play.
const POSES := {
	"sprint_a": {
		"z": -0.05,
		"bones": {
			"body": [0.035, 0.0209, 0.0791, 0.996],
			"middle": [0.0053, -0.023, -0.1408, 0.9898],
			"neck": [0.0157, -0.001, 0.0628, 0.9979],
			"left_shoulder": [0.0283, -0.2852, -0.2096, 0.9349],
			"left_elbow": [-0.8432, 0.0, 0.0, 0.5376],
			"right_shoulder": [0.2992, 0.2653, 0.2004, 0.8944],
			"right_elbow": [-0.7112, 0.0, 0.0, 0.703],
			"left_thigh": [0.1366, -0.0231, -0.0048, 0.9903],
			"left_knee": [0.1709, 0.0, 0.0, 0.9853],
			"left_ankle": [-0.1384, 0.0, 0.0, 0.9904],
			"right_thigh": [-0.4213, -0.0336, -0.0535, 0.9047],
			"right_knee": [0.7664, 0.0, 0.0, 0.6424],
			"right_ankle": [0.0496, 0.0, 0.0, 0.9988],
		},
	},
	"sprint_b": {
		"z": -0.03,
		"bones": {
			"body": [0.0372, 0.0193, 0.0685, 0.9968],
			"middle": [0.0036, -0.0154, -0.1409, 0.9899],
			"neck": [0.0157, -0.001, 0.0628, 0.9979],
			"left_shoulder": [0.1207, -0.2427, -0.1873, 0.9442],
			"left_elbow": [-0.7742, 0.0, 0.0, 0.633],
			"right_shoulder": [0.3277, 0.1916, 0.0863, 0.9211],
			"right_elbow": [-0.7221, 0.0, 0.0, 0.6918],
			"left_thigh": [0.0115, -0.0236, 0.0017, 0.9997],
			"left_knee": [0.678, 0.0, 0.0, 0.735],
			"left_ankle": [0.1511, 0.0, 0.0, 0.9885],
			"right_thigh": [-0.2443, -0.0306, -0.0251, 0.9689],
			"right_knee": [0.2653, 0.0, 0.0, 0.9642],
			"right_ankle": [-0.0994, 0.0, 0.0, 0.995],
		},
	},
	"dribble": {
		"z": -0.04,
		"bones": {
			"body": [0.07, 0.0323, 0.143, 0.9867],
			"middle": [0.071, -0.0207, -0.2731, 0.9591],
			"neck": [0.2012, -0.0254, 0.1227, 0.9715],
			"left_shoulder": [-0.2141, -0.2527, -0.1801, 0.9262],
			"left_elbow": [-0.7221, 0.0, 0.0, 0.6918],
			"right_shoulder": [0.3926, 0.3127, 0.1664, 0.8487],
			"right_elbow": [-0.514, 0.0, 0.0, 0.8578],
			"left_thigh": [0.1291, -0.0697, -0.0295, 0.9887],
			"left_knee": [0.2324, 0.0, 0.0, 0.9726],
			"left_ankle": [0.2473, 0.0, 0.0, 0.9689],
			"right_thigh": [-0.5425, 0.002, -0.0956, 0.8346],
			"right_knee": [0.5147, 0.0, 0.0, 0.8574],
			"right_ankle": [0.4527, 0.0, 0.0, 0.8917],
		},
	},
	"shot_strike": {
		"z": -0.0404,
		"bones": {
			"body": [-0.1, -0.095, 0.0137, 0.9903],
			"middle": [0.1612, 0.0356, 0.3057, 0.9377],
			"neck": [0.1472, -0.0757, -0.1038, 0.9807],
			"left_shoulder": [0.2849, -0.3104, -0.2079, 0.8828],
			"left_elbow": [-0.0496, 0.0, 0.0, 0.9988],
			"right_shoulder": [-0.1874, 0.3492, 0.1971, 0.8967],
			"right_elbow": [-0.4646, 0.0, 0.0, 0.8855],
			"left_thigh": [-0.5853, 0.1313, 0.0717, 0.7969],
			"left_knee": [0.2417, 0.001, -0.0083, 0.9703],
			"left_ankle": [0.0025, -0.0259, 0.1221, 0.9922],
			"right_thigh": [0.076, 0.0542, -0.0768, 0.9927],
			"right_knee": [0.4561, 0.0, 0.0, 0.8899],
			"right_ankle": [-0.0592, 0.0, 0.0, 0.9982],
		},
	},
	"pass_run": {
		"z": -0.0704,
		"bones": {
			"body": [-0.1069, 0.0, 0.1286, 0.9859],
			"middle": [0.1639, -0.0575, -0.1392, 0.9749],
			"neck": [0.2281, 0.0529, -0.0444, 0.9712],
			"left_shoulder": [0.0815, -0.3184, -0.0778, 0.9412],
			"left_elbow": [-0.1497, 0.0, 0.0, 0.9887],
			"right_shoulder": [-0.0778, 0.2454, 0.1992, 0.9455],
			"right_elbow": [-0.3332, -0.0031, 0.0013, 0.9428],
			"left_thigh": [-0.2549, -0.1168, 0.1939, 0.9401],
			"left_knee": [0.4956, 0.0, 0.0, 0.8685],
			"left_ankle": [-0.1032, 0.0288, 0.2324, 0.9667],
			"right_thigh": [-0.1314, 0.0531, -0.1256, 0.9819],
			"right_knee": [0.4518, 0.0, 0.0, 0.8921],
			"right_ankle": [-0.2102, 0.0, 0.0, 0.9777],
		},
	},
	"cut_turn": {
		"z": -0.1233,
		"bones": {
			"body": [-0.0699, -0.006, 0.3691, 0.9268],
			"middle": [0.201, -0.0525, 0.0212, 0.978],
			"neck": [0.0364, 0.0434, 0.111, 0.9922],
			"left_shoulder": [-0.2644, -0.1231, -0.4798, 0.8275],
			"left_elbow": [-0.6112, 0.0, 0.0, 0.7914],
			"right_shoulder": [0.2159, 0.1971, -0.248, 0.9236],
			"right_elbow": [-0.2985, -0.0776, 0.0244, 0.9509],
			"left_thigh": [-0.327, -0.0741, 0.0257, 0.9418],
			"left_knee": [0.6923, 0.0, 0.0, 0.7216],
			"left_ankle": [-0.1733, 0.0, 0.0, 0.9849],
			"right_thigh": [-0.2128, 0.1548, 0.0281, 0.9643],
			"right_knee": [0.4177, 0.0, 0.0, 0.9086],
			"right_ankle": [-0.1652, -0.1113, -0.0902, 0.9758],
		},
	},
	"accel": {
		"z": -0.1533,
		"bones": {
			"body": [0.2283, 0.0027, 0.0113, 0.9735],
			"middle": [-0.0295, 0.0103, -0.2082, 0.9776],
			"neck": [0.0296, -0.0015, 0.0732, 0.9969],
			"left_shoulder": [-0.2334, -0.3343, -0.1278, 0.9041],
			"left_elbow": [-0.7112, 0.0, 0.0, 0.703],
			"right_shoulder": [0.2236, 0.3982, 0.182, 0.8708],
			"right_elbow": [-0.3556, 0.0, 0.0, 0.9346],
			"left_thigh": [-0.0499, -0.0951, 0.2891, 0.9512],
			"left_knee": [0.3208, -0.0007, -0.0001, 0.9471],
			"left_ankle": [-0.1444, 0.0061, 0.0094, 0.9895],
			"right_thigh": [-0.6518, 0.0023, -0.0409, 0.7572],
			"right_knee": [0.6973, 0.0289, -0.0279, 0.7157],
			"right_ankle": [-0.0616, 0.0, 0.0, 0.9981],
		},
	},
	"reach": {
		"z": -0.3345,
		"bones": {
			"body": [-0.0122, -0.1275, 0.2334, 0.9639],
			"middle": [-0.0422, 0.1811, -0.2317, 0.9548],
			"neck": [0.1087, -0.0296, -0.0065, 0.9936],
			"left_shoulder": [0.2476, -0.3809, 0.1499, 0.8781],
			"left_elbow": [-0.2123, 0.0, 0.0, 0.9772],
			"right_shoulder": [0.3428, 0.3146, 0.1782, 0.867],
			"right_elbow": [-0.3033, 0.0, 0.0, 0.9529],
			"left_thigh": [0.1066, -0.1539, -0.0319, 0.9818],
			"left_knee": [0.5115, 0.0, 0.0, 0.8593],
			"left_ankle": [0.2587, 0.0, 0.0, 0.966],
			"right_thigh": [-0.5672, 0.2671, -0.1837, 0.7571],
			"right_knee": [0.3827, 0.0, 0.0, 0.9239],
			"right_ankle": [0.2418, 0.0, 0.0, 0.9703],
		},
	},
	"jockey": {
		"z": -0.14,
		"bones": {
			"body": [0.1256, -0.1104, -0.2231, 0.9603],
			"middle": [0.0664, 0.0006, -0.1281, 0.9895],
			"neck": [0.0645, 0.0, 0.0, 0.9979],
			"left_shoulder": [-0.119, -0.2791, -0.1865, 0.9344],
			"left_elbow": [-0.6962, 0.0, 0.0, 0.7179],
			"right_shoulder": [0.2432, 0.2825, 0.2014, 0.9058],
			"right_elbow": [-0.4056, 0.0, 0.0, 0.914],
			"left_thigh": [-0.0556, -0.0987, 0.2548, 0.9603],
			"left_knee": [0.2687, -0.0048, 0.0164, 0.9631],
			"left_ankle": [-0.1468, -0.0021, 0.068, 0.9868],
			"right_thigh": [-0.5481, 0.0856, -0.1392, 0.8203],
			"right_knee": [0.6935, 0.0306, -0.0311, 0.7191],
			"right_ankle": [-0.2068, 0.0, 0.0, 0.9784],
		},
	},
}

# Frozen mid-match scene: 11 home + 11 away players mid-stride, pressing,
# dribbling and making runs around the centre circle and near touchline.
# Each entry: pos (raw X, Y), yaw (rad; 0 = -Y, PI = +Y), pose, hair, hair_color, skin.
const HOME_ACTORS := [
	{"pos": Vector2(0.0, -24.0), "yaw": PI, "pose": "jockey", "hair": "short01", "hair_color": "brown", "skin": 1},
	{"pos": Vector2(-18.5, -16.5), "yaw": 2.95, "pose": "sprint_b", "hair": "short02", "hair_color": "black", "skin": 3},
	{"pos": Vector2(-7.8, -17.0), "yaw": 2.85, "pose": "accel", "hair": "medium01", "hair_color": "darkblonde", "skin": 1},
	{"pos": Vector2(6.5, -17.5), "yaw": 3.05, "pose": "sprint_a", "hair": "short01", "hair_color": "black", "skin": 2},
	{"pos": Vector2(19.0, -15.0), "yaw": 2.75, "pose": "sprint_b", "hair": "medium02", "hair_color": "brown", "skin": 1},
	{"pos": Vector2(-4.5, -6.5), "yaw": 2.80, "pose": "sprint_a", "hair": "short02", "hair_color": "black", "skin": 4},
	{"pos": Vector2(2.6, -5.4), "yaw": 2.65, "pose": "accel", "hair": "medium01", "hair_color": "brown", "skin": 2},
	{"pos": Vector2(9.6, -5.2), "yaw": 2.70, "pose": "pass_run", "hair": "short01", "hair_color": "blonde", "skin": 1},
	{"pos": Vector2(-1.6, -1.8), "yaw": 2.95, "pose": "sprint_b", "hair": "long01", "hair_color": "black", "skin": 3},
	{"pos": Vector2(6.2, -1.4), "yaw": 2.55, "pose": "cut_turn", "hair": "short02", "hair_color": "darkblonde", "skin": 1},
	# Foreground ball carrier driving forward-right with the ball at his feet.
	{"pos": Vector2(14.3, -1.6), "yaw": 2.60, "pose": "dribble", "hair": "medium02", "hair_color": "black", "skin": 2},
]
const AWAY_ACTORS := [
	{"pos": Vector2(0.0, 24.0), "yaw": 0.0, "pose": "jockey", "hair": "short02", "hair_color": "darkblonde", "skin": 1},
	{"pos": Vector2(-18.0, 17.5), "yaw": -0.15, "pose": "jockey", "hair": "short01", "hair_color": "black", "skin": 2},
	{"pos": Vector2(-6.5, 17.0), "yaw": 0.18, "pose": "sprint_a", "hair": "medium02", "hair_color": "brown", "skin": 1},
	{"pos": Vector2(7.5, 16.5), "yaw": 0.25, "pose": "cut_turn", "hair": "short01", "hair_color": "black", "skin": 4},
	{"pos": Vector2(18.5, 14.5), "yaw": 0.35, "pose": "sprint_b", "hair": "short02", "hair_color": "brown", "skin": 1},
	{"pos": Vector2(-4.2, 6.2), "yaw": 0.22, "pose": "sprint_b", "hair": "medium01", "hair_color": "blonde", "skin": 1},
	{"pos": Vector2(2.2, 4.8), "yaw": 0.42, "pose": "cut_turn", "hair": "short01", "hair_color": "black", "skin": 3},
	{"pos": Vector2(9.8, 4.4), "yaw": 0.55, "pose": "jockey", "hair": "medium02", "hair_color": "darkblonde", "skin": 2},
	{"pos": Vector2(-1.4, 2.2), "yaw": 0.28, "pose": "accel", "hair": "short02", "hair_color": "black", "skin": 1},
	{"pos": Vector2(5.4, 1.5), "yaw": 0.48, "pose": "sprint_a", "hair": "long01", "hair_color": "brown", "skin": 2},
	# Foreground defender lunging in to press the ball carrier.
	{"pos": Vector2(13.4, 1.15), "yaw": 0.22, "pose": "reach", "hair": "short01", "hair_color": "brown", "skin": 1},
]

var home_kit: Dictionary = {}
var away_kit: Dictionary = {}
var body_scene: PackedScene
var _actors: Node3D
var _players: Array = []


func set_kits(home: Dictionary, away: Dictionary) -> void:
	home_kit = home.duplicate(true) if home is Dictionary else {}
	away_kit = away.duplicate(true) if away is Dictionary else {}
	if not _players.is_empty():
		_apply_kits()


# Whole diorama in one synchronous call: the shared host is created at boot
# (windowed) or on first use, when the one-time cost is expected.
func _build() -> void:
	_build_environment()
	_build_pitch()
	_actors = Node3D.new()
	_actors.name = "Actors"
	_actors.transform = Transform3D(ACTOR_BASIS, Vector3.ZERO)
	add_child(_actors)
	_build_ball()
	body_scene = _body_packed()
	if body_scene == null:
		return
	for index in HOME_ACTORS.size():
		_spawn_body(0, HOME_ACTORS[index])
		_spawn_body(1, AWAY_ACTORS[index])


func _build_async(tree: SceneTree, budget_ms := 4.0) -> void:
	_build_environment()
	_build_pitch()
	_actors = Node3D.new()
	_actors.name = "Actors"
	_actors.transform = Transform3D(ACTOR_BASIS, Vector3.ZERO)
	add_child(_actors)
	await tree.process_frame
	if not is_inside_tree():
		return
	_build_ball()
	body_scene = _body_packed()
	if body_scene == null:
		return
	var budget_usec := int(maxf(budget_ms, 1.0) * 1000.0)
	var slice_start := Time.get_ticks_usec()
	for index in HOME_ACTORS.size():
		if Time.get_ticks_usec() - slice_start >= budget_usec:
			await tree.process_frame
			if not is_inside_tree():
				return
			slice_start = Time.get_ticks_usec()
		_spawn_body(0, HOME_ACTORS[index])
		if Time.get_ticks_usec() - slice_start >= budget_usec:
			await tree.process_frame
			if not is_inside_tree():
				return
			slice_start = Time.get_ticks_usec()
		_spawn_body(1, AWAY_ACTORS[index])


func _build_environment() -> void:
	# Golden afternoon stadium lighting with a procedural sky dome for natural
	# ambient bounce and real directional shadows on the pitch.
	var sky_material := ProceduralSkyMaterial.new()
	sky_material.sky_top_color = Color(0.20, 0.40, 0.66)
	sky_material.sky_horizon_color = Color(0.90, 0.78, 0.64)
	sky_material.ground_horizon_color = Color(0.32, 0.36, 0.28)
	sky_material.ground_bottom_color = Color(0.16, 0.22, 0.14)
	sky_material.sun_angle_max = 12.0
	var sky := Sky.new()
	sky.sky_material = sky_material

	var environment := Environment.new()
	environment.background_mode = Environment.BG_SKY
	environment.sky = sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	environment.ambient_light_color = Color(0.64, 0.68, 0.74)
	environment.ambient_light_sky_contribution = 0.72
	environment.ambient_light_energy = 0.50
	environment.tonemap_mode = Environment.TONE_MAPPER_ACES
	environment.tonemap_exposure = 0.95
	environment.adjustment_enabled = true
	environment.adjustment_contrast = 1.05
	environment.adjustment_saturation = 1.06
	var world := WorldEnvironment.new()
	world.name = "WorldEnvironment"
	world.environment = environment
	add_child(world)

	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = Vector3(-36.0, -48.0, 0.0)
	sun.light_color = Color(1.0, 0.90, 0.78)
	sun.light_energy = 1.25
	sun.shadow_enabled = true
	sun.shadow_blur = 1.5
	sun.shadow_bias = 0.04
	sun.shadow_normal_bias = 1.2
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.directional_shadow_max_distance = 75.0
	add_child(sun)

	var fill := DirectionalLight3D.new()
	fill.name = "Fill"
	fill.rotation_degrees = Vector3(-22.0, 132.0, 0.0)
	fill.light_color = Color(0.66, 0.78, 1.0)
	fill.light_energy = 0.36
	fill.shadow_enabled = false
	add_child(fill)

	# Low broadcast camera inside the near touchline, aimed into the active
	# midfield duel while keeping the far touchline above the top edge.
	var camera := Camera3D.new()
	camera.name = "BroadcastCamera"
	camera.position = Vector3(-25.0, 7.6, 0.0)
	camera.fov = 31.0
	camera.current = true
	add_child(camera)
	camera.look_at(Vector3(-7.2, 0.25, 0.0), Vector3.UP)


func _build_pitch() -> void:
	var ground := MeshInstance3D.new()
	ground.name = "Grass"
	var ground_mesh := PlaneMesh.new()
	ground_mesh.size = Vector2(GROUND_SIZE, GROUND_SIZE)
	ground.mesh = ground_mesh
	ground.material_override = _ground_material()
	ground.position = Vector3(0.0, -0.02, 0.0)
	ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ground)

	var pitch := MeshInstance3D.new()
	pitch.name = "Pitch"
	var pitch_mesh := PlaneMesh.new()
	pitch_mesh.size = PITCH_SIZE
	pitch.mesh = pitch_mesh
	pitch.material_override = _pitch_material()
	pitch.position = Vector3(0.0, 0.0, 0.0)
	pitch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(pitch)




func _spawn_body(team: int, spec: Dictionary) -> void:
	var body := body_scene.instantiate() as Node3D
	if body == null:
		return
	_actors.add_child(body)
	var raw_position: Vector2 = spec.get("pos", Vector2.ZERO)
	body.position = Vector3(raw_position.x, raw_position.y, 0.0)
	body.rotation.z = float(spec.get("yaw", 0.0))
	body.scale = Vector3.ONE * PLAYER_SCALE
	_apply_appearance(body, spec)
	var skeletons := body.find_children("*", "Skeleton3D", true, false)
	if not skeletons.is_empty():
		var skeleton := skeletons[0] as Skeleton3D
		var pose_name := String(spec.get("pose", "sprint_a"))
		var pose: Dictionary = POSES.get(pose_name, POSES["sprint_a"])
		var root_index := skeleton.find_bone("player")
		if root_index >= 0:
			skeleton.set_bone_pose_position(root_index,
				Vector3(0.0, 0.0, float(pose.get("z", 0.0))))
		var bones: Dictionary = pose.get("bones", {})
		for bone_name in bones:
			var index := skeleton.find_bone(String(bone_name))
			if index < 0:
				continue
			var value: Array = bones[bone_name]
			skeleton.set_bone_pose_rotation(index,
				Quaternion(value[0], value[1], value[2], value[3]))
	_players.append({"team": team, "body": body})
	_apply_kit(_players[-1])


func _apply_appearance(body: Node3D, spec: Dictionary) -> void:
	var hair_node := "part_hair_" + String(spec.get("hair", "short01"))
	var skin_index := int(spec.get("skin", 1))
	var hair_color := String(spec.get("hair_color", "brown"))
	for mesh in body.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := mesh as MeshInstance3D
		if mesh_instance == null or mesh_instance.mesh == null:
			continue
		mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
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
					mesh_instance.set_surface_override_material(surface,
						_skin_material(skin_index, source))
				"gpf_hair":
					mesh_instance.set_surface_override_material(surface,
						_hair_material(hair_color, source))


static func _skin_material(index: int, source: Material) -> Material:
	index = clampi(index, 1, 4)
	var key := "%s|%d" % [source.resource_name, index]
	if not _skin_materials.has(key):
		var material := source.duplicate() as StandardMaterial3D
		if material == null:
			return source
		var texture := load(SKIN_PATH % index) as Texture2D
		if texture != null:
			material.albedo_texture = texture
		_skin_materials[key] = material
	return _skin_materials[key]


static func _hair_material(color_name: String, source: Material) -> Material:
	if not _hair_materials.has(color_name):
		var material := source.duplicate() as StandardMaterial3D
		if material == null:
			return source
		var texture := load(HAIR_PATH % color_name) as Texture2D
		if texture != null:
			material.albedo_texture = texture
		if material.cull_mode == BaseMaterial3D.CULL_BACK:
			material.cull_mode = BaseMaterial3D.CULL_DISABLED
		_hair_materials[color_name] = material
	return _hair_materials[color_name]


func _build_ball() -> void:
	var scene := _ball_packed()
	if scene == null:
		return
	var ball := scene.instantiate() as Node3D
	if ball == null:
		return
	ball.name = "Ball"
	ball.position = BALL_POSITION
	var ball_material := _ball_override_material()
	for mesh in ball.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := mesh as MeshInstance3D
		if mesh_instance == null:
			continue
		mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		if ball_material != null:
			mesh_instance.material_override = ball_material
	_actors.add_child(ball)


static func _ball_override_material() -> StandardMaterial3D:
	if _ball_material_cache == null:
		var texture := load(BALL_TEXTURE) as Texture2D
		if texture == null:
			return null
		_ball_material_cache = StandardMaterial3D.new()
		_ball_material_cache.albedo_texture = texture
		_ball_material_cache.roughness = 0.35
		_ball_material_cache.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	return _ball_material_cache


func _apply_kits() -> void:
	for entry in _players:
		_apply_kit(entry)


func _apply_kit(entry: Dictionary) -> void:
	var body := entry["body"] as Node3D
	if body == null or not is_instance_valid(body):
		return
	var kit: Dictionary = home_kit if int(entry["team"]) == 0 else away_kit
	if kit.is_empty():
		KitTexture.apply_color_to_body(body, Color(0.86, 0.88, 0.92))
	else:
		KitTexture.apply_to_body(body, kit)


static func _pitch_material() -> ShaderMaterial:
	if _pitch_material_cache == null:
		_pitch_material_cache = _make_pitch_shader_material(true)
	return _pitch_material_cache


static func _ground_material() -> ShaderMaterial:
	if _ground_material_cache == null:
		_ground_material_cache = _make_pitch_shader_material(false)
	return _ground_material_cache


static func _make_pitch_shader_material(draw_lines: bool) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	var shader := load(PITCH_SHADER) as Shader
	if shader != null:
		material.shader = shader
	if ResourceLoader.exists(GRASS_TEXTURE):
		var grass := load(GRASS_TEXTURE) as Texture2D
		if grass != null:
			material.set_shader_parameter("grass_tex", grass)
			material.set_shader_parameter("has_grass_tex", true)
	material.set_shader_parameter("pitch_half", PITCH_SIZE * 0.5)
	material.set_shader_parameter("draw_lines", draw_lines)
	return material
