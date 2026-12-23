class_name CareerSession
extends RefCounted
# In-process handoff between the career entry screens and the hub. Scenes are
# replaced, so the loaded career rides here instead of in scene properties.

static var career: Career = null
static var catalog: TeamCatalog = null
static var store: CareerSaveStore = null
static var pending_match: Dictionary = {}
static var post_match_result: Dictionary = {}
static var options_dirty: bool = false
static var return_focus_tile: String = ""


static func clear_pending_match() -> void:
	pending_match = {}


static func clear() -> void:
	career = null
	catalog = null
	store = null
	pending_match = {}
	post_match_result = {}
	options_dirty = false
	return_focus_tile = ""
