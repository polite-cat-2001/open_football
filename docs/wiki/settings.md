# Система настроек

Порт `src/menu/settings.cpp` из GameplayFootball на дизайн-систему оболочки.
Один экран (`SettingsScreen`) используется в главном меню, в паузе матча и в
предматчевом хабе: в меню каждая из 6 плиток категорий сразу открывает свою страницу
(7-я плитка `LANGUAGE` с флагом открывает `LanguagePickerView` поверх меню, см. [[localization]]),
в хабе пункт **SYSTEM SETTINGS** (бывший MATCH OPTIONS) открывает `SettingsScreen` поверх хаба,
в паузе — пункт **SETTINGS**.

Файлы: `scenes/ui/settings_screen.tscn` + `scripts/ui/settings_screen.gd`,
хранилище и мост — `scripts/data/settings_store.gd`.

## Плитки

Сетка 4×2 (как остальные bento-экраны), внутри — страница со списком строк и
хлебными крошками:

| Плитка | Содержимое |
|---|---|
| GAMEPLAY | переключатель `GAME PACE` (`REALISTIC` / `ARCADE`, по умолчанию `REALISTIC`, ключ `gameplay_pace` в C++ — без `sim_time_scale`, влияет на вес/скорость полевых, темп дриблинга/пасов/прессинга ИИ и расход выносливости; вратари, удары и кручёные не трогаются) + 13 слайдеров 0..1: short/through/high pass direction+power, shot direction, curl spin (0..200) и aim (0..0.25 рад), agility, acceleration, 8-way quantization, goalkeeper skill |
| CONTROLS | KEYBOARD (16 биндингов) и GAMEPADS → button mapping (14 кнопок) / function setup (switch, special, sprint, dribble; on the ball; off the ball) |
| GRAPHICS | список разрешений в вариантах windowed/fullscreen, применяется сразу через `DisplayServer` |
| AUDIO | master volume через `AudioServer` (шина Master — управляет и музыкой, и UI-кликами, и звуками матча через `GodotAudioRenderer`; в C++ `audio_volume` держится на `1.0`, чтобы не масштабировать дважды) и music volume (offset `volume_db` плеера `UiMusic`, см. [[music]]) |
| CAMERA | zoom/height/fov/horizontal angle, живьём через `Match::SetCameraParams`; в паузе локального матча превью обновляется сразу. В сети камера по умолчанию идёт из снапшота хоста; как только клиент двигает свои настройки, `SetRemoteCameraOverride(true)` заставляет его считать камеру локально из синхронизированных позиций (как оригинальный `CameraPage::UpdateCamera`) |
| MATCH OPTIONS | difficulty + match length (список 5/7/10/12/15 минут реального матча, влево/вправо); в главном меню это сохранённые дефолты, в прематч-хабе — копия на один матч, в карьере — per-save настройки `career.data["settings"]`, в паузе read-only («applies to the next match») |
| SIDE SELECTION / AUTOSAVE | в локальном хабе — оверлей поверх настроек; в локальном матче настройки гаснут, side select открывается вместо них (без затемнения матча) и возвращает настройки при закрытии; commit вызывает `refresh_human_controllers`; в сети — mirrored side select, в сетевом хабе плитка выключена (навигация `_move_tiles()` пропускает отключённый слот). В карьерном режиме (`"career": true`, вызывается из `SEASON › SETTINGS`) слот `_tiles[6]` перенастраивается на мгновенный тумблер **`AUTOSAVE`** (`ON` / `OFF`, подпись `SAVE EVERY DAY` / `MANUAL SAVE ONLY`, сигнал `autosave_toggled`, без подстраницы) |
| LANGUAGE | 8-я плитка (`wide=false`, всегда активна во всех контекстах, включая паузу матча, сетевой хаб и карьеру): флаг текущей локали `114×76` + нативное название языка; открывает оверлей `LanguagePickerView` (`CanvasLayer layer=9`, см. [[localization]]) и обновляет интерфейс вживую без перезапуска |

Слайдерные страницы (Gameplay/Camera/Audio/Options) — одна колонка с
прокруткой (фокус подтягивает строку, колесо мыши листает, справа индикатор).
Клавиша `select`/`start` намеренно не переназначаются: Tab владеет меню
исполнителя стандарта, Enter — подтверждение в оболочке.

## Главное меню

Вкладка SETTINGS показывает 7 плиток в сетке 4×2 (`wide=false`, 8-й слот свободен под будущий
`DATAPACKS`): GAMEPLAY, CONTROLS, GRAPHICS, AUDIO, CAMERA, MATCH OPTIONS и `LANGUAGE` (с флагом
текущей локали). SIDE SELECTION исключён — он относится к конкретному
матчу. Плитки 1–6 вызывают `SettingsScreen.open(context, page)` и сразу
открывают страницу; `LANGUAGE` открывает оверлей `LanguagePickerView` поверх меню.
Контекст `close_on_cancel` заставляет Esc закрыть весь
экран, а не уйти в сетку категорий. На время открытия `SettingsScreen` добавляет
на корень текущей сцены полноэкранный `WindowScrim` (не внутрь 1920×1080
Design, альфа 0.55 — легче design-scrim 0.78), поэтому затемнение покрывает и
letterbox-поля; сам экран настроек
рисуется поверх него (`z_index=100`). В хабе/сетевом хабе работает тот же путь;
в паузе матча уже есть свой полноэкранный `Scrim`, поэтому там design-scrim
настроек выключен. MATCH OPTIONS из меню — сохранённые
дефолты (`[match]`), прематч копирует их в `ShellState.match_options`; правки
в хабе живут только в этой копии и не меняют сохранённый дефолт.

## Хранение

`SettingsStore` пишет `user://settings.cfg` (`ConfigFile`), секции
`general` (`language` — пишется только если задан, пустой ключ не создаётся),
`gameplay`, `camera`, `audio` (`volume`, `music_volume`), `match`
(`difficulty`, `duration`), `graphics`, `keyboard`, `gamepad`.
Файл читается лениво и сохраняется при закрытии экрана. Значения по умолчанию —
из `gamedefines.hpp`; music volume `0.4`.

## Применение

- **GAMEPLAY/CAMERA** — мост `GpfRuntimeNode.set_gameplay_settings` /
  `set_camera_settings` пишет ключи `gameplay_*` / `camera_*` в
  `GetConfiguration()`; C++ читает assists на каждый пас/удар, agility/acceleration
  — каждый `HumanoidBase::Process`, камеру — через `SetCameraParams` (живой матч).
- **GAMEPADS** — `set_gamepad_settings` раскладывает mapping на все
  `HIDGamepad` (сырые SDL-кнопки, которые шлёт слайс). Кодировка:
  `>= 0` кнопка, `-(2*axis+1)`/`-(2*axis+2)` — отрицательная/положительная полуось.
- **KEYBOARD** — слайс больше не держит `BUTTONS`: `gpf_slice._handle_key` берёт
  функции из `SettingsStore.functions_for_key(keycode)`.
- **GRAPHICS/AUDIO** — Godot-окно и мастер-шина; применяются на главном меню и
  сразу при изменении. Music volume — отдельный offset на плеере `UiMusic`, без
  отдельной шины; 0% глушит музыку, системные звуки остаются.
- Настройки применяются к рантайму после регистрации геймпадов и до
  `restart_match_async()` (`gpf_slice._ready` / `_start_fresh_match`; headless — синхронный
  `restart_match()`).

## Смена сторон

`SettingsSideSelect` пишет выбранные стороны в `ShellState.controllers` и шлёт
`controllers_changed`; прематч обновляет состояние хаба. При открытии
**Team Management** план пересобирается с актуальными human-командами
(`prematch._on_game_plan_requested`), иначе редактировалась бы прежняя команда.

В матче источник истины — C++: `gpf_slice._human_teams()` и `_pause_team()`
читают `runtime.get_controller_setup()`, а не `ShellState` (после сетевого
mirrored side select он устаревает). Поэтому план из паузы и карточка состава в
паузе открываются на новой стороне.

В локальном матче Side Selection больше не выключен: пауза открывает тот же
`SettingsSideSelect` поверх настроек, commit пишет `ShellState` и зовёт
`runtime.refresh_human_controllers()` (C++ `Match::UpdateControllerSetup`), так
что управление переезжает на выбранную команду, а освобождённую сторону
забирает AI. Сетевые стороны по-прежнему меняет host через mirrored lobby.

## Тесты

- `tests/check_settings_screen.gd` — плитки, одна колонка со скроллом, ремап
  клавиши, персист и масштабирование curl-значений для C++; прямой `open(page)`,
  два слайдера AUDIO и дефолты MATCH OPTIONS.
- `tests/check_ui_music.gd` — `MusicOrder` (шафл без повтора на шве), имя трека
  из файла, автолоад и пилюля.
- `tests/check_main_menu_layout.gd` — 7 плиток настроек (включая `LANGUAGE` с флагом в 4×2),
  прямой переход на страницу и возврат фокуса по B/Esc.
- `tests/check_localization_core.gd`, `tests/check_language_picker.gd`,
  `tests/check_live_locale_switch.gd` — реестр 18 языков, `LanguagePickerView` (first-run +
  overlay), 8-я плитка `LANGUAGE` в `SettingsScreen` и живое переключение языка.
- `tests/check_settings_animation.gd` — окно (не headless): fade/scale хаба,
  подстраниц настроек и оверлея Side Selection при открытии/закрытии.
- `tests/check_gpf_pause.gd` — вход/выход из настроек в паузе.
- `tests/check_gpf_camera_pause.gd` — смена camera setup на паузе сразу двигает
  презентационную камеру (кадр не замирает до resume).
- `tests/check_match_hub_view.gd`, `tests/check_prematch_ui.gd`,
  `tests/check_gpf_net_ui.gd` — плитка SYSTEM SETTINGS, MATCH OPTIONS и SIDE SELECTION.
- `tests/check_career_settings.gd` — режим `"career": true`, тумблер `AUTOSAVE` в `_tiles[6]`,
  per-save `MATCH OPTIONS` и модалка `UNSAVED CHANGES` при выходе из карьеры.
