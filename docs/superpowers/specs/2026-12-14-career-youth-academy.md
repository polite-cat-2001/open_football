# Career Youth Academy & Youth Scouting — v1

Status: ready for implementation (audit passed), 2026-12-14.
Зависимости: `docs/superpowers/specs/2026-12-14-career-inbox.md` (Этап 1 — Почтовый ящик), `scripts/career/career_scouting.gd`, `scripts/career/career_squad.gd`, `scripts/career/career_world_market.gd`, `scripts/career/career_search.gd`, `scripts/career/career_condition.gd`.

## Проблема

Вкладка `ACADEMY` в карьерном хабе сейчас является плейсхолдером (`SECTION IN PROGRESS`). В карьере нет механизма поиска, выращивания и перевода в основу молодых воспитанников, а все игроки ограничены статичным составом read-only `database.sqlite` без генерации новых талантов и роста статов.

## Цели и границы (Scope / Non-Goals)

**Входит в v1:**
- Реестр процедурно сгенерированных игроков в сейве карьеры (`generated_players` + единый слой чтения `CareerPlayers`) с полной интеграцией во все системы карьеры: состав клуба, `Game Plan`, симуляцию матчей, поиск игроков, шортлист, историю трансферов, мировой рынок, оферты, контракты и адаптер `to_match_player` для `MatchPackage`.
- Раздел `ACADEMY` в хабе с двумя крупными плитками: слева `YOUTH ACADEMY` (подписанные воспитанники), справа `YOUTH SCOUTS` (молодёжные скауты и отчёты).
- 3 слота молодёжных скаутов (1 стартовый базовый бесплатно + найм из обновляемого раз в месяц пула), бесплатная отправка на задания (регион → страна, 8 типов поиска, длительность 3/6/9 мес.), отзыв (`Recall`) и увольнение (`Dismiss`).
- Ежемесячные отчёты с туманом скаутинга (диапазоны OVR, `POT` и всех 22 статов), сужением диапазонов при наблюдении и риском перехвата талантов ИИ-клубами (перехваченный игрок попадает в реальный состав этого клуба).
- Молодёжная академия: 3–4 стартовых местных юниора, лимит 16 мест, мгновенное подписание на фиксированную зарплату (`€500/нед` с проверкой зарплатного фонда), точные OVR и 22 стата + сужающийся диапазон `POT`, ежемесячный рост статов/OVR к потенциалу (в академии без штрафа за отсутствие минут; после перевода в основу — с учётом игровых минут), перевод в основу с 16 лет в любой день сезона (с проверкой `wage_fund_ok`), отчисление (`Release`) и интерактивный ультиматум в 18 лет через `PLAYER CHAT`.

**Не входит в v1 (Non-Goals):**
- Ручные планы тренировок, переобучение позиций, мини-игры тренировок и молодёжная лига U19.
- Прогрессия/деградация существующих реальных игроков из `database.sqlite` (ежемесячный рост применяется только к игрокам из `generated_players`).
- Генерация растровых портретов (используется стандартный силуэт-плейсхолдер `CareerPlayerCard` / `CareerPlayerPane`).
- Подключение 3D-матча (`MatchPackage`) к кнопке `PLAY` карьерного хаба (сейчас `CareerHub._on_play_pressed` симулирует матч через `CareerSeason.play_next_match`; спека поставляет готовый адаптер `CareerPlayers.to_match_player` на будущее).

## Ключевые решения и обоснование

- **Положительные ID `>= 900_000_001`:** `CareerPlan`, `CareerScouting`, `CareerSearch`, `CareerIncomingOffers` проверяют `is_valid_int()` и `int(id) > 0`; высокий диапазон исключает пересечение с `players.id` в SQLite (~125 тыс. строк) и не ломает существующие проверки.
- **Каноническая шкала `TeamCatalog` (`stats 1..99`, `height` в см, `citizenship`/`position_other` как `Array`):** гарантирует полную совместимость с `CareerPlayerPane`, `CareerSquad`, `CareerSearch`, `CareerWorldMarket` без ветвлений по формату; конверсия в `0.01..1.00` и метры вынесена в один адаптер `CareerPlayers.to_match_player`.
- **Перехват с `months_observed >= 2` и `stops_sim = false`:** гарантирует игроку минимум одну остановку промотки на ежемесячном отчёте (шанс подписать таланта) до того, как его сможет увести ИИ-клуб; сам перехват — информационное последствие, поэтому не прерывает промотку.
- **Сохранение отчётов при `Recall` / `Dismiss` и срок `ends_at + 30`:** игрок не теряет уже оплаченную работу скаута в день завершения миссии или замены скаута.
- **Проверка `wage_fund_ok` и для академии, и для перевода в основу:** молодёжная зарплата `€500/нед` учитывается в зарплатном фонде клуба; бедный клуб не может бесконтрольно раздувать состав и должен планировать бюджет под перевод воспитанника (в ультиматуме остаётся `ASK TO WAIT` на 45 дней, чтобы освободить бюджет).

## Сквозной фундамент: сгенерированные игроки (`CareerPlayers`)

### Хранение и ID
В `career.data` добавляются поля (нормализуются в `Career.from_save()`, чтобы `float → int` после `JSON.parse_string()` не ломали round-trip):
- `"next_generated_player_id": 900000001` (`int`, монотонный счётчик).
- `"generated_players": { "<id>": { ... } }` — реестр всех активных сгенерированных игроков (в отчётах скаутов, в академии, переведённых в нашу основу и перехваченных ИИ-клубами).

При удалении игрока (отклонён в отчёте, истёк отчёт со статусом `"available"`, выгнан `Release` из академии или ушёл сам в 18 лет) его запись удаляется из `generated_players`.

### Каноническая схема записи `generated_players["900000001"]`
Полностью совпадает со схемой `TeamCatalog._career_player_from_row`:

```json
{
  "id": "900000001",
  "generated": true,
  "firstname": "Mateo",
  "lastname": "Silva",
  "name": "Mateo Silva",
  "birth_date": "2011-04-12",
  "citizenship": ["Spain"],
  "country_id": "157",
  "role": "CM",
  "career_role": "CM",
  "position": "Central Midfield",
  "position_other": [],
  "archetype": "playmaker",
  "height": 176,
  "height_cm": 176,
  "weight": 68,
  "foot": "Right",
  "strong_foot": 0,
  "weak_foot": 3,
  "skill_moves": 3,
  "skin_color": 2,
  "hair_style": "short01",
  "hair_color": "brown",
  "photo": 0,
  "base_stat": 0.59,
  "overall": 59.0,
  "pot": 84.0,
  "market_value": 450000,
  "stats": {
    "mental_calmness": 62.0,
    "mental_vision": 65.0
  },
  "last_growth_date": "2026-07-01",
  "promoted_at": ""
}
```

- `stats`: все 22 ключа `PlayerStats.STAT_NAMES` в шкале **`1.0..99.0`** (как в `open_football.sqlite` и `TeamCatalog._career_player_from_row`).
- `height` и `height_cm`: целые **сантиметры** (`int`, например `176`).
- `citizenship` и `position_other`: **`Array[String]`** (`["Spain"]`, `[]`).
- `position`: строго каноническое полное название из `CareerSearch.POSITION_GROUP` (`"Goalkeeper"`, `"Centre-Back"`, `"Left-Back"`, `"Right-Back"`, `"Defensive Midfield"`, `"Central Midfield"`, `"Attacking Midfield"`, `"Left Midfield"`, `"Right Midfield"`, `"Left Winger"`, `"Right Winger"`, `"Striker"`, `"Centre-Forward"`).
- `hair_style`: строго из `GpfActors.HAIR_STYLES` (`["bald", "short01", "short02", "medium01", "medium02", "long01"]`).
- `hair_color`: строго из `GpfActors.HAIR_COLORS` (`["black", "blonde", "brown", "darkblonde", "red"]`).
- `photo = 0` — UI рисует стандартный силуэт и не ищет файл портрета.
- `base_stat = clampf(overall / 100.0, 0.01, 1.0)` — обновляется синхронно с `overall`.

### Шов `CareerPlayers` (`scripts/career/career_players.gd`)

Единый слой доступа поверх `generated_players` и `TeamCatalog`:
- `CareerPlayers.by_id(career, catalog, player_id, with_stats := true) -> Dictionary`:
  - Сначала ищет `str(player_id)` в `career.data.get("generated_players", {})`. Если найден — возвращает копию с динамически вычисленными `"age": CareerSearch.age_from_birth_date(birth_date, career.date)` и `"team_id": int(CareerWorldMarket.current_club_id(career, id, "0"))`.
  - Иначе вызывает `catalog.career_player(int(player_id), with_stats)`.
- `CareerPlayers.by_ids(career, catalog, ids, with_stats := true) -> Array`: разделяет `ids` на сгенерированные и базовые (`catalog.career_players_by_ids`).
- `CareerPlayers.facts(career, catalog, ids, today) -> Dictionary`: возвращает `{id: {role, age, height, name}}` поверх `catalog.career_player_facts` + `generated_players` (нужно для `CareerTransfers.history_rows`).
- `CareerPlayers.to_match_player(player: Dictionary) -> Dictionary`: адаптер для `MatchPackage` / C++ runtime (делит `height` на `100.0` → метры и каждый из 22 `stats` на `100.0` → `0.01..1.00`).

**Полный список точек подключения `CareerPlayers`:**
- `CareerSquad.roster` → `CareerPlayers.by_ids` в `CareerWorldMarket.effective_players`.
- `CareerSquad.ensure_finances` и `CareerSquad.rollover_values` → для `player.get("generated", false)` возраст всегда берётся через `CareerSearch.age_from_birth_date(birth_date, career.date)` (без слепого `+1` в `player_ages`), а `market_value` пересчитывается нашей формулой.
- `CareerWorldMarket`: `player_by_id(catalog, player_id, career: Career = null)` (опциональный 3-й параметр для обратной совместимости с тестами) и `_load_squads` читают добавленных через `club_deltas` сгенерированных игроков через `CareerPlayers.by_id` / `by_ids`.
- `CareerTransfers`: `toggle_shortlist`, `history_rows` (`CareerPlayers.facts`), `_history_row`.
- `CareerSearch.profile` (ранее ошибочно названный `player_detail`), `CareerScouting`, `CareerIncomingOffers`, `CareerTransferOffers`, `CareerTransferContracts` (`_join_squad`, `_squad_players`), `CareerSquadActions` (`_squad`, `_ensure_numbers`), `CareerPlan`.
- UI-экраны действий игрока: `career_negotiation.gd`, `career_release.gd`, `career_shirt_number.gd`.

### Точный алгоритм `CareerSearch.search` со сгенерированными игроками
В поиск попадают только сгенерированные игроки, **состоящие в реальном клубе** (`career.player_ids` или `club_deltas[*]["in"]`) — игроки в молодёжной академии и неподписанные находки скаутов в поиск **не попадают**.

Алгоритм пагинации без рассинхрона границ и `total`:
1. Отфильтровать активных клубных `generated_players` по тем же `filters` (`name`, `group`, `position`, `age_min/max`, `citizenship`, `country`, `league`, `club`, `foot`, `height_min/max`, `status`) → список `gen_matches` размера `G` (в реальной карьере обычно `0..50` игроков).
2. SQLite-запрос выполняется для `COUNT(*)` (`sql_total`) и расширенного окна:
   - `sql_offset = max(0, offset - G)`
   - `sql_limit = page_size + G + (offset - sql_offset)` (но не меньше `page_size + G`)
3. Строки окна SQLite и `gen_matches` преобразуются в единый формат строк и объединяются стабильной сортировкой по тем же `sort` / `direction` / nulls-last / tie-breaker (`id ASC`).
4. Вычисляется индекс начала страницы внутри объединённого окна `slice_start = offset - sql_offset`:
   - `page_rows = merged.slice(slice_start, slice_start + page_size)`
   - `total = sql_total + G`
   - `has_more = offset + page_rows.size() < total`

*(Так как `G` — это десятки строк, а не тысячи, расширение окна на `+G` стоит < 1 мс и даёт математически точную пагинацию на любой странице `offset >= 0`.)*

## Молодёжные скауты и миссии (`CareerYouthScouting`)

Хранятся в `career.data["youth_scouting"]`:

```json
"youth_scouting": {
  "scouts": [
    {
      "id": "yscout-1",
      "name": "Tomasz Kowalski",
      "nationality": "Poland",
      "experience": 1,
      "judgement": 2,
      "price": 150000,
      "hired_at": "2026-07-01"
    }
  ],
  "pool": [ ... ],
  "pool_month": "2026-07",
  "next_scout_seq": 2,
  "missions": {
    "yscout-1": {
      "scout_id": "yscout-1",
      "region_id": "south-europe",
      "country_id": "157",
      "country_name": "Spain",
      "archetype": "technically_gifted",
      "duration_months": 6,
      "reports_sent": 1,
      "started_at": "2026-07-05",
      "next_report_at": "2026-08-04",
      "ends_at": "2027-01-01"
    }
  },
  "reports": [
    {
      "player_id": "900000005",
      "scout_id": "yscout-1",
      "scout_name": "Tomasz Kowalski",
      "country_id": "157",
      "country_name": "Spain",
      "found_at": "2026-08-04",
      "expires_at": "2027-01-31",
      "months_observed": 1,
      "acknowledged": false,
      "status": "available",
      "poached_by_club_id": "",
      "poached_by_club_name": "",
      "poached_at": "",
      "estimate": {
        "ovr_min": 52, "ovr_max": 64,
        "pot_min": 74, "pot_max": 92,
        "stats": {
          "mental_calmness": [48, 66]
        }
      }
    }
  ]
}
```

### Слоты, инициализация, найм, отзыв и увольнение
- `MAX_YOUTH_SCOUTS = 3`.
- **Инициализация:**
  - Новая карьера: `CareerFactory.create()` вызывает `CareerYouthScouting.ensure_initialized(career, catalog)` (1 бесплатный стартовый скаут: `experience` и `judgement` ∈ `{1, 2}`, сумма `2..3`, детерминированно от `career.seed`) и `CareerYouthAcademy.ensure_initialized(career, catalog)` (3–4 стартовых юниора).
  - Старые v2-сейвы без этих ключей: `CareerHub._ready()` однократно вызывает оба `ensure_initialized` при открытии сейва (до первого чтения/снимка; read-методы сами сейв не мутируют).
- **Месячный пул найма (`CANDIDATES_SHOWN = 5`):** перегенерируется при смене `YYYY-MM` (`pool_month != career.date.substr(0, 7)`). Распределение звёзд по 5 слотам пула детерминировано:
  - Слоты 1–2 (бюджет): `exp, judg ∈ [1..2]`
  - Слоты 3–4 (средний): `exp, judg ∈ [2..4]`
  - Слот 5 (топ): `exp, judg ∈ [4..5]`
- **Цена найма:** та же формула, что в `CareerScouting`:
  `price = max(10_000, python_round(((exp^2 + judg^2) * 30_000 + rng.randint(0, 24) * 5_000) / 1_000.0) * 1_000)`.
- `CareerYouthScouting.snapshot(career, catalog)` обогащает каждого кандидата из `pool` полями `nationality_id`, `flag` и `affordable` (`career.balance == null or career.balance >= price`) для прямой совместимости с `CareerScoutHireModal`.
- **Отправка на задание (`assign_mission`):** бесплатна; `region_id`, `country_id` (из `CareerScouting.REGION_SPECS`), `archetype` (один из 8), `duration_months ∈ {3, 6, 9}`.
- **Отзыв (`recall`) и увольнение (`dismiss`):** разрешены в любой момент; уже найденные записи в `reports` сохраняются до своего `expires_at` (перестают уточняться).

### 8 типов поиска (Archetypes)

| ID | UI-название | Пул пар `(career_role, position)` | Приоритетные статы (множитель ×1.25) |
|---|---|---|---|
| `technically_gifted` | `TECHNICALLY GIFTED` | `(AM, Attacking Midfield)`, `(CM, Central Midfield)`, `(LM, Left Midfield)`, `(RM, Right Midfield)`, `(CF, Centre-Forward)` | `technical_ballcontrol`, `technical_dribble`, `technical_shortpass`, `technical_highpass`, `mental_vision` |
| `winger` | `WINGER` | `(LM, Left Winger)`, `(RM, Right Winger)`, `(LM, Left Midfield)`, `(RM, Right Midfield)`, `(LB, Left-Back)`, `(RB, Right-Back)` | `physical_velocity`, `physical_acceleration`, `physical_agility`, `technical_dribble`, `technical_highpass` |
| `physically_strong` | `PHYSICALLY STRONG` | `(CB, Centre-Back)`, `(DM, Defensive Midfield)`, `(CF, Striker)`, `(LB, Left-Back)`, `(RB, Right-Back)` | `physical_stamina`, `physical_balance`, `mental_resilience`, `technical_header`, `physical_shotpower` |
| `playmaker` | `PLAYMAKER` | `(CM, Central Midfield)`, `(AM, Attacking Midfield)`, `(DM, Defensive Midfield)` | `mental_vision`, `technical_shortpass`, `technical_highpass`, `mental_calmness`, `technical_ballcontrol` |
| `goalkeeper` | `GOALKEEPER` | `(GK, Goalkeeper)` (строго) | `physical_reaction`, `physical_agility`, `mental_calmness`, `technical_highpass`, `physical_balance` |
| `attacker` | `ATTACKER` | `(CF, Striker)`, `(CF, Centre-Forward)`, `(LM, Left Winger)`, `(RM, Right Winger)`, `(AM, Attacking Midfield)` | `technical_shot`, `physical_shotpower`, `technical_volley`, `mental_offensivepositioning`, `physical_acceleration` |
| `defensive_minded` | `DEFENSIVE MINDED` | `(CB, Centre-Back)`, `(LB, Left-Back)`, `(RB, Right-Back)`, `(DM, Defensive Midfield)` | `technical_standingtackle`, `technical_slidingtackle`, `mental_defensivepositioning`, `technical_header`, `mental_resilience` |
| `any` | `ANY` | Случайный из 7 выше (`goalkeeper` — 8%, остальные 6 — равновероятно) | Профиль выбранного подтипа |

- Шанс точного совпадения с заказанным не-`any` типом: `min(1.0, 0.55 + 0.10 * experience)` (`1★`: 65%, `2★`: 75%, `3★`: 85%, `4★`: 95%, `5★`: 100%; для `goalkeeper` всегда `100%`).

## Математика генератора (`CareerYouthGenerator`)

### 1. Имена и внешность
- **Имена:** ленивый кэш по стране из `open_football.sqlite`:
  `SELECT name FROM players WHERE instr(citizenship, ?) > 0 LIMIT 500` с параметром `'"%s"' % country_name`.
  Каждое имя делится на `(firstname, lastname)` по первому пробелу; если пар `< 10` — fallback на объединённый пул стран того же региона `REGION_SPECS`.
- **Возраст:** `birth_date` равномерно в `[add_days(today, -17 * 365 - 364), add_days(today, -14 * 365)]` → возраст `14..17` лет.
- **Рост (см) / вес (кг) / нога:**
  - `GK`: `183..197` см; `CB`/`physically_strong`: `178..194` см; `winger`/`playmaker`: `166..182` см; остальные: `170..188` см.
  - `weight = round((height - 100) * rng(0.86..0.98))`.
  - `foot`: `"Left"` — 65% для `LB`/`LM`/`Left Winger`, 22% для остальных; `strong_foot = 1 if foot == "Left" else 0`.
- **Внешность:** `skin_color ∈ {1, 2, 3, 4}`, `hair_style` из `GpfActors.HAIR_STYLES`, `hair_color` из `GpfActors.HAIR_COLORS` (с мягкими региональными весами).

### 2. Вес страны, потенциал (`pot`) и стартовый `overall`
- `country_quality ∈ [0.88, 1.12]`: вычисляется лениво по среднему `overall` топ-30 игроков страны в БД (`clamp((avg_ovr - 60.0) / 100.0 + 1.0, 0.88, 1.12)`, fallback `0.95`).
- **Потенциал (`pot`) по `Judgement` (1★–5★):**

| `Judgement` | `base_min` | `base_max` | `median` (треугольное распределение) | Шанс прорыва (+6..+10 к `pot`, cap `95`) |
|---|---|---|---|---|
| `1★` | `56` | `82` | `67` | `4%` |
| `2★` | `59` | `85` | `71` | `6%` |
| `3★` | `62` | `88` | `75` | `8%` |
| `4★` | `65` | `91` | `79` | `10%` |
| `5★` | `68` | `94` | `83` | `12%` |

  Итог умножается на `country_quality` (смягчённо: `pot += round((country_quality - 1.0) * 25.0)`) и зажимается в `[55, 95]`.

- **Стартовый `overall` по возрасту:**
  - `14` лет: `42..55`, `15` лет: `46..59`, `16` лет: `50..63`, `17` лет: `54..67` (смещён пропорционально `pot`, всегда `<= pot - 6`).

### 3. Веса `calculate_overall(role, stats)` (шкала `1..99`)
Для каждой из 10 ролей `overall` = взвешенная сумма 22 статов (все статы ненулевые, сумма весов = `1.0`):
- **Ключевые статы роли (суммарный вес `0.65`, делятся поровну между перечисленными):**
  - `GK`: `physical_reaction`, `physical_agility`, `mental_calmness`, `technical_highpass`, `physical_balance`
  - `CB`: `technical_standingtackle`, `technical_slidingtackle`, `mental_defensivepositioning`, `technical_header`, `mental_resilience`, `physical_balance`
  - `LB` / `RB`: `physical_velocity`, `physical_acceleration`, `physical_stamina`, `technical_standingtackle`, `mental_defensivepositioning`, `technical_highpass`
  - `DM`: `technical_standingtackle`, `mental_defensivepositioning`, `technical_shortpass`, `physical_stamina`, `mental_workrate`, `mental_calmness`
  - `CM`: `technical_shortpass`, `technical_highpass`, `mental_vision`, `technical_ballcontrol`, `physical_stamina`, `mental_workrate`
  - `LM` / `RM`: `physical_velocity`, `physical_acceleration`, `technical_dribble`, `technical_highpass`, `technical_ballcontrol`, `physical_agility`
  - `AM`: `mental_vision`, `technical_shortpass`, `technical_ballcontrol`, `technical_dribble`, `technical_shot`, `mental_offensivepositioning`
  - `CF`: `technical_shot`, `physical_shotpower`, `technical_volley`, `mental_offensivepositioning`, `technical_ballcontrol`, `technical_header`
- **Остальные статы:** суммарный вес `0.35`, делятся поровну между оставшимися ключами `PlayerStats.STAT_NAMES`.
- При генерации 22 статов сначала задаётся профиль (база `target_ovr` × множитель роли × множитель архетипа `1.25` для приоритетных статов + шум `±5`), затем выполняется одна нормализация смещением (с `clamp(15.0, 99.0)`), чтобы `calculate_overall(role, stats)` совпадал с `target_ovr` с точностью `±0.5`.

### 4. Формула `market_value(overall, age)`
Единая детерминированная формула для сгенерированных игроков (используется при генерации, переводе в основу и ежемесячном росте):
```
base = 50_000 * pow(1.135, max(0.0, overall - 48.0))
age_mult = 1.25 if age <= 17 else (1.15 if age <= 21 else (1.05 if age <= 25 else 0.90))
value = max(CareerSearch.MIN_MARKET_VALUE, CareerSearch.round_money(base * age_mult))
```
Ориентиры: `OVR 55 / 16y ≈ €150K`, `OVR 65 / 17y ≈ €540K`, `OVR 75 / 19y ≈ €1.75M`, `OVR 85 / 21y ≈ €6.2M`.

## Ежемесячный отчёт, туман и перехват ИИ-клубом

Каждые **30 дней** активной миссии (`today >= mission.next_report_at`):
1. **Уточнение старых находок** этого скаута (`status == "available"`):
   - `months_observed += 1`.
   - Полуширина каждого диапазона (`ovr`, `pot`, все 22 `stats`) умножается на `0.70` (минимум `±2` для `ovr`/`pot`, `±3` для `stats`), с гарантией, что истинное значение лежит внутри `[min, max]`.
2. **Проверка перехвата ИИ-клубом** (`status == "available"`, `months_observed >= 2`, `pot >= 75`, любой возраст `14..17`):
   - Вероятность: `p = clampf((pot - 74.0) * 0.02 + float(months_observed - 1) * 0.12, 0.05, 0.75)`.
   - Выбор ИИ-клуба (с fallback для малых стран):
     1. Клубы страны поиска (`id != career.club_id`, при `pot >= 83` предпочтительно `tier == 1`, предпочтительно с составом `< CareerWorldMarket.SQUAD_MAX = 30`).
     2. Fallback 1: клубы того же региона `REGION_SPECS` (`id != career.club_id`).
     3. Fallback 2: любой клуб из `CareerWorldMarket.clubs(catalog)` (`id != career.club_id`).
   - Игрок добавляется в `club_deltas[ai_club_id]["in"]` (не пишется в `world_transfers` / `transfer_history`), теперь виден в `CareerSearch` и доступен для трансфера.
   - Запись в `reports` получает `status = "poached"`, `poached_by_club_id`, `poached_by_club_name`, `poached_at = today`.
   - В `CareerInbox` отправляется письмо `youth.poached` (`email`, `stops_sim = false`, `route = academy / scouts / reports / <player_id> / <scout_id>`).
3. **Генерация новых находок:**
   - Количество по `Experience`: `1★ → 2..3`, `2★ → 2..4`, `3★ → 3..5`, `4★ → 4..5`, `5★ → 4..6`.
   - Начальные полуширины диапазонов по `Judgement`:
     - `1★`: `ovr ±9`, `pot ±14`, `stats ±12`
     - `2★`: `ovr ±7`, `pot ±12`, `stats ±10`
     - `3★`: `ovr ±6`, `pot ±10`, `stats ±8`
     - `4★`: `ovr ±4`, `pot ±8`, `stats ±6`
     - `5★`: `ovr ±3`, `pot ±6`, `stats ±5`
   - `expires_at = add_days(mission.ends_at, 30)`.
4. **Завершение шага и письмо:**
   - `mission.reports_sent += 1`.
   - Отправляется письмо `youth.report` (`email`, **`stops_sim = true`**, `⚑`, `route = {"tab": "academy", "view": "scouts", "subtab": "reports", "player_id": "", "scout_id": scout_id}`).
   - Если `mission.reports_sent >= mission.duration_months`: миссия удаляется из `missions`, отправляется `youth.mission_done` (`email`, `stops_sim = false`, `route = {"tab": "academy", "view": "scouts", "subtab": "scouts", "player_id": "", "scout_id": scout_id}`).
   - Иначе `mission.next_report_at = add_days(mission.next_report_at, 30)`.
5. **Очистка истёкших:** ежедневно записи с `today > expires_at` удаляются из `reports` (и при `status == "available"` — из `generated_players`).

## Молодёжная академия (`CareerYouthAcademy`)

Хранится в `career.data["youth_academy"]`:

```json
"youth_academy": {
  "initialized": true,
  "players": [
    {
      "player_id": "900000001",
      "signed_at": "2026-07-01",
      "weekly_wage": 500,
      "pot_min": 76,
      "pot_max": 90,
      "months_in_academy": 2,
      "ultimatum_stage": "none",
      "ultimatum_msg_id": "",
      "wait_until": ""
    }
  ]
}
```

### Основные правила и бюджет (`wage_fund_ok`)
- **Лимит:** `MAX_ACADEMY_PLAYERS = 16`. `YOUTH_WEEKLY_WAGE = 500`.
- **Единый зарплатный фонд:** `CareerSquad.wage_fund_ok(career, replace_id, weekly_wage)` учитывает сумму `weekly_wage` **и** игроков основы (`career.player_contracts`), **и** воспитанников академии (`youth_academy.players`).
- **Стартовый состав:** `ensure_initialized` генерирует **3–4 местных юниора** `14..17` лет страны клуба (`tier 1` → `pot 68..88`, `tier 2` → `64..84`, `tier 3+` → `60..80`), с точными `OVR`/`stats` и стартовым диапазоном `pot ±8`.
- **Подписание из отчёта (`sign_to_academy`):**
  - Проверки: `status == "available"`, `players.size() < 16`, `CareerSquad.wage_fund_ok(career, "", YOUTH_WEEKLY_WAGE)`.
  - Игрок автоматически соглашается на `€500/нед`.
  - В академии `OVR` и все 22 стата сразу **точные**, а `pot_min..pot_max` переносится из отчёта и каждый месяц (раз в 30 дней) сужается на `2..3` пункта с каждой стороны до коридора `±2` (или `pot_min == pot_max`).
- **Отчисление (`release_from_academy`):**
  - Удаляет игрока из `youth_academy.players` и `generated_players`.
  - Если `ultimatum_msg_id != ""` — вызывает `CareerInbox.resolve_external(career, msg_id, "release", "RELEASED FROM ACADEMY", "Player released from the youth academy.")`.
- **Перевод в основу (`promote_to_first_team`):**
  - Проверки:
    1. Возраст по `birth_date` и `career.date` **`>= 16`** (иначе ошибка `"player must be at least 16 years old"`).
    2. Расчёт взрослой зарплаты `senior_wage = maxi(CareerSquad.MIN_WEEKLY_WAGE, CareerSearch.weekly_wage(career, player, player_id))`.
    3. Проверка бюджета **`CareerSquad.wage_fund_ok(career, "", senior_wage - YOUTH_WEEKLY_WAGE)`** (учитывает замену €500/нед на взрослую зарплату; при нехватке возвращает `{"ok": false, "error": "not enough wage budget to promote this player"}`).
  - Трансферное окно не требуется.
  - Действия:
    1. Удаляется из `youth_academy.players`, выставляется `generated_players[id]["promoted_at"] = career.date`.
    2. Добавляется в `career.player_ids` и `club_deltas[career.club_id]["in"]`.
    3. Записываются: контракт `{"years": 3, "weekly_wage": senior_wage, "squad_role": "prospect", "release_clause": CareerSearch.release_clause(career, player, player_id)}`, `player_values[id] = player["market_value"]`, свободный номер `1..99`, `CareerCondition.ensure_player_states`.
    4. Если `ultimatum_msg_id != ""` — вызывает `CareerInbox.resolve_external(career, msg_id, "promote", "PROMOTED TO FIRST TEAM", "Player promoted to the senior squad.")`.

### Ультиматум в 18 лет (`PLAYER CHAT`) и смена сезона
- Когда у воспитанника `age >= 18` и `ultimatum_stage == "none"`:
  - `ultimatum_stage = "warned"`, в `CareerInbox` отправляется письмо в `PLAYER CHAT` (`stops_sim = true`, `⚑`, `handler = "youth.ultimatum"`, `expires_at = add_days(today, 14)`), `ultimatum_msg_id` сохраняется в записи:
    - `promote` (`PROMOTE TO FIRST TEAM`, `enabled` проверяется динамически через `wage_fund_ok`, при нехватке `reason = "INSUFFICIENT BUDGET"`).
    - `wait` (`ASK TO WAIT`, один раз → `ultimatum_stage = "waited"`, `wait_until = add_days(today, 45)`).
    - `release` (`RELEASE FROM ACADEMY`).
- При `ultimatum_stage == "waited"` и `today >= wait_until`:
  - `ultimatum_stage = "final"`, новое письмо в `PLAYER CHAT` (`stops_sim = true`, 14 дней) **без опции `wait`**.
- При истечении 14 дней (`option_id == "__expired__"`):
  - Игрок удаляется из `youth_academy.players` и `generated_players`, отправляется информационное письмо `youth.left` (`email`, `stops_sim = false`).
- **Смена сезона (`CareerYouthAcademy.on_season_reset`):** вызывается из `CareerSeason.next_season()` после `CareerInbox.reset_season()`. Для всех записей с `ultimatum_stage in ["warned", "final"]` сбрасывает `ultimatum_stage = "none"` и `ultimatum_msg_id = ""`, чтобы на старте нового сезона ультиматум переотправился чисто.

## Ежемесячная прогрессия (`CareerYouthGrowth`)

Запускается в `CareerAdvance.tick` раз в **30 дней** для каждого игрока в `generated_players`, у которого `today >= add_days(last_growth_date, 30)`, `overall < pot` и `age <= 26`:

1. **Инкремент `CareerCondition.available_matches`:** в `CareerCondition.apply_match_outcome()` добавляется инкремент `available_matches += 1` для всех нетравмированных и недисквалифицированных игроков из `career.player_ids` (проверяется совместимость со всеми существующими тестами `CareerCondition`).
2. **Расчёт целевого месячного шага `delta` (в пунктах `1..99`):**
   - `gap = max(0.0, pot - overall)`
   - `age_factor`: `14..17` → `1.15`, `18..20` → `1.0`, `21..23` → `0.75`, `24..26` → `0.45`
   - `base_delta = clampf(gap * 0.022 * age_factor, 0.12, 0.55)` (~`+2..+5 OVR` за сезон)
   - `playtime_factor`:
     - **В молодёжной академии:** строго `1.0` (без штрафа за отсутствие матчей).
     - **После перевода в нашу основу:** при `available_matches < 5` → `1.0`; иначе `share = float(minutes) / float(available_matches * 90)`: `>= 0.50` → `1.15`, `0.20..0.49` → `1.0`, `< 0.20` → `0.55`.
     - **В ИИ-клубах:** `0.95`.
   - `delta = min(gap, base_delta * playtime_factor)`.
3. **Обновление 22 статов и стоимости:**
   - Каждый стат `k` получает вес шага `w_k`: `1.35` для ключевых статов роли и приоритетных статов `archetype`, `0.9` для остальных статов тех категорий (`mental/physical/technical`), в которых есть приоритетные статы архетипа, `0.45` для прочих категорий; детерминированный шум `rng(0.85..1.15)`.
   - Вычисляется нормировочный множитель `scale` так, чтобы взвешенная сумма `sum(role_weight[k] * step[k]) == delta`, затем `stats[k] = clampf(stats[k] + step[k] * scale, 1.0, 99.0)`.
   - Пересчитываются `overall = min(pot, calculate_overall(role, stats))`, `base_stat = overall / 100.0`, `market_value = CareerYouthGenerator.market_value(overall, age)`.
   - Если игрок в `career.player_ids`, синхронно обновляется `career.player_values[id] = market_value`.
   - `last_growth_date = add_days(last_growth_date, 30)`.

## UI, переиспользуемые виджеты и навигация

В `CareerHubModel.PLACEHOLDER_TABS` остаётся только `["office"]`. В `CareerHub` (в том числе в `_apply_tab()`, где `placeholder.visible` привязывается к `PLACEHOLDER_TABS`) подключается хост `CareerAcademyView` (`scripts/ui/career_academy_view.gd`) с крошками `CAREER › ACADEMY › ...` и `UiMusic.block_shortcuts(self)` на экранах с `Y` + гвардом `_academy_overlay()` в `CareerHub._input()`.

### 1. Лендинг `ACADEMY`
Две крупные равновеликие плитки `BentoTile` (`2 × 1` на всю `GRID_H`):
- **Слева — `YOUTH ACADEMY`:** `N / 16 PLAYERS`, `M READY TO PROMOTE (16+)`, бейдж `ULTIMATUM` при активном ультиматуме.
- **Справа — `YOUTH SCOUTS`:** `N / 3 SCOUTS`, число активных миссий, бейдж `N NEW` при непрочитанных находках.

### 2. Подэкран `YOUTH ACADEMY` (`view = "roster"`)
- **Слева:** список карточек (`CareerPlayerCard` с поддержкой `ovr_text`, `pot_text`, `custom_chips`: `16+ READY` / `WANTS PROMOTION`). Сортировка по `S / Y` (`OVR / POT / AGE / POSITION`).
- **Справа:** `CareerPlayerPane` в режиме `mode = "youth"`:
  - Точные `OVR` и все 22 стата (`Q / E / R-STICK` листают `MENTAL / PHYSICAL / TECHNICAL`).
  - Левая колонка метрик в `mode = "youth"`: `OVERALL`, `POTENTIAL` (`78–88` или точное число), `YOUTH WAGE` (`€500/wk`), `ARCHETYPE`.
  - Действия:
    - `PROMOTE TO FIRST TEAM` (disabled с `MIN AGE 16` при `< 16`, либо disabled с `INSUFFICIENT BUDGET` при `!wage_fund_ok`).
    - `RELEASE PLAYER` (подтверждение через `UiModal`).

### 3. Подэкран `YOUTH SCOUTS` (`view = "scouts"`)
- Верхняя полоса `UiTabBar`: **`SCOUTS`** и **`REPORTS`** (с бейджем непрочитанных). Переключение вкладок — **`TAB` / `LB` / `RB`** (или `Left/Right` на полосе); `Q / E / R-STICK` зарезервированы под страницы статов `CareerPlayerPane` (как в `CareerScoutingView`).
- **Вкладка `SCOUTS`:** 3 слота (`CareerScoutCard`-стиль) + правая панель действий (`HIRE YOUTH SCOUT` → `CareerScoutHireModal`, `SEND ON ASSIGNMENT`, `VIEW REPORTS`, `RECALL SCOUT`, `DISMISS SCOUT`).
  - Поток назначения миссии: `CareerScoutMapPanel` (регион → страна) → `CareerYouthMissionPanel` (8 типов + 3/6/9 месяцев + `CONFIRM ASSIGNMENT`).
- **Вкладка `REPORTS`:**
  - Позиции — единая `UiTabBar` (`ALL / GK / DEF / MID / FWD`, как в `CareerScoutReportsFeed`).
  - Фильтр по скауту — одна циклическая кнопка-чип (`X` / клик: `ALL SCOUTS → Scout 1 → ...`; автоматически предвыбирается при переходе `VIEW REPORTS` со слота скаута или из письма с `scout_id`).
  - Карточки слева: `CareerPlayerCard` в youth-режиме (`ovr_text = "52–64"`, `pot_text = "74–92"`, магента-рейка непрочитанного, для перехваченных — `dimmed = true` и чип `SIGNED BY <Club>`).
  - Правая панель: `CareerPlayerPane` в `mode = "youth_report"` (отображает строковые диапазоны `"52–64"` для `OVR`, `POT` и всех 22 статов) + действия `SIGN TO ACADEMY (€500/wk)` (disabled `ACADEMY FULL` при 16/16 или `INSUFFICIENT BUDGET` при `!wage_fund_ok`) и `REJECT` (для `poached` — статус `SIGNED BY <Club>` и `REMOVE FROM REPORT`).

### Требуемые расширения переиспользуемых виджетов
- `CareerPlayerPane`: режим `mode = "youth" | "youth_report"` (4 молодёжные метрики, молодежный статус-блок вместо взрослого контракта, отрисовка строковых диапазонов для `OVR`, `POT` и 22 статов).
- `CareerPlayerCard`: опциональные поля `ovr_text`, `pot_text`, `custom_chips`, `dimmed` (обратно совместимо с существующими вызовами).
- `CareerScoutMapPanel`: параметры `country_prompt`, `confirm_label` (например `"NEXT: MISSION"` вместо `"SET UP NETWORK"`) и `dim_existing_networks := true` (`false` для молодёжных скаутов).
- `CareerScoutHireModal`: параметр `title_text` (`"Hire a youth scout"`).

## Архитектура файлов

**Новые файлы:**
- `scripts/career/career_players.gd` (`CareerPlayers`)
- `scripts/career/career_youth_generator.gd` (`CareerYouthGenerator`)
- `scripts/career/career_youth_scouting.gd` (`CareerYouthScouting`)
- `scripts/career/career_youth_academy.gd` (`CareerYouthAcademy`)
- `scripts/career/career_youth_growth.gd` (`CareerYouthGrowth`)
- `scripts/ui/career_academy_view.gd` (`CareerAcademyView`)
- `scripts/ui/career_youth_roster_view.gd` (`CareerYouthRosterView`)
- `scripts/ui/career_youth_scouts_view.gd` (`CareerYouthScoutsView`)
- `scripts/ui/career_youth_mission_panel.gd` (`CareerYouthMissionPanel`)

**Изменения в существующих файлах:**
- `scripts/career/career.gd` — нормализация `next_generated_player_id`, `generated_players`, `youth_scouting`, `youth_academy` в `from_save()`.
- `scripts/career/career_factory.gd` — вызов `ensure_initialized` для скаута и стартовых юниоров.
- `scripts/career/career_advance.gd` — вызов `CareerYouthScouting`, `CareerYouthAcademy`, `CareerYouthGrowth`, обновление `_signature()`.
- `scripts/career/career_season.gd` — `CareerYouthAcademy.on_season_reset(career)` в `next_season()`.
- `scripts/career/career_condition.gd` — инкремент `available_matches` в `apply_match_outcome()`.
- `scripts/career/career_inbox.gd` — встроенный диспетчер `"youth.ultimatum"` → `CareerYouthAcademy.handle_ultimatum`.
- `scripts/career/career_squad.gd` — `CareerPlayers.by_ids`, учёт молодёжных зарплат в `wage_fund_ok`, динамический возраст для `generated == true` в `ensure_finances`/`rollover_values`.
- `scripts/career/career_search.gd` — merge-sort пагинация с `generated_players`, `CareerPlayers.by_id` в `profile`.
- `scripts/career/career_world_market.gd`, `career_transfers.gd`, `career_scouting.gd`, `career_incoming_offers.gd`, `career_transfer_offers.gd`, `career_transfer_contracts.gd`, `career_squad_actions.gd`, `career_plan.gd` — переход на `CareerPlayers`.
- `scripts/ui/career_negotiation.gd`, `career_release.gd`, `career_shirt_number.gd` — переход на `CareerPlayers`.
- `scripts/ui/career_player_pane.gd`, `career_player_card.gd`, `career_scout_map_panel.gd`, `career_scout_hire_modal.gd` — описанные выше расширения.
- `scripts/ui/career_hub_model.gd`, `scripts/ui/career_hub.gd`, `scenes/career_hub.tscn` — снятие плейсхолдера `"academy"`, подключение `CareerAcademyView`, lazy init старых сейвов, роутинг `academy` из `CareerInbox`.

## План проверки (Тесты)

1. `tests/check_career_youth_generator.gd` — детерминизм по seed, валидность 8 архетипов (канонические `position` и приоритетные статы в шкале `1..99`), возраст `14..17`, имена через `instr(citizenship, ...)`, `hair_style`/`hair_color` из `GpfActors`, согласованность `calculate_overall`, `market_value`, `CareerPlayers.to_match_player`.
2. `tests/check_career_youth_scouting.gd` — 1 стартовый скаут, найм до 3, обновление пула из 5 кандидатов раз в месяц, миссии 3/6/9 мес., ежемесячные отчёты + сужение диапазонов (`1★..5★`), перехват ИИ-клубом (`POT >= 75`, малая страна с fallback, попадание в `club_deltas` и точную пагинацию `CareerSearch.search` при `offset > 0`), `Recall`/`Dismiss` с сохранением отчётов, письма в `CareerInbox` (`stops_sim = true`).
3. `tests/check_career_youth_academy.gd` — 3–4 стартовых юниора, лимит 16, подписание на `€500/нед` (проверка `wage_fund_ok`, точные OVR/статы, сужение `POT`), блокировка перевода `< 16` лет и при нехватке `wage_fund_ok`, взросление ровно в день рождения, перевод в основу вне окна (контракт 3 года `PROSPECT`, `CareerSquad.roster`, `CareerPlan`, `CareerTransfers` шортлист/история), ультиматум в 18 лет (`PROMOTE` с проверкой бюджета / `ASK TO WAIT` ×1 на 45 дней / `RELEASE` / просрочка 14 дней → удаление / сброс при `next_season`), round-trip `CareerSaveStore`.
4. `tests/check_career_youth_growth.gd` — ежемесячный рост к `POT`, полная скорость в академии, инкремент `CareerCondition.available_matches` и зависимость от минут после перевода в основу, синхронное обновление `market_value` и `career.player_values`, отсутствие роста у реальных игроков из БД.
5. `tests/check_career_academy_ui.gd` — лендинг `ACADEMY` с 2 плитками, `UiNav` без конфликтов клавиш (`TAB/LB/RB`, `Q/E`, `S/Y`, `X`), найм, отправка на задание (`CareerScoutMapPanel` → `CareerYouthMissionPanel`), отчёт с диапазонами, подписание, перевод, отчисление, переходы из `CareerInbox` по `route` (с фильтром `scout_id`) и ответ на ультиматум в `PLAYER CHAT`.
