extends SceneTree
# Headless check for the presentation roster sync used after a substitution:
# the outgoing player's body/nameplate is dropped, the substitute gets a new
# body with his own nameplate.
#
# Run:  godot --headless --path . -s res://tests/check_gpf_actor_roster.gd

var failures: Array[String] = []


class FakeRuntime:
	extends Node

	func get_player_pose(_player_id: int) -> Dictionary:
		return {}


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _run() -> void:
	var actors := GpfActors.new()
	get_root().add_child(actors)
	actors.setup(FakeRuntime.new())
	var roster: Array = [
		{"id": 58, "team": 0, "role": "player", "name": "Moreno"},
		{"id": 59, "team": 0, "role": "player", "name": "Echeverría"},
	]
	actors.spawn(roster)
	await process_frame
	_check(actors.actor_bodies.has(58) and actors.actor_bodies.has(59), "starter bodies spawn")
	var starter_label := actors.player_labels[58] as Label
	_check(starter_label != null and starter_label.text == "Moreno", "the starter nameplate is built")

	# 2D projection check using the slice's raw-C++ -> world basis: camera at
	# (0, 12, 24) looking at the origin sees a player at raw (0, 0, 0) and hides
	# one at raw (0, 40, 0) -> world (0, 2.25, 40) behind the camera.
	actors.transform = Transform3D(
		Basis(Vector3(-1.0, 0.0, 0.0), Vector3(0.0, 0.0, 1.0), Vector3(0.0, 1.0, 0.0)),
		Vector3.ZERO
	)
	var camera := Camera3D.new()
	camera.position = Vector3(0.0, 12.0, 24.0)
	get_root().add_child(camera)
	camera.look_at(Vector3.ZERO, Vector3.UP)
	camera.current = true
	actors.apply_pose(58, {"pos": Vector3.ZERO, "bones": []})
	actors.apply_pose(59, {"pos": Vector3(0.0, 40.0, 0.0), "bones": []})
	actors.set_controlled(58)
	actors.update_labels(camera)
	_check(starter_label.visible and starter_label.z_index == 1,
		"in-frame controlled nameplate projects into 2D on top")
	_check(not (actors.player_labels[59] as Label).visible,
		"behind-camera nameplate stays hidden")
	actors.set_labels_visible(false)
	_check(not starter_label.visible, "set_labels_visible(false) hides 2D nameplates")
	actors.set_labels_visible(true)
	_check(starter_label.visible, "set_labels_visible(true) restores 2D nameplates")
	_check(starter_label.get_theme_font_size("font_size") == GpfActors.NAMEPLATE_FONT_SIZE,
		"open-play nameplates use the compact font size")
	actors.update_labels(camera, true)
	_check(starter_label.get_theme_font_size("font_size") == GpfActors.NAMEPLATE_FONT_SIZE_SET_PIECE,
		"close set pieces switch nameplates to the larger font size")
	actors.update_labels(camera, false)
	_check(starter_label.get_theme_font_size("font_size") == GpfActors.NAMEPLATE_FONT_SIZE,
		"leaving a set piece restores the compact font size")

	var substituted: Array = [
		{"id": 59, "team": 0, "role": "player", "name": "Echeverría"},
		{"id": 78, "team": 0, "role": "player", "name": "Fierro"},
	]
	actors.sync_roster(substituted)
	await process_frame
	_check(not actors.actor_bodies.has(58), "the outgoing player's body is dropped")
	_check(not actors.player_labels.has(58), "the outgoing player's nameplate is dropped")
	_check(not is_instance_valid(starter_label), "the outgoing 2D nameplate node is freed")
	_check(actors.actor_bodies.has(78), "the substitute gets a body")
	_check((actors.player_labels[78] as Label).text == "Fierro", "the substitute nameplate is built")
	_check(actors.actors.size() == 2, "the presented roster stays in sync")

	camera.queue_free()
	actors.queue_free()
	print("== check_gpf_actor_roster: ", "PASS" if failures.is_empty() else "FAIL", " ==")
	quit(0 if failures.is_empty() else 1)
