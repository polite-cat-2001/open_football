# Система патчей (PES-style) и чистая базовая поставка

Status: ready for implementation (audited — 0 Critical, 0 Major), 2026-12-22.  
Ключевые файлы и подсистемы: `scripts/data/team_catalog.gd`, `scripts/data/ui_assets.gd`, `scripts/data/kit_catalog.gd`, `scripts/data/kit_texture.gd`, `scripts/data/league_regulations.gd`, `scripts/data/intl_calendar.gd`, `scripts/data/match_package.gd`, `scripts/data/settings_store.gd`, `scripts/data/shell_state.gd`, `scripts/ui/boot_screen.gd`, `scripts/ui/ui_music.gd`, `scripts/ui/kit_shirt_3d.gd`, `scripts/ui/kit_art.gd`, `scripts/ui/pause_lineup.gd`, `scripts/ui/team_select.gd`, `scripts/ui/career_club_info.gd`, `scripts/ui/career_shirt_number.gd`, `scripts/ui/career_squad_view.gd`, `scripts/ui/career_jobs_view.gd`, `scripts/ui/career_load.gd`, `scripts/ui/career_team_stats_view.gd`, `scripts/ui/career_calendar_view.gd`, `scripts/ui/career_tournament_intro.gd`, `scripts/ui/main_menu.gd`, `scripts/ui/settings_screen.gd`, `scripts/ui/network_menu.gd`, `scripts/ui/network_sides.gd`, `scripts/ui/network_lobby.gd`, `scripts/ui/network_match_hub.gd`, `scripts/net/net_shell.gd`, `scripts/career/career.gd`, `scripts/career/career_job.gd`, `scripts/career/career_jobs.gd`, `scripts/career/career_save_store.gd`, `scripts/career/career_factory.gd`, `scripts/career/career_search.gd`, `scripts/career/career_berths.gd`, `scripts/career/career_competitions.gd`, `scripts/career/career_season.gd`, `scripts/career/career_world.gd`, `scripts/career/career_coefficients.gd`, `scripts/career/career_country_coefficients.gd`, `scripts/career/career_confederation.gd`, `scripts/career/career_europe.gd`, `scripts/career/career_pyramids.gd`, `scripts/career/career_intro.gd`, `scripts/ui/career_hub.gd`, `scripts/ui/career_tournament_model.gd`, `shaders/kit_uv.gdshader`, `gdextension/src/sqlite_query.{h,cpp}`, `gdextension/src/gpf_runtime_node.{h,cpp}`, `export_presets.cfg`, `tools/build_open_football_db.py`, `assets/data/*.json`.  
Связанные документы: `docs/wiki/team-catalog.md`, `docs/wiki/match-package.md`, `docs/wiki/карьера.md`, `docs/wiki/пайплайн-данных.md`, `docs/wiki/music.md`, `docs/wiki/ui-design-system.md`.

---

## 1. Проблема и мотивация

Сейчас в рабочем дереве данных `open_football` используются реальные названия, логотипы, гербы и составы с Transfermarkt (`open_football.sqlite`: 107 стран, 285 лиг, 4 757 команд, 124 417 игроков), реальные названия турниров и клубов в `assets/data/*.json` и нескольких GDScript-файлах карьеры, ~60k вырезанных фото игроков в `assets/faces/` и коммерческие треки в `assets/music/`.

Публиковать такую поставку на официальных площадках (Steam, EGS, сторы) нельзя даже в некоммерческом статусе: товарные знаки лиг/клубов, авторские права на гербы/лого/фото/музыку и имиджевые права игроков (FIFPro / Right of Publicity) приводят к DMCA/trademark takedown и блокировке страницы.

При этом игра уже имеет архитектурное преимущество: C++-ядро симуляции (`onthepitch/`) полностью отвязано от SQL и получает `MatchPackage` из Godot, а `UiAssets`, `KitCatalog` и `TeamCatalog` читают файлы напрямую с диска в рантайме.

**Цель:** разделить проект на две части:
1. **Юридически чистую базовую поставку** (входит в Steam-билд): полноценное обезличенное зеркало всех 285 лиг и 4 757 клубов с оригинальными процедурными гербами, короткими 1–2-словными вымышленными названиями турниров, узнаваемыми клубами по городу/цветам, псевдонимами игроков, без реальных фото лиц и без коммерческой музыки.
2. **PES-подобную двухуровневую систему пользовательских патчей** (`DB-датапак` + комбинируемые `косметические оверлеи`), со встроенным менеджером патчей, импортом `.zip`/`.ofpatch`, интерактивным экраном разрешения конфликтов, горячим применением без перезапуска, готовностью к Steam Workshop и последующей эфемерной сетевой пересылкой ассетов матча от хоста клиенту.

Текущие локальные реальные данные разработчика переводятся в обычный локальный патч («догфудинг»): система патчей ежедневно проверяется на полном реальном объёме данных, а реальные ассеты физически не попадают в релизную сборку.

---

## 2. Цели и границы (Scope / Non-Goals)

### Входит в v1 (Этапы 0–5)
- **Офлайн-генератор чистой базы (`tools/build_clean_base.py`)** и **процедурный SVG→PNG генератор гербов/бейджей (`tools/generate_clean_crests.py`)**, плюс инструмент упаковки реальных данных разработчика из отдельного исходного каталога в локальный патч (`tools/export_real_patch.py`, по умолчанию `type = "overlay"`, с флагом `--type database`).
- **Зачистка всех хардкодных реальных названий и источников** во всех 12 файлах `assets/data/*.json` (9 рантайм-файлов очищаются и поддерживают переопределение в DB-датапаке, `world_map.json` остаётся чистым встроенным, 2 служебных файла `tournament_logos.json` и `uefa_access.json` исключаются из релизного экспорта — см. таблицу в §3.1), миграция связки кубков `CareerBerths` / `CareerSeason` / `CareerWorld` с текстового `label` на стабильные `competition_id`, и перевод всех мест отображения названий турниров (включая чтение из сейвов карьеры) на единый резолвер `TournamentNames`.
- **Ядро патч-системы (`PatchRegistry`, `PatchStore`, `PatchConflicts`, `PatchImporter`)**:
  - Уровень 1: 0 или 1 активный **DB-датапак** (`type = "database"`), заменяющий `open_football.sqlite` (и опционально любой из 9 рантайм-файлов `assets/data/*.json`).
  - Уровень 2: любое количество активных **косметических оверлеев** (`type = "overlay"`), переопределяющих названия турниров/клубов/стадионов/игроков, гербы, лого турниров, формы (`kits.json` + PNG UV-текстуры), лица игроков и музыку оболочки.
  - Безопасная загрузка с изоляцией битых патчей, двухшаговый импорт `.zip`/`.ofpatch` с защитой от zip-slip и корректным освобождением файловых дескрипторов на Windows, сохранение порядка и строго транзитивных решений конфликтов в `user://patches/load_order.json`, живая перезагрузка кэшей по кнопке `APPLY CHANGES` без перезапуска процесса.
- **Кастомные PNG-текстуры форм и 3D-рендеры маек везде**:
  - Расширение `shaders/kit_uv.gdshader` и `KitTexture` для наложения PNG UV-текстуры формы с сохранением карты нормалей ткани и `shade_multiplier` (включая внутреннюю поверхность `gpf_kit_inner`).
  - Общий кэшируемый 3D-генератор миниатюр маек `KitThumbnail3D` (256×256 RGBA на базе `res://assets/models/gpf_kit_showcase.glb`, с `transparent_bg = true` и headless-fallback на 2D), заменяющий 2D-силуэты в `CareerClubInfo`, `PauseLineup`, `CareerShirtNumberScreen` и `CareerSquadView`.
- **Музыка оболочки из патчей**: расширение `UiMusic` для чтения внешних `.mp3` из `music/` активных патчей с режимами `"append"` и `"replace"`.
- **Совместимость с карьерой**: прозрачная работа косметических оверлеев с существующими сейвами (без затрагивания регенов академии и с живым обновлением названий кубков/лиг через `TournamentNames`); запись и проверка `datapack` (`id` + `hash`) в `Career`, `CareerSaveStore`, `CareerFactory.list_entries()` и `MainMenu._refresh_career()` с модалкой `SWITCH & LOAD`.
- **UI Менеджера патчей и экрана разрешения конфликтов**: новая 7-я плитка `DATAPACKS` в `SETTINGS` главного меню (сетка `SettingsGrid` 4×2, отсутствует в паузе матча), оверлей `PatchManagerView` под `MainMenu/Design` с полной поддержкой клавиатуры, мыши и геймпада (`UiNav`); трёхступенчатое разрешение конфликтов (всё разом / по категориям / поштучно) с возможностью перерешать в любой момент.
- **Сетевая игра — Этап 1 (входит в v1, Этап 5)**: локальная независимая косметика + проверка совпадения активного DB-датапака (`datapack_id`, `datapack_hash`) в лобби через минимальное расширение C++ `NetLobbyState` (`netmatchsession.cpp`, `gamelib`) и `GpfRuntimeNode.set_lobby_datapack()` / `net_lobby()` (`open_football_gdext`), без каких-либо правок симуляции матча `onthepitch/`.

### Входит в Этап 2 (отдельный последующий трек — Этап 6, интерфейсы закладываются в v1)
- **Эфемерная сетевая пересылка ассетов одного матча от хоста клиенту (`NetworkMatchAssets`)**:
  - Чанковая передача по C++ сетевому протоколу (`netmatchsession.cpp` в `gamelib`) в `NetworkMatchHub` перед стартом матча: `MatchPackage` (через явный wire-сериализатор `Vector2`/`Vector3`) + 2 герба + лого лиги + 2 выбранные PNG-формы + до 36 лиц заявки (~0.7–1.2 МБ).
  - Хранение строго в RAM (`NetworkMatchAssets` — самый верхний временный слой в `UiAssets` и `KitTexture`), никогда не пишется на диск, гарантированно очищается при выходе из хаба, `NetShell.leave()` и `gpf_slice._exit_tree()`.
  - Умный дефолт с переключателем `SettingsStore.net_use_host_assets` (`"auto"` | `"always"` | `"never"`, редактируется в `SettingsScreen → MATCH OPTIONS`).

### Не входит в v1 (Non-Goals)
- Подмена 3D-ассетов матча (стадионы, газоны, мячи, рекламные щиты, модели игроков, анимации, звуки матча).
- Внутриигровой редактор составов/клубов/форм (аля PES Edit Mode) — моддеры редактируют открытые текстовые файлы и картинки внешними инструментами.
- Непосредственная интеграция SDK Steamworks для загрузки из Steam Workshop в v1 (в v1 закладывается архитектура источников папок `PatchRegistry.add_source_root()`, чтобы позже Workshop просто монтировал свои каталоги с `read_only = true` без переписывания менеджера).
- Автоматическая скачка/распространение патчей с реальными брендами со стороны разработчика или встроенный браузер сторонних сайтов.
- Миграция сейвов карьеры версии 1 (по-прежнему поддерживается только `SAVE_VERSION = 2`).
- Удаление 2D-класса `KitArt` из репозитория (`KitArt` остаётся как headless-fallback и заглушка на 2 кадра первичного 3D-рендера).

---

## 3. Чистая базовая поставка

### 3.1. Инвариант стабильных ID, разделение директорий, `assets/data/*.json` и `export_presets.cfg`
- **Идентификаторы сохраняются:** `countries.id`, `teams.id`, `players.id` (числовые) и `leagues.id` / ID кубков / континентальных турниров (`ES1`, `GB1`, `FAC`, `CGB`, `CIT`, `CDR`, `DFB`, `FRC`, `POPO`, `CL`, `EL`, `UCOL`, `NAT` и т.д.) остаются прежними стабильными ключами.
- **Разделение рабочих директорий данных (воспроизводимость генерации):**
  - Канонический исходный набор реальных данных разработчика хранится в отдельной gitignored директории вне `data/` (передаётся флагом `--source-dir` или переменной окружения `OF_REAL_SOURCE_DIR`, например `../open_football_real_source/`). Скрипт `tools/build_clean_base.py` открывает `--source-dir` строго на чтение и никогда его не перезаписывает — это позволяет в любой момент пересобрать чистую базу (например, с `--player-names random`) или перегенерировать локальный патч разработчика через `tools/export_real_patch.py`.
  - После Этапа 5 рабочая папка `data/` в дереве проекта содержит **чистую базовую поставку** и копируется рядом с `OpenFootball.exe` при релизной сборке.
- **Структура файлов и путей чистой базы под `data/`:**
  - `data/databases/default/open_football.sqlite` (чистая БД), `open_football_eligibility.json`, `open_football_manifest.json` (`base_kind = "clean"`, `base_hash = "<16 hex>"`, `sqlite_size = <bytes>`), `kits.json` (чистые цвета/паттерны без брендов).
  - `data/databases/default/images_countries/` — официальные государственные флаги стран (сохраняются).
  - `data/raster/teams_emblems/<team_id>.png` — 4 757 сгенерированных чистых гербов (`256×256` RGBA PNG). В БД колонки переводятся на нейтральные пути без реальных слагов: `teams.career_logo = "/raster/teams_emblems/<id>.png"`, `teams.logo_url = ""` (для клубов; для сборных — `"images_countries/<country_id>.png"`), `teams.kit_url = "kits/<id>"`. Соответственно, в `MatchPackage._asset_url(value)` (`scripts/data/match_package.gd:204–207`) пустой аргумент (`str(value).strip_edges().is_empty()`) возвращает `""` (а не `"databases/default/"`), а путь, уже начинающийся с `"databases/default/"`, возвращается без повторного префикса.
  - `data/raster/tournaments/<comp_id>.png` и `data/raster/tournaments_outline/<comp_id>.png` — ~300 сгенерированных чистых бейджей турниров (`139×181` RGBA PNG). В БД `leagues.logo_url = ""`.
  - Устаревшие каталоги `data/databases/default/images_leagues/`, `data/databases/default/images_leagues_outline/`, `data/databases/default/images_teams/` полностью удаляются из чистой поставки.
  - Из релизной БД (`meta`, текстовые колонки) и релизных JSON/UI-текстов вычищаются любые упоминания `Transfermarkt` / `tm_id`. *(Граница зачистки: внутренний ключ `"tm_id"` в рантайм-словарях GDScript — `TeamCatalog`, `KitCatalog.kits_for`, `UiAssets.country_flag`, `MatchPackage` — сохраняется для совместимости читателей и затрагивается только при отдельном согласованном рефакторинге всех читателей.)*
  - Стартовая пара Quick Match (`ShellState.DEFAULT_HOME_TEAM_ID = 131`, `DEFAULT_AWAY_TEAM_ID = 418`) привязана к ID; из комментариев/UI убираются хардкодные названия клубов.

- **Полный реестр всех 12 файлов `assets/data/*.json` (плюс `assets/data/locales/*.json`):**

| Файл `assets/data/` | Потребитель в рантайме | Действие `build_clean_base.py` / релиз | Переопределяется в `<db_pack>/database/data/` | Метод сброса кэша |
|---|---|---|---|---|
| `competitions.json` | `CareerCompetitions` | Вымышленные `label` кубков (§3.2); удалить `_comment`, `_dropped`, а внутри каждого `competitions.<id>` удалить `source`, `note` | Да | `CareerCompetitions.reload()` |
| `confederations.json` | `CareerBerths`, `CareerConfederation`, `CareerContinental`, `CareerEurope`, `CareerIntro` | Миграция `uefa.cup_slots[].main_cup`/`second_cup` → `main_cup_id`/`second_cup_id`; заменить `competitions[].name` во всех 5 не-УЕФА конфедерациях на чистые названия из §3.4; очистить текстовые пометки с брендами в `uefa.coefficients[].extra` (оставив только техническое `"+1 (EPS)"` / `null`); удалить все исследовательские/текстовые поля и секции (рекурсивно + whitelist рантайм-полей): `_comment`, `source`, `quote`, `quote_sources`, `quote_drop_down`, `quote_cc`, `note`, `notes`, `drop_down_note`, `clubs_note`, `allocation_rule`, `uefa.title_holders`, `uefa.traps`, `caf.single_berth_pattern` (если содержит `quote`) и любые вложенные `*.note`/`*.quote`/`*.source` внутри `bands[]`, `cup_slots[]`, `drop_downs[]`, `rebalancing`, `slots[]` | Да | `CareerBerths.reload()` |
| `league_regulations.json` | `LeagueRegulations` | Удалить `_comment`, `_generated`, а внутри каждого `leagues.<id>` — `source`, `note` (и рекурсивно любые `*.note`/`*.source`); очистить упоминания реальных брендов турниров, включая `format.stages[].label` (в частности `BU1`: `"Conference League group"` → `"Conference Cup group"`, `EC1N`: `"Copa Sudamericana quadrangular"` → `"Copa Plata quadrangular"`) | Да | `LeagueRegulations.reload()` |
| `league_pyramids.json` | `CareerPyramids`, `CareerWorldLeagues`, `CareerIntro`, `CareerTournamentModel` | Рантайм читает строго whitelist: `leagues.<id>.{level, size, closed_up, closed_down, country}` и `boundaries[].{country, upper, lower, up_total, down_total, up_playoff, down_playoff}`. Удалить `_comment`, `_generated`, верхнеуровневые секции `conflicts` и `missing`, а внутри `leagues.<id>` и `boundaries[]` удалить `playoff` (включая `playoff.entries` и `playoff.note`), `format` (включая `format.stages[].name` и `format.note`), `note`, `selection`, `source` | Да | `CareerPyramids.reload()` |
| `continental_2026.json` | `CareerConfederation` | Удалить верхнеуровневые `_comment` и `source`, а внутри каждой записи `<CONF>.competitions.<id>` (`CONCACAF.competitions.CCL`, `CONMEBOL.competitions.{CLI,CS}`, `AFC.competitions.{ACLE,ACL2,AFCP}`) удалить секции `missing` и `replacements` (содержат реальные названия клубов и не читаются в рантайме `CareerConfederation`) и заменить `<CONF>.competitions.<id>.label` на чистые названия из §3.4 (или удалить — UI читает имя через `TournamentNames`) | Да | `CareerConfederation.reload()` |
| `europe_2026_27.json` | `CareerEurope` | Удалить `source`, `_comment`, текстовые `reason` и реальные имена клубов в `replacements`/`missing` (остаются только ID и ключи `CL`/`EL`/`UCOL`) | Да | `CareerEurope.reload()` |
| `club_coefficients.json` | `CareerCoefficients` | Удалить `"source"` (`kassiesa.net`), `"basis"`, `"missing"`, а внутри каждого клуба в `"clubs"` удалить `"name"` и `"source_name"` (реальные названия клубов; рантайм читает только `country`, `points`, `country_part`) | Да | `CareerCoefficients.reload()` |
| `country_coefficients.json` | `CareerCountryCoefficients` | Удалить `"source"` (`kassiesa.net`), `"basis"` (упоминание UEFA) | Да | `CareerCountryCoefficients.reload()` |
| `intl_calendar.json` | `IntlCalendar` | Удалить `"_comment"` и `"rules[].source"` (URL Wikipedia); заменить бренды (`FIFA`, `UEFA`, `CONMEBOL`, `CONCACAF`, `AFC`, `Africa Cup of Nations`, `Olympic`) в `rules[].label` на нейтральные (`"International Window"`, `"World Finals"`, `"Continental Finals"`, `"Summer Games"`) | Да | `IntlCalendar.reload()` |
| `world_map.json` | `CareerYouthScouting`, `CareerScoutMapPanel` | Чистые геополигоны стран, брендов/URL нет — остаётся встроенным без изменений | Нет | — |
| `tournament_logos.json` | **Нет** (офлайн-скрипт скачки лого) | **Исключается из релизного экспорта** (переносится в `tools/` или добавляется в `exclude_filter` `export_presets.cfg` — содержит сотни URL `img.a.transfermarkt.technology`) | Нет | — |
| `uefa_access.json` | **Нет** (исследовательский дубль `confederations.json`) | **Исключается из релизного экспорта** (переносится в `docs/research/` или добавляется в `exclude_filter` `export_presets.cfg`) | Нет | — |
| `locales/*.json` | `UiText` | Аудит на отсутствие захардкоженных реальных брендов | Нет | — |

  *(Принцип очистки в `tools/build_clean_base.py`: для `confederations.json` и `league_pyramids.json` используется рекурсивная зачистка редакционных/источниковых ключей (`_*`, `source`, `quote*`, `*note*`, `notes`, `allocation_rule`, `traps`, `title_holders`, `conflicts`, `missing`, `selection`) в паре с whitelist рантайм-полей, чтобы ни одно вложенное упоминание реальной лиги, клуба или URL не попало в чистую поставку. Технические маршрутные коды конфедераций в структурных ключах/enums — например `"uefa"`/`"conmebol"`/`"afc"`/`"caf"`/`"concacaf"`/`"ofc"` в `confederations.json`, `continental_2026.json` и `intl_calendar.json:rules[].applies_to` — являются внутренними ключами маршрутизации и **никогда не выводятся в UI напрямую**: любое отображение региона/конфедерации игроку проходит через `TournamentNames.confederation_label(code)` (§3.4).)*

- **Правки `export_presets.cfg` (релизный экспорт Steam):**
  - Сейчас `data/*` и `assets/faces/*` уже в `exclude_filter`, но `assets/music/*` и лишние JSON попадают в `.pck` из-за `include_filter="*.json, *.cfg, *.gdextension"`.
  - В `exclude_filter` пресета `Windows Desktop` (и любых новых релизных пресетов) обязательно добавляются:
    - `assets/music/*` (исключает коммерческие `.mp3` и их `.import` из `.pck`; при появлении лицензионно чистого саундтрека он либо включается явным каталогом, либо кладётся в чистую `data/music/`);
    - `assets/data/tournament_logos.json, assets/data/uefa_access.json` (если не перенесены из `assets/data/`).
  - Релизная поставка = `OpenFootball.exe` + `OpenFootball.pck` + чистая папка `data/` рядом с `.exe`.

### 3.2. Правила генерации обезличенных названий (`tools/build_clean_base.py`)
Скрипт читает канонический источник из `--source-dir` (read-only) и детерминированно строит чистую `open_football.sqlite`, `open_football_eligibility.json`, `open_football_manifest.json` (`base_kind = "clean"`, `base_hash` = первые 16 нижнерегистровых hex-символов SHA-256 `open_football.sqlite`, `sqlite_size`), `kits.json` (чистые цвета/паттерны без брендов) и очищенные копии 9 рантайм-файлов `assets/data/*.json`:

1. **Европейские континентальные турниры (утверждённые точные имена, канонические ID из таблицы §3.4):**
   - `CL` → **`Champions Cup`** (короткое: `CC`)
   - `EL` → **`Europa Cup`** (короткое: `EC`)
   - `UCOL` → **`Conference Cup`** (короткое: `CFC`)
   - `ESC` (суперкубок Европы) → **`Euro Super Cup`** (короткое: `ESC`)
2. **Остальные континентальные турниры (короткие, 1–2 слова; канонические ID из таблицы §3.4):**
   - `CLI` → `Copa Sur`, `CS` → `Copa Plata`, `RECO` → `Recopa Sur`
   - `CCL` → `North Cup`
   - `ACLE` → `Asia Cup`, `ACL2` → `Asia Shield`, `AFCP` → `Asia Plate`
   - `CAF_CL` → `Africa Cup`, `CAF_CC` → `Africa Shield`, `OFC_CL` → `Oceania Cup`
3. **Лиги и национальные кубки (короткие, 1–2 слова, без реальных торговых марок):**
   - Ручной словарь `tools/clean_base_maps/tournaments_top.json` на ~25–30 главных лиг и кубков с локальным колоритом: `GB1` → `Crown 1`, `GB2` → `Crown 2`, `FAC` → `Crown Cup`, `CGB` → `League Shield`, `ES1` → `Iberia 1`, `ES2` → `Iberia 2`, `CDR` → `Copa Sol`, `IT1` → `Calcio 1`, `IT2` → `Calcio 2`, `CIT` → `Coppa Nord`, `L1` → `1. Bund`, `L2` → `2. Bund`, `DFB` → `DE Pokal`, `FR1` → `Ligue Or`, `FR2` → `Ligue B`, `FRC` → `Coupe FR`, `NL1` → `Oranje 1`, `PO1` → `Luso 1`, `POPO` → `Taca Luso`, `BRA1` → `Brasil 1`, `ARGC` → `Liga Sur`, `MEXA` → `Liga Azteca`, `JAP1` → `J-Pro 1`, `RSK1` → `K-Pro 1`.
   - Для остальных ~250 лиг и кубков — детерминированный региональный шаблон в 1–2 слова по языковой группе страны (`Division 1`, `Division 2`, `Liga 1`, `1. Liga`, `Primeira 1`, `Pro 1`, `Cup`, `Supercup`; при совпадении внутри одной страны и тира добавляется `A`/`B` или сторона света `North`/`South`, а в межстрановых контекстах UI может показывать короткий код страны). Никаких реальных охраняемых названий (`Serie A`, `Série A`, `Ligue 2`, `Premier League` и т.п.), громоздких `England — Tier 1` или спонсорских приставок (`Crystalbet`, `Betway`, `McDonald's`).
4. **Сборные (`league_id == "NAT"`):**
   - Остаются реальные названия стран (`France`, `Brazil`, `Spain`, …) и официальные государственные флаги (`images_countries/`), без эмблем национальных футбольных федераций.
5. **Клубы:**
   - Ручной словарь `tools/clean_base_maps/clubs_top.json` для ~150–200 главных клубов (топ-5 лиг + постоянные участники континентальных кубков): город + цвет/район (`Madrid White`, `Barcelona Blau`, `Manchester Sky`, `Manchester Red`, `London North`, `London Blue`, `Munich Red`, `Milan Black-Blue`, `Leipzig White-Red`, …).
   - Для остальных ~4 300 клубов — детерминированный генератор по `(club_id, country_id, original_name, color1, color2)`:
     - удаляются коммерческие бренды/спонсоры (список стоп-слов: `Red Bull`, `RB`, `SAP`, `Bayer`, `PSV` и т.п.) и официальные юридические формы (`CF`, `FC`, `AS`, `SS`, `SV`, `VfB`…);
     - выделяется базовый топоним/город (или фонетическая основа названия) + нейтральный суффикс цвета/типа (`Blue`, `Red`, `White`, `City`, `United`, `Athletic`, `SC`), с гарантией `clean_name != original_name` (case-insensitive) и уникальностью внутри лиги;
     - `shortname` пересчитывается из `clean_name` (3–4 заглавные буквы, уникальные по возможности).
6. **Стадионы:**
   - Формат `<clean_club_name> Stadium` / `Arena` / `Park` / `Field` (выбирается детерминированно по `club_id % 4`). Вместимость (`stadium_seats`) сохраняется.
7. **Игроки (`--player-names phonetic|random`, по умолчанию `phonetic`):**
   - Режим `phonetic` (дефолт): детерминированное фонетико-орфографическое преобразование (`Benzema` → `Benzamo`, `Mbappé` → `Mbabbe`, `Haaland` → `Haland`/`Haalund`, `Yamal` → `Yamali`, `Bellingham` → `Bellinghem`, `Vinícius Júnior` → `V. Junioro`) с жёсткими инвариантами:
     - для обычных двусоставных имён: `clean_lastname != original_lastname` (после нормализации диакритики и регистра);
     - **мононимы** (пустой `firstname` или пустой `lastname`, например `Pedri`, `Gavi`, `Rodri`): трансформируется единственное непустое поле (`Pedri` → `Pedru`, `Rodri` → `Rodro`), гарантируется `clean_display_name != original_display_name`;
     - **короткие (≤ 2 букв) фамилии** (`Li`, `Yu`, `Wu`, `Ba`, `Jo`): преобразуются через таблицу допустимых фонетических замен/удлинений (`Li` → `Lio`/`Lin`, `Yu` → `Yuo`/`Yun`, `Wu` → `Wun`, `Ba` → `Bal`), гарантируя `clean_lastname != original_lastname` при сохранении произносимости;
     - сохраняется произносимость (замена гласных/окончаний/близких согласных по таблицам, без нечитаемых скоплений согласных);
     - поддержка опционального ручного словаря `tools/clean_base_maps/players_top.json` для звёзд;
     - имя (`firstname`) сокращается до инициала либо слегка варьируется, `name` пересобирается из `firstname` + `lastname`.
   - Режим `random`: детерминированная выборка пары `(firstname, lastname)` из независимых открытых частотных словарей по `citizenship` (без совпадения с исходными именем/фамилией и без дублей фамилий внутри одной команды) — позволяет за один прогон скрипта переключить базу на максимальную юридическую изоляцию, если потребуется.
   - `birth_date`: год/возраст сохраняется (чтобы не менять кривую `PlayerStats` и баланс карьеры), день и месяц детерминированно сдвигаются в пределах года (`hash(player_id, salt)`).
   - Фото лиц (`assets/faces/`) в чистую поставку не включаются — в UI показывается штатный силуэт `UiAssets.player_placeholder()`.

### 3.3. Гербы клубов и бейджи турниров чистой базы (`tools/generate_clean_crests.py`)
- **Гейт визуальной приёмки (Этап 0, обязательный шаг перед полной генерацией):** скрипт поддерживает флаг `--sample 20` и рендерит 15–20 пробных гербов (разные цвета и стили: `Barcelona Blau`, `Madrid White`, `Manchester Red`, `Munich Red`, `Milan Black-Blue` и др. + 5 бейджей турниров) в контакт-лист PNG для ручной оценки автором.
- Если пробный контакт-лист одобрен — скрипт генерирует:
  - все 4 757 клубных гербов в `data/raster/teams_emblems/<team_id>.png` (`256×256` RGBA PNG, прозрачный фон);
  - ~300 бейджей турниров в `data/raster/tournaments/<comp_id>.png` и контурные версии в `data/raster/tournaments_outline/<comp_id>.png` (`139×181` RGBA PNG, формат совпадает с текущим `UiAssets`).
  - Детерминированно по `team_id`: выбор формы щита/круга из 12–16 векторных шаблонов + 1 из ~12 геральдических паттернов (вертикальные/горизонтальные полосы, диагональ, четверти, крест, шеврон, кайма, звезда/мяч/корона/лавровый венок) + чистая 2–3-буквенная монограмма из `clean_shortname` в точных клубных цветах `color1`/`color2` (с автоматическим контрастом для текста и обводки).
  - Никаких нейросетей в контуре генерации → не требуется Steam AI-Generated Content Disclosure.
- Если пробный контакт-лист **не** одобрен — шаг генерации ассетов пересматривается отдельно (не блокируя саму патч-систему).

### 3.4. Единый резолвер названий турниров (`TournamentNames`) и миграция связки кубков на ID
Чтобы переименование кубков и лиг в чистой базе и косметических оверлеях работало на 100% экранов и не ломало квалификацию в еврокубки, выполняются два обязательных изменения:

1. **Миграция связки домашних кубков в еврокубковых путёвках с текстового `label` на `competition_id`:**
   - В `assets/data/confederations.json` (секция `uefa.cup_slots`) текстовые поля `"main_cup"` / `"second_cup"` заменяются на стабильные ID **`"main_cup_id"` / `"second_cup_id"`**:
     - England: `"main_cup_id": "FAC"`, `"second_cup_id": "CGB"`
     - Italy: `"main_cup_id": "CIT"`, `"second_cup_id": null`
     - Spain: `"main_cup_id": "CDR"`, `"second_cup_id": null`
     - Germany: `"main_cup_id": "DFB"`, `"second_cup_id": null`
     - France: `"main_cup_id": "FRC"`, `"second_cup_id": null`
     - Portugal: `"main_cup_id": "POPO"`, `"second_cup_id": null`
   - В `scripts/career/career_berths.gd` параметр `cups_by_label: Dictionary` переводится на **`cups_by_id: Dictionary`** (ключ — `competition_id`, например `"FAC"`, значение — `{"winner": club_id, "runner_up": club_id}`). Для обратной совместимости со старыми unit-тестами `_cup_slot` может поддерживать fallback-чтение старых ключей `main_cup`/`second_cup`, только если `main_cup_id` отсутствует.
   - В `scripts/career/career_season.gd` (строки ~669–760 и ~994–1086) и `scripts/career/career_world.gd` (строки ~190 и ~237) словари результатов кубков индексируются строго по `str(entry.get("id", ""))` / `str(cup_id)` вместо `entry["label"]`.

2. **Статический резолвер `TournamentNames` (`scripts/data/tournament_names.gd`, `class_name TournamentNames`) и единая таблица континентальных ID:**
   - Сейчас в коде встречаются 4 схемы континентальных ID (`CL`/`EL`/`UCOL`, `UCL`/`UEL`/`UECL` в `career_hub.gd:2727–2731`, `CONMEBOL:CLI`/`AFC:ACLE`/`CONCACAF:CCL` в `CareerConfederation.FORMATS`, и `libertadores`/`acl_elite`/`champions_cup`/`champions_league` в `confederations.json` и `CareerBerths.zone_map()`, причём `"champions_league"` используется одновременно у `CAF` и `OFC`).
   - Для `tournaments.json` и `TournamentNames` фиксируется **единая каноническая таблица континентальных ID** и явная таблица алиасов:

   | Канонический ID (`tournaments.json`) | Чистое `label` | Чистое `short_label` | Конфедерация | Алиасы в коде / `confederations.json` |
   |---|---|---|---|---|
   | `CL` | `Champions Cup` | `CC` | `UEFA` | `UCL`, `UEFA:CL` |
   | `EL` | `Europa Cup` | `EC` | `UEFA` | `UEL`, `UEFA:EL` |
   | `UCOL` | `Conference Cup` | `CFC` | `UEFA` | `UECL`, `UEFA:UCOL` |
   | `ESC` | `Euro Super Cup` | `ESC` | `UEFA` | `UEFA:ESC` |
   | `CLI` | `Copa Sur` | `CSUR` | `CONMEBOL` | `CONMEBOL:CLI`, `libertadores` |
   | `CS` | `Copa Plata` | `CPLT` | `CONMEBOL` | `CONMEBOL:CS`, `sudamericana` |
   | `RECO` | `Recopa Sur` | `RSUR` | `CONMEBOL` | `CONMEBOL:RECO` |
   | `CCL` | `North Cup` | `NCUP` | `CONCACAF` | `CONCACAF:CCL`, `champions_cup` |
   | `ACLE` | `Asia Cup` | `ACUP` | `AFC` | `AFC:ACLE`, `acl_elite` |
   | `ACL2` | `Asia Shield` | `ASH` | `AFC` | `AFC:ACL2`, `acl_two` |
   | `AFCP` | `Asia Plate` | `APL` | `AFC` | `AFC:AFCP`, `afc_challenge_league` |
   | `CAF_CL` | `Africa Cup` | `AFR` | `CAF` | `CAF:CL`, `CAF:champions_league`, `champions_league` при `confederation == "CAF"` |
   | `CAF_CC` | `Africa Shield` | `AFRS` | `CAF` | `CAF:CC`, `CAF:confederation_cup`, `confederation_cup` |
   | `OFC_CL` | `Oceania Cup` | `OCN` | `OFC` | `OFC:CL`, `OFC:champions_league`, `champions_league` при `confederation == "OFC"` |

   - `TournamentNames.canonical_id(comp_id: String, confederation: String = "") -> String`:
     1. Разрешает коллизию `"champions_league"` / `"confederation_cup"` по параметру `confederation` (`CAF` + `champions_league` → `CAF_CL`, `CAF` + `confederation_cup` → `CAF_CC`, `OFC` + `champions_league` → `OFC_CL`).
     2. Нормализует все алиасы из таблицы выше (включая префиксы `CONMEBOL:*`, `AFC:*`, `CONCACAF:*`, `UEFA:*`, `CAF:*`, `OFC:*`, а также `UCL`/`UEL`/`UECL` и полные слаги `confederations.json`) к каноническому ID.
     3. Для лиг (`ES1`, `GB1`, `NAT`) и домашних кубков (`FAC`, `CDR`, …) возвращает `comp_id` без изменений.
   - `TournamentNames.label(comp_id, fallback, confederation)` и `TournamentNames.short_label(comp_id, fallback, confederation)` приводят `comp_id` через `canonical_id(comp_id, confederation)`, ищут базовое название в таблице выше → `CareerCompetitions.records()` (`competitions.json`) → `TeamCatalog.shared().league_by_id()`, а поверх применяют активные переопределения из `PatchRegistry.tournament_overrides()` (ключи в `tournaments.json` при загрузке также нормализуются через `canonical_id()`, чтобы алиасы в патчах работали предсказуемо).
   - `TournamentNames.confederation_label(code: String) -> String` переводит технические коды конфедераций в чистые географические подписи для UI (регистронезависимо): `"UEFA"` → `"EUROPE"`, `"CONMEBOL"` → `"SOUTH AMERICA"`, `"CONCACAF"` → `"NORTH AMERICA"`, `"AFC"` → `"ASIA"`, `"CAF"` → `"AFRICA"`, `"OFC"` → `"OCEANIA"` (неизвестная непустая строка, например название страны, возвращается без изменений). Поверх применяется опциональный блок `"confederations"` из `tournaments.json` активных патчей (`PatchRegistry.confederation_overrides()`), чтобы косметический патч мог при желании вернуть `"UEFA"` / `"CONMEBOL"` и т.д.
   - `CareerCompetitions.build_season()` продолжает записывать `"id"` и резервный `"label"` в `career.data["competitions"]` (для сохранения формата сейва), но **все** потребители в UI и моделях карьеры (`career_confederation.gd`, `career_intro.gd`, `career_hub.gd`, `career_tournament_model.gd`, `career_tournament_intro.gd`, `career_competitions.gd`, `career_board.gd`, `career_calendar_sim.gd`, `career_calendar_view.gd`, `career_factory.gd`, `career_finances.gd`, `career_fixtures_view.gd`, `career_player_stats_view.gd`, `career_team_stats_view.gd`) читают отображаемые имена турниров и конфедераций **только** через `TournamentNames.label(...)` / `TournamentNames.short_label(...)` / `TournamentNames.confederation_label(...)`:
     - В `scripts/ui/career_tournament_model.gd` хардкодный словарь `ZONE_LABELS` (строки 12–19) и хардкодные ветки `"CAF CL"` / `"CAF CONF"` / `"OFC CL"` / `"CONCACAF CL"` в `_zone_label(slot)` (строки 922–937) заменяются вызовом `TournamentNames.short_label(competition, competition.to_upper(), confederation)` (с прежними суффиксами `" PO"` / `" Q"` по `entry`), а в `_continental_competitions()` (строки 322 и 336) `"country": "UEFA"` и `"country": str(confederation).to_upper()` заменяются на `TournamentNames.confederation_label("UEFA")` и `TournamentNames.confederation_label(str(confederation))`, чтобы `section["eyebrow"]` в `career_tournament_view.gd:352` выводил `"EUROPE · CONTINENTAL"` / `"SOUTH AMERICA · CONTINENTAL"` и т.д., а не сырые коды конфедераций (аналогично в `scripts/ui/career_tournament_intro.gd:79–83` значение `facts.get("country", "")` пропускается через `TournamentNames.confederation_label(...)`).
     - В `scripts/ui/career_hub.gd:_competition_name(comp_id)` (строки 2723–2742) хардкодный `match comp_id` (`"UCL"` / `"UEL"` / `"UECL"`) и прямое чтение `entry["label"]` заменяются на `TournamentNames.label(comp_id, fallback)`.
     - В `scripts/ui/career_team_stats_view.gd:_build_competitions()` (строка 383) чтение `entry.get("label", cid)` заменяется на `TournamentNames.label(cid, str(entry.get("label", cid)))`, а в `scripts/ui/career_calendar_view.gd:_competition_label()` (строка 1101) вместо возврата сырого `comp_id` для кубков и континентальных турниров используется `TournamentNames.label(comp_id, comp_id)`.
     - В `scripts/career/career_confederation.gd` строки `"label"` в `FORMATS` очищаются от реальных брендов и при выводе пропускаются через `TournamentNames.label(format_key)`.
   - При включении/выключении косметического патча на уже существующем сейве названия всех лиг, кубков, зон квалификации и континентальных турниров обновляются живьём без изменения файла сейва (внутренние ключи `CL`, `EL`, `UCOL`, `CLI`, `CS`, `FAC`, `CDR` в логике и сейвах не меняются).

---

## 4. Архитектура патч-системы

### 4.1. Двухуровневая модель слоёв

```
┌──────────────────────────────────────────────────────────┐
│ [Этап 2, только в матче/хабе] NetworkMatchAssets (RAM)   │ ← временный слой хоста на 1 матч
├──────────────────────────────────────────────────────────┤
│ Уровень 2: Косметические оверлеи (0..N активных)         │ ← TOP→BOTTOM порядок + карта конфликтов
│   - названия турниров/клубов/стадионов/игроков           │
│   - гербы, лого турниров, лица, kits.json + PNG-формы    │
│   - музыка оболочки (append / replace)                   │
├──────────────────────────────────────────────────────────┤
│ Уровень 1: Активный DB-датапак (0 или 1 активный)        │ ← заменяет open_football.sqlite
│   (если не выбран — встроенная чистая база)              │    (+ опционально 9 файлов assets/data/*.json)
└──────────────────────────────────────────────────────────┘
```

- **Уровень 1 (`type = "database"`):** одновременно активен ровно один источник базы — либо встроенный `builtin:clean`, либо один выбранный пользовательский DB-датапак. При активации DB-датапака игра читает `open_football.sqlite` (и опциональные `open_football_eligibility.json`, `open_football_manifest.json`, а также любой из 9 рантайм-файлов в `database/data/`: `competitions.json`, `confederations.json`, `league_regulations.json`, `league_pyramids.json`, `continental_2026.json`, `europe_2026_27.json`, `club_coefficients.json`, `country_coefficients.json`, `intl_calendar.json`) из папки этого датапака; отсутствующие файлы наследуются от встроенных `res://assets/data/`.
- **Уровень 2 (`type = "overlay"`):** одновременно может быть активно любое число косметических патчей. Они **не** заменяют SQLite-базу, а накладываются поверх неё (как встроенной, так и выбранного DB-датапака).
- **Единый тип на архив:** один архив/папка имеет только один `type` (`"database"` или `"overlay"`), но DB-датапак может **дополнительно** содержать косметические файлы (гербы/формы/лица/музыку), которые автоматически образуют базовый косметический слой этого датапака под всеми отдельными `overlay`-патчами. Так моддеру ретро-сезона 2005/06 не нужно распространять два отдельных архива, а порядок слоёв остаётся однозначным.

### 4.2. Каталоги и источники патчей (задел под Steam Workshop)
- Пользовательская директория: `user://patches/` (глобализируется через `ProjectSettings.globalize_path("user://patches")`).
- Конфигурация активного набора и решений конфликтов: `user://patches/load_order.json`.
- Кэш SHA-256 хэшей БД (по `path + size + mtime`): `user://patches/hash_cache.json`.
- `PatchRegistry` поддерживает список корней сканирования (`source_roots: Array[Dictionary]`, каждый `{id, path, read_only}`):
  - по умолчанию зарегистрирован `{"id": "local", "path": "user://patches", "read_only": false}`;
  - опциональный dev-корень через переменную окружения `OF_EXTRA_PATCH_DIRS` (разделитель `;` на Windows, `:` на Linux/macOS) — удобно для локального патча разработчика и автотестов;
  - в будущем Steam Workshop просто регистрирует свои каталоги с `read_only = true` через `PatchRegistry.add_source_root(id, path, true)` — менеджер, резолвер и конфликты работают с ними идентично.
- В headless-тестах `PatchRegistry.set_root_override(dir)` изолирует состояние от реальной `user://patches/` (по аналогии с `CareerSaveStore.root_override`).

### 4.3. Схема файлов патча (формат для моддеров)

Каждый патч — папка `<root>/<folder_name>/` с обязательным `patch.json` в корне:

```
my_real_pack/
├── patch.json               # обязательный манифест
├── database/                # только для type == "database"
│   ├── open_football.sqlite
│   ├── open_football_eligibility.json   # опционально (без него fallback по индексам)
│   ├── open_football_manifest.json      # опционально (base_hash: 16 hex, sqlite_size)
│   └── data/                            # опциональные переопределения (любой из 9 файлов)
│       ├── competitions.json
│       ├── confederations.json
│       ├── league_regulations.json
│       ├── league_pyramids.json
│       ├── continental_2026.json
│       ├── europe_2026_27.json
│       ├── club_coefficients.json
│       ├── country_coefficients.json
│       └── intl_calendar.json
├── tournaments.json         # опционально: переопределение названий турниров (лиги/кубки/континент.)
├── teams.json               # опционально: переопределение названий/стадионов/цветов клубов
├── players.tsv              # опционально: массовое переопределение игроков (UTF-8, таб)
├── players.json             # опционально: точечное переопределение игроков для малых патчей
├── kits.json                # опционально: переопределение цветовых/паттерновых спек форм
├── emblems/                 # опционально: <team_id>.png (строго .png)
├── tournaments/             # опционально: <competition_id>.png и опц. <competition_id>_outline.png (строго .png)
├── faces/                   # опционально: <player_id>.png (строго .png)
├── kits/                    # опционально: <team_id>/<kit_id>.png (kit_id: main|white|black|reserve, строго .png)
└── music/                   # опционально: *.mp3
```
*(Резолвер медиа в `emblems/`, `tournaments/`, `faces/` и `kits/` ищет **строго `.png`** для предсказуемости и единого пайплайна; файлы `.jpg`, `.jpeg`, `.webp` допускаются в белом списке `PatchImporter` исключительно как вспомогательные файлы превью/документации рядом с `README.md` и игровым резолвером не загружаются.)*

#### `patch.json` (обязательный, UTF-8 JSON)
```json
{
  "format_version": 1,
  "id": "community.real_names_2026",
  "name": "Real Names & Logos 2026/27",
  "version": "1.2.0",
  "author": "Community",
  "description": "Real club/league names, emblems and player names.",
  "type": "overlay",
  "music_mode": "append",
  "compatible_datapacks": ["*"]
}
```
- `format_version`: целое `1` (неизвестная будущая версия → патч помечается `status = "error"`, не загружается).
- `id`: строка `^[a-z0-9][a-z0-9._-]{1,63}$`, уникальная среди активных патчей:
  - при дубле `id` в **разных** источниках побеждает локальный `user://patches/` (второй помечается `duplicate_warning`);
  - при дубле `id` в **одном** источнике побеждает папка с большей `version` (semver/natural compare; при равенстве — лексикографически последняя папка), проигравший экземпляр помечается `duplicate_warning` и не активируется.
- `type`: `"overlay"` | `"database"`.
- `music_mode`: `"append"` (по умолчанию) | `"replace"` (учитывается только если в патче есть хотя бы один валидный `.mp3` в `music/`).
- `compatible_datapacks`: опциональный список `datapack_id` или `["*"]` (дефолт `["*"]`). Несовпадение с текущим DB-датапаком **не** блокирует включение патча: в `PatchManagerView` на строке патча рисуется жёлтый бейдж `COMPAT`, а в правой карточке выводится пояснение (*«Designed for datapack: `<ids>`. Current: `<active_id>`.»*).

#### `tournaments.json` (опционально)
```json
{
  "version": 1,
  "tournaments": {
    "ES1":    { "name": "LaLiga", "short_name": "LL" },
    "FAC":    { "name": "FA Cup", "short_name": "FAC" },
    "CL":     { "name": "UEFA Champions League", "short_name": "UCL" },
    "CLI":    { "name": "Copa Libertadores", "short_name": "LIB" },
    "CAF_CL": { "name": "CAF Champions League", "short_name": "CAF CL" },
    "OFC_CL": { "name": "OFC Champions League", "short_name": "OFC CL" }
  },
  "confederations": {
    "UEFA": "UEFA",
    "CONMEBOL": "CONMEBOL"
  }
}
```
- Ключ в `"tournaments"` — `league_id` (например `ES1`, `GB1`, `NAT`), ID домашнего кубка (`FAC`, `CDR`, …) или **канонический континентальный ID** из таблицы §3.4 (`CL`, `EL`, `UCOL`, `ESC`, `CLI`, `CS`, `RECO`, `CCL`, `ACLE`, `ACL2`, `AFCP`, `CAF_CL`, `CAF_CC`, `OFC_CL`; при загрузке `PatchRegistry` также нормализует однозначные алиасы вроде `UCL` / `CONMEBOL:CLI` через `TournamentNames.canonical_id()`). Опциональный блок `"confederations"` переопределяет отображаемые подписи конфедераций для `TournamentNames.confederation_label()` (по умолчанию используются чистые регионы `EUROPE`, `SOUTH AMERICA`, `NORTH AMERICA`, `ASIA`, `AFRICA`, `OCEANIA`). Любое поле опционально: переопределяются только указанные непустые поля.

#### `teams.json` (опционально)
```json
{
  "version": 1,
  "teams": {
    "131": {
      "name": "FC Barcelona",
      "shortname": "FCB",
      "stadium_name": "Camp Nou",
      "color1": "#A50044",
      "color2": "#004D98"
    }
  }
}
```
- Ключ — строковый `team_id`. Переопределяются только заданные поля (остальные наследуются из нижнего слоя/БД).
- **Формат и нормализация цветов (`color1`, `color2`, `colors`):**
  - В `teams.json` принимаются 6-значные hex-строки как с `#`, так и без (`"#A50044"` или `"A50044"`, регистронезависимо). Парсер нормализует их в канонический формат БД **`"#RRGGBB"`** (верхний регистр); невалидное значение игнорируется с `push_warning`.
  - При переопределении `color1` и/или `color2` функция `_apply_team_overlay()` синхронно обновляет `row["colors"]` (`colors[0] = color1`, `colors[1] = color2`, сохраняя дополнительные элементы `colors[2..]` если они были).
  - В `MatchPackage._color(value)` (`scripts/data/match_package.gd`) добавляется поддержка hex-строк (`"#RRGGBB"` / `"RRGGBB"` → `Vector3(c.r, c.g, c.b)` в диапазоне `0.0..1.0`, сохраняя прежний парсинг comma-separated floats для обратной совместимости), чтобы цвета из БД и `teams.json` корректно доезжали до табло матча и C++ `MatchData`.

#### `players.tsv` и `players.json` (опционально)
- `players.tsv` — UTF-8 (BOM `\uFEFF` при чтении допускается и срезается; переводы строк `\r\n` и `\r` нормализуются в `\n`). Пустые строки и строки, начинающиеся с `#`, пропускаются. Первая непустая строка — заголовок с обязательной колонкой `id` и любым подмножеством из: `name`, `firstname`, `lastname`, `birth_date` (неизвестные колонки игнорируются). Пустая ячейка = «не переопределять это поле».
- Пример:
  ```tsv
  id	name	firstname	lastname	birth_date
  342229	Kylian Mbappé	Kylian	Mbappé	1998-12-20
  418560	Erling Haaland	Erling	Haaland	2000-07-21
  ```
- **Валидация строк TSV:** строка с невалидным `id` (не целое `> 0`) пропускается с `push_warning`; `birth_date` валидируется по маске `^\d{4}-\d{2}-\d{2}$` (месяц `01..12`, день `01..31`), при ошибке поле игнорируется с `push_warning` (остаётся дата из БД).
- **Синхронизация `name` ↔ `firstname` / `lastname`** (единая для `players.tsv` и `players.json`, чтобы Quick Match `_player_from_row` и Карьера `_career_player_from_row` никогда не расходились):
  - Если задано `name`, а `firstname` и `lastname` пусты → автовывод: последнее слово после последнего пробела записывается в `lastname`, всё до него — в `firstname` (для однословного мононима вроде `"Pedri"`: `firstname = ""`, `lastname = "Pedri"`).
  - Если заданы `firstname` и/или `lastname`, а `name` пусто → `name` при наложении пересобирается как `("%s %s" % [effective_firstname, effective_lastname]).strip_edges()`, где незаданная часть берётся из базовой строки БД.
  - Если заданы все три поля — используются как указано.
- `players.json` — для маленьких патчей (например, на 1 клуб или 1 лигу):
  ```json
  {
    "version": 1,
    "players": {
      "342229": { "name": "Kylian Mbappé", "firstname": "Kylian", "lastname": "Mbappé", "birth_date": "1998-12-20" }
    }
  }
  ```
- Если в одном патче лежат оба файла, `players.json` применяется поверх `players.tsv`.
- **Двухфазный жизненный цикл загрузки `PatchRegistry` и числовой бюджет `players.tsv`:**
  - Инициализация `PatchRegistry` строго разделена на две фазы, чтобы исключить блокировку до `BootScreen` (в autoload `UiMusic._ready()`), гонку потоков с `TeamCatalog.warm_clubs()` и опору на несуществующие методы `CareerJob`:
    1. **Фаза 1 — быстрая синхронная (`ensure_manifest_ready()`, `< 10 мс`, главный поток):** очистка `.tmp_*`, скан корней, чтение `load_order.json`, расчёт путей активной БД (`active_database_paths`, `active_database_id`, `active_database_hash`, `resolve_data_json`), медиа (`resolve_media`, `resolve_kit_texture`), музыки (`active_music_sources`) и парсинг лёгких иммутабельных оверлеев `tournaments.json`, `teams.json` и `kits.json`. Безопасна до `BootScreen` (вызывается из `UiMusic._ready()` при скане треков) и гарантированно завершается на Шаге 1 `BootScreen._run_warmup()` **до** `cat.load_data_root()` и `cat.warm_clubs()` — поэтому рабочие потоки `warm_clubs()` и `_rating_worker()` читают уже готовые иммутабельные оверлеи команд/лиг без блокировок и без гонок. Фаза 1 **никогда** не читает `players.tsv`/`players.json`.
    2. **Фаза 2 — асинхронный парсинг `players.tsv`/`players.json` (`start_background_players_load()` → `CareerJob`):** запускается на Шаге 1 `BootScreen._run_warmup()` после `ensure_manifest_ready()` (рабочий поток парсит индекс `{int(id): PackedStringArray([name, firstname, lastname, birth_date])}` в чистые локальные данные без мутации `PatchRegistry`). Перед переходом в `MainMenu` `BootScreen._run_warmup()` покадрово опрашивает `while not PatchRegistry.is_players_load_done(): await tree.process_frame` (по образцу `_runtime_job` в `boot_screen.gd:155–158`, сохраняя `< 4 мс/кадр` и 60+ FPS анимации `UiBusy`), затем на главном потоке вызывает `PatchRegistry.finish_background_players_load()`, который однократно забирает результат через `CareerJob.take()` (`scripts/career/career_job.gd:36`, с немедленным обнулением ссылки `_players_job = null`). В `BootScreen._exit_tree()` также страхуется вызов `finish_background_players_load()`.
  - Методы чтения оверлеев игроков (`player_overlay`, `has_player_name_overrides`, `has_player_birth_date_overrides`, `iter_player_name_overrides`, `iter_player_birth_date_overrides`) вызывают `ensure_players_ready()` строго на главном потоке (если джоб ещё идёт — однократно финализируют его через `finish_background_players_load()` / `CareerJob.take()`; если `BootScreen` был пропущен, как в headless-тестах — парсят синхронно). Из фонового потока `TeamCatalog.warm_clubs()` оверлеи игроков и `ensure_players_ready()` никогда не вызываются.
  - При `APPLY CHANGES` / `SWITCH & LOAD` в UI парсинг `players.tsv` выполняется под `UiBusy`.
  - **Целевой бюджет:** парсинг 124 417 строк `players.tsv` — **`< 300 мс`** и **`< 45 МБ` RAM**.

#### `kits.json` и PNG-текстуры `kits/<team_id>/<kit_id>.png` (опционально)
- `kits.json` использует **ту же схему**, что и существующий `KitCatalog` (`{"version": 1, "teams": {"131": {"kits": [{"id": "main", "shirt": "A50044", "shorts": "004D98", "socks": "004D98", "pattern": "stripes", "pattern_color": "004D98"}, ...]}}}`), при этом патч может указать только подмножество клубов и даже только 1–2 комплекта (например, только `"main"` и `"white"` — остальные комплекты наследуются из нижнего слоя).
- PNG-текстура формы `kits/<team_id>/<kit_id>.png` (`kit_id` ∈ `main`, `white`, `black`, `reserve`):
  - RGBA/RGB PNG под открытый шаблон UV-атласа `res://assets/models/gpf_fullbody_gpf_kit.png` (рекомендуемый размер `1024×1024`, рабочий диапазон `256×256 .. 2048×2048`).
  - Вместе с PNG желательно (но не обязательно) указывать `shirt`/`shorts` цвета в `kits.json`, чтобы автовыбор контрастной гостевой формы (`KitCatalog.default_away_index`) точно оценивал контраст. Если цвет в `kits.json` не переопределён, он наследуется из нижнего слоя `kits.json` / `KitCatalog.default_kits()` (которые определены для каждого клуба).
  - В словаре комплекта `kit` появляются опциональные поля `"texture_path": "<abs_path>"` и `"texture_mtime": <int>` (а для сетевых RAM-ассетов Этапа 2 — ключ `team_id` + `kit_id` в `NetworkMatchAssets`).

#### `user://patches/load_order.json` и строго транзитивная модель конфликтов
```json
{
  "version": 1,
  "active_database": "builtin:clean",
  "enabled_overlays": [
    "community.epl_kits_2026",
    "community.real_names_2026"
  ],
  "conflict_resolutions": {
    "category_order": {
      "emblems": ["community.real_names_2026", "community.epl_kits_2026"],
      "kits_texture": ["community.epl_kits_2026", "community.real_names_2026"]
    },
    "items": {
      "emblems:11": "community.epl_kits_2026",
      "kits_texture:131:main": "community.epl_kits_2026"
    }
  }
}
```
- **Единое направление приоритета везде (UI и `load_order.json`):** `enabled_overlays` упорядочен **сверху вниз (`TOP → BOTTOM`: индекс `0` = самый высокий приоритет / победитель по умолчанию)** — 100% совпадает со списком в `PatchManagerView`.
- **Математическая чистота и транзитивность для любого числа `K >= 2` оверлеев:**
  - Вместо попарных правил `pair:A|B` (которые допускали бы циклы `A > B > C > A`) используется **глобальный полный порядок** (`category_order[category]`, fallback → `enabled_overlays`) плюс точечный пин победителя `items["<category>:<item_key>"] = "<patch_id>"`.
  - Для любого непустого множества активных патчей-кандидатов `C`, затрагивающих один `(category, item_key)`:
    1. Если в `items["<category>:<item_key>"]` указан `patch_id ∈ C` — он побеждает (и ставится на вершину приоритета для этого элемента).
    2. Иначе среди `C` побеждает патч с наименьшим индексом в `category_order[category]` (если категория задана и содержит кого-то из `C`).
    3. Иначе среди `C` побеждает патч с наименьшим индексом в `enabled_overlays`.
  - Так как полный порядок на конечном множестве строго транзитивен, циклы невозможны при любом числе активных патчей `K`.
- **Точная гранулярность 9 категорий конфликтов и правила слияния:**
  1. `tournaments` — `item_key = "<comp_id>"` (слияние по полям `name`, `short_name`) или `"conf:<CODE>"` (опциональные переопределения подписей конфедераций из `tournaments.json:confederations`).
  2. `tournament_logos` — `item_key = "<comp_id>"` (`tournaments/<comp_id>.png` / `_outline.png`).
  3. `teams` — `item_key = "<team_id>"` (слияние по полям `name`, `shortname`, `stadium_name`, `color1`, `color2`).
  4. `emblems` — `item_key = "<team_id>"` (`emblems/<team_id>.png`).
  5. `kits_spec` — `item_key = "<team_id>:<kit_id>"` (цветовая/паттерновая спека комплекта `main|white|black|reserve` в `kits.json`). Если `PatchA` задал `131:main` и `131:white`, а `PatchB` — только `131:main`, конфликт регистрируется **только** на `kits_spec:131:main`, а `131:white` берётся из `PatchA` без конфликта.
  6. `kits_texture` — `item_key = "<team_id>:<kit_id>"` (PNG-файл `kits/<team_id>/<kit_id>.png`). Независима от `kits_spec`: если `PatchA` дал `kits/131/main.png`, а `PatchB` дал только `kits.json` для `131/main` без PNG — конфликта **нет**, оба слоя объединяются (цвета из `PatchB` + PNG-текстура из `PatchA`).
  7. `players` — `item_key = "<player_id>"` (слияние по полям `name`, `firstname`, `lastname`, `birth_date`).
  8. `faces` — `item_key = "<player_id>"` (`faces/<player_id>.png`).
  9. `music` — `item_key = "replace"` (регистрируется только при 2+ активных патчах с `music_mode = "replace"` и непустой папкой `music/`).
- **Правило слияния текстовых сущностей (`tournaments`, `teams`, `players`):**
  - Конфликт для `(category, item_key)` регистрируется, только когда 2+ активных патча задают **одно и то же непустое поле** этого `item_key`. Непересекающиеся поля объединяются всегда без конфликта (например, `PatchA` задал `teams["131"].name`, а `PatchB` — только `teams["131"].stadium_name` → в итоге применяются оба поля).
  - При вычислении итоговой сущности патчи применяются от низшего приоритета к высшему (`PatchConflicts.merge_priority(...)`, где `resolve_winner(...)` стоит последним): точечное правило `items["teams:131"] = PatchA` поднимает `PatchA` на самый верх приоритета для `131` (побеждая на всех пересекающихся полях), при этом непересекающиеся поля от остальных патчей сохраняются.

### 4.4. Импорт архивов (`.zip` / `.ofpatch`) и изоляция ошибок
`PatchImporter` (`scripts/data/patch_importer.gd`) использует встроенный в Godot `ZIPReader` и предоставляет двухшаговый API (`inspect_archive` → подтверждение UI при замене → `import_archive`):
1. **Шаг 1 (`inspect_archive(zip_path)`):**
   - Открывает архив, находит `patch.json` (в корне архива либо внутри единственной корневой папки — частый случай на Windows).
   - Валидирует `patch.json` (`format_version == 1`, валидный `id`, `type`, обязательные поля) **до** распаковки.
   - Проверяет все пути файлов внутри архива: запрещены `..`, абсолютные пути, `:` (буквы диска Windows), управляющие символы (защита от zip-slip), и любые расширения вне белого списка: `.json`, `.tsv`, `.sqlite`, `.png`, `.jpg`, `.jpeg`, `.webp`, `.mp3`, `.txt`, `.md` (исполняемые/скриптовые `.exe`, `.dll`, `.so`, `.dylib`, `.bat`, `.ps1`, `.sh`, `.gd`, `.pck`, `.tscn`, `.tres` строго отклоняются).
   - Ищет уже установленный локальный патч с таким же `patch_id` по всем отсканированным папкам `user://patches/` (по `patch_id`, а **не** только по имени папки `user://patches/<id>/`, чтобы не возникало дублей при ранее ручной установке в папку с другим именем). Если найден — возвращает `needs_confirm = true` и `existing_path`.
2. **Шаг 2 (`import_archive(zip_path, overwrite := false)`):**
   - Если `existing_path` найден и `overwrite == false` — возвращает `{ok: false, error: "already_exists", ...}`.
   - **Освобождение файловых дескрипторов на Windows при замене активного патча:** если `existing_path` принадлежит текущему активному DB-датапаку или активному оверлею с музыкой, перед файловыми операциями вызываются `TeamCatalog.shared().close()` (предварительно дождавшись всех фоновых воркеров) и `UiMusic.stop_for_reload()` (если autoload активен) — это гарантирует отсутствие ошибки `DirAccess.rename_absolute` из-за заблокированных `open_football.sqlite` или `.mp3` на Windows.
   - Атомарная распаковка в `user://patches/.tmp_<id>_<ticks>/` → старая папка переносится в `user://patches/.bak_<id>_<ticks>/` → `.tmp_*` переносится в целевую папку (`existing_path` либо `user://patches/<id>/`) → `.bak_*` удаляется (при ошибке rename — откат `.bak_*` обратно).
   - Если был заменён активный патч, возвращается `replaced_active = true`, после чего `PatchManagerView` сразу вызывает `PatchRegistry.apply_and_reload()`.
3. **Очистка осиротевших временных папок:** при старте `PatchStore.cleanup_temp_dirs()` удаляет брошенные `.tmp_*` каталоги (а при наличии `.bak_*` без целевой папки — восстанавливает её или логирует предупреждение).
4. **Изоляция битых патчей:**
   - Битый `patch.json`, повреждённая `open_football.sqlite` (не проходит проверку таблиц `countries`/`leagues`/`teams`/`players`), битый UTF-8 или отсутствующий обязательный файл **не** роняют запуск игры.
   - Патч помечается `status = "error"` с читаемым `error_message` и автоматически исключается из активных слоёв; при битом активном DB-датапаке игра откатывается на `builtin:clean` и показывает ненавязчивое уведомление в главном меню / менеджере патчей.

### 4.5. Интерфейсы и контракты модулей ядра
Все модули ядра — `RefCounted` (не требуют autoload, полностью работают в `godot --headless -s`):

1. **`PatchStore`** (`scripts/data/patch_store.gd`, `class_name PatchStore extends RefCounted`) — файловый слой:
   - `static func cleanup_temp_dirs(local_root: String) -> void`
   - `static func validate_patch_dir(dir: String, source_id: String, read_only: bool) -> Dictionary` → `{id, name, version, author, description, type, music_mode, compatible_datapacks, path, source_id, read_only, status, error_message, duplicate_warning, counts}`
   - `static func scan_roots(roots: Array[Dictionary]) -> Array[Dictionary]` (разрешает дубли `id` между корнями и внутри одного корня)
   - `static func load_order(path: String) -> Dictionary`
   - `static func save_order(path: String, data: Dictionary) -> bool` (атомарно `.tmp` → `.bak` → rename)
   - `static func compute_file_hash16(path: String, cache_path: String) -> String` (16 нижнерегистровых hex-символов SHA-256 с кэшем по `path + size + mtime`)

2. **`PatchConflicts`** (`scripts/data/patch_conflicts.gd`, `class_name PatchConflicts extends RefCounted`) — расчёт и разрешение конфликтов:
   - `static func compute(patches_by_id: Dictionary, enabled_overlays: Array[String], resolutions: Dictionary) -> Dictionary` → `{total: int, by_patch: Dictionary, categories: Dictionary}`
   - `static func resolve_winner(category: String, item_key: String, candidates: Array[String], enabled_overlays: Array[String], resolutions: Dictionary) -> String`
   - `static func merge_priority(category: String, item_key: String, candidates: Array[String], enabled_overlays: Array[String], resolutions: Dictionary) -> Array[String]` (возвращает кандидатов от низшего к высшему приоритету; победитель стоит последним)

3. **`PatchImporter`** (`scripts/data/patch_importer.gd`, `class_name PatchImporter extends RefCounted`) — импорт архивов:
   - `static func inspect_archive(zip_path: String) -> Dictionary` → `{ok: bool, error: String, patch_id: String, name: String, version: String, type: String, existing_path: String, needs_confirm: bool, file_count: int, total_bytes: int}`
   - `static func import_archive(zip_path: String, overwrite: bool = false) -> Dictionary` → `{ok: bool, error: String, patch_id: String, installed_path: String, replaced_active: bool}`

4. **`PatchRegistry`** (`scripts/data/patch_registry.gd`, `class_name PatchRegistry extends RefCounted`) — синглтон-координатор (аналог `TeamCatalog.shared()`):
   - Экземплярный сигнал (валидный в GDScript 4): `signal patches_reloaded(revision: int)` — подписка через `PatchRegistry.shared().patches_reloaded.connect(...)`.
   - Доступ и конфигурация:
     - `static func shared() -> PatchRegistry`
     - `static func add_source_root(id: String, path: String, read_only: bool = true) -> void`
     - `static func set_root_override(dir: String) -> void` (изоляция для тестов)
     - `static func ensure_manifest_ready() -> void` (Фаза 1: быстрый синхронный скан корней, `load_order.json`, путей БД/медиа/музыки и лёгких `tournaments.json`/`teams.json`/`kits.json`; вызывается автоматически из методов БД, медиа, музыки, турниров, клубов и форм; не парсит `players.tsv`)
     - `static func start_background_players_load() -> void` (Фаза 2: запускает `CareerJob` только для `players.tsv`/`players.json` в `BootScreen._run_warmup()` после `ensure_manifest_ready()`)
     - `static func is_players_load_done() -> bool` (опрос `CareerJob.done()` покадрово в `BootScreen._run_warmup()`)
     - `static func finish_background_players_load() -> void` (строго на главном потоке: однократный `CareerJob.take()` с обнулением `_players_job = null` и публикацией индекса игроков)
     - `static func ensure_players_ready() -> void` (вызывается на главном потоке из методов оверлеев игроков: если джоб активен — вызывает `finish_background_players_load()`, иначе при необходимости парсит `players.tsv`/`players.json` синхронно, например в headless-тестах)
     - `static func ensure_ready() -> void` (удобный фасад на главном потоке: `ensure_manifest_ready()` + `ensure_players_ready()`)
     - `static func revision() -> int` (монотонный счётчик перезагрузок для ключей кэшей)
   - Активный DB-датапак и файлы данных:
     - `static func active_database_id() -> String` (`"builtin:clean"` или `patch_id`)
     - `static func active_database_hash() -> String` (единый формат: 16 нижнерегистровых hex-символов)
     - `static func active_database_paths(base_root: String) -> Dictionary` → `{sqlite: String, eligibility: String, manifest: String}` *(базовый `kits.json` всегда берётся из `<base_root>/databases/default/kits.json`, а опциональный `<db_pack>/kits.json` из корня DB-датапака подключается как базовый косметический слой внутри `kit_spec_overrides()` — единообразно с `tournaments.json`, `teams.json` и `emblems/` по §4.1)*
     - `static func has_database(datapack_id: String) -> bool`
     - `static func resolve_data_json(filename: String) -> String` (сначала `<active_db>/database/data/<filename>`, иначе `"res://assets/data/" + filename`)
   - Оверлеи и медиа:
     - `static func tournament_overrides() -> Dictionary` (`comp_id → {name, short_name}`)
     - `static func confederation_overrides() -> Dictionary` (`CODE → display_label`)
     - `static func team_overlay(team_id: int) -> Dictionary`
     - `static func player_overlay(player_id: int) -> PackedStringArray` (пустой, если не переопределён; иначе `[name, firstname, lastname, birth_date]`)
     - `static func has_player_name_overrides() -> bool` / `static func has_player_birth_date_overrides() -> bool`
     - `static func iter_player_name_overrides() -> Dictionary` / `static func iter_player_birth_date_overrides() -> Dictionary` (для заполнения `TEMP TABLE` в `SqliteQuery`)
     - `static func kit_spec_overrides() -> Dictionary` (`team_id → {kit_id → spec_dict}`; включает `<db_pack>/kits.json` как нижний косметический слой активного DB-датапака под всеми активными `overlay`-патчами)
     - `static func resolve_media(category: String, id: String, prefer_outline: bool = false) -> String`:
       - Категории: `"emblems"`, `"tournament_logos"`, `"faces"`.
       - Для `"tournament_logos"` с `prefer_outline == true` применяется **послойный приоритет**: внутри одного слоя (сначала победивший оверлей, затем косметика активного DB-датапака) проверяется сначала `tournaments/<id>_outline.png`, затем `tournaments/<id>.png`; переход к нижнему слою выполняется **только** если в текущем слое нет ни одного из двух файлов (поэтому оверлей с `ES1.png` без `_outline` не перекрывается старым базовым `ES1_outline.png`).
     - `static func resolve_kit_texture(team_id: int, kit_id: String) -> Dictionary` → `{path: String, mtime: int}` (или `{}`)
     - `static func active_music_sources() -> Dictionary` → `{replace_base: bool, paths: Array[String]}`
   - Применение изменений:
     - `static func apply_and_reload(draft_order: Dictionary = {}, clear_shell_state: bool = true) -> bool`

5. **`TournamentNames`** (`scripts/data/tournament_names.gd`, `class_name TournamentNames extends RefCounted`):
   - `static func canonical_id(comp_id: String, confederation: String = "") -> String`
   - `static func label(comp_id: String, fallback: String = "", confederation: String = "") -> String`
   - `static func short_label(comp_id: String, fallback: String = "", confederation: String = "") -> String`
   - `static func confederation_label(code: String) -> String`
   - `static func reload() -> void`

6. **`NetworkMatchAssets`** (`scripts/net/network_match_assets.gd`, `class_name NetworkMatchAssets extends RefCounted`) — заглушка-слой в v1, полная реализация на Этапе 6:
   - `static func is_active() -> bool`
   - `static func install(bundle: Dictionary) -> bool`
   - `static func clear() -> void`
   - `static func team_crest(team_id: int) -> Texture2D`
   - `static func tournament_logo(comp_id: String) -> Texture2D`
   - `static func player_face(player_id: int) -> Texture2D`
   - `static func kit_texture(team_id: int, kit_id: String) -> Texture2D`

---

## 5. Интеграция с подсистемами игры

### 5.1. `TeamCatalog` (`scripts/data/team_catalog.gd`) и `CareerSearch` (`scripts/career/career_search.gd`)
Сейчас `TeamCatalog` читает `open_football.sqlite` двумя путями: через GDScript `SqliteReader` (Quick Match / Shell) и через C++ `SqliteQuery` (`_sql`, для Карьеры).

- **Источник БД, маршрутизация путей и трекинг ревизии:**
  - `TeamCatalog.load_data_root(root)`, `database_path(root)` и `read_manifest_coverage(root)` получают пути активной БД (`sqlite`, `eligibility`, `manifest`) через `PatchRegistry.active_database_paths(resolve_data_root(root))` (Фаза 1 `ensure_manifest_ready()`).
  - `sql_query()` и `warm_clubs()` открывают сохранённый `_loaded_db_path` (а не захардкоженный `DATABASE_RELATIVE_PATH`), гарантируя, что `SqliteReader`, `SqliteQuery` и воркер `warm_clubs()` всегда работают с одним и тем же файлом БД. Воркеры `warm_clubs()` и `_rating_worker()` читают только уже готовые иммутабельные оверлеи Фазы 1 (`teams.json`/`tournaments.json`) и никогда не вызывают `ensure_players_ready()`.
  - Добавляются поля `_loaded_db_path: String` и `_loaded_patch_revision: int`.
  - Ранний возврат в `load_data_root()` проверяет **все три** условия: `if _loaded and data_root == _loaded_root and db_path == _loaded_db_path and rev == _loaded_patch_revision: return true`.
  - В `_publish_ratings()` проверяется совпадение `job._loaded_root == _loaded_root and job._loaded_db_path == _loaded_db_path and job._loaded_patch_revision == _loaded_patch_revision` — рейтинги от прошлого датапака/оверлея отбрасываются.
- **Перевод определения сборных с названия на стабильный ID (в `TeamCatalog` и всех 3 UI-файлах):**
  - В `team_catalog.gd` добавляется `const NATIONAL_LEAGUE_ID := "NAT"`, а все 6 проверок `NATIONAL_LEAGUE_NAME` (строки 246, 646, 830, 918, 978, 1078) переводятся на проверку по **`league_id == NATIONAL_LEAGUE_ID`** (в `national_league_id()` — поиск записи `id == NATIONAL_LEAGUE_ID` с fallback на `NATIONAL_LEAGUE_NAME` для нестандартных БД). Константа `NATIONAL_LEAGUE_NAME := "National Teams"` сохраняется только как запасная отображаемая подпись.
  - Переводятся все 3 UI-потребителя `TeamCatalog.NATIONAL_LEAGUE_NAME`:
    - `scripts/ui/team_select.gd`: `_restore_team()` (строка 525) переходит на `str(league.get("id", "")) == TeamCatalog.NATIONAL_LEAGUE_ID`; строки 156 и 176 берут отображаемое имя из `str(catalog.league_by_id(national_league_id).get("name", TeamCatalog.NATIONAL_LEAGUE_NAME))`.
    - `scripts/ui/network_lobby.gd`: строки 136 и 156 берут отображаемое имя из `catalog.league_by_id(national_league_id)` с fallback на `TeamCatalog.NATIONAL_LEAGUE_NAME`.
    - `scripts/ui/career_jobs_view.gd`: `_load_leagues()` (строка 413) переходит с `str(l.get("name", "")) != TeamCatalog.NATIONAL_LEAGUE_NAME` на `str(l.get("id", "")) != TeamCatalog.NATIONAL_LEAGUE_ID`.
  - Переименование `NAT` в `tournaments.json` больше не ломает `TeamCatalog`, восстановление выбранной сборной в Quick Match и фильтрацию сборных в вакансиях карьеры.
- **Наложение оверлеев (во ВСЕХ реальных точках возврата сущностей обоих путей):**
  - Единые обёртки `_apply_league_overlay(dict)`, `_apply_team_overlay(dict)` (включая синхронизацию `color1`/`color2` → `colors`), `_apply_player_overlay(dict)` вызываются в:
    - лиги: `_league_from_row()` (`leagues_for_country`, `league_by_id`, `career_leagues`, `_clubs_from_tables`);
    - клубы: `_team_from_row()` (`teams_for_league`, `all_teams_for_league`, `team_by_id`, `career_club`, `career_clubs` через `_clubs_from_tables`/`_club_from_tables`) **+ обязательное применение `_apply_team_overlay(team_row)` внутри `load_squad()`** (который читает строку `teams` отдельным запросом `select_indexed`, минуя `_team_from_row`, и отдаёт её в `MatchPackage`!);
    - игроки: `_player_from_row()` (`load_squad` → Quick Match / `MatchPackage`), `_career_player_from_row()` (`career_squad`, `career_squads_batch`, `career_player`, `career_players_by_ids`), **`career_player_briefs()`** (накладывает `name` из оверлея), **`career_player_facts()`** (вызывает `prepare_sql_names()` в начале метода и использует `LEFT JOIN temp.of_birth_dates bd` + `COALESCE(bd.birth_date, p.birth_date)` при наличии оверлеев дат рождения) и **`CareerSearch.search()`** (накладывает `_apply_player_overlay` на 40 отобранных строк страницы).
  - Сортировка `teams_for_league`, `all_teams_for_league` и `leagues_for_country` выполняется **после** применения оверлеев имён, чтобы алфавитный порядок в меню соответствовал видимым названиям.
- **Поиск, сортировка, пагинация и фильтр возраста в `CareerSearch` поверх оверлея (`SqliteQuery` `TEMP TABLE`):**
  - `SqliteQuery` (`gdextension/src/sqlite_query.h:33–34`) открывает файл с `SQLITE_OPEN_READONLY` и поддерживает `CREATE TEMP TABLE` в памяти/временной БД SQLite (уже используется в `prepare_sql_names()`). Так как `SqliteQuery.exec(sql)` не принимает `params`, а `SqliteQuery.select(sql, params)` выполняет `sqlite3_prepare_v2` + `bind_value` + `sqlite3_step` (без изменений в C++ `SqliteQuery`, сохраняя инвариант §9.1), все параметризованные батчи `INSERT OR REPLACE` выполняются через **`db.call("select", sql, params)`** с проверкой `str(db.call("last_error_message")).is_empty()`, размером батча **`<= 400` строк** (до 800 параметров, с запасом ниже лимита 999 `SQLITE_MAX_VARIABLE_NUMBER`).
  - В SQLite таблица `temp.of_names` автоматически **перекрывает** `main.of_names` в запросах `FROM players p JOIN of_names n ON n.id = p.id`. В `TeamCatalog.prepare_sql_names()`:
    - При `PatchRegistry.has_player_name_overrides()` ранний выход `if _has_permanent_of_names(db)` **обходится**: создаётся `TEMP TABLE of_names(id INTEGER PRIMARY KEY, low TEXT)`, копируются базовые строки из `main.of_names` (если она есть) или `SELECT id, of_lower(name) FROM players`, затем в одной транзакции (`BEGIN; ... COMMIT;`) батчами `<= 400` строк через `db.call("select", "INSERT OR REPLACE INTO temp.of_names(id, low) VALUES (?, of_lower(?)), ...", params)` обновляются переопределённые ID и строится `CREATE INDEX temp.of_names_low ON of_names(low, CAST(id AS TEXT))`.
    - При `PatchRegistry.has_player_birth_date_overrides()` (независимо от того, использовалась ли постоянная `main.of_names` или `temp.of_names`) создаётся и заполняется батчами `<= 400` строк через `db.call("select", ...)` таблица `TEMP TABLE of_birth_dates(id INTEGER PRIMARY KEY, birth_date TEXT)` только для переопределённых `player_id`.
  - `TeamCatalog.career_player_facts()` вызывает `prepare_sql_names()` до выполнения своего SQL-запроса, поэтому `temp.of_birth_dates` гарантированно существует даже до первого `CareerSearch.search()`.
  - В `CareerSearch` (`scripts/career/career_search.gd`) при `PatchRegistry.has_player_birth_date_overrides()` выражение даты рождения `bd_expr = "COALESCE(bd.birth_date, p.birth_date)"` (иначе `"p.birth_date"`), а `LEFT JOIN temp.of_birth_dates bd ON bd.id = p.id` добавляется:
    1. в `from` (основной запрос ID и сортировки);
    2. в `count_from` (при наличии фильтра `age_min` или `age_max`);
    3. в выборку страницы `ROW_COLUMNS` (с `COALESCE(bd.birth_date, p.birth_date) AS birth_date`).
    Выражение `bd_expr` подставляется в `AGE_EXPR` и в оба `ORDER BY`-выражения в `_build_query()`: для сортировки **`"age"`** (`CASE WHEN %s IS NULL OR %s = '' ...`) и для сортировки **`"wage"`** (`CASE WHEN p.market_value IS NULL OR %s IS NULL OR %s = '' ...`). Если оверлеев дат нет, `LEFT JOIN` не добавляется.
  - Это гарантирует корректный `ORDER BY n.low ASC/DESC LIMIT 40 OFFSET ?`, точный `COUNT(*)`, работу на коротких запросах (`"a"`, `"de"`) без лимита `SQLITE_MAX_VARIABLE_NUMBER`, отсутствие ложных срабатываний по старым обезличенным фамилиям и точные фильтр/сортировку по возрасту и зарплате.
- **Остановка воркеров и сброс кэша (`TeamCatalog.close()` и `reload_patches()`):**
  - `close()` обязан сначала вызывать `prefetch_wait()` и дожидаться завершения `_career_clubs_job` (`take()`), и только затем закрывать `_reader` и `_sql` (`_names_ready = false`).
  - `reload_patches()` вызывает `close()`, `_reset()`, и переоткрывает базу с новыми путями и ревизией патчей.

### 5.2. `UiAssets` (`scripts/data/ui_assets.gd`)
- Единый порядок поиска для каждого типа 2D-ресурса (сверху вниз):
  1. `NetworkMatchAssets` (Этап 2 — только во время сетевого матча/хаба, RAM `Texture2D`);
  2. Победивший косметический оверлей через `PatchRegistry.resolve_media(category, id, prefer_outline)`;
  3. Косметика активного DB-датапака (внутри того же `PatchRegistry.resolve_media`);
  4. Базовые файлы встроенной чистой поставки (`data_root`).
- **Конкретные точки:**
  - `team_logo(team)` / `package_crest(team)`: в `_resolve_team_crest()` извлекается `var team_id := int(team.get("id", team.get("database_id", 0)))` (работает одинаково и для словарей `TeamCatalog` с `"id"`, и для словарей `MatchPackage` с `"database_id"`). Поиск идёт в категории `"emblems"`, ключ `str(team_id)` → `emblems/<team_id>.png`. Для сборных `league_id == "NAT"` сохраняется приоритет госфлага `images_countries/<country_id>.png`, если патч явно не положил `emblems/<team_id>.png`.
  - `league_logo(league)` → категория `"tournament_logos"`, ключ `comp_id`, `prefer_outline = true` (внутри одного слоя сначала `<comp_id>_outline.png`, затем `<comp_id>.png`, и только при отсутствии обоих — переход к нижнему слою). `tournament_logo(comp_id)` → `prefer_outline = false`.
  - `player_face(player_id)` → категория `"faces"`, ключ `str(player_id)` → `faces/<player_id>.png` (в чистой поставке файла нет → `null`, UI рисует `player_placeholder()`).
- **Сброс кэша (`UiAssets.clear_cache(reset_roots: bool = false)`):** очищает `_textures`, `_mipmapped_textures`, `_faces`; при `reset_roots == true` (для тестов со сменой `data_root`) дополнительно сбрасывает `_data_root`, `_face_root`, `_fallback`, `_fallback_loaded`.

### 5.3. `KitCatalog`, `KitTexture`, `kit_uv.gdshader` и 3D-миниатюры `KitThumbnail3D`
1. **`KitCatalog` (`scripts/data/kit_catalog.gd`):**
   - Базовый `kits.json` всегда читается из `base_kits_path = data_root.path_join(FILE)` (`<base_root>/databases/default/kits.json`). Файл `<db_pack>/kits.json` из корня активного DB-датапака **не** заменяет базовый файл целиком (чтобы частичный `kits.json` на 20 клубов не стирал формы остальных ~4 700 клубов), а автоматически входит в `PatchRegistry.kit_spec_overrides()` как базовый косметический слой DB-датапака под всеми отдельными `overlay`-патчами (единообразно с `teams.json` и `emblems/` по §4.1).
   - **Оба** метода `load_data_root(root)` и `warm_async(root)` вызывают `PatchRegistry.ensure_manifest_ready()` (Фаза 1), используют один и тот же `base_kits_path` и один и тот же ключ кэша `_file_cache`: `"%s|rev:%d" % [base_kits_path, PatchRegistry.revision()]`. В `warm_async(root)` сохраняются `_warm_key` и `_warm_revision`; `_warm_finish()` сверяет `_warm_revision == PatchRegistry.revision()` и отбрасывает устаревший результат воркера, если ревизия успела смениться.
   - В начале `kits_for(team)`: если `not _loaded`, автоматически вызывается `load_data_root()` (чтобы даже точечные вызовы `KitCatalog.new().default_kit(...)` всегда читали кэш `_file_cache` и оверлеи); кроме того, `CareerShirtNumberScreen._club_kit()` (`scripts/ui/career_shirt_number.gd:217`) и `CareerSquadView.refresh()` (`scripts/ui/career_squad_view.gd:221`, откуда `_kit` передаётся также в `PauseLineup`) явно вызывают `load_data_root()` на своём `KitCatalog`.
   - В `kits_for(team)` поверх базового списка комплектов (из `_teams` или fallback `default_kits(team)`) накладываются записи из `PatchRegistry.kit_spec_overrides()` (базовый косметический слой DB-датапака + активные `overlay`-патчи по разрешённым конфликтам `kits_spec:<team_id>:<kit_id>`, слияние по `kit_id`: `main`/`white`/`black`/`reserve`).
   - Обогащение полями `"texture_path"` и `"texture_mtime"` через `PatchRegistry.resolve_kit_texture(team_id, kit_id)` (категория `kits_texture:<team_id>:<kit_id>`, где `team_id = int(team.get("id", team.get("tm_id", 0)))`) выполняется единым финальным проходом в `kits_for(team)` для **любого** возвращаемого списка комплектов — **включая** ветку fallback `default_kits(team)` (чтобы клуб без записи в `kits.json`, но с файлом `kits/<team_id>/main.png` в патче, всё равно получал PNG-текстуру).
   - `KitCatalog.clear_cache()` останавливает `warm_join()` и очищает `_file_cache`.
2. **`shaders/kit_uv.gdshader` и `KitTexture` (`scripts/data/kit_texture.gd`):**
   - В `kit_uv.gdshader` добавляются два uniform-параметра:
     ```glsl
     uniform bool has_custom_texture = false;
     uniform sampler2D custom_texture : source_color, filter_linear_mipmap;
     ```
     В `fragment()` внутри `if (inside)`: если `has_custom_texture`, то `color = texture(custom_texture, UV).rgb;` (иначе существующая процедурная раскраска). Общие строки `ALBEDO = color * shade_multiplier;`, `ROUGHNESS = 0.85;` и `NORMAL_MAP = texture(normal_map, UV).rgb;` выполняются после блока `if (inside)`, поэтому внутренняя поверхность `gpf_kit_inner` (`shade_multiplier = 0.38`) и карта нормалей ткани работают автоматически и для кастомных PNG-форм.
   - Валидация загружаемого PNG в `KitTexture`:
     - битый/нечитаемый файл → `push_warning` и fallback на процедурную форму (`has_custom_texture = false`);
     - размер `> 2048 px` по любой стороне → автоматический даунскейл в пределы `2048×2048` (`Image.resize`, с сохранением пропорций) + `push_warning`;
     - размер `< 256 px` или неквадратный PNG (`width != height`) → принимается с `push_warning` (не ломает любительские патчи).
   - `KitTexture.material_for(kit, shade)` включает `has_custom_texture = true` и биндит mipmapped-текстуру (приоритет: `NetworkMatchAssets.kit_texture(...)` на Этапе 2 → `kit["texture_path"]`). Ключ кэша `KitTexture.key_for(kit)` (публичный фасад над `_key(kit)`) включает `texture_path` + `texture_mtime` (и флаг сетевого бандла).
   - `KitTexture.clear_cache()` очищает `_cache`, `_materials`, `_inner_materials` и кэш загруженных PNG-текстур форм.
3. **3D-рендеры маек везде (`scripts/ui/kit_thumbnail_3d.gd` — `KitThumbnail3D`):**
   - Один общий ленивый пекарь миниатюр `KitThumbnail3D` (припаркован под `root`, аналогично `KitPreview3D`), с `SubViewport.transparent_bg = true`, размером **`256×256` RGBA**, моделью `res://assets/models/gpf_kit_showcase.glb` и 3-точечным светом из `KitShirt3D`.
   - Контракт (с защитой от устаревших/освобождённых callback'ов):
     - `KitThumbnail3D.request(kit: Dictionary, callback: Callable, owner: Object = null) -> Texture2D` — если миниатюра для `KitTexture.key_for(kit)` уже в LRU-кэше (лимит 64 комплекта, ~16 МБ RAM), возвращает `ImageTexture` синхронно; иначе ставит в короткую очередь (2–3 кадра), копирует `viewport.get_texture().get_image()` в `ImageTexture`, кладёт в кэш и вызывает `callback.call(texture, kit_key)` только если `callback.is_valid()` и `(owner == null or is_instance_valid(owner))`.
     - `KitThumbnail3D.cancel(owner: Object) -> void` — удаляет все ожидающие запросы указанного владельца (вызывается в `_exit_tree()` и при смене клуба). Получатель дополнительно сверяет `kit_key == _expected_kit_key`, исключая гонки при быстром листании.
     - В headless-режиме (`DisplayServer.get_name() == "headless"`) 3D-рендер не запускается — виджеты падают на 2D-fallback (`KitArt` / полигон), сохраняя 100% работоспособность headless-тестов.
   - **Полный перечень мест подключения (все 5 экранов с майками):**
     1. `KitSelectView` (`KitShirt3D`, `KitCarousel3D`, `KitPreview3D`) — уже 3D через `KitTexture.apply_to_body()`.
     2. `CareerClubInfo` (4 комплекта клуба) — `TextureRect` от `KitThumbnail3D` (2D `KitArt` на 2 кадра / в headless).
     3. `PauseLineup` (11 маек на схеме паузы) — 1 рендер на команду (`_kit`) через `KitThumbnail3D`.
     4. `CareerShirtNumberScreen` (`scripts/ui/career_shirt_number.gd`) — заменяет `_shirt: KitArt` на `TextureRect` от `KitThumbnail3D` (256×256 идеально закрывает слот `260×214`, `_number: Label` рисуется поверх, `KitArt` как headless-fallback).
     5. `CareerSquadView` (`scripts/ui/career_squad_view.gd`, PlanView) — заменяет inline-полигон `SHIRT` на `draw_texture_rect` кэшированной `Texture2D` от `KitThumbnail3D` (1 рендер на клуб, прежний полигон как headless-fallback).
   - `KitThumbnail3D.clear_cache()` сбрасывает LRU-кэш и очищает очередь при Apply патчей.

### 5.4. `UiMusic` (`scripts/ui/ui_music.gd`) и заметка AUDIO в `SettingsScreen`
- `_scan_tracks()` (вызываемый в `UiMusic._ready()` до `BootScreen`, а также в `reload_tracks()`) собирает треки в два этапа:
  1. Базовые треки из `res://assets/music/*.mp3` (через `ResourceLoader.list_directory()`, в чистой релизной поставке пусто, если нет чистого саундтрека).
  2. Треки из `PatchRegistry.active_music_sources()` — этот вызов обращается **только** к быстрой синхронной Фазе 1 (`PatchRegistry.ensure_manifest_ready()`) и **никогда** не запускает парсинг `players.tsv`, поэтому `UiMusic._ready()` не блокирует главный поток до показа `BootScreen`:
     - Если среди активных патчей с непустой папкой `music/` есть хотя бы один с `"music_mode": "replace"`, базовые треки и треки ниже самого приоритетного (или выбранного в `items["music:replace"]`) `replace`-патча отбрасываются; играют треки этого `replace`-патча + любые `append`-патчи выше него по приоритету.
     - Иначе треки всех `append`-патчей добавляются к базовым.
  - Внешние `.mp3` загружаются через `AudioStreamMP3.load_from_file(abs_path)` (Godot 4.7 поддерживает напрямую без `.import`); битые/нечитаемые файлы пропускаются с `push_warning`.
  - Заголовок трека формируется существующим методом **`UiMusic.display_name(path)`**.
- Новые методы `UiMusic`:
  - `stop_for_reload()` — немедленно останавливает `_player` и обнуляет `_player.stream = null`, освобождая файловый дескриптор `.mp3` на Windows (вызывается `PatchImporter` перед заменой активного патча).
  - `reload_tracks()` — пересканирует треки, сбрасывает `MusicOrder` и плавно запускает новый трек (если текущий исчез из плейлиста и игра не в матче / не в headless).
- В `scripts/ui/settings_screen.gd` (страница `audio`, строка 525) текст заметки при отсутствии треков обновляется с `"no tracks found in assets/music"` на `"no tracks found (add .mp3 in a patch or assets/music)"`.

### 5.5. `Career`, `CareerSaveStore`, `CareerFactory` и `MainMenu`
- В `Career` (`career.data` внутри `<id>.json`) добавляются опциональный блок `datapack` и резервные отображаемые строки `"club_name"` и `"league_name"` (на случай, если сейв открывается при другом активном датапаке, где `club_id` отсутствует):
  ```json
  "club_name": "Barcelona Blau",
  "league_name": "Iberia 1",
  "datapack": {
    "id": "builtin:clean",
    "hash": "a1b2c3d4e5f60718",
    "name": "Built-in Clean Base"
  }
  ```
  - **Источник и обновление `"club_name"` / `"league_name"`:**
    - записываются при создании карьеры в `CareerFactory.create()` и `CareerFactory.create_async()` (из `club["name"]` и `club["league_name"]` / `catalog.league_by_id(league_id)["name"]`);
    - обновляются при смене клуба в `CareerJobs` (`career_jobs.gd` — при найме в новый клуб записываются новые имена, при увольнении/статусе `unemployed` обнуляются в `""`) и при смене лиги после повышения/понижения в `CareerSeason` (`career_season.gd:631, 956`).
  - `CareerSaveStore.meta_for(career: Career, save_mtime: int)` **сохраняет прежнюю сигнатуру** (не принимает `TeamCatalog`) и копирует `"datapack"`, `"club_name"` и `"league_name"` напрямую из `career.data` в `.meta.json`. Благодаря этому даже при перегенерации sidecar `.meta.json` в `CareerSaveStore.scan_meta()` (строка 264) или переносе одного `<id>.json` под другим активным датапаком резервные названия клуба и лиги не теряются.
  - При отображении в `CareerFactory.list_entries()` и `MainMenu._refresh_career()`: если датапак совпадает и клуб найден в `TeamCatalog`, используется живое имя из `TeamCatalog` (подхватывает косметические оверлеи); если `datapack_mismatch == true` или клуб отсутствует в текущей БД, используются сохранённые `"club_name"` / `"league_name"` из `.meta.json`.
  *(Сохраняется `SAVE_VERSION = 2` — для старых сейвов без поля `datapack` считается `id = ""` и загрузка идёт без проверки датапака, аналогично ленивой миграции `CareerFinances`.)*
- **Отображение сейвов при смене датапака (`CareerFactory.list_entries()` и `MainMenu._refresh_career()`):**
  - В `CareerFactory.list_entries()` сейв с другим `datapack.id` больше **не** отбрасывается как несовместимый при отсутствующем `club_id`: он возвращается с флагами `"datapack_mismatch": true`, `"datapack_installed": PatchRegistry.has_database(dp_id)`, `"compatible": true` (при `version == SAVE_VERSION`), сохранёнными `"club_name"` / `"league_name"` и пометкой `DATAPACK: <name>` — поэтому пользователь всегда может кликнуть на него на экране `Load Career`.
  - В `MainMenu._refresh_career()` новейший сейв с другим **установленным** `datapack.id` остаётся доступным на плитке `Continue Career` (с резервным `club_name` из `.meta.json` и подписью `DATAPACK: <name>`).
- **Поведение при загрузке сейва (`career_load.gd` и `main_menu.gd` Continue):**
  - **Косметические оверлеи:** не проверяются на совпадение. Названия клубов/лиг/кубков/игроков, гербы, формы и лица подтягиваются живьём из текущих `TeamCatalog` / `TournamentNames` / `UiAssets` / `KitCatalog`. Регены молодёжной академии (чьи ID не входят в `players.tsv`) сохраняют свои сгенерированные имена.
  - **Разный `datapack.id`:**
    - Если нужный DB-датапак установлен локально — `UiModal`: *«This career uses datapack `<name>`. Switch datapack and load?»* (`SWITCH & LOAD` / `CANCEL`). При `SWITCH & LOAD` вызывается `PatchRegistry.apply_and_reload(...)` с новым `active_database`, затем сейв открывается.
    - Если нужный DB-датапак не установлен — `UiModal` с его `id` и предупреждением: кнопка `LOAD ANYWAY` отключена, если `club_id` или `league_id` отсутствуют в текущей БД, иначе доступна с предупреждением, плюс `BACK`.
  - **Одинаковый `datapack.id`, но разный `datapack.hash` (обновлённая версия того же датапака):**
    - Если `club_id` и `league_id` присутствуют в текущей БД — `UiModal`: *«Datapack `<name>` was updated since this save was created. Load anyway?»* (`LOAD` / `CANCEL`).
    - Если `club_id` или `league_id` отсутствуют — `UiModal` с блокировкой загрузки (`BACK`).
- **Ассеты регламентов/коэффициентов из DB-датапака:** все 9 рантайм-модулей — `LeagueRegulations`, `CareerCompetitions`, `CareerBerths`, `CareerPyramids`, `CareerEurope`, `CareerConfederation`, `CareerCoefficients`, `CareerCountryCoefficients`, `IntlCalendar` — читают пути через `PatchRegistry.resolve_data_json(filename)` и имеют метод `reload()` для сброса статического кэша.

### 5.6. Горячая перезагрузка кэшей (`PatchRegistry.apply_and_reload(draft_order := {}, clear_shell_state := true)`)
При нажатии `APPLY CHANGES` в `PatchManagerView` (и при `SWITCH & LOAD` в карьере с `clear_shell_state = true`, либо при быстром `SWITCH DATAPACK` клиента в прематчевом сетевом лобби с `clear_shell_state = false`) выполняется единая атомарная последовательность (без прямых зависимостей слоя данных на `MainMenu` или другие UI-сцены):
1. Валидация выбранного DB-датапака и активных оверлеев; сохранение `user://patches/load_order.json` через `PatchStore.save_order()` (`.tmp` → `.bak` → rename).
2. Построение итогового индекса оверлеев (с учётом `conflict_resolutions`), инкремент `revision`.
3. Синхронный сброс и переинициализация всех подсистем слоя данных:
   - если `clear_shell_state == true`: `ShellState.clear()`; если `clear_shell_state == false` (переключение датапака клиента в прематчевом сетевом лобби): `ShellState.controllers` и `ShellState.controllers_configured` **сохраняются** (не стирается привязка устройства от `NetShell.note_local_device()`), а сбрасываются только устаревшие поля команд/китов/пакета (`home_team`, `away_team`, `preview_team`, `kit_home`, `kit_away`, `match_package`);
   - `TournamentNames.reload()`;
   - `LeagueRegulations.reload()`, `CareerCompetitions.reload()`, `CareerBerths.reload()`, `CareerPyramids.reload()`, `CareerEurope.reload()`, `CareerConfederation.reload()`, `CareerCoefficients.reload()`, `CareerCountryCoefficients.reload()`, `IntlCalendar.reload()`;
   - `TeamCatalog.shared().reload_patches()` (включая `prefetch_wait()` и ожидание `_career_clubs_job`);
   - `KitCatalog.clear_cache()`;
   - `KitTexture.clear_cache()`;
   - `KitThumbnail3D.clear_cache()`;
   - `UiAssets.clear_cache()`;
   - `UiMusic.reload_tracks()` (если autoload `/root/UiMusic` присутствует).
4. Эмит сигнала `PatchRegistry.shared().patches_reloaded.emit(revision)`. UI-подписчики (в частности `MainMenu`, подписанный в `_ready()` и отписывающийся в `_exit_tree()`) обновляют своё состояние (включая плитку `Continue Career`) реактивно, не нарушая направление зависимостей и не ломая headless-тесты. Сетевые прематч-экраны после `SWITCH DATAPACK` дополнительно переинициализируют свои локальные кэши (см. §7.1).

---

## 6. UI Менеджера патчей и разрешения конфликтов

### 6.1. Точка входа, раскладка `SettingsGrid` и ограничения
- **Раскладка `SettingsGrid` в `scenes/main_menu.tscn` / `scripts/ui/main_menu.gd`:**
  - `SettingsGrid` переводится с `columns = 6` (2×3) на **`columns = 4, rows = 2`** (точно как в `SettingsScreen`: `GRID_COLS = 4, GRID_ROWS = 2`), все плитки `1×1`:
    - Ряд 1: `GAMEPLAY` (1,1), `CONTROLS` (2,1), `GRAPHICS` (3,1), `AUDIO` (4,1);
    - Ряд 2: `CAMERA` (1,2), `MATCH OPTIONS` (2,2), **`DATAPACKS`** (3,2) — ячейка (4,2) пустая.
  - Заголовок новой плитки: **`DATAPACKS`**, подпись: **`DATAPACKS & PATCHES`**, иконка: **`layers`** (`res://assets/ui/icons/layers.svg`).
  - Тесты `tests/check_main_menu_ui.gd` и `tests/check_main_menu_layout.gd` обновляются под 7 плиток `SettingsGrid`.
- **Монтирование и переходы:**
  - `PatchManagerView` (`scenes/ui/patch_manager_view.tscn`) монтируется как **дочерний оверлей внутри `MainMenu/Design`** (точно по образцу `SettingsScreen`, без второго `UiStage`), открывается/закрывается через `UiTransition.show_target()` / `UiTransition.hide_target()` (fade+scale 150/240 мс) с полноэкранным `WindowScrim`. `PatchConflictView` открывается как вложенный оверлей поверх `PatchManagerView` с той же анимацией.
- **Ограничения:** в паузе матча и в предматчевом хабе плитка `DATAPACKS` и открытие `PatchManagerView` **не** показываются — менять базу и кэши при живом `Match` запрещено. Единственное разрешённое переключение DB-датапака вне `MainMenu` — быстрая кнопка клиента `SWITCH DATAPACK` в прематчевом сетевом лобби до старта матча (основная точка — `network_sides.gd`, до выбора команд и контроллера; также поддержана в `network_lobby.gd` и `network_match_hub.gd` с `clear_shell_state = false`, см. §7.1).
- **Ввод:** обязательная полная поддержка **клавиатуры** (стрелки, `Enter`, `Esc`, горячие клавиши), **мыши** (hover, клик, колесо прокрутки, клик по кнопкам/стрелкам приоритета) и **геймпада** (D-pad/левый стик, `A`, `B`, `X`/`Y`, `LB`/`RB` — через общий `UiNav`, с адаптивным `UiHintsBar`).

### 6.2. Структура экрана Менеджера патчей (`scenes/ui/patch_manager_view.tscn`)
Две основные зоны + верхняя шапка с `UiBreadcrumb` (`SETTINGS › DATAPACKS`) и нижний `UiHintsBar`:
- **Левая колонка (списки):**
  1. Секция **`DATABASE (1 ACTIVE)`** — радио-список: `Built-in Clean Base` + все обнаруженные патчи с `type == "database"`.
  2. Секция **`OVERLAY PATCHES (PRIORITY TOP → BOTTOM)`** — индекс `0` (верхний элемент) = **наивысший приоритет**. Для каждого `type == "overlay"`: чекбокс включения/выключения, кнопки `↑ / ↓` (перемещают патч в `enabled_overlays`: `↑` повышает приоритет к индексу `0`, `↓` понижает), бейдж числа конфликтов (`3 CONFLICTS`), жёлтый бейдж `COMPAT` (при несовпадении `compatible_datapacks`, не блокирует включение), красный бейдж `ERROR` для битых патчей.
     - *Взаимодействие `↑ / ↓` с `conflict_resolutions`:* `↑ / ↓` меняет порядок в `enabled_overlays`, что сразу пересчитывает победителя во всех категориях без явного `category_order[cat]`. Явные ручные правила в `category_order` и `items` не затираются молча при нажатии `↑ / ↓` (в правой карточке выводится пометка о ручных правилах; сбросить их к порядку списка можно кнопкой `RESET TO LOAD ORDER` в экране конфликтов).
- **Правая колонка (карточка выбранного патча + действия):**
  - Название, версия, автор, описание, тип, состав патча (`285 leagues · 4 757 clubs · 4 757 emblems · 124k players · 18 tracks`), путь на диске, предупреждение `COMPAT` или `duplicate_warning`, причина ошибки (если `ERROR`).
  - Кнопки действий:
    - **`APPLY CHANGES`** (активна при наличии несохранённых правок; показывает `UiBusy` во время перезагрузки и парсинга `players.tsv`);
    - **`RESOLVE CONFLICTS (N)`** (подсвечена, если между активными оверлеями есть пересечения — позволяет открыть экран конфликтов и перерешать любой выбор в любой момент);
    - **`IMPORT .ZIP`** (системный `FileDialog` для `.zip`/`.ofpatch` → `PatchImporter.inspect_archive` → при `needs_confirm` модалка `REPLACE` / `CANCEL` → `PatchImporter.import_archive`);
    - **`OPEN FOLDER`** (`OS.shell_open` папки `user://patches/`).
- При выходе (`Esc` / `B`) с несохранёнными изменениями — стандартная 3-кнопочная `UiModal` (`APPLY & EXIT` / `DISCARD` / `CANCEL`).

### 6.3. Экран разрешения конфликтов (`scenes/ui/patch_conflict_view.tscn`)
Открывается автоматически, когда игрок включает оверлей, пересекающийся хотя бы по одному полю/файлу с уже включёнными оверлеями, **а также** вручную в любой момент по кнопке `RESOLVE CONFLICTS` в менеджере.

- **Производительность на крупных мегапаках (60k+ пересечений):**
  - Индексы ключей каждого патча кэшируются по `(path, mtime)`; если сумма ключей активных оверлеев превышает 5 000, расчёт пересечений `PatchConflicts.compute()` запускается в `CareerJob` под `UiBusy`.
  - Раскрытый поштучный список категории строго **пагинирован (40 строк на страницу)** с полем фильтрации/поиска. Для категорий `players` и `faces` читаемые имена загружаются **только для 40 видимых ID текущей страницы** одним батчевым запросом `TeamCatalog.shared().career_player_briefs(page_ids)`.

Три уровня управления на одном экране (поддержка мыши + клавиатуры + геймпада, 100% транзитивно для любого числа `K >= 2` активных оверлеев):
1. **Верхняя панель — решение разом:** быстрые кнопки `USE ALL FROM <Patch X>` (для каждого конфликтующего патча; поднимает `<Patch X>` выше остальных конфликтующих патчей в `enabled_overlays` и очищает конкурирующие ручные переопределения на общих с ним элементах) + кнопка **`RESET TO LOAD ORDER`** (очищает `category_order` и `items`, возвращая приоритет строго к `enabled_overlays`).
2. **Основной список — группировка по категориям:**
   - Строки категорий с пересечениями (например `Emblems (20)`, `Kits Specs (20)`, `Kit Textures (20)`, `Faces (500)`, `Team Names (20)`, `Player Names (500)`).
   - На каждой строке категории — переключатель победителя (`◀ Patch A | Patch B | Patch C | Mixed ▶` через `Left/Right` или клик; выбор конкретного патча ставит его на индекс `0` в `category_order[category]` и очищает `items` этой категории) и кнопка раскрытия `▼ / Enter` для поштучного списка.
3. **Раскрытый список внутри категории — поштучный выбор:**
   - Пагинированный список (40/стр.) с читаемыми именами (`#131 Barcelona Blau — [Patch A] vs [Patch B]`), поиском/фильтром и переключением победителя для одного `item_key` (`items["<category>:<item_key>"] = chosen_patch_id`).
   - Если внутри категории у разных элементов выбраны разные победители, строка категории отображает статус `Mixed`.
- Кнопки внизу: **`CONFIRM`** (сохраняет решения в черновик `load_order` и возвращает в Менеджер патчей) и **`CANCEL`** (отменяет включение патча, если экран открылся при включении, либо отменяет правки, если открыт вручную).

---

## 7. Сетевая игра (Этап 1 и Этап 2)

### 7.1. Этап 1 (входит в v1 — Этап 5)
- **Косметические оверлеи строго локальные:** в сетевом матче клиент и хост могут иметь разные косметические патчи (или один с патчем, другой на чистой базе) — они свободно играют вместе, и каждый видит свою косметику.
- **Проверка DB-датапака в лобби (точный контракт C++ ↔ GDScript):**
  - В `GameplayFootball-of_port` (`src/net/netmatchsession.{hpp,cpp}`, сборка `--target gamelib`):
    - в структуру `NetLobbyState` добавляются два поля: `std::string datapackId` (до 64 байт UTF-8) и `std::string datapackHash` (ровно 16 нижнерегистровых hex-символов или пустая строка);
    - бампается версия сетевого протокола (`NET_PROTOCOL_VERSION`); поля сериализуются в снапшот лобби;
    - в `NetServer` добавляется метод `SetLobbyDatapack(const std::string &id, const std::string &hash)`.
  - В `gdextension/src/gpf_runtime_node.{h,cpp}` (пересборка `open_football_gdext`):
    - метод `void set_lobby_datapack(const String &datapack_id, const String &datapack_hash)` — пробрасывает в `net_server->SetLobbyDatapack(...)`;
    - в возвращаемый словарь `net_lobby()["lobby"]` добавляются строковые ключи `"datapack_id"` и `"datapack_hash"`.
  - В `scripts/net/net_shell.gd`: хелпер `static func set_lobby_datapack(tree: SceneTree, datapack_id: String, datapack_hash: String) -> void` (вызывается в `network_host.gd` при старте сервера и после переключения DB-датапака).
  - В `network_sides.gd`, `network_lobby.gd`, `network_match_hub.gd`: клиент сверяет `lobby["datapack_id"]` и `lobby["datapack_hash"]` с `PatchRegistry.active_database_id()` и `PatchRegistry.active_database_hash()`.
    - Основная точка перехвата — `network_sides.gd` (до выбора команд и контроллера; при `resume_mode == true` посреди живого матча баннер и `SWITCH DATAPACK` не показываются).
    - **Защита граничных автопереходов при `_datapack_mismatch == true`:**
      - в `network_sides.gd:_poll_lobby()` (строки 157–162) при `_datapack_mismatch == true` **не** вызывается `_enter_match()` по `runtime.net_take_match_setup()` (и снимается занавес подключения, чтобы клиент видел баннер несовпадения, а не проскакивал в уже идущий матч с чужой БД);
      - в `network_lobby.gd:_poll_lobby()` проверка `(datapack_id, datapack_hash)` выполняется **до** ветки `if phase == 2: _enter_kits(lobby)` (строка 274), и при `_datapack_mismatch == true` переход `phase == 2 → _enter_kits()` блокируется;
      - в `network_match_hub.gd:_load_data()` сверка `(datapack_id, datapack_hash)` выполняется **до** `_populate_teams_from_lobby()` и `catalog.load_squad()` (`scripts/ui/network_match_hub.gd:78–85`): при расхождении `_load_data()` **не** вызывает `_leave_session()` на отсутствующих `team_id`, а переводит хаб в заблокированное состояние (`_datapack_mismatch = true`) с баннером несовпадения.
    - При расхождении на любом из трёх прематч-экранов показывается баннер *«Host uses datapack `<id>` (`<hash>`). Match cannot start until both players use the same datapack.»* и блокируется Ready/Start. Если нужный DB-датапак установлен у клиента локально и совпадает по `id` + `hash`, предлагается кнопка быстрого переключения `SWITCH DATAPACK`, которая вызывает `PatchRegistry.apply_and_reload(draft_order, false)` (`clear_shell_state = false`, чтобы сохранить уже записанную через `NetShell.note_local_device()` привязку контроллера в `ShellState.controllers`, сбросив только команды/киты/пакет), после чего экран немедленно переинициализирует свои локальные кэши:
      - `network_sides.gd` — снимает блокировку Ready и продолжает `_poll_lobby()`;
      - `network_lobby.gd` — вызывает `_reload()` (перестраивает `country_entries` и `sides`, сбрасывает `_last_revision = -1` и заново применяет снапшот лобби);
      - `network_match_hub.gd` — сбрасывает `_datapack_mismatch`, повторно вызывает `_load_data()` (подгружая `home_lineup`, `away_lineup` и `MatchPackage` из нового датапака) и `_refresh_state()`.

### 7.2. Этап 2 (отдельный последующий трек — Этап 6, интерфейсы закладываются в v1)
- **Концепция:** клиент подключается к хосту, у которого выбран произвольный DB-датапак и/или косметический патч, и на время **одного матча** скачивает в RAM данные и 2D-ассеты только для **двух выбранных команд**, а при выходе из хаба/матча/сессии полностью освобождает их из памяти (ничего не пишется на диск).
- **Состав эфемерного пакета матча (`NetworkMatchBundle`, ~0.7–1.2 МБ):**
  1. `match_package`: gzip-сжатый JSON (`PackedByteArray.compress(FileAccess.COMPRESSION_GZIP)`) поверх явного wire-сериализатора **`MatchPackage.to_wire_dict(pkg)` / `MatchPackage.from_wire_dict(dict)`**, который явно кодирует Godot-типы `Vector2` (`database_position`, `position`) ↔ `[x, y]` и `Vector3` (`color1`, `color2`) ↔ `[x, y, z]` — ~6–10 КБ.
  2. `emblems`: 2 PNG гербов выбранных команд (ресайз хостом до макс. `256×256` перед отправкой) — ~50 КБ.
  3. `league_logos`: 1–2 PNG лого лиг команд (макс. `139×181`) — ~25 КБ.
  4. `kits`: 2 выбранные PNG-текстуры форм (если у хоста PNG-формы; ресайз до макс. `1024×1024`, ~200–350 КБ).
  5. `faces`: PNG-лица игроков заявки матча (до 18+18 = 36 игроков, ресайз хостом до макс. `128×128`, ~400–650 КБ).
- **Политика приоритета и точка настройки в UI (`SettingsStore.net_use_host_assets`):**
  - Настройка в `SettingsStore` (`[network] use_host_assets`): `"auto"` (дефолт), `"always"`, `"never"`.
  - **Точка настройки в UI:** строка выбора **`host match assets: auto / always / never`** в **`SettingsScreen` на странице `MATCH OPTIONS`** (редактируется в главном меню; в паузе матча read-only), плюс компактная подсказка текущего режима в `NetworkMenu` / `NetworkJoin`. Так как существующий `_add_choice_row` в `scripts/ui/settings_screen.gd:668–715` типизирован под `float` и шлёт `match_options_changed(field: String, value: float)`, для `net_use_host_assets` добавляется строковый вариант choice-row (например `_add_string_choice_row` / ветка `"string_choice"` в `_step_choice`), сохраняющий значение напрямую через `SettingsStore.set_net_use_host_assets(value)` без изменения сигнатуры `match_options_changed`.
  - В режиме `"auto"`:
    - `MatchPackage` (составы/статы/расстановки) **всегда** принимается от хоста, если DB-датапаки различаются (чтобы клиент мог играть против кастомного/ретро датапака хоста без скачивания базы);
    - визуальные ассеты и названия хоста применяются, если у хоста активен кастомный DB-датапак или хотя бы один косметический патч; если хост на `builtin:clean` без патчей, а у клиента активны свои косметические оверлеи — клиент **сохраняет** свою локальную косметику.
- **Транспорт, UI прогресса и лимиты безопасности (C++ `netmatchsession.cpp` + GDScript `NetworkMatchAssets`):**
  - Передача чанками по 16–32 КБ поверх надёжного канала сетевой сессии. Прогресс отображается прямо в статусной строке/панели **`NetworkMatchHub`** (например `"SYNCING MATCH ASSETS · 640 / 980 KB"` через `MatchHubView` / `UiHintsBar`, без изменения безтекстового дизайна `UiBusy`).
  - Жёсткие лимиты на клиенте (при нарушении пакет отвергается с fallback на локальные ассеты):
    - общий размер буфера `<= 4 МБ` (сжатый) / `<= 8 МБ` (распакованный);
    - максимум `45` изображений в одном бандле;
    - размер одного изображения `<= 1024×1024` px, декодирование строго из памяти (`Image.load_png_from_buffer` / `load_webp_from_buffer`), запрещена любая запись на диск;
    - таймаут приёма `10 с`.
  - **Единый жизненный цикл памяти:** `NetworkMatchAssets.install(bundle)` вызывается в **`NetworkMatchHub`** сразу после получения бандла (перед стартом `gpf_slice`, чтобы и в хабе, и в матче отображались согласованные ассеты). `NetworkMatchAssets.clear()` гарантированно вызывается во **всех** точках выхода: при выходе из `NetworkMatchHub` назад в лобби/меню, внутри `NetShell.leave()` и в `gpf_slice._exit_tree()` (плюс сброс затронутых кэшей `UiAssets`/`KitTexture`/`KitThumbnail3D`).
  - **Выбор команд при разных DB-датапаках (Этап 2):** если у клиента нет в локальной БД нового `team_id` хоста, на экране `network_lobby` хост выбирает команды сам или передаёт компактный индекс `{leagues, teams: [id, league_id, name]}` (~120 КБ gzip) при входе в лобби.

---

## 8. Ключевые решения и их обоснование

| Решение | Почему так, а не иначе |
|---|---|
| **Чистая база — обезличенное зеркало всех 285 лиг**, а не урезанный мир на 5–10 лиг | Карьера, пирамиды, регламенты, кубки и континентальные турниры работают полноценно «из коробки» в Steam без установки патчей, а лёгкому патчу достаточно переименовать и переодеть существующий мир. |
| **Сохраняем существующие ID, вычищая метаданные/слаги** вместо полной перенумерации | Регламенты, пирамиды, кубки, конфедерации (`assets/data/*.json` >17 000 строк), сейвы карьеры и десятки тестов завязаны на эти ID; их сохранение исключает дорогой рискованный рефакторинг и делает создание патчей сообществом простым. |
| **Двухуровневая модель (`0..1 DB` + `0..N overlay`)** | Позволяет одновременно поддерживать и полные переработки составов/ретро-сезоны (DB), и свободное комбинирование независимых косметических паков (названия + формы + лица + музыка). |
| **Глобальный порядок (`enabled_overlays` + `category_order` + `items`) вместо попарных `pair:A\|B`** | Строго транзитивен и не допускает циклов `A > B > C > A` при любом числе активных оверлеев `K >= 2`, при этом 1:1 поддерживает все 3 уровня UI-контроля (разом / категория / поштучно). |
| **`TEMP TABLE of_names` / `of_birth_dates` в `SqliteQuery`** вместо `WHERE id IN (...)` | Полностью сохраняет индексную сортировку, пагинацию `LIMIT 40 OFFSET ?`, поиск коротких строк и точный фильтр возраста в `CareerSearch` на 124k игроков без риска превышения `SQLITE_MAX_VARIABLE_NUMBER`. |
| **`players.tsv` для 124k игроков** вместо одного огромного JSON | Парсится `< 300 мс` и `< 45 МБ` RAM в фоновом `CareerJob` (`BootScreen`), легко правится в Excel/скриптами; для микро-патчей остаётся опциональный `players.json`. |
| **Процедурный SVG→PNG генератор гербов** вместо ComfyUI | Отсутствие обязательной AI-плашки на странице Steam, стабильный единый стиль и чистая прозрачность для всех 4 757 клубов за ~10 с, нулевой риск «вспоминания» нейросетью реальных гербов. (С обязательным визуальным гейтом Этапа 0 на 15–20 пробных гербах.) |
| **3D-рендеры маек (`KitThumbnail3D` 256×256 на `gpf_kit_showcase.glb`)** везде | Модель и студийная сцена `KitShirt3D` уже существуют; единый 3D-вид настоящих PNG-форм со спонсорами в `KitSelectView`, `CareerClubInfo`, `PauseLineup`, `CareerShirtNumberScreen` и `CareerSquadView` без требования к моддерам рисовать отдельные 2D-иконки. |
| **Локальный догфудинг реальных данных как `overlay`-патча** | Исключает случайную утечку реальных ассетов в Steam-билд и гарантирует ежедневное тестирование полного оверлейного контура (285 лиг, 4 757 клубов, 124k игроков, 60k лиц, музыка). |
| **Минимальный handshake в v1, чанковая пересылка ассетов в Этапе 2** | В v1 в C++ добавляются лишь 2 строки `datapackId`/`datapackHash` в `NetLobbyState` (симуляция `onthepitch/` не трогается); сложный чанковый трансфер бинарных ассетов вынесен в Этап 6 без переписывания v1, так как `NetworkMatchAssets` заложен в цепочку резолва сразу. |

---

## 9. Ограничения, граничные случаи и риски

### Ограничения и инварианты
1. **C++ симуляция матча (`onthepitch/`) не меняется в v1:** все патчи и чистая база обрабатываются на стороне Godot и приходят в C++ через существующий контракт `MatchPackage`. Единственная C++-правка в v1 (Этап 5) — 2 строковых поля `datapackId`/`datapackHash` в `NetLobbyState` (`netmatchsession.cpp`, `gamelib`) и их биндинг в `GpfRuntimeNode` (`open_football_gdext`) для проверки DB-датапака в лобби.
2. **Без записи в `res://` и без зависимости от `.import`:** все пользовательские патчи живут в `user://patches/` (или `OF_EXTRA_PATCH_DIRS`/Workshop) и читаются напрямую (`FileAccess`, `Image.load`, `AudioStreamMP3.load_from_file`, `SqliteReader`/`SqliteQuery`).
3. **Headless-совместимость и чистое направление зависимостей:** `PatchRegistry`, `PatchStore`, `PatchConflicts`, `PatchImporter` и `TournamentNames` — `RefCounted`-классы (не зависят от autoload и не ссылаются на UI-сцены), чтобы все `godot --headless -s res://tests/check_*.gd` тестировали патч-систему без поднятия сцены меню.
4. **Безопасность `export_presets.cfg`:** релизный экспортный пресет исключает `data/*`, `assets/faces/*`, `assets/music/*`, `assets/data/tournament_logos.json` и `assets/data/uefa_access.json`; рядом с `.exe` поставляется только прошедшая аудит чистая папка `data/`.

### Граничные случаи (Edge Cases)
- **Удаление папки патча вручную с диска, когда он записан в `load_order.json`:** `PatchRegistry` молча игнорирует пропавший оверлей (чистит висячие ссылки в `category_order` и `items` при следующем сохранении); если пропал активный DB-датапак — откат на `builtin:clean` с уведомлением.
- **Смена патча во время работы фоновых потоков (`TeamCatalog._rating_thread`, `_career_clubs_job`, `KitCatalog._warm_thread`, `PatchRegistry._players_job`):** `apply_and_reload()` и `TeamCatalog.close()` сначала дожидаются завершения всех воркеров (`Thread.wait_to_finish()` для `Thread` и однократный `CareerJob.take()` на главном потоке для `CareerJob`), и только потом сбрасывают кэши и закрывают `SqliteReader`/`SqliteQuery`.
- **Замена активного патча через `IMPORT .ZIP` на Windows:** перед `DirAccess.rename_absolute` `PatchImporter` закрывает `TeamCatalog.shared().close()` и вызывает `UiMusic.stop_for_reload()`, освобождая файловые дескрипторы `.sqlite` и `.mp3`, затем запускает `apply_and_reload()`.
- **Отсутствие `open_football_eligibility.json` в пользовательском DB-датапаке:** `TeamCatalog` использует существующий индексный fallback (`count_indexed` / `count_index_values`).
- **Смешанный язык / спецсимволы в `players.tsv`:** UTF-8 с диакритикой (`Mbappé`, `Müller`, `Łukasz`, `Ødegaard`) сохраняется полностью; `TEMP TABLE of_names` использует существующую C++ UDF `of_lower()` в `SqliteQuery`.
- **Нестандартные PNG-формы (`> 2048 px`, `< 256 px`, неквадратные, битые):** `> 2048 px` даунскейлится до `2048×2048` с `push_warning`; `< 256 px` или неквадратный принимается с `push_warning`; битый PNG даёт `push_warning` и fallback на процедурную форму.
- **Две одинаковых `music_mode = "replace"`:** разрешаются через ту же таблицу приоритетов/конфликтов (категория `music`, ключ `music:replace`).

### Известные риски и открытые вопросы
1. **Юридический риск режима `phonetic` для имён игроков:** созвучные псевдонимы (`K. Mbabbe`, `E. Haland`) обеспечивают узнаваемость без патча, но юридически более уязвимы к претензиям Right of Publicity / FIFPro, чем полностью случайные имена. **Смягчение:** флаг `--player-names phonetic|random` заложен в `tools/build_clean_base.py` с первого дня — при необходимости база полностью пересобирается в режим `random` за один прогон из `--source-dir` без единой правки кода игры.
2. **Визуальное качество процедурных гербов (визуальный гейт Этапа 0, §3.3):** открыто до проверки контакт-листа из 15–20 пробных гербов. Если процедурный вектор покажется недостаточно выразительным, потребуется отдельное решение по арту гербов.
3. **Оценка списка названий лиг/клубов/игроков (визуальный гейт Этапа 0, §10):** открыто до проверки ~50 примеров сгенерированных названий и ручного словаря топ-30 лиг/кубков.
4. **Кроссплатформенный доступ к `open_football.sqlite` на мобилках:** вынесено за рамки этой спеки (отслеживается в `docs/superpowers/specs/2026-12-22-gpf-core-standalone-crossplatform.md`).

---

## 10. Этапы реализации и критерии приёмки

### Этапы (порядок с проверяемыми гейтами)
- **Этап 0 (Визуальные гейты — до массовой генерации):**
  - Прототип `tools/generate_clean_crests.py --sample 20` → контакт-лист PNG на одобрение.
  - Прототип `tools/build_clean_base.py --source-dir <path> --preview 50` → таблица примеров названий топ-30 лиг/кубков, ~50 клубов и ~50 игроков на одобрение.
- **Этап 1 (Ядро патч-системы, `TournamentNames`, миграция кубков и догфудинг):**
  - `PatchStore`, `PatchConflicts`, `PatchImporter`, `PatchRegistry` (`user://patches/`, `load_order.json` с глобальным порядком `TOP → BOTTOM` и `category_order`/`items`, двухшаговый импорт `.zip`/`.ofpatch` с защитой от zip-slip и Windows-блокировок, изоляция битых патчей, `NetworkMatchAssets`-заглушка).
  - Миграция связки кубков в `confederations.json`, `CareerBerths`, `CareerSeason`, `CareerWorld` с текстового `label` на `competition_id` (`FAC`, `CGB`, `CIT`, `CDR`, `DFB`, `FRC`, `POPO`).
  - `TournamentNames` (каноническая таблица континентальных ID с раздельными `CAF_CL`/`CAF_CC`/`OFC_CL`, алиасами и `confederation_label()` в §3.4) и перевод всех мест отображения названий турниров и конфедераций (включая `CareerTournamentModel.ZONE_LABELS`/`_zone_label()` и eyebrow в `_continental_competitions()`, `career_tournament_intro.gd`, `career_hub.gd:_competition_name()`, `career_team_stats_view.gd`, `career_calendar_view.gd`, `CareerConfederation.FORMATS` и сейвы карьеры) на `TournamentNames.label()` / `short_label()` / `confederation_label()`.
  - `tools/export_real_patch.py` — экспорт реальных данных из `--source-dir` в локальный патч (по умолчанию `type = "overlay"` для ежедневного догфудинга всего оверлейного контура; опциональный флаг `--type database` для тестирования DB-датапаков).
- **Этап 2 (Интеграция данных и медиа):**
  - Интеграция `PatchRegistry` в `TeamCatalog` (оба пути `SqliteReader` и `SqliteQuery`, маршрутизация `load_data_root()`/`database_path()`/`read_manifest_coverage()` и открытие `_loaded_db_path` в `sql_query()`/`warm_clubs()`, трекинг `_loaded_db_path`/`_loaded_patch_revision`, `load_squad()` с `_apply_team_overlay`, перевод `NAT` с имени на `NATIONAL_LEAGUE_ID` в `team_catalog.gd`, `team_select.gd`, `network_lobby.gd` и `career_jobs_view.gd`, `TEMP TABLE of_names`/`of_birth_dates` через `SqliteQuery.select()` батчами `<= 400`, вызов `prepare_sql_names()` из `career_player_facts()`, `LEFT JOIN temp.of_birth_dates` во всех запросах `CareerSearch` включая `count_from`, `ROW_COLUMNS` и `ORDER BY` `"age"`/`"wage"`, сортировка после оверлея), `MatchPackage._color()` (hex) и `MatchPackage._asset_url()` (пустая строка → `""`), `UiAssets` (послойный `resolve_media` + `id`/`database_id`), `KitCatalog` (общий `base_kits_path` и ключ кэша `"%s|rev:%d"` в `load_data_root()` и `warm_async()` с проверкой ревизии в `_warm_finish()`, `<db_pack>/kits.json` как базовый косметический слой в `kit_spec_overrides()`, авто-`load_data_root()` в `kits_for()` и `resolve_kit_texture()` включая fallback `default_kits()`), все 9 рантайм-модулей `assets/data/*.json` с `reload()`, `UiMusic` (Фаза 1 `ensure_manifest_ready()` без блокировки на `players.tsv`, `append`/`replace`, `AudioStreamMP3.load_from_file`, `display_name`, `stop_for_reload`) и текст заметки в `SettingsScreen` AUDIO.
  - `BootScreen`: на Шаге 1 `PatchRegistry.ensure_manifest_ready()` до `cat.load_data_root()`/`cat.warm_clubs()`, затем `PatchRegistry.start_background_players_load()` (только `players.tsv`/`players.json` в `CareerJob`), покадровый опрос `is_players_load_done()` и финализация на главном потоке через `finish_background_players_load()` (`CareerJob.take()`).
  - `Career` / `CareerSaveStore` / `CareerFactory.list_entries()` / `CareerJobs` / `CareerSeason` / `MainMenu._refresh_career()`: запись `datapack` (`id`, `hash` 16 hex, `name`) и резервных `club_name`/`league_name` в `career.data` (с обновлением при смене клуба/лиги и копированием в `.meta.json` внутри `meta_for()` без изменения её сигнатуры), модалки `SWITCH & LOAD` и предупреждение при разном `hash`.
- **Этап 3 (PNG-формы и 3D-рендеры маек везде):**
  - `shaders/kit_uv.gdshader` + `KitTexture` (поддержка `custom_texture` с картой нормалей, `shade_multiplier` для `gpf_kit_inner`, валидация/даунскейл >2048 px, `key_for()` с `texture_path` + `texture_mtime`).
  - `KitThumbnail3D` (256×256 RGBA, `transparent_bg = true`, `gpf_kit_showcase.glb`, защита callback'ов `is_valid`/`cancel`, headless-fallback на 2D) → подключение в `CareerClubInfo`, `PauseLineup`, `CareerShirtNumberScreen` и `CareerSquadView` (с явным `load_data_root()` на `KitCatalog`).
- **Этап 4 (UI Менеджера патчей и экрана конфликтов):**
  - Перевод `SettingsGrid` в `MainMenu` на 4×2 и добавление 7-й плитки `DATAPACKS` (иконка `layers`, отсутствует в паузе матча), подписка `MainMenu` на `PatchRegistry.shared().patches_reloaded`, обновление `check_main_menu_ui.gd`/`check_main_menu_layout.gd`.
  - Оверлеи `PatchManagerView` и `PatchConflictView` под `MainMenu/Design` (мышь + клавиатура + геймпад через `UiNav`, 3 уровня разрешения конфликтов + `RESET TO LOAD ORDER`, пагинация 40/стр. с `career_player_briefs`, двухшаговый импорт `.zip`, кнопка `APPLY CHANGES` с живым reload).
- **Этап 5 (Полная сборка чистой базовой поставки + сетевая проверка Этапа 1):**
  - Прогон `tools/build_clean_base.py` и `tools/generate_clean_crests.py` на все 285 лиг / 4 757 клубов / 124k игроков; перевод рабочего `data/` на чистую базу, локальных реальных данных — в `overlay`-патч.
  - Минимальное расширение `NetLobbyState` (`datapackId`/`datapackHash` в `netmatchsession.cpp`, сборка `gamelib`) + `GpfRuntimeNode.set_lobby_datapack()` / `net_lobby()` (сборка `open_football_gdext`) + баннер несовпадения (включая блокировку `net_take_match_setup() → _enter_match()` в `network_sides.gd`, `phase == 2 → _enter_kits()` в `network_lobby.gd` и проверку до `_populate_teams_from_lobby()` в `network_match_hub.gd`) и `SWITCH DATAPACK` с `apply_and_reload(..., false)` и перезагрузкой локальных кэшей сетевого экрана.
  - Правки `export_presets.cfg` (`assets/music/*`, исключение `tournament_logos.json` и `uefa_access.json`) и прогон аудита чистой поставки.
- **Этап 6 (Последующий трек — Сеть Этап 2):**
  - `NetworkMatchAssets` (RAM-only слой, лимиты 4/8 МБ, ≤45 картинок, ≤1024 px, `install` в `NetworkMatchHub` и `clear` при выходе из хаба / `NetShell.leave()` / `gpf_slice._exit_tree()`).
  - `MatchPackage.to_wire_dict()` / `from_wire_dict()` (`Vector2`/`Vector3`), чанковый трансфер в `netmatchsession.cpp` с прогрессом в `NetworkMatchHub`, настройка `SettingsStore.net_use_host_assets` (`auto`/`always`/`never`) через строковый choice-row в `SettingsScreen → MATCH OPTIONS`.

### Матрица автоматической проверки (Headless-тесты)
Каждый критерий проверяется конкретным исполняемым тестом (`godot --headless --path . -s res://tests/<test>.gd`, код возврата `0`):
1. `tests/check_patch_registry.gd` — сканирование нескольких корней, разрешение дублей `id` (между корнями и внутри одного корня), валидация `patch.json`, изоляция битого патча/битой SQLite (откат на `builtin:clean`), двухфазная инициализация (`ensure_manifest_ready` без парсинга `players.tsv` + асинхронный `start_background_players_load` / `finish_background_players_load` через `CareerJob.take()`), транзитивное разрешение конфликтов на 3+ оверлеях по иерархии (`items` > `category_order` > `enabled_overlays` TOP→BOTTOM), слияние непересекающихся полей и независимость `kits_spec` vs `kits_texture`, сохранение/чтение `load_order.json`, подписка на `PatchRegistry.shared().patches_reloaded`.
2. `tests/check_patch_importer.gd` — двухшаговый `inspect_archive` + `import_archive` валидного `.zip` (в корне и с одной вложенной папкой), отклонение zip-slip (`../evil.txt`), отклонение запрещённых расширений (`.exe`, `.gd`, `.dll`), поиск и замена существующего патча по `patch_id` (включая нестандартное имя папки) с освобождением дескрипторов и откатом `.bak` при ошибке, очистка `.tmp_*`.
3. `tests/check_patch_catalog_integration.gd` — наложение `tournaments.json` (включая канонические ID `CAF_CL`/`OFC_CL` и алиасы в `TournamentNames`), `teams.json` (включая нормализацию `#RRGGBB`, `colors`, `load_squad()`, `MatchPackage._color()` и `MatchPackage._asset_url("") == ""`), `players.tsv` (включая автовывод `name`↔`firstname`/`lastname`, `\r\n`, невалидные строки, бюджет `< 300 мс` на 124k строк), `players.json` поверх `TeamCatalog` (`SqliteReader` и `SqliteQuery`, включая маршрутизацию `database_path()`/`read_manifest_coverage()`), проверка `NAT` при переименовании в `tournaments.json` (включая `team_select`/`network_lobby`/`career_jobs_view`), `career_player_facts()` до первого поиска и `CareerSearch.search()` по `TEMP TABLE of_names`/`of_birth_dates` через `SqliteQuery.select()` (сортировка `name`/`age`/`wage`, пагинация, короткий запрос `"a"`, фильтр возраста), живой `apply_and_reload()` (с `clear_shell_state = true` и `false`) со сбросом кэшей и проверкой `CareerCoefficients`/`CareerCountryCoefficients`/`IntlCalendar`.
4. `tests/check_patch_media_and_kits.gd` — послойный приоритет `UiAssets.resolve_media` (включая кейс: оверлей с `tournaments/ES1.png` без `_outline` побеждает базовый `ES1_outline.png`, и `package_crest` с `"database_id"`), загрузка форм в `KitCatalog` (включая `warm_async()` с ключом `"%s|rev:%d"` и сброс устаревшего воркера, частичный `<db_pack>/kits.json` поверх базового `kits.json` без потери остальных клубов, ветку fallback `default_kits()` и вызов `KitCatalog.new().default_kit()` без ручного `load_data_root()`) + `KitTexture` (`has_custom_texture`, `gpf_kit_inner`, `key_for` с `texture_path`+`mtime`, даунскейл >2048 px, fallback на битом PNG), `UiMusic` в режимах `append`/`replace` на тестовых `.mp3`.
5. `tests/check_patch_career_compat.gd` — проверка выдачи еврокубковых путёвок `CareerBerths` по `competition_id` (`FAC`, `CGB`, `CIT`, `CDR`, `DFB`, `FRC`, `POPO`) после переименования кубков, рендера зон `CareerTournamentModel._zone_label()` и eyebrow континентальных турниров через `TournamentNames.confederation_label()` (`"EUROPE · CONTINENTAL"` и т.д. в чистой базе, без сырых `UEFA`/`CONMEBOL`), а также обновления имён кубков в `career_team_stats_view` и `career_calendar_view`; создание сейва на чистой базе → включение косметического оверлея → загрузка того же сейва (имена клубов, лиг, кубков в расписании/совете/таблице/статистике/календаре и игроков обновились живьём, регены академии не затронуты); сохранение `club_name`/`league_name` в `career.data` и восстановление `.meta.json` в `CareerSaveStore.scan_meta()` под другим датапаком; проверка `CareerFactory.list_entries()` и модалок при несовпадении `datapack.id` и при совпадении `id` с разным `hash`.
6. `tests/check_patch_manager_ui.gd` — наличие 7-й плитки `DATAPACKS` (сетка 4×2, иконка `layers`) в `MainMenu` (Settings) и её отсутствие в паузе матча; навигация `PatchManagerView` и `PatchConflictView` с клавиатуры, мыши и геймпада (`UiNav`); переключение конфликта на 3 уровнях (разом / категория / поштучно с пагинацией) + `RESET TO LOAD ORDER`, сохранение в `load_order.json` и реактивное обновление `Continue Career` через `patches_reloaded`.
7. `tests/check_clean_base_audit.gd` — автоматическая проверка чистой базы, всех пользовательских строковых полей `assets/data/*.json` (включая `league_regulations.json:format.stages[].label` и отсутствие удалённых исследовательских/источниковых полей `conflicts`, `missing`, `continental_2026.json:<CONF>.competitions.<id>.replacements`, `playoff.entries`, `league_pyramids.json:format.stages`, `quote*`, `*note*`, `notes`, `allocation_rule`, `traps`, `title_holders`, `source`, `basis`, `clubs[].name`/`source_name`, `replacements[].reason`; внутренние маршрутные коды конфедераций вроде `uefa`/`conmebol`/`applies_to` проверяются отдельно от пользовательских строк) и `export_presets.cfg` по fixture-файлу `tests/fixtures/clean_base_blacklist.json` (раздельные списки `exact_leagues`, `exact_clubs` и word-boundary `forbidden_substrings` организаций/спонсоров/URL `UEFA`/`FIFA`/`Transfermarkt`/`kassiesa.net`/`wikipedia.org`/`Red Bull` и др.): 0 совпадений, исключение `tournament_logos.json`, `uefa_access.json` и `assets/music/*` в `export_presets.cfg`, `clean_lastname != original_lastname` (или `clean_display_name != original_display_name` для мононимов) для 100% игроков, наличие 4 757 валидных PNG-гербов в `data/raster/teams_emblems/` и 0 файлов в релизных `assets/faces/`.
8. **Ручная/оконная проверка:** визуальная проверка 3D-рендеров `KitThumbnail3D` (256×256, прозрачный фон) в `CareerClubInfo`, `PauseLineup`, `CareerShirtNumberScreen` и `CareerSquadView` с кастомной PNG-формой, живое звучание и фейды `UiMusic` с внешним `.mp3`, проверка `tests/check_gpf_net_ui.gd` / `tests/check_gpf_net_two_process.gd` при совпадающих и несовпадающих `(datapack_id, datapack_hash)`.
