class_name CareerWarmup
extends Node
# GDScript compiles a screen the first time it is loaded, and the career screens
# depend on each other, so the first entry used to compile ~1-2 s of code on the
# click that opened the hub (debug builds are slowest). This node loads the list
# one script per frame while the player reads the screen he is already on, so the
# compile cost is paid out of sight. `load()` is idempotent, so screens may start
# their own warm-up without coordinating.

const ENTRY: Array[String] = [
	"res://scripts/ui/career_hub.gd",
	"res://scripts/ui/career_new.gd",
	"res://scripts/ui/career_load.gd",
	"res://scripts/ui/career_squad_view.gd",
	"res://scripts/ui/career_transfers_view.gd",
]
const TRANSFERS: Array[String] = [
	"res://scripts/ui/career_transfer_hub.gd",
	"res://scripts/ui/career_transfer_filters.gd",
	"res://scripts/ui/career_transfer_results.gd",
	"res://scripts/ui/career_transfer_centre.gd",
	"res://scripts/ui/career_transfer_offer.gd",
	"res://scripts/ui/career_transfer_contract.gd",
	"res://scripts/ui/career_transfer_history.gd",
	"res://scripts/ui/career_scouting_view.gd",
	"res://scripts/ui/career_player_actions.gd",
	"res://scripts/ui/career_scout_picker.gd",
	"res://scripts/ui/career_amount_modal.gd",
	"res://scripts/ui/career_match_overlay.gd",
	"res://scripts/ui/career_negotiation.gd",
	"res://scripts/ui/career_shirt_number.gd",
	"res://scripts/ui/career_release.gd",
]

const INBOX: Array[String] = [
	"res://scripts/ui/career_inbox_view.gd",
	"res://scripts/ui/career_tournament_view.gd",
]
const OFFICE: Array[String] = [
	"res://scripts/ui/career_office_view.gd",
	"res://scripts/ui/career_finances_view.gd",
	"res://scripts/ui/career_board_view.gd",
	"res://scripts/ui/career_summary_view.gd",
	"res://scripts/ui/career_jobs_view.gd",
	"res://scripts/ui/career_youth_roster_view.gd",
	"res://scripts/ui/career_youth_scouts_view.gd",
	"res://scripts/ui/career_academy_view.gd",
]
const SEASON: Array[String] = [
	"res://scripts/ui/career_season_view.gd",
	"res://scripts/ui/career_calendar_view.gd",
	"res://scripts/ui/career_fixtures_view.gd",
	"res://scripts/ui/career_team_stats_view.gd",
	"res://scripts/ui/career_player_stats_view.gd",
	"res://scripts/ui/career_other_leagues_view.gd",
	"res://scripts/ui/career_match_report_modal.gd",
]
const SHELL: Array[String] = [
	"res://scripts/ui/career_start.gd",
	"res://scripts/ui/controller_select.gd",
	"res://scripts/ui/team_select.gd",
	"res://scripts/ui/kit_select.gd",
	"res://scripts/ui/prematch.gd",
	"res://scripts/match/gpf_game_plan.gd",
	"res://scripts/ui/settings_screen.gd",
	"res://scripts/ui/network_menu.gd",
]
const ALL: Array[String] = [
	# ENTRY (5)
	"res://scripts/ui/career_hub.gd",
	"res://scripts/ui/career_new.gd",
	"res://scripts/ui/career_load.gd",
	"res://scripts/ui/career_squad_view.gd",
	"res://scripts/ui/career_transfers_view.gd",
	# TRANSFERS (15)
	"res://scripts/ui/career_transfer_hub.gd",
	"res://scripts/ui/career_transfer_filters.gd",
	"res://scripts/ui/career_transfer_results.gd",
	"res://scripts/ui/career_transfer_centre.gd",
	"res://scripts/ui/career_transfer_offer.gd",
	"res://scripts/ui/career_transfer_contract.gd",
	"res://scripts/ui/career_transfer_history.gd",
	"res://scripts/ui/career_scouting_view.gd",
	"res://scripts/ui/career_player_actions.gd",
	"res://scripts/ui/career_scout_picker.gd",
	"res://scripts/ui/career_amount_modal.gd",
	"res://scripts/ui/career_match_overlay.gd",
	"res://scripts/ui/career_negotiation.gd",
	"res://scripts/ui/career_shirt_number.gd",
	"res://scripts/ui/career_release.gd",
	# INBOX (2)
	"res://scripts/ui/career_inbox_view.gd",
	"res://scripts/ui/career_tournament_view.gd",
	# OFFICE (8)
	"res://scripts/ui/career_office_view.gd",
	"res://scripts/ui/career_finances_view.gd",
	"res://scripts/ui/career_board_view.gd",
	"res://scripts/ui/career_summary_view.gd",
	"res://scripts/ui/career_jobs_view.gd",
	"res://scripts/ui/career_youth_roster_view.gd",
	"res://scripts/ui/career_youth_scouts_view.gd",
	"res://scripts/ui/career_academy_view.gd",
	# SEASON (7)
	"res://scripts/ui/career_season_view.gd",
	"res://scripts/ui/career_calendar_view.gd",
	"res://scripts/ui/career_fixtures_view.gd",
	"res://scripts/ui/career_team_stats_view.gd",
	"res://scripts/ui/career_player_stats_view.gd",
	"res://scripts/ui/career_other_leagues_view.gd",
	"res://scripts/ui/career_match_report_modal.gd",
	# SHELL (8)
	"res://scripts/ui/career_start.gd",
	"res://scripts/ui/controller_select.gd",
	"res://scripts/ui/team_select.gd",
	"res://scripts/ui/kit_select.gd",
	"res://scripts/ui/prematch.gd",
	"res://scripts/match/gpf_game_plan.gd",
	"res://scripts/ui/settings_screen.gd",
	"res://scripts/ui/network_menu.gd",
]

static var _warmed := false

var _queue: Array[String] = []


static func is_warmed() -> bool:
	return _warmed


static func mark_warmed() -> void:
	_warmed = true


static func start(host: Node, paths: Array[String]) -> void:
	if _warmed:
		return
	if host == null or not host.is_inside_tree():
		return
	var warmup := CareerWarmup.new()
	warmup.name = "CareerWarmup"
	warmup._queue = paths.duplicate()
	host.add_child(warmup)


func _ready() -> void:
	set_process(not _queue.is_empty())


func _process(_delta: float) -> void:
	if _queue.is_empty():
		set_process(false)
		queue_free()
		return
	load(_queue.pop_front())
