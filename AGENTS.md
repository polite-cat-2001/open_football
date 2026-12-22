# OpenFootball — Agent Guide

> **Текущее состояние проекта живёт в вики: `docs/wiki/index.md` — начинать оттуда.** Это живой,
> поддерживаемый слой (страница на подсистему, перекрёстные `[[ссылки]]`, `constants.md` сверена с
> кодом). Хронология — `log.md` в корне.
> Разделы ниже — исторический подробный гайд; при расхождении доверяй вике и коду, и правь вику.
>
> **2026-12-22:** действующий путь — **автономный кроссплатформенный** C++17 runtime `gdextension/gpf_core/` внутри GDExtension (вендорированный из ветки `of_port` GameplayFootball, без внешнего чекаута, `Boost`, `vcpkg`, `SDL3`, `OpenAL` и сторонних DLL), см. [[gdextension-port]].
> Срез: `scenes/gpf_slice.tscn`, тайл **Quick Match** в меню.

## GDExtension slice

- **Сборка расширения:** из `gdextension/` через `gdextension/CMakePresets.json` (5 платформ: `windows-x64`, `linux-x64`, `android-arm64`, `macos-universal`, `ios-arm64`):
  - Windows x64: `cmake --preset windows-x64` → `cmake --build --preset windows-x64` → `bin/windows/open_football_gdext.dll` (0 сторонних DLL; внешние `GPF_REPO`/`GPF_BUILD`/`vcpkg` больше не нужны). Весь C++ код матча и сети компилируется в единую статическую библиотеку `gpf_core` (+ вендорированные `sqlite3_static` и header-only standalone Asio).
- **Запуск:** `godot --path .` → тайл **Quick Match** (сцена матча требует пакет от прематча; прямой `res://scenes/gpf_slice.tscn` без пакета возвращает в выбор команд); игровые данные ядра — встроенные `res://gpf_data` (~6.40 МБ, звуки `.gpfwav`, читаются через in-memory `GpfVfs`, работают и из `.pck`; переопределение: `GPF_CORE_DATA_ROOT` или свойство `data_root`). Паритет ядра — `tests/check_gpf_core_parity.gd` (`0.000000` расхождений на Windows x64, `--invariants` для кроссплатформенного дыма).
- **Структура сцены:** `gpf_slice.gd` — тонкий оркестратор (связывает части и раздаёт ввод; состояние частей не дублирует). Компоненты: `GpfActors` (тела/мяч/подписи/ретикул), `GpfEnvironment` (стадион/газон/свет), `GpfGoalNets` (рамы + C++-сетка), `GpfCameraRig`, `GpfHud` (счёт, фазы), `GpfSetPieceTakerMenu` (порт `SetPieceTakerPage`), `GpfReplay`, `GpfShootoutView`, `GpfMatchOver` (экраны конца матча) — все `scripts/match/gpf_*.gd`, `GpfAssets` — общий lookup материалов. Перерыв показывается дизайн-системным `PauseScreen` в режиме `open_break` (подпись периода + «BEGIN SECOND HALF»/«BEGIN 1ST EXTRA TIME»), сеть — тот же resume-vote.
- **Конец матча:** `GpfMatchOver` (`scripts/match/gpf_match_over.gd`, CanvasLayer) держит два экрана на общей базе `MatchOverScreen` (`scripts/ui/match_over_screen.gd`: скорборд `PauseScoreboard` + строка турнира `package.home.league` + 2×2 плиток + правая панель + `UiHintsBar`): **RESULT** (`scenes/match/match_result.tscn`, `MatchResultScreen`) и **DECISION** (`scenes/match/match_choice.tscn`, `MatchChoiceScreen`). Маршрутизация — в `gpf_slice` по снапшоту (`choice_needed`): `game_over` → RESULT, а брейк `phase_break_next_phase == 3` при равном счёте → DECISION (вместо брейк-экрана паузы); у тонкого клиента латча нет, период берётся из `match_phase`, поэтому экран тот же, только read-only. RESULT: живые `ADVANCE` (главное меню) и `RESTART MATCH` (тот же пакет; в сети disabled, чип `ONLINE LOBBY`), `MATCH HIGHLIGHTS`/`PERFORMANCE` и правая панель `PLAYER PERFORMANCE` — SOON; часы заменены на `FULL TIME`, у финала серии — подпись `PENALTIES x – y`. DECISION: `CLASSIC` → `continue_after_phase_break()`, `PENALTIES` → экран порядка → `start_shootout()`, `DRAW` → `debug_force_game_over()`, `GOLDEN GOAL` — SOON; решает хост/P1, в сети у клиента плитки заблокированы и на каждой в слоте чипа (где `SOON`) написано `HOST CHOOSING`. Конец матча приезжает снапшотом (`game_over` из `Match::IsGameOver`), поэтому клиент видит RESULT и после серии пенальти; сетевой хост после game over не перестаёт тикать — иначе финальный снапшот до клиентов не доезжает. Старые окна (`GpfHud` phase menu, `GpfShootoutView` КОНЕЦ МАТЧА) удалены. Тесты — `tests/check_match_result_ui.gd`, `tests/check_match_choice_ui.gd`, `tests/check_gpf_result_flow.gd`; стенд — состояния `RESULT`/`DECISION` в `ui_lab`.
- **Окружение:** `assets/models/gpf_stadium.glb` (31 материал, текстуры запечены из `test.ase`) и отдельный `gpf_pitch.glb` (4 чанка исходника, runtime merge в одну поверхность) кладутся под `Environment` (raw X→X, Y→Z, Z→Y, как у ворот); газон получает три процедурные карты C++ (`generate_pitch_maps`: albedo/normal/roughness из `seamlessgrass08.png` + `overlay.png`) и тему `dry/wet/damp/snow` независимо от стадиона. Свет — `DirectionalLight3D` `Sun` с тенями + `FillLight`, ACES-тонмаппинг; `F8` циклически переключает Noon/Afternoon/Sunset/Night. У Night на ферме крыши (`mat28_metal`) четыре эмиссивные панели (`Floodlights` под `Stadium`, видны только ночью) и четыре конусных `SpotLight3D` без теней (`Floodlight0..3`) поверх теневого ключа. `F6` переключает обзор стадиона, `F7` перегенерирует рисунок газона (отладочные клавиши). Ворота — импортированный `gpf_goals.glb` (белая рамка), сетка остаётся процедурной из C++ NetSim.
- **Подписи игроков:** над каждым полевым — billboard `Label3D` с фамилией из `get_player_ids`; управляемый подсвечен жёлтым, подписи скрываются в обзоре стадиона (`F6`). Имена приходят из C++ моста (`String::utf8`), официальные лица без подписей.
- **Видеоповторы голов:** `gpf_slice.gd` копит ring buffer последних ~5 секунд поз акторов, мяча и камеры. Гол сначала отыгрывает оригинальное празднование; на `sig_OnExtendedReplayMoment` матч ставится на паузу (`GpfRuntimeNode.set_replay_active(true)`) и проигрывается буфер, зафиксированный на моменте гола, плюс ~3 секунды после пересечения линии (без полноценного празднования), с баннером `REPLAY`; `Space`/`Esc` — пропуск, после — возврат в live. Оригинальный extended replay не размораживает матч, пока идёт наш повтор.
- **Серия пенальти:** F3 (`debug_force_shootout`) из любого чистого состояния или автоматически при ничьей после 120' (referee вместо `GameOver`). Логика в C++ (`Match::StartShootout`/`ProcessShootout` в чекауте): 5+5 с досрочной остановкой, sudden death парами, монетка, одни случайные ворота; стороны команд переназначаются на каждый удар (`Team::GetSide` override), очередь — все активные игроки по `technical_shot*0.6 + mental_calmness*0.4`, тэйкер форсируется. Счёт/часы матча заморожены, кик-оффа и extended replay нет, не-участники на центральной линии. Исходы и таймаут 3 с — в C++; `sad_normal` бьющему за рядовой сейв/мимо, празднование 5 с только на решающем ударе. В сети вся серия тоже приходит снапшотом (net v21: стороны, фаза, счёт, журнал ударов) и применяется в `ApplyRemoteSnapshot`, иначе клиент строил side-relative камеру пенальти по неверной стороне и смотрел в лицо бьющему. HUD в срезе: кружки сверху/снизу (зелёный/красный/серый), баннеры GOAL/SAVE/MISS, fade 0.3/0.15/0.3; после решающего празднования — пауза, фиксированная broadcast-камера (C++, иначе scorer-камера замирала в трибуне) и экран результата `MatchResultScreen` (подпись `PENALTIES x – y`; `ADVANCE`/`RESTART MATCH`). Спек/план: `docs/superpowers/{specs,plans}/2026-10-29-penalty-shootout-gpf.md`, вики — `docs/wiki/gdextension-port.md`; тест — `tests/check_gpf_shootout.gd`.
- **Каталог и выбор команд:** Godot сам читает `database.sqlite` **лениво** (без C++-каталога): `SqliteReader` — read-only table b-tree в GDScript (+ `count_indexed`), `TeamCatalog` открывает файл/валидирует таблицы и запрашивает страны/лиги/команды по требованию (кэши; `team_by_id` идёт точечным rowid-поиском, команды с <11 игроками отфильтровываются при листинге через `can_field_eleven`/`count_indexed` по индексам `players.team_id`/`nationalteam_id`, а при наличии `team_eligibility.json` — готовыми наборами (`tools/build_team_eligibility.py`, аналог SQL-запроса оригинала); крупные лиги без кэша — одним `count_index_values`, ready-проверка — страховка; состав/рейтинг — только выбранной команды), `TeamRatings` — формула звёзд/ATT/MID/DEF из `base_stat`, `UiAssets` — флаги/гербы/лого из `images_{countries,leagues,teams}` (импорт `tools/import_prototype_images.py`, обводка `tools/outline_league_logos.py`, индексы `tools/optimize_game_db.py`), `ShellState` — статический выбор Home/Away (не autoload, чтобы работал в headless `-s`). `scenes/controller_select.tscn` — порт `SideSelectPage`; `scenes/team_select.tscn` — **тонкий адаптер** общего `TeamSelectView` (`scenes/ui/team_select_view.tscn`): две карточки HOME/AWAY с блоками Country/Team/Competition, флагами/гербами, звёздами и ATT/MID/DEF; Ready-ряда нет — `A/Enter` на любом блоке, `B/Esc` снимает/назад; в 1P home → CPU away, в 2P обе панели параллельны. `V` убран, мышь инертна. По умолчанию (без сохранённого выбора) открывается пара FC Barcelona vs Real Madrid. Ready обеих сторон ведёт в Kit Select. Вики — `docs/wiki/team-catalog.md`, `docs/wiki/ui-design-system.md`, `docs/wiki/input-controllers.md`; тесты — `tests/check_team_catalog.gd`, `tests/check_controller_select_ui.gd`, `tests/check_team_select_view.gd`, `tests/check_team_select_ui.gd`.
- **Выбор форм:** `scenes/ui/kit_select_view.tscn` (`KitSelectView`) — общий экран из прототипа: две панели HOME/AWAY с каруселью 4 комплектов (`main/white/black/reserve` → HOME/AWAY/THIRD/FOURTH), лого/имя команды, счётчик, `READY!`, и средняя колонка с общим на процесс 3D-превью матча (root-parked `SubViewport` 320×240 с полем и 22 телами `gpf_fullbody`; host собирается на boot в `main_menu._ready` через `KitPreview3D.prewarm`, экран лишь переодевает тела и просит одно окно рендера); home по умолчанию main, away — самый контрастный к форме хозяев. Локальный адаптер — `scenes/kit_select.tscn` (`TeamCatalog`/`ShellState`), сетевой — `scenes/network_kit_select.tscn` (локальный шаг между Teams и Match Hub; киты не синхронизируются, поэтому каждый пир правит обе формы как в 1P: home → away). Управление: `Left/Right` — комплект, `A/Enter` — ready, `B/Esc` — снять/назад; в 1P человек по очереди выбирает home и away, в 2P — каждое устройство свою, в сети — обе формы локально. Мышь инертна, шапки нет. Спеки китов — `databases/default/kits.json` (`tools/import_prototype_kits.py`), арт в меню — `KitArt`, форма в матче — `KitTexture` + `shaders/kit_uv.gdshader` (UV-атлас `gpf_fullbody_gpf_kit.png`). Выбор идёт в `ShellState.kit_home/away` и в `MatchPackage.team.kit`; `GpfActors` применяет текстуру. Вики — `docs/wiki/ui-design-system.md`, `docs/wiki/match-package.md`; тесты — `tests/check_kit_select_view.gd`, `tests/check_kit_select_ui.gd`, `tests/check_kit_texture.gd`; скриншоты — `tests/capture_kit_select_shots.gd`.
- **Пакет матча:** `MatchPackage` (`scripts/data/match_package.gd`) собирает пакет из выбранных команд (весь состав, 22 итоговых стата, 11 нормализованных позиций/ролей, тактики, цвета, `logo_url`/`kit_url`, `kit`, опции длины/сложности). `scenes/prematch.tscn` (`scripts/ui/prematch.gd`) — тонкий локальный адаптер общего `MatchHubView` (`scenes/ui/match_hub_view.tscn`): две колонки 11 стартовых, scoreboard с рейтингом, command-ячейки **START MATCH / TEAM MANAGEMENT / SYSTEM SETTINGS / EXIT**; Game Plan — `GpfGamePlan` (порт `GamePlanPage`, тот же экран открывается из паузы матча), Options — difficulty + match length (5/7/10/12/15 минут реального матча, дефолт 10; в пакет уходит `duration = (minutes - 4.5) / 18`), Exit — выход в главное меню; локально 2P Start — голос каждого устройства. Сетевой адаптер — `scenes/network_match_hub.tscn` (`scripts/ui/network_match_hub.gd`): host-only options/Start, client ждёт MatchSetup, Game Plan локальный (составы не синхронизируются). `gpf_slice.gd` кладёт пакет в `GpfRuntimeNode.set_match_package()` до `restart_match_async()`. Встроенной пары команд нет: без пакета `gpf_slice` возвращает в выбор команд; пакет каждый раз собирается заново на `Start match`. C++ строит `MatchData` прямо из `TeamDataRaw` (без SQL) и больше не читает базу для матча; `start_match()` без пакета возвращает `false`. Пакет переживает F4/второй матч в узле runtime. Вики — `docs/wiki/match-package.md`; тесты — `tests/check_match_package.gd`, `tests/check_prematch_lineup.gd`, `tests/check_gpf_match_package.gd`, `tests/check_prematch_ui.gd`; `tests/check_gpf_*` собирают пакет через `tests/match_package_fixture.gd`.
- **Статы и формация:** `PlayerStats` (`scripts/data/player_stats.gd`) переносит C++ `CalculateStat` (идеальный возраст 27, aged base ×1.2, profile ×2, clamp 0.01..1), `Formation` (`scripts/data/formation.gd`) — разбор `formation_xml`, смешение 60/40 с дефолтной позицией роли и расталкивание до 0.5; `TeamCatalog.load_squad()` читает состав по индексам (`SqliteReader.select_indexed`), экран `scenes/squad.tscn` открывается клавишей **V** на портированном team select и показывает схему + все 22 стата. Эталон C++ — `tools/player_stats_reference/` → `tests/fixtures/player_stats_reference.json`; тесты — `tests/check_player_stats.gd`, `tests/check_squad_ui.gd`. Вики — `docs/wiki/stats-formation.md`.
- **UI-политика:** если тикету нужен экран/элемент UI, портировать его из `GameplayFootball-of_port/src/menu/...` (раскладка, подписи, иконки, управление, порядок экранов), а не изобретать Godot-UI заново. Правило записано в `spec.md` и каждом тикете `.scratch/gpf-game-shell/issues/`. Смена **сцены** — кроссфейд 200 мс для уже загруженной сцены / fallback 150+180 мс при синхронной загрузке; отдельный экран/подстраница/оверлей внутри сцены (настройки, Game Plan, пауза, выбор сторон из паузы) — fade+scale 150/240 мс.
- **UI-фундамент (главное меню):** `scenes/main_menu.tscn` — порт визуального языка `gf-ui-prototype`: `UiTokens`/`UiTheme` (`assets/ui/theme/ui_theme.tres`, пересборка `tools/build_ui_theme.gd`), `UiNav` (autoload: клавиатура+геймпад+мышь, автоповтор, активен только в группе `ui_shell`), `UiTransition` (кроссфейд 200 мс для загруженных сцен, fallback 150/180, headless bypass; входящий экран предзагружается threaded'ом с предыдущего), `UiStage`/`UiScreen` (общий статичный фон и 1920×1080 scale; фон вне `ui_transition_target`, поэтому не анимируется), `BentoTile`/`BentoGrid`, `UiTabBar`, `UiLegend`, `UiBreadcrumb`/`UiMenuPanel`. Play: Quick Match (hero) → Controller Select, Network → NetworkMenu; Career/Continue disabled (`SOON`); Settings — 6 реальных плиток (GAMEPLAY, CONTROLS, GRAPHICS, AUDIO, CAMERA, MATCH OPTIONS), каждая сразу открывает страницу общего `SettingsScreen`, Esc возвращает в меню; SIDE SELECTION в меню нет. Старые `Select Teams`/`Classic Match` из меню убраны. `main_menu`, `side_select_view` и `team_select_view` инстанцируют один `scenes/ui/ui_stage.tscn`; `UiTransition` анимирует `PanelWrap` (без бренда: правый нижний угол отдан пилюле музыки). На boot `main_menu._ready` отложенно (`call_deferred`: корень ещё занят сборкой меню) прогревает общий 3D-preview и `GpfRuntimeNode` (windowed) — платим один раз при открытии окна, а не на хабе/старте матча. `GPF_PERF=1` печатает тайминги этапов. Вики — `docs/wiki/ui-design-system.md`; тесты — `tests/check_main_menu_ui.gd`, `tests/check_main_menu_layout.gd`.
- **Музыка оболочки:** `UiMusic` (autoload, CanvasLayer 10) сканирует `assets/music/*.mp3` через `ResourceLoader.list_directory` (работает и в экспорте), название — из имени файла: `_` → пробел, срезаются хвостовой id загрузки и сайт-теги, первое ` - ` даёт `Artist — Title`. Плейлист — `MusicOrder` (шафл без повтора на шве), переходы 0.8 с уход / 0.4 с пауза / 0.8 с вход, `N` / `Y` на геймпаде — следующий трек (кроме матча/текста/ребинда/Game Plan), в матче тишина (`gpf_slice` зовёт `set_match_active`), после матча — следующий трек с начала. Пилюля now-playing в правом нижнем углу (чёрная, нота, 4 с), подсказка по последнему устройству (`N`/`Y`). Громкость — `[audio] music_volume` (дефолт 0.4) на странице AUDIO, offset `volume_db` без отдельной шины. mp3 и их `.import` в `.gitignore`; пустая папка = тишина. Вики — `docs/wiki/music.md`; тест — `tests/check_ui_music.gd`.
- **Выбор сторон на дизайн-системе:** `controller_select` и `network_sides` — тонкие адаптеры общего `SideSelectView` (`scenes/ui/side_select_view.tscn`): шапка 56, body 691.2, трек 112×112/inset 260/tween 340 мс, HOME/AWAY, ready-бейдж на устройстве, тона по номеру участника. Ввод только через `UiNav` (Left/Right — строка своего устройства, A/Enter — ready, B/Esc — назад); мышь инертна, кнопок ready/back нет. Локальный адаптер — `InputSetup`+`ShellState`, сетевой — снапшот лобби/resume. Тесты — `tests/check_controller_select_ui.gd`, `tests/check_controller_select_flow.gd`, `tests/check_side_select_view.gd`; скриншоты — `tests/capture_side_select_shots.gd`.
- **Game plan и замены:** `scripts/match/gpf_game_plan.gd` (`GpfGamePlan`) — порт `GamePlanPage`: поле с карточками, скамейка, курсор на команду, секции Tactics/Positions/Roles/Size, нижняя полоса информации. Все секции живые, кроме Size (заглушка): **Tactics** — 6 оригинальных схем (`scripts/data/tactical_schemes.gd`, венгерское назначение, preview на поле, `apply_tactical_scheme` в C++); **Roles** — капитан и стандарты (`MatchLineup.roles`/пакет `roles` → `MatchData`, в матче `set_team_role`); **Positions** — свопы/замены: любые два игрока одной команды (стартовый↔стартовый — `swap_squad_players` меняет роли/позиции без замены; запасной↔запасной — порядок скамейки; стартовый↔запасной — очередь замены). Один экран в хабе (`TEAM MANAGEMENT`, правит `MatchLineup`) и в матче (из паузы, `PauseMenu.hide_for_submenu()` без resume); хаб маршрутизирует UiNav в `handle_ui_action`. Мост: `queue_substitution`/`cancel_substitution`/`get_pending_substitutions`/`get_substitution_notices`/`get_squad` (включая `roles`)/`apply_tactical_scheme`/`set_team_role`/`swap_squad_players`. C++ применяет очередь на ближайшем рестарте (`ApplyPendingSubstitutions`), `get_squad` отдаёт id/имя/роль/позицию/active/pending/усталость/designated-роль. После применения `gpf_slice` видит `substitution_notice_counter` и зовёт `GpfActors.sync_roster()` (ушедший теряет тело и подпись, вышедший получает свои); HUD показывает `substitution_notices` 5 с. В 2P каждая сторона правит только свою команду (устройство → панель). Ввод: A/Enter — выбрать, B/Esc — назад, **Y/Tab** — поле↔скамейка, **X** — снять очередь; валидные цели подсвечиваются. Тесты — `tests/check_gpf_substitutions.gd`, `tests/check_gpf_game_plan.gd`, `tests/check_tactical_schemes.gd`, `tests/check_gpf_actor_roster.gd`.
- **Пауза матча:** `GpfPauseMenu` — CanvasLayer с дизайн-системной `PauseScreen` (`scenes/match/pause_screen.tscn`, `scripts/ui/pause_screen.gd`): шапка-счёт с гербами/счётом/часами, карточка состава своей команды (перспективное поле, 11 фишек с рейтингами из `get_squad`, клик → Game Plan) и bento-сетка 2×3 (Continue / Replay / Player Ratings / Match Info / Settings / Quit; у Quit листаются страницы Restart/Change teams). Settings — вторая страница (breadcrumb + 4×2, живая только Side Selection, остальное SOON). Экран строится лениво при первом открытии (`_ensure_pause_menu`), а не на старте матча; Game Plan в матче — так же лениво при первом открытии. Ввод `UiNav` (fallback `handle_key`/`handle_joy`), в сети Continue показывает `WAITING FOR RIVAL`. Тест — `tests/check_gpf_pause.gd`; вики — `docs/wiki/ui-design-system.md`.
- **Меню исполнителя стандарта:** `scripts/match/gpf_set_piece_taker.gd` (`GpfSetPieceTakerMenu`) — порт `SetPieceTakerPage`: заголовок «set-piece taker», все активные игроки бьющей команды, `*` у текущего, `(GK)` у вратаря, подсказка «enter: apply   escape: close»; прозрачный оверлей поверх матча, список 30–70% ширины от 15% высоты. `Tab`/Select открывает; стрелки/D-pad/стик листают с повтором 220 мс, A/Enter применяет, B/Esc закрывает, кик-кнопки закрывают без удара. Меню открывает/листает/закрывает только устройство human-исполнителя (в 2P чужой ввод не трогает его), список для away-человека — его команда (по `set_piece_hud_player`/`referee_taker`). Авто-закрытие: удар, конец стандарта, потеря human-исполнителя. Выбор идёт через `request_set_piece_taker`; управление остаётся у открывшего. `GpfHud` прячет легенду кнопок под оверлеем. Тесты — `tests/check_gpf_set_piece_taker.gd` (home/away/2P/авто-закрытие + реальный away-человек), `tests/check_gpf_slice_ui.gd`; стенд — состояние `SET-PIECE TAKER` в `ui_lab`.
- **Оболочка матча:** тайл **Quick Match** в главном меню ведёт по оригинальному пути **Controller Select → Team Select → Kit Select → Match Hub → GPF-матч** (`scenes/gpf_slice.tscn`); старая GDScript-сцена `match.tscn` остаётся в репозитории для отладки, но из меню её больше нет. Носитель runtime — `scenes/gpf_runtime.tscn` (`GpfRuntimeNode`, группа `gpf_runtime`): C++-runtime инициализируется один раз на процесс, поэтому узел живёт под корнем дерева и переживает матчевую сцену; `gpf_slice.gd` берёт его из группы и зовёт `restart_match_async()` при входе (сборка матча ~2.2 с в потоке runtime, ожидание через `is_match_building()`/`finish_match_build()`; headless — синхронный `restart_match()`) и `stop_match()` в `_exit_tree`. Узел создаётся с `auto_start_match=false`: инициализация runtime не должна собирать матч, который тут же пересоберут. Меню конца матча (финальный свисток и серия пенальти) возвращает в главное меню, откуда второй матч стартует в том же запуске; вся презентация (актёры, сетки, HUD, повтор) строится заново. Тесты хаба — `tests/check_match_hub_view.gd`, `tests/check_prematch_ui.gd`, `tests/check_prematch_vote.gd`, `tests/check_prematch_exit.gd`; сеть — `tests/check_gpf_net_ui.gd`; скриншоты — `tests/capture_match_hub_shots.gd`; оболочка — `tests/check_gpf_game_shell.gd`, C++-часть — `tests/check_gpf_rematch.gd`. (Headless-запуск самой `gpf_slice.tscn` падает на выходе — pre-existing teardown одного процесса; headless-тесты, которые сами зовут `quit()`, завершаются чисто.)

- **Сетевые экраны (2026-11-04):** `network_menu`/`network_host`/`network_join` на дизайн-системе: две wide-плитки Host/Join без Back, отдельные формы, общий `UiOnScreenKeyboard` (QWERTY + цифры/символы, модальный, физическая клавиатура, мышь, возврат фокуса), inline-ошибки IPv4/hostname/port/имя. `NetworkSettings` хранит host/join в `user://network.cfg`; `NetShell.last_*` удалены. Back из `network_lobby`/`network_kit_select` — общий `NetworkBackVote` (hub-vote, диалог LEAVE TOO/STAY у второго пира); Back из `network_sides` — локальный выход из сессии (пир уходит один, второй остаётся в лобби и может быть переподключён); Back из хаба локальный. В C++ `e_NetHubVote` расширен `BackToSides`/`LeaveSession`, голосование разрешено в Sides/Teams/Options. Дефолт сетевых команд — та же пара, что Quick Match (`ShellState.DEFAULT_HOME_TEAM_ID`/`DEFAULT_AWAY_TEAM_ID`), её выбирает `network_lobby._seed_defaults` для каждой chooser-стороны. Тесты — `check_network_ui`, `check_network_setup`, `check_ui_on_screen_keyboard`, `check_network_back_vote`, `check_gpf_net_back_vote_live`; скриншоты — `tests/capture_network_shots.gd`.
- **Правило UI-подсказок:** нижний блок статуса/подсказок на любом shell-экране — только `UiHintsBar` (`scenes/ui/ui_hints_bar.tscn`, `scripts/ui/ui_hints_bar.gd`). Главное меню, сетевые меню, выбор сторон/команд/форм и хаб используют один и тот же виджет; не строить локальные `Status`/`UiLegend` и не задавать свой отступ сверху. Экран кладёт `Hints` через `UiTokens.HINTS_GAP` (16) от контента и выравнивает по левому краю/ширине своего контента (Team Select — обе карточки, Host/Join — FormPanel); внутри фиксированные 24/12/24 (status/legend), поэтому легенда всегда на одном месте. Тест — `tests/check_ui_hints_bar.gd`.

## Dev commands
- **Godot:** `C:\Users\Egor\Desktop\Godot\Godot_v4.7.2-stable_win64.exe` (console: `..._console.exe`).
- **Validate, menu-load only (headless):** `& "C:\Users\Egor\Desktop\Godot\Godot_v4.7.2-stable_win64_console.exe" --path "C:\Users\Egor\Desktop\projects\open_football" --headless --quit`
- **Validate match scene (headless):** `& "C:\Users\Egor\Desktop\Godot\Godot_v4.7.2-stable_win64_console.exe" --path "C:\Users\Egor\Desktop\projects\open_football" --headless --quit-after 2 res://scenes/match.tscn`
  Run **both** — plain `--quit` boots `main_menu.tscn` and never loads `match.tscn`, so it never parses `match_manager.gd`/`teammate_ai.gd`/`simple_ai.gd`/`keeper_ai.gd` at all; the scene command is the one that actually exercises those files. The scene command has a known pre-existing error baseline (`!is_inside_tree()`, `ACTION_CLIPS` transition-duplicate + `states.has`, `WorldEnvironment3D` — all harmless; counts grew when the keeper added a second `PlayerVisual`, see *Dev commands* above) — diff by error **category/text**, don't expect zero or exact counts.
- **Run editor:** same exe without flags
- **UI layout/focus (headless):** `& "C:\Users\Egor\Desktop\Godot\Godot_v4.7.2-stable_win64_console.exe" --path "C:\Users\Egor\Desktop\projects\open_football" --headless -s res://tests/check_ui_layout.gd`
- **UI screenshot book (windowed):** same exe without `--headless`, `-s res://tests/capture_ui_shots.gd` → `.scratch/ui_shots/`; киты — `-s res://tests/capture_kit_select_shots.gd`
- **Kit specs import:** `python tools/import_prototype_kits.py` (пишет внешний `databases/default/kits.json`; `--force` для перезаписи)
- **Team eligibility cache:** `python tools/build_team_eligibility.py` → внешний `databases/default/team_eligibility.json` (наборы команд с >=11 игроками; без файла — медленный fallback)
- **Два инстанса для локальной сети:** `powershell -NoProfile -ExecutionPolicy Bypass -File tools/run_two_instances.ps1` — два окна 800×500 (хост слева сверху, клиент справа снизу); проект просит maximized-окно, поэтому скрипт после запуска ставит размер и позицию через Win32.
- **Конец матча в сети (headless, два процесса):** `godot --headless --path . -s res://tests/check_gpf_net_end_flow.gd` — клиент поднимает настоящую сцену матча (`tests/gpf_net_slice_probe.gd`), хост ставит матч на паузу и завершает его; проверяется, что `game_over` доезжает и экран результата у клиента открывается быстро (сейчас ~50 мс).
- **UI stand:** run `res://scenes/ui_lab.tscn` (keys `1..9`, `0`, `←/→`); методика — `docs/wiki/ui-testing.md`

## Architecture
- **Autoload:** `FootballConstants` (see `project.godot` [autoload])
- **Entry point:** `main_menu.tscn` → `_on_start` loads `match.tscn` (NOT `match.tscn` directly)
- **All match logic** lives in `match_manager.gd` (controls input, AI, dribbling, goals, camera)
- **AI scripts** are child `Brain` components (`scripts/ai/brain.gd`, `class_name Brain extends Node`), not `set_script` on the body: `simple_ai.gd` (opponent), `teammate_ai.gd` (our team AI), `keeper_ai.gd` (goalkeeper in the Home goal) all `extends Brain` and read their body via `_body := get_parent()`. The body root itself is `scripts/player/player.gd` (`class_name Player extends CharacterBody3D`, has `brain()`). `MatchManager._ai_of(body)` is the bridge every manager call-site uses to reach an AI's fields/methods.
- **Player visuals** are a separate presentation layer: each field player gets a `scenes/player_visual.tscn` (`PlayerVisual`) child holding a rigged Mixamo model + AnimationTree. Gameplay (physics/AI) and presentation (model/anim) are kept decoupled.
- **Player locomotion** is a third component: every field player also gets a `PlayerMotor` child (`player_motor.gd`), spawned AFTER `PlayerVisual` (order matters — it finds its sibling visual once in `_ready()`). It owns all movement physics; callers only call `motor.set_move_intent(dir, speed_scale)`, never write `global_position`/`rotation` directly.
- **Ball physics** in `ball_controller.gd` — `BallState` machine (OPEN/TRAPPED/FLIGHT/CAUGHT), continuous **lead-follow** dribbling (NOT velocity-matching/spring), FLIGHT-gated ball↔player collision (source of truth).

## Key quirks
- **InputMap** is set up **programmatically** in `match_manager.gd:_setup_inputs()` — `project.godot` input bindings are unused/overridden. Always edit there, not in `project.godot`.
- **Player movement** is **velocity + `move_and_slide()`** via `PlayerMotor` (accel/decel, smoothed turn, smoothed lean/banking, sprint) — NOT direct position manipulation anymore. The slide tackle is still the one exception, moving the tackler via manual `move_and_collide()` while that player's motor is control-locked.
- **Slide tackle & fall system** (`match_manager.gd`, `TackleState`/`FallState` enums): `_tackle_state`/`_tackle_player` are single match-wide fields, not per-player — always check `controlled_player == _tackle_player` before treating "a tackle is happening" as "my tackle." Two separate hit radii: wide `TackleArea` (1.5m) only reaches the ball now; a much tighter `SLIDE_TACKLE_HIT_RADIUS` (0.9m, polled in `_tackle_slide()`) is what actually knocks a player down, so falls track real capsule contact instead of triggering from a visible gap. Tackle aim uses simple lead-prediction off the target's velocity (target usually = ball, which lead-follows its dribbler). Knockdowns are not yet fouls (no free kick). Victim fall is **animation-driven** (`fallen_idle` → roll → `standing_up`), not physics ragdoll — `ragdoll_skeleton.gd` and its tests still exist but are dead code, nothing live calls them.
- **Sprint:** hold Shift (or right trigger, analog) — human only, no stamina, just a higher `speed_scale` into `set_move_intent`.
- **Passing** (`match_manager.gd` + `scripts/match/pass_system.gd`, `scripts/match/pass_params.gd`): five pass types share the shot's charge bar via `enum ChargeAction { NONE, SHOT, PASS_SHORT, PASS_THROUGH, PASS_LOB, PASS_WALL, PASS_THROUGH_AIR }`. Controls: `D`/gamepad-X = shot, `X`/`A` = short pass, `W`/`Y` = through ball, `A`/`B` = lob, `Q`/`LB` held with short/through = wall-pass/through-air. `Q`/`LB` alone swaps player, but **only when our team doesn't have the ball** — with the ball it's the pass-combo modifier instead. `PassSystem` (`class_name PassSystem extends Object`) is 8 pure `static` functions (`select_target`, `lead_point`, `launch_ground`, `ground_pass_speed`, `launch_lob`, `interception_time`, `scatter_degrees`, `apply_scatter`) — never reads `FootballConstants`, tested by `tests/check_pass_system_math.gd`. **Ground-pass speed is distance-derived, not fixed:** `ground_pass_speed(distance, charge_ratio, ...)` computes `speed = distance / travel_time` where charge lerps `travel_time` (full charge = short time = fast; empty charge = long time = slow) — a pass always reaches its target regardless of charge, charge only changes how fast it arrives (added after playtest found fixed-power passes too weak over distance). `ball.launch(velocity)` is the impulse path for passes (vs. `ball.kick(dir, power)` for shots); `_action_power < 0.0` is the sentinel distinguishing them in `_on_action_contact`. `ball.peek_dribble_direction()` is a read-only twin of `get_dribble_direction()` — use it for anything called every frame (e.g. the telegraph marker); the mutating original races `_integrate_forces()`'s dribble-velocity tracking if called per-frame instead of once at a discrete moment. Receive-assist **unconditionally** steers a human receiver's stick toward an inbound ball (no "steer away = dummy run" carve-out anymore — that made receivers run the wrong way right after a handoff, since the stick was still aimed for the previous player). Give-and-go (`PASS_WALL`) is the one place AI sprints (`giving_run` group, `teammate_ai.gd`'s `begin_give_and_go`); honest interception (`simple_ai.gd`'s `begin_intercept`) uses real corridor geometry + a reaction delay + a miss chance, not omniscience. `teammate_ai.gd`'s `Role.RECEIVING` is live but currently unreachable (only 2 outfield players on our side; control always hands off to the receiver).
- **Collision layers are split three ways** — default layer (pitch + ball, for goal/tackle-`Area3D` detection), player layer (`PLAYER_COLLISION_MASK`, bit 2), boundary-wall layer (`BOUNDARY_COLLISION_LAYER`, bit 3). Players mask in player+boundary but NOT the ball's layer. **Ball↔player collision is FLIGHT-gated**: the ball adds the player bit to its mask only while in `FLIGHT` (shot/pass → block/intercept) and drops it on trap/loose (so a dribbled/picked-up ball is transparent to capsules — avoids the juddery-dribbling/spawn-shove bug). `continuous_cd` on the ball.
- **Dribbling** = continuous **lead-follow** in `_integrate_forces` (ball held ahead of the dribbler, distance grows with speed; breaks away past `DRIBBLE_CHASE_DIST` → player auto-chases; stick sets lead direction; sprint adds distance + random imprecision). Old velocity-matching/spring is gone.
- **Ground bounce is MANUAL** in `_integrate_forces` (material `bounce = 0.0`): the solver's restitution vs. the materialless `WorldBoundary` floor was killing the vertical → lobs "landed in a puddle." Now the ball tracks `_prev_vy` and, on ground contact after a descent, reflects vy by `BALL_BOUNCE` (0.6) + bleeds horizontal by `BALL_BOUNCE_FRICTION` (0.9) so it bounces and rolls on with decay; settles below `BALL_BOUNCE_MIN_SPEED`. Skipped for `_flat_flight`.
- **Kick/pass** = commit-action deferred impulse system. Resolution lives in `scripts/match/action_executor.gd` (`class_name ActionExecutor extends Node`, extracted from `match_manager` in Фаза 3a — a companion node like `PenaltyController`/`FreeKickController`): `_fire_charge()` (still in the manager, charge-as-timer) dispatches into `_action_executor.fire_shot()` (shot) / `.fire_pass()` (all 5 pass types), which set `_action_player`/`_action_power`/`_kick_action_active=true` (now executor fields), trigger animation (currently `pass` clip for both), defer `ball.kick()`/`ball.launch()` to `PlayerVisual.action_contact` — the factory still wires that signal to `match_manager._on_action_contact`, now a one-line forwarder into `_action_executor.on_action_contact()`. No `set_control_locked()` during kick/pass — the manager reads `_action_executor.is_kick_action_active()` (a getter, not a bare field) to skip the motor-lock early-return in `_handle_player_input`. See *Passing* bullet above for the pass-specific details.
- **Shot charge:** hold `D`/gamepad-X (max 0.5s), release fires. PowerBar (green→red gradient) visible during charge. Auto-fire at max charge. The aimed shot is in: `ActionExecutor.fire_shot` + `ShotSystem` do **continuous horizontal aim** (centre when facing straight, near-corner as the stick tilts), a **short-tap ground shot** (`< SHOT_GROUND_CHARGE_MAX` → flat/low, no landing bounce), a **chip** (`SHOT_CHIP`, ballistic lob), and a **curl** (`SHOT_CURL`, Magnus via `ball.launch_curl`). `SHOT_*` constants in `football_constants.gd`. Passes reuse the bar with a shorter 0.6s max.
- **Animation timing:** `PlayerVisual.ACTION_TIMING` dict — `kick`: `{contact: 0.35, lock: 0.5, speed: 1.0}`, `pass`: `{contact: 0.2, lock: 0.4, speed: 1.5}`. `action_contact` emitted at contact time, `action_finished` at lock time.
- **Camera:** sideline broadcast style — `camera_pivot` at X=-40, Y=20, follows ball Z, `look_at(Vector3(0,0,ballZ), UP)`. **DEBUG toggle:** `1` = broadcast (default), `3` = third-person follow behind `controlled_player` (`CAMERA_TP_*` constants) — for easier manual playtesting; doesn't affect penalty/free-kick's own fixed cameras.
- **Movement** is arrows/left-stick, camera-relative (uses `camera_pivot.global_transform.basis`) — WASD letters are freed for pass/shot actions, see *Passing* bullet above.
- **Controlled player** switch: **Q**/`LB` (manual, only when our team doesn't have the ball — otherwise it's the pass-combo modifier), auto-switch to whoever on our team has the ball
- **Players are spawned via one seam:** `PlayerFactory.spawn(config: PlayerConfig, team: Team)` (`scripts/match/player_factory.gd`) — instantiates `scenes/player.tscn`, tints kit, sets layers/groups/role, registers into a `Team` roster node, attaches the AI as a **child `Brain` component** (`add_child`, not `set_script`). No more `player_home`/`player_teammate`/`player_away` singletons — query `_team_home`/`_team_away` (`Team.players()`/`by_role()`/`keeper()`/`outfield()`) or groups instead. `_human_player` is the one remaining singleton (the human's default controlled body); it gets a `teammate_ai.gd` brain too, and self-gates on `controlled_player == _body`. The keeper is special-cased: `match_manager._keeper`/`penalty_controller._keeper`/`free_kick_controller._keeper` stay the body (freeze/exclusion checks), a parallel `_keeper_brain` field carries its API (`goal_line_z`, `on_ball_contact()`, `set_penalty_mode()`, etc.).

## Colors
- Home & teammate: **blue** (`Color(0.1, 0.1, 0.9)`)
- Opponent: **red** (`Color(0.9, 0.1, 0.1)`)
- Applied as a whole-body albedo tint via `PlayerVisual.apply_appearance({"kit_color": ...})` (pilot-grade; not a real kit yet)
- Controlled player indicator: **cyan cone** (CylinderMesh, top_radius=0, unshaded) at Y+2.2

## Field conventions
- Field center at `(0,0,0)`. Z = length (105m), X = width (68m), Y = height
- Goals only on Z axis: Home at Z=-52.5, Away at Z=+52.5
- Players attack toward **-Z** (Home → Away)

## Known file layout
```
scenes/match.tscn      — match scene (no direct load, only via main_menu)
scenes/player.tscn              — factory's spawn primitive (CharacterBody3D + PlayerVisual -> PlayerMotor -> CollisionShape3D, fixed order)
scenes/player_visual.tscn       — rigged model + team-tint wrapper (child of each field player)
scripts/match/match_manager.gd  — all game logic
scripts/match/action_executor.gd — ActionExecutor: ball-commit/resolution path extracted from the manager (fire_shot/fire_pass, on_action_contact) — Фаза 3a
scripts/match/player_factory.gd — PlayerFactory: single player-spawn seam (headless-tested)
scripts/match/player_config.gd  — PlayerConfig: plain data holder, input to PlayerFactory.spawn
scripts/match/team.gd           — Team: roster node (players as children; groups+role are the physics index)
scripts/match/pass_system.gd    — PassSystem: 8 pure static pass-math functions (headless-tested)
scripts/match/pass_params.gd    — PassParams: plain data holder for a pass's power/height/lead
scripts/match/net_sim.gd        — NetSim: pure static goal-net math (box-net builder + Verlet/PBD step, headless-tested)
scripts/match/goal_net.gd       — GoalNet: per-goal net component (procedural mesh, sim, ImmediateMesh line render)
scripts/ai/brain.gd             — Brain: base AI component (extends Node); _body accessor + _drive()/_stop() into PlayerMotor
scripts/ai/simple_ai.gd         — opponent AI (red, chases target/ball, shoots, honest interception) — extends Brain
scripts/ai/teammate_ai.gd       — teammate AI (blue, positions for pass / chases ball / receives / give-and-go run) — extends Brain
scripts/ai/keeper_ai.gd         — goalkeeper AI (save loop + ball-in-hands + distribution; math in keeper_logic.gd) — extends Brain
scripts/match/keeper_logic.gd   — KeeperLogic: pure static keeper math (drag-aware intercept, save zones, roll/throw speeds; headless-tested)
scripts/player/player.gd        — Player: stable player.tscn root (extends CharacterBody3D), team_group/role fields + brain() lookup
scripts/player/player_visual.gd — PlayerVisual: idle/run/sprint AnimationTree + action/fall one-shots + apply_appearance tint + set_lean
scripts/player/player_motor.gd  — PlayerMotor: velocity+inertia locomotion (accel/decel/turn/lean/sprint)
scripts/player/ragdoll_skeleton.gd — DEAD CODE (physics ragdoll, replaced by animation-driven fall in match_manager.gd; still has passing tests, nothing live calls it)
scripts/ball/ball_controller.gd — ball physics, dribbling, kick
scripts/camera/match_camera.gd  — camera tracking
scripts/data/football_constants.gd — all game constants (autoloaded)
assets/models/footballer.glb    — Mixamo model + locomotion/action/tackle-fall clips (built by tools/merge_mixamo.py)
tools/merge_mixamo.py           — Blender headless FBX→glb merge; IN_PLACE_CLIPS freezes root motion per-clip
tests/                          — headless CHECK scripts (godot --headless -s res://tests/<x>.gd)
```

## Asset pipeline (players)
- Players are **rigged Mixamo models**, not procedural capsules. Raw FBX in `assets/models/mixamo_src/` are **gitignored** (public repo — ship only the `.glb`).
- Rebuild the model with Blender 5.1 headless: `tools/merge_mixamo.py` merges the character + every FBX in `assets/models/mixamo_src/` into `assets/models/footballer.glb`; then run Godot `--headless --import`.
- Provenance/licenses in `ASSET_CREDITS.md`. Full design in `docs/superpowers/specs/2026-07-08-3d-assets-pipeline-design.md`.

## Goal net
- Volumetric box goals (front+back frame) with a procedural Verlet cloth net that wobbles on a goal; ball settles in the net, 5s celebration, then reset. Design/plan in `docs/superpowers/{specs/2026-07-12-goal-net-physics-design.md,plans/2026-07-12-goal-net-physics.md}`.
- **Current GDExtension slice:** uses the original C++ `netsim` inside `GpfRuntimeNode` (`get_goal_net_positions`/`get_goal_net_edges`/`get_goal_net_layout`) and renders the deforming net as a lit textured triangle mesh (`GpfGoalNets`, `shaders/goal_net.gdshader`); see `docs/wiki/gdextension-port.md`. The GDScript `NetSim`/`GoalNet` below belong to the legacy runtime.
- Math is pure/headless-tested in `net_sim.gd` (`NetSim`, never reads constants); `goal_net.gd` (`GoalNet`) drives+renders it; ball-stop colliders + celebration flow live in `match_manager.gd:_setup_goals()`.
- Tuning: `FootballConstants` `NET_*` section — primary feel dial is `NET_STIFFNESS` (free↔rigid), then `NET_DAMPING`/`NET_SLACK`/`NET_SHAPE_RETURN`/`NET_CONSTRAINT_ITERATIONS`. Test: `tests/check_net_sim.gd`.

## Goalkeeper
- AI keeper in the Home goal (`match_manager._setup_keeper`): line-tracking, shot save (central catch / dive to a corner / tip over the bar), ball-in-hands, distribution. `keeper_ai.gd` drives it; **all geometry/timing math is pure functions in `keeper_logic.gd`** (`class_name KeeperLogic`, never reads `FootballConstants`, headless-tested).
- **Shot prediction is drag-aware** — `KeeperLogic.shot_intercept` integrates the ball's real drag + gravity (a naive `t=dz/vz` line over-estimated height and conceded on-target shots as "over the bar"). Central catches fire a `KEEPER_CATCH_LEAD`/`KEEPER_MISS_LEAD` before arrival (arms up in time) but only stick at the tight `KEEPER_REACH`. High central band (2.0–2.5m) is a per-shot coin-flip (`KEEPER_HIGH_CATCH_CHANCE`) catch-vs-tip.
- Ball in hands = `BallState.CAUGHT`, pinned to the **right-hand bone** (`PlayerVisual.get_hold_attachment`); a caught ball can't score.
- **Distribution: three variants, one wired at a time** (`_hold()`'s exit call selects) — overhand throw (**active**, arced, drag-compensated via `KeeperLogic.drag_horizontal_speed`), placing-ball→field-dribble→field-pass, and low roll / drop-kick. The rest are kept as building blocks for the real game AI.
- Two `ball_controller.gd` fixes it needed: **pending impulse applied at the start of `_integrate_forces`** (so a standstill shot isn't declared flight-ended on frame 1) and a **`KICK_GRACE_MSEC` self-collision exception** (so a point-blank strike isn't blocked by its own striker).
- Constants: `FootballConstants` `KEEPER_*`. Tests: `check_keeper_logic.gd`, `check_keeper_clear.gd`, `check_kick_grace.gd`. `DEBUG_DISABLE_OPPONENT`/`DEBUG_DISABLE_TEAMMATE` reverted to normal play; still on debug scaffolding: file logging, `[KEEPER]` prints — strip before merge.

## Penalty (Phase A)
- Press **P** to stage a penalty into the attacked goal. `scripts/match/penalty_controller.gd` (base, one penalty, `SETUP→AIM→STRIKE`, emits `struck`, `release_after_strike`) + pure math in `scripts/match/penalty_logic.gd` (`class_name PenaltyLogic`, never reads `FootballConstants`, headless-tested). Yellow world-space reticle on the goal plane (eases back to center when the stick is released); hold **kick** to charge power (ring = spread grows with power); `combo_modifier`+kick = chip. Direct = `aim + uniform sample in spread disc` (can miss). **Chip: power = landing distance** (short/in/over), horizontal drag-compensated via `KeeperLogic.drag_horizontal_speed`. Direct+chip only.
- Keeper dives **blind** into a 1-of-5 zone at contact (`keeper_ai.set_penalty_mode`/`begin_penalty_dive(zone, launch_vel)`). **Catchier (as-built):** on a **correct-side** guess the dive targets the ball's real drag-aware crossing point (`KeeperLogic.shot_intercept` on `launch_vel`, since `ball.linear_velocity` is still 0 that frame) with no `KEEPER_SAVE_ERROR` (`_begin_save(..., no_error=true)`), so a right guess reliably reaches even a corner; a **wrong side still misses**. CENTER stays central and resolves by the existing height reflex.
- **K (`keeper_dive_debug`) — penalty into OUR goal, human plays our keeper:** team_2 outfielder (`AIKickerIntent`) shoots at the team_1 goal (`+field_length`); human controls our keeper (`Role.KEEPER`, `HumanKeeperIntent` with `lat_sign = _into` so stick-right = screen-right for the `+Z` goal). `controlled_player` untouched; `_clear_box()` keeps **both** keepers (`role_gk`) in their goals.
- After the strike the ball goes **straight back to normal play**; a goal is a **Law-10 whole-ball check** (`GoalArea` `body_entered` only *arms* it → `match_manager._confirm_goal` polls until the ball's centre is `BALL_RADIUS` past the line, cancelling if the keeper catches/parries it back out) → confirmed goal ends in a kickoff. No RESOLVE/timeout in the base controller (that's the future shootout layer). `match_manager` gates input/AI/camera via `_penalty_active`.
- **Root-motion run-up (A1):** `penalty_kick_l/_r` kept out of `IN_PLACE_CLIPS`; `PlayerVisual.consume_root_motion()` returns per-frame advance in game meters (raw Hips track × `PEN_ROOT_SCALE`, calibrated by `tools/measure_penalty_runup.gd`); controller pre-places the kicker `PEN_RUNUP_DIST` back and drives the body along `_forward`. Re-run the measure tool if the clips are re-exported. **Gotcha:** `root_motion_track` is set only for the penalty clip inside `trigger()` (global broke `keeper_idle`/dive vertical) and cleared only **after** the return crossfade (`get_fading_from_node()` empty; clearing at `lock` slid the body backward into idle). Kick→idle return is a real crossfade, not `AT_END`.
- Constants: `FootballConstants` `PEN_*`. Tests: `check_penalty_logic.gd`, `check_penalty_flow.gd` (smoke). Phases B (save as keeper) / C (shootout) are spec-only. Interactive feel needs a human run. Spec/plan under `docs/superpowers/`.

## Locomotion
- Full design in `docs/superpowers/specs/2026-07-09-living-locomotion-design.md`; executed plan in `docs/superpowers/plans/2026-07-09-living-locomotion.md`.
- Tuning constants: `FootballConstants.LOCO_*` (top/sprint speed, accel, decel, turn rate, bank angle + smoothing, anti-slide fudge, animation-state speed thresholds).
- Out of scope for now (deliberately): foot IK, ragdoll/physics-blending, motion matching.

## Constraints
- No test framework/CI/lint — only manual headless validation + `tests/` CHECK scripts; rendered visuals need a human running the game
- **Hybrid art:** pitch/markings/goals/ball still procedural; **players are Mixamo models** (CC0/Mixamo-licensed assets only, per public-repo rules)
- Godot 4.7 only; `rendering_method=mobile`, fallback `gl_compatibility`

<!-- ai-playbook:begin principles 0.13.2 sha256:0ffb45f8d9f8 -->
## Принципы работы

За результат отвечает человек: он читает код, понимает его и защищает на ревью как свой. Полный
свод — https://code.91.team/91team/ai-playbook/src/branch/main/docs/core/principles.md

Четыре правила из [andrej-karpathy-skills](https://github.com/forrestchang/andrej-karpathy-skills):

- Думай до кода. Не додумывай за человека. Задача неясна — спроси. Решений несколько — назови их с
  компромиссами, а не выбирай молча. Видишь способ проще — скажи об этом.
- Сначала простота. Минимум кода, который решает задачу. Никаких абстракций ради одного вызова,
  настроек, которых не просили, и обработки невозможных случаев. Написал 200 строк там, где
  хватает 50, — перепиши.
- Точечные правки. Трогай только то, что нужно для задачи: не переформатируй соседний код, не чини
  попутно чужое, пиши в стиле окружающего кода. Убирай за собой импорты и функции, которые
  осиротели из-за твоих правок; чужой мёртвый код называй, но не удаляй. Проверка: каждая
  изменённая строка выводится из задачи.
- Работа до проверяемого критерия. До начала работы сформулируй, как проверишь готовность.
  «Добавить валидацию» — это «тесты на недопустимые значения написаны и проходят». Слабый критерий
  вроде «чтобы работало» заставляет переспрашивать, сильный позволяет дойти до конца самому.

Взятую задачу веди до критерия готовности, не спрашивая «продолжать?». Шаг, которому не нужен
человек, делай сам; развилку, которую пользователь не заметит, реши сам и назови в итоге работы.
Останавливайся и спрашивай, когда без человека дальше не пройти: цель неясна, решение меняет то,
что заметит пользователь, спека расходится с кодом. Остановись и перед тем, что трудно откатить:
удалением файлов и веток, force push, правкой вне репозитория.

Каждая задача начинается в свежей сессии: в длинной сессии теряется начало разговора. Знание о
проекте живёт в репозитории, а не в памяти агента.

Секреты не читай и не выводи: `.env`, ключи подписи, токены и пароли. Чтение таких файлов
запрещено в настройках агента в проекте, но запрет ловит не каждую команду. Не обходи его
скриптом или другой формой команды: если секрет нужен для задачи, скажи об этом человеку.
<!-- ai-playbook:end principles -->

<!-- ai-playbook:begin workflow 0.13.2 sha256:d43344585e8a -->
## Цепочка работы

Задача идёт от идеи до готового кода по семи звеньям. Полное описание —
https://code.91.team/91team/ai-playbook/src/branch/main/docs/core/workflow.md

| Звено | Команда | Результат |
|---|---|---|
| Допрос | `/grill-with-docs` | ADR и термины в репозитории |
| Спека | `/to-spec` | Issue со спекой |
| Аудит спеки | `/spec-audit #<спека>` | Замечания до реализации |
| Тикеты | `/to-tickets #<спека>` | Issues с зависимостями |
| Реализация | `/implement #<тикет>` или `/frontier #<спека>` | Код, тесты, коммиты в ветке задачи |
| Ревью | `code-review` внутри реализации, затем человек | Одобренные изменения |
| Отчёт | `/feature-report` | Текст для PM и заказчика |

Звенья набирает человек. Закончив звено, назови следующую команду из таблицы и дождись её. Сам в
следующее звено не переходи и не проходи его по памяти, без скилла: скилл несёт проверки, которые
в пересказе теряются.

Спека не нужна, если правка удовлетворяет всем четырём условиям:

- укладывается в одну сессию;
- затрагивает один модуль или фичу;
- не меняет публичный контракт, модель данных, навигацию и заметное пользователю поведение;
- формулируется одной фразой с проверяемым критерием готовности.

«Список заказов падает на пустом ответе; вместо падения — заглушка, тест на пустой список
проходит» — мелкая правка. «Добавить в список заказов фильтр по дате» — нет: появляется новое
поведение, которое заметит пользователь.

Мелкая правка идёт сразу в реализацию: ветка, код, тест, `code-review`, коммит. Тест обязателен и
здесь, кроме исключений из раздела «Тесты». Если по ходу работы правка перестала подходить под
условия — остановись и предложи `/to-spec`.

### Ветка и PR

Основная ветка — ветка по умолчанию на сервере, обычно `main` или `master`. Её называет
`git symbolic-ref refs/remotes/origin/HEAD`, а если ссылки нет — `git remote show origin`. Всё, что
меняет репозиторий, по умолчанию коммитится в ветку задачи, а не в основную. Если человек попросил,
коммить и пушь прямо в основную ветку. У каждой задачи своя ветка от свежей основной, имя — по
конвенции из раздела «Конвенции». Перед реализацией, если текущая ветка — основная или ветка другой
задачи, переключись на свежую основную и создай ветку этой задачи. Незакоммиченные изменения,
которые не относятся к задаче, сначала покажи человеку.

Если у тикета есть открытые блокирующие тикеты, скажи об этом до начала работы: блокирующий тикет
закрыт, только когда его работа влита в основную ветку.

Закончив реализацию и `code-review`, остановись на коммитах в ветке задачи: не пушь ветку и не
открывай PR, пока человек не попросил. Скажи, в какой ветке лежит работа. Попросили PR — запушь
ветку и открой PR в основную ветку. В описании: что сделано, как проверено, `Closes #<тикет>`, а
если теста нет — почему. Если остальные тикеты спеки уже закрыты, добавь `Closes #<спека>`. Правки
по замечаниям к PR делаются в его ветке. Мержит человек.

Звенья до кода тоже оставляют файлы: допрос — ADR и глоссарий, аудит — отчёт в `docs/reports/`,
сессии — записи в `log.md`. Закончив `/to-tickets`, закоммить их в ветку
`docs/<номер спеки>-<тема>` и скажи человеку влить её в основную до реализации (PR — если он хочет):
иначе исполнитель тикетов не увидит решений допроса.

`/frontier` ведёт ветку сам: вся пачка тикетов идёт в одну ветку, а PR на неё открывается только
по просьбе. Исполнитель тикета внутри `/frontier` работает там, куда его поставил координатор:
веток не создаёт, не пушит и PR не открывает.
<!-- ai-playbook:end workflow -->

### Задачи проекта

Трекер задач — локальный markdown в `.scratch/` (GitHub Issues не используются): правила,
формат тикетов и операции wayfinder описаны в `docs/agents/issue-tracker.md`, роли триажа — в
`docs/agents/triage-labels.md`.

<!-- ai-playbook:begin testing 0.13.2 sha256:e4c8ced45cfa -->
## Тесты

Каждое изменение поведения сопровождается тестом, который без этого изменения падает. Правила —
https://code.91.team/91team/ai-playbook/src/branch/main/docs/core/testing.md

Тест проверяет то, что изменилось: если откатить изменение, а тест остаётся зелёным, он ничего не
проверяет. Баг чинится в два шага — сначала падающий тест, воспроизводящий баг, потом фикс.

Логику, состояние и работу с данными проверяют unit-тесты, поведение экрана — компонентные тесты.
Тесты со сравнением скриншотов пишутся только там, где вёрстка критична. Сквозные сценарии
проверяются вручную.

Без теста можно менять вёрстку без логики, тексты, ресурсы и конфиги. В этом случае напиши в сообщении
коммита, что теста нет и почему.

Существующие тесты не удаляй, не пропускай и не ослабляй без согласия человека. Если тест мешает
изменению — остановись и объясни, что не так: возможно, он защищает поведение, которое менять
нельзя.
<!-- ai-playbook:end testing -->

<!-- ai-playbook:begin docs 0.13.2 sha256:fcde7f41681c -->
## Где живёт знание о проекте

Всё, что нужно знать о проекте, лежит в репозитории: этот файл, вики, `log.md`, Issues. Устройство
слоёв — https://code.91.team/91team/ai-playbook/src/branch/main/docs/core/knowledge.md

- `docs/wiki/` — как проект устроен сейчас: страница на подсистему, константы, открытые вопросы.
  Страницы ссылаются друг на друга как `[[имя-страницы]]` и перечислены в `docs/wiki/index.md`.
  Устаревшее описание переписывается, а не дополняется новым рядом.
- `log.md` — хронология, записи только дописываются в конец:
  `## [ГГГГ-ММ-ДД] тип | описание` и одно-три предложения подробностей. Типы — в шапке файла.
- `docs/adr/` — почему принято труднообратимое решение и чем за него заплатили.
- `docs/reports/` — датированные снимки: отчёты, handoff. Не редактируются.

Начиная задачу или отвечая на вопрос о проекте, сначала найди в `docs/wiki/index.md` страницы
затронутой подсистемы и прочитай их, потом иди в код. Вики не отвечает на вопрос — скажи об этом
и иди в код, а не додумывай ответ по соседним страницам. Ошибка, и первая гипотеза не
подтвердилась — поищи симптом по вики и `log.md`: возможно, его уже разбирали.

Закончив задачу: перепиши страницы вики для затронутых подсистем; обнови константы, если поменялся
порог или имя; убери из открытых вопросов то, что перестало быть вопросом (закрытый пункт
удаляется, а не помечается сделанным); если в проекте есть страница глоссария, внеси туда новый
термин. Новая страница вики — строка в `docs/wiki/index.md` и ссылка на неё хотя бы с одной
существующей страницы. Имя файла новой страницы — латиницей, из имени в коде; заголовок внутри —
по-русски.

Появился отчёт в `docs/reports/` — аудит, исследование, разбор инцидента: перенеси его выводы на
страницы вики, которых он касается, то, что осталось непроверенным, — в открытые вопросы, а в
`log.md` допиши запись `docs` со ссылкой на отчёт. Сам отчёт не правится. Handoff сюда не
относится: он нужен только следующей сессии.

Доверяй вики больше, чем этому файлу и датированным отчётам, а коду — больше, чем всем троим.
Этот порядок решает расхождения и не требует сверять с кодом каждую прочитанную страницу.
Расхождение документации с кодом — находка: почини страницу тем же изменением.

Завершая сессию: незакрытая работа — в Issue или комментарий к тикету; неподтверждённое знание — в
открытые вопросы; итог — запись `session` в `log.md`. Если работа оборвалась на середине, положи
handoff в `docs/reports/`: он одноразовый и устаревает сразу после того, как следующая сессия им
воспользовалась.
<!-- ai-playbook:end docs -->

### Документация проекта

Неизменяемые первоисточники на дату задачи: `docs/superpowers/specs/` и `docs/superpowers/plans/`
(их не редактируют, как и `docs/reports/`). Архивные рабочие тикеты лежат в `.scratch/`.

<!-- ai-playbook:begin docs-style 0.13.2 sha256:1475f677c402 -->
## Документация

Пиши по стайлгайду: https://code.91.team/91team/ai-playbook/src/branch/main/docs/core/documentation-style.md

- У текста есть конкретный читатель. Одна тема — одна страница.
- Первая фраза раздела отвечает на главный вопрос.
- Факт подкреплён ссылкой на место проверки: файл, команду, Issue, PR.
- Пример вместо абстракции.
- Без вступлений и резюме, оценочных слов («мощный», «гибкий»), «Важно!», жирного и эмодзи через
  строчку, общих «лучших практик», канцелярита.
- Списки — для однородных пунктов, таблицы — для объектов с одинаковыми свойствами, остальное —
  абзацами.
- Перед сдачей сократи текст вдвое. Человек вычитывает документ перед мержем.
<!-- ai-playbook:end docs-style -->

<!-- ai-playbook:begin conventions 0.13.2 sha256:1cbb56a80297 -->
## Конвенции

Язык, коммиты и авторство одинаковы во всех проектах 91team —
https://code.91.team/91team/ai-playbook/src/branch/main/docs/core/conventions.md

По-русски: общение, вики, спеки, Issues, отчёты, комментарии в коде и текст коммита после
префикса. По-английски: идентификаторы, имена веток, префиксы коммитов и термины в том виде, в
каком они стоят в коде — если в коде `OrderRepository`, в тексте тоже `OrderRepository`, а не
«репозиторий заказов». Имена файлов вики — латиницей, заголовок внутри — по-русски.

Сообщение коммита — по [Conventional Commits](https://www.conventionalcommits.org/ru/v1.0.0/):
английский префикс, после него русский текст.

```
feat: фильтр заказов по дате
fix: заглушка вместо падения на пустом списке заказов
```

Автор коммита — человек, который отвечает за изменение. Агент не указывается соавтором: ни
трейлером `Co-Authored-By`, ни подписью о том, что текст сгенерирован, ни в коммите, ни в описании
PR.

Ветка задачи называется `<префикс коммита>/<номер Issue>-<тема латиницей>`: `feat/43-date-filter`,
`fix/57-empty-orders`. Работа без Issue — без номера: `fix/empty-orders-crash`. Заголовок PR — как
сообщение коммита: `feat: фильтр заказов по дате`.

По умолчанию работа остаётся коммитами в ветке задачи: ветку не пушь и PR не открывай. PR открывай,
когда человек попросил, мержит человек. Прямо в основную ветку, `main` или `master`, коммить и пушь,
когда человек об этом попросил.
<!-- ai-playbook:end conventions -->
