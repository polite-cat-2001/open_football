# UI Performance, Unified Loading (`UiBusy`) & Boot Warmup — v1

Status: ready for implementation (audited — 0 Critical, 0 Major), 2026-12-17.  
Утверждённые продуктовые решения:
- Единый символ `UiBusy` по всей игре (карьера, загрузка/рестарт 3D-матча, сеть, boot): **`Symbol.PITCH`** (поле с двойной волной; `CIRCLE` и `GOAL` сохраняются как пресеты `UiBusy.Symbol`).
- Порядок внедрения: строго **`1A → 1B → 2 → 3`**.

Зависимости: `project.godot`, `tools/build_open_football_db.py`, `tools/optimize_game_db.py`, `gdextension/src/sqlite_query.cpp`, `scripts/data/team_catalog.gd`, `scripts/data/team_ratings.gd`, `scripts/career/career_save_store.gd`, `scripts/career/career_search.gd`, `scripts/career/career_squad.gd`, `scripts/career/career_world.gd`, `scripts/career/career_world_leagues.gd`, `scripts/career/career_world_market.gd`, `scripts/career/career_season.gd`, `scripts/career/career_factory.gd`, `scripts/career/career_jobs.gd`, `scripts/career/career_inbox.gd`, `scripts/career/career_player_stats_model.gd`, `scripts/career/career_team_stats_model.gd`, `scripts/ui/ui_busy.gd`, `scripts/ui/ui_connecting.gd`, `scripts/ui/ui_transition.gd`, `scripts/ui/ui_nav.gd`, `scripts/ui/ui_music.gd`, `scripts/ui/career_warmup.gd`, `scripts/ui/main_menu.gd`, `scripts/ui/career_start.gd`, `scripts/ui/prematch.gd`, `scripts/ui/network_match_hub.gd`, `scripts/ui/network_sides.gd`, `scripts/ui/career_hub.gd`, `scripts/ui/career_new.gd`, `scripts/ui/career_load.gd`, `scripts/ui/career_inbox_view.gd`, `scripts/ui/career_jobs_view.gd`, `scripts/ui/career_office_view.gd`, `scripts/ui/career_other_leagues_view.gd`, `scripts/match/gpf_slice.gd`.  
Связанные спеки: `docs/superpowers/specs/2026-12-15-career-season.md`, `docs/superpowers/specs/2026-12-15-career-office.md`.

---

## 1. Проблема и базовые замеры

По итогам сквозного профилирования всей игры в debug-сборке Godot 4.7.2 (на реальном сейве карьеры 3.9 МБ `SAVE_VERSION = 2`, на свежей UEFA-карьере и на всех экранах Quick Match / Network) выявлены три группы проблем отзывчивости UI:

1. **Тяжёлые алгоритмические и SQL-узкие места (N+1 запросы, временные таблицы в RAM, полные сканы `players`, лишняя пересимуляция):**
   - `CareerSeason.next_season` (`START NEW SEASON` с 3 открытыми лигами + UEFA): **32 743 мс** (32.7 с — из них **17 271 мс** в `CareerWorld.world_season` из-за ~1 800 поштучных `load_team_rating` по 107 T1-лигам мира + ~15 с повторной симуляции в `rollover_country_pyramid` / `archive_expired`).
   - `CareerSearch.search` (`TRANSFERS > SEARCH`): **2 188 мс** cold (построение `TEMP TABLE of_names` по 125k игроков в RAM) и **173–1 582 мс** warm (полные сканы `players` без индексов по `overall`, роли и `market_value`).
   - Первый день летнего трансферного окна (`step_day` → `CareerWorldMarket._ensure_cache` / `_load_stats`): **996 мс** cold (загрузка `career_clubs()` + два полных скана 125k строк `players` для свободных агентов и агрегатов по клубам; день 2 и 3 уже **8.1–8.5 мс**).
   - `CareerSaveStore.scan` / `CareerFactory.list_entries` / `CareerStart._refresh`: **223 мс** на 4 сейвах (полный `JSON.parse` многомегабайтных файлов ради метаданных превью).
   - `CareerSaveStore.save` / `load_career` (3.9 МБ): **130 мс / 194 мс** (pretty-print `"  "` раздувает файл в 2.3× относительно компактного JSON).
   - `CareerPlayerStatsModel.build` (**125 мс** warm) и `CareerTeamStatsModel.build` (**160 мс** warm; полное открытие экранов **226–232 мс**): цикл N+1 поштучных вызовов `catalog.career_player(pid)` на 400–600 игроков в `PlayerStatsModel` (и в `_build_from_archive()` / `CareerWorldLeagues._build_archive_leaders()`), плюс ~20 поштучных `CareerSquad.roster()` через GDScript `SqliteReader` в `TeamStatsModel`.
   - `CareerHub._ready`: **875 мс** — из-за синхронной компиляции непрогретых скриптов (`Inbox` 942 мс, `Office` 260 мс, `Season` 86 мс) и жадной сборки всех 6 подэкранов внутри `CareerOfficeView._build()` (**234 мс**).
   - Первый вход в `SEASON > OTHER LEAGUES`: **422 мс** (синхронная загрузка ~100 PNG-флагов стран в одном кадре).

2. **Разрозненные и замирающие экраны загрузки:**
   - Вне карьеры (`Quick Match > START MATCH`, `RESTART MATCH`, `Network > START MATCH`, `Network > CONNECTING`) используется старый `UiConnecting` (12 точек на почти чёрном фоне + неконтрастный тёмный заголовок `UiTokens.INK`), тогда как в карьере уже внедрён новый универсальный `UiBusy`. В `CareerOtherLeaguesView` также остался неиспользуемый локальный текстовый оверлей `_loading_overlay` (`"SIMULATING LEAGUE…"`).
   - В карьере на тяжёлых операциях (`START NEW SEASON`, `Create Career`, `switch_club`, тяжёлый матчевый день с еврокубками ~1 186 мс) нет ни `UiBusy`, ни frame-budgeted time-slicing — интерфейс замирает.

3. **Холодная компиляция GDScript в момент первого клика:**
   - `CareerWarmup` прогревает только 20 скриптов (`ENTRY` + `TRANSFERS`) уже после показа `main_menu`, полностью пропуская `Inbox`, `Office`, `Season`, `Academy` и часть экранов оболочки. Кроме того, `MainMenu`, `CareerStart`, `CareerLoad` и `CareerNew` создают отдельные экземпляры `TeamCatalog.new()` вместо `TeamCatalog.shared()`.

**Цель:** убрать заметные фризы UI по всей игре за счёт (а) чистых SQL/алгоритмических/ленивых оптимизаций **без раздувания RAM**, (б) унификации всех экранов загрузки на едином `UiBusy` (`Symbol.PITCH`) с time-slicing `5 ms/frame` и (в) короткого плавного boot-экрана прогрева до показа главного меню.

---

## 2. Цели и границы (Scope / Non-Goals)

### Входит в v1
- **Этап 1A — SQL и индексы `open_football.sqlite`:**
  - Постоянная таблица `of_names` (с точным Unicode-маппингом C++ `of_lower()`) и индексы на `players` в `data/databases/default/open_football.sqlite` (в обоих скриптах: `tools/build_open_football_db.py` и `tools/optimize_game_db.py`) + автоматический fallback в `TeamCatalog.prepare_sql_names()` + исправление `_loaded_root` в `TeamCatalog.sql_query()` и `warm_clubs()`.
  - Батчинг в `TeamCatalog`: `career_player_briefs()`, `career_squads_batch()` (+ `CareerSquad.rosters_batch()`), `batch_club_strengths()`. Перевод `CareerPlayerStatsModel` (включая `_build_from_archive()`), `CareerTeamStatsModel` и `CareerWorldLeagues._build_archive_leaders()` на батчи.
- **Этап 1B — Сейвы, `next_season` и ленивый UI:**
  - Sidecar-метаданные `<id>.meta.json` + `CareerSaveStore.scan_meta()` + компактный JSON (`SAVE_VERSION = 2` без повышения версии), перевод `CareerFactory.list_entries()`, `MainMenu` и `CareerStart` на `scan_meta()` + `TeamCatalog.shared()`.
  - Ускорение `CareerSeason.next_season()` (использование `batch_club_strengths()` для всех 107 T1-лиг + исключение повторной симуляции между `world_season()`, `rollover_country_pyramid()` и `archive_expired()` при **100% сохранении набора ключей и побитового совпадения**).
  - Ленивая сборка 6 подэкранов в `CareerOfficeView` и ленивая подгрузка флагов стран + удаление устаревшего `_loading_overlay` в `CareerOtherLeaguesView`.
- **Этап 2 — Единый `UiBusy` и time-slicing по всей игре:**
  - Расширение `UiBusy`: именованные идемпотентные каналы `begin_named` / `end_named` / `has_named`, режим `instant` (мгновенный `alpha = 1.0`), опциональная отмена `cancel`.
  - Полная замена и удаление `UiConnecting` (`UiTransition.change_scene_loading`, `prematch.gd`, `gpf_slice.gd`, `network_match_hub.gd`, `network_sides.gd`, `project.godot`, `tests/check_prematch_vote.gd`).
  - Подключение `UiBusy` + frame-budgeted time-slicing (`5 ms/frame`) к `CareerSeason.next_season_async()`, `CareerFactory.create_async()`, `CareerJobs.switch_club_async()` (все 3 точки входа), `CareerSeason.play_next_match_async()` / `CareerSeason.advance_to_async()` (тяжёлые матчевые дни) и всем входам в `CareerHub` (`MainMenu`, `CareerStart`, `CareerLoad`, `CareerNew`).
- **Этап 3 — Boot-экран прогрева (`scenes/boot.tscn`):**
  - Короткий экран загрузки при старте игры на `UiBusy` (`Symbol.PITCH`), компилирующий `CareerWarmup.ALL` (по 1 скрипту за кадр) и прогревающий `UiTheme`, `TeamCatalog.shared()`, `KitPreview3D`, `GpfRuntimeNode`, с отложенным стартом `UiMusic` и плавным handoff `UiBusy` на `main_menu.tscn`.

### Не входит в v1 (Non-Goals)
- Изменение `Career.SAVE_VERSION` (строго остаётся `2`; все старые v2-сейвы загружаются без миграций).
- Изменение порядка сортировки, tie-breaker'ов, набора ключей `world_seasons`, формул расчёта статов, рейтингов или результатов матчей — все оптимизации и `_async`-версии обязаны сохранять **побитовую эквивалентность** с текущими эталонами.
- Предзагрузка тяжёлых 3D-ассетов матча (`gpf_stadium.glb`, `gpf_pitch.glb`, процедурные карты газона) на boot-экране (остаются при входе в `gpf_slice`, чтобы не раздувать VRAM в меню).
- Перенос C++ `runtime.net_start()` на worker-поток внутри GDExtension (отдельная C++-задача; в рамках v1 переводим занавес хоста на `UiBusy` с `instant = true`).

---

## 3. Принципы памяти (RAM / VRAM Contract)

Оптимизации **не должны** раздувать постоянное потребление оперативной памяти:
1. **Никаких новых глобальных кэшей тяжёлых данных:** в рамках этой спеки не добавляются постоянные словари полных составов клубов мира, всех 125k игроков или предзагруженных таблиц на всю сессию. (Существующий легковесный кэш текстур `UiAssets` для фактически показанных в UI иконок/гербов/флагов не расширяется предзагрузкой не открытых экранов.)
2. **Только три разрешённых механизма ускорения:**
   - **Индексы на диске в `open_football.sqlite`** (0 байт постоянной RAM; замена `TEMP TABLE of_names` наоборот *высвобождает* ~10–15 МБ RAM).
   - **Батчевые нативные SQL-запросы + локальный scope-кэш внутри одного вызова** (словарь создаётся на время `build()` / `next_season()` / `advance_to()` и освобождается сразу по выходу из функции; пиковый размер ≤ 1 МБ).
   - **Компиляция байткода GDScript (`load("res://scripts/...gd")`)** без инстанцирования UI-узлов (~5–15 МБ байткода суммарно на все экраны игры, без создания Control/Texture узлов до фактического открытия экрана).
3. **Запрет на ухудшение отклика ленивых экранов:** ленивое создание UI-узлов допускается только там, где `build + _ready` занимает **< 16 мс** (1 кадр на 60 FPS), а компиляция скрипта выполнена на буте. По замерам: `InboxView` = 5.8 мс, `SquadView` = 13.9 мс, `GamePlan` = 2.4 мс, `SettingsScreen` = 11.2 мс, каждый подэкран `Office` = 5–12 мс.

---

## 4. Этап 1 — Оптимизации без раздувания RAM

### 4.1. Постоянная таблица `of_names` и индексы в `open_football.sqlite` (`Этап 1A`)
- **Целевая БД:** `data/databases/default/open_football.sqlite` (`TeamCatalog.DATABASE_RELATIVE_PATH`).
- **Общий Python-модуль `tools/of_lower.py`:**
  - Портирует **1-в-1** таблицы `LATIN_EXT_A`, `LATIN_EXT_B` и функцию `lower_codepoint()` из `gdextension/src/sqlite_query.cpp:21–96` (включая `U+0130 → 'i'`, греческий и кириллицу), чтобы Python-генератор выдавал строго ту же строку `low`, что и C++ SQLite UDF `of_lower(name)`.
- **Обновление обоих инструментов:**
  - `tools/build_open_football_db.py` создаёт таблицу `of_names` и все индексы ниже сразу при сборке `open_football.sqlite`.
  - `tools/optimize_game_db.py` по умолчанию работает с `data/databases/default/open_football.sqlite` (относительно корня репозитория `data/` или `--data-root`; опциональный флаг `--db <path>` для явного пути, флаг `--rebuild` пересоздаёт `of_names` и индексы; старый режим для легаси `database.sqlite` сохраняется под флагом `--legacy`). Идемпотентен (`CREATE ... IF NOT EXISTS`).
- **Таблица и индексы, добавляемые в `open_football.sqlite`:**
  1. `of_names(id INTEGER PRIMARY KEY, low TEXT)` — заполняется `(id, of_lower(name))` из `players`.
  2. `idx_of_names_low ON of_names(low, CAST(id AS TEXT))` — точное совпадение с `ORDER BY n.low ..., CAST(n.id AS TEXT) ASC` в `CareerSearch._build_query()`.
  3. `idx_players_overall ON players(overall DESC, id)` — сортировка и фильтрация по рейтингу `p.overall`.
  4. `idx_players_eff_role_overall ON players(CASE WHEN career_role IS NOT NULL AND career_role <> '' THEN career_role ELSE role END, overall DESC, id)` — expression-индекс, точно совпадающий с `CareerSearch.ROLE_EXPR` для фильтра `group` + сортировки `overall`.
  5. `idx_players_market_value ON players(market_value DESC, overall DESC, id)` — covering-индекс для сортировки по рыночной стоимости (`sort = "value"` с tie-breaker `p.overall DESC`).
  6. `idx_players_free_agents ON players(CAST(id AS TEXT)) WHERE COALESCE(team_id, 0) = 0` — partial expression-индекс, точно совпадающий с `CareerWorldMarket._ensure_cache()` (`WHERE COALESCE(p.team_id, 0) = 0 ORDER BY CAST(p.id AS TEXT) LIMIT 2000`) и `status = "free"` в `CareerSearch`.
  7. `idx_players_team_market ON players(team_id, career_role, role, market_value, overall)` — covering-индекс для `CareerWorldMarket._load_stats()` (`GROUP BY club, role`) и батч-запросов по `team_id`.
  8. `idx_players_team_base_stat ON players(team_id, base_stat DESC, id)` — covering-индекс для `TeamCatalog.batch_club_strengths()`.
- **Изоляция пути БД в `TeamCatalog` (`scripts/data/team_catalog.gd`):**
  - В `TeamCatalog.sql_query()` и `TeamCatalog.warm_clubs()` передавать `_loaded_root` в `database_path(_loaded_root)` (вместо `database_path()` без аргумента), чтобы при `catalog.load_data_root(custom_root)` и `_reader`, и `_sql`, и фоновый `warm_clubs()` всегда открывали один и тот же файл БД (обязательно для изоляции тестов паритета с временной копией БД).
- **`TeamCatalog.prepare_sql_names()`:**
  - Проверяет валидность постоянной таблицы тремя быстрыми запросами (`< 1 мс`):
    1. `SELECT 1 FROM sqlite_master WHERE type='table' AND name='of_names'` (таблица существует),
    2. `SELECT 1 FROM sqlite_master WHERE type='index' AND name IN ('idx_of_names_low', 'of_names_low')` (индекс существует),
    3. `SELECT (SELECT COUNT(*) FROM of_names) = (SELECT COUNT(*) FROM players) AS ok` (число строк совпадает).
  - Если все 3 проверки пройдены — устанавливает `_names_ready = true` (**0 байт TEMP RAM**).
  - Если открыта старая/неиндексированная база — прозрачно падает в прежний путь `CREATE TEMP TABLE IF NOT EXISTS of_names` + `INSERT OR IGNORE ... of_lower(name)` + `CREATE INDEX of_names_low` (100% обратная совместимость).
- **Неизменность `CareerSearch._build_query()`:**
  - `JOIN of_names n ON n.id = p.id` и `ORDER BY ..., n.low ASC, CAST(p.id AS TEXT) ASC` **сохраняются без изменений** — гарантируется 100% побитовое совпадение порядка выдачи и tie-breaker'ов с `_compare_rows()` и тестом `tests/check_career_transfer_search.gd`.
- **Ускорение 1-го дня трансферного окна (`CareerWorldMarket`):**
  - Вместе с `idx_players_free_agents` и `idx_players_team_market`, общий `TeamCatalog.shared().warm_clubs()` запускается на буте / в меню, поэтому к 1-му дню трансферного окна `_clubs` уже прогреты на фоновом потоке, а оба скана `players` в `_ensure_cache()` / `_load_stats()` идут по индексам.

### 4.2. Батчинг N+1 в `TeamCatalog`, `CareerSquad`, моделях статистики и архиве (`Этап 1A`)
- **`TeamCatalog.career_player_briefs(player_ids: Array) -> Dictionary`:**
  - Вход: массив ID в любом виде (`String` или `int`). Невалидные/нечисловые элементы (`not str(raw_id).is_valid_int()`, например `gen_*` сгенерированной молодёжи) и `<= 0` игнорируются; дубликаты убираются.
  - Запрос: через нативный C++ `sql_query()` чанками по **500 ID**:
    `SELECT id, name, role, career_role FROM players WHERE id IN (...)`.
  - Возврат: `{pid_str: {"id": pid_str, "name": String, "role": String}}`, где `role` нормализована так же, как в `_career_player_from_row()` (`career_role`, если непустая, иначе `role`).
  - Fallback при `sql_query() == null`: цикл по `career_player(int(pid), false)` для каждого валидного ID.
  - Память: ничего не кешируется в полях `TeamCatalog` (0 байт постоянной RAM).
- **`TeamCatalog.career_squads_batch(team_ids: Array, with_stats := false) -> Dictionary`:**
  - Вход: массив ID клубов (`int` или `String`). Валидирует `is_valid_int()` и `> 0`, дедуплицирует, режет на чанки по **500 ID**.
  - Запрос: через нативный C++ `sql_query()` выбирает `CAREER_PLAYER_COLUMNS` (+ `stats` при `with_stats = true`) `WHERE team_id IN (...)`, конвертирует строки через `_career_player_from_row()` и сортирует каждый клуб тем же компаратором, что и `career_squad()`.
  - Возврат: `{club_id_str: Array[Dictionary]}` (для запрошенного клуба без игроков — `[]`). При `sql_query() == null` — прозрачный fallback на `career_squad(int(cid), with_stats)`. Ничего не кешируется в `TeamCatalog`.
- **`CareerSquad.rosters_batch(catalog: TeamCatalog, career: Career, club_ids: Array, with_stats := false) -> Dictionary`:**
  - Вызывает `catalog.career_squads_batch(club_ids, with_stats)`. Для каждого клуба строго сохраняет ранний выход `CareerSquad.roster()` (`scripts/career/career_squad.gd:121`): если `base.is_empty()`, возвращает `[]` без вызова `effective_players`; иначе применяет `CareerWorldMarket.effective_players(...)` (подтягивая все incoming `club_deltas` ID для непустых клубов пачки одним вызовом `CareerPlayers.by_ids()`). Побитово эквивалентно вызову `CareerSquad.roster()` в цикле.
- **Потребители батчей:**
  1. `CareerPlayerStatsModel.build()`: сначала разрешает сгенерированных игроков из `career.data.get("generated_players", {})`, остальные числовые ID подтягивает одним вызовом `catalog.career_player_briefs(db_ids)` вместо 400–600 поштучных `career_player()`.
  2. `CareerPlayerStatsModel._build_from_archive()`: заменяет цикл `catalog.career_player(int(pid))` на один вызов `catalog.career_player_briefs(archive_pids)`.
  3. `CareerWorldLeagues._build_archive_leaders()`: заменяет поштучный `catalog.career_player(int(pid))` (до 75 вызовов на лигу) на один вызов `catalog.career_player_briefs(top_pids)`.
  4. `CareerTeamStatsModel.build()`: заменяет цикл из ~20 вызовов `CareerSquad.roster()` на один вызов `CareerSquad.rosters_batch(catalog, career, club_ids, false)`, а поштучные `CareerPlayers.by_id()` для лучших бомбардиров клубов — на `catalog.career_player_briefs(scorer_db_ids)` (с предварительной проверкой `generated_players`).

### 4.3. Sidecar-метаданные `.meta.json` и компактный JSON в `CareerSaveStore` (`Этап 1B`)
- **Формат основного файла (`CareerSaveStore.save`):**
  - Пишет `<id>.json` компактным JSON: `JSON.stringify(career.to_save(), "", false)`. Формат данных остаётся строго `SAVE_VERSION = 2` (100% обратная совместимость; размер реального сейва 3.9 МБ → ~1.7 МБ).
- **Схема sidecar `<id>.meta.json` (~350 байт):**
  ```json
  {
    "version": 2,
    "id": "9df6390d1e278d986f2934d9f2cdf6f5",
    "seed": 123456,
    "created_at": "2026-10-01T12:00:00Z",
    "updated_at": "2026-10-18T14:30:00Z",
    "date": "2026-10-18",
    "season_start": "2026-07-01",
    "club_id": "131",
    "league_id": "ES1",
    "unemployed": false,
    "manager": {
      "name": "qwerty",
      "nationality_id": "189",
      "nationality": "Spain"
    },
    "save_mtime": 1797450000
  }
  ```
- **Порядок атомарной записи в `save(career)`:**
  1. Существующая безопасная запись `<id>.json.tmp` → `.bak` → `rename_absolute` в `<id>.json` → удаление `.bak`.
  2. Только **после** успешного rename основного файла читается `var mtime := FileAccess.get_modified_time(path)`.
  3. Записывается `<id>.meta.json.tmp` и переименовывается в `<id>.meta.json` (best-effort: ошибка записи необязательного sidecar логируется через `push_warning`, но **не** откатывает и не помечает неудачным уже успешно сохранённый `<id>.json`).
- **Удаление (`delete(career_id)`):**
  - Удаляет `<id>.json` и, если существует, `<id>.meta.json` (отсутствие sidecar не считается ошибкой удаления).
- **Фильтрация файлов в `scan()` и `scan_meta()`:**
  - Оба метода пропускают подкаталоги и все файлы, оканчивающиеся на `".meta.json"` (`not name.ends_with(".meta.json") and name.ends_with(".json")`). Осиротевшие `<id>.meta.json` без соответствующего `<id>.json` полностью игнорируются.
- **Контракт `CareerSaveStore.scan_meta() -> Array`:**
  - Для каждого `<id>.json` возвращает словарь вида:
    `{"id": career_id, "meta": Dictionary_or_null, "raw": Dictionary_or_null, "error": String}`.
  - Быстрый путь: если `<id>.meta.json` существует, парсится как `Dictionary`, имеет `int(meta.get("version", -1)) == Career.SAVE_VERSION`, совпадающий `int(meta.get("save_mtime", -1)) == FileAccess.get_modified_time(save_path)`, совпадающий `str(meta.get("id", "")) == career_id`, и словарь `manager` — возвращает `{"id": career_id, "meta": meta, "raw": null, "error": ""}` без чтения `<id>.json`.
  - Fallback-путь (нет `.meta.json`, устарел `save_mtime`, битый sidecar или невалидный `<id>`): вызывает `load_career(career_id)`.
    - Если сейв валиден — строит `meta` из `career` + актуальный `save_mtime`, лениво записывает `<id>.meta.json` (best-effort) и возвращает `{"id": career_id, "meta": meta, "raw": null, "error": ""}`.
    - Если сейв битый / неподдерживаемой версии — читает `raw` так же, как `scan()`, и возвращает `{"id": career_id, "meta": null, "raw": raw_dict_or_null, "error": last_error}` (без создания `.meta.json`).
- **Интеграции (`CareerFactory`, `MainMenu`, `CareerStart`):**
  - `CareerFactory.list_entries(store: CareerSaveStore, catalog: TeamCatalog) -> Array` переводится с `store.scan()` на `store.scan_meta()`. Выходной формат элементов (`id`, `version`, `seed`, `date`, `created_at`, `updated_at`, `manager_name`, `unemployed`, `club_id`, `club_name`, `club_logo`, `league_name`, `country_name`, `club`, `league`, `compatible`, `problem`) и сортировка (`updated_at DESC, id DESC`) остаются **100% идентичными** (включая ветку `unemployed == true || club_id.is_empty()` → `"UNEMPLOYED" / "FREE AGENT"` и ветку отсутствующего клуба / битого сейва `_raw_entry`).
  - `MainMenu._refresh_career()` (`scripts/ui/main_menu.gd`) и `CareerStart._refresh()` (`scripts/ui/career_start.gd`) переводятся на `store.scan_meta()` (с сортировкой совместимых записей по `updated_at DESC, id DESC`) и `TeamCatalog.shared()`:
    - Хранят `_latest_career_id: String` вместо полного `_latest_career: Career` / `_latest: Career`.
    - Поддерживают `UNEMPLOYED`-сейвы явно: если у самого свежего совместимого сейва `bool(meta.get("unemployed", false)) or str(meta.get("club_id", "")).is_empty()`, плитка `CONTINUE CAREER` / `CONTINUE` отображает подзаголовок `"UNEMPLOYED · %s" % manager_name`, чип `"LATEST SAVE · %s" % _timestamp(updated_at)` и `set_art(null)`. Для клубного сейва — прежний `"%s · %s" % [club_name, manager_name]` + герб клуба.
    - `CareerStart._refresh()` записывает `CareerSession.catalog = _catalog` (тот же `TeamCatalog.shared()`) и вызывает `_catalog.warm_clubs()`, чтобы вход через `CAREER` не сбрасывал прогретый на буте каталог.
    - Нажатие `Continue` (`MainMenu._continue_career()`, `CareerStart._continue_latest()`) и выбор сейва в `CareerLoad._load_entry(index)` загружают сейв по ID через `_store.load_career(id)` под каналом `UiBusy` `&"scene_load"` (см. точный порядок в §5.1).

### 4.4. Ускорение `CareerSeason.next_season()` с сохранением 100% побитового совпадения (`Этап 1B`)
Корневые причины 32.7 с:
1. `CareerWorld.world_season()` вызывает `finish_season()` для всех 107 тир-1 лиг мира, внутри которого `_ensure_strengths()` делает ~1 800 отдельных GDScript `SqliteReader`-вызовов `load_team_rating()`.
2. После `world_season()` вызываются `rollover_country_pyramid()` и `archive_expired()`, которые заново симулируют часть тех же лиг (при отсутствии кэша `precomputed`).

**Оптимизация (без исключения каких-либо лиг из `world_seasons`):**
- **Почему сохраняем все 107 T1-лиг в `world_season()`:** после перевода рейтингов на один батч-запрос и устранения повторной симуляции, оставшиеся 22 неквотные T1-лиги занимают < 200 мс. Сохранение всех 107 лиг гарантирует полную целостность всех конфедераций (`CareerBerths.access()` — 85 стран) и **100% побитовую эквивалентность** `career.data["world_seasons"]`, `berths`, `continental` и `world_league_rosters` со старым эталоном.
- **`TeamCatalog.batch_club_strengths(club_ids: Array = []) -> Dictionary`:**
  - Точная формула, совпадающая с `TeamCatalog.load_team_rating(id)["average"]` (`TeamRatings.from_players()` без поля `stats` — топ-11 игроков клуба по `COALESCE(base_stat, 0.0) * 100.0`, отрицательные/нулевые значения → `0.0`):
    ```sql
    WITH ranked AS (
      SELECT team_id,
             CASE WHEN COALESCE(base_stat, 0.0) > 0.0 THEN COALESCE(base_stat, 0.0) * 100.0 ELSE 0.0 END AS ovr,
             ROW_NUMBER() OVER (
               PARTITION BY team_id
               ORDER BY (CASE WHEN COALESCE(base_stat, 0.0) > 0.0 THEN COALESCE(base_stat, 0.0) * 100.0 ELSE 0.0 END) DESC, id ASC
             ) AS rn
      FROM players
      WHERE team_id > 0 /* опционально: AND team_id IN (...) */
    )
    SELECT team_id, AVG(ovr) AS average
    FROM ranked
    WHERE rn <= 11
    GROUP BY team_id
    ```
  - Охватывает **клубные команды** (`team_id > 0`, все ~4 529 клубов `career_clubs()`; национальные сборные `NAT`, связанные по `nationalteam_id`, не участвуют в клубных лигах и в этот метод не входят).
  - Возвращает `{club_id_str: float}` (ключи `String`, значения `float`; 11 клубов с 0 игроков отсутствуют в словаре и получают дефолт вызывающей стороны — `55.0` в `CareerWorldLeagues._ensure_strengths`, `60.0` в `CareerJobs._catchup_simulate_before`).
  - При `club_ids` непустом — фильтрует чанками по 500 ID (`WHERE team_id IN (...)`); при пустом `club_ids` — один запрос по всей базе (~65 мс по covering-индексу `idx_players_team_base_stat`).
  - Fallback при `sql_query() == null`: вычисляет через `load_team_rating(int(cid)).get("average", 55.0)` (для пустого `club_ids` — для всех клубов из `career_clubs()`).
  - Ничего не сохраняет в `TeamCatalog` (локальный словарь ~50 КБ освобождается по выходу из `next_season()`).
- **Точное применение в `CareerWorldLeagues._ensure_strengths()`:**
  - Сигнатура дополняется опциональным `base_strengths: Dictionary = {}`.
  - В ветке `full_roster or (career != null and deltas.has(cid))` логика **не меняется** (используется `CareerSquad.roster()` + `CareerSeason.squad_strength()`, учитывая трансферы и youth-игроков).
  - Только в ветке `else` (клуб без `club_deltas` и без `full_roster`): сначала проверяется `base_strengths.has(cid)` (берётся `float(base_strengths[cid])`), и только если ключ отсутствует и `base_strengths.is_empty()` — старый `catalog.load_team_rating(int(cid)).get("average", 55.0)` (если `base_strengths` непуст, но клуба в нём нет — `55.0`, так как у клуба нет игроков в `players`).
- **Исключение двойной симуляции (единый формат ключа `finished_out` / `precomputed`):**
  - В `CareerSeason.next_season()` перед `CareerWorld.world_season()` один раз создаётся локальный `var base_strengths := catalog.batch_club_strengths()` и локальный `var precomputed_finished := {}`.
  - `CareerWorld.world_season()` принимает опциональные `base_strengths: Dictionary = {}` и `finished_out: Dictionary = {}`; результаты `finish_season()` (с передачей `base_strengths`) всегда записываются под **единым составным ключом** `finished_out["%s|%s" % [sk, league_id]] = season` (исключает подмену сезона у календарных лиг `BRA1`/`ARGC`).
  - `CareerWorldLeagues.rollover_country_pyramid()` и `CareerWorldLeagues.archive_expired()` принимают опциональные `precomputed: Dictionary = {}` и `base_strengths: Dictionary = {}`: поиск идёт по `precomputed.get("%s|%s" % [sk, lid], precomputed.get(lid))` (сохраняет полную обратную совместимость с `precomputed_own[old_league_id]`). Для остальных лиг пирамиды (T2/T3) `finish_season()` использует тот же `base_strengths`.
- **Побочное ускорение `CareerJobs.switch_club()`:** `_catchup_simulate_before()` в `CareerJobs` также передаёт локальный `catalog.batch_club_strengths(club_ids)`, **сохраняя свой существующий дефолт `60.0`** для клубов, отсутствующих в словаре (для побитового паритета с `scripts/career/career_jobs.gd:1001`).

### 4.5. Ленивая сборка `CareerOfficeView` и ленивые флаги в `CareerOtherLeaguesView` (`Этап 1B`)
- **`CareerOfficeView` (`scripts/ui/career_office_view.gd`):**
  - В `_build()` создаются только `_landing` (5 плиток) и `_placeholder`. Шесть подэкранов (`_roster_view`, `_scouts_view`, `_finances_view`, `_board_view`, `_summary_view`, `_jobs_view`) создаются лениво через `_ensure_subview(id: String) -> Control` при первом обращении из `_show()`, `subview()`, `roster_view()`, `scouts_view()`.
  - `_ensure_subview(id)` при создании узла сразу подключает его сигналы, добавляет в дерево (`add_child`), выставляет `node.visible = false`, `node.position = Vector2.ZERO` и `node.size = self.size` (чтобы до следующего `resized` подэкран имел корректную геометрию, а не `0×0`).
  - `close()` и `_layout()` обходят только уже созданные (не-`null`) подэкраны — никогда не форсируя ленивую сборку не открытых вкладок.
  - Все 6 скриптов подэкранов включены в `CareerWarmup.OFFICE` (§6.2), поэтому при первом клике компиляция уже завершена.
- **`CareerOtherLeaguesView` (`scripts/ui/career_other_leagues_view.gd`):**
  - Удаляется устаревший локальный текстовый оверлей `_loading_overlay` / `_loading_label` (`"SIMULATING LEAGUE…"`), поскольку экран полностью использует `UiBusy`.
  - В `_country_nav_button()` не грузит PNG-флаг синхронно: создаёт слот `24×16` (`TextureRect`) без текстуры и ставит пару `{"rect": flag_rect, "country": country_dict}` в очередь `_flag_queue: Array[Dictionary]`.
  - Загрузка очереди выполняется в `_process(delta)` порциями с бюджетом **4.0 мс/кадр**: сначала обрабатываются элементы, видимые в текущем окне `_nav_scroll` (проверка по глобальному `Rect2`), затем остальные. Как только `_flag_queue.is_empty()` — вызывается `set_process(false)`.
  - Жизненный цикл и безопасность: очередь очищается (`_flag_queue.clear(); set_process(false)`) в `close()`, `_exit_tree()` и в начале `_rebuild_navigator()`. Перед установкой текстуры проверяется `is_instance_valid(rect)`. В `--headless` фоновая очередь `_process` не запускается (флаги не требуются для headless-логики; UI-тесты проверяют наличие и размеры слотов `24×16`).

---

## 5. Этап 2 — Единый `UiBusy` и time-slicing по всей игре

### 5.1. Контракт `UiBusy` (`scripts/ui/ui_busy.gd`) и удаление `UiConnecting`
- **Автолоад:** `UiBusy` (`CanvasLayer`, `layer = 12`, `PROCESS_MODE_ALWAYS`), единый экран загрузки на всю игру.
- **Символ:** `default_symbol = Symbol.PITCH` (утверждено на все сценарии игры). `Symbol.CIRCLE` и `Symbol.GOAL` сохраняются в `enum Symbol` как готовые пресеты.
- **Тайминги и плавность:** `SHOW_DELAY = 0.10 s`, `FADE_IN = 0.18 s`, `FADE_OUT = 0.28 s`, `MIN_VISIBLE = 0.42 s`, `MAX_FADE_STEP = 0.033 s`, smoothstep + масштаб эмблемы `0.94 ↔ 1.0`. В `--headless` визуальные задержки и твины обходятся мгновенно.
- **Расширение API:**
  - Локальные скоуп-токены (сохранены):
    ```gdscript
    func begin(symbol: int = -1, accent: Color = Color(-1.0, 0.0, 0.0, 0.0),
        immediate := false, instant := false, cancel: Callable = Callable()) -> int
    func end(token: int = -1) -> void
    ```
  - **Именованные идемпотентные каналы** (для межсценовых переходов и retry-циклов):
    ```gdscript
    func begin_named(key: StringName, symbol: int = -1,
        accent: Color = Color(-1.0, 0.0, 0.0, 0.0),
        immediate := false, instant := false, cancel: Callable = Callable()) -> void
    func end_named(key: StringName) -> void
    func has_named(key: StringName) -> bool
    func is_opaque() -> bool
    ```
    - `is_opaque() -> bool`: возвращает `true` в `--headless`; в windowed-режиме возвращает `_shown and not _closing and _fade_t >= 1.0`.
    - Повторный `begin_named(key, ...)` с уже активным `key` **не** создаёт второй токен, а обновляет стиль/cancel существующего токена (исключает утечку токенов в 120-кадровом цикле `network_sides.gd:309–313`).
    - При `instant = true` (как в `begin`, так и в `begin_named`, из idle или поверх активного/закрывающегося оверлея): если `not _shown` — сначала выполняется `_reveal_now()`, `set_process(true)` и `set_process_input(true)` (чтобы запустить анимацию эмблемы и таймер `MIN_VISIBLE`), затем принудительно выставляется `_closing = false, _hold_remaining = 0.0, _fade_t = 1.0, _fade_dir = 0` и вызывается `_apply_fade_visual()` (`_root.modulate.a = 1.0, _emblem.scale = Vector2.ONE, visible = true`).
    - `end_named(key)` удаляет `key` из `_named_tokens` и вызывает `end(tok)` (идемпотентен при повторном вызове).
    - `end(token)` также удаляет привязанный ключ из `_named_tokens` (если токен был именованным); `hide_now()` очищает и `_tokens`, и `_named_tokens`.
  - **Различие `immediate` vs `instant`:**
    - `immediate = true, instant = false` — пропускает `SHOW_DELAY` (0.10 с), но проигрывает плавный `FADE_IN` (`0.18 s`, с `alpha = 0.0` до `1.0`).
    - `instant = true` — пропускает и `SHOW_DELAY`, и `FADE_IN`: немедленно выставляет полную непрозрачность `alpha = 1.0` на текущем кадре (см. точный набор полей выше). Используется перед операциями, которые сразу блокируют главный поток (`gpf_slice._start_fresh_match()`, `network_match_hub` перед `runtime.net_start()`, `store.load_career()` перед сменой сцены, `BootScreen`).
  - **Контракт отмены (`cancel: Callable`):**
    - Хранится в записи токена `_tokens[tok]["cancel"]`.
    - Если у верхнего активного токена `cancel.is_valid()`, внизу экрана отображается минималистичная подсказка без рамки: `ESC · CANCEL` (клавиатура) или `B · CANCEL` (геймпад, реагирует на `UiNav.device_changed`). Если `cancel` невалиден — подсказка скрыта (`visible = false`), экран остаётся абсолютно чистым, без текста.
    - В `UiBusy._input(event)` (активном на время `is_busy()`, **включая фазу `SHOW_DELAY` и в `--headless`**): нажатие `KEY_ESCAPE`, `KEY_BACKSPACE` или `JOY_BUTTON_B` (`pressed and not echo`) при валидном `cancel` у верхнего токена:
      1. очищает `_tokens[top_tok]["cancel"] = Callable()` и скрывает подсказку отмены (защита от повторного нажатия),
      2. вызывает `get_viewport().set_input_as_handled()`,
      3. вызывает `callback.call()`, **не** снимая токен преждевременно (чтобы `UiBusy` продолжал блокировать `UiNav`, пока `_cancel_connecting()` завершает сетевой выход и вызывает `_hide_connecting()` → `end_named(&"net_connect")`, точно как `UiConnecting._fire_cancel()`).
- **Полная замена, безопасный handoff и удаление `UiConnecting`:**
  - Стандартные каналы: `&"scene_load"` и `&"net_connect"`.
  - Переводятся все точки вызова и закрывающие сцены:
    1. **`UiTransition.change_scene_loading(path: String, _legacy_text := "") -> bool`:**
       - Если `_busy == true`, сразу возвращает `false`, **не** вызывая `UiBusy.begin_named(&"scene_load", ...)` (исключает утечку токена при отброшенном переходе).
       - При `_busy == false` поднимает `UiBusy.begin_named(&"scene_load", -1, ..., true, false)`, запускает `_run_change(path, null, true)` с флагом `loading = true` и возвращает `true`.
       - Константа `LOAD_OUT_TIME` обновляется до `0.18` (равна `UiBusy.FADE_IN`). При `loading == true` в windowed-режиме `_run_change()`:
         - **не** использует `_crossfade()` (даже если сцена уже закэширована в `ResourceLoader`) и **не** проигрывает `_animate_out` / `_animate_in` (отдавая раскрытие сцены исключительно fade-out шторке `UiBusy`, без двойной анимации);
         - если `UiBusy.is_opaque()` уже `true` — делает один `await get_tree().process_frame`, иначе ждёт по `process_frame` до `UiBusy.is_opaque()` (с safety-лимитом `0.30 s`);
         - вызывает `_swap_overlap(path, packed, scene, true)` (при `skip_hide == true` входящий `target` оставляется с `modulate.a = 1.0, scale = Vector2.ONE`);
         - при ошибке загрузки в `_swap()` (`error != OK`) или `_swap_overlap()` (`scene == null`) **обязательно** вызывает `UiBusy.end_named(&"scene_load")` перед сбросом `_busy = false`.
       - В `instant` (headless) смена сцены остаётся синхронной.
    2. **`MainMenu._continue_career()`, `CareerStart._continue_latest()`, `CareerLoad._load_entry(index)`:**
       - Сначала проверяют `if UiTransition.is_busy(): return` (не поднимают шторку, пока идёт анимация перехода).
       - Поднимают `UiBusy.begin_named(&"scene_load", -1, ..., true, true)` (`instant = true`); в windowed-режиме делают 1 `await get_tree().process_frame` и проверяют `if not is_inside_tree(): UiBusy.end_named(&"scene_load"); return` (в headless без `await`, чтобы сохранить синхронность тестов).
       - Вызывают `_store.load_career(id)`: если вернул `null` — **немедленно** вызывают `UiBusy.end_named(&"scene_load")` и показывают ошибку.
       - Вызывают `if not UiTransition.change_scene_loading(HUB_SCENE): UiBusy.end_named(&"scene_load")` (при успехе канал `&"scene_load"` идемпотентно сохраняется до `CareerHub._ready()`).
    3. **`gpf_slice.gd`:**
       - в `_start_fresh_match()` (`scripts/match/gpf_slice.gd:1704`) вызывает `UiBusy.begin_named(&"scene_load", -1, ..., true, true)` (`instant = true`);
       - в `_drop_loader_after_draw()` вызывает `UiBusy.end_named(&"scene_load")`;
       - на **всех** ранних error-выходах в `gpf_slice._ready()` (строки 96, 110 — перед `_return_to_team_select.call_deferred()`) вызывает `UiBusy.end_named(&"scene_load")` **синхронно без `await`**, чтобы шторка не осталась висеть на `team_select.tscn`;
       - **Failsafe:** в `gpf_slice._exit_tree()` вызывает `UiBusy.end_named(&"scene_load")`.
    4. **`network_match_hub.gd`:** `_raise_match_loader()` вызывает `UiBusy.begin_named(&"scene_load", -1, ..., true, true)` и в windowed-режиме ждёт 1 `await get_tree().process_frame` перед блокирующим `runtime.net_start()`; сразу после `await _raise_match_loader()` в `_start_host()` и `_start_client()` проверяется `if not is_inside_tree() or _leaving: _drop_match_loader(); return` (плюс failsafe в `_exit_tree()`: `if not _match_started: _drop_match_loader()`); `_drop_match_loader()` вызывает `UiBusy.end_named(&"scene_load")`; в `_start_host()` и `_start_client()` (`network_match_hub.gd:379, 398`) вместо `UiTransition.change_scene(MATCH_SCENE)` вызывается `if not UiTransition.change_scene_loading(MATCH_SCENE): _drop_match_loader()` (исключает лишний `_crossfade` и утечку `&"scene_load"` при отказе перехода).
    5. **`network_sides.gd`:**
       - `_show_connecting()` вызывает `UiBusy.begin_named(&"net_connect", -1, ..., true, false, _cancel_connecting)`;
       - `_hide_connecting()` вызывает `UiBusy.end_named(&"net_connect")`;
       - **Handoff в матч без софтлока:** в retry-цикле `_enter_match()` (`network_sides.gd:309–315`) вызов `UiBusy.end_named(&"net_connect")` выполняется **только** когда `UiTransition.change_scene_loading(MATCH_SCENE)` вернул `true` (после чего цикл завершается `return`, а единственным владельцем шторки остаётся `&"scene_load"`, который закроет `gpf_slice`); до возврата `true` канал `&"net_connect"` остаётся активным с рабочим `cancel`. Если все 120 попыток исчерпаны (`network_sides.gd:314–315`), гарантированно вызываются `UiBusy.end_named(&"net_connect")` и `UiBusy.end_named(&"scene_load")` перед `view.set_status(...)`.
       - **Failsafe:** в `network_sides._exit_tree()` вызывается `UiBusy.end_named(&"net_connect")`.
    6. **`CareerHub._ready()` и `MainMenu._ready()`:**
       - на **всех** ранних error-выходах `CareerHub._ready()` (строки 110–112, 124–126 — перед `call_deferred("_leave", START_SCENE)`) вызывают `UiBusy.end_named(&"scene_load")` **синхронно без `await`**;
       - в конце успешного `_ready()` после первого отрисованного кадра (`call_deferred` + `process_frame`, в headless — синхронно) вызывают `UiBusy.end_named(&"scene_load")` (идемпотентно закрывает занавес при входе из `MainMenu`/`CareerStart`/`CareerLoad`/`CareerNew`/`BootScreen`).
  - `UiConnecting` удаляется из `project.godot` и удаляется файл `scripts/ui/ui_connecting.gd`. Тест `tests/check_prematch_vote.gd` обновляется на проверку `UiBusy.has_named(&"scene_load")` / `UiBusy.is_busy()`.

### 5.2. Frame-budgeted time-slicing (`5 ms/frame`) на тяжёлых операциях карьеры
По образцу уже работающего `CareerWorldLeagues.ensure_up_to_async()`, каждая операция получает парный `_async`-метод с едиными параметрами `tree: SceneTree, ..., budget_ms := 5.0, force_slice := false`:
- Если `tree == null or budget_ms <= 0.0 or (not force_slice and DisplayServer.get_name() == "headless")` — делегирует напрямую синхронному эталону.
- Все UI-точки вызова ставят re-entrancy guard (`_busy` / `_creating` / `_switching`), открывают `UiBusy.begin(...)`, после каждого `await` проверяют `is_inside_tree()` и **гарантированно** вызывают `UiBusy.end(tok)` на всех путях выхода (включая ошибки).
- Каждый `_async`-метод обязан давать **побитово идентичный** результат со своим синхронным эталоном.

| Операция и точная сигнатура | Точки вызова в UI | Что нарезается по `budget_ms` (5 мс) | Режим `UiBusy` |
|---|---|---|---|
| `CareerSeason.next_season_async(tree: SceneTree, career: Career, catalog: TeamCatalog, transition_data: Dictionary, budget_ms := 5.0, force_slice := false) -> bool` | `CareerHub._commit_next_season()` (под `_busy = true`) | Цикл по T1-лигам в `world_season_async`, батчи лиг в `rollover_country_pyramid_async` и `archive_expired_async`, генерация `berths`/`continental`/расписания | `immediate = true` |
| `CareerFactory.create_async(tree: SceneTree, catalog: TeamCatalog, club_id: int, manager_name: String, nationality_id: int, seed := -1, europe_mode := "none", country_mode := "static", budget_ms := 5.0, force_slice := false) -> Career` | `CareerNew._create_career()` (под `_creating = true`; вызывает `await CareerFactory.create_async(...)`, затем `_store.save(career)` под тем же `UiBusy` с обработкой `_store.last_error`, затем `UiTransition.change_scene_loading(HUB_SCENE)` до снятия локального токена — при возврате `false` или ошибке снимает локальный токен и сбрасывает `_creating = false`) | Построение расписания (`build_season`), `CareerEurope.first_season`, конфедерации, инициализация финансов/совета/академии | `immediate = true` |
| `CareerJobs.switch_club_async(tree: SceneTree, career: Career, catalog: TeamCatalog, new_club_id: String, offer: Dictionary = {}, budget_ms := 5.0, force_slice := false) -> Dictionary` + `CareerInbox.resolve_choice_async(tree: SceneTree, career: Career, catalog: TeamCatalog, msg_id: String, option_id: String, budget_ms := 5.0, force_slice := false) -> Dictionary` | Все 3 точки:<br>1. `CareerJobsView`: UI-обработчики нажатий (`career_jobs_view.gd:645, 734`) вызывают новый `_accept_selected_offer_async() -> void` (`UiBusy` поднимается только после проверки `not CareerJobs.needs_retention_offer(_career)`); публичный синхронный `accept_selected_offer() -> Dictionary` сохранён без изменений для `tests/check_career_jobs_ui.gd`<br>2. `CareerInboxView._on_choice_pressed()` (через `resolve_choice_async`; `UiBusy` с `immediate = true` поднимается только для реальной смены клуба `handler == "jobs.offer" and option_id == "accept" and not CareerJobs.needs_retention_offer(career)`, чтобы мгновенные ответы и модалка удержания не держали шторку; синхронный `CareerInbox.resolve_choice()` сохранён без изменений)<br>3. `CareerHub._on_office_modal_action()` (ветка `"leave"` после контрпредложения) | Экспорт текущей лиги, `_catchup_simulate_before` новой лиги (с `batch_club_strengths` и слайсингом по матчам/событиям), перестройка кубков и составов | `immediate = true` (только на реальном `switch_club`) |
| `CareerSeason.play_next_match_async(tree: SceneTree, career: Career, clubs: Array, strengths: Dictionary, catalog: TeamCatalog = null, budget_ms := 5.0, force_slice := false) -> Dictionary` и `CareerSeason.advance_to_async(tree: SceneTree, career: Career, target_date: String, clubs: Array, strengths: Dictionary, catalog: TeamCatalog = null, budget_ms := 5.0, force_slice := false) -> bool` | `CareerHub._on_play_pressed()`, `CareerHub._begin_simulation()` (оба → `_play_current_match_async()`) и `CareerHub._step_calendar_day_async()` (вызывается из `_run_advance` на тяжёлых турах, в т.ч. UCL/еврокубки; в headless `_advance_instant` остаётся синхронным) | Цикл симуляции AI-матчей и записи `CareerMatchEvents.record_ai_fixture` (использует уже существующий локальный `roster_cache := {}`) | `SHOW_DELAY = 0.10 s` (`immediate = false`: обычные дни < 20 мс проходят без спиннера; тяжёлые дни с еврокубками ~1 с плавно поднимают `UiBusy`) |
| Вход в `CareerHub` | `MainMenu._continue_career()`, `CareerStart._continue_latest()`, `CareerLoad._load_entry(index)`, `CareerNew._create_career()` | `UiTransition.change_scene_loading(CAREER_HUB_SCENE)` (канал `&"scene_load"`; `CareerHub._ready()` закрывает после 1-го кадра отрисовки, или немедленно на error-выходе) | `instant = true` / `immediate = true` (канал `&"scene_load"`) |

---

## 6. Этап 3 — Boot-экран прогрева (`scenes/boot.tscn`)

### 6.1. Назначение, точный порядок шагов и UX
- `project.godot` → `run/main_scene = "res://scenes/boot.tscn"`.
- Сцена `scenes/boot.tscn` (`scripts/ui/boot_screen.gd`): `Control` full-rect с фоном `UiTokens.STAGE_BG`, не использует `UiTransition`.
- **Отложенный старт `UiMusic`:**
  - В `scripts/ui/ui_music.gd`: добавить публичный идемпотентный метод `start_if_needed() -> void` (если `_started` или `_tracks.is_empty()` или `instant` — return; иначе запускает первый трек и пилюлю `NowPlaying`).
  - В `UiMusic._ready()`: отложенно (`call_deferred("_autostart_if_not_boot")`) проверяет `var cs := get_tree().current_scene; if cs == null or cs.scene_file_path != "res://scenes/boot.tscn": start_if_needed()`. Таким образом:
    - при обычном запуске через `boot.tscn` музыка **не** стартует на буте и пилюля не сгорает под `UiBusy`;
    - при запуске любой другой сцены напрямую из редактора (F6) музыка стартует автоматически;
    - `main_menu._ready()` всегда вызывает `UiMusic.start_if_needed()` — музыка и пилюля стартуют ровно при появлении главного меню.
- **Идемпотентность `CareerWarmup.start()`:**
  - В `CareerWarmup` добавляется статический флаг `_warmed := false` (`is_warmed() -> bool`, `mark_warmed() -> void`). В начале `CareerWarmup.start()` проверяется `if _warmed: return` — это автоматически предотвращает повторный запуск прогрева во всех 5 точках (`main_menu.gd`, `career_start.gd`, `career_new.gd`, `career_load.gd`, `career_hub.gd`).
- **Шаги `BootScreen` (по 1 шагу за кадр при активном `UiBusy.begin_named(&"scene_load", -1, ..., true, true)`):**
  1. **Кадр 1 (конфиг и тема):** `UiTheme.load_or_build()`, `SettingsStore.apply_graphics_once()`, `SettingsStore.apply_audio()`, `ShellState.set_match_options(SettingsStore.match_options())`.
  2. **Кадр 2 (каталог БД):** `var cat := TeamCatalog.shared(); cat.load_data_root(); cat.warm_clubs()`. (`MainMenu`, `CareerStart`, `CareerLoad` и `CareerNew` переводятся на `TeamCatalog.shared()`, чтобы переиспользовать открытый каталог и фоновый `warm_clubs()` без повторного открытия БД.)
  3. **Кадр 3 (3D-превью форм):** `KitPreview3D.prewarm(self)` (неделимый GPU/сценный шаг).
  4. **Кадр 4 (C++ runtime без матча):** `var rt := GpfSliceScript.acquire_runtime(get_tree()); if rt != null and rt.is_inside_tree(): GpfSliceScript.start_runtime(rt)` (неделимый C++ шаг).
  5. **Кадры 5..N (компиляция байткода, строго по 1 скрипту на кадр):** обход `CareerWarmup.ALL`, после завершения — `CareerWarmup.mark_warmed()`.
  6. **Финал (handoff в `MainMenu`):** `var packed := load("res://scenes/main_menu.tscn") as PackedScene`, `get_tree().change_scene_to_packed(packed)`. В `main_menu._ready()`:
     - вызывает `UiMusic.start_if_needed()`,
     - `CareerWarmup.start(...)` мгновенно пропускается благодаря `if _warmed: return`,
     - идемпотентно вызывает `KitPreview3D.prewarm` / `_warm_runtime` только если не прогрето,
     - после первого кадра отрисовки вызывает `UiBusy.end_named(&"scene_load")` → плавный `0.28 s` fade-out `UiBusy` поверх полностью готового главного меню.

### 6.2. Точный состав `CareerWarmup.ALL` (`scripts/ui/career_warmup.gd`)
Список групп и точных путей `res://...` (все 45 путей сверены с деревом репозитория):
- `ENTRY` (5):
  `res://scripts/ui/career_hub.gd`, `res://scripts/ui/career_new.gd`, `res://scripts/ui/career_load.gd`, `res://scripts/ui/career_squad_view.gd`, `res://scripts/ui/career_transfers_view.gd`.
- `TRANSFERS` (15):
  существующий список `CareerWarmup.TRANSFERS` без изменений.
- `INBOX` (2):
  `res://scripts/ui/career_inbox_view.gd`, `res://scripts/ui/career_tournament_view.gd`.
- `OFFICE` (8):
  `res://scripts/ui/career_office_view.gd`, `res://scripts/ui/career_finances_view.gd`, `res://scripts/ui/career_board_view.gd`, `res://scripts/ui/career_summary_view.gd`, `res://scripts/ui/career_jobs_view.gd`, `res://scripts/ui/career_youth_roster_view.gd`, `res://scripts/ui/career_youth_scouts_view.gd`, `res://scripts/ui/career_academy_view.gd`.
- `SEASON` (7):
  `res://scripts/ui/career_season_view.gd`, `res://scripts/ui/career_calendar_view.gd`, `res://scripts/ui/career_fixtures_view.gd`, `res://scripts/ui/career_team_stats_view.gd`, `res://scripts/ui/career_player_stats_view.gd`, `res://scripts/ui/career_other_leagues_view.gd`, `res://scripts/ui/career_match_report_modal.gd`.
- `SHELL` (8):
  `res://scripts/ui/career_start.gd`, `res://scripts/ui/controller_select.gd`, `res://scripts/ui/team_select.gd`, `res://scripts/ui/kit_select.gd`, `res://scripts/ui/prematch.gd`, `res://scripts/match/gpf_game_plan.gd`, `res://scripts/ui/settings_screen.gd`, `res://scripts/ui/network_menu.gd`.
- `ALL = ENTRY + TRANSFERS + INBOX + OFFICE + SEASON + SHELL` (45 скриптов; на 60 FPS компиляция занимает ~0.8–1.5 с).

### 6.3. Безопасность разработки и тестов (Skip-путь и самодостаточность)
- **Skip-путь:** если `DisplayServer.get_name() == "headless"` **или** `OS.get_environment("GPF_SKIP_BOOT") == "1"`:
  - `BootScreen._ready()` **не** вызывает `UiBusy.begin_named()`, **не** запускает прогрев,
  - сразу планирует прямой переход: `get_tree().change_scene_to_file.call_deferred("res://scenes/main_menu.tscn")`.
- **Самодостаточность `main_menu.tscn`:** запуск `res://scenes/main_menu.tscn` напрямую (из редактора или в тесте, минуя `boot.tscn`) продолжает работать автономно: `main_menu._ready()` вызывает `UiTheme`, `SettingsStore`, `UiMusic.start_if_needed()`, `CareerWarmup.start(self, CareerWarmup.ALL)`, `KitPreview3D.prewarm.call_deferred(self)` и `_warm_runtime.call_deferred()`.
- **Никаких 3D-ассетов матча на буте:** `gpf_stadium.glb`, `gpf_pitch.glb` и `generate_pitch_maps` остаются исключительно в `gpf_slice.gd`.

---

## 7. Целевые показатели (KPI) и критерии приёмки

Все миллисекундные пороги ниже заданы для **debug-сборки Godot 4.7.2 на локальной машине разработки** и проверяются воспроизводимым headless-бенчмарком **`tests/bench_ui_perf.gd`** на синтетической фикстуре с фиксированным сидом (`seed = 42`, UEFA-карьера за `FC Barcelona` с 3 открытыми мировыми лигами `GB1`/`IT1`/`DE1` и 4 сохранёнными слотами во временной директории):

| Операция | База (было) | Цель (единый порог) | Индикатор `UiBusy` |
|---|---:|---:|---|
| `CareerSearch.search` (cold default / `group="FWD", sort="overall"` / `name="silva"`) | `2 188 / 1 582 / 552 мс` | **≤ 50 / ≤ 60 / ≤ 200 мс** | Не требуется |
| 1-й день трансферного окна (`step_day` → `CareerWorldMarket` cold, при прогретом `warm_clubs`) | `996 мс` | **≤ 280 мс** (~3.5×; ~65 мс SQL + GDScript-разбор 42.9k строк агрегатов) | Не требуется |
| `CareerSaveStore.scan_meta` (4 сейва по ~1.7–3.9 МБ) | `223 мс` | **≤ 10 мс** | Не требуется |
| `CareerPlayerStatsModel.build` / `CareerTeamStatsModel.build` (warm) | `125 / 160 мс` | **≤ 20 / ≤ 25 мс** | Не требуется |
| `CareerOfficeView._ready()` | `234 мс` | **≤ 15 мс** | Не требуется |
| Первый вход в `OTHER LEAGUES` (синхронная часть открытия) | `422 мс` | **≤ 100 мс** | Только при досимуляции лиги |
| `CareerSaveStore.save` / `load_career` (фикс. сейв после сезона) | `130 / 194 мс` | **≤ 70 / ≤ 110 мс** | Только при входе в хаб |
| `CareerSeason.next_season` (107 T1-лиг + 3 открытых + UEFA) | `32 743 мс` | **≤ 2 500 мс** | `UiBusy` (60 FPS, `budget = 5 ms`) |
| `CareerFactory.create_async` / `CareerJobs.switch_club_async` | `1 183 / 774 мс` (фриз) | Без фриза: `budget = 5 ms/frame` (суммарно без регрессии; `switch_club` ускорен за счёт `batch_club_strengths`) | `UiBusy` (60 FPS, `immediate = true`) |
| `START MATCH` / `RESTART MATCH` / `Network` | `~2 000 мс` (`UiConnecting`) | `~2 000 мс` | Единый `UiBusy` (`Symbol.PITCH`) |
| Boot → `Main Menu` | `849 мс` + фриз на 1-м клике | **~1.5–2.0 с** плавного бута, **0 мс** компиляции экранов после | `UiBusy` (`Symbol.PITCH`) |

### Обязательные инварианты приёмки
1. **Побитовый детерминизм:**
   - Парные тесты проверяют точное совпадение: `of_lower.py` vs C++ `of_lower()` на всех строках `players.name`; `TeamCatalog.batch_club_strengths()` vs `load_team_rating()["average"]` на всех клубных командах `career_clubs()` (`abs(a - b) < 1e-6`, с дефолтами `55.0` / `60.0` для 11 клубов без игроков; без 246 национальных сборных `NAT`); `CareerSquad.rosters_batch()` vs `CareerSquad.roster()`; `CareerSearch.search()` на индексированной БД vs на временной неиндексированной копии с `TEMP TABLE` (изолированной через `load_data_root(tmp_dir)`); `CareerPlayerStatsModel` / `CareerTeamStatsModel` до/после батчей; и `next_season_async` / `create_async` / `switch_club_async` / `play_next_match_async` / `advance_to_async` vs их синхронные эталоны.
2. **Обратная совместимость сейвов:**
   - `Career.SAVE_VERSION == 2`; старые v2-сейвы без `.meta.json` и с pretty-JSON (включая `UNEMPLOYED` и битые/несовместимые файлы) корректно читаются в `scan()`, `scan_meta()`, `CareerFactory.list_entries()`, `CareerStart` и `MainMenu`; `.meta.json` никогда не ломает `scan()` и лениво восстанавливается.
3. **Память:**
   - Ни одного нового глобального кэша полных составов/игроков/таблиц; `TEMP TABLE of_names` не создаётся при проиндексированной `open_football.sqlite` (проверяется через `SELECT COUNT(*) FROM sqlite_temp_master WHERE name='of_names' == 0`).
4. **Плавность анимации `UiBusy`:**
   - Для всех time-sliced GDScript-операций (`ensure_up_to_async`, `next_season_async`, `create_async`, `switch_club_async`, `play_next_match_async`, `advance_to_async`) headless-тест с `force_slice = true` и `budget_ms = 5.0` подтверждает многокадровый yield (`yield_count >= 2` на нетривиальной задаче) и удержание медианы слайсов в пределах бюджета (без зависания на одном гигантском цикле).
   - Неделимые нативные/GPU-шаги (`GpfSliceScript.start_runtime`, `KitPreview3D.prewarm`, C++ `runtime.net_start`) явно изолированы в отдельные кадры (с `instant = true` там, где блокировка следует немедленно) и не смешиваются с GDScript-циклами.
5. **Отсутствие регрессий:**
   - `UiConnecting` полностью удалён; все тесты `tests/check_ui_busy.gd`, `tests/check_career_*.gd`, `tests/check_prematch_*.gd`, `tests/check_network_*.gd`, `tests/check_main_menu_*.gd`, `tests/check_boot_screen.gd` (новый) и `tests/bench_ui_perf.gd` (новый) проходят с 0 ошибок.

---

## 8. План реализации (утверждённый порядок: `1A → 1B → 2 → 3`)

1. **Этап 1A (SQL + БД + батчи):**
   - Создать `tools/of_lower.py` (порт `sqlite_query.cpp:lower_codepoint`), обновить `tools/build_open_football_db.py` и `tools/optimize_game_db.py`, прогнать на `data/databases/default/open_football.sqlite`.
   - Исправить `_loaded_root` в `TeamCatalog.sql_query()` / `warm_clubs()`, обновить `TeamCatalog.prepare_sql_names()`, добавить `career_player_briefs()`, `career_squads_batch()`, `batch_club_strengths()`, `CareerSquad.rosters_batch()`.
   - Перевести `CareerPlayerStatsModel` (в т.ч. `_build_from_archive`), `CareerTeamStatsModel`, `CareerWorldLeagues._build_archive_leaders()` на батчи.
   - Прогнать тесты паритета (`of_lower`, `tests/check_career_transfer_search.gd`, `batch_club_strengths`, `rosters_batch`, `stats models`).
2. **Этап 1B (Сейвы + `next_season` + ленивый UI):**
   - Реализовать компактный JSON + `<id>.meta.json` + `scan_meta()` в `CareerSaveStore`, перевести `CareerFactory.list_entries()`, `MainMenu` и `CareerStart` (с `TeamCatalog.shared()` и поддержкой `UNEMPLOYED`).
   - Ускорить `CareerSeason.next_season()` / `CareerWorld.world_season()` / `CareerWorldLeagues` (`batch_club_strengths` + единый ключ `precomputed_finished`), а также `_catchup_simulate_before` в `CareerJobs` (сохраняя дефолт `60.0`).
   - Сделать ленивыми 6 подэкранов в `CareerOfficeView` и очередь флагов `4 ms/frame` в `CareerOtherLeaguesView` (удалив `_loading_overlay`).
   - Прогнать `check_career_save_store.gd`, `check_career_jobs.gd`, `check_career_season.gd`, `check_career_world_leagues.gd`, `check_career_office_landing_ui.gd`, `check_career_other_leagues_ui.gd`.
3. **Этап 2 (Единый `UiBusy` + time-slicing):**
   - Добавить `begin_named` / `end_named` / `has_named`, `instant`, `cancel` в `UiBusy` (с очисткой `_named_tokens` в `end` / `hide_now`).
   - Заменить все вызовы `UiConnecting` (`UiTransition`, `prematch`, `gpf_slice`, `network_match_hub`, `network_sides`, `CareerHub`, `MainMenu`, `CareerStart`, `CareerLoad`, `CareerNew`), удалить `UiConnecting` и обновить `tests/check_prematch_vote.gd`.
   - Реализовать `next_season_async`, `create_async`, `switch_club_async` (+ `CareerInbox.resolve_choice_async`), `play_next_match_async`, `advance_to_async` и подключить их во всех UI-точках (`CareerHub` включая `_on_play_pressed`, `CareerNew`, `CareerJobsView._accept_selected_offer_async`, `CareerInboxView`).
   - Прогнать `check_ui_busy.gd` (расширенный тестами `begin_named`/`instant`/`cancel`/parity `_async`), `check_career_jobs_ui.gd`, `check_prematch_*.gd`, `check_network_*.gd`, `check_career_*.gd`.
4. **Этап 3 (Boot-экран + финальная верификация):**
   - Добавить `UiMusic.start_if_needed()` и отложенный автостарт.
   - Расширить `CareerWarmup.ALL` + `is_warmed()` / `mark_warmed()` + ранний выход `if _warmed: return` в `CareerWarmup.start()`; перевести `CareerLoad` / `CareerNew` на `TeamCatalog.shared()`.
   - Создать `scenes/boot.tscn` и `scripts/ui/boot_screen.gd`, переключить `project.godot` → `run/main_scene`, добавить `tests/check_boot_screen.gd` и `tests/bench_ui_perf.gd`.
   - Прогнать полный набор тестов и живой запуск игры; обновить `docs/wiki/карьера.md`, `docs/wiki/ui-design-system.md` и дописать запись в `log.md`.
