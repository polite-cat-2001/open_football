extends SceneTree
# Headless check for the in-match scoreboard (ticket 07): score/clock/phase come
# from the snapshot, crests from the match package, and the broadcast chrome
# stays up in replay and the shootout but hides on pause and the half-time break.
#
# Run:  godot --headless --path . -s res://tests/check_gpf_scoreboard.gd

const GpfHudScript := preload("res://scripts/match/gpf_hud.gd")

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _snapshot() -> Dictionary:
	return {
		"match_duration": 1.0,
		"score0": 2,
		"score1": 1,
		"match_time_ms": 2723000,
		"match_phase": 2,
	}


func _run() -> void:
	var hud: GpfHud = GpfHudScript.new()
	get_root().add_child(hud)
	hud.setup(null)
	hud.set_match_package({
		"home": {
			"database_id": 3,
			"short_name": "UNAM Pumas",
			"logo_url": "databases/default/images_teams/3.png",
			"color1": Vector3(0.2, 0.3, 0.9),
		},
		"away": {
			"database_id": 8,
			"short_name": "Atlas Guadalajara",
			"logo_url": "databases/default/images_teams/8.png",
			"color1": Vector3(0.9, 0.2, 0.2),
		},
	})
	hud.apply_snapshot(_snapshot(), 7, 22, false, "Afternoon")
	await process_frame

	var board := hud.get("scoreboard") as MatchScoreboard
	_check(board != null, "the HUD builds a scoreboard control")
	_check(board.score0 == 2 and board.score1 == 1, "the score comes from the snapshot")
	_check(board.clock_text == "45:23", "the clock comes from the snapshot")
	_check(board.home_crest != null and board.away_crest != null,
		"both crests come from the match package")
	_check(board.home_crest != null and board.home_crest.get_image().has_mipmaps(),
		"crests are mipmapped so the 180 px originals stay clean at 30 px")
	_check(board.home_code == "UNA" and board.away_code == "ATL",
		"the scoreboard shows a three-letter team code")
	_check(board.team_outer_edge_x(0) < board.team_outer_edge_x(1),
		"the home and away blocks sit on opposite sides")
	_check(board.visible, "the scoreboard is up in open play")

	# Red cards hang below the plate and push the dev legend down.
	var cards := _snapshot()
	cards["red_cards0"] = 1
	cards["red_cards1"] = 2
	hud.apply_snapshot(cards, 7, 22, false, "Afternoon")
	var legend := hud.get("hud") as Label
	_check(board.size.y == MatchScoreboard.PLATE_H + MatchScoreboard.CARD_STRIP,
		"the scoreboard grows a strip for red cards")
	_check(legend != null and legend.position.y == 64.0 + MatchScoreboard.CARD_STRIP,
		"the dev legend moves below the red-card strip")
	hud.apply_snapshot(_snapshot(), 7, 22, false, "Afternoon")
	_check(board.size.y == MatchScoreboard.PLATE_H,
		"the red-card strip disappears without cards")
	_check(legend != null and legend.position.y == 64.0,
		"the legend returns under the bare scoreboard")

	var paused := _snapshot()
	paused["paused"] = true
	hud.apply_snapshot(paused, 7, 22, false, "Afternoon")
	_check(not board.visible, "the scoreboard hides on pause")

	var on_break := _snapshot()
	on_break["phase_break"] = true
	hud.apply_snapshot(on_break, 7, 22, false, "Afternoon")
	_check(not board.visible, "the scoreboard hides on the half-time break")

	hud.apply_snapshot(_snapshot(), 7, 22, false, "Afternoon")
	hud.set_replay_mode(true)
	hud.apply_snapshot(_snapshot(), 7, 22, false, "Afternoon")
	_check(board.visible, "the scoreboard stays up in replay")
	hud.set_replay_mode(false)

	var shootout := _snapshot()
	shootout["shootout_active"] = true
	hud.apply_snapshot(shootout, 7, 22, false, "Afternoon")
	_check(board.visible, "the scoreboard stays up in the shootout")

	var tv := hud.get("tv_logo") as TextureRect
	_check(tv != null and tv.texture != null and tv.anchor_left == 1.0
		and tv.anchor_right == 1.0 and tv.offset_right < 0.0,
		"the PDTV logo sits in the top-right corner")

	_check_unified_package_crests(hud, board)
	_check_staged_overlay_package()

	if failures.is_empty():
		print("CHECK PASS: match scoreboard")
		quit(0)
	else:
		for failure in failures:
			print("CHECK FAIL: ", failure)
		quit(1)


func _check_unified_package_crests(hud: GpfHud, board: MatchScoreboard) -> void:
	var catalog := TeamCatalog.new()
	if not catalog.load_data_root():
		_check(false, "unified catalog loads for crest check: " + catalog.error)
		return
	var package := MatchPackage.new().build_from_ids(catalog, 131, 418)
	_check(not package.is_empty(), "real match package builds for Barcelona vs Real Madrid")
	if package.is_empty():
		return
	var home_row := catalog.team_by_id(131)
	var away_row := catalog.team_by_id(418)
	var home_path := str(home_row.get("career_logo", "")).trim_prefix("/")
	var away_path := str(away_row.get("career_logo", "")).trim_prefix("/")
	var expected_home := UiAssets.load_texture_mipmapped(home_path)
	var expected_away := UiAssets.load_texture_mipmapped(away_path)
	_check(expected_home != null and expected_away != null,
		"unified data root ships Barcelona and Real Madrid emblems")
	hud.set_match_package(package)
	_check(board.home_crest == expected_home,
		"in-match scoreboard uses unified career_logo emblem for home club")
	_check(board.away_crest == expected_away,
		"in-match scoreboard uses unified career_logo emblem for away club")
	var sub_stack := hud.get("substitution_stack") as SubstitutionStack
	_check(sub_stack != null and sub_stack.get("_home_crest") == expected_home
		and sub_stack.get("_away_crest") == expected_away,
		"substitution stack uses the same unified club emblems")
	var nat_id := catalog.national_league_id()
	if not nat_id.is_empty():
		var nationals := catalog.teams_for_league(nat_id)
		if not nationals.is_empty():
			var nat_team: Dictionary = nationals[0]
			var nat_pkg := MatchPackage.new().build_from_ids(
				catalog, int(nat_team["id"]), 418)
			if not nat_pkg.is_empty():
				var nat_crest := UiAssets.package_crest(nat_pkg["home"])
				_check(nat_crest != null and nat_crest.get_image().has_mipmaps(),
					"national team package crest resolves through unified flag/logo lookup")


func _check_staged_overlay_package() -> void:
	# gpf_slice stages HUD setup across frames: setup_core -> set_match_package
	# -> build_overlays. Overlays built after set_match_package must still get
	# the teams and crests (kickoff banner and substitution stack).
	var catalog := TeamCatalog.new()
	if not catalog.load_data_root():
		_check(false, "catalog loads for staged HUD check: " + catalog.error)
		return
	var package := MatchPackage.new().build_from_ids(catalog, 131, 418)
	if package.is_empty():
		_check(false, "package builds for staged HUD check")
		return
	var staged: GpfHud = GpfHudScript.new()
	get_root().add_child(staged)
	staged.setup_core(null)
	staged.set_match_package(package)
	staged.build_overlays()
	var kickoff := staged.get("kickoff_banner") as KickoffBanner
	_check(kickoff != null and str(kickoff.home.get("name", "")) == "FC Barcelona"
		and str(kickoff.away.get("name", "")) == "Real Madrid",
		"staged kickoff banner carries both team names after build_overlays")
	_check(kickoff != null and UiAssets.package_crest(kickoff.home) != null
		and UiAssets.package_crest(kickoff.away) != null,
		"staged kickoff banner resolves both team crests after build_overlays")
	var sub_stack := staged.get("substitution_stack") as SubstitutionStack
	_check(sub_stack != null and sub_stack.get("_home_crest") != null
		and sub_stack.get("_away_crest") != null,
		"staged substitution stack carries both crests after build_overlays")
	staged.queue_free()
