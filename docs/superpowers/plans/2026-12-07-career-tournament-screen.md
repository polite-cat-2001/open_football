# Career tournament screen — phase 1

## Goal

Replace the hub's league-table overlay with a competition screen for every
competition the club plays this season: league table with zones, full cup
bracket, continental table/groups/bracket, super cup match.

## Decisions (from the design session)

- Opens from the **TABLE** tile in the hub; starts on the league.
- `Q/E` or `L1/R1` switch competitions in this order:
  **league → continental → cup → super cup**.
- `↑/↓` scroll, `Esc/B` back, `R/Y` reopens the tournament intro popup.
- Eliminated competitions stay in the cycle until the end of the season.
- A competition with no fixtures shows `NOT STARTED`.
- League: full table with promotion/relegation, play-off and continental
  zones. Zone sources: `format.promotion` / `format.relegation` for format
  leagues, `CareerPyramids` for the legacy path, `CareerBerths` + access lists
  for continental places (position slots only; cup-winner slots go in the
  legend). Rules too complex for a row range become a note.
- Cup: full bracket from round 1, byes collapsed (no empty/one-club matches),
  own club highlighted and auto-scrolled, two-legged ties show the aggregate
  with the leg scores.
- Continental: all groups on the full screen (own group highlighted); UEFA
  league phase table or knockout bracket; confederation group tables or
  knockout bracket.
- Super cup: one match card; multi-round super cups use the bracket renderer.
- Phase 1: split leagues keep the single `season_table`, multi-table view is
  phase 2. Zones that do not map to that table become a note.

## Data

- `CareerTournamentModel.screen(snapshot, career, catalog)` — pure model:
  - `competitions`: ordered headers `{id, kind, label, country}`.
  - `sections`: per-competition `{view, rows, markers, groups, rounds, match,
    note, eyebrow, round}`.
- League rows come from `snapshot["season"]["standings"]` (`season_table`).
- Cup bracket comes from `career.data.competitions` (`entrants`, `rounds`) +
  `career.schedule` + `career.results`, using `CareerBrackets` pure helpers.
- UEFA table from `CareerContinentAL.table`; UEFA knockout from the schedule
  and `knockout_entrants`.
- Confederation groups/bracket from `career.data.continental[...]` state
  (`rounds`, `fixtures`, `entrants`, `tables`, `round_index`) + results.
- Rules popup: `CareerIntro.facts(career, id, catalog)`.

## Files

- `scripts/ui/career_tournament_model.gd` — new.
- `scripts/ui/career_tournament_view.gd` — new; replaces
  `career_hub_overlay.gd` on `Design/Overlay`.
- `scripts/ui/career_hub.gd` — model setup, input, hints, rules popup.
- `scenes/career_hub.tscn` — Overlay script.
- `tests/check_career_tournament.gd` — model checks on real careers.
- `tests/check_career_tournament_ui.gd` — screen opens, cycles, closes.

## Phase 2 (not now)

Split leagues: all current stage tables (championship/relegation, Apertura/
Clausura zones) plus aggregate, each with its own zones.
