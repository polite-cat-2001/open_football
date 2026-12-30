class_name CareerBoard
extends RefCounted
# Board of Directors system: deterministic club_prestige (15..98), club TRUST
# (0..100), persistent career AUTH (0..100), 5 single-season objective
# categories with priorities, live progress tracking, Inbox warnings (<50/<40),
# and mid-season / end-of-season sacking verdicts.

const START_TRUST := 75
const WARNING_TRUST := 50
const FINAL_WARNING_TRUST := 40
const MIDSEASON_SACK_TRUST := 30
const ENDSEASON_SACK_TRUST := 45
const MAX_AUTH_BONUS_PER_SEASON := 3

const PRIORITY_WEIGHTS := {
	"critical": 1.5,
	"high": 1.2,
	"medium": 1.0,
	"low": 0.7,
	"very_low": 0.4,
}
const PRIORITY_ORDER := {
	"critical": 0, "high": 1, "medium": 2, "low": 3, "very_low": 4,
}
const CATEGORY_LABELS := {
	"domestic": "DOMESTIC SUCCESS",
	"continental": "CONTINENTAL SUCCESS",
	"youth": "YOUTH DEVELOPMENT",
	"finances": "FINANCES",
	"brand": "BRAND EXPOSURE",
}
const CATEGORY_ORDER := ["domestic", "continental", "youth", "finances", "brand"]


static func club_prestige(catalog: TeamCatalog, career: Career,
		club_id = "") -> int:
	var cid := str(club_id)
	if cid.is_empty() and career != null:
		cid = career.club_id
	var tier := 1
	var country := ""
	var top11 := 65.0
	if catalog != null and cid.is_valid_int():
		var club := catalog.career_club(int(cid))
		if not club.is_empty():
			var lid := career.league_id if (career != null and cid == career.club_id
				and not career.league_id.is_empty()) else str(club.get("league_id", ""))
			var league := catalog.league_by_id(lid)
			tier = maxi(1, int(league.get("tier", club.get("tier", 1))))
			country = str(catalog.country_by_id(int(league.get("country_id", 0))).get(
				"name", club.get("country_name", "")))
		var players: Array = []
		if career != null:
			players = CareerSquad.roster(catalog, career, int(cid), false)
		else:
			players = catalog.career_squad(int(cid), false)
		if not players.is_empty():
			top11 = CareerSeason.squad_strength(players)
	var tier_bonus := 8.0 if tier <= 1 else (0.0 if tier == 2 else (-8.0 if tier == 3 else -14.0))
	var assoc_bonus := 6.0 if country in CareerFinances.TOP5_COUNTRIES else (
		2.0 if country in CareerFinances.UEFA_TOP15_COUNTRIES else 0.0)
	return clampi(int(roundf((top11 - 45.0) * 1.9 + tier_bonus + assoc_bonus)), 15, 98)


static func trust_verdict(trust: int) -> String:
	if trust >= 85:
		return UiText.t("career.board.verdict.exceeding")
	if trust >= 65:
		return UiText.t("career.board.verdict.on_track")
	if trust >= 50:
		return UiText.t("career.board.verdict.steady")
	if trust >= 40:
		return UiText.t("career.board.verdict.at_risk")
	return UiText.t("career.board.verdict.critical")


static func authority(career: Career, catalog: TeamCatalog = null) -> int:
	if career == null:
		return 50
	if not career.data.has("manager_authority"):
		var prestige := club_prestige(catalog, career) if not bool(career.data.get("unemployed", false)) else 55
		career.data["manager_authority"] = clampi(prestige - 10, 25, 65)
	return clampi(int(career.data.get("manager_authority", 50)), 0, 100)


static func adjust_authority(career: Career, delta: int) -> int:
	if career == null:
		return 50
	var cur := authority(career)
	var next := clampi(cur + delta, 0, 100)
	career.data["manager_authority"] = next
	return next


static func trust(career: Career, catalog: TeamCatalog = null) -> int:
	if career == null or bool(career.data.get("unemployed", false)):
		return 0
	var board := ensure_initialized(career, catalog)
	return clampi(int(board.get("trust", START_TRUST)), 0, 100)


static func init_for_club(career: Career, catalog: TeamCatalog,
		remaining_ratio := 1.0) -> Dictionary:
	if career == null or bool(career.data.get("unemployed", false)) or career.club_id.is_empty():
		return {}
	var ratio := clampf(remaining_ratio, 0.15, 1.0)
	var prestige := club_prestige(catalog, career, career.club_id)
	if not career.data.has("manager_authority"):
		career.data["manager_authority"] = clampi(prestige - 10, 25, 65)

	var priorities := _category_priorities(prestige)
	var objectives := _generate_objectives(career, catalog, prestige, priorities, ratio)
	var board := {
		"trust": START_TRUST,
		"season_start": career.season_start,
		"starting_weekly_wage": CareerFinances.current_weekly_wage_bill(career),
		"warning_sent": false,
		"final_warning_sent": false,
		"retention_offered_season": "",
		"last_monthly_eval": career.date.substr(0, 7),
		"auth_bonus_this_season": 0,
		"unbeaten_streak": 0,
		"best_unbeaten_streak": 0,
		"home_wins": 0,
		"top4_wins": 0,
		"youth_signed": 0,
		"youth_promoted": 0,
		"youth_appearances": 0,
		"star_signed": false,
		"category_priorities": priorities,
		"objectives": objectives,
	}
	career.data["board"] = board
	return board


static func ensure_initialized(career: Career, catalog: TeamCatalog = null) -> Dictionary:
	if career == null:
		return {}
	if not career.data.has("manager_authority"):
		var prestige := club_prestige(catalog, career) if not bool(career.data.get("unemployed", false)) else 55
		career.data["manager_authority"] = clampi(prestige - 10, 25, 65)
	if bool(career.data.get("unemployed", false)) or career.club_id.is_empty():
		return {}
	var existing = career.data.get("board")
	if existing is Dictionary and (existing as Dictionary).has("trust") \
			and (existing as Dictionary).get("objectives") is Array:
		var board: Dictionary = existing
		if not board.has("category_priorities") or not (board["category_priorities"] is Dictionary):
			board["category_priorities"] = _category_priorities(club_prestige(catalog, career))
		return board
	return init_for_club(career, catalog, 1.0)


static func on_match_played(career: Career, catalog: TeamCatalog,
		fixture: Dictionary, score: Dictionary, setup: Dictionary = {},
		extra_trust_delta: int = 0) -> Dictionary:
	if career == null or bool(career.data.get("unemployed", false)) or career.club_id.is_empty():
		return {"sacked": false, "trust": 0, "authority": authority(career, catalog)}
	var board := ensure_initialized(career, catalog)
	var home_id := str(fixture.get("home", ""))
	var away_id := str(fixture.get("away", ""))
	if career.club_id != home_id and career.club_id != away_id:
		return {"sacked": false, "trust": int(board["trust"]), "authority": authority(career, catalog)}

	var is_home := career.club_id == home_id
	var opp_id := away_id if is_home else home_id
	var outcome := CareerFinances._match_outcome(score, is_home)
	var comp_info := CareerFinances._competition_info(career, fixture)
	var comp_kind := str(comp_info.get("kind", "league"))

	var own_prestige := club_prestige(catalog, career, career.club_id)
	var opp_prestige := club_prestige(catalog, career, opp_id) if opp_id.is_valid_int() else own_prestige
	var p_diff := opp_prestige - own_prestige

	# Track streaks, home wins, top-4 wins, youth appearances.
	if outcome == "W" or outcome == "D":
		board["unbeaten_streak"] = int(board.get("unbeaten_streak", 0)) + 1
		board["best_unbeaten_streak"] = maxi(
			int(board.get("best_unbeaten_streak", 0)), int(board["unbeaten_streak"]))
	else:
		board["unbeaten_streak"] = 0

	if comp_kind == "league" and is_home and outcome == "W":
		board["home_wins"] = int(board.get("home_wins", 0)) + 1

	if outcome == "W" and _is_top4_opponent(career, opp_id):
		board["top4_wins"] = int(board.get("top4_wins", 0)) + 1

	board["youth_appearances"] = int(board.get("youth_appearances", 0)) \
		+ _count_youth_appearances(career, setup, is_home)

	# Shift TRUST based on match result and opponent strength.
	var delta := 0
	if outcome == "W":
		delta = 3 if p_diff >= 8 else (2 if p_diff >= 2 else 1)
		if comp_kind == "cup" or comp_kind == "continental":
			delta += 1
	elif outcome == "D":
		if p_diff >= 6:
			delta = 1
		elif p_diff <= -6:
			delta = -1
	else:
		delta = -4 if p_diff <= -8 else (-3 if p_diff <= -2 else -2)
		if comp_kind == "cup":
			delta -= 2

	board["trust"] = clampi(int(board.get("trust", START_TRUST)) + delta + extra_trust_delta, 0, 100)

	# Mid-season AUTH bonus (+1 on 8+ unbeaten or +15 prestige upset, capped at +3/season).
	var bonus_used := int(board.get("auth_bonus_this_season", 0))
	if bonus_used < MAX_AUTH_BONUS_PER_SEASON:
		var streak_hit := int(board["unbeaten_streak"]) == 8
		var upset_hit := outcome == "W" and p_diff >= 15
		if streak_hit or upset_hit:
			adjust_authority(career, 1)
			board["auth_bonus_this_season"] = bonus_used + 1

	_refresh_objectives(career, catalog, board, false)
	_check_warnings(career, board)

	var sacked := _should_sack_midseason(career, board)
	return {
		"sacked": sacked,
		"trust": int(board["trust"]),
		"authority": authority(career, catalog),
	}


static func on_transfer_signed(career: Career, catalog: TeamCatalog,
		player_overall: float) -> void:
	if career == null or bool(career.data.get("unemployed", false)) or career.club_id.is_empty():
		return
	var board := ensure_initialized(career, catalog)
	var objs: Array = board.get("objectives", [])
	for obj in objs:
		if obj is Dictionary and str(obj.get("kind", "")) == "sign_star":
			if player_overall >= float(obj.get("target", 80)):
				board["star_signed"] = true
	_refresh_objectives(career, catalog, board, false)


static func on_youth_event(career: Career, catalog: TeamCatalog,
		kind: String) -> void:
	if career == null or bool(career.data.get("unemployed", false)) or career.club_id.is_empty():
		return
	var board := ensure_initialized(career, catalog)
	if kind == "signed":
		board["youth_signed"] = int(board.get("youth_signed", 0)) + 1
	elif kind == "promoted":
		board["youth_promoted"] = int(board.get("youth_promoted", 0)) + 1
	_refresh_objectives(career, catalog, board, false)


static func process_due(career: Career, catalog: TeamCatalog,
		reference_date := "") -> Array:
	if career == null or bool(career.data.get("unemployed", false)) or career.club_id.is_empty():
		return []
	var board := ensure_initialized(career, catalog)
	var ref := str(reference_date).substr(0, 10) if not str(reference_date).is_empty() else career.date
	if ref.length() < 7:
		return []
	var ref_month := ref.substr(0, 7)
	var last_eval := str(board.get("last_monthly_eval", "")).substr(0, 7)
	if last_eval.is_empty():
		board["last_monthly_eval"] = ref_month
		return []
	if ref_month <= last_eval:
		return []

	board["last_monthly_eval"] = ref_month
	_refresh_objectives(career, catalog, board, false)

	var league_played := _league_matches_played(career)
	var weighted_score := 0.0
	for obj in board.get("objectives", []):
		if not (obj is Dictionary):
			continue
		var cat := str(obj.get("category", ""))
		if cat == "domestic" and str(obj.get("kind", "")).begins_with("cup"):
			pass
		elif cat == "domestic" and league_played < 5:
			continue
		var w := float(PRIORITY_WEIGHTS.get(str(obj.get("priority", "medium")), 1.0))
		var st := str(obj.get("status", "on_track"))
		if st == "exceeded" or st == "completed":
			weighted_score += 1.2 * w
		elif st == "on_track":
			weighted_score += 0.3 * w
		elif st == "at_risk":
			weighted_score -= 1.0 * w
		elif st == "failed":
			weighted_score -= 2.0 * w

	var shift := clampi(int(roundf(weighted_score)), -6, 5)
	board["trust"] = clampi(int(board.get("trust", START_TRUST)) + shift, 0, 100)
	_check_warnings(career, board)
	return []


static func evaluate_season(career: Career, catalog: TeamCatalog,
		review: Dictionary) -> Dictionary:
	if career == null or bool(career.data.get("unemployed", false)) or career.club_id.is_empty():
		return {"sacked": false, "trust": 0, "authority": authority(career, catalog)}
	var board := ensure_initialized(career, catalog)
	_refresh_objectives(career, catalog, board, true, review)

	var final_delta := 0.0
	var all_critical_met := true
	var has_critical := false
	for obj in board.get("objectives", []):
		if not (obj is Dictionary):
			continue
		var prio := str(obj.get("priority", "medium"))
		var w := float(PRIORITY_WEIGHTS.get(prio, 1.0))
		var st := str(obj.get("status", "partial"))
		if prio == "critical":
			has_critical = true
			if st not in ["completed", "exceeded"]:
				all_critical_met = false
		if st == "exceeded" or st == "completed":
			final_delta += 3.0 * w
		elif st == "partial":
			final_delta -= 1.0 * w
		elif st == "failed":
			final_delta -= 5.0 * w

	board["trust"] = clampi(int(board.get("trust", START_TRUST)) + int(roundf(final_delta)), 0, 100)

	# Update persistent career AUTH based on season achievements.
	var auth_delta := 0
	var standings = review.get("standings", [])
	var final_pos := _club_position_in(standings, career.club_id)
	var meta := CareerFinances._club_league_meta(career, catalog)
	var tier := int(meta.get("tier", 1))
	var country := str(meta.get("country_name", ""))
	if final_pos == 1:
		auth_delta += 8 if (tier <= 1 and country in CareerFinances.TOP5_COUNTRIES) else (
			6 if tier <= 1 else 4)
	var movement = review.get("movement")
	if str(movement) == "up":
		auth_delta += 5
	elif str(movement) == "down":
		auth_delta -= 7
	if CareerSummary._count_domestic_cups_won(career) > 0:
		auth_delta += 4
	if CareerSummary._count_continental_cups_won(career) > 0:
		auth_delta += 9
	if has_critical and all_critical_met:
		auth_delta += 3

	var new_auth := adjust_authority(career, auth_delta)
	var cur_trust := int(board["trust"])
	return {
		"trust": cur_trust,
		"verdict": trust_verdict(cur_trust),
		"authority": new_auth,
		"auth_delta": auth_delta,
		"sacked": cur_trust < ENDSEASON_SACK_TRUST,
	}


static func snapshot(career: Career, catalog: TeamCatalog = null) -> Dictionary:
	if career == null:
		return {}
	var auth := authority(career, catalog)
	if bool(career.data.get("unemployed", false)) or career.club_id.is_empty():
		return {
			"unemployed": true,
			"trust": 0,
			"verdict": UiText.t("career.board.verdict.unemployed"),
			"authority": auth,
			"club_prestige": 0,
			"categories": [],
			"featured_objectives": [],
		}
	var board := ensure_initialized(career, catalog)
	_refresh_objectives(career, catalog, board, false)
	var t := clampi(int(board.get("trust", START_TRUST)), 0, 100)
	var priorities: Dictionary = board.get("category_priorities", {})
	var objs: Array = board.get("objectives", [])

	var grouped := {}
	for obj in objs:
		if not (obj is Dictionary):
			continue
		var cat := str(obj.get("category", "domestic"))
		if not grouped.has(cat):
			grouped[cat] = []
		(grouped[cat] as Array).append((obj as Dictionary).duplicate(true))

	var categories: Array = []
	for cat in CATEGORY_ORDER:
		if not grouped.has(cat):
			continue
		var list: Array = grouped[cat]
		var prio := str(priorities.get(cat, str((list[0] as Dictionary).get("priority", "medium"))))
		var cat_label: String = UiText.t("career.board.cat.%s" % str(cat)) if CATEGORY_LABELS.has(cat) \
			else str(cat).to_upper()
		var prio_label: String = UiText.t("career.board.priority.%s" % prio) \
			if PRIORITY_WEIGHTS.has(prio) else prio.replace("_", " ").to_upper()
		categories.append({
			"id": cat,
			"label": cat_label,
			"priority": prio,
			"priority_label": prio_label,
			"status": _aggregate_category_status(list),
			"objectives": list,
		})

	var sorted_objs: Array = []
	for obj in objs:
		if obj is Dictionary:
			sorted_objs.append((obj as Dictionary).duplicate(true))
	sorted_objs.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var pa := int(PRIORITY_ORDER.get(str(a.get("priority", "medium")), 9))
		var pb := int(PRIORITY_ORDER.get(str(b.get("priority", "medium")), 9))
		if pa != pb:
			return pa < pb
		return str(a.get("id", "")) < str(b.get("id", "")))

	return {
		"unemployed": false,
		"trust": t,
		"verdict": trust_verdict(t),
		"authority": auth,
		"club_prestige": club_prestige(catalog, career, career.club_id),
		"categories": categories,
		"featured_objectives": sorted_objs.slice(0, mini(3, sorted_objs.size())),
	}


# --- internal generation & evaluation --------------------------------------

static func _category_priorities(prestige: int) -> Dictionary:
	if prestige >= 80:
		return {
			"domestic": "critical",
			"continental": "critical",
			"brand": "high",
			"finances": "medium",
			"youth": "low",
		}
	if prestige >= 65:
		return {
			"domestic": "critical",
			"continental": "high",
			"finances": "high",
			"youth": "medium",
			"brand": "medium",
		}
	return {
		"domestic": "critical",
		"continental": "medium",
		"youth": "high",
		"finances": "high",
		"brand": "low",
	}


static func _generate_objectives(career: Career, catalog: TeamCatalog,
		prestige: int, priorities: Dictionary, ratio: float) -> Array:
	var objs: Array = []
	var league_rank_info := _club_strength_rank_in_league(career, catalog)
	var rank := int(league_rank_info["rank"])
	var total := maxi(2, int(league_rank_info["total"]))
	var frac := float(rank) / float(total)
	var meta := CareerFinances._club_league_meta(career, catalog)
	var tier := int(meta.get("tier", 1))
	var dom_prio := str(priorities.get("domestic", "critical"))

	# 1. Domestic — League
	var promo_places := CareerPyramids.promotion_places(career.league_id)
	var rel_places := CareerPyramids.relegation_places(career.league_id)
	if tier > 1 and rank <= maxi(2, promo_places):
		var p_n := maxi(1, promo_places)
		objs.append(_make_obj("obj-dom-league", "domestic", dom_prio, "gain_promotion",
			"Achieve promotion (Top %d)" % p_n, p_n,
			"career.board.obj.gain_promotion", {"places": p_n}))
	elif rank <= 2 and tier <= 1:
		objs.append(_make_obj("obj-dom-league", "domestic", dom_prio, "win_league",
			"Win the league title", 1,
			"career.board.obj.win_league", {}))
	elif frac <= 0.25:
		var top_n := mini(4, maxi(2, total / 4))
		objs.append(_make_obj("obj-dom-league", "domestic", dom_prio, "top_four",
			"Finish in the top %d" % top_n, top_n,
			"career.board.obj.top_four", {"places": top_n}))
	elif frac <= 0.55:
		var half := int(ceil(float(total) * 0.5))
		objs.append(_make_obj("obj-dom-league", "domestic", dom_prio, "top_half",
			"Finish in the top half (Top %d)" % half, half,
			"career.board.obj.top_half", {"places": half}))
	else:
		var safe_pos := maxi(1, total - maxi(1, rel_places))
		objs.append(_make_obj("obj-dom-league", "domestic", dom_prio, "avoid_relegation",
			"Avoid relegation (Finish %dth or higher)" % safe_pos, safe_pos,
			"career.board.obj.avoid_relegation", {"position": safe_pos}))

	# Domestic — Cup (if country has a cup in competitions)
	var cup := _primary_cup(career)
	if not cup.is_empty():
		var cup_id := str(cup.get("id", ""))
		var raw_cup_label := TournamentNames.label(cup_id, str(cup.get("label", "")))
		var cup_label := raw_cup_label if not raw_cup_label.is_empty() else "Domestic Cup"
		var cup_param = raw_cup_label if not raw_cup_label.is_empty() \
			else {"_k": "career.board.fallback.domestic_cup"}
		if rank <= 2:
			objs.append(_make_obj("obj-dom-cup", "domestic", "high", "cup_win",
				"Win the %s" % cup_label, 4,
				"career.board.obj.cup_win", {"cup": cup_param}))
		elif frac <= 0.30:
			objs.append(_make_obj("obj-dom-cup", "domestic", "medium", "cup_semi",
				"Reach the %s Semi-Finals" % cup_label, 3,
				"career.board.obj.cup_semi", {"cup": cup_param}))
		elif frac <= 0.60:
			objs.append(_make_obj("obj-dom-cup", "domestic", "low", "cup_quarter",
				"Reach the %s Quarter-Finals" % cup_label, 2,
				"career.board.obj.cup_quarter", {"cup": cup_param}))
		else:
			objs.append(_make_obj("obj-dom-cup", "domestic", "very_low", "cup_round_of_16",
				"Reach the %s Round of 16" % cup_label, 1,
				"career.board.obj.cup_round_of_16", {"cup": cup_param}))

	# 2. Continental (ONLY if participating!)
	var cont_comp := _club_continental_comp(career)
	if not cont_comp.is_empty():
		var cont_label := TournamentNames.label(cont_comp, cont_comp)
		var cont_prio := str(priorities.get("continental", "high"))
		if prestige >= 86:
			objs.append(_make_obj("obj-cont-main", "continental", cont_prio, "continental_win",
				"Win the %s" % cont_label, 1,
				"career.board.obj.continental_win", {"competition": cont_label}))
		elif prestige >= 74:
			objs.append(_make_obj("obj-cont-main", "continental", cont_prio, "continental_top_8",
				"Reach %s Quarter-Finals / Top 8" % cont_label, 8,
				"career.board.obj.continental_top_8", {"competition": cont_label}))
		else:
			objs.append(_make_obj("obj-cont-main", "continental", cont_prio, "continental_top_24",
				"Qualify for %s Knockout Phase (Top 24)" % cont_label, 24,
				"career.board.obj.continental_top_24", {"competition": cont_label}))

	# 3. Youth Development
	var youth_prio := str(priorities.get("youth", "medium"))
	var sign_target := maxi(1, int(roundf((3.0 if youth_prio in ["critical", "high"] else 2.0) * ratio)))
	objs.append(_make_obj("obj-youth-sign", "youth", youth_prio, "youth_sign",
		"Sign %d youth academy %s" % [sign_target, "prospect" if sign_target == 1 else "prospects"],
		sign_target,
		"career.board.obj.youth_sign",
		{"prospects": {"_plural": "career.board.obj.youth_prospects", "_count": sign_target}}))
	var play_base := 12.0 if youth_prio in ["critical", "high"] else 6.0
	var play_target := maxi(2, int(roundf(play_base * ratio)))
	objs.append(_make_obj("obj-youth-play", "youth", "medium" if youth_prio == "high" else "low",
		"youth_play", "Give academy graduates %d senior appearances" % play_target, play_target,
		"career.board.obj.youth_play",
		{"appearances": {"_plural": "career.board.obj.youth_appearances", "_count": play_target}}))
	if youth_prio in ["critical", "high", "medium"]:
		objs.append(_make_obj("obj-youth-promote", "youth", youth_prio, "youth_promote",
			"Promote 1 youth player to the first team", 1,
			"career.board.obj.youth_promote", {}))

	# 4. Finances
	var fin_prio := str(priorities.get("finances", "medium"))
	var profit_target := CareerFinances._round_1000(
		maxf(500_000.0, float(CareerFinances.total_pool(career, catalog)) * 0.08 * ratio))
	objs.append(_make_obj("obj-fin-profit", "finances", fin_prio, "finish_profit",
		"Finish season with at least %s profit" % UiText.format_money(profit_target), profit_target,
		"career.board.obj.finish_profit", {"amount": {"_money": profit_target}}))
	var wage_cap_pct := 15 if fin_prio in ["critical", "high"] else 20
	objs.append(_make_obj("obj-fin-wage", "finances", "medium", "wage_growth_cap",
		"Keep weekly wage growth within +%d%%" % wage_cap_pct, wage_cap_pct,
		"career.board.obj.wage_growth_cap", {"percent": wage_cap_pct}))

	# 5. Brand Exposure (strictly measurable gameplay goals)
	var brand_prio := str(priorities.get("brand", "medium"))
	var home_target := maxi(2, int(roundf((10.0 if prestige >= 75 else 6.0) * ratio)))
	objs.append(_make_obj("obj-brand-home", "brand", brand_prio, "home_wins",
		"Win %d home league matches" % home_target, home_target,
		"career.board.obj.home_wins",
		{"matches": {"_plural": "career.board.obj.home_league_matches", "_count": home_target}}))
	var streak_target := maxi(3, int(roundf((6.0 if prestige >= 78 else 4.0) * ratio)))
	objs.append(_make_obj("obj-brand-streak", "brand", "medium" if brand_prio == "high" else "low",
		"unbeaten_streak", "Go %d consecutive matches unbeaten" % streak_target, streak_target,
		"career.board.obj.unbeaten_streak",
		{"matches": {"_plural": "career.board.obj.consecutive_matches", "_count": streak_target}}))
	if ratio >= 0.35 and prestige >= 68:
		var players := CareerSquad.roster(catalog, career, int(career.club_id), false) \
			if catalog != null and career.club_id.is_valid_int() else []
		var top11 := int(roundf(CareerSeason.squad_strength(players))) if not players.is_empty() else 75
		var star_ovr := maxi(80, top11 + 2) if prestige >= 80 else (top11 + 2)
		objs.append(_make_obj("obj-brand-star", "brand", brand_prio, "sign_star",
			"Sign a marquee player (OVR %d+)" % star_ovr, star_ovr,
			"career.board.obj.sign_star", {"ovr": star_ovr}))

	return objs


static func _make_obj(id: String, category: String, priority: String,
		kind: String, title: String, target: int,
		title_key := "", title_params: Dictionary = {}) -> Dictionary:
	return {
		"id": id,
		"category": category,
		"priority": priority,
		"kind": kind,
		"title": title,
		"title_key": title_key,
		"title_params": title_params.duplicate(true),
		"target": target,
		"progress": 0,
		"status": "on_track",
	}


static func _refresh_objectives(career: Career, catalog: TeamCatalog,
		board: Dictionary, is_final: bool, review: Dictionary = {}) -> void:
	var table: Array = review.get("standings", []) if not review.is_empty() \
		else CareerFactory.standings(career, {})
	var pos := _club_position_in(table, career.club_id)
	var league_played := _league_matches_played(career)
	var fin_snap := CareerFinances.snapshot(career, catalog)
	var profit := int(fin_snap.get("profit", 0))
	var start_wage := maxi(1, int(board.get("starting_weekly_wage",
		CareerFinances.current_weekly_wage_bill(career))))
	var cur_wage := CareerFinances.current_weekly_wage_bill(career)
	var wage_growth_pct := int(roundf(float(cur_wage - start_wage) / float(start_wage) * 100.0))

	for obj in board.get("objectives", []):
		if not (obj is Dictionary):
			continue
		var kind := str(obj.get("kind", ""))
		var target := int(obj.get("target", 1))
		match kind:
			"win_league", "top_four", "top_half", "avoid_relegation", "gain_promotion":
				obj["progress"] = pos
				if league_played == 0 and not is_final:
					obj["status"] = "on_track"
				elif pos > 0 and pos <= target:
					obj["status"] = "completed" if is_final else (
						"exceeded" if pos < target else "on_track")
				elif pos > 0 and pos <= target + 2:
					obj["status"] = "partial" if is_final else "at_risk"
				else:
					obj["status"] = "failed" if is_final else "at_risk"
			"cup_win", "cup_semi", "cup_quarter", "cup_round_of_16":
				var stage_lvl := _cup_progress_level(career)
				obj["progress"] = stage_lvl
				if stage_lvl >= target:
					obj["status"] = "completed"
				elif _is_eliminated_from_cup(career) or is_final:
					obj["status"] = "partial" if stage_lvl >= target - 1 and target > 1 else "failed"
				else:
					obj["status"] = "on_track"
			"continental_win", "continental_top_8", "continental_top_24":
				var won := CareerSummary._count_continental_cups_won(career) > 0
				obj["progress"] = 1 if won else 0
				if won:
					obj["status"] = "completed"
				elif is_final:
					obj["status"] = "failed"
				else:
					obj["status"] = "on_track"
			"youth_sign":
				var p := int(board.get("youth_signed", 0))
				obj["progress"] = p
				obj["status"] = _count_status(p, target, is_final)
			"youth_promote":
				var p := int(board.get("youth_promoted", 0))
				obj["progress"] = p
				obj["status"] = _count_status(p, target, is_final)
			"youth_play":
				var p := int(board.get("youth_appearances", 0))
				obj["progress"] = p
				obj["status"] = _count_status(p, target, is_final)
			"finish_profit":
				obj["progress"] = profit
				if profit >= target:
					obj["status"] = "completed" if is_final else "on_track"
				elif profit >= 0:
					obj["status"] = "partial" if is_final else "on_track"
				else:
					obj["status"] = "failed" if is_final else "at_risk"
			"wage_growth_cap":
				obj["progress"] = wage_growth_pct
				if wage_growth_pct <= target:
					obj["status"] = "completed" if is_final else "on_track"
				elif wage_growth_pct <= target + 10:
					obj["status"] = "partial" if is_final else "at_risk"
				else:
					obj["status"] = "failed" if is_final else "at_risk"
			"home_wins":
				var p := int(board.get("home_wins", 0))
				obj["progress"] = p
				obj["status"] = _count_status(p, target, is_final)
			"unbeaten_streak":
				var p := int(board.get("best_unbeaten_streak", 0))
				obj["progress"] = p
				obj["status"] = _count_status(p, target, is_final)
			"sign_star":
				var done := bool(board.get("star_signed", false))
				obj["progress"] = 1 if done else 0
				obj["status"] = "completed" if done else ("failed" if is_final else "on_track")
			"beat_rivals_top":
				var p := int(board.get("top4_wins", 0))
				obj["progress"] = p
				obj["status"] = _count_status(p, target, is_final)


static func _count_status(progress: int, target: int, is_final: bool) -> String:
	if progress >= target:
		return "completed"
	if is_final:
		return "partial" if progress * 2 >= target else "failed"
	return "on_track"


static func _check_warnings(career: Career, board: Dictionary) -> void:
	var t := int(board.get("trust", START_TRUST))
	if t < FINAL_WARNING_TRUST and not bool(board.get("final_warning_sent", false)):
		board["final_warning_sent"] = true
		board["warning_sent"] = true
		CareerInbox.post(career, {
			"tab": CareerInbox.TAB_EMAIL,
			"date": career.date,
			"sender": "Board of Directors",
			"sender_key": "career.inbox.sender.board",
			"sender_kind": "board",
			"subject": "Final warning: manager position under review",
			"subject_key": "career.board.email.final_warning.subject",
			"body": "The Board has lost patience with recent results and our standing against seasonal expectations. Your position is at immediate risk if performances do not improve.",
			"body_key": "career.board.email.final_warning.body",
			"category": "board.final_warning",
			"source_key": "board.final_warning:%s:%s" % [career.club_id, career.season_start],
			"stops_sim": true,
			"action": {
				"kind": "navigate",
				"label": "VIEW EXPECTATIONS",
				"label_key": "career.inbox.action.view_expectations",
				"route": {"tab": "office", "view": "board", "subtab": ""},
			},
		})
	elif t < WARNING_TRUST and not bool(board.get("warning_sent", false)):
		board["warning_sent"] = true
		CareerInbox.post(career, {
			"tab": CareerInbox.TAB_EMAIL,
			"date": career.date,
			"sender": "Board of Directors",
			"sender_key": "career.inbox.sender.board",
			"sender_kind": "board",
			"subject": "Board concern over club form",
			"subject_key": "career.board.email.warning.subject",
			"body": "The Board is growing concerned with our progress toward this season's targets. We expect a clear turnaround over the coming fixtures.",
			"body_key": "career.board.email.warning.body",
			"category": "board.warning",
			"source_key": "board.warning:%s:%s" % [career.club_id, career.season_start],
			"stops_sim": true,
			"action": {
				"kind": "navigate",
				"label": "VIEW EXPECTATIONS",
				"label_key": "career.inbox.action.view_expectations",
				"route": {"tab": "office", "view": "board", "subtab": ""},
			},
		})


static func _should_sack_midseason(career: Career, board: Dictionary) -> bool:
	var t := int(board.get("trust", START_TRUST))
	if t >= MIDSEASON_SACK_TRUST:
		return false
	var total_league := _total_league_matches(career)
	var min_matches := maxi(10, int(ceil(float(total_league) * 0.30)))
	var played := _league_matches_played(career)
	return played >= min_matches


static func _total_league_matches(career: Career) -> int:
	var count := 0
	for f in career.schedule:
		if not (f is Dictionary):
			continue
		var comp := str(f.get("competition", career.league_id))
		if comp != career.league_id:
			continue
		if str(f.get("home", "")) == career.club_id or str(f.get("away", "")) == career.club_id:
			count += 1
	return count


static func _league_matches_played(career: Career) -> int:
	var count := 0
	for f in career.schedule:
		if not (f is Dictionary):
			continue
		var comp := str(f.get("competition", career.league_id))
		if comp != career.league_id:
			continue
		if str(f.get("home", "")) != career.club_id and str(f.get("away", "")) != career.club_id:
			continue
		if career.results.has(str(f.get("id", ""))):
			count += 1
	return count


static func _club_position_in(standings, club_id: String) -> int:
	if not (standings is Array):
		return 0
	for idx in range((standings as Array).size()):
		var row = standings[idx]
		if row is Dictionary and str(row.get("club_id", row.get("id", ""))) == club_id:
			return int(row.get("position", idx + 1))
	return 0


static func _is_top4_opponent(career: Career, opp_id: String) -> bool:
	if opp_id.is_empty():
		return false
	var table := CareerFactory.standings(career, {})
	var pos := _club_position_in(table, opp_id)
	return pos > 0 and pos <= 4


static func _count_youth_appearances(career: Career, setup: Dictionary, is_home: bool) -> int:
	var gen = career.data.get("generated_players")
	if not (gen is Dictionary) or (gen as Dictionary).is_empty():
		return 0
	var count := 0
	var key := "home_lineup" if is_home else "away_lineup"
	var lineup = setup.get(key)
	if lineup is Dictionary:
		for slot in lineup.get("slots", []):
			var pid := str((slot as Dictionary).get("player", {}).get("id", ""))
			if (gen as Dictionary).has(pid):
				count += 1
		return count
	for pid in career.lineup:
		if (gen as Dictionary).has(str(pid)):
			count += 1
	return count


static func _club_strength_rank_in_league(career: Career, catalog: TeamCatalog) -> Dictionary:
	var ids: Array = career.league_club_ids.duplicate()
	if ids.is_empty() and catalog != null:
		for t in catalog.all_teams_for_league(career.league_id):
			ids.append(str(t.get("id", "")))
	if not ids.has(career.club_id):
		ids.append(career.club_id)
	var bs := catalog.batch_club_strengths(ids) if catalog != null else {}
	var scores: Array = []
	for cid in ids:
		var k := str(cid)
		var s := float(bs.get(k, 60.0)) if k.is_valid_int() else 60.0
		scores.append({"id": k, "score": s})
	scores.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if not is_equal_approx(float(a["score"]), float(b["score"])):
			return float(a["score"]) > float(b["score"])
		return str(a["id"]) < str(b["id"]))
	var rank := scores.size()
	for i in range(scores.size()):
		if str(scores[i]["id"]) == career.club_id:
			rank = i + 1
			break
	return {"rank": rank, "total": scores.size()}


static func _primary_cup(career: Career) -> Dictionary:
	var comps = career.data.get("competitions", [])
	if comps is Array:
		for entry in comps:
			if entry is Dictionary and str(entry.get("kind", "")) == "cup":
				return entry
	return {}


static func _club_continental_comp(career: Career) -> String:
	var cid := career.club_id
	var cont_all = career.data.get("continental", {})
	if cont_all is Dictionary:
		var season_block = (cont_all as Dictionary).get(career.season_start, {})
		if season_block is Dictionary:
			if str(season_block.get("qualifying_focus", "")) == cid \
					and not str(season_block.get("qualifying_competition", "")).is_empty():
				return str(season_block["qualifying_competition"])
			var comps = season_block.get("competitions", {})
			if comps is Dictionary:
				for comp_id in comps:
					var c = comps[comp_id]
					if not (c is Dictionary):
						continue
					var lp = (c as Dictionary).get("league_phase", [])
					if lp is Array and (lp as Array).has(cid):
						return str(comp_id)
			var confs = season_block.get("confederations", {})
			if confs is Dictionary:
				for conf_block in confs.values():
					if not (conf_block is Dictionary):
						continue
					var ccomps = (conf_block as Dictionary).get("competitions", {})
					if ccomps is Dictionary:
						for comp_id in ccomps:
							var c = ccomps[comp_id]
							if not (c is Dictionary):
								continue
							var entrants = (c as Dictionary).get("entrants", [])
							if entrants is Array and (entrants as Array).has(cid):
								return str(comp_id)
	for f in career.schedule:
		if not (f is Dictionary):
			continue
		if str(f.get("home", "")) != cid and str(f.get("away", "")) != cid:
			continue
		var comp := str(f.get("competition", ""))
		var stage := str(f.get("stage", ""))
		if comp in ["CL", "EL", "UCOL", "UCL", "UEL", "UECL"] \
				or stage.begins_with("euro") or not str(f.get("confederation", "")).is_empty():
			return comp
	return ""


static func _cup_progress_level(career: Career) -> int:
	var cup := _primary_cup(career)
	if cup.is_empty():
		return 0
	if str(cup.get("winner", "")) == career.club_id:
		return 4
	var cid := str(cup.get("id", ""))
	var rounds: Array = cup.get("rounds", [])
	var max_round := 0
	for f in career.schedule:
		if not (f is Dictionary) or str(f.get("competition", "")) != cid:
			continue
		if str(f.get("home", "")) == career.club_id or str(f.get("away", "")) == career.club_id:
			max_round = maxi(max_round, int(f.get("stage_round", 1)))
	if max_round <= 0 or rounds.is_empty():
		return 0
	var rem := rounds.size() - max_round
	if rem <= 0:
		return 3
	if rem == 1:
		return 3
	if rem == 2:
		return 2
	return 1


static func _is_eliminated_from_cup(career: Career) -> bool:
	var cup := _primary_cup(career)
	if cup.is_empty():
		return false
	if str(cup.get("winner", "")) == career.club_id:
		return false
	var cid := str(cup.get("id", ""))
	var last_fix: Dictionary = {}
	for f in career.schedule:
		if not (f is Dictionary) or str(f.get("competition", "")) != cid:
			continue
		if str(f.get("home", "")) != career.club_id and str(f.get("away", "")) != career.club_id:
			continue
		if not career.results.has(str(f.get("id", ""))):
			return false
		last_fix = f
	if last_fix.is_empty():
		return false
	var sc = career.results.get(str(last_fix.get("id", "")), {})
	var is_home := str(last_fix.get("home", "")) == career.club_id
	return CareerFinances._match_outcome(sc, is_home) == "L"


static func _aggregate_category_status(objectives: Array) -> String:
	var any_failed := false
	var any_risk := false
	var all_done := not objectives.is_empty()
	for obj in objectives:
		var st := str((obj as Dictionary).get("status", "on_track"))
		if st == "failed":
			any_failed = true
			all_done = false
		elif st in ["at_risk", "partial"]:
			any_risk = true
			all_done = false
		elif st not in ["completed", "exceeded"]:
			all_done = false
	if all_done:
		return "completed"
	if any_failed:
		return "failed"
	if any_risk:
		return "at_risk"
	return "on_track"
