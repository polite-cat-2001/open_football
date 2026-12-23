class_name CareerScoutActionsModal
extends CareerScoutingModal
# Prototype career/scouting/ScoutActionsModal.svelte: the scout's action card —
# view the scout report, send him to another region, recall him, dismiss him,
# or cancel. Disabled rows keep focus like the prototype's disabled buttons but
# do nothing on confirm.

const ROWS := [
	{"id": "report", "label_key": "career.scout.actions.report", "ticket": "A"},
	{"id": "move", "label_key": "career.scout.actions.move", "ticket": "A"},
	{"id": "recall", "label_key": "career.scout.actions.recall", "ticket": "A"},
	{"id": "dismiss", "label_key": "career.scout.actions.dismiss", "ticket": "A"},
	{"id": "cancel", "label_key": "common.cancel", "ticket": "B"},
]


func setup_scout(scout: Dictionary, has_report: bool, can_recall: bool) -> void:
	var rows: Array = []
	for data in ROWS:
		var row: Dictionary = {
			"id": str(data["id"]),
			"label": UiText.t(str(data["label_key"])),
			"ticket": str(data["ticket"]),
		}
		if row["id"] == "report":
			row["enabled"] = has_report
		elif row["id"] == "recall":
			row["enabled"] = can_recall
		rows.append(row)
	setup(UiText.t("career.scout.actions.title",
		{"scout": UiText.ltr_isolate(str(scout.get("name", "")))}), "", rows)
