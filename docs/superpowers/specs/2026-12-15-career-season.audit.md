# Spec Audit: Career Season Tab (финальный контрольный аудит)

**Дата аудита:** 2026-12-15  
**Аудируемая спека:** `docs/superpowers/specs/2026-12-15-career-season.md` (финальная редакция после правок)  
**Сверка выполнена с:** предыдущими итерациями аудита, реальными границами всех 286 лиг в `assets/data/league_regulations.json` и `assets/data/league_pyramids.json`, связанной спекой `docs/superpowers/specs/2026-12-15-career-office.md` и актуальной кодовой базой.

### Проверка закрытия всех замечаний
- **Critical (`world_season` / `world_pyramid_rolled` / многотировые страны):** **закрыто полностью.** В §5.5.1–§5.5.4, §5.6 и §13 введены window-aware хелперы `season_year_of`, `season_key_for` (`LeagueRegulations.boundary(lid, season_year)` — валидно для всех 286 лиг) и `world_pyramid_rolled: country_name -> int` (дефолт `int(Career.START_DATE.substr(0, 4)) - 1 = 2025`, без `initial_date` и `old_season_end`). Все обращения в `ensure_up_to`, `CareerWorld.world_season`, `CareerSeason.transition`, `rollover_country_pyramid`, `ensure_country_pyramid_current` и `CareerJobs.switch_club` согласованы между собой; нормализация `world_pyramid_rolled[*]` → `int` отражена в §5.6.
- **Major (`LeagueRegulations.season_end` для `BRA1`):** **закрыто полностью.** В §5.5.2 и §5.5.4 определён window-aware `season_end_for(league_id, sk)` (плюс исправление `LeagueRegulations.season_end`, файл добавлен в §13 Этап 2), используемый и при eager-прокрутке пирамид, и при архивации в `next_season()` — идущие календарные сезоны других полушарий (в т.ч. `BRA1 2027`) не затрагиваются.
- **Все ранее выявленные замечания** (атомарная прокрутка ≥3-дивизионных пирамид, `RU1`, `CareerConfederation.ensure(career, catalog)`, `payload["return_route"]`, а также инварианты `AUTOSAVE`, `SettingsScreen`, `CareerBoard`/`enter_unemployed`, `settle_ties` до `CareerMatchEvents`, `from_save()`) остаются чисто закрытыми без новых противоречий.

---

## Critical

Critical: не найдено.

---

## Major

Major: не найдено.

---

## Minor

Minor: не найдено.

---

## Вердикт

**Готова к реализации.** Структура полна, все интерфейсы, схемы сейва, граничные случаи (`UNEMPLOYED`, календарные лиги `BRA1`/`ARGC`, страны с разными датами границ между тирами, ≥3-дивизионные пирамиды, `AUTOSAVE = OFF`, `settle_ties`) и критерии тестирования однозначны и внутренне непротиворечивы.
