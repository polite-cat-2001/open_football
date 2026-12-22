# Spec Audit: Система патчей (PES-style) и чистая базовая поставка

- **Дата аудита:** 2026-12-22
- **Аудируемая спека:** `docs/superpowers/specs/2026-12-22-patch-system-and-clean-base.md` (редакция `Status: revised after third spec-audit, 2026-12-22`)

---

## Critical

Critical: не найдено.

---

## Major

Major: не найдено.

---

## Minor

### [Minor] В `league_regulations.json` не указана очистка `EC1N.format.stages[2].id = "sudamericana"`, который попадает в архивный UI

**Где:** раздел «3.1. Инвариант стабильных ID, разделение директорий, `assets/data/*.json` и `export_presets.cfg`» (таблица, строка ~80) и раздел «10. Этапы реализации и критерии приёмки» (строка ~823).

**В чём проблема:** В таблице §3.1 для `league_regulations.json` указано: «очистить упоминания реальных брендов турниров, включая `format.stages[].label` (в частности `BU1`: `"Conference League group"` → `"Conference Cup group"`, `EC1N`: `"Copa Sudamericana quadrangular"` → `"Copa Plata quadrangular"`)». При этом у того же этапа `leagues.EC1N.format.stages[2]` поле `"id"` равно `"sudamericana"`. Ни другие поля `EC1N`, ни код/тесты на `id == "sudamericana"` не ссылаются, но в `scripts/ui/career_tournament_model.gd` (`for_archived_league()`, строки 139 и 160) заголовок архивного этапа формируется напрямую из `stage_id` (`str(stage_id).replace("_", " ").capitalize()`), то есть на экране архива сезона лиги `EC1N` выведется строка `"Sudamericana"`, а при аудите строк `league_regulations.json` в `tests/check_clean_base_audit.gd` это поле может дать срабатывание по blacklist.

**Почему это ломает реализацию:** Не ломает архитектуру, но оставляет единичную утечку реального бренда `"Sudamericana"` в архивном отображении лиги `EC1N` и создаёт риск расхождения между `build_clean_base.py` и `tests/check_clean_base_audit.gd`.

**Как исправить:** В строке таблицы §3.1 для `league_regulations.json` добавить переименование `EC1N.format.stages[2].id` (`"sudamericana"` → `"copa_plata"`), либо в §3.4 указать, что `CareerTournamentModel.for_archived_league()` берёт название этапа через `_stage_label(format, stage_id)` с fallback на `stage_id`.

### [Minor] В `network_match_hub.gd:_poll_lobby()` не указан guard `not _datapack_mismatch` для клиентского `net_take_match_setup()`

**Где:** раздел «7.1. Этап 1 (входит в v1 — Этап 5)» / строки ~709–713.

**В чём проблема:** В блоке «Защита граничных автопереходов при `_datapack_mismatch == true`» спека явно блокирует клиентский автопереход по `runtime.net_take_match_setup()` в `network_sides.gd:_poll_lobby()` (строки 157–162), блокирует `phase == 2 → _enter_kits()` в `network_lobby.gd:_poll_lobby()`, и в `network_match_hub.gd:_load_data()` переводит хаб в заблокированное состояние `_datapack_mismatch = true` (строка ~712). Однако в `scripts/ui/network_match_hub.gd:_poll_lobby()` (строки 207–212) присутствует аналогичная клиентская ветка `var setup: Dictionary = runtime.net_take_match_setup(); if not setup.is_empty(): _start_client(setup)`, для которой условие `and not _datapack_mismatch` в §7.1 не упомянуто.

**Почему это ломает реализацию:** В обычном потоке клиент с несовпадающим датапаком останавливается раньше (на `network_sides`/`network_lobby`) и хост ждёт `hub_vote == 2`, однако раз хаб явно поддерживает режим `_datapack_mismatch = true`, отсутствие guard перед `net_take_match_setup()` оставляет асимметрию с `network_sides.gd` (например, в сценарных/сетевых тестах или при мгновенном старте со стороны хоста).

**Как исправить:** В §7.1 (строка ~712) дополнить пункт по `network_match_hub.gd` явным требованием: в `_poll_lobby()` (строки 207–212) проверять `not _datapack_mismatch` перед вызовом `runtime.net_take_match_setup()` → `_start_client(setup)`, аналогично `network_sides.gd`.

### [Minor] Устаревшие номера строк для `scripts/ui/career_hub.gd:_competition_name(comp_id)`

**Где:** раздел «3.4. Единый резолвер названий турниров (`TournamentNames`) и миграция связки кубков на ID» / строки ~163 и ~191.

**В чём проблема:** Спека указывает `career_hub.gd:2727–2731` (строка 163) и `scripts/ui/career_hub.gd:_competition_name(comp_id)` (строки 2723–2742, строка 191), тогда как в актуальном `scripts/ui/career_hub.gd` метод `_competition_name(comp_id)` расположен на строках 2842–2861 (`"UCL"` / `"UEL"` / `"UECL"` — строки 2846–2851).

**Почему это ломает реализацию:** Не блокирует реализацию (имя метода точное и уникальное), но при навигации по номерам строк исполнитель попадёт в другую функцию на ~120 строк выше.

**Как исправить:** Обновить ссылки на строки `2846–2851` и `2842–2861` (либо ссылаться только по имени метода `_competition_name(comp_id)`).

---

**Вердикт:** **готова к реализации** — Critical (0) и Major (0) проблем не обнаружено; все недавние правки (`KitCatalog.warm_async`/`_warm_finish`/`_file_cache`, `active_database_paths`, `continental_2026.json`, `TournamentNames.confederation_label` и UI-потребители карьеры, `league_regulations.json`, `network_sides.gd`/`network_lobby.gd`/`network_match_hub.gd`) внутренне непротиворечивы и согласованы с кодовой базой, а 3 найденные Minor-шероховатости легко закрываются на месте и не блокируют переход к плану и реализации.
