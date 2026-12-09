extends SceneTree
# Headless check for the shell music plumbing: the shuffled playlist cursor,
# the file-name title rule and the autoload/pill wiring. Actual audio output is
# a human check (headless never starts the player).

const MUSIC_SCRIPT := preload("res://scripts/ui/ui_music.gd")

var failures: Array[String] = []


func _init() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if condition:
		print("  ok: ", message)
	else:
		failures.append(message)
		print("  FAIL: ", message)


func _run() -> void:
	print("== check_ui_music ==")

	# One pass contains every track exactly once; the seam never repeats.
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261209
	var order := MusicOrder.new()
	order.reset(5, rng)
	var seen := {}
	for index in order.order:
		seen[index] = true
	_check(order.order.size() == 5 and seen.size() == 5,
		"a shuffled pass contains every track once")
	var last := -1
	for i in 30:
		var index := order.advance(5, rng)
		_check(index >= 0 and index < 5, "the cursor stays inside the playlist")
		_check(index != last, "the next track is never the current one")
		last = index

	order.reset(1, rng)
	for i in 3:
		_check(order.advance(1, rng) == 0, "a single track repeats itself")

	_check(MUSIC_SCRIPT.display_name(
		"res://assets/music/Blur_-_Song_2_28555278.mp3") == "Blur — Song 2",
		"underscore names split into artist — title and drop the download id")
	_check(MUSIC_SCRIPT.display_name(
		"res://assets/music/Gorillaz feat Jamie Hewlett, Damon Albarn - 19-2000 (hitmos.fm).mp3")
		== "Gorillaz feat Jamie Hewlett, Damon Albarn — 19-2000",
		"site tags are stripped from a spaced name")
	_check(MUSIC_SCRIPT.display_name("res://assets/music/Plain Title.mp3")
		== "Plain Title", "a name without a separator stays as-is")

	var music = root.get_node_or_null("UiMusic")
	_check(music != null, "UiMusic is an autoload")
	if music != null:
		_check(music.has_tracks() == (music.track_count() > 0),
			"has_tracks follows the scan")
		_check(music.current_title() is String,
			"current_title is safe with an empty or headless playlist")
		_check(music.get("_pill") != null and music.get("_pill_label") != null,
			"the now-playing pill is built")
		music.set_volume(0.25)
		_check(absf(float(music.get("_volume")) - 0.25) < 0.001,
			"set_volume updates the player offset")
		music.block_shortcuts(self)
		_check(not music.shortcuts_enabled(),
			"the next-track shortcut can be blocked")
		music.unblock_shortcuts(self)
		_check(music.shortcuts_enabled(),
			"the next-track shortcut can be unblocked")
		music.set_match_active(true)
		music.set_match_active(false)
		# Long titles must stay a pill, not grow across the screen.
		music.set("_tracks", [{"title": "A Very Long Artist Name - A Very Long Track Title"}])
		music.set("_current", 0)
		music.call("_show_pill", 0)
		var pill = music.get("_pill")
		_check(pill.visible and pill.size.x <= 560.0,
			"the now-playing pill clamps a long title")
		_check(str(music.get("_pill_hint_label").text) == "N",
			"the pill shows the keyboard switch key for the keyboard")
		var nav = root.get_node_or_null("UiNav")
		if nav != null:
			nav.device_changed.emit(true)
			_check(str(music.get("_pill_hint_label").text) == "Y",
				"the pill switches to Y after gamepad input")
			nav.device_changed.emit(false)
			_check(str(music.get("_pill_hint_label").text) == "N",
				"the pill switches back to N after keyboard/mouse input")
		music.call("_hide_pill_now")

	print("== check_ui_music: ", "PASS" if failures.is_empty() else "FAIL",
		" (", failures.size(), " failures) ==")
	quit(0 if failures.is_empty() else 1)
