extends Node3D
# Interactive 3D Ball Physics Sandbox Lab (scenes/lab/physics_lab.tscn).
# Visualizes and compares Current GameplayFootball physics (red) vs Realistic
# FIFA-calibrated physics (cyan) side-by-side in 3D with live parameter sliders,
# 9 test presets (diving header, 180 deg turn shot, tap shot, curl shot, cross,
# ground pass, post graze, sprint dribble), orbit/preset cameras, and telemetry.
# Does NOT modify any production C++ or match gameplay files.

const Sim := preload("res://scripts/lab/ball_physics_sim.gd")
const BALL_SCENE := "res://assets/models/gpf_ball.glb"
const BALL_TEXTURE := "res://assets/gpf/media/objects/balls/ball.jpg"

var _presets: Array[Dictionary] = []
var _preset_idx: int = 0
var _params: Dictionary = {}
var _overrides: Dictionary = {}

var _sim_gpf: Dictionary = {}
var _sim_real: Dictionary = {}

# Playback
var _playing: bool = true
var _loop: bool = true
var _speed: float = 1.0
var _time_s: float = 0.0
var _max_time_s: float = 2.5
var _show_gpf: bool = true
var _show_real: bool = true

# Camera (orbit around _cam_pivot in Godot space)
var _camera: Camera3D
var _cam_pivot: Vector3 = Vector3(44.0, 1.2, 0.0)
var _cam_yaw: float = -1.57
var _cam_pitch: float = 0.25
var _cam_dist: float = 22.0
var _dragging_orbit: bool = false
var _dragging_pan: bool = false

# 3D scene nodes
var _ball_gpf: Node3D
var _ball_real: Node3D
var _trail_gpf: MeshInstance3D
var _trail_real: MeshInstance3D
var _bounces_root: Node3D
var _shooter_marker: Node3D
var _body_arrow: MeshInstance3D
var _aim_arrow: MeshInstance3D
var _target_marker: Node3D
var _runner_marker: Node3D

# UI controls
var _ui_panel: PanelContainer
var _hud_panel: PanelContainer
var _hud_title: Label
var _hud_desc: Label
var _hud_gpf_lbl: Label
var _hud_real_lbl: Label
var _hud_note_lbl: Label
var _preset_opt: OptionButton
var _play_btn: Button
var _time_slider: HSlider
var _time_val: Label
var _gpf_chk: CheckBox
var _real_chk: CheckBox
var _dribble_adj_chk: CheckBox
var _sliders: Dictionary = {}
var _slider_labels: Dictionary = {}
var _updating_ui: bool = false


func _ready() -> void:
	# Silence shell music autoload if present.
	var music := get_node_or_null("/root/UiMusic")
	if music != null and music.has_method("set_match_active"):
		music.set_match_active(true)

	_presets = Sim.get_presets()
	_params = Sim.default_realistic_params()

	_build_environment()
	_build_pitch_and_goal()
	_build_balls_and_markers()
	_build_ui()

	_select_preset(0)


static func _gpf_to_godot(p: Vector3) -> Vector3:
	# GPF: X along pitch (+55 = goal), Y across pitch, Z up.
	# Godot (right-handed): X = GPF X, Y = GPF Z, Z = -GPF Y.
	return Vector3(p.x, p.z, -p.y)


func _process(delta: float) -> void:
	if _sim_real.is_empty():
		return
	if _playing:
		_time_s += delta * _speed
		if _time_s > _max_time_s:
			if _loop:
				_time_s = 0.0
			else:
				_time_s = _max_time_s
				_playing = false
				if _play_btn != null:
					_play_btn.text = "Play (Space)"
		if _time_slider != null and not _updating_ui:
			_updating_ui = true
			_time_slider.value = clampf(_time_s, 0.0, _max_time_s)
			_time_val.text = "%.2fs" % _time_s
			_updating_ui = false
	_update_frame_visuals()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_cam_dist = clampf(_cam_dist * 0.88, 3.0, 85.0)
			_update_camera()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_cam_dist = clampf(_cam_dist * 1.14, 3.0, 85.0)
			_update_camera()
		elif mb.button_index == MOUSE_BUTTON_RIGHT or mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.shift_pressed:
				_dragging_pan = mb.pressed
				if not mb.pressed:
					_dragging_orbit = false
			else:
				_dragging_orbit = mb.pressed
				if not mb.pressed:
					_dragging_pan = false
		elif mb.button_index == MOUSE_BUTTON_MIDDLE:
			_dragging_pan = mb.pressed
	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _dragging_orbit:
			_cam_yaw -= mm.relative.x * 0.006
			_cam_pitch = clampf(_cam_pitch + mm.relative.y * 0.006, 0.04, 1.52)
			_update_camera()
		elif _dragging_pan:
			var right := _camera.global_basis.x
			var up := _camera.global_basis.y
			var pan_scale := _cam_dist * 0.0018
			_cam_pivot -= right * mm.relative.x * pan_scale
			_cam_pivot += up * mm.relative.y * pan_scale
			_update_camera()
	elif event is InputEventKey:
		var ke := event as InputEventKey
		if not ke.pressed or ke.echo:
			return
		match ke.keycode:
			KEY_SPACE:
				_toggle_play()
			KEY_ENTER, KEY_R:
				_time_s = 0.0
				_playing = true
				if _play_btn != null:
					_play_btn.text = "Pause (Space)"
			KEY_LEFT:
				_playing = false
				_time_s = clampf(_time_s - Sim.DT * 2.0, 0.0, _max_time_s)
				_sync_time_slider()
			KEY_RIGHT:
				_playing = false
				_time_s = clampf(_time_s + Sim.DT * 2.0, 0.0, _max_time_s)
				_sync_time_slider()
			KEY_H:
				_ui_panel.visible = not _ui_panel.visible
			KEY_G:
				_show_gpf = not _show_gpf
				if _gpf_chk != null:
					_gpf_chk.button_pressed = _show_gpf
				_apply_visibility()
			KEY_1:
				_apply_camera_preset(1)
			KEY_2:
				_apply_camera_preset(2)
			KEY_3:
				_apply_camera_preset(3)
			KEY_4:
				_apply_camera_preset(4)


# ---------------------------------------------------------------------------
# Public API (for tests / headless checks)
# ---------------------------------------------------------------------------

func get_sim_results() -> Dictionary:
	return {"gpf": _sim_gpf, "realistic": _sim_real}


func select_preset_by_index(idx: int) -> void:
	_select_preset(idx)


# ---------------------------------------------------------------------------
# Simulation & Visual Updates
# ---------------------------------------------------------------------------

func _select_preset(idx: int) -> void:
	_preset_idx = clampi(idx, 0, _presets.size() - 1)
	var p := _presets[_preset_idx]
	_overrides = {
		"charge": float(p.get("charge", 0.5)),
		"turn_deg": float(p.get("turn_deg", 15.0)),
		"curl_input": float(p.get("curl_input", 0.0)),
	}
	_updating_ui = true
	if _preset_opt != null:
		_preset_opt.selected = _preset_idx
	_set_slider_val("charge", _overrides["charge"])
	_set_slider_val("turn_deg", _overrides["turn_deg"])
	_set_slider_val("curl_input", _overrides["curl_input"])
	_updating_ui = false

	_recompute_simulations()
	_time_s = 0.0
	_playing = true
	if _play_btn != null:
		_play_btn.text = "Pause (Space)"
	_apply_camera_for_preset(p)


func _recompute_simulations() -> void:
	var p := _presets[_preset_idx]
	_sim_gpf = Sim.simulate(p, Sim.Mode.CURRENT_GPF, _params, _overrides)
	_sim_real = Sim.simulate(p, Sim.Mode.REALISTIC, _params, _overrides)

	var gpf_pos: PackedVector3Array = _sim_gpf["positions"]
	var real_pos: PackedVector3Array = _sim_real["positions"]
	var max_steps := maxi(gpf_pos.size(), real_pos.size())
	_max_time_s = clampf(float(max_steps) * Sim.DT + 0.35, 1.2, 4.6)

	if _time_slider != null:
		_updating_ui = true
		_time_slider.max_value = _max_time_s
		_time_s = clampf(_time_s, 0.0, _max_time_s)
		_time_slider.value = _time_s
		_updating_ui = false

	_rebuild_trails_and_markers(p)
	_update_hud(p)
	_apply_visibility()
	_update_frame_visuals()


func _rebuild_trails_and_markers(p: Dictionary) -> void:
	_trail_gpf.mesh = _build_ribbon_mesh(_sim_gpf["positions"], Color(1.0, 0.25, 0.22, 0.92), 0.045)
	_trail_real.mesh = _build_ribbon_mesh(_sim_real["positions"], Color(0.12, 0.92, 1.0, 0.96), 0.055)

	# Bounce rings on turf
	for ch in _bounces_root.get_children():
		ch.queue_free()
	_spawn_bounce_markers(_sim_gpf["positions"], Color(1.0, 0.28, 0.24, 0.85), true)
	_spawn_bounce_markers(_sim_real["positions"], Color(0.12, 0.92, 1.0, 0.9), false)

	# Shooter position & facing/aim arrows
	var orig: Vector3 = p.get("origin", Vector3(35.0, 0.0, 0.11))
	_shooter_marker.position = Vector3(orig.x, 0.0, -orig.y)

	var target_pt: Vector3
	var kind: String = str(p.get("kind", "shot"))
	if kind == "pass" or kind == "cross" or kind == "olympic":
		target_pt = p.get("target", Vector3(44.0, -6.0, 0.11))
		_target_marker.visible = (kind != "olympic")
		_target_marker.position = Vector3(target_pt.x, 0.02, -target_pt.y)
	elif kind == "dribble":
		_target_marker.visible = false
		target_pt = orig + Vector3(10.0, 0.0, 0.0)
	else:
		_target_marker.visible = true
		var aim_y: float = float(p.get("aim_y", 0.0))
		target_pt = Vector3(Sim.PITCH_HALF_W, aim_y, 1.0)
		_target_marker.position = Vector3(target_pt.x, 0.02, -target_pt.y)

	_runner_marker.visible = (kind == "dribble")

	var aim_gpf := Vector3(target_pt.x - orig.x, target_pt.y - orig.y, 0.0).normalized()
	var turn_rad := deg_to_rad(float(_overrides.get("turn_deg", 0.0)))
	var body_gpf := Vector3(
		aim_gpf.x * cos(turn_rad) - aim_gpf.y * sin(turn_rad),
		aim_gpf.x * sin(turn_rad) + aim_gpf.y * cos(turn_rad),
		0.0
	).normalized()
	_aim_arrow.rotation.y = atan2(aim_gpf.y, aim_gpf.x)
	_body_arrow.rotation.y = atan2(body_gpf.y, body_gpf.x)


func _spawn_bounce_markers(positions: PackedVector3Array, col: Color, is_gpf: bool) -> void:
	if positions.size() < 3:
		return
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = col
	var placed := 0
	for i in range(1, positions.size() - 1):
		if positions[i].z <= Sim.BALL_RADIUS + 0.015 and positions[i - 1].z > positions[i].z and positions[i + 1].z > positions[i].z:
			var mi := MeshInstance3D.new()
			var cyl := CylinderMesh.new()
			cyl.top_radius = 0.24 if not is_gpf else 0.18
			cyl.bottom_radius = cyl.top_radius
			cyl.height = 0.02
			mi.mesh = cyl
			mi.material_override = mat
			mi.position = Vector3(positions[i].x, 0.015, -positions[i].y)
			mi.set_meta("is_gpf", is_gpf)
			_bounces_root.add_child(mi)
			placed += 1
			if placed >= 12:
				break


func _update_frame_visuals() -> void:
	var gpf_pos := _sample_positions(_sim_gpf["positions"], _time_s)
	var real_pos := _sample_positions(_sim_real["positions"], _time_s)
	_ball_gpf.position = _gpf_to_godot(gpf_pos)
	_ball_real.position = _gpf_to_godot(real_pos)

	# Visual spin on realistic ball
	var real_vel := _sample_positions(_sim_real["velocities"], _time_s)
	if real_vel.length() > 0.2:
		_ball_real.rotate_x(-real_vel.y * 0.04)
		_ball_real.rotate_z(-real_vel.x * 0.04)

	# On dribble preset, move the running player capsule alongside the ball
	var p := _presets[_preset_idx]
	if str(p.get("kind", "")) == "dribble":
		var orig: Vector3 = p.get("origin", Vector3(18.0, 0.0, 0.11))
		var pvel: Vector3 = p.get("player_vel", Vector3(7.5, 0.0, 0.0))
		var cur_p := orig + pvel * minf(_time_s, 1.5)
		_runner_marker.position = Vector3(cur_p.x, 0.0, -cur_p.y)


static func _sample_positions(arr: PackedVector3Array, t: float) -> Vector3:
	if arr.is_empty():
		return Vector3(35.0, 0.0, 0.11)
	var f_idx := t / Sim.DT
	var i0 := clampi(int(floor(f_idx)), 0, arr.size() - 1)
	var i1 := clampi(i0 + 1, 0, arr.size() - 1)
	var frac := clampf(f_idx - float(i0), 0.0, 1.0)
	return arr[i0].lerp(arr[i1], frac)


func _update_hud(p: Dictionary) -> void:
	_hud_title.text = str(p.get("name", ""))
	_hud_desc.text = str(p.get("desc", ""))

	_hud_gpf_lbl.text = _format_stats("CURRENT GPF (Red)", _sim_gpf)
	_hud_real_lbl.text = _format_stats("REALISTIC (Cyan)", _sim_real)

	var note := ""
	if str(p.get("kind", "")) == "dribble":
		if bool(_params.get("dribble_adjust", true)):
			note = "Dribble touch rescaled (1.38x) for realistic turf -> stays tight (~1.25m lead)!"
		else:
			note = "WARNING: Unadjusted GPF dribble (1.62x) on realistic turf overshoots (~2.9m lead)!"
	elif float(_sim_gpf["launch_speed"]) > 55.0:
		note = "GPF groundShot bug active: %.0f km/h launch ignores pose/angle/stat caps!" % (float(_sim_gpf["launch_speed"]) * 3.6)
	elif int(_sim_gpf["micro_bounce_count"]) >= 3:
		note = "GPF rolling Magnus slams ball down at ~5g -> %d micro-hops on turf!" % int(_sim_gpf["micro_bounce_count"])
	_hud_note_lbl.text = note


static func _format_stats(header: String, s: Dictionary) -> String:
	var v0 := float(s.get("launch_speed", 0.0))
	var v_gl := float(s.get("goal_line_speed", 0.0))
	var t_gl := float(s.get("goal_line_time", 0.0))
	var peak := float(s.get("peak_height", 0.0))
	var curl_m := float(s.get("max_lat_dev", 0.0))
	var wz := float(s.get("launch_omega_z", 0.0))
	var bnc := int(s.get("bounce_count", 0))
	var micro := int(s.get("micro_bounce_count", 0))
	var drop := float(s.get("first_bounce_drop_pct", 0.0))
	var out_s := str(s.get("outcome", ""))

	var gl_line := "Goal line:  %.1f m/s (%.0f km/h) in %.2fs" % [v_gl, v_gl * 3.6, t_gl] if bool(s.get("crossed_goal_line", false)) else "Roll dist:  %.1f m" % float(s.get("total_dist", 0.0))
	var drop_line := "  |  1st bounce loss: %.0f%%" % drop if drop > 0.1 else ""
	return "%s\nLaunch:     %.1f m/s (%.0f km/h)  |  Spin Z: %.0f rad/s (%.1f rps)\n%s\nPeak H:     %.2f m  |  Lateral curl: %.2f m\nBounces:    %d (micro-hops: %d)%s\nResult:     %s" % [
		header, v0, v0 * 3.6, wz, absf(wz) / TAU,
		gl_line, peak, curl_m, bnc, micro, drop_line, out_s
	]


func _apply_visibility() -> void:
	_ball_gpf.visible = _show_gpf
	_trail_gpf.visible = _show_gpf
	_ball_real.visible = _show_real
	_trail_real.visible = _show_real
	for ch in _bounces_root.get_children():
		var is_gpf := bool(ch.get_meta("is_gpf", false))
		ch.visible = _show_gpf if is_gpf else _show_real


# ---------------------------------------------------------------------------
# Camera
# ---------------------------------------------------------------------------

func _apply_camera_for_preset(p: Dictionary) -> void:
	var kind: String = str(p.get("kind", "shot"))
	var orig: Vector3 = p.get("origin", Vector3(35.0, 0.0, 0.11))
	if kind == "olympic":
		# Behind corner flag looking along the goal line right into the goal!
		_cam_pivot = Vector3(53.5, 1.8, 12.0)
		_cam_yaw = -0.08
		_cam_pitch = 0.22
		_cam_dist = 32.0
	elif kind == "cross":
		_cam_pivot = Vector3(48.0, 1.5, 10.0)
		_cam_yaw = -2.15
		_cam_pitch = 0.42
		_cam_dist = 38.0
	elif kind == "pass" or kind == "dribble":
		_cam_pivot = Vector3(orig.x + 11.0, 0.6, -orig.y)
		_cam_yaw = 0.0
		_cam_pitch = 0.36
		_cam_dist = 24.0
	elif kind == "post":
		_cam_pivot = Vector3(53.0, 1.4, -3.2)
		_cam_yaw = -1.25
		_cam_pitch = 0.18
		_cam_dist = 13.0
	else:
		# Behind & slightly above shooter looking toward goal
		_cam_pivot = Vector3((orig.x + Sim.PITCH_HALF_W) * 0.52, 1.2, -orig.y * 0.45)
		_cam_yaw = -1.57
		_cam_pitch = 0.24
		_cam_dist = maxf(18.0, (Sim.PITCH_HALF_W - orig.x) * 1.15)
	_update_camera()


func _apply_camera_preset(num: int) -> void:
	var p := _presets[_preset_idx]
	var orig: Vector3 = p.get("origin", Vector3(35.0, 0.0, 0.11))
	match num:
		1: # Behind shooter
			_cam_pivot = Vector3(orig.x + 6.0, 1.3, -orig.y * 0.6)
			_cam_yaw = -1.57
			_cam_pitch = 0.20
			_cam_dist = 16.0
		2: # Broadcast side
			_cam_pivot = Vector3(42.0, 1.2, 0.0)
			_cam_yaw = 0.0
			_cam_pitch = 0.38
			_cam_dist = 32.0
		3: # Top-down (best for curl & pass distance)
			_cam_pivot = Vector3(42.0, 0.0, 0.0)
			_cam_yaw = 0.0
			_cam_pitch = 1.48
			_cam_dist = 46.0
		4: # Keeper / behind goal
			_cam_pivot = Vector3(53.0, 1.3, 0.0)
			_cam_yaw = 1.57
			_cam_pitch = 0.15
			_cam_dist = 11.0
	_update_camera()


func _update_camera() -> void:
	var dir := Vector3(
		sin(_cam_yaw) * cos(_cam_pitch),
		sin(_cam_pitch),
		cos(_cam_yaw) * cos(_cam_pitch)
	)
	_camera.position = _cam_pivot + dir * _cam_dist
	_camera.look_at(_cam_pivot, Vector3.UP)


# ---------------------------------------------------------------------------
# 3D World Builders
# ---------------------------------------------------------------------------

func _build_environment() -> void:
	var env := WorldEnvironment.new()
	var e := Environment.new()
	var sky := Sky.new()
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.18, 0.34, 0.58)
	sky_mat.sky_horizon_color = Color(0.68, 0.78, 0.88)
	sky_mat.ground_bottom_color = Color(0.14, 0.22, 0.14)
	sky_mat.ground_horizon_color = Color(0.28, 0.38, 0.28)
	sky.sky_material = sky_mat
	e.background_mode = Environment.BG_SKY
	e.sky = sky
	e.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	e.ambient_light_energy = 0.55
	env.environment = e
	add_child(env)

	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-48.0, -35.0, 0.0)
	sun.light_energy = 1.15
	sun.shadow_enabled = true
	add_child(sun)

	_camera = Camera3D.new()
	_camera.fov = 48.0
	_camera.near = 0.1
	_camera.far = 250.0
	add_child(_camera)


func _build_pitch_and_goal() -> void:
	# Mowed turf stripes covering full pitch (X: -5..62, Z: -40..40)
	var stripe_w := 5.5
	var col_a := Color(0.18, 0.43, 0.19)
	var col_b := Color(0.21, 0.48, 0.21)
	var mat_a := StandardMaterial3D.new()
	mat_a.albedo_color = col_a
	mat_a.roughness = 0.92
	var mat_b := StandardMaterial3D.new()
	mat_b.albedo_color = col_b
	mat_b.roughness = 0.92

	for i in range(-2, 13):
		var x_center := float(i) * stripe_w + stripe_w * 0.5
		var strip := MeshInstance3D.new()
		var plane := PlaneMesh.new()
		plane.size = Vector2(stripe_w, 84.0)
		strip.mesh = plane
		strip.material_override = mat_a if (i % 2 == 0) else mat_b
		strip.position = Vector3(x_center, 0.0, 0.0)
		add_child(strip)

	# White pitch markings (goal line X=55, penalty box 16.5x40.32, 6yd box 5.5x18.32, sidelines +-36, halfway X=0)
	var line_mat := StandardMaterial3D.new()
	line_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	line_mat.albedo_color = Color(0.95, 0.96, 0.95)
	_add_line_box(Vector3(55.0, 0.01, 0.0), Vector2(0.12, 72.0), line_mat)     # Goal line
	_add_line_box(Vector3(0.0, 0.01, 0.0), Vector2(0.12, 72.0), line_mat)      # Halfway line
	_add_line_box(Vector3(27.5, 0.01, -36.0), Vector2(55.0, 0.12), line_mat)   # Top touchline
	_add_line_box(Vector3(27.5, 0.01, 36.0), Vector2(55.0, 0.12), line_mat)    # Bottom touchline
	# Penalty box (X = 38.5..55, Z = -20.16..+20.16)
	_add_line_box(Vector3(38.5, 0.01, 0.0), Vector2(0.12, 40.32), line_mat)
	_add_line_box(Vector3(46.75, 0.01, -20.16), Vector2(16.5, 0.12), line_mat)
	_add_line_box(Vector3(46.75, 0.01, 20.16), Vector2(16.5, 0.12), line_mat)
	# 6-yard box (X = 49.5..55, Z = -9.16..+9.16)
	_add_line_box(Vector3(49.5, 0.01, 0.0), Vector2(0.12, 18.32), line_mat)
	_add_line_box(Vector3(52.25, 0.01, -9.16), Vector2(5.5, 0.12), line_mat)
	_add_line_box(Vector3(52.25, 0.01, 9.16), Vector2(5.5, 0.12), line_mat)
	# Penalty spot (X = 44.0)
	_add_line_box(Vector3(44.0, 0.012, 0.0), Vector2(0.28, 0.28), line_mat)

	# Distance reference markers every 5m from goal line (5m..45m)
	var tick_mat := StandardMaterial3D.new()
	tick_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	tick_mat.albedo_color = Color(1.0, 1.0, 1.0, 0.22)
	tick_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	for d: float in [10.0, 15.0, 20.0, 25.0, 30.0, 35.0, 40.0]:
		var x := 55.0 - d
		_add_line_box(Vector3(x, 0.008, 0.0), Vector2(0.05, 16.0), tick_mat)
		var lbl := Label3D.new()
		lbl.text = "%dm" % int(d)
		lbl.font_size = 44
		lbl.modulate = Color(1.0, 1.0, 1.0, 0.65)
		lbl.position = Vector3(x, 0.05, 9.0)
		lbl.rotation_degrees = Vector3(-90.0, 0.0, 0.0)
		add_child(lbl)

	# Regulation Goal Frame (X = 55, width 7.4m, height 2.5m, depth 2.55m, radius 0.07m)
	var post_mat := StandardMaterial3D.new()
	post_mat.albedo_color = Color(0.96, 0.96, 0.98)
	post_mat.roughness = 0.35
	post_mat.metallic = 0.15

	for s: float in [-1.0, 1.0]:
		var post := MeshInstance3D.new()
		var cyl := CylinderMesh.new()
		cyl.top_radius = Sim.POST_RADIUS
		cyl.bottom_radius = Sim.POST_RADIUS
		cyl.height = Sim.GOAL_HEIGHT
		post.mesh = cyl
		post.material_override = post_mat
		post.position = Vector3(Sim.PITCH_HALF_W, Sim.GOAL_HEIGHT * 0.5, s * Sim.GOAL_HALF_W)
		add_child(post)

	var bar := MeshInstance3D.new()
	var bar_cyl := CylinderMesh.new()
	bar_cyl.top_radius = Sim.POST_RADIUS
	bar_cyl.bottom_radius = Sim.POST_RADIUS
	bar_cyl.height = Sim.GOAL_HALF_W * 2.0 + Sim.POST_RADIUS * 2.0
	bar.mesh = bar_cyl
	bar.material_override = post_mat
	bar.position = Vector3(Sim.PITCH_HALF_W, Sim.GOAL_HEIGHT, 0.0)
	bar.rotation_degrees = Vector3(90.0, 0.0, 0.0)
	add_child(bar)

	# Translucent goal net box (back, sides, top)
	var net_mat := StandardMaterial3D.new()
	net_mat.albedo_color = Color(0.95, 0.97, 1.0, 0.24)
	net_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	net_mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	net_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED

	var back_net := MeshInstance3D.new()
	var back_plane := PlaneMesh.new()
	back_plane.size = Vector2(Sim.GOAL_HEIGHT, Sim.GOAL_HALF_W * 2.0)
	back_net.mesh = back_plane
	back_net.material_override = net_mat
	back_net.position = Vector3(Sim.PITCH_HALF_W + Sim.GOAL_DEPTH, Sim.GOAL_HEIGHT * 0.5, 0.0)
	back_net.rotation_degrees = Vector3(0.0, 0.0, 90.0)
	add_child(back_net)

	var top_net := MeshInstance3D.new()
	var top_plane := PlaneMesh.new()
	top_plane.size = Vector2(Sim.GOAL_DEPTH, Sim.GOAL_HALF_W * 2.0)
	top_net.mesh = top_plane
	top_net.material_override = net_mat
	top_net.position = Vector3(Sim.PITCH_HALF_W + Sim.GOAL_DEPTH * 0.5, Sim.GOAL_HEIGHT, 0.0)
	add_child(top_net)

	for s: float in [-1.0, 1.0]:
		var side_net := MeshInstance3D.new()
		var side_plane := PlaneMesh.new()
		side_plane.size = Vector2(Sim.GOAL_DEPTH, Sim.GOAL_HEIGHT)
		side_net.mesh = side_plane
		side_net.material_override = net_mat
		side_net.position = Vector3(Sim.PITCH_HALF_W + Sim.GOAL_DEPTH * 0.5, Sim.GOAL_HEIGHT * 0.5, s * Sim.GOAL_HALF_W)
		side_net.rotation_degrees = Vector3(90.0, 0.0, 0.0)
		add_child(side_net)


func _add_line_box(pos: Vector3, size_xz: Vector2, mat: Material) -> void:
	var mi := MeshInstance3D.new()
	var p := PlaneMesh.new()
	p.size = size_xz
	mi.mesh = p
	mi.material_override = mat
	mi.position = pos
	add_child(mi)


func _build_balls_and_markers() -> void:
	# Realistic ball (uses real ball.glb if present, else textured sphere + cyan halo)
	_ball_real = Node3D.new()
	var real_sphere := MeshInstance3D.new()
	var sp := SphereMesh.new()
	sp.radius = Sim.BALL_RADIUS
	sp.height = Sim.BALL_RADIUS * 2.0
	real_sphere.mesh = sp
	var real_mat := StandardMaterial3D.new()
	if ResourceLoader.exists(BALL_TEXTURE):
		real_mat.albedo_texture = load(BALL_TEXTURE)
	else:
		real_mat.albedo_color = Color(0.95, 0.98, 1.0)
	real_mat.emission_enabled = true
	real_mat.emission = Color(0.05, 0.35, 0.45)
	real_mat.emission_energy_multiplier = 0.5
	real_sphere.material_override = real_mat
	_ball_real.add_child(real_sphere)
	add_child(_ball_real)

	# Current GPF ghost ball (red glowing sphere)
	_ball_gpf = Node3D.new()
	var gpf_sphere := MeshInstance3D.new()
	var sp2 := SphereMesh.new()
	sp2.radius = Sim.BALL_RADIUS * 1.05
	sp2.height = Sim.BALL_RADIUS * 2.1
	gpf_sphere.mesh = sp2
	var gpf_mat := StandardMaterial3D.new()
	gpf_mat.albedo_color = Color(1.0, 0.22, 0.18, 0.85)
	gpf_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	gpf_mat.emission_enabled = true
	gpf_mat.emission = Color(1.0, 0.18, 0.14)
	gpf_mat.emission_energy_multiplier = 0.65
	gpf_sphere.material_override = gpf_mat
	_ball_gpf.add_child(gpf_sphere)
	add_child(_ball_gpf)

	_trail_gpf = MeshInstance3D.new()
	add_child(_trail_gpf)
	_trail_real = MeshInstance3D.new()
	add_child(_trail_real)

	_bounces_root = Node3D.new()
	add_child(_bounces_root)

	# Shooter marker (capsule + body facing yellow arrow + aim green arrow)
	_shooter_marker = Node3D.new()
	var cap := MeshInstance3D.new()
	var cm := CapsuleMesh.new()
	cm.radius = 0.26
	cm.height = 1.78
	cap.mesh = cm
	cap.position = Vector3(0.0, 0.89, 0.0)
	var cap_mat := StandardMaterial3D.new()
	cap_mat.albedo_color = Color(0.22, 0.35, 0.62, 0.72)
	cap_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	cap.material_override = cap_mat
	_shooter_marker.add_child(cap)

	_body_arrow = _make_arrow(1.6, Color(1.0, 0.85, 0.15))
	_body_arrow.position = Vector3(0.0, 0.12, 0.0)
	_shooter_marker.add_child(_body_arrow)

	_aim_arrow = _make_arrow(2.2, Color(0.2, 0.95, 0.45))
	_aim_arrow.position = Vector3(0.0, 0.08, 0.0)
	_shooter_marker.add_child(_aim_arrow)
	add_child(_shooter_marker)

	# Moving runner marker (for dribble preset)
	_runner_marker = Node3D.new()
	var rcap := MeshInstance3D.new()
	rcap.mesh = cm
	rcap.position = Vector3(0.0, 0.89, 0.0)
	var rmat := StandardMaterial3D.new()
	rmat.albedo_color = Color(0.95, 0.75, 0.18, 0.85)
	rmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	rcap.material_override = rmat
	_runner_marker.add_child(rcap)
	_runner_marker.visible = false
	add_child(_runner_marker)

	# Target disc
	_target_marker = Node3D.new()
	var tm := MeshInstance3D.new()
	var tcyl := CylinderMesh.new()
	tcyl.top_radius = 0.55
	tcyl.bottom_radius = 0.55
	tcyl.height = 0.04
	tm.mesh = tcyl
	var tmat := StandardMaterial3D.new()
	tmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	tmat.albedo_color = Color(1.0, 0.9, 0.2, 0.8)
	tmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	tm.material_override = tmat
	_target_marker.add_child(tm)
	add_child(_target_marker)


func _make_arrow(length: float, col: Color) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(length, 0.04, 0.09)
	mi.mesh = box
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = col
	mi.material_override = mat
	# Offset geometry via child so rotation pivots at player center
	var pivot := MeshInstance3D.new()
	mi.position = Vector3(length * 0.5, 0.0, 0.0)
	pivot.add_child(mi)
	return pivot


static func _build_ribbon_mesh(points: PackedVector3Array, col: Color, half_w: float) -> ImmediateMesh:
	var im := ImmediateMesh.new()
	if points.size() < 2:
		return im
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = col
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED

	im.surface_begin(Mesh.PRIMITIVE_TRIANGLE_STRIP, mat)
	for i in range(points.size()):
		var p := _gpf_to_godot(points[i])
		var p_next := _gpf_to_godot(points[mini(i + 1, points.size() - 1)])
		var p_prev := _gpf_to_godot(points[maxi(i - 1, 0)])
		var fwd := (p_next - p_prev)
		if fwd.length_squared() < 1e-6:
			fwd = Vector3.RIGHT
		var side := fwd.normalized().cross(Vector3.UP)
		if side.length_squared() < 1e-4:
			side = Vector3.FORWARD
		side = side.normalized() * half_w
		im.surface_add_vertex(p - side)
		im.surface_add_vertex(p + side)
	im.surface_end()
	return im


# ---------------------------------------------------------------------------
# UI Construction
# ---------------------------------------------------------------------------

func _build_ui() -> void:
	var layer := CanvasLayer.new()
	add_child(layer)

	# Top-left Telemetry Comparison HUD
	_hud_panel = PanelContainer.new()
	_hud_panel.position = Vector2(14, 14)
	_hud_panel.custom_minimum_size = Vector2(540, 0)
	_hud_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.06, 0.08, 0.11, 0.86)))
	layer.add_child(_hud_panel)

	var hv := VBoxContainer.new()
	hv.add_theme_constant_override("separation", 6)
	_hud_panel.add_child(hv)

	_hud_title = Label.new()
	_hud_title.add_theme_font_size_override("font_size", 18)
	_hud_title.add_theme_color_override("font_color", Color(1.0, 0.96, 0.82))
	hv.add_child(_hud_title)

	_hud_desc = Label.new()
	_hud_desc.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hud_desc.add_theme_font_size_override("font_size", 12)
	_hud_desc.add_theme_color_override("font_color", Color(0.80, 0.84, 0.90))
	hv.add_child(_hud_desc)

	hv.add_child(HSeparator.new())

	_hud_gpf_lbl = Label.new()
	_hud_gpf_lbl.add_theme_font_size_override("font_size", 12)
	_hud_gpf_lbl.add_theme_color_override("font_color", Color(1.0, 0.56, 0.52))
	hv.add_child(_hud_gpf_lbl)

	hv.add_child(HSeparator.new())

	_hud_real_lbl = Label.new()
	_hud_real_lbl.add_theme_font_size_override("font_size", 12)
	_hud_real_lbl.add_theme_color_override("font_color", Color(0.45, 0.96, 1.0))
	hv.add_child(_hud_real_lbl)

	_hud_note_lbl = Label.new()
	_hud_note_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hud_note_lbl.add_theme_font_size_override("font_size", 12)
	_hud_note_lbl.add_theme_color_override("font_color", Color(1.0, 0.88, 0.35))
	hv.add_child(_hud_note_lbl)

	# Right-side Controls & Sliders Panel
	_ui_panel = PanelContainer.new()
	_ui_panel.anchor_left = 1.0
	_ui_panel.anchor_right = 1.0
	_ui_panel.anchor_top = 0.0
	_ui_panel.anchor_bottom = 1.0
	_ui_panel.offset_left = -385
	_ui_panel.offset_right = -12
	_ui_panel.offset_top = 12
	_ui_panel.offset_bottom = -12
	_ui_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.07, 0.09, 0.12, 0.90)))
	layer.add_child(_ui_panel)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_ui_panel.add_child(scroll)

	var vb := VBoxContainer.new()
	vb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vb.add_theme_constant_override("separation", 6)
	scroll.add_child(vb)

	var title := Label.new()
	title.text = "BALL PHYSICS SANDBOX LAB"
	title.add_theme_font_size_override("font_size", 15)
	title.add_theme_color_override("font_color", Color(0.5, 0.95, 1.0))
	vb.add_child(title)

	# Preset dropdown
	_preset_opt = OptionButton.new()
	for p in _presets:
		_preset_opt.add_item(str(p["name"]))
	_preset_opt.item_selected.connect(func(i: int): _select_preset(i))
	vb.add_child(_preset_opt)

	# Playback buttons
	var play_row := HBoxContainer.new()
	vb.add_child(play_row)
	_play_btn = Button.new()
	_play_btn.text = "Pause (Space)"
	_play_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_play_btn.pressed.connect(_toggle_play)
	play_row.add_child(_play_btn)

	var replay_btn := Button.new()
	replay_btn.text = "Replay (R)"
	replay_btn.pressed.connect(func():
		_time_s = 0.0
		_playing = true
		_play_btn.text = "Pause (Space)"
	)
	play_row.add_child(replay_btn)

	# Speed presets
	var spd_row := HBoxContainer.new()
	vb.add_child(spd_row)
	for sp_val: float in [0.25, 0.5, 1.0]:
		var b := Button.new()
		b.text = "%sx" % str(sp_val)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.pressed.connect(func(): _speed = sp_val)
		spd_row.add_child(b)

	# Timeline scrubber
	var t_row := HBoxContainer.new()
	vb.add_child(t_row)
	var t_lbl := Label.new()
	t_lbl.text = "Time"
	t_lbl.custom_minimum_size = Vector2(46, 0)
	t_row.add_child(t_lbl)
	_time_slider = HSlider.new()
	_time_slider.min_value = 0.0
	_time_slider.max_value = 3.0
	_time_slider.step = 0.01
	_time_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_time_slider.value_changed.connect(func(v: float):
		if _updating_ui:
			return
		_playing = false
		_play_btn.text = "Play (Space)"
		_time_s = v
		_time_val.text = "%.2fs" % v
	)
	t_row.add_child(_time_slider)
	_time_val = Label.new()
	_time_val.text = "0.00s"
	_time_val.custom_minimum_size = Vector2(46, 0)
	t_row.add_child(_time_val)

	# Visibility checkboxes
	var vis_row := HBoxContainer.new()
	vb.add_child(vis_row)
	_gpf_chk = CheckBox.new()
	_gpf_chk.text = "Current GPF (Red)"
	_gpf_chk.button_pressed = true
	_gpf_chk.toggled.connect(func(on: bool): _show_gpf = on; _apply_visibility())
	vis_row.add_child(_gpf_chk)

	_real_chk = CheckBox.new()
	_real_chk.text = "Realistic (Cyan)"
	_real_chk.button_pressed = true
	_real_chk.toggled.connect(func(on: bool): _show_real = on; _apply_visibility())
	vis_row.add_child(_real_chk)

	# Camera preset buttons
	var cam_row := HBoxContainer.new()
	vb.add_child(cam_row)
	var cam_names := ["1:Behind", "2:Side", "3:Top", "4:Goal"]
	for i in range(4):
		var cb := Button.new()
		cb.text = cam_names[i]
		cb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var idx := i + 1
		cb.pressed.connect(func(): _apply_camera_preset(idx))
		cam_row.add_child(cb)

	vb.add_child(HSeparator.new())
	_add_section_header(vb, "Scenario Input Overrides")
	_add_slider(vb, "charge", "Charge", 0.0, 1.0, 0.02, 0.5, true)
	_add_slider(vb, "turn_deg", "Body Turn (deg)", 0.0, 180.0, 5.0, 15.0, true)
	_add_slider(vb, "curl_input", "Curl Input (-1..1)", -1.0, 1.0, 0.05, 0.0, true)

	vb.add_child(HSeparator.new())
	_add_section_header(vb, "Realistic Physics Tuning (Cyan)")
	_add_slider(vb, "shot_speed_scale", "Speed Scale", 0.5, 1.5, 0.02, float(_params["shot_speed_scale"]), false)
	_add_slider(vb, "curl_spin_rad_s", "Curl Spin (rad/s)", 0.0, 140.0, 2.0, float(_params["curl_spin_rad_s"]), false)
	_add_slider(vb, "magnus_cl_max", "Magnus C_L max", 0.05, 0.55, 0.01, float(_params["magnus_cl_max"]), false)
	_add_slider(vb, "spin_decay", "Air Spin Decay /s", 0.0, 0.60, 0.02, float(_params["spin_decay"]), false)
	_add_slider(vb, "drag_high", "Air Drag k_D", 0.005, 0.030, 0.001, float(_params["drag_high"]), false)
	_add_slider(vb, "grass_quad_friction", "Grass Quad Fric", 0.000, 0.045, 0.001, float(_params["grass_quad_friction"]), false)
	_add_slider(vb, "grass_linear_friction", "Grass Lin (m/s^2)", 0.30, 2.50, 0.05, float(_params["grass_linear_friction"]), false)
	_add_slider(vb, "bounce", "Bounce Restit.", 0.30, 0.85, 0.02, float(_params["bounce"]), false)

	_dribble_adj_chk = CheckBox.new()
	_dribble_adj_chk.text = "Rescale Dribble Touch for Turf (Preset 9)"
	_dribble_adj_chk.button_pressed = true
	_dribble_adj_chk.toggled.connect(func(on: bool):
		_params["dribble_adjust"] = on
		_recompute_simulations()
	)
	vb.add_child(_dribble_adj_chk)

	var reset_btn := Button.new()
	reset_btn.text = "Reset Realistic Defaults"
	reset_btn.pressed.connect(func():
		_params = Sim.default_realistic_params()
		_updating_ui = true
		for k in _params:
			if _sliders.has(k):
				_set_slider_val(k, float(_params[k]))
		_dribble_adj_chk.button_pressed = true
		_updating_ui = false
		_recompute_simulations()
	)
	vb.add_child(reset_btn)

	var help := Label.new()
	help.text = "Orbit: Drag | Pan: Shift+Drag | Zoom: Wheel | Hide UI: H | Step: Left/Right"
	help.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	help.add_theme_font_size_override("font_size", 11)
	help.add_theme_color_override("font_color", Color(0.65, 0.70, 0.78))
	vb.add_child(help)


func _add_section_header(parent: VBoxContainer, text: String) -> void:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", 13)
	l.add_theme_color_override("font_color", Color(0.85, 0.90, 0.98))
	parent.add_child(l)


func _add_slider(parent: VBoxContainer, key: String, label_text: String, min_v: float, max_v: float, step_v: float, init_v: float, is_override: bool) -> void:
	var row := HBoxContainer.new()
	parent.add_child(row)
	var lbl := Label.new()
	lbl.text = label_text
	lbl.custom_minimum_size = Vector2(138, 0)
	lbl.add_theme_font_size_override("font_size", 12)
	row.add_child(lbl)

	var sl := HSlider.new()
	sl.min_value = min_v
	sl.max_value = max_v
	sl.step = step_v
	sl.value = init_v
	sl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(sl)

	var val_lbl := Label.new()
	val_lbl.custom_minimum_size = Vector2(46, 0)
	val_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	val_lbl.add_theme_font_size_override("font_size", 12)
	val_lbl.text = _fmt_num(init_v, step_v)
	row.add_child(val_lbl)

	_sliders[key] = sl
	_slider_labels[key] = {"label": val_lbl, "step": step_v}

	sl.value_changed.connect(func(v: float):
		val_lbl.text = _fmt_num(v, step_v)
		if _updating_ui:
			return
		if is_override:
			_overrides[key] = v
		else:
			_params[key] = v
		_recompute_simulations()
	)


func _set_slider_val(key: String, v: float) -> void:
	if not _sliders.has(key):
		return
	var sl: HSlider = _sliders[key]
	sl.value = v
	var info: Dictionary = _slider_labels[key]
	(info["label"] as Label).text = _fmt_num(v, float(info["step"]))


static func _fmt_num(v: float, step_v: float) -> String:
	if step_v >= 1.0:
		return "%.0f" % v
	if step_v >= 0.01:
		return "%.2f" % v
	return "%.3f" % v


func _toggle_play() -> void:
	_playing = not _playing
	if _play_btn != null:
		_play_btn.text = "Pause (Space)" if _playing else "Play (Space)"


func _sync_time_slider() -> void:
	if _time_slider == null:
		return
	_updating_ui = true
	_time_slider.value = _time_s
	_time_val.text = "%.2fs" % _time_s
	_updating_ui = false


static func _make_panel_style(bg: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg
	sb.corner_radius_top_left = 8
	sb.corner_radius_top_right = 8
	sb.corner_radius_bottom_left = 8
	sb.corner_radius_bottom_right = 8
	sb.content_margin_left = 10
	sb.content_margin_right = 10
	sb.content_margin_top = 8
	sb.content_margin_bottom = 8
	return sb
