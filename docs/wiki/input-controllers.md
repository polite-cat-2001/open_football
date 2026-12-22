# Ввод и контроллеры

**Статус на 2026-11-04:** экраны выбора стороны/устройства (`SideSelectPage`,
`GameplayFootball-of_port/src/menu/sideselect.cpp`) и выбора команд (`TeamSelectPage`) переведены
на дизайн-систему и вынесены в общие `SideSelectView`/`TeamSelectView`; локальные
`controller_select`/`team_select` и сетевые `network_sides`/`network_lobby` — только адаптеры.
Сетевые меню (`network_menu`/`network_host`/`network_join`), общий OSK и Back-голосование —
тоже дизайн-система; см. [[ui-design-system]]. Матч получает настройку контроллеров и сырые
оси/кнопки выбранного устройства; ввод идёт в `HumanGamer` C++, а не в общее клавиатурное
состояние.

## Оболочка (Godot)

- `scenes/ui/side_select_view.tscn` / `scripts/ui/side_select_view.gd` (`SideSelectView`) —
  общий визуал/раскладка/ввод: шапка `SIDE SELECT` 56 px, body 691.2 px с градиентом,
  вертикальные `HOME`/`AWAY`, трек устройств 112×112 с edge inset 260 px и tween 340 мс
  (крупнее и с меньшим ходом, чем в прототипе), ready-бейдж на устройстве. В карьерном режиме
  поддерживает опцию `options["teams"]` и идемпотентный метод `set_teams(teams)` (герб 44×44,
  название клуба и чип `YOUR CLUB` в колонках `HOME`/`AWAY` без изменения геометрии трека
  устройств). Тема — только на корне экранов, не глобально.
- `scenes/controller_select.tscn` / `scripts/ui/controller_select.gd` — локальный адаптер:
  `InputSetup.available_devices()` + `ShellState.controllers`, одинокий keyboard стартует home,
  несколько устройств — в центре, ready требуется от каждой не-центральной строки. Управление:
  `Left/Right` двигает строку **своего** устройства, `Enter`/`A` — ready, `Esc`/`B` — снять
  ready/выйти. Ready на центральной (spectator) строке запрещён с подсказкой
  «Choose a side first». **Hot-plug:** адаптер слушает `Input.joy_connection_changed` и
  пересобирает строки через `_sync_participants()` — новый геймпад появляется в центре,
  отключённый исчезает, существующие строки сохраняют side/ready, тона переиндексируются.
  Порядок строк сверху вниз — **порядок подключения**: клавиатура всегда первая, новый геймпад
  добавляется в конец, а не по номеру device id; при отключении оставшиеся сохраняют порядок.
- `scenes/network_menu.tscn` / `scripts/ui/network_menu.gd` — меню сети на дизайн-системе: две
  wide-плитки Host/Join, `PLAY > NETWORK`, без Back-кнопки (`Esc/B` в главное меню), мышь
  работает. `scenes/network_host.tscn` и `scenes/network_join.tscn` — отдельные формы:
  `UiFormRow` + `UiOnScreenKeyboard`, inline-ошибки, `Enter/A` на поле открывает OSK, `Up/Down`
  ходит по строкам, `Esc/B` — Back/отмена подключения. Значения Host/Join хранит
  `NetworkSettings` (`user://network.cfg`). Ввод — `UiNav`; OSK и диалог Back модальны
  (`event_was_modal()` не даёт тому же Esc/Enter сработать как Back/повторное открытие).
- `scenes/network_sides.tscn` / `scripts/ui/network_sides.gd` — сетевой адаптер: снапшот лобби
  (имена, YOU, ready, device), `resume_mode` поверх замороженного матча (не выходит из сессии),
  host-authoritative commit, resume-голосование, disconnect/join статусы. Действия идут в
  `NET_SHELL`, а не в `ShellState`. Back из teams/kit — общий `NetworkBackVote`: голос
  `hubvote`, второй пир получает диалог `LEAVE TOO / STAY`; Back из хаба остаётся локальным
  (в kit), а Back из sides — локальный выход из сессии без голосования. В C++
  `e_NetHubVote` расширен `BackToSides`/`LeaveSession`.
- `scenes/ui/team_select_view.tscn` / `scripts/ui/team_select_view.gd` — общий экран выбора
  команд: две карточки HOME/AWAY, блоки Country/Team/Competition, фокус, ready, статус и легенда.
  Локальный `team_select` и сетевой `network_lobby` — тонкие адаптеры. `Up/Down` — блок,
  `Left/Right` — значение, `A/Enter` — ready, `B/Esc` — снять ready/назад. В 1P активна одна
  панель (вторая видна приглушённой), в 2P каждое устройство правит свою (`moved_gamepad`),
  в сети — только свои chooser-слоты; если оба слота у одного игрока, `Tab` переключает панель.
  Мышь инертна; `V` (состав) с этого экрана убран.
- Ввод экрана — только через `UiNav` (autoload): направления/подтверждение/отмена и автоповтор
  для клавиатуры и геймпада. `UiNav.last_device_id()`/`last_input_gamepad()` позволяют отличить
  клавиатуру от конкретного геймпада в 2P. Мышь на этом экране **инертна** — кликов ready/back
  и фокуса нет (решение владельца, отступление от исходного ТЗ).
- Иконки — белые SVG `assets/ui/icons/{keyboard,gamepad}.svg`, тонируются по номеру участника
  (`UiTokens.SIDE_TONES`: blue/magenta/orange/green); старые PNG `assets/ui/controller/*` и
  Alegreya на этом экране больше не используются.
- Поток Quick Match: **Quick Match → Controller Select → Team Select → Kit Select → Match Hub**.
  Controller Select в Quick Match всегда ведёт в Team Select: выбранная ранее пара
  восстанавливается на экране команд, но не пропускает его.
- Поток карьерного 3D-матча (при непустом `CareerSession.pending_match` или `lobby["career_mode"]`):
  - **Локальный (`mode == "local"`):** `CareerHub (PLAY → LOCAL MATCH) → Controller Select → Kit Select → Match Hub → GpfSlice` (экран `Team Select` пропускается; `Back` из `Kit Select` ведёт в `Controller Select`, `Back`/`Exit` в `Controller Select`/`Match Hub` очищают `pending_match` и возвращают в `CareerHub`). `SettingsSideSelect` также передаёт `options["teams"]` в `SideSelectView`.
  - **Сетевой (`mode == "online_host"` / клиент через обычный `Network → Join`):** `CareerHub (PLAY → PLAY ONLINE) → Network Host → Network Sides → Network Kit Select → Network Match Hub → GpfSlice` (экран `network_lobby` пропускается; `network_sides` идемпотентно вызывает `view.set_teams()` в `_poll_lobby()`/`_poll_resume()`, условно синхронизирует `ShellState` без сброса китов при `Back`; `NetworkBackVote` в `network_kit_select`/`network_match_hub` использует `VOTE_BACK_TO_SIDES` со статусом `"GOING BACK TO SIDE SELECT..."`; `rejoin` и старт клиента строят пакет из `CareerPayloadCodec.decode_package` без SQLite).
- `scenes/kit_select.tscn` / `scripts/ui/kit_select.gd` — локальный адаптер общего
  `KitSelectView`: 1P по очереди выбирает home и away, 2P — каждое устройство свою; `Left/Right`
  — комплект, `A/Enter` — ready, `B/Esc` — снять/назад. Сетевой адаптер —
  `scenes/network_kit_select.tscn`: каждый пир локально правит обе формы как в 1P
  (home → away), киты не синхронизируются; после ready открывается `network_match_hub`
  (та же фаза 2).
- `scenes/prematch.tscn` / `scenes/network_match_hub.tscn` — общий `MatchHubView`: Left/Right и
  Tab/LB-RB листают command-ячейки, A/Enter активирует, B/Esc — назад/закрывает оверлей.
  `TEAM MANAGEMENT` открывает `GpfGamePlan` (стрелки/D-pad, A/Enter — выбрать, B/Esc —
  отмена/READY, Q/E или LB/RB — вкладки, Y — details; `X`/`Start`/`Tab` не используются);
  `MATCH OPTIONS` — Up/Down строка, Left/Right значение; `EXIT` — выход в главное меню
  (в сети с закрытием LAN-сессии).
  В 1P Start сразу собирает пакет; в local 2P Start начинает матч с одного нажатия (общее
  подтверждение — READY-оверлей плана). В сети оба пира жмут Start (`hubvote`, n/2), вход в
  подменю снимает свой голос, host стартует при 2/2; host правит options и стартует,
  client ждёт `MatchSetup`; мышь работает (hover/click/слайдеры).
- `scripts/data/input_setup.gd` (`InputSetup`) — перечисление устройств
  (`Input.get_connected_joypads()` + клавиатура), нормализация выбора и перевод в setup для C++.
  `apply_to_runtime()` возвращает `{setup, slots}`, где `slots` — карта
  `godot_device_id -> cpp_slot`.
- `ShellState.controllers` — подтверждённые участники:
  `{side: "home"|"away", kind: "keyboard"|"gamepad", device: int, name: String}`.
  `controllers_configured` отличает пользовательский выбор от fallback по умолчанию. Сейчас
  экран поддерживает несколько устройств (задел под 2P), но матчевая презентация/HUD ещё 1P.
- `scripts/match/gpf_slice.gd` — `_configure_input()` регистрирует геймпады в C++ и передаёт setup
  **до** `restart_match_async()`; хранит `input_slots` и маршрутизирует `InputEventJoypadButton` /
  `InputEventJoypadMotion` в `set_gamepad_button` / `set_gamepad_axis`. В открытых меню (повтор,
  перерыв, конец серии, меню исполнителя) A/Start/B/D-pad транслируются в Enter/Esc/стрелки, а
  Back/Select — в Tab. Вне меню Back открывает меню исполнителя.

## C++ (GDExtension-мост)

- `GpfRuntimeNode::register_gamepad(godot_device_id)` — создаёт extension-owned SDL virtual
  joystick и возвращает его id (`-1` при ошибке). Идемпотентен по id устройства.
- `set_controller_setup([{side: -1|1, kind, slot}])` — сохраняет setup; `start_match()` строит
  `SideSelection` и кладёт его в `MenuTask`. `apply_controller_setup()` переприменяет его перед
  каждым тиком, поэтому очистка меню и hot-plug не снимают `HumanGamer`.
- `set_gamepad_button(slot, button, pressed)` / `set_gamepad_axis(slot, axis, value)` — `slot` здесь
  id виртуального джойстика; сырые индексы Godot `JoyButton`/`JoyAxis` совпадают с семантическими
  SDL3, поэтому в `UserEventManager::InputSDLEvent` уходит synthetic `SDL_EVENT_GAMEPAD_*`.
- GameplayFootball (`of_port`) не меняется: виртуальный джойстик попадает в штатный
  `RefreshGamepads`, для него создаётся обычный `HIDGamepad`, и `HumanController` читает ввод через
  `IHIDevice`, как у физического геймпада.
- `get_human_player_id()` / `select_player()` ищут по обеим командам: человек может играть за away.
- Раскладка геймпада по умолчанию (PES-подобная): A — короткий пас, B — высокий, X — удар,
  Y — длинный, LB — смена игрока, L2 — special, RB — спринт, R2 — дриблинг, Select — меню
  исполнителя, Start — подтверждение в меню. Клавиатура — стрелки/WASD/E/C/Q.

## Проверка

- `tests/check_controller_select_ui.gd` (headless): реальный экран через `UiNav`; клавиатура в
  списке, `Left/Right` двигает home → centre → away, центр нельзя подтвердить, `Enter` на away
  коммитит setup в `ShellState` и открывает выбор команд. `check_controller_select_flow.gd`
  отдельно проверяет, что уже выбранная пара не пропускает Team Select. Проверяются геометрия 56/691.2/84/104,
  позиции 104/698/1292, тон по индексу и hot-plug: добавление/удаление строки геймпада, старт
  в центре и переиндексация тона.
- `tests/check_side_select_view.gd` (headless): общий view с фикстурой 2P — куи, ready-бейдж,
  tween 340 мс, сигналы `UiNav`, resume-оверлей, имена сети и scale 2/3 на 1280×720.
- `tests/check_team_select_view.gd` (headless): общий TeamSelectView — геометрия карточек/блоков,
  фокус и cues, ready, idle-панель, клавиатура и `moved_gamepad`, `Tab` между слотами, error/retry,
  scale 2/3.
- `tests/check_team_select_ui.gd` (headless): локальный экран — lazy-каталог, ready home → CPU away,
  ready away → прематч, ошибка базы и повторная загрузка.
- `tests/check_gpf_input.gd` (headless): клавиатура на home и виртуальный геймпад на away;
  setup доходит до C++, `HumanGamer` привязан к нужному устройству и стороне, управляемый игрок
  реально смещается от ввода (`get_player_pose().pos`).
- `tests/check_prematch_ui.gd` — setup из `ShellState` доходит до runtime, геймер садится на выбранную
  сторону. `check_prematch_vote` — 2P-голосование Start, `check_match_hub_view` — UiNav/мышь и
  command-ячейки хаба. `check_gpf_game_shell` и `check_gpf_net_ui` проходят через
  controller/network sides.
- **Ручная проверка геймпада** (нужна один раз на железе): подключить геймпад → **Quick Match** →
  на экране выбора стороны выбрать HOME/AWAY (стик/D-pad), **A** — ready. Проверить кикофф,
  перерыв (`Start`/`A`) и меню исполнителя (`Back`).
