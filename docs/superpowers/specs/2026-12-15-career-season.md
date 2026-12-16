# Career Season Tab (Календарь, Другие лиги, Статистика, Встречи, Настройки) — v1

Status: ready for implementation (audit passed), 2026-12-15.  
Зависимости: `scripts/career/career.gd`, `scripts/career/career_factory.gd`, `scripts/career/career_season.gd`, `scripts/career/career_advance.gd`, `scripts/career/career_match.gd`, `scripts/career/career_brackets.gd`, `scripts/career/career_condition.gd`, `scripts/career/career_world.gd`, `scripts/career/career_pyramids.gd`, `scripts/career/career_squad.gd`, `scripts/career/career_transfer_contracts.gd`, `scripts/career/career_intro.gd`, `scripts/career/career_finances.gd`, `scripts/career/career_board.gd`, `scripts/career/career_summary.gd`, `scripts/career/career_jobs.gd`, `scripts/ui/career_hub.gd`, `scripts/ui/career_hub_model.gd`, `scripts/ui/career_hub_table_tile.gd`, `scripts/ui/career_transfers_view.gd`, `scripts/ui/career_tournament_view.gd`, `scripts/ui/career_tournament_model.gd`, `scripts/ui/career_player_actions.gd`, `scripts/ui/settings_screen.gd`, `scripts/data/settings_store.gd`, `scripts/ui/ui_modal.gd`, `scripts/ui/ui_tokens.gd`.  
Связанные спеки: `docs/superpowers/specs/2026-12-15-career-office.md`, `docs/superpowers/specs/2026-12-14-career-inbox.md`, `docs/superpowers/specs/2026-11-20-career-season-formats.md`, `docs/superpowers/specs/2026-11-20-career-competitions.md`.

---

## 1. Проблема и цель

Сейчас в хабе карьеры нет единого раздела сезона: игрок видит лишь 7-дневную полоску на `CENTRE` и оверлей таблицы/сетки своих турниров (`CareerTournamentView`). Невозможно посмотреть календарь клуба по месяцам, плавно перемотать календарь до произвольной будущей даты без постоянных остановок, просмотреть расписание/результаты туров и отчёты матчей, сравнить командную и индивидуальную статистику по турнирам, заглянуть в таблицы и статистику других лиг мира (с сохранением и межсезонными переходами) или открыть настройки карьеры и управлять автосохранением.

**Цель:** добавить в хаб карьеры вкладку **`SEASON`** (по структуре референса с переосмысленными сильными экранами в дизайн-системе OpenFootball — `UiTokens`, `BentoTile`, `UiTabBar`, `UiHintsBar`, `UiFocusGrid`, `UiModal`, английский UI), включающую:
1. **Помесячный календарь (`CALENDAR`)** с региональной адаптацией первого дня недели, отображением счетов прошедших матчей прямо на ячейках и **плавной пошаговой перемоткой на любую будущую дату текущего сезона без остановок** (с появлением счёта матча на ячейке дня в момент его прохождения).
2. **Персистентную ленивую симуляцию других лиг (`OTHER LEAGUES`)**, **межсезонные повышения/вылеты в чужих странах** и **генерацию матчевых событий/статистики игроков по всем турнирам мира** (с сохранением в сейве, инкрементальной досимуляцией и переиспользованием в конце сезона).
3. **Полноценные экраны `FIXTURES`, `TEAM STATS` и `PLAYER STATS`** (с отчётами матчей, сортировкой, фильтрами, переходом в `CareerPlayerActions` прямо из таблиц лидеров + оживлением `SCORERS` на `CENTRE`).
4. **Настройки карьеры (`SETTINGS`)** поверх хаба на базе общего `SettingsScreen` с per-save `MATCH OPTIONS` и мгновенной плиткой-тумблером **`AUTOSAVE` (`ON` / `OFF`)**.

---

## 2. Цели и границы (Scope / Non-Goals)

### Входит в v1
- **Вкладка `SEASON` в хабе:** добавляется в конец полосы вкладок (`CENTRE · SQUAD · TRANSFERS · OFFICE · SEASON`). Роутинг в `CareerHub` строится строго по `tab_id` (`"season"`), без жёсткой привязки к индексам и наличию/удалению `ACADEMY` (совместимость с параллельной веткой `OFFICE`).
- **6-плиточный лендинг `CareerSeasonView`:** `CALENDAR`, `OTHER LEAGUES`, `TEAM STATS`, `PLAYER STATS`, `FIXTURES`, `SETTINGS`.
- **Календарь `CareerCalendarView`:** помесячная сетка, адаптивный первый день недели (`MON`/`SUN`/`SAT`) по локали (`UiCalendarLocale`), маркеры трансферного окна, маркеры турниров и гербы соперников, счёт + W/D/L-цвет на прошедших матчах, правая карточка дня, отчёт прошлого матча по `Enter`, плавная пошаговая перемотка по 1 дню до любой будущей даты текущего сезона без остановок (с немедленным появлением счёта на ячейке дня, временными автозаменами, полной постматчевой интеграцией и итоговой сводкой `Simulation Summary`).
- **События AI-матчей (`CareerMatchEvents`):** лёгкая детерминированная генерация авторов голов, ассистов, карточек, выходов, минут, сухих матчей и пропущенных голов вратарей для всех AI-vs-AI матчей наших турниров и открываемых других лиг.
- **Персистентная симуляция других лиг и межсезонные пирамиды (`CareerWorldLeagues`):** все лиги базы (все тиры), ленивый расчёт до `career.date` при первом обращении, сохранение в сейве, инкрементальная досимуляция `(simulated_through, career.date]` с учётом AI-трансферов, переиспользование в `CareerWorld` / `CareerSeason.transition` / `next_season`, межсезонные повышения/вылеты по пирамидам чужих стран (`world_league_rosters` + ленивый catch-up), компактная архивация завершённых сезонов.
- **Экраны `FIXTURES`, `TEAM STATS`, `PLAYER STATS`, `OTHER LEAGUES`** и общая модалка **`CareerMatchReportModal`**.
- **Оживление `SCORERS` на `CENTRE`:** секция `SCORERS` на `CareerHubTableTile` показывает топ-6 бомбардиров нашей лиги с переключением с клавиатуры/геймпада.
- **`SETTINGS` в карьере:** `SettingsScreen` в карьерном контексте с 7 плитками (6 системных без `SIDE SELECTION` + 7-я плитка-тумблер `AUTOSAVE`), per-save хранение `MATCH OPTIONS` и `AUTOSAVE` в `career.data["settings"]`, модалка несохранённых изменений при выходе с `AUTOSAVE = OFF`.
- **Полная совместимость с `UNEMPLOYED`:** явно заданное поведение всех 6 разделов при `club_id == ""` (см. §11.1).
- **`SAVE_VERSION = 2`:** версия сейва не повышается; старые v2-сейвы лениво инициализируют новые ключи с дефолтами и нормализуют целые числа в `Career.from_save()`.

### Не входит в v1 (Non-Goals)
- Перемотка через календарь сразу через границу сезона в следующий сезон (при активном клубе смена сезона остаётся через `CENTRE` → `START NEW SEASON` / `Season Review`; в `UNEMPLOYED` — скользящее окно 12 месяцев через `CareerSeason.advance_unemployed`).
- Пресс-конференции, товарищеские предсезонные матчи и матчи сборных в календаре клуба (таких механик ещё нет в движке карьеры; в легенде календаря показываются только реально существующие типы событий).
- Полная 90-минутная симуляция с xG/ударами/владением для всех лиг мира (для AI-матчей генерируются только ключевые протокольные события: голы, ассисты, карточки, сухие матчи, пропущенные голы вратаря, выходы/минуты).
- Запуск 3D-матча из карьеры (`MATCH OPTIONS` сохраняются per-save и готовы к чтению при подключении 3D-матчей).
- Географическое распределение клубов между параллельными региональными группами чужих стран (как и в `docs/wiki/регламенты-и-пирамиды.md`, обмен на уровне с параллельными группами идёт сбалансированно по размеру групп без географии).

---

## 3. Ключевые решения и обоснование

- **Ежедневный атомарный `AUTOSAVE` при `AUTOSAVE = ON` (в том числе внутри перемотки `CALENDAR`):** пользователь явно запросил семантику «сейвится каждый день если включено, либо только ручной сейв если выключено». При шаге `DAY_TICK = 0.20 s` запись JSON (~0.3–1.0 МБ через `.tmp` → `.bak` → rename) занимает <15 мс и укладывается в паузу между шагами; батчить сейв до конца промотки нельзя, чтобы при вылете или ручной отмене прогресс каждого пройденного дня оставался сохранён.
- **Отдельный лёгкий `CareerMatchEvents` вместо запуска полного `CareerMatch.build_match_simulation` для AI-матчей:** `CareerMatch` строит полные 7-местные скамейки, симулирует травмы с перепланировкой замен и не адаптирован для 380+ матчей чужой лиги за один кадр. Отдельный детерминированный `CareerMatchEvents` генерирует только протокольные события (голы, ассисты, карточки, сухие матчи, `goals_conceded`, выходы/минуты) на порядок быстрее и компактнее, сохраняя реалистичное распределение по ролям и OVR.
- **Ленивая инкрементальная симуляция `world_leagues` + ленивый catch-up пирамид (`world_pyramid_rolled`) вместо ежедневного расчёта всех ~286 лиг:** симулировать ~100 000 матчей мира на каждый день промотки недопустимо по времени и размеру сейва. Ленивый расчёт при первом открытии лиги с сохранением `simulated_through` даёт 0 мс накладных расходов в повседневной игре, мгновенное повторное открытие и 100% согласованность показанных таблиц с итогом сезона. Ленивый catch-up пирамид по собственной границе сезона каждой страны гарантирует реальные повышения/вылеты во всех 106 странах (включая календарные лиги `BRA1`/`ARGC` и страны с границей сезона на 1–5 дней позже нашей) без тормозов на `next_season()`.
- **Увольнение советом директоров (`TRUST < 30`) — единственное экстренное прерывание перемотки `CALENDAR`:** при увольнении клуб и его оставшееся расписание больше не принадлежат менеджеру, поэтому продолжать симуляцию клубных матчей логически невозможно; промотка останавливается в день увольнения и открывает `Simulation Summary` с уведомлением о переходе в `UNEMPLOYED`.

---

## 4. Компоновка вкладки `SEASON` и интеграция с `CareerHub`

### 4.1. Регистрация вкладки (`CareerHubModel` и `CareerHub`)
- В `CareerHubModel`:
  - `TABS` дополняется элементом `"SEASON"` в конце, `TAB_IDS` — элементом `"season"` в конце.
  - В итоговой конфигурации (совместно с `OFFICE`): `["CENTRE", "SQUAD", "TRANSFERS", "OFFICE", "SEASON"]` / `["centre", "squad", "transfers", "office", "season"]`.
- В `CareerHub`:
  - Все ветвления переключения вкладок, фокуса и обработки `UiNav` (`_apply_tab`, `_on_nav_confirmed`, `_on_nav_cancelled`, `_on_nav_tab_previous`, `_on_nav_tab_next`, `_focus_first_tile`) определяют активную секцию по `var tab_id := CareerHubModel.TAB_IDS[_tab]`, без жёстких числовых индексов.
  - Добавляется узел `SeasonView` (`CareerSeasonView`, `scripts/ui/career_season_view.gd`) под `Design/PanelWrap/Body` по точному контракту `CareerTransfersView`.
  - **Полный список сигналов `CareerSeasonView`:**
    - `changed` — данные карьеры изменены (хаб пересобирает `_snapshot`, обновляет `squad_view`/плитки и вызывает `_autosave()`);
    - `view_changed` / `view_opening(view: String)` — синхронный fade `150/240 мс` между `TabBar` и `Breadcrumb` (`CAREER › SEASON › <SUBSCREEN>`);
    - `exit_requested` / `tab_requested(delta: int)` / `edge_requested(direction: Vector2i)` — навигация между вкладками хаба;
    - `settings_requested` — открыть `SettingsScreen` в карьерном режиме поверх хаба;
    - `tournament_requested(competition_id: String)` — открыть `CareerTournamentView` на конкретном турнире `competition_id`;
    - `transfer_route_requested(view: String, payload: Dictionary)` — перейти из `CareerPlayerActions` (`"offer"` / `"contract"`) в `CareerTransfersView` с возвратом обратно в `SEASON` по `Esc` (передаётся `payload["return_route"] = {"tab": "season", "view": ..., "payload": ...}`);
    - `squad_player_requested(player_id: String)` — перейти по клику на игрока своего клуба в `SQUAD › SQUAD CENTRE` с фокусом на `player_id`;
    - `inbox_requested` — открыть `CareerInboxView` (из кнопки `OPEN INBOX` в `Simulation Summary`).
  - **Гварды ввода в `CareerHub`:**
    - Добавляются хелперы `_season_overlay() -> bool` (`tab_id == "season" and season_view.visible and season_view.is_overlay()`) и флаг `_settings_open: bool`.
    - В `CareerHub._input()` горячая клавиша `S` (ручное сохранение) **блокируется**, когда открыты `_season_overlay()`, `_settings_open`, `_transfers_overlay()`, `_inbox_open`, `_squad_screen != null`, `_plan_open`, `_match_overlay.is_open()` или модалка выхода (`_exit_modal_open`) — чтобы `S` в `TEAM STATS`/`PLAYER STATS` открывал сортировку `CareerSortModal` и не пересекался с сохранением.
    - В `_on_nav_tab_previous` / `_on_nav_tab_next` / `_on_nav_moved` / `_on_nav_confirmed` / `_on_nav_cancelled` добавляются гварды `_season_overlay()`, `_settings_open` и `_exit_modal_open` (когда открыт `SettingsScreen`, все `UiNav`-события и `_input` маршрутизируются в него — см. §10.1; когда открыта модалка `UiModal`, `UiNav` маршрутизируется в её `move_focus` / `activate_focused` / `close`).
  - На полноэкранных оверлеях (`SettingsScreen`, `CareerTournamentView`) `CareerHeaderBar` скрывается; на лендинге и встроенных подэкранах `SEASON` шапка менеджера остаётся видимой.

### 4.2. Лендинг `SEASON` (`CareerSeasonView` — 6 бенто-плиток)
Область тела: `1480 × 626.4 px`, зазор `GAP = 10 px`. Асимметричная 6-плиточная сетка повторяет визуальную иерархию референса:

| Плитка | Позиция / размер (`1480 × 626`) | Eyebrow / Заголовок | Живой контент на плитке |
|---|---|---|---|
| **`CALENDAR`** | Левая колонка, верх (`735 × 214`) | `SCHEDULE` / **`CALENDAR`** | Текущий месяц и год, дата следующего матча + герб соперника + турнир (или `OFF-SEASON` / `NO UPCOMING MATCHES`; в `UNEMPLOYED`: `FREE AGENT · ADVANCE DATE`), иконка календаря. |
| **`OTHER LEAGUES`** | Правая колонка, верх (`735 × 214`) | `WORLD` / **`OTHER LEAGUES`** | Динамический счётчик `"%d Leagues · All Tiers" % catalog.career_leagues().size()`, бейдж последней просмотренной лиги (или топ-лиг) + флаги/логотипы. |
| **`TEAM STATS`** | Левая колонка, середина (`735 × 196`) | `ANALYTICS` / **`TEAM STATS`** | Позиция нашего клуба в лиге, серия формы (5 цветных точек W/D/L), забито/пропущено (`GF / GA`). В `UNEMPLOYED`: «Browse club metrics across leagues». |
| **`PLAYER STATS`** | Левая колонка, низ (`735 × 196`) | `LEADERS` / **`PLAYER STATS`** | Лидер гонки бомбардиров нашей лиги (имя, клуб, голы) или «Top scorers, assists & clean sheets» до первого сыгранного тура. В `UNEMPLOYED`: «Browse player leaders worldwide». |
| **`FIXTURES`** | Правая колонка, низ-лево (`362 × 402`) | `COMPETITIONS` / **`FIXTURES`** | Текущий тур лиги, последний результат нашего клуба (`W 2–1`) и следующий матч, иконка протокола. В `UNEMPLOYED`: приглушена (`UNAVAILABLE WHILE UNEMPLOYED`), `focus_mode = FOCUS_NONE`. |
| **`SETTINGS`** | Правая колонка, низ-право (`363 × 402`) | `CAREER` / **`SETTINGS`** | Сводка текущих параметров: длительность (`10 MIN`), сложность числом как в `SettingsScreen` (`DIFFICULTY 0.80`), бейдж **`AUTOSAVE: ON`** / **`AUTOSAVE: OFF`**, иконка шестерёнки. |

- Навигация по лендингу — через `UiFocusGrid` по фактическим прямоугольникам плиток (`Up` с верхнего ряда → полоса вкладок; `Left`/`Right` за пределы сетки → `edge_requested`; `B`/`Esc` → возврат на `CENTRE`).
- Визуальный отклик фокуса — общий `UiTileMotion`.

---

## 5. Модель данных, схема сейва и мировая симуляция

Все новые ключи добавляются в `career.data` с ленивым чтением без повышения `Career.SAVE_VERSION` (`2`). Read-модели обязаны читать `career.data.get(...)` без записи пустых ключей в `career.data`, чтобы не нарушать детерминизм `to_save()`.

### 5.1. Per-save настройки (`career.data["settings"]`)

```json
"settings": {
  "difficulty": 0.8,
  "duration": 0.3055556,
  "autosave": true
}
```

- `difficulty`: `float`, диапазон **`0.6..1.0`** с шагом `0.05`, дефолт **`0.8`** (строго совпадает с `SettingsStore.MATCH_DEFAULTS` и `SettingsScreen`).
- `duration`: `float`, нормализованная длительность для пресетов `5 / 7 / 10 / 12 / 15` мин (`(minutes - 4.5) / 18.0`, дефолт `10` мин ≈ `0.3055556`).
- `autosave`: `bool`, по умолчанию `true`.
- При создании новой карьеры (`CareerFactory.create`) `difficulty` и `duration` копируются из `SettingsStore.match_options()`, `autosave = true`.
- Для старых v2-сейвов без ключа `settings` геттеры `Career.match_settings()` (read-only) и `Career.autosave` возвращают `SettingsStore.match_options()` и `true` без мутации `career.data`.

### 5.2. Поле пропущенных голов вратарей (`goals_conceded`) в `CareerCondition`

В `scripts/career/career_condition.gd`:
- `STAT_KEYS` расширяется до 9 ключей:
  ```gdscript
  const STAT_KEYS := [
      "apps", "starts", "minutes", "goals", "assists",
      "yellow", "red", "clean_sheets", "goals_conceded",
  ]
  ```
- В `CareerCondition.apply_match_outcome`: база минут стартовых игроков — `120` при `score.get("et") is Dictionary` (иначе `90`); для каждого гола соперника (`event["type"] in ["goal", "penalty"]` с `event["team"] != side`) определяется вратарь нашей команды на поле в момент `event["minute"]` (стартовый `GK` или вышедший на замену `GK` до `minute`, фолбэк — стартовый `GK`) и инкрементируется `goals_conceded` в `state["stats"]` и `stats_by_competition[competition]`.
- В `CareerCondition.ensure_player_states` старые сейвы без ключа `"goals_conceded"` автоматически получают `0`.

### 5.3. Компактные события матчей (`CareerMatchEvents`, `scripts/career/career_match_events.gd`)

#### 5.3.1. Генерация для AI-vs-AI матчей
```gdscript
static func simulate_events(
    seed: int,
    season_key: String,
    comp_id: String,
    fixture: Dictionary,
    score: Dictionary,
    home_roster: Array,
    away_roster: Array
) -> Dictionary
```

- **RNG:** `CareerRng.seeded("%d:%s:%s:%s:ai_events" % [seed, season_key, comp_id, fixture_id])` — включает `season_key` и `comp_id`, исключая коллизии коротких ID вида `"r01-01"` между лигами и сезонами.
- **Выбор стартовых 11, вратаря и замен:** из `CareerSquad.roster(catalog, career, club_id, false)` берутся топ-11 по `overall` с обязательным 1 `GK` (если есть в составе) + до 3 замен со скамейки (минуты выхода `60..85`). База минут матча: `120` при `score.get("et") is Dictionary`, иначе `90`.
- **Голы и ассисты:**
  - Если `score.get("et") is Dictionary`: основные голы (`score["home"] - et["home"]`, `score["away"] - et["away"]`, зажато `>= 0`) получают минуты `1..90`, голы овертайма (`et["home"]`, `et["away"]`) получают минуты `91..120`.
  - Если `score.get("et")` отсутствует/не `Dictionary`: все голы получают минуты `1..90`.
  - Пенальти с вероятностью `11%`.
  - Роль читается из канонического 10-ролевого поля `player["role"]` (`GK, CB, LB, RB, DM, CM, AM, LM, RM, CF`):
    - **Веса гола:** `CF: 5.0`, `AM: 3.0`, `LM/RM: 2.6`, `CM: 1.4`, `DM: 0.8`, `CB/LB/RB: 0.45`, `GK: 0.02`, умноженные на `(0.6 + overall / 100.0)`.
    - **Веса ассиста** (для не-пенальти, вероятность `78%`, другой активный игрок): `AM/LM/RM: 3.4`, `CM: 2.6`, `CF/LB/RB: 1.6`, `DM: 1.1`, `CB: 0.35`, `GK: 0.05`, умноженные на `(0.6 + overall / 100.0)`.
- **Карточки:**
  - Число жёлтых карточек на команду выбирается взвешенно: `0: 14%, 1: 28%, 2: 30%, 3: 18%, 4: 8%, 5: 2%`.
  - Веса ролей для карточек: `CB/DM: 2.2`, `LB/RB: 1.7`, `CM: 1.4`, `AM/LM/RM: 0.9`, `CF: 0.8`, `GK: 0.15`.
  - Вторая жёлтая (`"k": "yr"`): вероятность `4%` для игрока, уже получившего первую жёлтую (инкрементирует `yellow += 1` и `red += 1`, ограничивает минуты игрока минутой удаления).
  - Прямая красная (`"k": "r"`): вероятность `5%` на команду (инкрементирует `red += 1`, ограничивает минуты игрока минутой удаления).
- **Вратарская статистика:**
  - `clean_sheets += 1` стартовому `GK` команды, если соперник забил `0` голов (с учётом овертайма, без учёта серии пенальти `pens`).
  - `goals_conceded += opponent_goals` стартовому `GK` команды (с учётом овертайма, без `pens`).
- **Компактный JSON-формат `match_events[fixture_id]` для AI-матчей:**
```json
{
  "goals": [
    {"m": 23, "t": "h", "p": "10452", "a": "10419", "pen": false},
    {"m": 78, "t": "a", "p": "20811", "a": "", "pen": true}
  ],
  "cards": [
    {"m": 41, "t": "h", "p": "10408", "k": "y"},
    {"m": 84, "t": "a", "p": "20804", "k": "yr"}
  ],
  "gk": {"h": "10401", "a": "20801"}
}
```
  (Дополнительно `simulate_events` возвращает транзиентный массив `appearances: [{p, t, start, min}]`, который сразу применяется к `player_stats` и не сохраняется в JSON.)

#### 5.3.2. Формат `match_events[fixture_id]` для матчей нашего клуба
Для наших матчей (`CareerMatch.build_match_simulation`, расширенного поддержкой `score.get("et") is Dictionary` для минут `91..120`) в `career.data["match_events"][fixture_id]` пишется тот же базовый объект плюс поля протокола для `CareerMatchReportModal` (включая вкладку `LINEUPS`):

```json
{
  "own": true,
  "goals": [{"m": 18, "t": "h", "p": "10452", "a": "10419", "pen": false}],
  "cards": [{"m": 62, "t": "a", "p": "20804", "k": "y"}],
  "gk": {"h": "10401", "a": "20801"},
  "subs": [{"m": 67, "t": "h", "in": "10488", "out": "10419"}],
  "injuries": [{"m": 54, "t": "a", "p": "20810", "kind": "Ankle"}],
  "lineups": {
    "h": {"formation": "4-3-3", "xi": ["10401", "...10 more..."]},
    "a": {"formation": "4-4-2", "xi": ["20801", "...10 more..."]}
  },
  "et": null,
  "pens": null,
  "decided_by": ""
}
```

#### 5.3.3. Единая точка записи AI-матчей наших турниров
- Вводится хелпер `CareerMatchEvents.record_ai_fixture(career, catalog, fixture, score, comp_id)`: если `catalog != null` и `fixture_id` ещё не записан в `match_events`, вызывает `simulate_events`, сохраняет компактный результат в `career.data["match_events"][fixture_id]` и инкрементирует `career.data["competition_player_stats"][comp_id]`.
- Сигнатуры `CareerSeason.advance_to(..., catalog: TeamCatalog = null)` и `CareerSeason.play_next_match(..., catalog: TeamCatalog = null)` расширяются опциональным `catalog` (при `null` запись AI-событий пропускается, сохраняя обратную совместимость старых headless-тестов).
- **Строгий порядок относительно `settle_ties`:** в каждом живом симуляторе `career.schedule` (`CareerSeason.advance_to`, `CareerSeason.play_next_match` — только для AI-матчей, `CareerSeason._play_remaining_fixtures`, `CareerCalendarSim`, `CareerEurope.simulate_due`, `CareerConfederation.ensure`) сначала выполняется `CareerSeason.simulate` по due-фикстурам шага → затем вызываются `CareerFactory.ensure_stages` / `CareerCompetitions.ensure` / `CareerEurope.ensure_knockout` / `CareerConfederation.ensure` (чтобы `CareerBrackets.settle_ties` финализировал `et`/`pens` в `results`) → и только **после** этого вызывается `CareerMatchEvents.record_ai_fixture` с финальным `results[fixture_id]`. (Фоновые пост-сезонные `CareerContinental.finish` / `CareerKnockout.play` в `next_season()` здесь не участвуют.)

### 5.4. Статистика игроков активных турниров (`career.data["competition_player_stats"]`)

```json
"competition_player_stats": {
  "GB1": {
    "20811": {
      "club_id": "42",
      "apps": 18,
      "starts": 17,
      "minutes": 1510,
      "goals": 12,
      "assists": 4,
      "yellow": 3,
      "red": 0,
      "clean_sheets": 0,
      "goals_conceded": 0
    }
  }
}
```

- Хранятся только игроки с `apps > 0`.
- **Однозначное правило слияния в `CareerPlayerStatsModel`:**
  - Матчи нашего клуба пишутся только в `career.data["player_state"][pid]["stats_by_competition"][comp_id]`, а AI-vs-AI матчи — только в `career.data["competition_player_stats"][comp_id][pid]`. Эти два множества матчей **не пересекаются**.
  - Поэтому, если игрок в ходе одного сезона перешёл между нашим клубом и AI-клубом (присутствует в обоих словарях для одного `comp_id`), `CareerPlayerStatsModel` **суммирует** все 9 числовых счётчиков, а `club_id` для отображения берёт **текущий клуб игрока** через `CareerWorldMarket.current_club_id(career, pid, fallback_club_id)` (где `fallback_club_id` — последний записанный `club_id` из статистики).
  - При смене сезона `competition_player_stats` и `match_events` очищаются после архивации топ-25 лидеров.

### 5.5. Персистентная симуляция других лиг и межсезонные пирамиды (`CareerWorldLeagues`, `scripts/career/career_world_leagues.gd`)

#### 5.5.1. Ключи в `career.data`
1. **`world_leagues`** — полные живые состояния открытых лиг текущего сезона (`season_key -> league_id -> state`):
   ```json
   "world_leagues": {
     "2026-07-01": {
       "ES1": {
         "simulated_through": "2026-11-15",
         "league_club_ids": ["131", "418", "..."],
         "schedule": [ ... ],
         "stages_generated": { ... },
         "results": {
           "r01-01": {"home": 2, "away": 1}
         },
         "match_events": {
           "r01-01": {"goals": [...], "cards": [...], "gk": {"h": "...", "a": "..."}}
         },
         "player_stats": {
           "33102": {
             "club_id": "131", "apps": 12, "starts": 12, "minutes": 1080,
             "goals": 9, "assists": 3, "yellow": 1, "red": 0,
             "clean_sheets": 0, "goals_conceded": 0
           }
         }
       }
     }
   }
   ```
2. **`world_league_rosters`** — актуальные составы клубов чужих лиг после межсезонных повышений/вылетов (разреженный словарь `league_id -> [club_id, ...]`; если ключа нет — берётся базовый список из `catalog.all_teams_for_league(league_id)`).
3. **`world_pyramid_rolled`** — словарь `country_name -> int` (`last_rolled_year` — последний прокрученный `season_year` пирамиды страны; при отсутствии ключа используется `int(Career.START_DATE.substr(0, 4)) - 1 = 2025`, т.е. стартовый сезон `2026` ещё не прокручен).
4. **`world_leagues_archive`** — компактный архив завершённых сезонов (`season_key -> league_id -> archive_entry`):
   ```json
   "world_leagues_archive": {
     "2026-07-01": {
       "ES1": {
         "league_id": "ES1",
         "table": [
           {"club_id": "131", "club_name": "...", "position": 1, "played": 38, "won": 28, "drawn": 6, "lost": 4, "goals_for": 85, "goals_against": 29, "goal_difference": 56, "points": 90}
         ],
         "stages": {
           "regular": {
             "kind": "league",
             "tables": [ [ ...table rows... ] ]
           },
           "group_stage": {
             "kind": "group",
             "tables": [ [ ...group A rows... ], [ ...group B rows... ] ]
           }
         },
         "decided": {
           "playoff_final": {"winner": "131", "loser": "418"}
         },
         "leaders": {
           "goals": [{"player_id": "33102", "name": "...", "club_id": "131", "apps": 36, "minutes": 3180, "value": 29}],
           "assists": [{"player_id": "...", "name": "...", "club_id": "...", "apps": 35, "minutes": 3010, "value": 16}],
           "clean_sheets": [{"player_id": "...", "name": "...", "club_id": "...", "apps": 38, "minutes": 3420, "value": 21, "ga": 24}],
           "yellow": [{"player_id": "...", "name": "...", "club_id": "...", "apps": 32, "minutes": 2760, "value": 13}],
           "red": [{"player_id": "...", "name": "...", "club_id": "...", "apps": 29, "minutes": 2410, "value": 3}]
         }
       }
     }
   }
   ```

#### 5.5.2. Единые `season_year`, `season_key`, `season_end_for` и `seed`
Чтобы исключить сдвиги на год между лигами с разными датами границ (`GB1 07-10`, `ES1 07-07`, `IT1 07-11`, `BRA1 12-30`, `ARGC 01-01`, `ARG2 01-16`, `AR3F 01-23`), вводятся три window-aware хелпера в `CareerWorldLeagues`:
- **`season_year_of(league_id: String, sk: String) -> int`**: берёт год начала окна `int(LeagueRegulations.window_for_season(league_id, sk)["start"].substr(0, 4))` (точно как в `CareerSeason.next_season_start`, фолбэк `int(sk.substr(0, 4))`). Например, `GB1 "2026-07-10"`, `ES1 "2026-07-07"`, `IT1 "2026-07-11"`, `BRA1 "2025-12-30"`, `ARGC "2026-01-01"`, `ARG2 "2026-01-16"` — все дают **`2026`**, а `BRA1 "2026-12-30"` даёт **`2027`**.
- **`season_key_for(league_id: String, season_year: int) -> String`**: возвращает `LeagueRegulations.boundary(league_id, season_year)` (непусто для всех 286 лиг БД; фолбэк `"%04d-07-01" % season_year`).
- **`season_end_for(league_id: String, sk: String) -> String`**: возвращает `CareerSeason.add_days(season_key_for(league_id, season_year_of(league_id, sk) + 1), -1)` — исправляет баг `LeagueRegulations.season_end`, где `BRA1 "2026-12-30"` давало `"2026-12-29"` вместо `"2027-12-29"` (также чинится в `LeagueRegulations.season_end`).
- **Единый `season_key` для всех режимов (активный клуб, `UNEMPLOYED`, `switch_club`, `CareerWorld`):**
  - Для своей активной лиги (`league_id == career.league_id` и не `UNEMPLOYED`) → `career.season_start`.
  - Для **любой другой лиги** `league_id` на дату `target_date` → её собственная покрывающая граница **`CareerJobs.season_start_covering(league_id, target_date)`** (существующий приватный `CareerJobs._season_start_covering` делается публичным).
- **Единый `seed` симуляции лиги:** `CareerWorldLeagues.league_seed(career, season_key, league_id)` = `("%d:%s:%s" % [career.seed, season_key, league_id]).hash()`. Используется везде — в `ensure_up_to`, `CareerWorld.league_season`, `world_season`, `promoted_clubs`, `relegated_clubs` и `CareerSeason.transition`.

#### 5.5.3. Инкрементальная симуляция `ensure_up_to(career, catalog, league_id, target_date, with_events := true)`
1. Если `league_id == career.league_id` и карьера не в `UNEMPLOYED` — возвращает адаптер поверх живого `career.schedule` / `career.results` / `match_events` / объединённой статистики (без дублирования).
2. Вычисляет `season_key = CareerJobs.season_start_covering(league_id, target_date)` и `target_year = season_year_of(league_id, season_key)`, затем вызывает `ensure_country_pyramid_current(career, catalog, country_name, target_year)`: все непрокрученные предыдущие сезоны `y` в `range(last_rolled_year + 1, target_year)` (включая календарные лиги вроде `BRA1`, перешагнувшие Новый год посреди европейского сезона) последовательно доигрываются, архивируются (для открытых лиг), прокручивают пирамиду страны в `world_league_rosters` и удаляются из `world_leagues`.
3. Если записи `world_leagues[season_key][league_id]` нет:
   - Берёт `club_ids` из `CareerWorldLeagues.league_roster(career, catalog, league_id)` (`world_league_rosters.get(league_id)`, фолбэк — `catalog.all_teams_for_league(league_id)`).
   - Строит `CareerFactory.season_schedule(league_id, club_ids, season_key)` и создаёт запись с `simulated_through = ""`.
4. Если `simulated_through >= target_date` — мгновенно возвращает сохранённую запись (если раньше считалась с `with_events = false`, а теперь запрошена с `with_events = true`, точечно догенерирует `match_events` и `player_stats` для уже сыгранных матчей, не меняя их счетов!).
5. Иначе в цикле (до 16 проходов для динамических стадий/сплитов/плей-офф):
   - Строит временный объект `Career` поверх словаря лиги и находит несыгранные фикстуры с `date <= target_date`.
   - Силы клубов берёт из актуальных составов `CareerSquad.roster(catalog, career, club_id, false)` с мемоизацией в рамках вызова (учитываются AI-трансферы!).
   - Сначала симулирует все due-фикстуры прохода через `CareerSeason.simulate(lseed, fixture, strengths)` и пишет в `results`; затем вызывает `CareerFactory.ensure_stages(world)` (чтобы `CareerBrackets.settle_ties` финализировал `et`/`pens` в `results` и построил следующие раунды); и только **после** финализации `results` (при `with_events = true`) вызывает `CareerMatchEvents.simulate_events(...)` для новых матчей, обновляя `match_events` и `player_stats`.
   - Пишет `simulated_through = target_date`.

#### 5.5.4. Межсезонные повышения/вылеты в чужих странах и стыковка с `CareerWorld` / `CareerSeason`
- **Фикс порядка в `CareerSeason.next_season` и политика записи `finish_season`:**
  - В самом начале `next_season()` фиксируются `var old_season_start := career.season_start`, `var old_season_year := CareerWorldLeagues.season_year_of(career.league_id, old_season_start)` и `var old_league_id := career.league_id` **до** записи `career.data["season_start"] = new_start`.
  - В `CareerWorld.world_season`, `CareerWorld.league_season`, `CareerWorld.promoted_clubs`, `CareerWorld.relegated_clubs` добавляется опциональный параметр `career: Career = null`. Для каждой целевой лиги `lid` внутри `world_season` вычисляется её собственный `sk = CareerWorldLeagues.season_key_for(lid, old_season_year)` — гарантируя 100% попадание в кэш `world_leagues[sk][lid]` для всех 286 лиг (включая `ES1`, `IT1`, `NL1`, `PO1`, `RU1`, `BRA1`, `ARGC`).
  - `CareerWorldLeagues.finish_season(career, catalog, league_id, finished_season_key, persist_if_new := false)`: если лига **уже открывалась** и лежит в `world_leagues[finished_season_key][league_id]`, доигрывает её от `simulated_through` до конца и сохраняет результат обратно в `world_leagues`. Если лига **не открывалась** и `persist_if_new == false` (массовый прогон T1-лиг в `world_season`), доигрывает её **транзиентно в памяти** (с учётом `league_roster` и единого `league_seed`), **не записывая** в `world_leagues`.
- **Единая атомарная прокрутка нашей страны в `CareerSeason.next_season()` (исправление ≥3-дивизионных пирамид):**
  - В `CareerSeason.transition` хелпер `_clubs_of` переводится на `CareerWorldLeagues.league_roster(career, catalog, league_id)`, а соседние дивизионы берут доигранные таблицы из `CareerWorldLeagues.finish_season(career, catalog, adj_id, season_key_for(adj_id, old_season_year))`.
  - В `next_season()` вызывается единый `rollover_country_pyramid(career, catalog, own_country, old_season_year, precomputed)` с передачей уже сыгранной итоговой таблицы и `promoted`/`relegated` для `old_league_id` из `transition` в `precomputed` (вместо повторной симуляции). Алгоритм прокручивает **все** границы нашей страны (включая `GB1 ↔ GB2` и `GB3 ↔ GB4` при повышении `GB3 → GB2`), обновляет `world_league_rosters` для каждого дивизиона нашей страны без дубликатов, после чего синхронизирует **`career.data["league_club_ids"] = world_league_rosters[new_league_id]`** (с проверкой, что `career.club_id` входит в `new_league_id`).
- **Прокрутка пирамид чужих стран (`CareerWorldLeagues.rollover_country_pyramid` + `ensure_country_pyramid_current`):**
  - Запускается:
    1. **Сразу в `CareerSeason.next_season`** для нашей страны (атомарно, см. выше) И для всех стран, у которых есть открытые записи `world_leagues[sk][lid]`, чей собственный **`season_end_for(lid, sk) <= new_start`** (идущие сезоны других полушарий, напр. `BRA1 2027` с `season_end_for = "2027-12-29"`, **не затрагиваются**!).
    2. **Лениво (`ensure_country_pyramid_current(career, catalog, country_name, target_season_year)`)** при первом открытии любой лиги страны: `var last_rolled := int(rolled.get(country_name, int(Career.START_DATE.substr(0, 4)) - 1))`; цикл `for y in range(last_rolled + 1, target_season_year)` прокручивает каждый завершённый год `y` страны (`with_events = false`, `persist_if_new = false`, ~15–40 мс на страну за сезон) и архивирует открытые лиги года `y`.
  - **Алгоритм обмена на каждой границе `boundary` (`upper` ↔ `lower`) страны из `league_pyramids.json` для заданного `season_year: int`:**
    1. Берёт `slots = CareerPyramids._total(edge, "up_total", "down_total")` (если `slots <= 0`, граница закрыта).
    2. Для каждой лиги `lid` уровней `upper` и `lower` вычисляет её собственный `sk = season_key_for(lid, season_year)` (корректно для 17 стран с разными границами между тирами, напр. `ARGC`/`ARG2`/`AR3F`) и доигрывает на `sk` (или берёт готовый итог из `precomputed` для `old_league_id`).
    3. Определяет `slots` вылетающих из `upper` (`CareerWorld.relegated_clubs` для форматных лиг либо нижние места таблицы; при параллельных группах на уровне — пропорционально по группам) и `slots` повышающихся из `lower` (`CareerWorld.promoted_clubs` либо верхние места таблицы).
    4. Производит сбалансированный обмен клубов между `upper` и `lower` с жёстким инвариантом сохранения точного размера (`size`) каждой лиги и отсутствия дубликатов клубов в стране; записывает обновлённые списки в `career.data["world_league_rosters"]`.
    5. Обновляет `career.data["world_pyramid_rolled"][country_name] = season_year`.
- **Стыковка со сменой клуба (`CareerJobs.switch_club` из спеки `OFFICE`):**
  1. Перед сменой клуба вычисляются `new_season_key = CareerJobs.season_start_covering(base_league_id, career.date)` и `new_year = season_year_of(base_league_id, new_season_key)`, вызывается `ensure_country_pyramid_current(career, catalog, new_country, new_year)`; актуальный дивизион нового клуба ищется сперва в `world_league_rosters`, и только при отсутствии — в `club["league_id"]` БД.
  2. Старую лигу карьеры (при активном предыдущем клубе) можно выгрузить в `world_leagues[old_season_key][old_league_id]`: отфильтровав из `schedule`/`results`/`match_events` только фикстуры основной лиги (`competition == old_league_id`, без кубков/еврокубков) и слив `player_state` старого клуба + `competition_player_stats[old_league_id]` в `player_stats`.
  3. Если новая лига `new_league_id` уже присутствует в `world_leagues[new_season_key][new_league_id]`: она досимулируется ровно до **`career.date - 1`** (`ensure_up_to(..., add_days(career.date, -1))`), её `league_club_ids`, `schedule`, `stages_generated`, `results`, `match_events` и `player_stats` переносятся в основную карьеру (статистика игроков нового клуба — в `player_state`, остальные — в `competition_player_stats[new_league_id]`), а **поверх** перенесённого расписания лиги штатно достраиваются национальные кубки и суперкубки (`CareerCompetitions.build_season`, с симуляцией уже прошедших раундов `< career.date`).
- **Архивация при `next_season()` и завершении календарных сезонов:**
  - `CareerWorldLeagues.archive_league(career, catalog, season_key, league_id)` сохраняет компактную запись в `world_leagues_archive[season_key][league_id]` (полная `table`, `stages` с `kind` + `tables`, `decided`, топ-25 `leaders` по 5 категориям) и удаляет её сырой блок из `world_leagues[season_key]`. В `next_season()` архивируются наша старая лига и все открытые записи `world_leagues[sk][lid]`, чей **`season_end_for(lid, sk) <= new_start`**, после чего очищаются `competition_player_stats` и `match_events` нашей лиги.

### 5.6. Нормализация целых чисел в `Career.from_save()`
В `Career.from_save()` добавляется явная нормализация JSON-чисел (`float` → `int`) и строковых массивов для всех новых блоков, чтобы сохранялся инвариант `to_save() == from_save().to_save()`:
- `settings`: `autosave = bool(...)`, `difficulty = clampf(float(...), 0.6, 1.0)`, `duration = float(...)`;
- `match_events[*]`: `goals[*].m`, `cards[*].m`, `subs[*].m`, `injuries[*].m` → `int`; `goals[*].pen` → `bool`;
- `competition_player_stats[*][*]` и `world_leagues[*][*].player_stats[*]`: все 9 полей `CareerCondition.STAT_KEYS` (`apps`, `starts`, `minutes`, `goals`, `assists`, `yellow`, `red`, `clean_sheets`, `goals_conceded`) → `int`;
- `world_leagues[*][*].schedule[*]`: поля фикстур (`round`, `stage_round`, `group`, `leg`) нормализуются тем же хелпером, что `payload["schedule"]`; `league_club_ids` → `_string_array`;
- `world_leagues[*][*].results[*]`: `home`, `away` (+ `et.home`/`et.away`, `pens.home`/`pens.away`) → `int`;
- `world_league_rosters[*]`: `_string_array`; `world_pyramid_rolled[*]`: `int`;
- `world_leagues_archive[*][*]`: в `table[*]` и `stages[*].tables[*][*]` (`position`, `played`, `won`, `drawn`, `lost`, `goals_for`, `goals_against`, `goal_difference`, `points`) → `int`; в `leaders[*][*]` (`apps`, `minutes`, `value`, `ga`) → `int`.

---

## 6. Экран `CALENDAR` (`CareerCalendarView`) и плавная перемотка

Файлы: `scripts/ui/ui_calendar_locale.gd`, `scripts/ui/career_calendar_view.gd`, `scripts/career/career_calendar_sim.gd`.

### 6.1. Региональный первый день недели (`UiCalendarLocale`)
```gdscript
class_name UiCalendarLocale
extends RefCounted

# Godot Time.Weekday: 0 = SUN, 1 = MON, 6 = SAT
static func first_weekday(locale := "") -> int
static func weekday_order(locale := "") -> Array[int]
static func weekday_labels(locale := "") -> Array[String]
```

- Если `locale` пустой, берётся полная локаль **с кодом территории** из `TranslationServer.get_locale()` (если содержит `_`/`-`), иначе из `OS.get_locale()` — **не** из `UiText.locale()`, который отбрасывает территорию.
- Разбирается 2-буквенный код территории (`en_US` → `US`, `pt-BR` → `BR`, `ar_EG` → `EG`, `ru_RU` → `RU`):
  - **`SUN` (`0`):** `US, CA, MX, BR, JP, KR, TW, HK, IL, PH, ZA, TH, CO, PE, VE, GT, HN, NI, PA, PY, SV, DO, PR, JM, TT, SG, ID, BD, NP, MM, LA, KH, ET, KE, ZW, BW, WS, AS, GU, VI`.
  - **`SAT` (`6`):** `AF, DZ, BH, DJ, EG, IQ, IR, JO, KW, LY, OM, QA, SA, SD, SY, YE`.
  - **`MON` (`1`):** все остальные территории (Европа, СНГ, Аргентина, Чили, Уругвай, Австралия, Новая Зеландия, Китай, Индия и др.).

### 6.2. Компоновка экрана `CALENDAR` (`1480 × 626.4`)
- **Левая основная панель (`~1020 × 626`, светлая поверхность `UiTokens.TILE`):**
  - Шапка (`52 px`): заголовок месяца (`JULY 2026`, `Barlow 700, 26 px`), подсказки/кнопки `Q / E` (`LB / RB`) для перелистывания месяцев в допустимом диапазоне (при клубе: `[season_start_month .. season_end_month]`; в `UNEMPLOYED`: скользящие 12 месяцев `[current_month .. current_month + 11]`), бейдж `TODAY: <date>`.
  - Строка дней недели (`28 px`): 7 колонок в порядке `UiCalendarLocale.weekday_labels()`.
  - Сетка `6 × 7` ячеек (`~142 × 88 px` каждая):
    - Дни соседних месяцев — бледные, `focus_mode = FOCUS_NONE`.
    - Дни вне допустимого диапазона (`< season_start` или `> season_end` при активном клубе) — неактивны.
    - **Текущая дата карьеры (`career.date`):** акцентная рамка + маркер `TODAY`.
    - **Прошедшие дни (`< career.date`):** приглушённый фон.
    - **Открытое трансферное окно (`CareerTransferContracts.window_open(date)`):** компактный значок `⇄` в правом верхнем углу ячейки.
    - **День матча нашего клуба:**
      - Цветная полоска/значок типа турнира: Лига (золотой), Национальный кубок (фиолетовый), Еврокубок/континентальный (синий), Суперкубок (бирюзовый).
      - Герб соперника (`36 × 36`, `UiAssets.career_logo`) + тег `H` / `A`.
      - **Сыгранный матч (в т.ч. только что во время перемотки):** в нижней части ячейки сразу рисуется **плашка со счётом** (`2 – 1`, при пенальти `1 – 1 P`) в цвете исхода для нашего клуба (зелёный победа / янтарный ничья / красный поражение).
- **Правая инфо-панель (`~450 × 626`, тёмная поверхность `UiTokens.FOCUS_FILL`):**
  - Верхний блок: название турнира (или `NO MATCH`), крупная дата (`07 JUL 2026`), статус трансферного окна (`TRANSFER WINDOW OPEN`).
  - Центральный блок:
    - День матча: лого турнира, гербы и имена команд, `HOME`/`AWAY`, раунд/стадия; для **сыгранного матча** — крупный счёт, бейдж `WIN` / `DRAW` / `LOSS`, компактный список авторов голов и красных карточек (до 6 строк + `PRESS ENTER FOR FULL REPORT`).
    - Обычный будущий день: герб нашего клуба (или иконка менеджера в `UNEMPLOYED`), `NO MATCH SCHEDULED`, подсказка `PRESS ENTER TO SIMULATE TO <DATE>` + счётчик дней и матчей по пути.
    - Во время перемотки: блок `SIMULATING…` с текущей датой, прогресс-баром (`N / M DAYS`), текущим балансом серии (`W–D–L`) и подсказкой `ESC / B — STOP`.
  - Нижний блок: компактная легенда (только реальные типы: `League Match`, `Cup Match`, `Super Cup`, `Continental Match`, `Transfer Window`).

### 6.3. Навигация и действия
- Стрелки / D-pad ходят по сетке; выход вверх за 1-ю неделю или вниз за последнюю перелистывает месяц в допустимом диапазоне. `Q / E` (`LB / RB`) — прошлый/следующий месяц.
- `Enter / A`:
  - **На прошедшем матче** → `CareerMatchReportModal`.
  - **На будущей дате** (`date > career.date` и в допустимом диапазоне) → подтверждение через `UiModal.open(message, actions)` с одной форматированной строкой `"SIMULATE TO %s\n\nAdvance %d days and auto-simulate %d club matches without stopping."` и кнопками `SIMULATE` / `CANCEL` (ввод модалки маршрутизируется через `UiNav.push_modal()` + `move_focus` / `activate_focused` / `close`).
  - **На сегодняшней дате или прошлом дне без матча** → no-op.
- `Esc / B`: во время перемотки — ставит флаг остановки после текущего дня; в покое — возврат на лендинг `SEASON`.

### 6.4. Плавная пошаговая перемотка без остановок (`CareerCalendarSim`)
Константы ритма:
- `DAY_TICK := 0.20` с — обычный день;
- `MATCH_PAUSE := 0.55` с — день матча нашего клуба (счёт сразу появляется на карточке дня);
- при `UiTransition.instant == true` (headless) задержки пропускаются.

**Строгий порядок шагов на каждом дне `d` (от `career.date + 1` до `target_date`):**
0. Перед первым шагом: если при активном клубе на исходном `career.date` уже висит несыгранный матч клуба, сначала выполняется игровой пайплайн (п. 5 ниже) для `career.date` с мгновенным обновлением его ячейки, `MATCH_PAUSE`, вызовом `_autosave()` и проверкой `dismissed`/ручной отмены (если `dismissed` или отмена — цикл `career.date + 1 .. target_date` не запускается).
1. `career.data["date"] = d` (в `UNEMPLOYED`: шаг через 2-аргументный `CareerSeason.advance_unemployed(career, d)` с пропуском шагов 4–5).
2. Автоперелистывание сетки на месяц даты `d` (если сменился месяц) и сдвиг рамки `TODAY` на ячейку `d`.
3. `CareerAdvance.tick(career, catalog, d)`: все подсистемы тикают как обычно; `inbox_stop_id` **игнорируется** (письма накапливаются в Inbox, дедлайны тикают, новые письма считаются для `Simulation Summary`).
4. Симуляция всех AI-vs-AI матчей с `date <= d`: сначала `CareerSeason.simulate` по due-фикстурам → затем `CareerFactory.ensure_stages(career)`, `CareerCompetitions.ensure(career)`, `CareerEurope.ensure_knockout(career)`, `CareerConfederation.ensure(career, catalog)` (чтобы `CareerBrackets.settle_ties` финализировал `et`/`pens` в `results`) → и только **после** этого `CareerMatchEvents.record_ai_fixture` для новых сыгранных AI-матчей.
5. **Если у нашего клуба на дату `d` есть несыгранный матч `fixture`:**
   1. `CareerCondition.ensure_player_states(career, career.player_ids)` и `CareerCondition.recover_condition(career, d)` (**до** проверки усталости и сборки состава!).
   2. `CareerIntro.mark_seen(career, comp_id)` — чтобы интро-модалка не всплывала позже.
   3. Временный состав `setup = CareerCalendarSim.build_auto_setup(career, catalog, fixture)`: травмированные, дисквалифицированные и игроки с `fatigue < 50` (если на скамейке/резерве есть доступная замена той же или соседней `ROLE_FAMILY` с `fatigue >= 65`) заменяются **только в `setup`**, без мутации `career.lineup` и `career.bench_order`.
   4. Симуляция счёта `score = CareerSeason.simulate(...)`; запись `score` в `career.data["results"][fixture_id]`; для нокаут-матчей — немедленный прогон `CareerFactory.ensure_stages` / `CareerCompetitions.ensure` / `CareerEurope.ensure_knockout` (`settle_ties`), чтобы финализировать `et: {"home", "away"}` / `pens` / `decided_by` **до** построения таймлайна.
   5. `match = CareerMatch.build_match_simulation(career.seed, fixture, setup, score)` (поддерживает `score.get("et") is Dictionary` с минутами `91..120`); запись в `career.data["match_events"][fixture_id]` (§5.3.2).
   6. `comp_id = str(fixture.get("competition", career.league_id))` → `CareerCondition.apply_match_outcome(career, fixture, setup, match, comp_id)` (аналогичный фикс передачи `comp_id` вместо жёсткого `_career.league_id` вносится и в `CareerHub._play_current_match`).
   7. Постматчевые хуки:
      - `CareerFinances.on_match_played(...)` (если модуль подключён);
      - `CareerSummary.on_match_played(...)` (если модуль подключён);
      - `var verdict := CareerBoard.on_match_played(...)` (если модуль подключён; аналогичная обработка `verdict["sacked"]` проверяется и в `CareerHub._play_current_match`);
      - `CareerInbox.ingest_events(career, catalog, outcome_events, d)` (травмы/дисквалификации, `stops_sim = false`);
      - запись `"match.played"` в `career.journal`.
   8. **Мгновенное обновление UI:** ячейка дня `d` перерисовывается со счётом и W/D/L-цветом; обновляется правая панель; выполняется пауза `MATCH_PAUSE` (`0.55 с`).
   9. **Экстренная проверка увольнения:** если `bool(verdict.get("sacked", false))` == `true`, вызывается **`CareerJobs.enter_unemployed(career, catalog, "sacked")`**, выставляется `dismissed = true`, и цикл **немедленно прерывается** после шага сохранения (п. 7).
6. **Если матча на дату `d` нет:** `CareerCondition.recover_condition(career, d)` + пауза `DAY_TICK` (`0.20 с`).
7. **Ежедневный `AUTOSAVE`:** вызов `_autosave()` (при `autosave == true` пишет атомарно на диск, при `false` только ставит `_dirty = true`).
8. Проверка ручной отмены (`Esc/B`).

**Модалка `Simulation Summary` по завершении цикла:**
- Показывает диапазон дат (`07 JUL 2026 → 15 SEP 2026`), число дней;
- Если `dismissed == true` — красный баннер **`DISMISSED BY BOARD · NOW UNEMPLOYED`**;
- Если достигнут `season_end` — баннер `SEASON COMPLETE · Go to CENTRE to start the new season`;
- Если сыграны матчи — баланс `W–D–L` и прокручиваемый список наших матчей (дата, турнир, соперник, `H/A`, счёт с W/D/L-цветом);
- Список новых травм/дисквалификаций и счётчик новых писем `N NEW MESSAGES`;
- Кнопки действий (строго фиксированный состав): **`OPEN INBOX`** (показывается только при `new_messages > 0`, закрывает сводку и шлёт `inbox_requested`) и **`CLOSE`** (фокус по умолчанию при `new_messages == 0`, закрывает сводку и остаётся в обновлённом `CALENDAR`).

---

## 7. Экран `FIXTURES` (`CareerFixturesView`) и отчёт матча (`CareerMatchReportModal`)

Файлы: `scripts/ui/career_fixtures_view.gd`, `scripts/ui/career_match_report_modal.gd`.

### 7.1. `CareerFixturesView`
- **Верхняя панель:** `UiTabBar` режимов **`BY ROUND`** | **`MY CLUB`** + чипы турниров с логотипами (наша лига, кубки, суперкубок, еврокубки; в `MY CLUB` также `ALL COMPETITIONS` и фильтр `ALL / PLAYED / UPCOMING`).
- **Режим `BY ROUND`:**
  - Навигация по раундам (`Left/Right` на шапке или `LB/RB`; открывается на последнем сыгранном или ближайшем предстоящем раунде).
  - **Правило заголовка раунда:** для обычных лиг — `ROUND N`; для многостадийных лиг — `<STAGE LABEL> · ROUND M` или `<STAGE LABEL>` (из `stage` + `stage_round`); для кубков и плей-офф — каноническое название стадии (`ROUND OF 16`, `QUARTER-FINALS`, `SEMI-FINALS`, `FINAL` из `CareerBrackets` / `stage_round`).
  - Список всех матчей раунда (дата, гербы, счёт или `VS`, `AET`/`P`, акцентная полоска на нашем клубе).
- **Режим `MY CLUB`:** хронологическая лента всех матчей клуба по выбранному фильтру с W/D/L-бейджами.
- **Действия:** `Enter` на сыгранном матче → `CareerMatchReportModal`; `T` / `Y` → `tournament_requested(comp_id)` (открывает `CareerTournamentView.select_competition(comp_id)`).

### 7.2. `CareerMatchReportModal` (общая для `CALENDAR`, `FIXTURES` и `OTHER LEAGUES`)
- Полноэкранный scrim + карточка (`960 × 620`), перехват `UiNav.push_modal()`.
- **Скорборд:** лого и название турнира, раунд, дата, гербы и названия команд, крупный счёт (`AET` / `PENS x–y` при наличии).
- **Лента событий (2 колонки: Home / Away по минутам):** голы (минута, имя, `(pen)`, ассистент ниже), карточки (`y` — жёлтая, `yr` — вторая жёлтая + красная, `r` — прямая красная). Для наших матчей (`own == true`) дополнительно отображаются замены (`subs`), травмы (`injuries`) и вкладка **`LINEUPS`** (стартовые XI и схемы).
- Закрытие по `Esc / B` или клику вне карточки.

---

## 8. Экран `TEAM STATS` (`CareerTeamStatsView` + `CareerTeamStatsModel`)

Файлы: `scripts/career/career_team_stats_model.gd`, `scripts/ui/career_team_stats_view.gd`.

- **Выбор турнира сверху:** наши активные турниры + кнопка **`OTHER LEAGUE`** (выбор Страна → Лига, вызывает `CareerWorldLeagues.ensure_up_to`).
- **3 вкладки (`UiTabBar`, `Q/E` или `LB/RB`):**
  1. **`FORM & STANDING`:** `#`, герб, `CLUB`, `P`, `W`, `D`, `L`, `PTS`, **`FORM`** (последние 5 матчей — 5 цветных квадратиков W/D/L), **`STREAK`**.
     - **Точное правило приоритета `STREAK`:** от последнего сыгранного матча подряд: если ≥2 побед → `"Wn"`; если ≥2 поражений → `"Ln"`; если ≥2 ничьих → `"Dn"`; иначе если ≥3 матчей без поражений (W/D) → `"Un"`; иначе исход последнего матча (`"W1"` / `"D1"` / `"L1"`), при `0` матчей — `"—"`.
  2. **`ATTACK & DEFENCE`:** `#`, герб, `CLUB`, `GF`, `GA`, `GD`, `GF/G`, `GA/G`, `CS`, `HOME PPG`, `AWAY PPG` (при `0` матчей `"—"`).
  3. **`DISCIPLINE & SQUAD`:** `#`, герб, `CLUB`, `YC`, `RC`, **`AVG OVR`** (средний OVR **топ-11** игроков, согласованно с `CareerSeason.squad_strength`), `AVG AGE`, `SQUAD VALUE`.
- **Сортировка:** `S / Y` открывает `CareerSortModal` по колонкам активной вкладки (+ клик по заголовку колонки мышью).
- **Правая карточка выбранного клуба (`360 px`):** герб, имя, место, последние 5 матчей (соперник + счёт), лучший бомбардир клуба в турнире, самая крупная победа.

---

## 9. Экран `PLAYER STATS` (`CareerPlayerStatsView` + `CareerPlayerStatsModel`) и `CENTRE` `SCORERS`

Файлы: `scripts/career/career_player_stats_model.gd`, `scripts/ui/career_player_stats_view.gd`.

- **Переключатель области:** **`MY COMPETITIONS`** (наши турниры или `ALL`) | **`MY CLUB`** | **`OTHER LEAGUES`** (Страна → Лига).
- **5 вкладок категорий (`UiTabBar`, `Q/E` или `LB/RB`):**
  1. **`GOALS`:** `#`, позиция, `PLAYER`, герб + `CLUB`, `APPS`, `MIN`, **`GOALS`**, `G/90` (`goals * 90.0 / minutes`, `"—"` при `minutes == 0`), `ASSISTS`.
  2. **`ASSISTS`:** `#`, позиция, `PLAYER`, `CLUB`, `APPS`, `MIN`, **`ASSISTS`**, `G+A`, `GOALS`.
  3. **`CLEAN SHEETS`:** `#`, позиция, `PLAYER`, `CLUB`, `APPS`, **`CS`**, **`GA`** (`goals_conceded`), **`GA/90`** (`goals_conceded * 90.0 / minutes`, `"—"` при `minutes == 0`) — фильтр по вратарям (`role == "GK"`).
  4. **`DISCIPLINE`:** `#`, позиция, `PLAYER`, `CLUB`, `APPS`, **`YC`**, **`RC`**, `MIN`.
  5. **`APPEARANCES`:** `#`, позиция, `PLAYER`, `CLUB`, **`APPS`**, `STARTS`, `MIN`, `GOALS`, `ASSISTS`.
- **Фильтры и сортировка:**
  - Клавиша **`F`** открывает компактную модалку фильтров (`CLUB`: `ALL CLUBS` / клубы выбранной области; `POSITION`: `ALL / GK / DEF / MID / FWD`; `APPLY` / `RESET`).
  - Клавиша **`S / Y`** открывает `CareerSortModal`.
  - Топ-100 строк с порционной отрисовкой (по 12 строк за кадр, как в `CareerTransferHistory`).
- **Интерактив по `Enter`:**
  - Игрок чужого клуба → открывает `CareerPlayerActions` (с соблюдением тумана скаутинга для атрибутов и открытой матчевой статистикой):
    - `scout_requested` обрабатывается на месте (`CareerScouting.assign` + `changed.emit()`);
    - `navigate("offer" | "contract", payload)` пробрасывается через `CareerSeasonView.transfer_route_requested` в `CareerHub`, который открывает `CareerTransfersView` на `"offer"` / `"contract"` с `payload["return_route"] = {"tab": "season", "view": ..., "payload": ...}`. Для этого `CareerTransfersView` расширяется полем `_return_route: Dictionary` и сигналом `return_requested(route: Dictionary)`: при закрытии `"offer"` / `"contract"` (если `_return_route` задан) вместо перехода в `PARENT[_current]` испускается `return_requested`, и `CareerHub` возвращает игрока обратно в `SEASON`;
    - в `UNEMPLOYED` `CareerPlayerActions.setup(...)` получает новый флаг **`read_only: bool = true`** (скрывает `show_scout`, `show_shortlist` и блок `_offer_rows()`, оставляя профиль, статистику и единственную строку действия `CLOSE`).
  - Игрок нашего клуба → шлёт `squad_player_requested(player_id)` (переход в `SQUAD › SQUAD CENTRE` с фокусом на `player_id`).
- **Оживление `SCORERS` на `CENTRE` (`CareerHubTableTile`):**
  - `CareerHubModel.table_tile(snapshot, scorers := [])` получает топ-6 бомбардиров основной лиги из `CareerPlayerStatsModel.top_scorers(career, catalog, career.league_id, 6)`.
  - 5 колонок строк `SCORERS` в `CareerHubTableTile`: `#` | герб клуба | `PLAYER` | `APPS` | `G` (по той же 5-колоночной геометрии, что `TABLE`).
  - Переключение точек секций (`TABLE ↔ SCORERS ↔ …`) на `CareerHubTableTile`: кликом мыши, клавишами **`Z / X`** и правым стиком геймпада (**`JOY_AXIS_RIGHT_X`**, deadzone `0.55`, антидребезг до возврата в центр — единый стандарт с переключаемой плиткой `OFFICE`).
  - Действие по **`Enter / A`** при фокусе на `CareerHubTableTile`: при активной секции `TABLE` — открывает `CareerTournamentView`; при активной секции `SCORERS` — переходит на `SEASON › PLAYER STATS` (вкладка `GOALS`, наша лига); при активной любой из оставшихся `SOON`-секций (`FIXTURES`, `TOP TRANSFERS`, `NEW TRANSFERS`) — **no-op**.

---

## 10. Экран `OTHER LEAGUES` (`CareerOtherLeaguesView`)

Файлы: `scripts/ui/career_other_leagues_view.gd`, расширения `career_tournament_view.gd` и `career_tournament_model.gd`.

### 10.1. Расширение `CareerTournamentView` и `CareerTournamentModel`
- **`CareerTournamentView`:**
  - `set_embedded(enabled: bool)` — встроенный режим для `OTHER LEAGUES`: скрывает собственную 152-пиксельную шапку, растягивает область таблиц/сеток на выделенный прямоугольник и разрешает `scroll_step` без полноэкранного `open()`. Для однофазных лиг (`competitions.size() <= 1`) полоса чипов скрыта; для **многофазных лиг** (`competitions.size() > 1`, например `Apertura` / `Clausura` / `Season`) компактная полоса чипов фаз (`36 px`) остаётся видимой сверху встроенного вида и переключается кликом / `Z`/`X` (или `switch_competition(delta)`).
  - `select_competition(competition_id: String)` — программно выбирает нужный турнир при открытии из `FIXTURES` (`T`/`Y`).
- **`CareerTournamentModel`:**
  - `for_world_league(league_state: Dictionary, league_id: String, catalog: TeamCatalog) -> Dictionary` — возвращает полную **screen-модель** `{"competitions": [...], "sections": {...}, "club_id": ""}` для прямой передачи в `CareerTournamentView.setup(model)` (таблицы с зонами из `LeagueRegulations`/`CareerPyramids`, фазы сплитов, группы, сетки плей-офф поверх сохранённого `world_leagues[season_key][league_id]`).
  - `for_archived_league(archive_entry: Dictionary, league_id: String, catalog: TeamCatalog) -> Dictionary` — возвращает полную read-only **screen-модель** `{"competitions": [...], "sections": {...}, "club_id": ""}` из `world_leagues_archive[season_key][league_id]`: рендерит итоговую `table` и многогрупповые `stages[*].tables`, а итоги нокаут-стадий из `decided` (`winner` / `loser`) выводит структурированной заметкой в `section["note"]` (напр. `"Playoff Final: Club A def. Club B"`).

### 10.2. Устройство `CareerOtherLeaguesView`
- **Левая колонка-навигатор (`360 px`):**
  - `MY COUNTRY` (пирамида дивизионов нашей страны; в `UNEMPLOYED` — по `last_league_id`, если пусто — секция скрыта);
  - `TOP LEAGUES` (`GB1`, `ES1`, `IT1`, `L1`, `FR1`, `NL1`, `PO1`, `BRA1`, `ARGC`, `RU1`);
  - `ALL COUNTRIES` (все страны базы с флагами `UiAssets.country_flag` → список лиг страны по тирам с логотипами `UiAssets.league_logo`).
- **Основная область (`1110 px`):**
  - Шапка: логотип лиги, название, страна, тир, `AS OF <career.date>`, переключатель сезонов (`2026/27` и прошлые сезоны из `world_leagues_archive`).
  - Вкладки (`UiTabBar`):
    1. **`STANDINGS`** — встроенный `CareerTournamentView` (`set_embedded(true)`);
    2. **`FIXTURES`** — компонент туров из `CareerFixturesView` + `CareerMatchReportModal` по `Enter` (для архивного сезона — заметка «Match-by-match schedule is archived for completed seasons»);
    3. **`TOP SCORERS`** — компонент таблицы из `CareerPlayerStatsView` (Goals / Assists / Clean Sheets / Discipline + `CareerPlayerActions` по `Enter` в текущем сезоне; для архивного сезона — топ-25 из `leaders`).
- **Индикатор загрузки при первом расчёте лиги:** перед синхронным вызовом `CareerWorldLeagues.ensure_up_to` (однопоточно, безопасно для `TeamCatalog`) включается компактный оверлей `SIMULATING LEAGUE…` и выполняется `await get_tree().process_frame` (кроме `UiTransition.instant`), чтобы кадр успел отрисоваться до расчёта; если данные обновили сейв, вызывается `changed.emit()` (→ `_autosave()`).

---

## 11. `SETTINGS` в карьере (per-save `MATCH OPTIONS` + `AUTOSAVE`) и `UNEMPLOYED`

### 11.1. Контракт `UNEMPLOYED` для всех 6 разделов `SEASON`

| Раздел | Поведение в `UNEMPLOYED` (`club_id == ""`) |
|---|---|
| **`CALENDAR`** | Активен. Скользящий диапазон 12 месяцев (`current_month .. +11 мес.`), клубных матчей нет, видны трансферные окна. Перемотка идёт через `CareerSeason.advance_unemployed` + `CareerAdvance.tick` + `AUTOSAVE`. |
| **`OTHER LEAGUES`** | Полностью активен. `season_key` вычисляется относительно `career.date` (§5.5.2). `MY COUNTRY` берёт `last_league_id` или скрывается. |
| **`TEAM STATS`** | Активен. Открывается на `last_league_id` (фолбэк — `GB1` / первая из `TOP LEAGUES`). |
| **`PLAYER STATS`** | Активен. Вкладки `MY COMPETITIONS` / `MY CLUB` отключены; по умолчанию открыт `OTHER LEAGUES` на `last_league_id` / первой топ-лиге. `CareerPlayerActions` работает в read-only режиме (без скаутинга, шортлиста и трансферов). |
| **`FIXTURES`** | Плитка на лендинге приглушена (`UNAVAILABLE WHILE UNEMPLOYED`, `focus_mode = FOCUS_NONE`). |
| **`SETTINGS`** | Полностью активен (`MATCH OPTIONS` и `AUTOSAVE` работают штатно). |

### 11.2. Расширение `SettingsScreen` для режима карьеры (`scripts/ui/settings_screen.gd`)
- Вызов из `CareerHub`:
  ```gdscript
  _settings_screen.open({
      "career": true,
      "close_on_cancel": false,
      "options": {
          "difficulty": opts["difficulty"],
          "duration": opts["duration"],
          "editable": true,
      },
      "autosave": _career.autosave,
  })
  ```
- **Реконфигурация 7-й плитки (`_tiles[6]` в слоте `(3, 2)` `BentoGrid`):**
  - В режиме `"career": true` слот `_tiles[6]` (занятый `SIDE SELECTION` в прематче/паузе) перенастраивается на плитку-тумблер **`AUTOSAVE`** (без пустой дырки в сетке): заголовок `AUTOSAVE`, подпись `SAVE EVERY DAY` / `MANUAL SAVE ONLY`, крупный бейдж **`ON`** (лайм/зелёный) или **`OFF`** (приглушённый).
  - При `Enter / A` или клике по `_tiles[6]` в карьерном режиме подстраница **не открывается**: значение инвертируется на месте, плитка перерисовывается, испускается новый сигнал **`autosave_toggled(enabled: bool)`**.
- **Маршрутизация ввода в `CareerHub` (строго по паттерну `main_menu.gd:415-427`, без дублирования нажатий):**
  - `CareerHub` держит экземпляр `SettingsScreen` в `Design/SettingsHost` (`z_index = 100`) и флаг `_settings_open`.
  - Пока `_settings_open == true`:
    - `UiNav`-сигналы перенаправляются: `_on_nav_moved` → `handle_nav`, `_on_nav_confirmed` → `handle_confirm`, `_on_nav_cancelled` → `handle_cancel`;
    - в `CareerHub._input(event)` ставится жёсткий гвард **`if not _settings_screen.is_capturing(): return`** — `handle_key` / `handle_joy` / `handle_motion` пробрасываются **только** в режиме захвата клавиш/кнопок ребинда `CONTROLS` (иначе навигация и нажатие `AUTOSAVE` сработают дважды).
- **Хранение:**
  - `GAMEPLAY`, `CONTROLS`, `GRAPHICS`, `AUDIO`, `CAMERA` → глобальный `SettingsStore`.
  - `MATCH OPTIONS` (`match_options_changed`) → записывается в `_career.data["settings"]` и вызывает **`_autosave()`**.
  - `AUTOSAVE` (`autosave_toggled`) → записывается в `_career.data["settings"]["autosave"]` и сразу вызывает **`_save()`** (безусловная запись, чтобы выбранный режим точно зафиксировался на диске).

### 11.3. `_autosave()` vs `_save()` и модалка выхода в `CareerHub`
- Вводятся флаг `_dirty: bool = false` и два метода:
  - `_save() -> bool`: безусловно записывает сейв на диск (`CareerSaveStore.save`); при успехе сбрасывает `_dirty = false` и возвращает `true`, при ошибке диска — `false`.
  - `_autosave() -> bool`:
    - если `_career.autosave == true` → вызывает `return _save()`;
    - если `_career.autosave == false` → выставляет `_dirty = true` и **возвращает `true`** (чтобы не прерывать цепочки `if not _play_current_match(): return`, завершение промотки и старт нового сезона).
- Все автоматические сохранения в `CareerHub` (тики `CENTRE` и `CALENDAR`, матчи, состав, трансферы, Inbox, смена сезона, открытие `OTHER LEAGUES`, изменение `MATCH OPTIONS`) переводятся на `_autosave()`.
- **Обязательная правка `CareerTransfersView._on_changed()` (`scripts/ui/career_transfers_view.gd:343-350`):** убрать прямой вызов `store.save(_career)` из `_on_changed()`, оставив сохранение за `CareerHub._on_transfers_changed()` → `_autosave()`, иначе действия в `TRANSFERS` обходили бы `AUTOSAVE = OFF`.
- **Выход (`Esc` с `CENTRE`, `_exit()`):**
  - Если `_career.autosave == true` → вызывает `_save()` и выходит в главное меню.
  - Если `_career.autosave == false` и `not _dirty` → выходит сразу без диалога.
  - Если `_career.autosave == false` и `_dirty == true` → открывает `UiModal.open("UNSAVED CHANGES\n\nAutosave is off. Save your career before leaving?", actions)` с тремя кнопками **`SAVE & EXIT`** / **`EXIT WITHOUT SAVING`** / **`CANCEL`** (с `UiNav.push_modal()` и флагом `_exit_modal_open`).

---

## 12. Инварианты и бюджет производительности

1. **Неизменность прошлого:** результат любого матча с `date <= simulated_through` в `world_leagues` никогда не пересчитывается.
2. **Детерминизм:** все генераторы используют только сидированный `CareerRng` / `RandomNumberGenerator` от `career.seed + season_key + comp_id + fixture_id`.
3. **Баланс пирамид:** при прокрутке любой границы `world_league_rosters` размер (`size`) каждой лиги сохраняется, дубликаты клубов внутри страны невозможны.
4. **Чистота read-моделей и состава:** read-модели не мутируют `career.data`; временные автозамены в `CareerCalendarSim` не мутируют `career.lineup` / `career.bench_order`.
5. **Размер сейва:** 1 открытая лига текущего сезона ≈ 180–260 КБ JSON; после архивации на смене сезона ≈ 15 КБ.

---

## 13. План поэтапной реализации

| Этап | Содержание | Основные файлы |
|---|---|---|
| **Этап 1** | Per-save `settings` (`difficulty 0.6..1.0`, `duration`, `autosave`), полная нормализация новых блоков в `Career.from_save()`, режим `"career": true` в `SettingsScreen` (слот `_tiles[6]` → тумблер `AUTOSAVE`), `_autosave()` (возврат `true` при `OFF`) vs `_save()`, удаление прямого `store.save` в `CareerTransfersView._on_changed()`, маршрутизация ввода `SettingsScreen` с гвардом `is_capturing()` и `UiModal` несохранённого выхода в `CareerHub`. | `career.gd`, `career_factory.gd`, `settings_screen.gd`, `career_transfers_view.gd`, `career_hub.gd` |
| **Этап 2** | `goals_conceded` и база минут `120`/`90` в `CareerCondition` + фикс `comp_id` и `verdict["sacked"]` в `CareerHub._play_current_match`; `CareerMatch.build_match_simulation` с поддержкой `et: Dictionary` (`91..120`); `CareerMatchEvents` (компактные события AI и своих матчей + `record_ai_fixture` строго после `settle_ties`); `CareerWorldLeagues` (window-aware `season_year_of`/`season_key_for`/`season_end_for`, ленивая инкрементальная симуляция с единым `CareerJobs.season_start_covering`, `world_league_rosters` + `world_pyramid_rolled: int` с атомарной прокруткой нашей страны и ленивой прокруткой чужих, фикс `old_season_start`/`old_season_year` в `next_season`, интеграция в `CareerWorld`/`CareerSeason`/`CareerJobs.switch_club`, архивация); `CareerTeamStatsModel`, `CareerPlayerStatsModel` (`CareerWorldMarket.current_club_id(career, pid, fallback)`). | `career_condition.gd`, `career_match.gd`, `career_match_events.gd`, `career_world_leagues.gd`, `career_world.gd`, `career_season.gd`, `career_jobs.gd`, `league_regulations.gd`, `career_team_stats_model.gd`, `career_player_stats_model.gd` |
| **Этап 3** | Вкладка `SEASON` в `CareerHubModel` / `CareerHub` (роутинг по `tab_id`, гварды `_season_overlay()` / `_settings_open` в `_input()` и `_on_nav_*()`) и хост `CareerSeasonView` с 6-плиточным лендингом, полным набором сигналов и `UNEMPLOYED`-режимом. | `career_hub_model.gd`, `career_hub.gd`, `career_season_view.gd` |
| **Этап 4** | `UiCalendarLocale` (CLDR по полной локали с территорией), `CareerCalendarSim` (строгий пайплайн дня + `settle_ties` до `record_ai_fixture` + постматчевые хуки `Finances`/`Summary`/`Board`/`Inbox` + `CareerJobs.enter_unemployed` при `verdict["sacked"]` + 2-аргументный `advance_unemployed`), `CareerCalendarView` (сетка, мгновенный счёт на ячейке, `Simulation Summary` с `OPEN INBOX`/`CLOSE`) и `CareerMatchReportModal`. | `ui_calendar_locale.gd`, `career_calendar_sim.gd`, `career_calendar_view.gd`, `career_match_report_modal.gd` |
| **Этап 5** | `CareerFixturesView`, `CareerTeamStatsView`, `CareerPlayerStatsView` (с фильтром `F`, сортировкой `S`, `CareerPlayerActions` с `read_only` в `UNEMPLOYED` и `CareerTransfersView._return_route` для возврата в `SEASON`) + оживление `SCORERS` на `CareerHubTableTile` (5 колонок, `Z`/`X` и правый стик + переход по `Enter`, no-op на `SOON`). | `career_fixtures_view.gd`, `career_team_stats_view.gd`, `career_player_stats_view.gd`, `career_player_actions.gd`, `career_transfers_view.gd`, `career_hub_table_tile.gd` |
| **Этап 6** | Расширения `CareerTournamentView.set_embedded` (с сохранением полосы фаз для многофазных лиг)/`select_competition` и `CareerTournamentModel.for_world_league`/`for_archived_league` (полная screen-модель + `decided` в `note`); экран `CareerOtherLeaguesView` (Страна → Лига, `STANDINGS`/`FIXTURES`/`TOP SCORERS`, архив сезонов, индикатор загрузки). | `career_tournament_view.gd`, `career_tournament_model.gd`, `career_other_leagues_view.gd` |
| **Этап 7** | Полный набор headless-тестов, живой UI-прогон (1920×1080) и обновление `docs/wiki/карьера.md`. | `tests/check_career_season_*.gd`, `docs/wiki/карьера.md` |

---

## 14. Тестирование и критерии приёмки

Все тесты запускаются через `godot --headless --path . -s res://tests/<name>.gd` и обязаны завершаться с `0 failures`:

1. `tests/check_career_settings.gd` — per-save `difficulty` (`0.6..1.0`, дефолт `0.8`), `duration`, `autosave`; `from_save()` round-trip; ленивые дефолты старых v2-сейвов; мгновенный тумблер `AUTOSAVE` в слоте `_tiles[6]`; `_autosave()` возвращает `true` при `OFF` и не пишет на диск; `UiModal` `UNSAVED CHANGES` при выходе с `_dirty == true` и отсутствие модалки при `not _dirty`.
2. `tests/check_career_world_leagues.gd` — `CareerMatchEvents` (детерминизм с `season_key`/`comp_id`, валидные 10 ролей, соответствие счёту, `et: Dictionary`, `clean_sheets`, `goals_conceded`, `yr`); `CareerWorldLeagues.ensure_up_to` (ленивое создание, инкрементальная досимуляция без переписывания старых матчей, влияние AI-трансферов); согласованность `next_season(old_season_start)` с `CareerWorld.world_season` и `CareerSeason.transition`; межсезонная прокрутка пирамид `world_league_rosters` (eager и lazy catch-up, сохранение размеров лиг и отсутствие дубликатов); перенос лиги при `switch_club`; компактная архивация в `world_leagues_archive`.
3. `tests/check_career_season_stats.gd` — `CareerCondition` с `goals_conceded` и корректным `comp_id`; слияние статистики перешедших игроков в `CareerPlayerStatsModel` без двойного счёта; все 3 среза и `STREAK`/`AVG OVR` (топ-11) в `CareerTeamStatsModel`; все 5 категорий и `GA/90` в `CareerPlayerStatsModel`; `SCORERS` топ-6 на `CENTRE`.
4. `tests/check_career_calendar_sim.gd` — `UiCalendarLocale` (`en_US` → `SUN`, `ar_EG` → `SAT`, `en_GB`/`ru_RU` → `MON`); `CareerCalendarSim` (игнор `stops_sim` Inbox и `CareerIntro`, порядок `recover_condition` → `build_auto_setup`, сохранность `career.lineup`, постматчевые хуки `Finances`/`Summary`/`Board`/`Inbox`/`journal`, экстренная остановка при увольнении `TRUST < 30`, `UNEMPLOYED` 12-месячная промотка, ежедневный `_autosave()`, остановка на `season_end` и ручная отмена).
5. `tests/check_career_season_ui.gd` — вкладка `SEASON` по `tab_id`, гварды клавиши `S` в подэкранах, навигация по 6 плиткам, `CALENDAR` (счёт на ячейке сразу после шага дня, `Simulation Summary`, `CareerMatchReportModal`), `FIXTURES` (`BY ROUND` многостадийных лиг/кубков + `T` → `CareerTournamentView`), `TEAM STATS`, `PLAYER STATS` (`F` фильтр, `S` сортировка, `CareerPlayerActions` → `TRANSFERS`/`SQUAD`), `OTHER LEAGUES` (`set_embedded`, архив сезонов), `CENTRE` `SCORERS` (`Z`/`X` + `Enter`), и полный прогон в `UNEMPLOYED`.
6. **Живой прогон (non-headless):** визуальная проверка раскладки 1920×1080 всех экранов `SEASON`, плавность пошаговой перемотки в `CALENDAR`, работа `SettingsScreen` + `AUTOSAVE` и отсутствие регрессий в существующих `tests/check_career_*.gd`.
