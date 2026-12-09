extends SceneTree
# Windowed screenshots for the ticket-11 shootout order overlay: one list (1P)
# and the parallel 2P screen, at 1920x1080 and 1280x720.
# Run:  godot --path . -s res://tests/capture_shootout_order_shot.gd

const OUT_DIR := "C:/Users/Egor/Desktop/projects/open_football/.scratch/ui_shots"
const STATES := [19, 20, 21]

var saved := 0


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	root.mode = Window.MODE_WINDOWED
	root.position = Vector2i(40, 40)
	await _shot(Vector2i(1920, 1080))
	await _shot(Vector2i(1280, 720))
	await _shot(Vector2i(800, 500))
	print("captured ", saved, " shootout order screenshots")
	quit(0)


func _shot(size: Vector2i) -> void:
	root.size = size
	await _frames(2)
	var lab: Control = load("res://scenes/ui_lab.tscn").instantiate()
	root.add_child(lab)
	await _frames(2)
	for state in STATES:
		lab.call("set_state", state)
		await create_timer(0.5).timeout
		await RenderingServer.frame_post_draw
		var image := root.get_texture().get_image()
		var slug := String(lab.call("state_name")).to_lower().replace(" ", "_")
		var path := "%s/ui_lab_%s_%dx%d.png" % [OUT_DIR, slug, size.x, size.y]
		if image.save_png(path) == OK:
			saved += 1
			print("  ", path)
		else:
			push_error("failed to save " + path)
	lab.queue_free()
	await _frames(2)


func _frames(count: int) -> void:
	for i in count:
		await process_frame
