class_name CareerFinances
extends RefCounted
# Club two-budget financial model (transfer_budget + wage_budget, 52:1 slider),
# seasonal P&L (revenue, expenses, profit, club worth & forecast), transaction
# ledger + monthly rollups, season rollover and lazy v2 save migration.

const WAGE_MULTIPLIER := 52
const MIN_BASE_POOL := 1_000_000
const STARTING_POOL_RATIO := 0.25
const ROLLOVER_SQUAD_RATIO := 0.22
const TRANSFER_SHARE := 0.80
const WAGE_SHARE := 0.20
const MIN_WAGE_BUDGET := 2_000

const TOP5_COUNTRIES := ["England", "Spain", "Germany", "Italy", "France"]
const UEFA_TOP15_COUNTRIES := [
	"Portugal", "Netherlands", "Belgium", "Turkey", "Scotland",
	"Austria", "Switzerland", "Czech Republic", "Norway", "Denmark", "Greece",
]
const TRANSFER_KINDS := ["transfer_in", "transfer_out", "loan_in", "loan_out"]


static func init_for_club(career: Career, catalog: TeamCatalog = null,
		squad: Array = []) -> Dictionary:
	if career == null:
		return {}
	var players := squad
	if players.is_empty() and catalog != null and career.club_id.is_valid_int():
		players = CareerSquad.roster(catalog, career, int(career.club_id), false)
	var squad_value := _squad_market_value(career, players)
	var base_pool := maxi(MIN_BASE_POOL, _round_1000(float(squad_value) * STARTING_POOL_RATIO))
	var split := _split_pool(base_pool, MIN_WAGE_BUDGET)
	var fin := {
		"transfer_budget": int(split["transfer_budget"]),
		"wage_budget": int(split["wage_budget"]),
		"starting_transfer_budget": int(split["transfer_budget"]),
		"starting_wage_budget": int(split["wage_budget"]),
		"revenue": 0,
		"expenses": 0,
		"last_payroll_date": career.date,
		"last_tv_month": career.date.substr(0, 7),
		"next_ledger_id": 1,
		"ledger": [],
		"monthly_rollups": {},
	}
	career.data["finances"] = fin
	career.balance = int(fin["transfer_budget"])
	return fin


static func ensure_initialized(career: Career, catalog: TeamCatalog = null) -> Dictionary:
	if career == null:
		return {}
	var existing = career.data.get("finances")
	if existing is Dictionary and (existing as Dictionary).has("transfer_budget") \
			and (existing as Dictionary).has("wage_budget"):
		var fin: Dictionary = existing
		if not fin.has("starting_transfer_budget"):
			fin["starting_transfer_budget"] = int(fin["transfer_budget"])
		if not fin.has("starting_wage_budget"):
			fin["starting_wage_budget"] = int(fin["wage_budget"])
		if not fin.has("revenue"):
			fin["revenue"] = 0
		if not fin.has("expenses"):
			fin["expenses"] = 0
		if not fin.has("last_payroll_date") or str(fin["last_payroll_date"]).is_empty():
			fin["last_payroll_date"] = career.date
		if not fin.has("last_tv_month") or str(fin["last_tv_month"]).is_empty():
			fin["last_tv_month"] = career.date.substr(0, 7)
		if not fin.has("next_ledger_id"):
			fin["next_ledger_id"] = (fin.get("ledger", []) as Array).size() + 1 \
				if fin.get("ledger") is Array else 1
		if not (fin.get("ledger") is Array):
			fin["ledger"] = []
		if not (fin.get("monthly_rollups") is Dictionary):
			fin["monthly_rollups"] = {}
		career.balance = int(fin["transfer_budget"])
		return fin

	# Lazy migration of v2 saves that only carry career.balance.
	var pool := 0
	if career.balance != null:
		pool = maxi(0, int(career.balance))
	else:
		var players: Array = []
		if catalog != null and career.club_id.is_valid_int():
			players = CareerSquad.roster(catalog, career, int(career.club_id), false)
		pool = maxi(MIN_BASE_POOL, _round_1000(float(_squad_market_value(career, players)) * STARTING_POOL_RATIO))

	var min_wage := MIN_WAGE_BUDGET if pool >= MIN_WAGE_BUDGET * WAGE_MULTIPLIER else 0
	var split := _split_pool(pool, min_wage)
	var fin := {
		"transfer_budget": int(split["transfer_budget"]),
		"wage_budget": int(split["wage_budget"]),
		"starting_transfer_budget": int(split["transfer_budget"]),
		"starting_wage_budget": int(split["wage_budget"]),
		"revenue": 0,
		"expenses": 0,
		"last_payroll_date": career.date,
		"last_tv_month": career.date.substr(0, 7),
		"next_ledger_id": 1,
		"ledger": [],
		"monthly_rollups": {},
	}
	career.data["finances"] = fin
	_import_season_transfer_history(career, fin)
	career.balance = int(fin["transfer_budget"])
	return fin


static func transfer_budget(career: Career, catalog: TeamCatalog = null) -> int:
	if career == null:
		return 0
	var fin := ensure_initialized(career, catalog)
	return int(fin.get("transfer_budget", 0))


static func wage_budget(career: Career, catalog: TeamCatalog = null) -> int:
	if career == null:
		return 0
	var fin := ensure_initialized(career, catalog)
	return int(fin.get("wage_budget", 0))


static func total_pool(career: Career, catalog: TeamCatalog = null) -> int:
	if career == null:
		return 0
	var fin := ensure_initialized(career, catalog)
	return int(fin.get("transfer_budget", 0)) + int(fin.get("wage_budget", 0)) * WAGE_MULTIPLIER


static func allocate(career: Career, transfer_ratio: float) -> Dictionary:
	if career == null:
		return {"transfer_budget": 0, "wage_budget": 0, "pool": 0}
	var fin := ensure_initialized(career)
	var pool: int = maxi(0, int(fin.get("transfer_budget", 0))
		+ int(fin.get("wage_budget", 0)) * WAGE_MULTIPLIER)
	var preview := preview_allocate(pool, transfer_ratio)
	fin["transfer_budget"] = int(preview["transfer_budget"])
	fin["wage_budget"] = int(preview["wage_budget"])
	career.balance = int(fin["transfer_budget"])
	return preview


static func preview_allocate(pool: int, transfer_ratio: float) -> Dictionary:
	var safe_pool := maxi(0, pool)
	var ratio := clampf(transfer_ratio, 0.0, 1.0)
	var max_wage := int(floor(float(safe_pool) / float(WAGE_MULTIPLIER)))
	var new_wage := int(floor(float(safe_pool) * (1.0 - ratio) / float(WAGE_MULTIPLIER)))
	new_wage = clampi(new_wage, 0, max_wage)
	var new_transfer := safe_pool - new_wage * WAGE_MULTIPLIER
	return {
		"transfer_budget": new_transfer,
		"wage_budget": new_wage,
		"pool": safe_pool,
		"transfer_ratio": float(new_transfer) / float(safe_pool) if safe_pool > 0 else 1.0,
	}


static func can_afford_transfer(career: Career, amount: int) -> bool:
	if career == null:
		return false
	if amount <= 0:
		return true
	return amount <= transfer_budget(career)


static func can_afford_wage(career: Career, delta_weekly_wage: int) -> bool:
	if career == null:
		return false
	if delta_weekly_wage <= 0:
		return true
	return delta_weekly_wage <= wage_budget(career)


static func spend_transfer(career: Career, amount: int, kind: String = "transfer_in",
		meta: Dictionary = {}) -> bool:
	if career == null:
		return false
	var cost := maxi(0, amount)
	var fin := ensure_initialized(career)
	if cost > int(fin.get("transfer_budget", 0)):
		return false
	fin["transfer_budget"] = int(fin.get("transfer_budget", 0)) - cost
	fin["expenses"] = int(fin.get("expenses", 0)) + cost
	career.balance = int(fin["transfer_budget"])
	if cost > 0 or kind in ["transfer_in", "loan_in", "scout_hire"]:
		_append_ledger(career, fin, kind, -cost, meta)
	return true


static func credit_transfer(career: Career, amount: int, kind: String = "transfer_out",
		meta: Dictionary = {}) -> void:
	if career == null:
		return
	var gain := maxi(0, amount)
	var fin := ensure_initialized(career)
	fin["transfer_budget"] = int(fin.get("transfer_budget", 0)) + gain
	fin["revenue"] = int(fin.get("revenue", 0)) + gain
	career.balance = int(fin["transfer_budget"])
	if gain > 0 or kind in ["transfer_out", "loan_out"]:
		_append_ledger(career, fin, kind, gain, meta)


static func adjust_wage_budget(career: Career, delta_weekly_wage: int) -> void:
	if career == null or delta_weekly_wage == 0:
		return
	var fin := ensure_initialized(career)
	fin["wage_budget"] = maxi(0, int(fin.get("wage_budget", 0)) - delta_weekly_wage)


static func grant_board_bonus(career: Career, amount: int, meta: Dictionary = {}) -> void:
	if career == null:
		return
	var bonus := maxi(0, amount)
	if bonus <= 0:
		return
	var fin := ensure_initialized(career)
	fin["transfer_budget"] = int(fin.get("transfer_budget", 0)) + bonus
	career.balance = int(fin["transfer_budget"])
	var entry_meta := meta.duplicate()
	if str(entry_meta.get("label", "")).is_empty():
		entry_meta["label"] = "Board Budget Injection"
		if str(entry_meta.get("label_key", "")).is_empty():
			entry_meta["label_key"] = "career.finances.ledger.board_bonus"
	_append_ledger(career, fin, "board_bonus", bonus, entry_meta)


static func current_weekly_wage_bill(career: Career) -> int:
	if career == null:
		return 0
	var total := CareerYouthAcademy.total_weekly_wages(career)
	var contracts: Dictionary = career.player_contracts
	for player_id in career.player_ids:
		var contract = contracts.get(str(player_id))
		if contract is Dictionary:
			total += int(contract.get("weekly_wage", 0))
	return total


static func on_match_played(career: Career, catalog: TeamCatalog, fixture: Dictionary,
		score: Dictionary, is_home: bool, trust := -1) -> Dictionary:
	if career == null or bool(career.data.get("unemployed", false)):
		return {"gate": 0, "prize": 0}
	var fin := ensure_initialized(career, catalog)
	var match_date := str(fixture.get("date", career.date)).substr(0, 10)
	if match_date.is_empty():
		match_date = career.date
	var month_key := match_date.substr(0, 7)
	var comp_info := _competition_info(career, fixture)
	var comp_kind := str(comp_info.get("kind", "league"))
	var trust_val := trust if trust >= 0 else int(_dict(career.data.get("board")).get("trust", 75))

	var gate := 0
	if is_home:
		gate = _home_gate_receipts(career, catalog, trust_val, comp_kind != "league")
		if gate > 0:
			fin["revenue"] = int(fin.get("revenue", 0)) + gate
			_add_monthly_rollup(fin, "%s:gate" % month_key, gate)

	var prize := 0
	var outcome := _match_outcome(score, is_home)
	if comp_kind == "cup" or comp_kind == "super_cup":
		if outcome == "W":
			prize = _cup_prize(career, catalog, comp_info, fixture)
			if prize > 0:
				var comp_lbl := str(comp_info.get("label", ""))
				var comp_param = comp_lbl if not comp_lbl.is_empty() \
					else {"_k": "career.finances.fallback.cup"}
				credit_transfer(career, prize, "cup_prize", {
					"date": match_date,
					"label": "Cup Prize: %s" % (comp_lbl if not comp_lbl.is_empty() else "Cup"),
					"label_key": "career.finances.ledger.cup_prize",
					"label_params": {"competition": comp_param},
				})
	elif comp_kind == "continental":
		if outcome in ["W", "D"]:
			prize = _continental_prize(comp_info, outcome)
			if prize > 0:
				var comp_lbl := str(comp_info.get("label", ""))
				var comp_param = comp_lbl if not comp_lbl.is_empty() \
					else {"_k": "career.finances.fallback.continental"}
				credit_transfer(career, prize, "continental_prize", {
					"date": match_date,
					"label": "Continental Prize: %s" % (comp_lbl if not comp_lbl.is_empty() else "Continental"),
					"label_key": "career.finances.ledger.continental_prize",
					"label_params": {"competition": comp_param},
				})
	return {"gate": gate, "prize": prize}


static func process_due(career: Career, catalog: TeamCatalog,
		reference_date := "") -> Array:
	if career == null or bool(career.data.get("unemployed", false)):
		return []
	var fin := ensure_initialized(career, catalog)
	var ref := str(reference_date).substr(0, 10) if not str(reference_date).is_empty() else career.date
	if ref.length() < 10:
		return []

	# Weekly payroll every 7 days into P&L expenses + monthly_rollups (not transfer_budget).
	var last_payroll := str(fin.get("last_payroll_date", "")).substr(0, 10)
	if last_payroll.length() < 10:
		last_payroll = career.season_start if career.season_start <= ref else ref
	var weekly_bill := current_weekly_wage_bill(career)
	var safety := 0
	while CareerSeason.days_between(last_payroll, ref) >= 7 and safety < 200:
		safety += 1
		var pay_date := CareerSeason.add_days(last_payroll, 7)
		if weekly_bill > 0:
			fin["expenses"] = int(fin.get("expenses", 0)) + weekly_bill
			_add_monthly_rollup(fin, "%s:wages" % pay_date.substr(0, 7), -weekly_bill)
		last_payroll = pay_date
	fin["last_payroll_date"] = last_payroll

	# Monthly TV rights on the 1st of each new month into P&L revenue + monthly_rollups.
	var last_tv := str(fin.get("last_tv_month", "")).substr(0, 7)
	var ref_month := ref.substr(0, 7)
	if last_tv.length() < 7:
		last_tv = career.season_start.substr(0, 7) if career.season_start <= ref else ref_month
	var tv_safety := 0
	while last_tv < ref_month and tv_safety < 60:
		tv_safety += 1
		var next_m := _next_month(last_tv)
		if next_m.is_empty() or next_m > ref_month:
			break
		var tv_amount := _tv_monthly_payout(career, catalog)
		if tv_amount > 0:
			fin["revenue"] = int(fin.get("revenue", 0)) + tv_amount
			_add_monthly_rollup(fin, "%s:tv" % next_m, tv_amount)
		last_tv = next_m
	fin["last_tv_month"] = last_tv
	return []


static func on_season_rollover(career: Career, catalog: TeamCatalog,
		review: Dictionary = {}) -> Dictionary:
	if career == null or bool(career.data.get("unemployed", false)):
		return {}
	var fin := ensure_initialized(career, catalog)
	var league_prize := _league_final_prize(career, catalog, review)
	if league_prize > 0:
		fin["revenue"] = int(fin.get("revenue", 0)) + league_prize
	var last_profit := int(fin.get("revenue", 0)) - int(fin.get("expenses", 0))

	var players: Array = []
	if catalog != null and career.club_id.is_valid_int():
		players = CareerSquad.roster(catalog, career, int(career.club_id), false)
	var squad_value := _squad_market_value(career, players)
	var base := maxi(MIN_BASE_POOL, _round_1000(float(squad_value) * ROLLOVER_SQUAD_RATIO))
	var profit_adj := int(clampf(float(last_profit), -0.30 * float(base), 0.40 * float(base)) * 0.50)
	var next_pool := maxi(MIN_BASE_POOL,
		_round_1000(float(squad_value) * ROLLOVER_SQUAD_RATIO + float(profit_adj) + float(league_prize)))

	var weekly_bill := current_weekly_wage_bill(career)
	var min_wage := maxi(MIN_WAGE_BUDGET, _round_100(float(weekly_bill) * 0.08))
	var split := _split_pool(next_pool, min_wage)
	fin["transfer_budget"] = int(split["transfer_budget"])
	fin["wage_budget"] = int(split["wage_budget"])
	fin["starting_transfer_budget"] = int(split["transfer_budget"])
	fin["starting_wage_budget"] = int(split["wage_budget"])
	fin["revenue"] = 0
	fin["expenses"] = 0
	fin["ledger"] = []
	fin["monthly_rollups"] = {}
	fin["next_ledger_id"] = 1
	fin["last_payroll_date"] = career.date
	fin["last_tv_month"] = career.date.substr(0, 7)
	career.balance = int(fin["transfer_budget"])
	return {
		"league_prize": league_prize,
		"last_profit": last_profit,
		"next_pool": next_pool,
		"transfer_budget": int(fin["transfer_budget"]),
		"wage_budget": int(fin["wage_budget"]),
	}


static func snapshot(career: Career, catalog: TeamCatalog = null,
		filter := "all") -> Dictionary:
	if career == null:
		return {}
	var fin := _read_finances(career, catalog)
	var tb := int(fin.get("transfer_budget", 0))
	var wb := int(fin.get("wage_budget", 0))
	var start_tb := int(fin.get("starting_transfer_budget", tb))
	var start_wb := int(fin.get("starting_wage_budget", wb))
	var rev := int(fin.get("revenue", 0))
	var exp := int(fin.get("expenses", 0))
	var profit := rev - exp
	var weekly_bill := current_weekly_wage_bill(career)

	var players: Array = []
	if catalog != null and career.club_id.is_valid_int():
		players = CareerSquad.roster(catalog, career, int(career.club_id), false)
	var squad_value := _squad_market_value(career, players)
	var stadium_cap := _stadium_capacity(career, catalog)
	var club_worth := squad_value + stadium_cap * 1_500 + maxi(0, tb) + profit
	var projected_net := _projected_remaining_season_net(career, catalog, weekly_bill)
	var club_worth_forecast := club_worth + projected_net

	var rev_breakdown := _revenue_breakdown(fin)
	var exp_breakdown := _expenses_breakdown(fin)
	var transactions := build_transactions(fin, filter)

	return {
		"transfer_budget": tb,
		"wage_budget": wb,
		"starting_transfer_budget": start_tb,
		"starting_wage_budget": start_wb,
		"pool": tb + wb * WAGE_MULTIPLIER,
		"weekly_wage_bill": weekly_bill,
		"revenue": rev,
		"expenses": exp,
		"profit": profit,
		"revenue_breakdown": rev_breakdown,
		"expenses_breakdown": exp_breakdown,
		"club_worth": club_worth,
		"club_worth_forecast": club_worth_forecast,
		"squad_market_value": squad_value,
		"stadium_capacity": stadium_cap,
		"transactions": transactions,
		"transfer_spent": int(exp_breakdown.get("transfers", 0)),
		"transfer_earned": int(rev_breakdown.get("transfers", 0)),
	}


static func build_transactions(fin: Dictionary, filter := "all") -> Array:
	var rows: Array = []
	var ledger = fin.get("ledger", [])
	if ledger is Array:
		for item in ledger:
			if not (item is Dictionary):
				continue
			var cat := str(item.get("category", "club_ops"))
			if filter != "all" and cat != filter:
				continue
			rows.append((item as Dictionary).duplicate(true))

	if filter in ["all", "club_ops"]:
		var rollups = fin.get("monthly_rollups", {})
		if rollups is Dictionary:
			for key in rollups:
				var entry = rollups[key]
				if not (entry is Dictionary):
					continue
				var parts := str(key).split(":")
				if parts.size() < 2:
					continue
				var month := parts[0]
				var kind := parts[1]
				var amount := int(entry.get("amount", 0))
				var count := int(entry.get("count", 0))
				if amount == 0 and count == 0:
					continue
				var label := ""
				var label_key := ""
				var label_params := {}
				if kind == "gate":
					label_key = "career.finances.rollup.gate"
					label_params = {"matches": {"_plural": "career.finances.rollup.matches", "_count": count}}
					label = UiText.t(label_key, {
						"matches": UiText.plural("career.finances.rollup.matches", count),
					})
				elif kind == "wages":
					label_key = "career.finances.rollup.wages"
					label_params = {"weeks": {"_plural": "career.finances.rollup.weeks", "_count": count}}
					label = UiText.t(label_key, {
						"weeks": UiText.plural("career.finances.rollup.weeks", count),
					})
				elif kind == "tv":
					label_key = "career.finances.rollup.tv"
					label = UiText.t(label_key)
				else:
					label_key = "career.finances.rollup.other"
					label_params = {"kind": kind}
					label = UiText.t(label_key, label_params)
				rows.append({
					"id": "rollup:%s" % str(key),
					"date": "%s-28" % month,
					"month": month,
					"category": "club_ops",
					"kind": kind,
					"amount": amount,
					"count": count,
					"label": label,
					"label_key": label_key,
					"label_params": label_params,
					"rollup": true,
				})

	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var da := str(a.get("date", ""))
		var db := str(b.get("date", ""))
		if da != db:
			return da > db
		return str(a.get("id", "")) > str(b.get("id", "")))
	return rows


static func _revenue_breakdown(fin: Dictionary) -> Dictionary:
	var out := {"transfers": 0, "gate": 0, "tv": 0, "prizes": 0}
	var ledger = fin.get("ledger", [])
	if ledger is Array:
		for item in ledger:
			if not (item is Dictionary):
				continue
			var amount := int(item.get("amount", 0))
			if amount <= 0:
				continue
			var kind := str(item.get("kind", ""))
			if kind in ["transfer_out", "loan_out"]:
				out["transfers"] = int(out["transfers"]) + amount
			elif kind in ["cup_prize", "continental_prize", "league_prize"]:
				out["prizes"] = int(out["prizes"]) + amount
	var rollups = fin.get("monthly_rollups", {})
	if rollups is Dictionary:
		for key in rollups:
			var entry = rollups[key]
			if not (entry is Dictionary):
				continue
			var amount := int(entry.get("amount", 0))
			if amount <= 0:
				continue
			if str(key).ends_with(":gate"):
				out["gate"] = int(out["gate"]) + amount
			elif str(key).ends_with(":tv"):
				out["tv"] = int(out["tv"]) + amount
	return out


static func _expenses_breakdown(fin: Dictionary) -> Dictionary:
	var out := {"transfers": 0, "wages": 0, "scouts": 0}
	var ledger = fin.get("ledger", [])
	if ledger is Array:
		for item in ledger:
			if not (item is Dictionary):
				continue
			var amount := int(item.get("amount", 0))
			if amount >= 0:
				continue
			var abs_amt := -amount
			var kind := str(item.get("kind", ""))
			if kind in ["transfer_in", "loan_in"]:
				out["transfers"] = int(out["transfers"]) + abs_amt
			elif kind == "scout_hire":
				out["scouts"] = int(out["scouts"]) + abs_amt
	var rollups = fin.get("monthly_rollups", {})
	if rollups is Dictionary:
		for key in rollups:
			var entry = rollups[key]
			if not (entry is Dictionary):
				continue
			var amount := int(entry.get("amount", 0))
			if amount >= 0:
				continue
			if str(key).ends_with(":wages"):
				out["wages"] = int(out["wages"]) + (-amount)
	return out


static func _read_finances(career: Career, catalog: TeamCatalog) -> Dictionary:
	var existing = career.data.get("finances")
	if existing is Dictionary and (existing as Dictionary).has("transfer_budget") \
			and (existing as Dictionary).has("wage_budget"):
		return existing
	return ensure_initialized(career, catalog)


static func _split_pool(pool: int, min_wage: int) -> Dictionary:
	var safe_pool := maxi(0, pool)
	var max_wage := int(floor(float(safe_pool) / float(WAGE_MULTIPLIER)))
	var target_wage := _round_100(floor(float(safe_pool) * WAGE_SHARE / float(WAGE_MULTIPLIER)))
	var wage := mini(max_wage, maxi(min_wage, target_wage))
	wage = maxi(0, wage)
	var transfer := maxi(0, safe_pool - wage * WAGE_MULTIPLIER)
	return {"transfer_budget": transfer, "wage_budget": wage}


static func _import_season_transfer_history(career: Career, fin: Dictionary) -> void:
	var club_id := career.club_id
	var start := career.season_start
	for rec in career.transfer_history:
		if not (rec is Dictionary):
			continue
		var d := str(rec.get("date", ""))
		if not start.is_empty() and not d.is_empty() and d < start:
			continue
		var fee := int(rec.get("fee", 0))
		var from_id := str(rec.get("from_club_id", ""))
		var to_id := str(rec.get("to_club_id", ""))
		var player_name := str(rec.get("player_name", "Player"))
		var kind := str(rec.get("kind", "transfer"))
		if to_id == club_id and from_id != club_id:
			var tx_kind := "loan_in" if kind == "loan" else "transfer_in"
			fin["expenses"] = int(fin.get("expenses", 0)) + maxi(0, fee)
			_append_ledger(career, fin, tx_kind, -maxi(0, fee), {
				"date": d if not d.is_empty() else career.date,
				"player_id": str(rec.get("player_id", "")),
				"player_name": player_name,
				"club_id": from_id,
				"label": "%s: %s" % ["Loan In" if kind == "loan" else "Transfer In", player_name],
				"label_key": "career.finances.ledger.%s_player" % tx_kind,
				"label_params": {"player": player_name},
			})
		elif from_id == club_id and to_id != club_id:
			var tx_kind := "loan_out" if kind == "loan" else "transfer_out"
			fin["revenue"] = int(fin.get("revenue", 0)) + maxi(0, fee)
			_append_ledger(career, fin, tx_kind, maxi(0, fee), {
				"date": d if not d.is_empty() else career.date,
				"player_id": str(rec.get("player_id", "")),
				"player_name": player_name,
				"club_id": to_id,
				"label": "%s: %s" % ["Loan Out" if kind == "loan" else "Transfer Out", player_name],
				"label_key": "career.finances.ledger.%s_player" % tx_kind,
				"label_params": {"player": player_name},
			})


static func _append_ledger(career: Career, fin: Dictionary, kind: String,
		amount: int, meta: Dictionary) -> void:
	var next_id := maxi(1, int(fin.get("next_ledger_id", 1)))
	fin["next_ledger_id"] = next_id + 1
	var category := "transfers" if kind in TRANSFER_KINDS else "club_ops"
	var label := str(meta.get("label", ""))
	var label_key := str(meta.get("label_key", ""))
	var label_params: Dictionary = (meta.get("label_params", {}) as Dictionary).duplicate(true) \
		if meta.get("label_params") is Dictionary else {}
	if label.is_empty():
		var pname := str(meta.get("player_name", ""))
		match kind:
			"transfer_in":
				label = "Transfer In: %s" % pname if not pname.is_empty() else "Transfer In"
				label_key = "career.finances.ledger.transfer_in_player" if not pname.is_empty() \
					else "career.finances.ledger.transfer_in"
				label_params = {"player": pname} if not pname.is_empty() else {}
			"transfer_out":
				label = "Transfer Out: %s" % pname if not pname.is_empty() else "Transfer Out"
				label_key = "career.finances.ledger.transfer_out_player" if not pname.is_empty() \
					else "career.finances.ledger.transfer_out"
				label_params = {"player": pname} if not pname.is_empty() else {}
			"loan_in":
				label = "Loan In: %s" % pname if not pname.is_empty() else "Loan In"
				label_key = "career.finances.ledger.loan_in_player" if not pname.is_empty() \
					else "career.finances.ledger.loan_in"
				label_params = {"player": pname} if not pname.is_empty() else {}
			"loan_out":
				label = "Loan Out: %s" % pname if not pname.is_empty() else "Loan Out"
				label_key = "career.finances.ledger.loan_out_player" if not pname.is_empty() \
					else "career.finances.ledger.loan_out"
				label_params = {"player": pname} if not pname.is_empty() else {}
			"scout_hire":
				var sname := str(meta.get("scout_name", ""))
				label = "Scout Hired: %s" % (sname if not sname.is_empty() else "Scout")
				label_key = "career.finances.ledger.scout_hire"
				label_params = {
					"scout": sname if not sname.is_empty() else {"_k": "career.inbox.sender.scout"},
				}
			"board_bonus":
				label = "Board Budget Injection"
				label_key = "career.finances.ledger.board_bonus"
				label_params = {}
			_:
				label = kind.capitalize()
	var entry := {
		"id": "tx-%d" % next_id,
		"date": str(meta.get("date", career.date)).substr(0, 10),
		"category": category,
		"kind": kind,
		"amount": amount,
		"label": label,
		"label_key": label_key,
		"label_params": label_params,
	}
	if meta.has("player_id") and not str(meta["player_id"]).is_empty():
		entry["player_id"] = str(meta["player_id"])
	if meta.has("player_name") and not str(meta["player_name"]).is_empty():
		entry["player_name"] = str(meta["player_name"])
	if meta.has("club_id") and not str(meta["club_id"]).is_empty():
		entry["club_id"] = str(meta["club_id"])
	if meta.has("weekly_wage") and int(meta["weekly_wage"]) > 0:
		entry["weekly_wage"] = int(meta["weekly_wage"])
	var ledger: Array = fin["ledger"]
	ledger.append(entry)


static func _add_monthly_rollup(fin: Dictionary, key: String, delta: int) -> void:
	var rollups: Dictionary = fin["monthly_rollups"]
	var entry: Dictionary = rollups.get(key, {"amount": 0, "count": 0})
	entry["amount"] = int(entry.get("amount", 0)) + delta
	entry["count"] = int(entry.get("count", 0)) + 1
	rollups[key] = entry


static func _squad_market_value(career: Career, players: Array) -> int:
	var total := 0
	var values: Dictionary = career.player_values
	if not players.is_empty():
		for player in players:
			var pid := str(player.get("id", ""))
			if values.has(pid):
				total += int(values[pid])
			else:
				total += maxi(CareerSquad.MIN_MARKET_VALUE, int(player.get("market_value", 0)))
		return total
	for pid in career.player_ids:
		total += int(values.get(str(pid), CareerSquad.MIN_MARKET_VALUE))
	return total


static func _club_league_meta(career: Career, catalog: TeamCatalog) -> Dictionary:
	var tier := 1
	var country_name := ""
	var seats := 0
	if catalog != null:
		var league := catalog.league_by_id(career.league_id)
		if not league.is_empty():
			tier = maxi(1, int(league.get("tier", 1)))
			country_name = str(catalog.country_by_id(int(league.get("country_id", 0))).get("name", ""))
		if career.club_id.is_valid_int():
			var club := catalog.career_club(int(career.club_id))
			if not club.is_empty():
				if tier <= 0:
					tier = maxi(1, int(club.get("tier", 1)))
				if country_name.is_empty():
					country_name = str(club.get("country_name", ""))
				seats = int(_dict(club.get("stadium")).get("seats", 0))
	return {"tier": tier, "country_name": country_name, "seats": seats}


static func _stadium_capacity(career: Career, catalog: TeamCatalog) -> int:
	var meta := _club_league_meta(career, catalog)
	var seats := int(meta.get("seats", 0))
	if seats > 0:
		return clampi(seats, 3_000, 90_000)
	var tier := int(meta.get("tier", 1))
	if tier <= 1:
		return 30_000
	if tier == 2:
		return 15_000
	return 6_000


static func _home_gate_receipts(career: Career, catalog: TeamCatalog,
		trust: int, cup_or_continental: bool) -> int:
	var meta := _club_league_meta(career, catalog)
	var tier := int(meta.get("tier", 1))
	var cap := _stadium_capacity(career, catalog)
	var fill := clampf(0.55 + float(trust - 50) * 0.004 + (0.12 if cup_or_continental else 0.0),
		0.40, 0.98)
	var ticket_price := 38.0 if tier <= 1 else (22.0 if tier == 2 else (14.0 if tier == 3 else 9.0))
	return _round_100(float(cap) * fill * ticket_price)


static func _tv_monthly_payout(career: Career, catalog: TeamCatalog) -> int:
	var meta := _club_league_meta(career, catalog)
	var tier := int(meta.get("tier", 1))
	var country := str(meta.get("country_name", ""))
	var is_top5 := country in TOP5_COUNTRIES
	var base := 100_000.0
	if tier <= 1:
		base = 3_500_000.0 if is_top5 else 1_000_000.0
	elif tier == 2:
		base = 350_000.0
	var prestige := _club_prestige_estimate(career, catalog)
	var scale := clampf(0.6 + (float(prestige) - 20.0) / 75.0 * 0.9, 0.6, 1.5)
	return _round_1000(base * scale)


static func _club_prestige_estimate(career: Career, catalog: TeamCatalog) -> int:
	var meta := _club_league_meta(career, catalog)
	var tier := int(meta.get("tier", 1))
	var country := str(meta.get("country_name", ""))
	var top11 := 65.0
	if catalog != null and career.club_id.is_valid_int():
		var players := CareerSquad.roster(catalog, career, int(career.club_id), false)
		if not players.is_empty():
			top11 = CareerSeason.squad_strength(players)
	var tier_bonus := 8.0 if tier <= 1 else (0.0 if tier == 2 else (-8.0 if tier == 3 else -14.0))
	var assoc_bonus := 6.0 if country in TOP5_COUNTRIES else (2.0 if country in UEFA_TOP15_COUNTRIES else 0.0)
	return clampi(int(roundf((top11 - 45.0) * 1.9 + tier_bonus + assoc_bonus)), 15, 98)


static func _competition_info(career: Career, fixture: Dictionary) -> Dictionary:
	var comp_id := str(fixture.get("competition", career.league_id))
	if comp_id.is_empty() or comp_id == career.league_id:
		return {
			"kind": "league",
			"id": career.league_id,
			"label": TournamentNames.label(career.league_id, career.league_id),
			"entry": {},
		}
	var comps = career.data.get("competitions", [])
	if comps is Array:
		for item in comps:
			if item is Dictionary and str(item.get("id", "")) == comp_id:
				var k := str(item.get("kind", "cup"))
				return {
					"kind": k,
					"id": comp_id,
					"label": TournamentNames.label(comp_id, str(item.get("label", comp_id))),
					"entry": item,
				}
	var stage := str(fixture.get("stage", ""))
	var conf := str(fixture.get("confederation", ""))
	if comp_id in ["CL", "EL", "UCOL", "UCL", "UEL", "UECL", "ECL"] \
			or stage.begins_with("euro") or not conf.is_empty():
		return {
			"kind": "continental",
			"id": comp_id,
			"label": TournamentNames.label(comp_id, comp_id, conf),
			"confederation": conf,
			"entry": {},
		}
	return {"kind": "cup", "id": comp_id, "label": TournamentNames.label(comp_id, comp_id), "entry": {}}


static func _cup_prize(career: Career, catalog: TeamCatalog, comp_info: Dictionary,
		fixture: Dictionary) -> int:
	var meta := _club_league_meta(career, catalog)
	var tier := int(meta.get("tier", 1))
	var country := str(meta.get("country_name", ""))
	var scale := 1.0 if (tier <= 1 and country in TOP5_COUNTRIES) else (
		0.65 if tier <= 1 else (0.40 if tier == 2 else 0.20))
	var base := 250_000.0
	var entry: Dictionary = comp_info.get("entry", {})
	var rounds = entry.get("rounds", [])
	var round_idx := int(fixture.get("stage_round", 1)) - 1
	var round_name := ""
	if rounds is Array and round_idx >= 0 and round_idx < (rounds as Array).size():
		round_name = str((rounds[round_idx] as Dictionary).get("name", "")).to_lower()
		var remaining: int = (rounds as Array).size() - round_idx
		if round_name.contains("final") and not round_name.contains("semi") \
				and not round_name.contains("quarter"):
			base = 3_000_000.0
		elif round_name.contains("semi") or remaining == 2:
			base = 1_000_000.0
		elif round_name.contains("quarter") or remaining == 3:
			base = 500_000.0
	elif str(comp_info.get("kind", "")) == "super_cup":
		base = 1_500_000.0
	return _round_1000(base * scale)


static func _continental_prize(comp_info: Dictionary, outcome: String) -> int:
	var comp_id := str(comp_info.get("id", "")).to_upper()
	var win_prize := 240_000.0
	if comp_id in ["CL", "UCL"]:
		win_prize = 1_500_000.0
	elif comp_id in ["EL", "UEL"]:
		win_prize = 600_000.0
	elif comp_id in ["UCOL", "UECL", "ECL"]:
		win_prize = 350_000.0
	var amount := win_prize if outcome == "W" else win_prize * 0.35
	return _round_1000(amount)


static func _league_final_prize(career: Career, catalog: TeamCatalog,
		review: Dictionary) -> int:
	var standings = review.get("standings", [])
	if not (standings is Array) or (standings as Array).is_empty():
		return 0
	var total := (standings as Array).size()
	var pos := total
	for idx in range(total):
		var row = standings[idx]
		if row is Dictionary and str(row.get("club_id", "")) == career.club_id:
			pos = int(row.get("position", idx + 1))
			break
	var meta := _club_league_meta(career, catalog)
	var league_ref = review.get("league")
	var tier := int(meta.get("tier", 1))
	var country := str(meta.get("country_name", ""))
	if league_ref is Dictionary and catalog != null:
		var old_l := catalog.league_by_id(str((league_ref as Dictionary).get("id", "")))
		if not old_l.is_empty():
			tier = maxi(1, int(old_l.get("tier", tier)))
			country = str(catalog.country_by_id(int(old_l.get("country_id", 0))).get("name", country))
	var top_prize := 1_500_000.0
	var bottom_prize := 300_000.0
	if tier <= 1:
		if country in TOP5_COUNTRIES:
			top_prize = 25_000_000.0
			bottom_prize = 6_000_000.0
		else:
			top_prize = 10_000_000.0
			bottom_prize = 2_500_000.0
	elif tier == 2:
		top_prize = 4_000_000.0
		bottom_prize = 1_000_000.0
	var frac := 0.0 if total <= 1 else clampf(float(total - pos) / float(total - 1), 0.0, 1.0)
	return _round_1000(bottom_prize + (top_prize - bottom_prize) * frac)


static func _projected_remaining_season_net(career: Career, catalog: TeamCatalog,
		weekly_bill: int) -> int:
	var end_date := CareerSeason.season_end(career)
	var days_left := maxi(0, CareerSeason.days_between(career.date, end_date))
	if days_left <= 0:
		return 0
	var rem_home := 0
	for fixture in career.schedule:
		if not (fixture is Dictionary):
			continue
		if career.results.has(str(fixture.get("id", ""))):
			continue
		if str(fixture.get("home", "")) == career.club_id:
			rem_home += 1
	var trust := int(_dict(career.data.get("board")).get("trust", 75))
	var proj_gate := rem_home * _home_gate_receipts(career, catalog, trust, false)
	var rem_months := maxi(0, int(floor(float(days_left) / 30.0)))
	var proj_tv := rem_months * _tv_monthly_payout(career, catalog)
	var rem_weeks := maxi(0, int(floor(float(days_left) / 7.0)))
	var proj_wages := rem_weeks * weekly_bill
	return proj_gate + proj_tv - proj_wages


static func _match_outcome(score: Dictionary, is_home: bool) -> String:
	var hg := int(score.get("home", 0))
	var ag := int(score.get("away", 0))
	var gf := hg if is_home else ag
	var ga := ag if is_home else hg
	if gf > ga:
		return "W"
	if gf < ga:
		return "L"
	var pens = score.get("pens")
	if pens is Dictionary:
		var ph := int((pens as Dictionary).get("home", 0))
		var pa := int((pens as Dictionary).get("away", 0))
		var pf := ph if is_home else pa
		var p_against := pa if is_home else ph
		if pf > p_against:
			return "W"
		if pf < p_against:
			return "L"
	return "D"


static func _next_month(ym: String) -> String:
	var parts := ym.split("-")
	if parts.size() < 2:
		return ""
	var y := int(parts[0])
	var m := int(parts[1]) + 1
	if m > 12:
		m = 1
		y += 1
	return "%04d-%02d" % [y, m]


static func _round_100(value: float) -> int:
	return int(round(value / 100.0)) * 100


static func _round_1000(value: float) -> int:
	return int(round(value / 1000.0)) * 1000


static func _dict(value) -> Dictionary:
	return value if value is Dictionary else {}
