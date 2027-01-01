extends Node

# Menu click layer (Kenney "UI Audio", CC0). Match sounds come from the original
# runtime through OpenAL; these few UI sounds are Godot's and follow the master
# volume bus. The original game had no menu sounds at all.

const VOLUME_DB := -10.0
const VOICES := 4

const NAV := preload("res://assets/ui/sfx/nav.ogg")
const CONFIRM := preload("res://assets/ui/sfx/confirm.ogg")
const BACK := preload("res://assets/ui/sfx/back.ogg")
const OPEN := preload("res://assets/ui/sfx/open.ogg")
const CLOSE := preload("res://assets/ui/sfx/close.ogg")

var _players: Array[AudioStreamPlayer] = []
var _next := 0


func _ready() -> void:
	# Headless tests have no device and must stay silent.
	if DisplayServer.get_name() == "headless":
		return
	for _i in VOICES:
		var player := AudioStreamPlayer.new()
		player.volume_db = VOLUME_DB
		add_child(player)
		_players.append(player)
	UiNav.moved.connect(func(_direction: Vector2i) -> void: _play(NAV))
	UiNav.confirmed.connect(func() -> void: _play(CONFIRM))
	UiNav.cancelled.connect(func() -> void: _play(BACK))
	UiNav.tab_previous.connect(func() -> void: _play(NAV))
	UiNav.tab_next.connect(func() -> void: _play(NAV))
	UiTransition.out_started.connect(func() -> void: _play(CLOSE))
	UiTransition.in_started.connect(func() -> void: _play(OPEN))


func play_nav() -> void:
	_play(NAV)


func play_confirm() -> void:
	_play(CONFIRM)


func play_back() -> void:
	_play(BACK)


func _play(stream: AudioStream) -> void:
	if _players.is_empty():
		return
	var player := _players[_next]
	_next = (_next + 1) % _players.size()
	# Navigation is a tick, not a click: keep it under the confirm/back layer.
	player.volume_db = VOLUME_DB - 6.0 if stream == NAV else VOLUME_DB
	player.stream = stream
	player.play()
