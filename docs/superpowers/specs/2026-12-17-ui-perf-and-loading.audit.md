# Аудит спецификации: `docs/superpowers/specs/2026-12-17-ui-perf-and-loading.md`

**Дата аудита:** 2026-12-17  
**Спека:** `docs/superpowers/specs/2026-12-17-ui-perf-and-loading.md`  
**Проход:** 4 (финальный)

---

## Critical

Critical: не найдено.

---

## Major

Major: не найдено.

---

## Minor

Оба Minor-уточнения прохода 4 (`is_inside_tree()` / `_leaving` + `_exit_tree()` failsafe после `await _raise_match_loader()` в `network_match_hub.gd`, а также поднятие `UiBusy` с `immediate = true` в `CareerInboxView._on_choice_pressed()` / `CareerJobsView._accept_selected_offer_async()` только на реальной ветке `switch_club` после проверки `needs_retention_offer`) внесены в финальную редакцию спеки.

---

## Сводка по 4 проходам аудита

| Проход | Critical | Major | Minor | Ключевые закрытые проблемы |
|---:|---:|---:|---:|---|
| 1 | 5 | 5 | 4 | Исправлена целевая БД (`open_football.sqlite`), индексы и `of_lower.py`; сохранён полный охват 107 T1-лиг и точная SQL-формула `batch_club_strengths()`; доработана схема `.meta.json` (`unemployed`, `created_at`, `seed`, фильтр `*.meta.json`, `CareerFactory.list_entries`); введены именованные каналы и `instant` в `UiBusy`; закрыт отложенный старт `UiMusic`, сигнатуры `BootScreen` и точный список `CareerWarmup.ALL` (45/45 файлов) |
| 2 | 2 | 5 | 3 | Закрыт софтлок `&"net_connect"` при входе клиента в матч; выровнена сигнатура `CareerFactory.create_async()`; добавлен `CareerStart`; исправлены имена методов + кнопка `PLAY` + совместимость синхронного теста `accept_selected_offer()`; добавлена изоляция `_loaded_root` в `TeamCatalog.sql_query()`; унифицирован ключ `finished_out` (`sk|lid`) и дефолт `60.0` в `CareerJobs` |
| 3 | 1 | 1 | 3 | `UiTransition.change_scene_loading -> bool` с очисткой `&"scene_load"` при отказе/ошибке и на исчерпании retry-цикла `network_sides`; добавлен `UiBusy.is_opaque()`, выровнен `LOAD_OUT_TIME = 0.18`, отключены `_animate_out`/`_animate_in` при `loading == true`; уточнён `instant = true` из idle и `_exit_tree()` failsafe в `gpf_slice` |
| 4 | **0** | **0** | 2 *(внесены)* | Полная сверка всех §1–§8 с кодом, `EXPLAIN QUERY PLAN` и тестами репозитория |

---

## Вердикт

**Готова к реализации** — критических и важных замечаний не осталось.
