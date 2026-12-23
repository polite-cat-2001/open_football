class_name CareerHubModel
extends RefCounted
# Read model for the career hub, ported from the prototype's Hub.svelte data
# (centre tiles, overview window, tournament overlay). Pure: takes the career
# snapshot and returns plain dictionaries, so headless tests can snapshot it.

const TABS: Array[String] = ["CENTRE", "SQUAD", "TRANSFERS", "OFFICE", "SEASON"]
const TAB_IDS: Array[String] = ["centre", "squad", "transfers", "office", "season"]
# Tabs whose section is not built yet: the hub shows the shared placeholder.
const PLACEHOLDER_TABS: Array[String] = []
const OVERVIEW_SECTIONS: Array[String] = [
	"TABLE", "SCORERS", "FIXTURES", "TOP TRANSFERS", "NEW TRANSFERS",
]
const TABLE_WINDOW := 6
const WEEKDAYS := ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]
const MONTHS := ["JAN", "FEB", "MAR", "APR", "MAY", "JUN",
	"JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]


static func tab_labels() -> Array[String]:
	return [
		UiText.t("career.hub.tab.centre"),
		UiText.t("career.hub.tab.squad"),
		UiText.t("career.hub.tab.transfers"),
		UiText.t("career.hub.tab.office"),
		UiText.t("career.hub.tab.season"),
	]


static func overview_section_label(sec_id: String) -> String:
	match sec_id:
		"TABLE": return UiText.t("career.hub.overview.table")
		"SCORERS": return UiText.t("career.hub.overview.scorers")
		"FIXTURES": return UiText.t("career.hub.overview.fixtures")
		"TOP TRANSFERS": return UiText.t("career.hub.overview.top_transfers")
		"NEW TRANSFERS": return UiText.t("career.hub.overview.new_transfers")
		"UNEMPLOYED": return UiText.t("career.hub.free_agent")
	return sec_id


static func next_tile(snapshot: Dictionary, display_date := "", track_start := "") -> Dictionary:
	var club: Dictionary = snapshot.get("club", {})
	var season: Dictionary = snapshot.get("season", {})
	var today := display_date if not display_date.is_empty() else str(snapshot.get("date", ""))
	var simulating := not track_start.is_empty()
	if bool(snapshot.get("unemployed", false)):
		var next_win := CareerJobs.next_offer_window_date(today)
		var u_start := track_start if simulating else today
		var u_offset := days_between(u_start, today) if simulating else 0
		var u_count := maxi(14, days_between(u_start, next_win) + 4) if simulating else 7
		return {
			"match_day": false,
			"eyebrow": UiText.t("career.hub.next.simulating") if simulating else UiText.t("career.hub.free_agent"),
			"title": UiText.t("career.hub.next.stop") if simulating else UiText.t("career.hub.next.simulate"),
			"month": month_label(today),
			"home_name": "", "away_name": "",
			"home_logo": "", "away_logo": "", "opponent_logo": "",
			"meta": UiText.t("career.hub.next.free_agent_meta", {"date": short_date(next_win)}),
			"form": [],
			"days": week_strip(u_start, next_win, u_count, today),
			"day_offset": u_offset,
			"simulating": simulating,
			"season_complete": false,
			"unemployed": true,
		}
	var next = season.get("next")
	if not (next is Dictionary):
		var own := own_row(snapshot)
		var season_end := str(season.get("season_end", ""))
		if not season_end.is_empty() and today < season_end:
			# After the last match the calendar keeps rolling, at the normal
			# pace, through the off-season days up to the season end. The strip
			# is anchored at the start of the reel and spans the whole gap, so
			# every day slides (a rolling window would rebuild and just swap
			# numbers). No fixture to mark.
			var start := today
			var offset := 0
			var count := 7
			if simulating:
				start = track_start
				offset = days_between(start, today)
				count = maxi(14, days_between(start, season_end) + 4)
			return {
				"match_day": false,
				"eyebrow": UiText.t("career.hub.next.simulating") if simulating else UiText.t("career.hub.next.off_season"),
				"title": UiText.t("career.hub.next.stop") if simulating else UiText.t("career.hub.next.simulate"),
				"month": month_label(today),
				"home_name": "", "away_name": "",
				"home_logo": "", "away_logo": "", "opponent_logo": "",
				"meta": UiText.t("career.hub.next.season_end_meta", {"date": short_date(season_end)}),
				"form": [],
				"days": week_strip(start, season_end, count, today),
				"day_offset": offset,
				"simulating": simulating,
				"season_complete": false,
				"transition": true,
			}
		var meta := UiText.t("career.hub.next.season_complete")
		if not own.is_empty():
			var pos_val := int(own.get("position", 0))
			meta = UiText.t("career.hub.next.season_complete_meta", {
				"pos": "%d%s" % [pos_val, _ordinal(pos_val)],
				"points": int(own.get("points", 0)),
				"played": int(own.get("played", 0)),
			})
		return {
			"match_day": false,
			"eyebrow": UiText.t("career.hub.tab.season"),
			"title": UiText.t("career.hub.next.season_complete"),
			"season_title": UiText.t("career.hub.next.start_new_season"),
			"month": month_label(today),
			"home_name": "", "away_name": "",
			"home_logo": "", "away_logo": "", "opponent_logo": "",
			"meta": meta,
			"form": season.get("form", []),
			"days": [],
			"day_offset": 0,
			"simulating": false,
			"season_complete": true,
			"transition": false,
		}

	var match_date := str(next.get("date", today))
	var home := bool(next.get("home", true))
	var opponent: Dictionary = next.get("opponent", {})
	var club_name := str(club.get("name", ""))
	var opponent_name := str(opponent.get("name", ""))
	var days: Array
	var day_offset := 0
	if simulating:
		var span := maxi(14, days_between(track_start, match_date) + 4)
		days = week_strip(track_start, match_date, span, today)
		day_offset = days_between(track_start, today)
	else:
		days = week_strip(today, match_date, 7, today)
	return {
		"match_day": today >= match_date,
		"eyebrow": UiText.t("career.hub.next.simulating") if simulating else (
			UiText.t("career.hub.next.match") if today >= match_date else UiText.t("career.hub.next.calendar")),
		"title": UiText.t("career.hub.next.stop") if simulating else (
			UiText.t("career.hub.next.match_day") if today >= match_date else UiText.t("career.hub.next.simulate")),
		"month": month_label(today),
		"home_name": club_name if home else opponent_name,
		"away_name": opponent_name if home else club_name,
		"home_logo": _club_logo(club) if home else _club_logo(opponent),
		"away_logo": _club_logo(opponent) if home else _club_logo(club),
		"opponent_logo": _club_logo(opponent),
		"meta": UiText.t("career.hub.next.match_meta", {
			"season": season_label(today),
			"competition": UiText.ltr_isolate(UiText.upper(str(club.get("league_name", "")))),
			"round": int(next.get("round", 0)),
			"venue": UiText.t("common.home") if home else UiText.t("common.away"),
		}),
		"form": season.get("form", []),
		"days": days,
		"day_offset": day_offset,
		"simulating": simulating,
		"season_complete": false,
	}


static func table_tile(snapshot: Dictionary, scorers: Array = []) -> Dictionary:
	if bool(snapshot.get("unemployed", false)):
		return {
			"title": UiText.t("career.hub.free_agent"),
			"competition": UiText.t("career.hub.unemployed_browse"),
			"round": 0,
			"rows": [],
			"sections": [],
			"unemployed": true,
		}
	var club: Dictionary = snapshot.get("club", {})
	var season: Dictionary = snapshot.get("season", {})
	var standings: Array = season.get("standings", [])
	var rows := table_window(standings, str(club.get("id", "")), TABLE_WINDOW)
	for row in rows:
		row["own"] = str(row.get("club_id", "")) == str(club.get("id", ""))
	var out := {
		"title": OVERVIEW_SECTIONS[0],
		"competition": str(club.get("league_name", "")),
		"round": _int(season.get("played_round"), 0),
		"rows": rows,
		"sections": OVERVIEW_SECTIONS,
	}
	if not scorers.is_empty():
		out["scorers"] = scorers
	return out


static func overlay(snapshot: Dictionary) -> Dictionary:
	var club: Dictionary = snapshot.get("club", {})
	var season: Dictionary = snapshot.get("season", {})
	var standings: Array = season.get("standings", [])
	var rows: Array = []
	for row in standings:
		var copy: Dictionary = row.duplicate(true)
		copy["own"] = str(row.get("club_id", "")) == str(club.get("id", ""))
		rows.append(copy)
	return {
		"competition": str(club.get("league_name", "")),
		"round": _int(season.get("played_round"), 0),
		"standings": rows,
		"promotion_places": int(season.get("promotion_places", 0)),
		"relegation_places": int(season.get("relegation_places", 0)),
	}


static func own_row(snapshot: Dictionary) -> Dictionary:
	var club: Dictionary = snapshot.get("club", {})
	var season: Dictionary = snapshot.get("season", {})
	for row in season.get("standings", []):
		if str(row.get("club_id", "")) == str(club.get("id", "")):
			return row
	return {}


static func table_window(rows: Array, club_id: String, size := TABLE_WINDOW) -> Array:
	if rows.is_empty() or size <= 0:
		return []
	if rows.size() <= size:
		return rows.duplicate(true)
	var own_index := -1
	for index in range(rows.size()):
		if str(rows[index].get("club_id", "")) == club_id:
			own_index = index
			break
	if own_index < 0:
		return rows.slice(0, size).duplicate(true)
	var offset := int(size * 0.5)
	var start := clampi(own_index - offset, 0, rows.size() - size)
	return rows.slice(start, start + size).duplicate(true)


static func week_strip(start_date: String, match_date: String, count := 7,
		today_date := "") -> Array:
	var days: Array = []
	if start_date.length() < 10:
		return days
	var mark := today_date if not today_date.is_empty() else start_date
	var unix := Time.get_unix_time_from_datetime_string(start_date + "T00:00:00")
	for index in range(count):
		var key := Time.get_datetime_string_from_unix_time(
			int(unix) + index * 86400, false).substr(0, 10)
		days.append({
			"key": key,
			"weekday": weekday(key),
			"day": int(key.substr(8, 2)),
			"today": key == mark,
			"match": key == match_date,
		})
	return days


static func days_between(start_date: String, end_date: String) -> int:
	if start_date.length() < 10 or end_date.length() < 10:
		return 0
	var start := Time.get_unix_time_from_datetime_string(start_date + "T00:00:00")
	var end := Time.get_unix_time_from_datetime_string(end_date + "T00:00:00")
	return maxi(0, int(round((end - start) / 86400.0)))


static func season_label(date: String) -> String:
	if date.length() < 7:
		return date
	var year := int(date.substr(0, 4))
	var month := int(date.substr(5, 2))
	var start := year if month >= 7 else year - 1
	return "%d/%02d" % [start, (start + 1) % 100]


static func month_label(date: String) -> String:
	if date.length() < 7:
		return date
	var m := int(date.substr(5, 2))
	return "%s %s" % [UiText.upper(UiText.format_month(m, true)), date.substr(0, 4)]


static func short_date(date: String) -> String:
	if date.length() < 10:
		return date
	var m := int(date.substr(5, 2))
	return "%d %s" % [int(date.substr(8, 2)), UiText.upper(UiText.format_month(m, true))]


static func weekday(date: String) -> String:
	if date.length() < 10:
		return ""
	var unix := Time.get_unix_time_from_datetime_string(date + "T00:00:00")
	var parts := Time.get_datetime_dict_from_unix_time(int(unix))
	return UiText.upper(UiText.format_weekday(int(parts.get("weekday", 0)), true))


static func _int(value, fallback: int) -> int:
	return fallback if value == null else int(value)


static func _club_logo(club: Dictionary) -> String:
	var career_logo := str(club.get("career_logo", ""))
	return career_logo if not career_logo.is_empty() else str(club.get("logo", ""))


static func _ordinal(value: int) -> String:
	if value % 100 >= 11 and value % 100 <= 13:
		return "TH"
	match value % 10:
		1: return "ST"
		2: return "ND"
		3: return "RD"
	return "TH"
