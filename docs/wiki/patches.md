# Патч-система и чистая базовая поставка

Двухуровневая система модов в духе PES/eFootball (`0..1` DB-датапак + `0..N` косметических оверлеев) и юридически чистая базовая поставка игры для релиза в Steam. Спека: `docs/superpowers/specs/2026-12-22-patch-system-and-clean-base.md`.

## Слои и приоритеты

1. **Уровень 1 — База данных (`type = "database"`):** одновременно активен ровно один источник БД — встроенная чистая база (`builtin:clean` → `data/databases/default/open_football.sqlite`) либо один выбранный пользовательский DB-датапак (`<pack>/database/open_football.sqlite` + опциональные `open_football_eligibility.json`, `open_football_manifest.json` и любой из 9 файлов в `database/data/*.json`). DB-датапак может дополнительно содержать косметические файлы (базовый косметический слой под всеми оверлеями).
2. **Уровень 2 — Косметические оверлеи (`type = "overlay"`):** любое число активных патчей поверх текущей БД в глобальном порядке `TOP → BOTTOM` (`user://patches/load_order.json`).
   - Иерархия разрешения конфликтов (строго транзитивна, без циклов): `resolutions.items[category][key]` > `resolutions.category_order[category]` > `enabled_overlays` (`TOP → BOTTOM`).
   - Поддерживаемые файлы патча: `patch.json`, `tournaments.json`, `teams.json`, `players.tsv` (UTF-8, таб, для 124k+ игроков), `players.json` (точечные правки), `kits.json`, `emblems/<id>.png`, `tournaments/<id>[_outline].png`, `faces/<id>.png`, `kits/<team_id>/<kit_id>.png`, `music/*.mp3` (`music_mode: "append" | "replace"`).
3. **Эфемерный сетевой слой (`NetworkMatchAssets`, RAM-only):** перекрывает локальные ассеты на время одного сетевого матча (Этап 2 / Phase 2), без записи на диск.

## Ключевые классы и файлы

- `scripts/data/patch_store.gd` (`PatchStore`) — сканирование корней (`user://patches/`, `OF_EXTRA_PATCH_DIRS`, `PatchRegistry.add_source_root()` для будущего Steam Workshop), валидация `patch.json`, кэш 16-hex SHA-256 хэшей БД (`hash_cache.json`), безопасная очистка `.tmp_*`.
- `scripts/data/patch_conflicts.gd` (`PatchConflicts`) — вычисление и разрешение конфликтов по 9 категориям (`tournaments`, `teams`, `players`, `emblems`, `tournament_logos`, `faces`, `kits_spec`, `kits_texture`, `music`).
- `scripts/data/patch_importer.gd` (`PatchImporter`) — двухшаговый импорт `.zip`/`.ofpatch` с защитой от zip-slip, запретом исполняемых расширений и освобождением Windows-дескрипторов (`TeamCatalog.close()` + `UiMusic.stop_for_reload()`) перед заменой активного патча.
- `scripts/data/patch_registry.gd` (`PatchRegistry`) — центральный координатор (RefCounted, работает в headless). Двухфазная загрузка на `BootScreen`: Фаза 1 (`ensure_manifest_ready`, < 10 мс) + фоновая Фаза 2 (`start_background_players_load` / `finish_background_players_load` через `CareerJob` для `players.tsv`). Живая перезагрузка без перезапуска игры — `apply_and_reload(draft, clear_shell_state)`.
- `scripts/data/tournament_names.gd` (`TournamentNames`) — канонизация континентальных ID (`CL`, `EL`, `UCOL`, `ESC`, `CLI`, `CS`, `RECO`, `CCL`, `ACLE`, `ACL2`, `AFCP`, `CAF_CL`, `CAF_CC`, `OFC_CL`), алиасы и географические подписи конфедераций (`confederation_label()`). Все домашние кубки в `confederations.json`/`CareerBerths`/`CareerSeason`/`CareerWorld` привязаны по `competition_id` (`main_cup_id`/`second_cup_id`).
- `scripts/data/kit_texture.gd` + `shaders/kit_uv.gdshader` + `scripts/ui/kit_thumbnail_3d.gd` (`KitThumbnail3D`) — кастомные PNG-формы (`custom_texture` + карта нормалей ткани + `shade_multiplier` для подкладки) и 256×256 3D-рендеры маек (`gpf_kit_showcase.glb`, LRU 64) на всех экранах карьеры и паузы.
- UI менеджера: 7-я плитка `DATAPACKS` (сетка `4×2`, иконка `layers`) в `MainMenu` → `Settings`, оверлеи `PatchManagerView` (`scenes/ui/patch_manager_view.tscn`) и `PatchConflictView` (`scenes/ui/patch_conflict_view.tscn`, 3 уровня разрешения + пагинация 40/стр.).
- Карьера: `career.data` и `.meta.json` сохраняют `datapack {id, hash, name}` + `club_name` / `league_name`; `MainMenu` и `CareerLoad` предлагают `SWITCH & LOAD` или предупреждают о расхождении хэша.
- Сеть: `NetLobbyState` (protocol v29) публикует `datapackId`/`datapackHash`; `network_sides`, `network_lobby` и `network_match_hub` показывают баннер несовпадения, блокируют Ready/Start и автопереходы и предлагают `SWITCH DATAPACK` (`clear_shell_state = false`).

## Офлайн-инструменты и чистая база

- `tools/build_clean_base.py` — детерминированная сборка чистой `open_football.sqlite` (287 лиг, 4 786 команд, 125 127 игроков; `--player-names phonetic|random`), `open_football_eligibility.json`, `open_football_manifest.json` (`base_kind="clean"`), чистого `kits.json` и очистка всех 9 рантайм-файлов `assets/data/*.json` из read-only `--source-dir`.
- `tools/generate_clean_crests.py` — детерминированный 4× SSAA вектор→PNG генератор всех 4 540 клубных гербов (`256×256` RGBA в `data/raster/teams_emblems/`) и 458 пар бейджей турниров (`139×181` в `data/raster/tournaments/` и `tournaments_outline/`). Без нейросетей.
- `tools/export_real_patch.py` — экспорт реальных данных из read-only `--source-dir` в локальный `overlay`-патч (или `--type database`) для догфудинга.
- `export_presets.cfg` — исключает `data/*`, `assets/faces/*`, `assets/music/*`, `assets/data/tournament_logos.json` и `assets/data/uefa_access.json` из `.pck`.
- Тесты: `tests/check_patch_registry.gd`, `check_patch_importer.gd`, `check_patch_catalog_integration.gd`, `check_patch_media_and_kits.gd`, `check_patch_career_compat.gd`, `check_patch_manager_ui.gd`, `check_patch_net_handshake.gd`, `check_clean_base_audit.gd` (по `tests/fixtures/clean_base_blacklist.json`).
