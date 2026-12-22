class_name TournamentNames
extends RefCounted
# Single canonical resolver for tournament names, short codes, and confederation
# display labels across clean base and cosmetic overlay patches (Spec §3.4).

const CONTINENTAL_DEFAULTS := {
	"CL": {"label": "Champions Cup", "short_label": "CC", "confederation": "UEFA"},
	"EL": {"label": "Europa Cup", "short_label": "EC", "confederation": "UEFA"},
	"UCOL": {"label": "Conference Cup", "short_label": "CFC", "confederation": "UEFA"},
	"ESC": {"label": "Euro Super Cup", "short_label": "ESC", "confederation": "UEFA"},
	"CLI": {"label": "Copa Sur", "short_label": "CSUR", "confederation": "CONMEBOL"},
	"CS": {"label": "Copa Plata", "short_label": "CPLT", "confederation": "CONMEBOL"},
	"RECO": {"label": "Recopa Sur", "short_label": "RSUR", "confederation": "CONMEBOL"},
	"CCL": {"label": "North Cup", "short_label": "NCUP", "confederation": "CONCACAF"},
	"ACLE": {"label": "Asia Cup", "short_label": "ACUP", "confederation": "AFC"},
	"ACL2": {"label": "Asia Shield", "short_label": "ASH", "confederation": "AFC"},
	"AFCP": {"label": "Asia Plate", "short_label": "APL", "confederation": "AFC"},
	"CAF_CL": {"label": "Africa Cup", "short_label": "AFR", "confederation": "CAF"},
	"CAF_CC": {"label": "Africa Shield", "short_label": "AFRS", "confederation": "CAF"},
	"OFC_CL": {"label": "Oceania Cup", "short_label": "OCN", "confederation": "OFC"},
}

const ALIASES := {
	"UCL": "CL",
	"UEFA:CL": "CL",
	"UEL": "EL",
	"UEFA:EL": "EL",
	"UECL": "UCOL",
	"UEFA:UCOL": "UCOL",
	"UEFA:ESC": "ESC",
	"CONMEBOL:CLI": "CLI",
	"LIBERTADORES": "CLI",
	"CONMEBOL:CS": "CS",
	"SUDAMERICANA": "CS",
	"CONMEBOL:RECO": "RECO",
	"CONCACAF:CCL": "CCL",
	"CHAMPIONS_CUP": "CCL",
	"AFC:ACLE": "ACLE",
	"ACL_ELITE": "ACLE",
	"AFC:ACL2": "ACL2",
	"ACL_TWO": "ACL2",
	"AFC:AFCP": "AFCP",
	"AFC_CHALLENGE_LEAGUE": "AFCP",
	"CAF:CL": "CAF_CL",
	"CAF:CHAMPIONS_LEAGUE": "CAF_CL",
	"CAF:CC": "CAF_CC",
	"CAF:CONFEDERATION_CUP": "CAF_CC",
	"CONFEDERATION_CUP": "CAF_CC",
	"OFC:CL": "OFC_CL",
	"OFC:CHAMPIONS_LEAGUE": "OFC_CL",
}

const CONFEDERATION_DEFAULTS := {
	"UEFA": "EUROPE",
	"CONMEBOL": "SOUTH AMERICA",
	"CONCACAF": "NORTH AMERICA",
	"AFC": "ASIA",
	"CAF": "AFRICA",
	"OFC": "OCEANIA",
}

static var _cached_revision := -1
static var _normalized_overrides := {}
static var _normalized_confs := {}


static func reload() -> void:
	_cached_revision = -1
	_normalized_overrides.clear()
	_normalized_confs.clear()


static func canonical_id(comp_id: String, confederation: String = "") -> String:
	var raw := comp_id.strip_edges()
	if raw.is_empty():
		return ""
	var up := raw.to_upper()
	var conf := confederation.strip_edges().to_upper()
	# Resolve the shared "champions_league" / "confederation_cup" slug collision via confederation.
	if up == "CHAMPIONS_LEAGUE":
		if conf == "OFC":
			return "OFC_CL"
		if conf == "CAF":
			return "CAF_CL"
	if up == "CONFEDERATION_CUP":
		return "CAF_CC"
	if ALIASES.has(up):
		return str(ALIASES[up])
	if CONTINENTAL_DEFAULTS.has(up):
		return up
	return raw


static func _ensure_overrides() -> void:
	var rev := PatchRegistry.revision()
	if _cached_revision == rev and not _normalized_overrides.is_empty():
		return
	# Also refresh if manifest just initialized at rev 0.
	var raw_tourns := PatchRegistry.tournament_overrides()
	var raw_confs := PatchRegistry.confederation_overrides()
	_normalized_overrides.clear()
	for k in raw_tourns.keys():
		var cid := canonical_id(str(k))
		if not cid.is_empty():
			_normalized_overrides[cid] = raw_tourns[k]
	_normalized_confs.clear()
	for k in raw_confs.keys():
		var ck := str(k).strip_edges().to_upper()
		if not ck.is_empty():
			_normalized_confs[ck] = str(raw_confs[k])
	_cached_revision = rev


static func label(comp_id: String, fallback: String = "", confederation: String = "") -> String:
	var cid := canonical_id(comp_id, confederation)
	if cid.is_empty():
		return fallback
	_ensure_overrides()

	# 1. Active overlay override (highest priority)
	if _normalized_overrides.has(cid):
		var ov: Dictionary = _normalized_overrides[cid]
		var ov_name := str(ov.get("name", "")).strip_edges()
		if not ov_name.is_empty():
			return ov_name

	# 2. Canonical continental defaults (clean base)
	if CONTINENTAL_DEFAULTS.has(cid):
		return str((CONTINENTAL_DEFAULTS[cid] as Dictionary)["label"])

	# 3. Domestic competitions (competitions.json)
	var comps := CareerCompetitions.records()
	if comps.has(cid):
		var rec_label := str((comps[cid] as Dictionary).get("label", "")).strip_edges()
		if not rec_label.is_empty():
			return rec_label

	# 4. League from loaded TeamCatalog (if open)
	var cat := TeamCatalog.shared()
	if cat.is_loaded():
		var lg := cat.league_by_id(cid)
		var lg_name := str(lg.get("name", "")).strip_edges()
		if not lg_name.is_empty():
			return lg_name

	return fallback if not fallback.is_empty() else cid


static func short_label(comp_id: String, fallback: String = "", confederation: String = "") -> String:
	var cid := canonical_id(comp_id, confederation)
	if cid.is_empty():
		return fallback
	_ensure_overrides()

	# 1. Active overlay override
	if _normalized_overrides.has(cid):
		var ov: Dictionary = _normalized_overrides[cid]
		var ov_short := str(ov.get("short_name", "")).strip_edges()
		if not ov_short.is_empty():
			return ov_short

	# 2. Canonical continental defaults (clean base)
	if CONTINENTAL_DEFAULTS.has(cid):
		return str((CONTINENTAL_DEFAULTS[cid] as Dictionary)["short_label"])

	return fallback if not fallback.is_empty() else cid


static func confederation_label(code: String) -> String:
	var raw := code.strip_edges()
	if raw.is_empty():
		return ""
	_ensure_overrides()
	var up := raw.to_upper()
	if _normalized_confs.has(up):
		var ov := str(_normalized_confs[up]).strip_edges()
		if not ov.is_empty():
			return ov
	if CONFEDERATION_DEFAULTS.has(up):
		return str(CONFEDERATION_DEFAULTS[up])
	return raw
