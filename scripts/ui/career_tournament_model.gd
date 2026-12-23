class_name CareerTournamentModel
extends RefCounted
# The competition screen's data. Every competition the club plays this season is
# one section: a league table with its zones, a cup/continental bracket, a group
# grid, or a single super-cup match. Pure data: the view and the headless tests
# read the same model, and nothing here mutates the career.

const KIND_LABELS := {
	"league": "LEAGUE", "cup": "CUP", "super_cup": "SUPER CUP",
	"continental": "CONTINENTAL",
}
const KIND_KEYS := {
	"league": "career.tournament.kind.league",
	"cup": "career.tournament.kind.cup",
	"super_cup": "career.tournament.kind.super_cup",
	"continental": "career.tournament.kind.continental",
}
const ZONE_LABELS := {
	"CL": "UCL", "EL": "UEL", "UCOL": "UECL",
	"CLI": "LIBERTADORES", "CS": "SUDAMERICANA",
	"libertadores": "LIBERTADORES", "sudamericana": "SUDAMERICANA",
	"acl_elite": "AFC CL", "acl_two": "AFC CL2",
	"afc_challenge_league": "AFC CHALLENGE",
	"champions_cup": "CONCACAF CL",
}
const MAIN_ENTRIES := ["league_phase", "group_stage", "league_stage"]
const PLAYOFF_ENTRIES := ["playoff", "playoff_round", "knockout_playoff"]


static func screen(snapshot: Dictionary, career: Career,
		catalog: TeamCatalog) -> Dictionary:
	if career == null or snapshot.is_empty():
		return {"competitions": [], "sections": {}, "club_id": ""}
	var competitions := _competitions(snapshot, career, catalog)
	var sections := {}
	for competition in competitions:
		var id := str((competition as Dictionary).get("id", ""))
		sections[id] = _section(competition as Dictionary, snapshot, career, catalog)
	for competition in competitions:
		var id := str((competition as Dictionary).get("id", ""))
		if bool(_as_dict(sections.get(id, {})).get("current", false)):
			(competition as Dictionary)["current"] = true
	return {
		"competitions": competitions, "sections": sections,
		"club_id": str(career.club_id),
	}


static func for_world_league(league_state: Dictionary, league_id: String,
		catalog: TeamCatalog) -> Dictionary:
	if league_id.is_empty() or catalog == null or league_state.is_empty():
		return {"competitions": [], "sections": {}, "club_id": ""}
	var lg := catalog.league_by_id(league_id)
	var league_name := str(lg.get("name", league_id))
	var country_name := _country_name_for_league(catalog, lg)
	var club_ids: Array = _as_array(league_state.get("league_club_ids", []))
	var schedule: Array = _as_array(league_state.get("schedule", []))
	var results: Dictionary = _as_dict(league_state.get("results", {}))
	var stages_gen: Dictionary = _as_dict(league_state.get("stages_generated", {}))
	var sim_through := str(league_state.get("simulated_through", ""))
	var season_start := str(league_state.get("season_start", ""))
	if season_start.is_empty() and not schedule.is_empty():
		season_start = str(_as_dict(schedule[0]).get("date", ""))

	var proxy := Career.new()
	proxy.data = {
		"id": "world_proxy_" + league_id,
		"club_id": "",
		"league_id": league_id,
		"season_start": season_start,
		"date": sim_through,
		"league_club_ids": club_ids,
		"schedule": schedule,
		"stages_generated": stages_gen,
		"results": results,
		"competitions": [],
	}

	var clubs_map := {}
	for cid in club_ids:
		var cid_s := str(cid)
		var c := catalog.career_club(int(cid_s)) if cid_s.is_valid_int() else {}
		clubs_map[cid_s] = c if not c.is_empty() else {"id": cid_s, "name": cid_s}
	var standings := CareerFactory.season_table(proxy, clubs_map)
	var played_round := 0
	for f in schedule:
		if f is Dictionary and results.has(str((f as Dictionary).get("id", ""))):
			played_round = maxi(played_round, int((f as Dictionary).get("round", 0)))

	var promo := CareerPyramids.promotion_places(league_id)
	var releg := CareerPyramids.relegation_places(league_id)
	var snapshot := {
		"club": {
			"id": "",
			"league_id": league_id,
			"league_name": league_name,
			"country_name": country_name,
		},
		"season": {
			"standings": standings,
			"played_round": played_round,
			"season_start": season_start,
			"promotion_places": promo,
			"relegation_places": releg,
		},
	}
	var comps := _competitions(snapshot, proxy, catalog)
	var sections := {}
	for comp in comps:
		var cid := str((comp as Dictionary).get("id", ""))
		sections[cid] = _section(comp as Dictionary, snapshot, proxy, catalog)
	for comp in comps:
		var cid := str((comp as Dictionary).get("id", ""))
		if bool(_as_dict(sections.get(cid, {})).get("current", false)):
			(comp as Dictionary)["current"] = true
	return {
		"competitions": comps,
		"sections": sections,
		"club_id": "",
	}


static func for_archived_league(archive_entry: Dictionary, league_id: String,
		catalog: TeamCatalog) -> Dictionary:
	if league_id.is_empty() or archive_entry.is_empty():
		return {"competitions": [], "sections": {}, "club_id": ""}
	var lg := catalog.league_by_id(league_id) if catalog != null else {}
	var league_name := str(lg.get("name", league_id))
	var country_name := _country_name_for_league(catalog, lg)
	var header := {
		"id": league_id,
		"kind": "league",
		"label": league_name,
		"country": country_name,
		"logo_type": "league",
		"league": lg,
	}

	var decided_lines: Array[String] = []
	var decided := _as_dict(archive_entry.get("decided", {}))
	for stage_id in decided:
		var entry = decided[stage_id]
		if not (entry is Dictionary):
			continue
		var st_label := str(stage_id).replace("_", " ").capitalize()
		var winner := str((entry as Dictionary).get("winner", ""))
		var loser := str((entry as Dictionary).get("loser", ""))
		if not winner.is_empty():
			var wname := _club_name_for_archive(catalog, winner)
			if not loser.is_empty():
				var lname := _club_name_for_archive(catalog, loser)
				decided_lines.append(UiText.t("career.tournament.archive_def", {
					"stage": st_label,
					"winner": UiText.ltr_isolate(wname),
					"loser": UiText.ltr_isolate(lname),
				}))
			else:
				decided_lines.append("%s: %s" % [st_label, UiText.ltr_isolate(wname)])
	var note_text := "  ·  ".join(decided_lines)

	var stages := _as_dict(archive_entry.get("stages", {}))
	var tables_blocks: Array = []
	for stage_id in stages:
		var st := _as_dict(stages[stage_id])
		var st_tables := _as_array(st.get("tables", []))
		for idx in range(st_tables.size()):
			var raw_rows := _as_array(st_tables[idx])
			if raw_rows.is_empty():
				continue
			var st_lbl := str(stage_id).replace("_", " ").capitalize()
			if st_tables.size() > 1:
				st_lbl = UiText.t("career.tournament.stage_group", {
					"stage": st_lbl,
					"group": char(65 + idx),
				})
			tables_blocks.append({
				"label": st_lbl,
				"rows": _enrich_archive_rows(raw_rows, catalog),
				"markers": [],
				"current": false,
			})

	var section := header.duplicate(true)
	section["eyebrow"] = UiText.t("career.tournament.archive_eyebrow_country", {
		"country": UiText.upper(UiText.country(country_name)),
	}) if not country_name.is_empty() else UiText.t("career.tournament.archive_eyebrow")
	section["logo"] = league_id
	section["meta"] = UiText.t("career.tournament.completed_season")
	section["started"] = true
	section["note"] = note_text

	if tables_blocks.size() > 1:
		section["view"] = "tables"
		section["tables"] = tables_blocks
		section["rows"] = []
		section["markers"] = []
	else:
		var table_rows := _enrich_archive_rows(_as_array(archive_entry.get("table", [])), catalog)
		if table_rows.is_empty() and not tables_blocks.is_empty():
			table_rows = _as_array((tables_blocks[0] as Dictionary).get("rows", []))
		section["view"] = "table"
		section["rows"] = table_rows
		section["markers"] = []
	return {
		"competitions": [header],
		"sections": {league_id: section},
		"club_id": "",
	}


static func _enrich_archive_rows(raw_rows: Array, catalog: TeamCatalog) -> Array:
	var out: Array = []
	for i in range(raw_rows.size()):
		if not (raw_rows[i] is Dictionary):
			continue
		var r: Dictionary = (raw_rows[i] as Dictionary).duplicate(true)
		var cid := str(r.get("club_id", ""))
		if catalog != null and cid.is_valid_int():
			var c := catalog.career_club(int(cid))
			if str(r.get("club_name", "")).is_empty():
				r["club_name"] = str(c.get("name", cid))
			if str(r.get("club_logo", "")).is_empty():
				r["club_logo"] = str(c.get("career_logo", c.get("logo", "")))
		if int(r.get("position", 0)) <= 0:
			r["position"] = i + 1
		r["own"] = false
		out.append(r)
	return out


static func _club_name_for_archive(catalog: TeamCatalog, club_id: String) -> String:
	if catalog != null and club_id.is_valid_int():
		var c := catalog.career_club(int(club_id))
		if not c.is_empty():
			return str(c.get("name", club_id))
	return club_id


static func _country_name_for_league(catalog: TeamCatalog, lg: Dictionary) -> String:
	var cn := str(lg.get("country_name", ""))
	if not cn.is_empty() or catalog == null:
		return cn
	var cid := int(lg.get("country_id", 0))
	if cid <= 0:
		return ""
	for co in catalog.countries():
		if co is Dictionary and int((co as Dictionary).get("id", 0)) == cid:
			return str((co as Dictionary).get("name", ""))
	return ""


# --- competitions ----------------------------------------------------------

static func _competitions(snapshot: Dictionary, career: Career,
		catalog: TeamCatalog) -> Array:
	var result: Array = []
	var club: Dictionary = snapshot.get("club", {})
	var league_id := str(career.league_id)
	var league_label := str(club.get("league_name", ""))
	if league_label.is_empty() and catalog != null:
		league_label = str(catalog.league_by_id(league_id).get("name", ""))
	if league_label.is_empty():
		league_label = league_id
	var league_header := {
		"id": league_id, "kind": "league", "label": league_label,
		"country": str(club.get("country_name", "")),
		"logo_type": "league",
		"league": catalog.league_by_id(league_id) if catalog != null else {},
	}
	var phases := _league_phases(league_id)
	if phases.is_empty():
		result.append(league_header)
	else:
		for value in phases:
			var phase: Dictionary = value
			var header: Dictionary = league_header.duplicate(true)
			header["id"] = "%s:%s" % [league_id, str(phase.get("prefix", ""))]
			header["label"] = str(phase.get("label", phase.get("prefix", "")))
			header["base_id"] = league_id
			header["phase"] = str(phase.get("prefix", ""))
			result.append(header)
		var format := _as_dict(LeagueRegulations.record(league_id).get("format", {}))
		if not _as_array(format.get("aggregate", [])).is_empty():
			var season: Dictionary = league_header.duplicate(true)
			season["id"] = league_id + ":aggregate"
			season["label"] = UiText.t("career.tournament.phase_season")
			season["base_id"] = league_id
			season["phase"] = "@aggregate"
			result.append(season)
	result.append_array(_continental_competitions(career, catalog))
	var cups: Array = []
	var supers: Array = []
	for entry in _as_array(career.data.get("competitions", [])):
		if not (entry is Dictionary):
			continue
		var kind := str((entry as Dictionary).get("kind", ""))
		if kind != "cup" and kind != "super_cup":
			continue
		if not _as_array((entry as Dictionary).get("entrants", [])).has(career.club_id):
			continue
		var header := {
			"id": str((entry as Dictionary).get("id", "")), "kind": kind,
			"label": str((entry as Dictionary).get("label", "")),
			"country": str((entry as Dictionary).get("country", "")),
			"logo_type": "tournament",
		}
		if kind == "cup":
			cups.append(header)
		else:
			supers.append(header)
	cups.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return _first_date(career, str(a.get("id", ""))) \
			< _first_date(career, str(b.get("id", ""))))
	supers.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return _first_date(career, str(a.get("id", ""))) \
			< _first_date(career, str(b.get("id", ""))))
	result.append_array(cups)
	result.append_array(supers)
	return result


static func _continental_competitions(career: Career,
		catalog: TeamCatalog) -> Array:
	var result: Array = []
	var block := _season_continental(career)
	if block.is_empty():
		return result
	var competitions: Dictionary = _as_dict(block.get("competitions", {}))
	for competition in competitions:
		var entry: Dictionary = _as_dict(competitions[competition])
		if not _in_uefa(entry, career.club_id):
			continue
		var facts := CareerIntro.facts(career, str(competition), catalog)
		result.append({
			"id": str(competition), "kind": "continental",
			"label": str(facts.get("label", competition)),
			"country": "UEFA", "logo_type": "tournament",
		})
	var confederations: Dictionary = _as_dict(block.get("confederations", {}))
	for confederation in confederations:
		var conf_block: Dictionary = _as_dict(confederations[confederation])
		var conf_competitions: Dictionary = _as_dict(conf_block.get("competitions", {}))
		for competition in conf_competitions:
			var entry: Dictionary = _as_dict(conf_competitions[competition])
			if not _in_confederation(entry, career.club_id):
				continue
			var facts := CareerIntro.facts(career, str(competition), catalog)
			result.append({
				"id": str(competition), "kind": "continental",
				"label": str(facts.get("label", competition)),
				"country": str(confederation).to_upper(),
				"logo_type": "tournament",
			})
	result.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return _first_date(career, str(a.get("id", ""))) \
			< _first_date(career, str(b.get("id", ""))))
	return result


static func _in_uefa(competition: Dictionary, club_id: String) -> bool:
	if _as_array(competition.get("league_phase", [])).has(club_id):
		return true
	var entrants: Dictionary = _as_dict(competition.get("knockout_entrants", {}))
	for key in entrants:
		if _as_array(entrants[key]).has(club_id):
			return true
	return false


static func _in_confederation(competition: Dictionary, club_id: String) -> bool:
	var entries: Dictionary = _as_dict(competition.get("entries", {}))
	if entries.has(club_id):
		return true
	var entrants: Dictionary = _as_dict(competition.get("entrants", {}))
	for key in entrants:
		if _as_array(entrants[key]).has(club_id):
			return true
	return false


static func _section(competition: Dictionary, snapshot: Dictionary,
		career: Career, catalog: TeamCatalog) -> Dictionary:
	var section := competition.duplicate(true)
	var country := str(competition.get("country", ""))
	var kind := str(competition.get("kind", ""))
	var parts: Array = []
	if not country.is_empty():
		parts.append(UiText.upper(UiText.country(country)))
	var kind_key := str(KIND_KEYS.get(kind, ""))
	parts.append(UiText.t(kind_key) if not kind_key.is_empty() else UiText.upper(kind))
	section["eyebrow"] = " · ".join(parts)
	section["logo"] = str(competition.get("id", ""))
	if kind == "league":
		return _league_section(section, snapshot, career, catalog)
	if kind == "continental":
		return _continental_section(section, career, catalog)
	if kind == "super_cup":
		return _super_section(section, career, catalog)
	return _cup_section(section, career, catalog)


# --- league ----------------------------------------------------------------

static func _league_phases(league_id: String) -> Array:
	var record := LeagueRegulations.record(league_id)
	var format_value = record.get("format")
	if not (format_value is Dictionary):
		return []
	var groups := {}
	var order: Array = []
	for value in CareerStages.stages(format_value):
		var stage: Dictionary = _as_dict(value)
		var stage_id := str(stage.get("id", ""))
		var cut := stage_id.find("_")
		if cut <= 0:
			continue
		var prefix := stage_id.substr(0, cut)
		if not groups.has(prefix):
			groups[prefix] = []
			order.append(prefix)
		(groups[prefix] as Array).append(stage)
	var phases: Array = []
	for prefix in order:
		var stages: Array = groups[prefix]
		var has_table := false
		for value in stages:
			var kind := str((value as Dictionary).get("kind", ""))
			if kind == "league" or kind == "group":
				has_table = true
				break
		if has_table:
			phases.append({
				"prefix": prefix, "label": _phase_label(stages),
			})
	return phases if phases.size() >= 2 else []


static func _phase_label(stages: Array) -> String:
	var label := str(_as_dict(stages[0]).get("label", ""))
	for suffix in [" regular", " groups", " semifinal groups", " final",
			" play-off"]:
		if label.ends_with(suffix):
			label = label.substr(0, label.length() - suffix.length())
			break
	return label if not label.is_empty() \
		else str(_as_dict(stages[0]).get("id", ""))


static func _stage_in_phase(stage_id: String, phase: String) -> bool:
	return stage_id == phase or stage_id.begins_with(phase + "_")


static func _phase_link_note(format: Dictionary) -> String:
	var champion := str(format.get("champion", ""))
	var note := ""
	if champion == "aggregate":
		note = UiText.t("career.tournament.note.champion_aggregate")
	elif champion == "none":
		note = UiText.t("career.tournament.note.champion_none")
	elif champion.begins_with("stage:"):
		var label := _stage_label(format, champion.substr(6))
		note = UiText.t("career.tournament.note.champion_stage", {"stage": label})
	for value in _as_array(format.get("relegation", [])):
		if str((value as Dictionary).get("from", "")) == "aggregate":
			note = _join(note, UiText.t("career.tournament.note.relegation_aggregate"))
			break
	return note


static func _league_section(section: Dictionary, snapshot: Dictionary,
		career: Career, catalog: TeamCatalog) -> Dictionary:
	var season: Dictionary = _as_dict(snapshot.get("season", {}))
	var rows: Array = []
	var own := str(career.club_id)
	for row in _as_array(season.get("standings", [])):
		if not (row is Dictionary):
			continue
		var item: Dictionary = (row as Dictionary).duplicate(true)
		item["own"] = str(item.get("club_id", "")) == own
		rows.append(item)
	var record := LeagueRegulations.record(str(career.league_id))
	var format_value = record.get("format")
	var phase := str(section.get("phase", ""))
	if format_value is Dictionary \
			and (CareerStages.stages(format_value).size() > 1 or not phase.is_empty()):
		var split := _split_tables(career, catalog, format_value, snapshot, record,
			phase)
		if not phase.is_empty() or not split.is_empty():
			var split_section := _split_section(section, split, season, career,
				snapshot)
			var link := _phase_link_note(format_value) if not phase.is_empty() else ""
			if not link.is_empty():
				split_section["note"] = _join(
					str(split_section.get("note", "")), link)
			return split_section
	var table := _league_table_stage(career, record, rows, catalog)
	var zones := _league_zones(career, record, table, rows, snapshot)
	var notes: Array = _as_array(zones.get("notes", []))
	var played := _int(season.get("played_round"), 0)
	var start_date := str(season.get("season_start", ""))
	if played <= 0 and not start_date.is_empty():
		notes.append(UiText.t("career.tournament.note.season_starts", {"date": start_date}))
	section["view"] = "table"
	section["rows"] = rows
	section["markers"] = _as_array(zones.get("markers", []))
	section["note"] = " ".join(notes)
	section["round"] = played
	section["started"] = played > 0
	section["start_date"] = start_date
	var default_league := UiText.t("career.tournament.stage.league")
	section["stage"] = str(table.get("label", default_league))
	var meta := UiText.t("career.season.matchday", {"round": played}) if played > 0 else UiText.t("career.tournament.meta.not_started")
	var stage_label := str(table.get("label", ""))
	if not stage_label.is_empty() and stage_label != "League" and stage_label != default_league:
		meta = UiText.upper(stage_label) + " · " + meta
	section["meta"] = meta
	return section


static func _split_section(section: Dictionary, tables: Array,
		season: Dictionary, career: Career, snapshot: Dictionary) -> Dictionary:
	var played := _int(season.get("played_round"), 0)
	var start_date := str(season.get("season_start", ""))
	if tables.is_empty():
		section["view"] = "tables"
		section["tables"] = []
		section["rows"] = []
		section["markers"] = []
		section["note"] = ""
		section["round"] = played
		section["started"] = false
		section["start_date"] = start_date
		section["stage"] = str(section.get("label", UiText.t("career.tournament.stage.league")))
		section["meta"] = UiText.t("career.tournament.meta.not_started")
		section["current"] = false
		return section
	var notes: Array = []
	var continental := _continental_zones(career, [], snapshot)
	notes.append_array(_as_array(continental.get("notes", [])))
	if played <= 0 and not start_date.is_empty():
		notes.append(UiText.t("career.tournament.note.season_starts", {"date": start_date}))
	section["view"] = "tables"
	section["tables"] = tables
	section["rows"] = []
	section["markers"] = []
	section["note"] = " ".join(notes)
	section["round"] = played
	section["started"] = played > 0
	section["start_date"] = start_date
	var current: Array = []
	for value in tables:
		if bool((value as Dictionary).get("current", false)):
			current.append(value)
	var first: Dictionary = _as_dict((current if not current.is_empty() else tables)[0])
	section["stage"] = str(first.get("label", UiText.t("career.tournament.stage.league")))
	section["current"] = not current.is_empty()
	if str(section.get("phase", "")) == "@aggregate":
		section["meta"] = UiText.t("career.tournament.meta.season_total") if bool(first.get("complete", true)) \
			else UiText.t("career.tournament.meta.season_in_progress")
		section["current"] = false
	elif current.is_empty():
		var phase := str(section.get("phase", ""))
		var all_done := true
		for value in tables:
			var status_code := str((value as Dictionary).get("meta_state", ""))
			if status_code == "in_progress" or status_code == "not_started":
				all_done = false
				break
		if not phase.is_empty():
			section["meta"] = UiText.t("career.tournament.meta.final") if all_done else UiText.t("career.tournament.meta.not_started")
		else:
			section["meta"] = UiText.t("career.tournament.meta.season_complete") if all_done \
				else UiText.t("career.tournament.meta.not_started")
	elif current.size() > 2:
		section["meta"] = UiText.t("career.tournament.meta.tables_count", {
			"count": current.size(),
			"meta": str(first.get("meta", "")),
		})
	else:
		var labels: Array = []
		for value in current:
			var label := str((value as Dictionary).get("stage_label",
				(value as Dictionary).get("label", "")))
			if not label.is_empty() and not labels.has(label):
				labels.append(label)
		section["meta"] = UiText.upper(" + ".join(labels))
		var stage_meta := str(first.get("meta", ""))
		if not stage_meta.is_empty():
			section["meta"] += " · " + stage_meta
	return section


static func _split_tables(career: Career, catalog: TeamCatalog, format: Dictionary,
		snapshot: Dictionary, record: Dictionary, phase := "") -> Array:
	var ranking_rows: Array = _as_array(
		_as_dict(snapshot.get("season", {})).get("standings", []))
	var ranking := _league_table_stage(career, record, ranking_rows, catalog)
	var ranking_id := str(ranking.get("id", ""))
	var clubs := {}
	for club_id in career.league_club_ids:
		_club(catalog, clubs, str(club_id))
	if phase == "@aggregate":
		var rows := CareerFactory._aggregate_table(career, clubs, format)
		if rows.is_empty():
			return []
		var complete := _aggregate_ready(career, format)
		var entry := _split_table_entry(career, format, {"label": UiText.t("career.tournament.phase_season")},
			"aggregate", -1, rows, [], false, 0, ranking_id, snapshot)
		entry["complete"] = complete
		entry["meta"] = UiText.t("career.tournament.meta.season_total") if complete else UiText.t("career.tournament.meta.in_progress")
		return [entry]
	var current: Array = []
	var past: Array = []
	for stage_value in CareerStages.stages(format):
		var stage: Dictionary = _as_dict(stage_value)
		var kind := str(stage.get("kind", ""))
		if kind == "knockout":
			continue
		var stage_id := str(stage.get("id", ""))
		if not phase.is_empty() and not _stage_in_phase(stage_id, phase):
			continue
		var fixtures: Array = CareerFactory._stage_fixtures(career, stage_id)
		if fixtures.is_empty():
			continue
		var group_keys: Array = []
		for value in fixtures:
			var group := _int((value as Dictionary).get("group", -1), -1)
			if group >= 0 and not group_keys.has(group):
				group_keys.append(group)
		group_keys.sort()
		# The stage that owns the career date is current; a future phase has
		# fixtures too (the calendar is written up front) but is not being played.
		var first_date := ""
		var last_date := ""
		for value in fixtures:
			var date := str((value as Dictionary).get("date", ""))
			if date.is_empty():
				continue
			if first_date.is_empty() or date < first_date:
				first_date = date
			if last_date.is_empty() or date > last_date:
				last_date = date
		var stage_current := false
		if not first_date.is_empty():
			stage_current = career.date >= first_date and career.date <= last_date
		else:
			for value in fixtures:
				if not career.results.has(str((value as Dictionary).get("id", ""))):
					stage_current = true
					break
		var rounds := _int(stage.get("rounds", 0), 0)
		if group_keys.is_empty():
			var rows := CareerFactory.stage_table(career, clubs, stage_id)
			if rows.is_empty():
				continue
			var entry := _split_table_entry(career, format, stage, stage_id, -1,
				rows, fixtures, stage_current, rounds, ranking_id, snapshot)
			if stage_current:
				current.append(entry)
			else:
				past.append(entry)
			continue
		for index in range(group_keys.size()):
			var group := int(group_keys[index])
			var rows := CareerFactory.stage_table(career, clubs, stage_id, group)
			if rows.is_empty():
				continue
			var entry := _split_table_entry(career, format, stage, stage_id, group,
				rows, fixtures, stage_current, rounds, ranking_id, snapshot,
				index if group_keys.size() > 1 else -1,
				group_keys.size() == 1)
			if stage_current:
				current.append(entry)
			else:
				past.append(entry)
	var tables := current + past
	# The accumulated table only exists once both short tournaments are complete;
	# before that the same clubs already have the stage tables above. A phase tab
	# never carries the season aggregate.
	if phase.is_empty() and _aggregate_ready(career, format):
		var rows := CareerFactory._aggregate_table(career, clubs, format)
		if not rows.is_empty():
			tables.append(_split_table_entry(career, format,
				{"label": UiText.t("career.tournament.stage.aggregate")}, "aggregate", -1, rows, [], false, 0,
				ranking_id, snapshot))
	return tables


static func _aggregate_ready(career: Career, format: Dictionary) -> bool:
	var sources := _as_array(format.get("aggregate", []))
	if sources.is_empty():
		return false
	for stage_id in sources:
		var fixtures: Array = CareerFactory._stage_fixtures(career, str(stage_id))
		if fixtures.is_empty():
			return false
		for value in fixtures:
			if not career.results.has(str((value as Dictionary).get("id", ""))):
				return false
	return true


static func _split_table_entry(career: Career, format: Dictionary,
		stage: Dictionary, table_id: String, group: int, rows: Array,
		fixtures: Array, current: bool, rounds: int, ranking_id: String,
		snapshot: Dictionary, group_index := -1, whole_stage := true) -> Dictionary:
	var kind := str(stage.get("kind", ""))
	if table_id == "aggregate":
		kind = "aggregate"
	var zones := _format_zones(format, {"id": table_id, "kind": kind}, rows.size())
	var markers: Array = _visible_markers(
		_as_array(zones.get("markers", [])), rows.size())
	if table_id == ranking_id and whole_stage:
		var continental := _continental_zones(career, rows, snapshot)
		markers.append_array(_as_array(continental.get("markers", [])))
		markers = _visible_markers(markers, rows.size())
	var played := 0
	var group_done := true
	for value in fixtures:
		var fixture: Dictionary = value
		if group >= 0 and _int(fixture.get("group", -1), -1) != group:
			continue
		if career.results.has(str(fixture.get("id", ""))):
			played = maxi(played, _int(fixture.get("stage_round",
				fixture.get("round", 0)), 0))
		else:
			group_done = false
	var label := str(stage.get("label", table_id))
	if group_index >= 0:
		label += " · " + UiText.t("career.tournament.group_letter", {"letter": _letter(group_index)})
	var meta := UiText.t("career.tournament.meta.not_started")
	var meta_state := "not_started"
	if table_id == "aggregate":
		meta = UiText.t("career.tournament.meta.season_total")
		meta_state = "done"
	elif group_done and played > 0:
		meta = UiText.t("career.tournament.meta.final")
		meta_state = "done"
		if rounds > 0 and played == rounds:
			meta += " · %d / %d" % [played, rounds]
	elif played > 0:
		meta = UiText.t("career.season.matchday", {"round": played})
		meta_state = "in_progress"
		if rounds > 0:
			meta += " / %d" % rounds
	return {
		"id": table_id, "group": group, "kind": kind, "label": label,
		"stage_label": str(stage.get("label", table_id)),
		"rows": rows, "markers": markers, "note": "",
		"current": current, "meta": meta, "meta_state": meta_state,
	}


static func _league_table_stage(career: Career, record: Dictionary,
		rows: Array, catalog: TeamCatalog) -> Dictionary:
	var default_league := UiText.t("career.tournament.stage.league")
	var format_value = record.get("format")
	if not (format_value is Dictionary):
		return {"id": "", "label": default_league, "kind": "league"}
	var format: Dictionary = format_value
	var clubs := _clubs_from_rows(rows)
	var champion := str(format.get("champion", ""))
	if champion.begins_with("stage:"):
		var stage_id := champion.substr(6)
		if str(CareerFactory._stage_kind(format, stage_id)) != "knockout":
			var table := CareerFactory.stage_table(career, clubs, stage_id)
			if not table.is_empty():
				return {
					"id": stage_id, "label": _stage_label(format, stage_id),
					"kind": "stage",
				}
	if _as_array(format.get("aggregate", [])).size() > 0:
		var aggregate := CareerFactory._aggregate_table(career, clubs, format)
		if not aggregate.is_empty():
			return {"id": "aggregate", "label": UiText.t("career.tournament.stage.aggregate"), "kind": "aggregate"}
	for stage_value in CareerStages.stages(format):
		var stage: Dictionary = _as_dict(stage_value)
		if str(stage.get("kind", "")) != "league":
			continue
		var stage_id := str(stage.get("id", ""))
		var table := CareerFactory.stage_table(career, clubs, stage_id)
		if not table.is_empty():
			return {
				"id": stage_id, "label": str(stage.get("label", default_league)),
				"kind": "league",
			}
	return {"id": "", "label": default_league, "kind": "combined"}


static func _stage_label(format: Dictionary, stage_id: String) -> String:
	for stage_value in CareerStages.stages(format):
		var stage: Dictionary = _as_dict(stage_value)
		if str(stage.get("id", "")) == stage_id:
			return str(stage.get("label", stage_id))
	return stage_id


static func _league_zones(career: Career, record: Dictionary, table: Dictionary,
		rows: Array, snapshot: Dictionary) -> Dictionary:
	var zones: Dictionary = {}
	var format_value = record.get("format")
	if format_value is Dictionary:
		zones = _format_zones(format_value, table, rows.size())
	else:
		zones = _pyramid_zones(str(career.league_id), rows.size())
	var continental := _continental_zones(career, rows, snapshot)
	var markers: Array = _as_array(zones.get("markers", []))
	markers.append_array(_as_array(continental.get("markers", [])))
	markers.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return int(a.get("after", 0)) < int(b.get("after", 0)))
	var notes: Array = _as_array(zones.get("notes", []))
	notes.append_array(_as_array(continental.get("notes", [])))
	return {"markers": _visible_markers(markers, rows.size()), "notes": notes}


static func _visible_markers(markers: Array, count: int) -> Array:
	var result: Array = []
	for value in markers:
		if not (value is Dictionary):
			continue
		var marker: Dictionary = value
		var after := int(marker.get("after", 0))
		if after <= 0 or after >= count:
			continue
		result.append(marker)
	return result


static func _format_zones(format: Dictionary, table: Dictionary,
		count: int) -> Dictionary:
	var markers: Array = []
	var notes: Array = []
	for value in _as_array(format.get("relegation", [])):
		var rule: Dictionary = _as_dict(value)
		var kind := str(rule.get("rule", ""))
		if kind == "none":
			continue
		if kind == "bottom":
			var slots := _int(rule.get("slots"), 0)
			var from := str(rule.get("from", ""))
			if slots <= 0:
				notes.append(UiText.t("career.tournament.note.releg_not_stated"))
				continue
			if bool(rule.get("per_group", false)):
				notes.append(UiText.t("career.tournament.note.releg_per_group"))
				continue
			if not _stage_matches(table, from):
				notes.append(UiText.t("career.tournament.note.releg_by_source", {"source": _source_label(from)}))
				continue
			markers.append({"after": count - slots, "label": UiText.t("career.tournament.zone.relegation"),
				"tone": "down", "code": "relegation"})
			continue
		if kind == "average":
			notes.append(UiText.t("career.tournament.note.releg_average"))
			continue
		if kind == "unknown":
			notes.append(UiText.t("career.tournament.note.releg_unknown"))
			continue
		notes.append(UiText.t("career.tournament.note.releg_hidden"))
	for value in _as_array(format.get("promotion", [])):
		var rule: Dictionary = _as_dict(value)
		var kind := str(rule.get("rule", ""))
		if kind == "none":
			continue
		if kind == "top":
			var slots := _int(rule.get("slots"), 0)
			var from := str(rule.get("from", ""))
			if slots <= 0:
				notes.append(UiText.t("career.tournament.note.promo_not_stated"))
				continue
			if not _stage_matches(table, from):
				notes.append(UiText.t("career.tournament.note.promo_by_source", {"source": _source_label(from)}))
				continue
			markers.append({"after": slots, "label": UiText.t("career.tournament.zone.promotion"),
				"tone": "up", "code": "promotion"})
			continue
		if kind == "winner" or kind == "losers":
			notes.append(UiText.t("career.tournament.note.promo_playoff"))
			continue
		notes.append(UiText.t("career.tournament.note.promo_hidden"))
	return {"markers": markers, "notes": notes}


static func _pyramid_zones(league_id: String, count: int) -> Dictionary:
	var markers: Array = []
	var notes: Array = []
	var up := CareerPyramids.promotion_places(league_id)
	var down := CareerPyramids.relegation_places(league_id)
	var up_playoff := CareerPyramids.playoff_places(league_id, true)
	var down_playoff := CareerPyramids.playoff_places(league_id, false)
	if up > 0:
		var label := UiText.t("career.tournament.zone.promotion" if up_playoff == 0 else "career.tournament.zone.promotion_playoff")
		markers.append({"after": up, "label": label, "tone": "up",
			"code": "promotion" if up_playoff == 0 else "promotion_playoff"})
	if down > 0:
		var label := UiText.t("career.tournament.zone.relegation" if down_playoff == 0 else "career.tournament.zone.relegation_playoff")
		markers.append({"after": count - down, "label": label, "tone": "down",
			"code": "relegation" if down_playoff == 0 else "relegation_playoff"})
	return {"markers": markers, "notes": notes}


static func _continental_zones(career: Career, rows: Array,
		snapshot: Dictionary) -> Dictionary:
	var markers: Array = []
	var notes: Array = []
	var record := CareerPyramids.record(str(career.league_id))
	if _int(record.get("level"), 0) != 1:
		return {"markers": markers, "notes": notes}
	var country := str(record.get("country", ""))
	if country.is_empty():
		country = str(_as_dict(snapshot.get("club", {})).get("country_name", ""))
	if country.is_empty():
		return {"markers": markers, "notes": notes}
	var map := CareerBerths.zone_map(country)
	var groups := {}
	for value in _as_array(map.get("slots", [])):
		var slot: Dictionary = _as_dict(value)
		var key := "%s|%s|%s" % [str(slot.get("confederation", "")),
			str(slot.get("competition", "")), str(slot.get("entry", ""))]
		var group: Dictionary = _as_dict(groups.get(key, {
			"slot": slot, "max": 0,
		}))
		group["max"] = maxi(_int(group.get("max"), 0), _int(slot.get("position"), 0))
		groups[key] = group
	for key in groups:
		var group: Dictionary = _as_dict(groups[key])
		var slot: Dictionary = _as_dict(group.get("slot", {}))
		var entry := str(slot.get("entry", ""))
		var tone := "continental" if MAIN_ENTRIES.has(entry) \
			else "continental_qual"
		markers.append({
			"after": _int(group.get("max"), 0), "label": _zone_label(slot),
			"tone": tone, "code": str(slot.get("competition", "")),
		})
	var seen := {}
	for value in _as_array(map.get("cups", [])):
		var slot: Dictionary = _as_dict(value)
		var label := _zone_label(slot)
		if seen.has(label):
			continue
		seen[label] = true
		notes.append(UiText.t("career.tournament.note.cup_winner", {"label": label}))
	return {"markers": markers, "notes": notes}


static func _zone_label(slot: Dictionary) -> String:
	var competition := str(slot.get("competition", ""))
	var confederation := str(slot.get("confederation", ""))
	var base := str(ZONE_LABELS.get(competition, competition.to_upper()))
	if confederation == "CAF":
		base = "CAF CL" if competition == "champions_league" else "CAF CONF"
	elif confederation == "OFC":
		base = "OFC CL"
	elif confederation == "CONCACAF":
		base = "CONCACAF CL"
	var entry := str(slot.get("entry", ""))
	if MAIN_ENTRIES.has(entry):
		return base
	if PLAYOFF_ENTRIES.has(entry):
		return base + " PO"
	return base + " Q"


static func _stage_matches(table: Dictionary, from: String) -> bool:
	if from.is_empty():
		return true
	if from == str(table.get("id", "")):
		return true
	if from == "aggregate" and str(table.get("kind", "")) == "aggregate":
		return true
	return false


static func _source_label(from: String) -> String:
	return from.replace("_", " ") if not from.is_empty() else UiText.t("career.tournament.another_stage")


# --- cup / super cup -------------------------------------------------------

static func _cup_section(section: Dictionary, career: Career,
		catalog: TeamCatalog) -> Dictionary:
	var id := str(section.get("id", ""))
	var entry := _entry(career, id)
	var clubs := {}
	var bracket := _bracket(career, _as_array(entry.get("rounds", [])),
		_as_array(entry.get("entrants", [])), _cup_fixtures(career, id),
		_as_dict(entry.get("tiebreak", {})), catalog, clubs)
	section["view"] = "bracket"
	section["rounds"] = _as_array(bracket.get("rounds", []))
	section["byes"] = _int(bracket.get("byes"), 0)
	section["current"] = _int(bracket.get("current"), -1)
	section["started"] = bool(bracket.get("started", false))
	section["start_date"] = _first_date(career, id)
	section["round"] = _int(bracket.get("current"), -1) + 1
	section["meta"] = _bracket_meta(bracket, entry)
	var champion := _champion_name(entry, catalog, clubs)
	section["note"] = _bracket_note(bracket, champion,
		bool(bracket.get("started", false)), str(section.get("start_date", "")))
	return section


static func _super_section(section: Dictionary, career: Career,
		catalog: TeamCatalog) -> Dictionary:
	var id := str(section.get("id", ""))
	var entry := _entry(career, id)
	var clubs := {}
	var bracket := _bracket(career, _as_array(entry.get("rounds", [])),
		_as_array(entry.get("entrants", [])), _cup_fixtures(career, id),
		_as_dict(entry.get("tiebreak", {})), catalog, clubs)
	var rounds: Array = _as_array(bracket.get("rounds", []))
	if rounds.size() == 1:
		var real: Array = []
		for value in _as_array((rounds[0] as Dictionary).get("ties", [])):
			if value is Dictionary and not bool((value as Dictionary).get("bye", false)):
				real.append(value)
		if real.size() == 1:
			var tie: Dictionary = real[0]
			section["view"] = "match"
			section["match"] = tie
			section["started"] = bool(tie.get("played", false))
			section["start_date"] = str(tie.get("date", ""))
			section["round"] = 1
			section["meta"] = _match_meta(tie)
			var champion := _champion_name(entry, catalog, clubs)
			section["note"] = _bracket_note(bracket, champion,
				bool(tie.get("played", false)), str(tie.get("date", "")))
			return section
	section["view"] = "bracket"
	section["rounds"] = rounds
	section["byes"] = _int(bracket.get("byes"), 0)
	section["current"] = _int(bracket.get("current"), -1)
	section["started"] = bool(bracket.get("started", false))
	section["start_date"] = _first_date(career, id)
	section["round"] = _int(bracket.get("current"), -1) + 1
	section["meta"] = _bracket_meta(bracket, entry)
	var champion := _champion_name(entry, catalog, clubs)
	section["note"] = _bracket_note(bracket, champion,
		bool(bracket.get("started", false)), str(section.get("start_date", "")))
	return section


static func _champion_name(entry: Dictionary, catalog: TeamCatalog,
		clubs: Dictionary) -> String:
	var winner := _text(entry.get("winner", ""))
	if winner.is_empty():
		return ""
	return str(_club(catalog, clubs, winner).get("name", winner))


static func _cup_fixtures(career: Career, competition_id: String) -> Dictionary:
	return _fixtures_by_stage(career, competition_id)


static func _euro_fixtures(career: Career, competition_id: String) -> Dictionary:
	return _fixtures_by_stage(career, "euro:" + competition_id)


static func _fixtures_by_stage(career: Career, stage: String) -> Dictionary:
	var map := {}
	for fixture in career.schedule:
		var fixture_stage := str((fixture as Dictionary).get("stage", ""))
		if fixture_stage != stage:
			continue
		var round_index := _int((fixture as Dictionary).get("stage_round", 0), 0) - 1
		if round_index < 0:
			continue
		var list: Array = _as_array(map.get(round_index, []))
		list.append(fixture)
		map[round_index] = list
	return map


static func _bracket_meta(bracket: Dictionary, entry: Dictionary) -> String:
	var rounds: Array = _as_array(bracket.get("rounds", []))
	if not bool(bracket.get("started", false)):
		return UiText.t("career.tournament.meta.not_started")
	if not _text(entry.get("winner", "")).is_empty():
		return UiText.t("career.tournament.meta.complete")
	var current := _int(bracket.get("current"), -1)
	if current >= 0 and current < rounds.size():
		return UiText.t("career.tournament.meta.round_of", {"current": current + 1, "total": rounds.size()})
	if not rounds.is_empty():
		return UiText.t("career.tournament.meta.final")
	return UiText.t("career.tournament.meta.not_started")


static func _bracket_note(bracket: Dictionary, champion := "", started := true,
		start_date := "") -> String:
	var notes: Array = []
	var byes := _int(bracket.get("byes"), 0)
	if byes > 0:
		notes.append(UiText.plural("career.tournament.note.byes", byes))
	var legs := false
	for value in _as_array(bracket.get("rounds", [])):
		if _int((value as Dictionary).get("legs", 1), 1) > 1:
			legs = true
			break
	if legs:
		notes.append(UiText.t("career.tournament.note.two_legged"))
	if not champion.is_empty():
		notes.append(UiText.t("career.tournament.note.champion", {"club": UiText.ltr_isolate(champion)}))
	if not started and not start_date.is_empty():
		notes.append(UiText.t("career.tournament.note.starts", {"date": start_date}))
	return " ".join(notes)


static func _match_meta(tie: Dictionary) -> String:
	if bool(tie.get("played", false)):
		return UiText.t("career.tournament.meta.final_value", {"value": UiText.ltr_isolate(str(tie.get("score", "")))})
	var date := str(tie.get("date", ""))
	return UiText.t("career.tournament.meta.final_value", {"value": date}) if not date.is_empty() else UiText.t("career.tournament.meta.not_started")


static func _bracket(career: Career, rounds_spec: Array, entrants: Array,
		fixtures_by_round: Dictionary, tiebreak: Dictionary,
		catalog: TeamCatalog, clubs: Dictionary,
		entrants_by_round: Dictionary = {}, size_mode := "cup") -> Dictionary:
	var rounds: Array = []
	var results: Dictionary = career.results.duplicate(true)
	var placeholders := {}
	var byes := 0
	var started := false
	var current := -1
	var current_entrants: Array = entrants.duplicate()
	for round_index in range(rounds_spec.size()):
		var spec: Dictionary = _as_dict(rounds_spec[round_index])
		var name := str(spec.get("name", "r%d" % (round_index + 1)))
		var legs := maxi(1, _int(spec.get("legs", 1), 1))
		var round_label := _round_label(name)
		var round_entrants: Array = current_entrants
		var stored: Array = _as_array(entrants_by_round.get(round_index, []))
		if not stored.is_empty():
			round_entrants = stored.duplicate()
		var size := _bracket_size(round_entrants, size_mode)
		var pairs := CareerBrackets.pairs(round_entrants, size)
		var fixtures: Array = _as_array(fixtures_by_round.get(round_index, []))
		var resolved: Dictionary = CareerBrackets.settle_ties(round_entrants,
			fixtures, results, career.seed, tiebreak, size)
		var rows: Array = CareerBrackets.tie_results(round_entrants, fixtures,
			resolved, size)
		var row_by_key := {}
		for value in rows:
			if not (value is Dictionary):
				continue
			var row: Dictionary = value
			row_by_key[_pair_key(str(row.get("first", "")),
				str(row.get("second", "")))] = row
		var order := _bracket_order(maxi(1, pairs.size()))
		var ties: Array = []
		# The next round's entrants keep the tie order, not the display order:
		# the fixtures are keyed by tie index, so a reorder loses their scores.
		var next_entrants: Array = []
		next_entrants.resize(pairs.size())
		next_entrants.fill("")
		var round_unplayed := false
		for display in range(order.size()):
			var tie_index: int = int(order[display])
			if tie_index >= pairs.size():
				continue
			var first = pairs[tie_index][0]
			var second = pairs[tie_index][1]
			if first == null and second == null:
				continue
			var bye := first != null and second == null
			var row = row_by_key.get(_pair_key(str(first), str(second)))
			var played := row is Dictionary and _int((row as Dictionary).get("played", 0), 0) > 0
			var winner := ""
			if row is Dictionary:
				if bye:
					winner = str(first)
				elif played:
					winner = _tie_winner(row)
			if bye:
				byes += 1
				next_entrants[tie_index] = str(first)
			elif winner.is_empty():
				var placeholder := "@%d:%d" % [round_index, tie_index]
				placeholders[placeholder] = UiText.t("career.tournament.winner_placeholder", {
					"round": _round_short(name),
					"num": tie_index + 1,
				})
				next_entrants[tie_index] = placeholder
			else:
				next_entrants[tie_index] = winner
			if played:
				started = true
			elif not bye:
				round_unplayed = true
			var tie_legs := _tie_legs(fixtures, name, tie_index, resolved,
				catalog, clubs, placeholders)
			var score := ""
			if row is Dictionary and played:
				score = "%d–%d" % [_int((row as Dictionary).get("first_goals", 0), 0),
					_int((row as Dictionary).get("second_goals", 0), 0)]
			var date := ""
			if not tie_legs.is_empty():
				date = str((tie_legs[0] as Dictionary).get("date", ""))
			ties.append({
				"index": tie_index, "display": display, "next": display / 2,
				"home": _club(catalog, clubs, first, placeholders),
				"away": _club(catalog, clubs, second, placeholders),
				"bye": bye, "played": played, "winner": winner, "score": score,
				"legs": tie_legs, "date": date,
				"own": str(first) == career.club_id or str(second) == career.club_id,
			})
		if round_unplayed and current < 0:
			current = round_index
		rounds.append({"name": name, "label": round_label, "legs": legs,
			"ties": ties})
		current_entrants = next_entrants
	return {"rounds": rounds, "byes": byes, "current": current,
		"started": started}


static func _tie_legs(fixtures: Array, round_name: String, tie_index: int,
		results: Dictionary, catalog: TeamCatalog, clubs: Dictionary,
		placeholders: Dictionary) -> Array:
	var legs: Array = []
	var key := "%s:%02d" % [round_name, tie_index]
	for value in fixtures:
		if not (value is Dictionary):
			continue
		var fixture: Dictionary = value
		if str(fixture.get("tie", "")) != key:
			continue
		var result = results.get(str(fixture.get("id", "")))
		var score := ""
		if result is Dictionary:
			score = "%d–%d" % [_int((result as Dictionary).get("home", 0), 0),
				_int((result as Dictionary).get("away", 0), 0)]
			var pens = (result as Dictionary).get("pens")
			if pens is Dictionary:
				score += " (%d–%d p)" % [_int((pens as Dictionary).get("home", 0), 0),
					_int((pens as Dictionary).get("away", 0), 0)]
		legs.append({
			"home": _club(catalog, clubs, str(fixture.get("home", "")),
				placeholders),
			"away": _club(catalog, clubs, str(fixture.get("away", "")),
				placeholders),
			"score": score, "date": str(fixture.get("date", "")),
			"leg": _int(fixture.get("leg", 0), 0),
		})
	return legs


static func _tie_winner(row: Dictionary) -> String:
	if bool(row.get("bye", false)):
		return str(row.get("first", ""))
	var first_goals := _int(row.get("first_goals", 0), 0)
	var second_goals := _int(row.get("second_goals", 0), 0)
	if second_goals > first_goals:
		return str(row.get("second", ""))
	if second_goals < first_goals:
		return str(row.get("first", ""))
	var last: Dictionary = _as_dict(row.get("last_result", {}))
	if str(last.get("decided_by", "")) == "away_goals":
		return str(row.get("first", "")) \
			if _int(row.get("first_away", 0), 0) > _int(row.get("second_away", 0), 0) \
			else str(row.get("second", ""))
	var pens = last.get("pens")
	if pens is Dictionary:
		return str(row.get("last_home", "")) \
			if _int((pens as Dictionary).get("home", 0), 0) \
				> _int((pens as Dictionary).get("away", 0), 0) \
			else str(row.get("last_away", ""))
	return str(row.get("first", ""))


static func _bracket_size(entrants: Array, mode: String) -> int:
	if mode == "conf":
		return CareerBrackets.round_size(entrants.size())
	return CareerBrackets.bracket_size(entrants.size())


static func _pair_key(first: String, second: String) -> String:
	return "%s|%s" % [first, second]


static func _bracket_order(count: int) -> Array:
	var order: Array = [0]
	var size := 1
	while size < count:
		var next: Array = []
		for value in order:
			next.append(int(value))
			next.append(size * 2 - 1 - int(value))
		order = next
		size *= 2
	return order


static func _round_short(name: String) -> String:
	var text := name.replace("_", " ").strip_edges().to_lower()
	match text:
		"r256": return "R256"
		"r128": return "R128"
		"r64": return "R64"
		"r32": return "R32"
		"r16", "round of 16", "round_of_16": return "R16"
		"qf", "quarter-final", "quarter-finals", "quarter final": return "QF"
		"semi", "semi-final", "semi-finals", "sf", "semi final": return "SF"
		"final": return "F"
		"playoff", "play-off", "play off": return "PO"
	return text.to_upper()


static func _round_label(name: String) -> String:
	var text := name.replace("_", " ").strip_edges().to_lower()
	match text:
		"r256": return UiText.t("career.tournament.round.r256")
		"r128": return UiText.t("career.tournament.round.r128")
		"r64": return UiText.t("career.tournament.round.r64")
		"r32": return UiText.t("career.tournament.round.r32")
		"r16", "round of 16", "round_of_16": return UiText.t("career.tournament.round.r16")
		"qf", "quarter-final", "quarter-finals", "quarter final": return UiText.t("career.tournament.round.qf")
		"semi", "semi-final", "semi-finals", "sf", "semi final": return UiText.t("career.tournament.round.sf")
		"final": return UiText.t("career.tournament.round.final")
		"playoff", "play-off", "play off": return UiText.t("career.tournament.round.playoff")
		"group stage", "group_stage": return UiText.t("career.tournament.round.group_stage")
		"first stage", "first_stage": return UiText.t("career.tournament.round.first_stage")
		"second stage", "second_stage": return UiText.t("career.tournament.round.second_stage")
		"third stage", "third_stage": return UiText.t("career.tournament.round.third_stage")
	return text.capitalize()


# --- continental -----------------------------------------------------------

static func _continental_section(section: Dictionary, career: Career,
		catalog: TeamCatalog) -> Dictionary:
	var id := str(section.get("id", ""))
	var block := _continental_block(career, id)
	if block.is_empty():
		section["view"] = "table"
		section["rows"] = []
		section["markers"] = []
		section["note"] = UiText.t("career.tournament.note.no_fixtures")
		section["meta"] = UiText.t("career.tournament.meta.not_started")
		section["started"] = false
		section["start_date"] = _first_date(career, id)
		return section
	if _confederation_of(id).is_empty():
		return _uefa_section(section, career, catalog, block)
	return _confederation_section(section, career, catalog, block)


static func _uefa_section(section: Dictionary, career: Career,
		catalog: TeamCatalog, competition: Dictionary) -> Dictionary:
	var id := str(section.get("id", ""))
	var knockout := _uefa_knockout(career, id, competition, catalog)
	if not knockout.is_empty():
		section["view"] = "bracket"
		section["rounds"] = _as_array(knockout.get("rounds", []))
		section["byes"] = _int(knockout.get("byes"), 0)
		section["current"] = _int(knockout.get("current"), -1)
		section["started"] = bool(knockout.get("started", false))
		section["start_date"] = _first_date(career, id)
		section["round"] = _int(knockout.get("current"), -1) + 1
		section["meta"] = _bracket_meta(knockout,
			{"winner": competition.get("champion", "")})
		var champion := _text(competition.get("champion", ""))
		var champion_name := ""
		if not champion.is_empty():
			champion_name = str(_club(catalog, {}, champion).get("name", champion))
		section["note"] = _bracket_note(knockout, champion_name,
			bool(knockout.get("started", false)), str(section.get("start_date", "")))
		return section
	return _uefa_table(section, career, catalog, competition)


static func _uefa_knockout(career: Career, competition_id: String,
		competition: Dictionary, catalog: TeamCatalog) -> Dictionary:
	var entrants: Array = _as_array(
		_as_dict(competition.get("knockout_entrants", {})).get("0", []))
	if entrants.is_empty():
		return {}
	var fixtures := _euro_fixtures(career, competition_id)
	if fixtures.is_empty():
		return {}
	var entrants_by_round := {}
	var stored: Dictionary = _as_dict(competition.get("knockout_entrants", {}))
	for key in stored:
		entrants_by_round[_int(key, -1)] = _as_array(stored[key])
	if not entrants_by_round.has(0):
		entrants_by_round[0] = entrants.duplicate()
	var clubs := {}
	return _bracket(career, CareerKnockout.ROUNDS, entrants, fixtures,
		{"method": "extra_time_pens", "away_goals": false}, catalog, clubs,
		entrants_by_round, "cup")


static func _uefa_table(section: Dictionary, career: Career,
		catalog: TeamCatalog, competition: Dictionary) -> Dictionary:
	var id := str(section.get("id", ""))
	var ids: Array = _as_array(competition.get("league_phase", []))
	var rows: Array = CareerContinental.table(career, id)
	if rows.is_empty():
		rows = CareerStages.table([], career.results, ids)
	var clubs := {}
	for club_id in ids:
		_club(catalog, clubs, str(club_id))
	CareerFactory._enrich_rows(rows, clubs)
	for value in rows:
		if value is Dictionary:
			(value as Dictionary)["own"] = \
				str((value as Dictionary).get("club_id", "")) == str(career.club_id)
	var markers: Array = []
	var direct := int(CareerIntro.LEAGUE_PHASE_DIRECT)
	var playoff := direct + int(CareerIntro.LEAGUE_PHASE_PLAYOFF)
	if rows.size() > direct:
		markers.append({"after": direct, "label": UiText.t("career.tournament.round.r16"),
			"tone": "continental", "code": "r16"})
	if rows.size() > playoff:
		markers.append({"after": playoff, "label": UiText.t("career.tournament.round.playoff"),
			"tone": "continental_qual", "code": "playoff"})
	var played := 0
	for value in rows:
		if value is Dictionary:
			played = maxi(played, _int((value as Dictionary).get("played", 0), 0))
	var total := int(CareerEurope.ROUNDS.get(id, 8))
	section["view"] = "table"
	section["rows"] = rows
	section["markers"] = markers
	section["note"] = UiText.t("career.tournament.note.league_phase_rules")
	section["meta"] = UiText.t("career.tournament.meta.matchday_of", {"played": played, "total": total}) if played > 0 \
		else UiText.t("career.tournament.meta.not_started")
	section["started"] = played > 0
	section["start_date"] = _first_date(career, id)
	return section


static func _confederation_section(section: Dictionary, career: Career,
		catalog: TeamCatalog, state: Dictionary) -> Dictionary:
	var id := str(section.get("id", ""))
	var rounds: Array = _as_array(state.get("rounds", []))
	if rounds.is_empty():
		section["view"] = "groups"
		section["groups"] = []
		section["note"] = UiText.t("career.tournament.note.no_fixtures")
		section["meta"] = UiText.t("career.tournament.meta.not_started")
		section["started"] = false
		section["start_date"] = _first_date(career, id)
		return section
	var current := clampi(_int(state.get("round_index", 0), 0), 0, rounds.size() - 1)
	var round: Dictionary = _as_dict(rounds[current])
	if round.has("groups"):
		return _confederation_groups(section, career, catalog, state, rounds, current)
	var first_knockout := _first_knockout_round(rounds)
	var last_group := _last_group_round(rounds)
	if last_group >= 0:
		# The bracket starts after the last group stage; the preliminary rounds
		# before it are history and would otherwise sit in the same tree.
		first_knockout = last_group + 1
	if first_knockout < 0 or first_knockout >= rounds.size():
		section["view"] = "groups"
		section["groups"] = []
		section["note"] = UiText.t("career.tournament.note.no_fixtures")
		section["meta"] = UiText.t("career.tournament.meta.not_started")
		section["started"] = false
		section["start_date"] = _first_date(career, id)
		return section
	var fixtures: Dictionary = _as_dict(state.get("fixtures", {}))
	var first_fixtures: Array = _as_array(fixtures.get(str(first_knockout), []))
	if first_fixtures.is_empty():
		var group_index := _last_group_round(rounds)
		if group_index >= 0:
			var group_section := _confederation_groups(section, career, catalog,
				state, rounds, group_index)
			group_section["note"] = _join(group_section.get("note", ""),
				UiText.t("career.tournament.note.knockout_pending"))
			return group_section
		section["view"] = "groups"
		section["groups"] = []
		section["note"] = UiText.t("career.tournament.note.no_fixtures")
		section["meta"] = UiText.t("career.tournament.meta.not_started")
		section["started"] = false
		section["start_date"] = _first_date(career, id)
		return section
	var knockout_rounds: Array = rounds.slice(first_knockout)
	var entrants: Array = _as_array(
		_as_dict(state.get("entrants", {})).get(str(first_knockout), []))
	var entrants_by_round := {}
	var fixtures_by_round := {}
	for offset in range(knockout_rounds.size()):
		var absolute := first_knockout + offset
		var round_entrants: Array = _as_array(
			_as_dict(state.get("entrants", {})).get(str(absolute), []))
		if not round_entrants.is_empty():
			entrants_by_round[offset] = round_entrants
		var round_fixtures: Array = _as_array(
			_as_dict(state.get("fixtures", {})).get(str(absolute), []))
		if not round_fixtures.is_empty():
			fixtures_by_round[offset] = round_fixtures
	var clubs := {}
	var bracket := _bracket(career, knockout_rounds, entrants,
		fixtures_by_round, {"method": "extra_time_pens", "away_goals": false},
		catalog, clubs, entrants_by_round, "conf")
	section["view"] = "bracket"
	section["rounds"] = _as_array(bracket.get("rounds", []))
	section["byes"] = _int(bracket.get("byes"), 0)
	section["current"] = _int(bracket.get("current"), -1)
	section["started"] = bool(bracket.get("started", false))
	section["start_date"] = _first_date(career, id)
	section["round"] = _int(bracket.get("current"), -1) + 1
	var champion := _text(state.get("champion", ""))
	var champion_name := ""
	if not champion.is_empty():
		champion_name = str(_club(catalog, clubs, champion).get("name", champion))
	var entry := {"winner": champion}
	section["meta"] = _bracket_meta(bracket, entry)
	section["note"] = _bracket_note(bracket, champion_name,
		bool(bracket.get("started", false)), str(section.get("start_date", "")))
	return section


static func _confederation_groups(section: Dictionary, career: Career,
		catalog: TeamCatalog, state: Dictionary, rounds: Array,
		index: int) -> Dictionary:
	var id := str(section.get("id", ""))
	var round: Dictionary = _as_dict(rounds[index])
	var name := str(round.get("name", ""))
	var entrants: Array = _as_array(
		_as_dict(state.get("entrants", {})).get(str(index), []))
	var spec: Dictionary = _as_dict(round.get("groups", {}))
	var size := maxi(2, _int(spec.get("size", 4), 4))
	var count := maxi(1, _int(spec.get("count", 1), 1))
	var advance := maxi(1, _int(spec.get("advance", 2), 2))
	var sizes: Array = []
	if not entrants.is_empty():
		sizes = CareerConfederation._group_layout(entrants.size(), size, count)
	var fixtures: Array = _as_array(
		_as_dict(state.get("fixtures", {})).get(str(index), []))
	var stored: Dictionary = _as_dict(state.get("tables", {}))
	# The group draw reorders the entrants into pots; the fixtures know the real
	# groups, so take the members from them. Without fixtures (before the draw)
	# fall back to the entrant order.
	var groups_data := {}
	for value in fixtures:
		if not (value is Dictionary):
			continue
		var group_index := _int((value as Dictionary).get("group", -1), -1)
		if group_index < 0:
			continue
		var entry: Dictionary = _as_dict(groups_data.get(group_index, {
			"fixtures": [], "clubs": {},
		}))
		(entry["fixtures"] as Array).append(value)
		var group_clubs: Dictionary = _as_dict(entry.get("clubs", {}))
		group_clubs[str((value as Dictionary).get("home", ""))] = true
		group_clubs[str((value as Dictionary).get("away", ""))] = true
		entry["clubs"] = group_clubs
		groups_data[group_index] = entry
	var clubs := {}
	var groups: Array = []
	var start := 0
	var next_label := ""
	if index + 1 < rounds.size():
		next_label = _round_label(
			str(_as_dict(rounds[index + 1]).get("name", "")))
	var group_count := groups_data.size() if not groups_data.is_empty() else sizes.size()
	for group_index in range(group_count):
		var ids: Array = []
		var group_fixtures: Array = []
		if not groups_data.is_empty():
			var entry: Dictionary = _as_dict(groups_data.get(group_index, {}))
			group_fixtures = _as_array(entry.get("fixtures", []))
			var group_clubs: Dictionary = _as_dict(entry.get("clubs", {}))
			for club_id in entrants:
				if group_clubs.has(str(club_id)):
					ids.append(str(club_id))
			for club_id in group_clubs:
				if not ids.has(str(club_id)):
					ids.append(str(club_id))
		else:
			var group_size := int(sizes[group_index])
			for item in range(start, mini(entrants.size(), start + group_size)):
				ids.append(str(entrants[item]))
			start += group_size
		var rows: Array = []
		if stored.has(str(group_index)):
			rows = _as_array(stored[str(group_index)]).duplicate(true)
		else:
			rows = CareerStages.table(group_fixtures, career.results, ids)
		for club_id in ids:
			_club(catalog, clubs, club_id)
		CareerFactory._enrich_rows(rows, clubs)
		for value in rows:
			if value is Dictionary:
				(value as Dictionary)["own"] = \
					str((value as Dictionary).get("club_id", "")) == str(career.club_id)
		groups.append({"name": UiText.t("career.tournament.group_letter", {"letter": _letter(group_index)}), "rows": rows,
			"advance": advance, "next_label": next_label})
	var any_played := not stored.is_empty()
	if not any_played:
		for value in fixtures:
			if value is Dictionary and career.results.has(
					str((value as Dictionary).get("id", ""))):
				any_played = true
				break
	var start_date := _first_date(career, id)
	section["view"] = "groups"
	section["groups"] = groups
	section["started"] = any_played
	section["start_date"] = start_date
	section["round"] = index + 1
	section["meta"] = UiText.upper(_round_label(name)) if any_played \
		else UiText.t("career.tournament.meta.not_started")
	var note := ""
	if advance > 0:
		note = UiText.t("career.tournament.note.top_advance", {"count": advance})
		if not next_label.is_empty():
			note = UiText.t("career.tournament.note.top_advance_to", {
				"count": advance,
				"next": next_label.to_lower(),
			})
	section["note"] = note
	if not any_played and not start_date.is_empty():
		section["note"] = _join(note, UiText.t("career.tournament.note.starts", {"date": start_date}))
	return section


static func _first_knockout_round(rounds: Array) -> int:
	for index in range(rounds.size()):
		if not _as_dict(rounds[index]).has("groups"):
			return index
	return -1


static func _last_group_round(rounds: Array) -> int:
	for index in range(rounds.size() - 1, -1, -1):
		if _as_dict(rounds[index]).has("groups"):
			return index
	return -1


static func _letter(index: int) -> String:
	return String.chr(65 + clampi(index, 0, 25))


# --- clubs and shared helpers ---------------------------------------------

static func _club(catalog: TeamCatalog, clubs: Dictionary, club_id,
		placeholders: Dictionary = {}) -> Dictionary:
	var id := str(club_id) if club_id != null else ""
	if id.is_empty():
		return {}
	if placeholders.has(id):
		return {"id": id, "name": str(placeholders[id]), "logo": "",
			"placeholder": true}
	if clubs.has(id):
		return _as_dict(clubs[id])
	var club: Dictionary = {}
	if catalog != null and id.is_valid_int():
		club = catalog.career_club(int(id))
	var result := {
		"id": id, "name": str(club.get("name", id)),
		"logo": str(club.get("career_logo", club.get("logo", ""))),
		"placeholder": false,
	}
	clubs[id] = result
	return result


static func _clubs_from_rows(rows: Array) -> Dictionary:
	var clubs := {}
	for value in rows:
		if not (value is Dictionary):
			continue
		var row: Dictionary = value
		var id := str(row.get("club_id", ""))
		if id.is_empty():
			continue
		clubs[id] = {"id": id, "name": str(row.get("club_name", id)),
			"logo": str(row.get("club_logo", ""))}
	return clubs


static func _entry(career: Career, competition_id: String) -> Dictionary:
	for value in _as_array(career.data.get("competitions", [])):
		if value is Dictionary \
				and str((value as Dictionary).get("id", "")) == competition_id:
			return value
	return {}


static func _season_continental(career: Career) -> Dictionary:
	return _as_dict(_as_dict(career.data.get("continental", {})).get(
		str(career.season_start), {}))


static func _continental_block(career: Career,
		competition_id: String) -> Dictionary:
	var block := _season_continental(career)
	if block.is_empty():
		return {}
	var direct = _as_dict(block.get("competitions", {})).get(competition_id)
	if direct is Dictionary:
		return direct
	var confederations: Dictionary = _as_dict(block.get("confederations", {}))
	for confederation in confederations:
		var conf_block: Dictionary = _as_dict(confederations[confederation])
		var found = _as_dict(conf_block.get("competitions", {})).get(competition_id)
		if found is Dictionary:
			return found
	return {}


static func _confederation_of(competition_id: String) -> String:
	for key in CareerConfederation.FORMATS:
		if str(key).ends_with(":" + competition_id):
			return str(key).get_slice(":", 0)
	return ""


static func _first_date(career: Career, competition_id: String) -> String:
	var first := ""
	for value in career.schedule:
		if not (value is Dictionary):
			continue
		var fixture: Dictionary = value
		if str(fixture.get("competition", career.league_id)) != competition_id:
			continue
		var date := str(fixture.get("date", ""))
		if date.is_empty():
			continue
		if first.is_empty() or date < first:
			first = date
	if not first.is_empty():
		return first
	var entry := _entry(career, competition_id)
	var dates: Array = _as_array(entry.get("dates", []))
	if not dates.is_empty():
		return str(dates[0])
	return ""


static func _join(first: String, second: String) -> String:
	if first.is_empty():
		return second
	if second.is_empty():
		return first
	return first + " " + second


static func _int(value, fallback: int) -> int:
	if value == null:
		return fallback
	if value is int or value is float or value is bool:
		return int(value)
	if value is String and (value as String).is_valid_int():
		return int(value)
	return fallback


static func _text(value) -> String:
	if value == null:
		return ""
	return str(value)


static func _as_array(value) -> Array:
	if value is Array:
		return value
	return []


static func _as_dict(value) -> Dictionary:
	if value is Dictionary:
		return value
	return {}
