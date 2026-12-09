extends SceneTree
# Headless check for the shared kit-preview diorama: one process-wide viewport and
# 22 bodies, the kit screen owns only 2D and points at that texture, the first
# render waits for the transition with a placeholder, and a kit change re-dresses
# and renders without rebuilding anything.

const FIXTURE := preload("res://tests/kit_select_fixture.gd")

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _frames(count: int) -> void:
	for i in count:
		await process_frame


func _run() -> void:
	# Prewarm bookkeeping: headless keeps the glb sources only, no 3D host.
	_check(not KitPreview3D.is_prewarmed(), "prewarm starts unset")
	var root_children := root.get_child_count()
	_check(not KitPreview3D.prewarm(root), "prewarm skips the 3D work in headless")
	_check(KitPreview3D.is_prewarmed(), "prewarm marks the process as warmed")
	await _frames(2)
	_check(root.get_child_count() == root_children, "prewarm leaves no nodes behind")
	_check(not KitPreview3D.prewarm(root), "prewarm is one-shot")
	_check(KitPreview3D._body_source != null, "prewarm keeps the body scene loaded")
	_check(KitPreview3D._ball_source != null, "prewarm keeps the ball scene loaded")
	_check(not KitPreview3D.NEUTRAL_KIT.is_empty(), "the prewarm kit is non-empty")
	var prewarm_material := KitTexture.material_for(KitPreview3D.NEUTRAL_KIT)
	_check(prewarm_material is ShaderMaterial and prewarm_material.shader != null,
		"the prewarm kit builds a kit ShaderMaterial, not a flat colour")

	# First use (the boot path in windowed) creates one shared host with all 22
	# bodies synchronously.
	var shared := KitPreview3D.shared_preview(root)
	_check(shared != null, "the shared preview is created on first use")
	var viewport := KitPreview3D.shared_viewport(root)
	_check(viewport != null and viewport.size == Vector2i(320, 240),
		"the shared viewport is 320x240")
	_check(viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"the shared viewport starts disabled (mode %d)"
		% viewport.render_target_update_mode)
	var shared_id := shared.get_instance_id()
	var actors := shared.get_node("Actors")
	_check(actors != null and actors.get_child_count() == 23,
		"the shared preview builds all 22 bodies and the ball")
	_check(KitPreview3D.shared_preview(root).get_instance_id() == shared_id,
		"the shared preview is one-shot")

	# The kit screen owns no 3D; it shows the shared viewport texture.
	var preview := KitPreview.new()
	preview.size = Vector2(410.0, 420.0)
	root.add_child(preview)
	preview.setup(FIXTURE.state_1p()["preview"])
	_check(preview.get_node_or_null("PreviewViewport") == null,
		"the screen owns no 3D viewport")
	_check(preview.get_node_or_null("Preview3D") == null,
		"the screen owns no 3D preview node")
	_check(preview.render_size() == Vector2i(320, 240),
		"render_size follows the shared viewport")
	var pitch: TextureRect = preview.get_node("Pitch")
	var placeholder: ColorRect = preview.get_node("PitchPlaceholder")
	_check(pitch.texture == viewport.get_texture(),
		"the screen shows the shared viewport texture")
	_check(preview.home_name_text() == "FC BARCELONA", "the home name is shown")
	_check(preview.away_name_text() == "REAL MADRID", "the away name is shown")
	_check(placeholder.visible and not pitch.visible,
		"the placeholder is shown before the first render")

	# The render window waits for UiTransition, like before.
	var transition := root.get_node_or_null("UiTransition")
	_check(transition != null, "UiTransition is available")
	if transition != null:
		transition.set("_busy", true)
	await _frames(5)
	_check(placeholder.visible and not pitch.visible,
		"the render waits for the transition")
	_check(viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"the shared viewport stays disabled while busy (mode %d)"
		% viewport.render_target_update_mode)
	if transition != null:
		transition.set("_busy", false)
	await _frames(1)
	_check(viewport.render_target_update_mode == SubViewport.UPDATE_ALWAYS,
		"the render starts after the transition (mode %d)"
		% viewport.render_target_update_mode)
	await _frames(4)
	_check(pitch.visible and not placeholder.visible,
		"the preview appears after the render window")
	_check(viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"the shared viewport freezes after the window (mode %d)"
		% viewport.render_target_update_mode)

	# A kit change re-dresses the same 22 bodies and requests one window.
	var changed: Dictionary = FIXTURE.state_2p()["preview"]
	changed["home"]["kit"] = FIXTURE.kit(1)
	preview.setup(changed)
	_check(str(shared.home_kit.get("id", "")) == "white",
		"a kit change re-dresses the shared preview")
	_check(shared.get_instance_id() == shared_id, "a kit change reuses the shared preview")
	_check(shared.get_node("Actors").get_child_count() == 23,
		"a kit change does not rebuild the bodies")
	_check(viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"a kit change defers the render (mode %d)"
		% viewport.render_target_update_mode)
	await _frames(1)
	_check(viewport.render_target_update_mode == SubViewport.UPDATE_ALWAYS,
		"a kit change requests a render pass (mode %d)"
		% viewport.render_target_update_mode)
	await _frames(4)
	_check(viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"the render window closes again (mode %d)"
		% viewport.render_target_update_mode)

	# Freeing the screen must not destroy the shared host, and must stop any
	# render window it opened.
	preview.queue_free()
	await _frames(2)
	_check(KitPreview3D.shared_preview(root).get_instance_id() == shared_id,
		"freeing the screen keeps the shared preview")
	_check(viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"freeing the screen stops the render")
	var second := KitPreview.new()
	second.size = Vector2(410.0, 420.0)
	root.add_child(second)
	second.setup(FIXTURE.state_1p()["preview"])
	_check(KitPreview3D.shared_viewport(second) == viewport,
		"a second screen reuses the shared viewport")
	_check(KitPreview3D.shared_preview(second).get_instance_id() == shared_id,
		"a second screen reuses the shared preview")
	_check(second.get_node_or_null("PreviewViewport") == null
		and second.get_node_or_null("Preview3D") == null,
		"the second screen owns no 3D nodes")
	await _frames(1)
	_check(viewport.render_target_update_mode == SubViewport.UPDATE_ALWAYS,
		"the second screen starts its render window (mode %d)"
		% viewport.render_target_update_mode)
	second.queue_free()
	await _frames(2)
	_check(viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"freeing a screen mid-window stops the render (mode %d)"
		% viewport.render_target_update_mode)

	# setup() before the screen enters the tree must not leave a dead placeholder:
	# _ready retries the shared host acquisition.
	var late := KitPreview.new()
	late.size = Vector2(410.0, 420.0)
	late.setup(FIXTURE.state_1p()["preview"])
	root.add_child(late)
	_check(late.render_size() == Vector2i(320, 240),
		"a pre-tree setup still resolves the shared viewport")
	var late_pitch: TextureRect = late.get_node("Pitch")
	_check(late_pitch.texture != null, "a pre-tree setup attaches the shared texture")
	late.queue_free()
	await _frames(2)

	_finish()


func _finish() -> void:
	if failures.is_empty():
		print("CHECK PASS: kit preview")
		quit(0)
	else:
		for failure in failures:
			print("CHECK FAIL: ", failure)
		quit(1)
