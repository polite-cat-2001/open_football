extends SceneTree
# Windowed screenshot book for the career tournament screen: the league table
# with its zones, the cup bracket, the continental table/groups and the
# super-cup match. Uses the real career hub so the card sits on the real stage.
#
# Run:  godot --path . -s res://tests/capture_tournament_screen.gd
# Out:  <career data root>/.scratch/ui_shots/tournament_<club>_<id>_1920x1080.png

const HUB_SCENE := "res://scenes/career_hub.tscn"
const OUT_DIR := "C:/Users/Egor/Desktop/projects/open_football_career/.scratch/ui_shots"
const SIZE := Vector2i(1920, 1080)


func _init() -> void:
	call_deferred("_run")


func _frames(count: int) -> void:
	for index in count:
		await process_frame


func _run() -> void:
	DirAccess.make_dir_recursive_absolute(OUT_DIR)
	root.mode = Window.MODE_WINDOWED
	root.size = Vector2i(960, 540)
	await _frames(2)
	var catalog := TeamCatalog.new()
	if not catalog.load_data_root():
		push_error("capture_tournament_screen: " + catalog.error)
		quit(1)
		return
	var teams: Array = catalog.all_teams_for_league("ES1")
	if teams.is_empty():
		push_error("capture_tournament_screen: no La Liga")
		quit(1)
		return
	var club_id := int(str((teams[0] as Dictionary).get("id", "0")))
	var career := CareerFactory.create(catalog, club_id, "Screen Manager", 189, 31,
		"simulated")
	if career == null:
		push_error("capture_tournament_screen: " + CareerFactory.last_error)
		quit(1)
		return
	var opponent := "418"
	(career.data["competitions"] as Array).append({
		"id": "TESTSUPER", "kind": "super_cup", "label": "Test Super Cup",
		"country": "Spain", "entrants": [career.club_id, opponent],
		"rounds": [{"name": "final", "legs": 1}], "winner": null,
		"runner_up": null, "tiebreak": {}, "dates": ["2026-08-10"],
	})
	(career.schedule as Array).append({
		"id": "TESTSUPER:final:00:0", "round": 99, "date": "2026-08-10",
		"home": career.club_id, "away": opponent, "tie": "final:00", "leg": 0,
		"group": -1, "stage": "TESTSUPER", "stage_round": 1,
		"competition": "TESTSUPER",
	})
	await _capture_career(catalog, career,
		["league", "continental", "cup", "super_cup"])
	var conf_career := CareerFactory.create(catalog, 333, "Screen Conf", 189, 32)
	if conf_career != null:
		await _capture_career(catalog, conf_career, ["continental", "cup"])
	CareerSaveStore.root_override = ""
	CareerSession.clear()
	quit(0)


func _capture_career(catalog: TeamCatalog, career: Career,
		kinds: Array) -> void:
	CareerSession.career = career
	CareerSession.catalog = catalog
	CareerSaveStore.root_override = "user://tournament_screen_capture_%d" \
		% Time.get_ticks_usec()
	CareerSession.store = CareerSaveStore.new(CareerSaveStore.root_override)
	var viewport := SubViewport.new()
	viewport.size = SIZE
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(viewport)
	var host := Control.new()
	host.theme = UiTheme.load_or_build()
	viewport.add_child(host)
	host.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var hub: Control = (load(HUB_SCENE) as PackedScene).instantiate()
	host.add_child(hub)
	await _frames(10)
	hub.call("_open_overlay")
	await _frames(30)
	var overlay = hub.get_node("Design/Overlay")
	var competitions: Array = overlay.get("_model").get("competitions", [])
	for kind in kinds:
		var index := -1
		for item in range(competitions.size()):
			if str((competitions[item] as Dictionary).get("kind", "")) == kind:
				index = item
				break
		if index < 0:
			continue
		overlay.set("_index", index)
		overlay.call("render")
		var scroll = overlay.get("_scroll")
		if scroll != null:
			scroll.scroll_vertical = 0
		overlay.call("_scroll_to_own")
		await _frames(8)
		await _capture(viewport, "tournament_%s_%s" % [career.club_id,
			overlay.current_id()])
	viewport.queue_free()
	CareerSession.clear()


func _capture(viewport: SubViewport, name: String) -> void:
	await RenderingServer.frame_post_draw
	var path := "%s/%s_%dx%d.png" % [OUT_DIR, name, SIZE.x, SIZE.y]
	var image := viewport.get_texture().get_image()
	if image == null:
		push_error("capture_tournament_screen: no image for " + path)
		return
	image.save_png(path)
	print("saved ", path)
