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
	var cup_rounds := 2
	for arg in OS.get_cmdline_user_args():
		if str(arg).begins_with("cup:"):
			cup_rounds = int(str(arg).substr(4))
	_play_cup(career, catalog, cup_rounds)
	await _capture_career(catalog, career,
		["league", "continental", "cup", "super_cup"])
	var conf_career := CareerFactory.create(catalog, 333, "Screen Conf", 189, 32)
	if conf_career != null:
		await _capture_career(catalog, conf_career, ["continental", "cup"])
	CareerSaveStore.root_override = ""
	CareerSession.clear()
	quit(0)


func _final_y(overlay) -> float:
	# The last column holds exactly one card: the final.
	var body = overlay.get("_body")
	var best_x := -1.0
	var best_y := -1.0
	for child in body.get_children():
		if not (child is Panel):
			continue
		var panel: Panel = child
		if panel.size.x < 100.0:
			continue
		if panel.position.x > best_x:
			best_x = panel.position.x
			best_y = panel.position.y
	return best_y


func _play_cup(career: Career, catalog: TeamCatalog, rounds: int) -> void:
	# Two played rounds give the screenshot a mix of results and future ties.
	if not (career.data.get("results") is Dictionary):
		career.data["results"] = {}
	var strengths := {}
	for value in catalog.all_teams_for_league("ES1"):
		var id := str((value as Dictionary).get("id", ""))
		strengths[id] = float(
			catalog.load_team_rating(int(id)).get("average", 55.0))
	for step in range(rounds):
		for value in career.schedule:
			var fixture: Dictionary = value
			if str(fixture.get("competition", "")) != "CDR":
				continue
			var fixture_id := str(fixture.get("id", ""))
			if career.data["results"].has(fixture_id):
				continue
			career.data["results"][fixture_id] = CareerSeason.simulate(
				career.seed, fixture, strengths)
		CareerCompetitions.ensure(career)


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
		if kind == "league":
			var table_scroll = overlay.get("_scroll")
			if table_scroll != null:
				table_scroll.scroll_vertical = 100000
				await _frames(4)
				await _capture(viewport, "tournament_%s_%s_bottom" % [career.club_id,
					overlay.current_id()])
		if str(overlay.current_section().get("view", "")) == "bracket":
			var top_scroll = overlay.get("_scroll")
			if top_scroll != null:
				top_scroll.scroll_vertical = 0
				await _frames(4)
				await _capture(viewport, "tournament_%s_%s_top" % [career.club_id,
					overlay.current_id()])
			var final_scroll = overlay.get("_scroll")
			var final_y := _final_y(overlay)
			if final_scroll != null and final_y >= 0.0:
				final_scroll.scroll_vertical = maxi(0,
					int(final_y - final_scroll.size.y * 0.5))
				await _frames(4)
				await _capture(viewport, "tournament_%s_%s_final" % [career.club_id,
					overlay.current_id()])
			var bottom_scroll = overlay.get("_scroll")
			if bottom_scroll != null:
				bottom_scroll.scroll_vertical = 100000
				await _frames(4)
				await _capture(viewport, "tournament_%s_%s_bottom" % [career.club_id,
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
