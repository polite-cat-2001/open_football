# Пакет матча

**Статус на 2026-11-04:** выбранные команды и формы доходят до C++ готовым пакетом; C++ строит
матч из пакета и **не читает базу для матча**. Тикет —
`.scratch/gpf-game-shell/issues/06-paket-matcha-vybrannye-komandy.md`; каталог — [[team-catalog]],
статы/формация — [[stats-formation]], runtime — [[gdextension-port]].

## Поток

`Start Match` → `scenes/controller_select.tscn` (сторона/устройство) → `scenes/team_select.tscn`
(`TeamSelectView`: две карточки HOME/AWAY с блоками Country/Team/Competition) →
`scenes/kit_select.tscn` (`KitSelectView`: формы + 3D-превью) → `scenes/prematch.tscn`
(`MatchHubView`: колонки стартовых, scoreboard, команды Start/Game plan/Options/Exit) →
`scenes/gpf_slice.tscn`. Кнопка `Select Teams` ведёт сразу в team select. Экран выбора команд
читает базу лениво; хаб и пакет по-прежнему читают только выбранные составы
([[team-catalog]]).

- `scripts/ui/prematch.gd` — тонкий адаптер общего `MatchHubView`: строит пакет через
  `MatchPackage` и кладёт его в `ShellState.match_package`. Колонки показывают 11 стартовых
  из `MatchLineup`, `TEAM MANAGEMENT` открывает `GpfGamePlan` ([[gdextension-port]]),
  `MATCH OPTIONS` — difficulty + match length (5/7/10/12/15 минут реального матча), `EXIT` — выход
  в главное меню, `START MATCH`
  собирает пакет. В local 2P Start начинает матч с одного нажатия (общее подтверждение — READY
  в плане игры); в сети оба пира жмут Start и host стартует при 2/2. Формы выбираются отдельным
  экраном до хаба и лежат в `ShellState.kit_home/kit_away`.
- `scripts/match/gpf_game_plan.gd` (`GpfGamePlan`) — порт `GamePlanPage`, один экран для хаба и
  паузы матча: карточки на поле, скамейка, курсор, секции Tactics/Positions/Roles/Size. В премате
  Positions правит `scripts/data/match_lineup.gd` (`MatchLineup`): первый игрок запоминается, второй
  меняется с ним местами. В матче — очередь замен через C++-мост (см. [[gdextension-port]]).
- `scripts/match/gpf_slice.gd` берёт пакет из `ShellState` и вызывает
  `GpfRuntimeNode.set_match_package(pkg)` до `restart_match_async()` (headless — до синхронного
  `restart_match()`). Встроенных команд нет: без пакета
  сцена матча возвращает в выбор команд. `Start match` в хабе собирает пакет заново, старый не
  переиспользуется.
-   `GpfRuntimeNode` хранит `TeamDataRaw` обеих команд в памяти процесса, поэтому F4 и меню «начать
  заново» перезапускают матч с тем же пакетом без повторного чтения базы (новый `START MATCH` из
  хаба собирает пакет заново).

## Редактор состава (`MatchLineup`)

`MatchLineup.from_squad(squad)` берёт состав из `TeamCatalog.load_squad()`: первые 11 игроков —
стартовые (в порядке формации), следующие 7 — матчевая скамейка, остальные — резерв. Модель умеет:

- `set_starter(slot, player_id)` — поставить игрока со скамейки/резерва в слот (стартовый уходит
  на его место) или поменять местами двух стартовых;
- `swap_players(a, b)` — поменять местами любую пару: двух стартовых, двух запасных, двух
  резервных, запасного с резервным или стартового с запасным/резервным;
- `clear_slot(slot)` — снять стартового (для проверки невалидных состояний);
- `move_position(slot, Vector2)` — перетащить точку на схеме, координаты клампятся в -1..1 и
  пишутся и в `position`, и в `database_position`;
- `validate()` — ровно 11 стартовых, bench не больше 7, без дублей, все из состава, 11 слотов
  формации, слот с ролью `GK` не пустой, сумма starters + bench + reserve равна составу. Полевого
  игрока в рамку ставить можно (как в реальном футболе) — он просто будет играть на позиции
  вратаря со своими статами; `warning()` предупреждает об этом, не блокируя `START MATCH`.
  Ошибка — текст для UI, он же блокирует `START MATCH`.

`MatchPackage.build(..., lineups)` принимает `{"home": MatchLineup, "away": MatchLineup}`.
Стартовые пишутся в `players` **первыми**, скамейка — после, резерв — последним: C++ активирует
первых 11 в порядке пакета (`Team::Team`), поэтому на поле выходят выбранные игроки. `formation`
берётся из модели (роли и перетащенные позиции); `players` по-прежнему содержит весь состав,
чтобы работали замены; `GpfGamePlan` в матче скрывает резерв по id из пакета. Невалидная модель
отклоняется и на уровне билдера (`"Home lineup: ..."`).

## Схема пакета

`scripts/data/match_package.gd` (`MatchPackage`), версия 1:

```
{
  version: 1,
  options: { duration: float(0..2), difficulty: float(0..1) },
  home: team, away: team
}
team = {
  database_id, league_id, country_id, name, short_name, league,
  career_logo, logo_url, kit_url,
  kit: {id, shirt, shorts, pattern, pattern_color},   # выбранная форма стороны
  color1/color2: Vector3,                    # те же значения, что GetVectorFromString
  formation_xml, formation_factory_xml, tactics_xml, tactics_factory_xml,
  formation: [ { role, database_position: Vector2, position: Vector2 } × 11 ],
  roles: [ slot × 6 ],                       # captain/penalty/free kicks/corners (C++ e_TeamRole)
  players: [ { database_id, first_name, last_name, role, skin_color, hair_style,
               hair_color, height, strong_foot, tm_id, stats{22} } ]
}
```

- Пакет несёт **весь состав** (не только стартовые 11): C++ создаёт и запасных, чтобы работали
  замены; активны первые 11 по `formationorder`.
- `stats` — итоговые статы из `PlayerStats` ([[stats-formation]]), их C++ использует напрямую.
  Если карта пустая/неполная, `PlayerData::Init` добирает недостающие значения из `profile_xml`
  (защита от старых пакетов).
- `formation[].position` — уже нормализованная Godot-версией `Formation` позиция; C++ берёт её
  как есть (`TeamData::InitFromRaw` использует `raw.formation`, если там ровно 11 слотов). Без
  формации C++ парсит `formation_xml`, как раньше.
- `logo_url`/`kit_url` уже с префиксом `databases/default/`, как их отдавал C++-загрузчик из базы;
  матчевые гербы (`UiAssets.package_crest`) используют тот же единый источник, что меню и карьера
  (`career_logo` → `raster/teams_emblems/<id>.png`, флаги сборных по `league_id == "NAT"` +
  `country_id`, явный `logo_url`).
- `options.duration` — оригинальный `match_duration` (часы идут в `1/(0.2*d+0.05)` раз быстрее
  реального времени; UI показывает минуты: 5/7/10/12/15, дефолт 10 → `d ≈ 0.306`; конверсия —
  `MatchPackage.duration_from_minutes`/`minutes_from_duration`), `options.difficulty` —
  `match_difficulty`; C++ применяет их к конфигу перед созданием `Match`.
- Выбор китов живёт в `ShellState.kit_home/kit_away` (полные спеки из `KitCatalog`) и уходит в
  `team.kit`. `GpfActors` применяет `KitTexture` (kit-shader на UV-атласе) к поверхностям
  `gpf_kit`, поэтому в матче видны выбранные формы, а не только цвета. C++ пакет читает как раньше и
  дополнительные поля не ломают `MatchData`; сами киты — презентационный слой Godot.

## C++-сторона

Изменения в чекауте GameplayFootball `of_port`:

- `PlayerDataRaw.stats` — готовые статы; `TeamDataRaw.formation` — готовые роли/позиции;
  `MatchData(TeamDataRaw&, TeamDataRaw&)` строит модель без SQL.
- `GpfRuntimeNode::set_match_package(Dictionary)` валидирует пакет (2 команды, 11 слотов формации,
  ≥11 игроков, непустые статы) и складывает в `TeamDataRaw`; `start_match()` требует пакет, иначе
  возвращает `false` с `last_error`. Legacy-путь `MatchData(int, int)` в мост больше не подключён.
- `MatchData` создаётся в `start_match` из пакета; `TeamData(int)`/`PlayerData(int)` (чтение базы)
  остаются только для меню самого оригинала.
- `debug_get_formation(team_id)` отдаёт роли/позиции из живого `TeamData` — им проверяется, что на
  поле расстановка из пакета.

## Карьерный пакет и сетевой кодек (2026-12-22)

- **`TeamCatalog` гидратация:**
  - `load_team_tactics(team_id)` — точечный rowid-запрос в `teams` (`formation_xml`, `formation_factory_xml`, `tactics_xml`, `tactics_factory_xml`, `short_name`).
  - `load_match_players_by_ids(ids)` — пакетный rowid-запрос в `players` (`skin_color`, `hair_style`, `hair_color`, `height_m`, `strong_foot`, `base_stat`, `age`, `profile_xml`, `firstname`, `lastname`).
- **`MatchPackage.build_from_career(catalog, career, ctx, lineups, options, kits)`:** строит пакет версии 1 для карьерного 3D-матча. Отличия от `build()`:
  - Берёт составы из `CareerSquad.roster(..., true)` (учитывает трансферы `club_deltas` и воспитанников академии `>= 900_000_001`, конвертируемых через `CareerPlayers.to_match_player` с `clampf(height, 1.4, 2.3)` и сохранением `tm_id = 0`).
  - Добавляет каждому игроку `base_stat`, `fatigue` (`0..100`), `blocked` и `unavailable_reason` (`""|"injury"|"suspension"`); заблокированные игроки всегда остаются в хвосте `reserve` (в т.ч. в `MatchLineup.apply_plan()`).
  - Добавляет на верхнем уровне `"career": true`, `"rules"` (`allow_draw`, `tiebreak_method`, `is_second_leg`, `leg1_home`, `leg1_away`, `away_goals`, `away_goals_extra_time`) и `"fixture_meta"` (`fixture_id`, `competition_id`, `competition_name`, `round`, `round_label`, `date`, `own_side`), а в `home`/`away` сохраняет `tm_id` клуба для `KitCatalog.kits_for()`.
- **`CareerPayloadCodec` (`scripts/career/career_payload_codec.gd`):** компактный JSON-кодек для LAN v29 (`e_NetMessage_CareerPayload = 22`, лимит 512 КБ, без данных сейва остальной карьеры):
  - `encode(pkg)` — сериализует `fixture_meta`, `rules`, `options`, `home`/`away` (`Vector3`/`Vector2` → массивы, `bench_ids`, `fatigue`, `blocked`, `unavailable_reason`).
  - `decode_teams(json)` — метаданные клубов (`home`/`away`/`own_side`) для `ShellState`, `SideSelectView`, `KitCatalog`.
  - `decode_lineups(json)` — строит `MatchLineup` обеих команд с `base_stat`, `available`/`injury`/`suspension` без единого запроса к SQLite.
  - `decode_package(json, local_kits)` — восстанавливает типизированный пакет (`Vector3`/`Vector2`/`int`, `"career": true`, `"rules"`, `"fixture_meta"`) с локально выбранными комплектами форм.

## Случайная последовательность

C++ больше не тратит `random(1,4)` на выбор цвета кожи при чтении базы (по одному на игрока,
включая запасных) — эти значения теперь приходят из пакета. Как и раньше, мост делает
`blunted::randomize(seed)` прямо перед созданием матча, поэтому *после* reseed поток RNG прежний;
сдвиг — в потреблении до reseed, плюс сама игра могла пойти иначе из-за чуть других значений
`float`/`double` в статах и формации (проверка геймплея — тикет 07). В standalone-игре без
per-match reseed удаление этих вызовов сдвигает поток явно.

## Проверка

```
godot --headless --path . -s res://tests/check_match_package.gd      # схема, статы, позиции, опции, дефолтные киты
godot --headless --path . -s res://tests/check_kit_select_ui.gd      # формы → ShellState → пакет
godot --headless --path . -s res://tests/check_kit_texture.gd       # specs → kit-shader/UV-атлас → gpf_kit
godot --headless --path . -s res://tests/check_prematch_lineup.gd    # состав/скамейка/позиции → C++
godot --headless --path . -s res://tests/check_gpf_match_package.gd  # C++: имена, 22 игрока, счёт, часы, формация
godot --headless --path . -s res://tests/check_prematch_ui.gd        # выбор → хаб → правка состава → матч
godot --headless --path . -s res://tests/check_prematch_vote.gd      # 2P start vote
godot --headless --path . -s res://tests/check_match_hub_view.gd     # геометрия/ввод общего хаба
godot --headless --path . -s res://tests/check_career_match_context.gd # гидратация, карьерный пакет, CareerPayloadCodec, resolve_rules
```

Регресс: `check_gpf_match_cycle`, `check_gpf_full_match`, `check_gpf_90_winner`,
`check_gpf_rematch`, `check_gpf_setpieces` (все сценарии), `check_gpf_shootout`,
`check_gpf_game_shell`, `check_gpf_slice_ui` — PASS.

Тесты `check_gpf_*` собирают пакет тем же `MatchPackage` через `tests/match_package_fixture.gd` и
передают его в runtime до `start_runtime_now()`; `check_gpf_full_match`/`90_winner` дополнительно
выравнивают счёт в концовке, потому что с новыми данными AI-vs-AI больше не заканчивает матч
ничьей/нужным счётом гарантированно.
