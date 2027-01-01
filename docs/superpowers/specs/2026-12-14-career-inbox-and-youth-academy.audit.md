# Повторный единый аудит спецификаций: Career Inbox + Career Youth Academy

**Дата аудита:** 2026-12-14  
**Аудируемые спеки:**
- `docs/superpowers/specs/2026-12-14-career-inbox.md` (Этап 1 — `Career Inbox`, revised)
- `docs/superpowers/specs/2026-12-14-career-youth-academy.md` (Этап 2 — `Career Youth Academy & Youth Scouting`, revised)

**Сверено с кодовой базой:** `CareerSearch`, `CareerSquad`, `CareerHub`, `CareerCondition`, `CareerAdvance`, `CareerSeason`, `CareerTransferOffers`, `CareerTransferContracts`, `CareerIncomingOffers`, `CareerScouting`, `CareerWorldMarket`, `CareerFactory`, `Career`, `TeamCatalog`, `PlayerStats`, `GpfActors`, `CareerTransfersView`, `CareerTransferCentre`, `CareerScoutingView`, `CareerScoutReportsFeed`, `CareerSquadView`, `CareerPlayerPane`, `CareerPlayerCard`, `CareerScoutMapPanel`, `CareerScoutHireModal`, `BentoTile`, `CareerHubModel`, `scenes/career_hub.tscn`, `data/databases/default/open_football.sqlite`.

### Верификация прошлого аудита (5 Critical / 8 Major / 5 Minor)

Все **5 Critical** (схема и шкала `1..99` / `height` в см / `Array` / `GpfActors` / SQL `instr` / `to_match_player`; единый `_step_calendar_day` + `UiTransition.instant` + `CareerIntro` + `_play_current_match`; инкремент `CareerCondition.available_matches`; полный шов `CareerPlayers` и математически точная пагинация `CareerSearch.search`; единый JSON-контракт `route` между `CareerInbox`, `Transfers`, `Squad` и `Academy`) и все **5 Minor** (независимость `inbox.read`/`acknowledged`, `emitted_keys` и `next_id`, формат дат `CareerScoutReportsFeed._date_label`, имена классов / список файлов / `CareerAdvance._signature`, блок обоснований) **полностью закрыты**. Из **8 Major** полностью закрыты 6; в оставшихся двух (источники писем `CareerInbox` и `promote_to_first_team` в `CareerYouthAcademy`) при правках и детализации появились 3 локальные несостыковки с реальным кодом, зафиксированные ниже.

---

## Critical

Critical: не найдено.

---

## Major

### [Major] Несуществующие поля в событиях `CareerTransferOffers.process_due` (`offer.club_id`) и `CareerTransferContracts.process_due` (`event.offer_id`)
**Где:** `2026-12-14-career-inbox.md` — «Источники писем и формулы `source_key`», таблица (строка 177) и примечание `*` (строка 185).  
**В чём проблема:**
1. Примечание на строке 185 предписывает: *«В `CareerTransferOffers.process_due` (стр. 243) добавляется поле `"club_id": str(offer.get("club_id", ""))` в словарь события, чтобы письмо всегда получало герб клуба-продавца»*. В реальном коде (`scripts/career/career_transfer_offers.gd:142-160`) словарь `offer` в `career.transfer_offers` **не содержит ключа `"club_id"`**, поэтому `offer.get("club_id", "")` всегда вернёт пустую строку `""`.
2. В таблице на строке 177 для событий `transfer.contract.accepted` / `refused` / `counter` задан ключ дедупликации `transfer.contract:<offer_id>:<status>:<date>`. В реальном коде (`scripts/career/career_transfer_contracts.gd:397-404`) событие `process_due` **не содержит поля `"offer_id"`** (а для переговоров со свободным агентом `offer_id == null`).

**Почему это ломает реализацию:** Письма `transfer.offer.*` никогда не получат герб клуба-продавца (и провалится тест `transfer.offer.* (с club_id)` на строке 300), а два игрока, ответившие по контракту с одинаковым статусом в один день, схлопнутся в один `source_key = "transfer.contract::counter:<date>"`, из-за чего второе важное письмо молча пропадёт.  
**Как исправить:**
- В `CareerTransferOffers.process_due` брать `"club_id"` не из `offer`, а из `CareerWorldMarket.current_club_id(career, player_id, str(player.get("team_id", "")))` (объект `player` уже загружен строкой выше в `career_transfer_offers.gd:242`).
- В таблице на строке 177 заменить `source_key` для `transfer.contract.*` на `transfer.contract:<player_id>:<status>:<date>`.

---

### [Major] `CareerInbox.check_expiring_contracts` привязан к `CareerSearch.expiry_for`, который использует реальное системное время `career.created_at`
**Где:** `2026-12-14-career-inbox.md` — «Источники писем и формулы `source_key`», строка 188.  
**В чём проблема:** Спека задаёт проверку истекающих контрактов как `expiry = CareerSearch.expiry_for(career, player, player_id)` и `CareerSearch.date_diff_days(today, expiry) <= 186`. При сверке с кодом:
- `CareerFactory.create()` (`scripts/career/career_factory.gd:89, 101`) записывает в `career.created_at` реальное системное UTC-время (`Career.utc_now()`), а не игровую дату `season_start` (`"2026-07-01"`).
- `CareerSearch.expiry_for` (`scripts/career/career_search.gd:422, 595-599`) отсчитывает `years * 12` месяцев от `career.created_at.substr(0, 10)`.
- Кроме того, в условии `date_diff_days(today, expiry) <= 186` отсутствует нижняя граница (`>= 0`), а `CareerSquad.rollover_values` не уменьшает `years` на смене сезона.

**Почему это ломает реализацию:**
- В реальной карьере, созданной, например, в декабре 2026 года (`created_at = 2026-12-14`), игрок с `years = 1` получит `expiry = 2027-12-14` и не получит уведомление до середины июня 2027 (уже после конца сезона), тогда как карьера, созданная до июля 2026, сработает раньше срока.
- В Сезоне 2+ игроки с неизменившимся `years = 1` получат отрицательный `date_diff_days <= 186` прямо 1 июля.
- Тест `tests/check_career_inbox.gd` при вызове `CareerFactory.create()` без ручной подмены `career.data["created_at"]` станет зависимым от системных часов машины.

**Как исправить:** Явно отвязать `check_expiring_contracts` от реального `career.created_at`: считать срок истечения для игроков своего клуба относительно `career.season_start` (или `contract.years <= 1` при `0 <= date_diff_days(today, CareerSeason.season_end(career)) <= 186`).

---

### [Major] `CareerYouthAcademy.promote_to_first_team` записывает неверный ключ контракта `"role"` вместо `"squad_role"` и пропускает `"release_clause"`
**Где:** `2026-12-14-career-youth-academy.md` — «Основные правила и бюджет (`wage_fund_ok`)», строка 345.  
**В чём проблема:** Спека предписывает при переводе воспитанника в основу записывать контракт:
> `контракт {"years": 3, "weekly_wage": senior_wage, "role": "prospect"}`

В реальной кодовой базе (`scripts/career/career.gd:352-357`, `scripts/career/career_squad.gd:264, 400`) схема записи в `career.player_contracts[id]` использует ключ **`"squad_role"`** (не `"role"`) и поле **`"release_clause"`**.

**Почему это ломает реализацию:**
1. `CareerSquad.enrich_players` и `_ensure_contracts` проигнорируют ключ `"role"`, а `Career.from_save()` отбросит его и выставит `"squad_role": "rotation"` вместо требуемого `"prospect"`.
2. Обязательный тест round-trip `CareerSaveStore` (`to_save() == from_save().to_save()`, строка 446) упадёт сразу после перевода воспитанника, так как `from_save()` удалит `"role"` и добавит `"squad_role"` и `"release_clause"`.

**Как исправить:** Заменить словарь контракта в строке 345 на `{"years": 3, "weekly_wage": senior_wage, "squad_role": "prospect", "release_clause": CareerSearch.release_clause(career, player, player_id)}`.

---

## Minor

### [Minor] Расхождение множителя архетипа (`×1.30` vs `1.25`) и формулировка «в своей категории» в `CareerYouthGrowth`
**Где:** `2026-12-14-career-youth-academy.md` — строки 205, 260, 375.  
**В чём проблема:** В заголовке таблицы архетипов (стр. 205) указан приоритет `вес ×1.30`, а в алгоритме генерации (стр. 260) — `множитель архетипа 1.25`. В шаге роста (стр. 375) формулировка *«0.9 для остальных статов в своей категории (`mental/physical/technical`), 0.45 для прочих»* слегка неоднозначна, так как каждый из 22 статов принадлежит одной из этих трёх категорий.  
**Почему это ломает реализацию:** Не блокирует, но два исполнителя выберут разные числа (`1.30` или `1.25`) в генераторе.  
**Как исправить:** Выровнять множитель архетипа в строках 205 и 260 (`1.25`) и уточнить в строке 375, что `0.9` — для остальных статов тех категорий, где есть приоритетные статы архетипа.

---

### [Minor] Неточное имя свойства `BentoTile` (`icon` вместо `glyph_name`) и неполный список гвардов `_inbox_open` в `CareerHub`
**Где:** `2026-12-14-career-inbox.md` — строки 238, 246.  
**В чём проблема:**
1. На строке 238 указано `выставляется icon = "mail"`, тогда как в `BentoTile` (`scripts/ui/bento_tile.gd:30`, `scenes/career_hub.tscn:119`) это свойство называется **`glyph_name`**.
2. На строке 246 гвард `_inbox_open` упомянут только для `CareerHub._input()` и `_on_nav_tab_*`, хотя в `scripts/ui/career_hub.gd:730-794` хаб также обрабатывает `UiNav` в `_on_nav_moved`, `_on_nav_confirmed` и `_on_nav_cancelled`.

**Почему это ломает реализацию:** Если забыть гвард в `_on_nav_cancelled` / `_on_nav_confirmed`, нажатие `Esc` или `Enter` внутри почты одновременно сработает в `CareerHub` под ней.  
**Как исправить:** Заменить `icon = "mail"` на `glyph_name = "mail"` (стр. 238) и указать гвард `_inbox_open` во всех обработчиках ввода `CareerHub` (`_input` и `_on_nav_*`).

---

### [Minor] Обратная совместимость сигнатуры `CareerWorldMarket.player_by_id`
**Где:** `2026-12-14-career-youth-academy.md` — строка 106.  
**В чём проблема:** Спека указывает перевести `CareerWorldMarket.player_by_id` на `CareerPlayers.by_id`. Текущая сигнатура `scripts/career/career_world_market.gd:379` — `player_by_id(catalog: TeamCatalog, player_id)` (без `career`), и её с 2 аргументами вызывает существующий тест `tests/check_career_world_market.gd:194`.  
**Почему это ломает реализацию:** Добавление обязательного аргумента `career` сломает существующий тест.  
**Как исправить:** Сделать параметр опциональным: `player_by_id(catalog: TeamCatalog, player_id, career: Career = null)`.

---

## Вердикт

**Готова к реализации с оговорками:** критических проблем нет, все 5 Critical и 5 Minor прошлого аудита закрыты. Перед переходом к планированию/коду нужно внести 3 точечные правки (Major):
1. В `2026-12-14-career-inbox.md` (стр. 177, 185): брать `club_id` для `transfer.offer.*` из `CareerWorldMarket.current_club_id(...)` вместо несуществующего `offer["club_id"]`, и использовать `<player_id>` вместо отсутствующего `<offer_id>` в `source_key` для `transfer.contract.*`.
2. В `2026-12-14-career-inbox.md` (стр. 188): отвязать `check_expiring_contracts` от реального системного времени `career.created_at` в `CareerSearch.expiry_for` и ограничить диапазон снизу (`0 <= days_left <= 186`).
3. В `2026-12-14-career-youth-academy.md` (стр. 345): записывать контракт переведённого воспитанника с ключами `"squad_role": "prospect"` и `"release_clause"` (вместо `"role"`), чтобы не ломать роль и round-trip `Career.from_save()`.
