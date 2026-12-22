class_name CareerCalendar
extends RefCounted
# One date allocator for every stage. The stage window comes from the data;
# this module chooses the match days inside it, skipping international blackouts
# and dates already taken by another competition of the same club.

static func round_dates(start_date: String, end_date: String, rounds: int,
		rules: Array = [], scope := "world", busy: Dictionary = {}) -> Array:
	if rounds <= 0 or start_date.is_empty():
		return []
	if end_date.is_empty():
		var weekly: Array = []
		for index in range(rounds):
			weekly.append(CareerSeason.add_days(start_date, 7 * (index + 1)))
		return weekly
	var span := CareerSeason.days_between(start_date, end_date)
	if span < 0:
		return []
	var start_unix := int(Time.get_unix_time_from_datetime_string(start_date + "T00:00:00"))
	var blocked_ranges := _blocked_ranges(rules, start_date, end_date, scope)
	var has_busy := not busy.is_empty()
	var free: Array = []
	for offset in range(span + 1):
		var date := Time.get_datetime_string_from_unix_time(
			start_unix + offset * 86400, false).substr(0, 10)
		if has_busy and busy.has(date):
			continue
		if not blocked_ranges.is_empty():
			var blocked := false
			for rng in blocked_ranges:
				if date >= rng[0] and date <= rng[1]:
					blocked = true
					break
			if blocked:
				continue
		free.append(date)
	var dates: Array = []
	if free.size() >= rounds:
		for index in range(rounds):
			var position := 0
			if rounds > 1:
				position = int(round(float(index) * float(free.size() - 1)
					/ float(rounds - 1)))
			dates.append(free[position])
		return dates
	# Not enough free days: a one-day gap is bad, two matches on one day are
	# impossible, so the spread may take rest days but never a match day.
	var pool: Array = []
	for offset in range(span + 1):
		var date := CareerSeason.add_days(start_date, offset)
		if str(busy.get(date, "")) != "match":
			pool.append(date)
	if pool.size() >= rounds:
		# Take the days farthest from any match and from each other: a dense
		# window keeps the most rest it can instead of an even index spread that
		# may land a day before a league round.
		var match_days: Array = []
		for key in busy:
			if str(busy[key]) == "match":
				match_days.append(str(key))
		dates.clear()
		for _round in range(rounds):
			var best := ""
			var best_gap := -1
			for day in pool:
				if dates.has(day):
					continue
				var gap := 99
				for other in match_days:
					gap = mini(gap, absi(CareerSeason.days_between(day, other)))
				for other in dates:
					gap = mini(gap, absi(CareerSeason.days_between(day, other)))
				if gap > best_gap:
					best = day
					best_gap = gap
			if best.is_empty():
				break
			dates.append(best)
		dates.sort()
		return dates
	# Not enough days at all: keep the old even spread rather than dropping rounds.
	for index in range(rounds):
		var offset := 0
		if rounds > 1:
			offset = int(round(float(index) * float(span) / float(rounds - 1)))
		dates.append(CareerSeason.add_days(start_date, offset))
	return dates


static func _blocked_ranges(rules: Array, start_date: String, end_date: String,
		scope: String) -> Array:
	if rules.is_empty() or start_date.length() < 10 or end_date.length() < 10:
		return []
	var y0 := int(start_date.substr(0, 4))
	var y1 := int(end_date.substr(0, 4))
	var ranges: Array = []
	for raw_rule in rules:
		if not (raw_rule is Dictionary):
			continue
		var rule: Dictionary = raw_rule
		if not IntlCalendar._applies(rule, scope):
			continue
		if rule.get("pauses_club_football", true) == false:
			continue
		if rule.has("start") and rule.has("end"):
			var rs := str(rule["start"])
			var re := str(rule["end"])
			if re >= start_date and rs <= end_date:
				ranges.append([rs, re])
			continue
		var smd := str(rule.get("start_md", ""))
		var emd := str(rule.get("end_md", ""))
		if smd.length() != 5 or emd.length() != 5:
			continue
		for y in range(y0 - 1, y1 + 1):
			if not IntlCalendar._recurs(rule, y):
				continue
			var rs := "%04d-%s" % [y, smd]
			var re := "%04d-%s" % [y if smd <= emd else y + 1, emd]
			if re >= start_date and rs <= end_date:
				ranges.append([rs, re])
	return ranges


static var last_compressed: Array = []


static func joint_plan(requests: Array, rules: Array = [], scope := "world",
		rest := 3) -> Dictionary:
	# Every competition of the club is planned together. Higher priority picks
	# its ideal days first; the rest shift to the nearest free day inside their
	# window, keeping `rest` days from every match already placed. The league is
	# the backbone; a cup therefore lands in the midweek gaps.
	var ordered := requests.duplicate()
	ordered.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if int(a.get("priority", 0)) != int(b.get("priority", 0)):
			return int(a.get("priority", 0)) > int(b.get("priority", 0))
		return str(a.get("id", "")) < str(b.get("id", "")))
	last_compressed = []
	var reserved: Array = []
	var used := {}
	var plan := {}
	for request in ordered:
		var ideal := round_dates(str(request.get("start", "")),
			str(request.get("end", "")), int(request.get("days", 0)), rules, scope)
		var dates: Array = []
		for date in ideal:
			var slot := _free_slot(str(date), request, used, reserved, rest)
			dates.append(slot)
			used[slot] = true
			reserved.append(slot)
		plan[str(request.get("id", ""))] = dates
	return plan


static func busy_days(schedule: Array, rest := 3) -> Dictionary:
	# A day with a match plus the rest window around it (rest - 1 days each
	# side). An allocator that only skips exact dates then still keeps the rule
	# that a club never plays twice inside `rest` days.
	var busy := {}
	for fixture in schedule:
		var date := str(fixture.get("date", ""))
		if date.is_empty():
			continue
		busy[date] = "match"
		for offset in range(1 - rest, rest):
			var day := CareerSeason.add_days(date, offset)
			if str(busy.get(day, "")) != "match":
				busy[day] = true
	return busy


static func _free_slot(ideal: String, request: Dictionary, used: Dictionary,
		reserved: Array, rest: int) -> String:
	for step in range(0, 29):
		for offset in ([0] if step == 0 else [step, -step]):
			var candidate := CareerSeason.add_days(ideal, offset)
			if candidate < str(request.get("start", "")) \
					or candidate > str(request.get("end", "")):
				continue
			if used.has(candidate):
				continue
			var ok := true
			for other in reserved:
				if absi(CareerSeason.days_between(candidate, str(other))) < rest:
					ok = false
					break
			if ok:
				return candidate
	# The window has no free day left: priority wins, so the fixture keeps its
	# ideal day and the clash is reported instead of hidden.
	last_compressed.append({
		"id": str(request.get("id", "")),
		"date": ideal,
		"priority": int(request.get("priority", 0)),
	})
	return ideal


static func season_window(start_md: String, end_md: String,
		season_start: String) -> Array:
	# The window of a competition inside one season. The start is anchored to the
	# season's year, so a cup that opens in June for an August league stays in that
	# summer; only when the whole window falls before the season does it move a
	# year forward (a January super cup belongs to the season that opened in July).
	if start_md.length() != 5 or end_md.length() != 5:
		return ["", ""]
	var year := int(str(season_start).substr(0, 4))
	var start := "%04d-%s" % [year, start_md]
	var end := _window_end(start, end_md)
	if end < str(season_start):
		start = "%04d-%s" % [year + 1, start_md]
		end = _window_end(start, end_md)
	return [start, end]


static func _window_end(start: String, end_md: String) -> String:
	var year := int(start.substr(0, 4))
	if end_md <= start.substr(5):
		year += 1
	return "%04d-%s" % [year, end_md]


static func stage_date(year: int, md: String, reference_md: String) -> String:
	if md.length() != 5:
		return ""
	var stage_year := year
	if not reference_md.is_empty() and md < reference_md:
		stage_year += 1
	return "%04d-%s" % [stage_year, md]
