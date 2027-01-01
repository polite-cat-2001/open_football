# Career Inbox (Message Centre) — v1

Status: ready for implementation (audit passed), 2026-12-14.
Зависимости: `scripts/career/career_advance.gd`, `scripts/career/career_season.gd`, `scripts/career/career_condition.gd`, `scripts/ui/career_hub.gd`.
Связанная спека: `docs/superpowers/specs/2026-12-14-career-youth-academy.md` (Этап 2, подключает к ящику отчёты молодёжных скаутов и ультиматумы в `PLAYER CHAT`).

## Проблема

Сейчас события карьеры (входящие трансферные оферты, ответы клубов, готовые отчёты скаутов, травмы/дисквалификации, истекающие контракты) рассыпаны по разным разделам и статус-бару. При промотке календаря (`NEXT`) игрок пропускает важные события, а у будущих механик (молодёжная академия, общение с игроками, письма руководства) нет единого канала доставки и интерактивных решений.

## Цели и границы (Scope / Non-Goals)

**Входит в v1:**
- Единый сервис сообщений `CareerInbox` (`scripts/career/career_inbox.gd`) с сохранением в `career.data["inbox"]`.
- Три вкладки почты (по образцу FIFA 18 в дизайн-системе OpenFootball): `EMAIL`, `PLAYER CHAT`, `ARCHIVE`.
- Два вида интерактива в письмах: кнопка перехода в раздел (`action: navigate`) и выбор одного варианта из списка прямо в письме (`action: choices`).
- Единый пошаговый цикл календаря `_step_calendar_day(day)` (для живого `NEXT` и `UiTransition.instant`): остановка при приходе важного письма (`stops_sim = true`, флажок `⚑`) и немедленное открытие Почтового ящика на этом письме.
- Живая плитка `INBOX` на вкладке `CENTRE` (на месте плейсхолдера `NewsTile`) с бейджем `N NEW` и превью последнего письма; экран готов к повторному подключению из `OFFICE`.
- Генерация писем для всех уже существующих систем карьеры (трансферы, контракты, точечные отчёты взрослых скаутов, травмы/дисквалификации, истекающие контракты) и публичный API `CareerInbox.post(...)` / `resolve_external(...)` для Этапа 2 (Молодёжная академия).
- Полная очистка почты на смене сезона (`CareerSeason.next_season`).

**Не входит в v1 (Non-Goals):**
- Системы морали/доверия игроков основы, письма о призовых, письма от совета директоров, предложения возглавить клуб/сборную, жизненные ситуации игроков основы — модель `choices` и вкладка `PLAYER CHAT` закладываются сразу, а конкретные генераторы добавятся вместе с этими механиками.
- Отдельная вкладка `OFFICE` (остаётся плейсхолдером; экран `CareerInboxView` проектируется как независимый компонент, чтобы потом встроиться в `OFFICE` без переделок).
- Ежедневные сетевые находки взрослых скаутов (`"scouting.found"`) — намеренно не отправляются в почту, чтобы не спамить по 1–3 письма каждый день.

## Ключевые решения и обоснование

- **Матч завершает день:** в день матча промотка сначала доходит до утра `match_date` и тикает события этого дня; если на `match_date` пришло важное письмо (`⚑`), открывается почта, и после её закрытия игрок остаётся в `CENTRE` на `match_date` перед `PLAY`/`SIMULATION`. После окончания матча в тот же день больше ничего не происходит (постматчевые травмы/дисквалификации падают в почту с `stops_sim = false`); `play_next_match` переводит дату на `match_date + 1`, и уже на следующий день при наличии `⚑` почта может открыться после закрытия `MatchOverlay`.
- **Очистка всей почты на смене сезона:** письма привязаны к контексту текущего сезона (офферы, травмы, отчёты), хранить архивы за 10 сезонов в JSON-сейве не нужно. Чтобы неразрешённые ультиматумы юниоров не зависали при очистке, `CareerYouthAcademy.on_season_reset` сбрасывает незавершённый статус ультиматума (переотправится в новом сезоне).
- **Дедлайн `choices = 14` дней:** даёт игроку 2 игровые недели (обычно 2–3 матча) на принятие решения (например, освободить зарплатный фонд под перевод юниора), не позволяя бесконечно откладывать ультиматум.
- **Независимость `inbox.read` и `acknowledged` подсистем:** прочтение письма в `INBOX` гасит только бейдж `INBOX`, а бейджи `TRANSFER CENTRE` / `YOUTH SCOUTS` сбрасываются при заходе в соответствующий раздел — пользователь не потеряет необработанный оффер или отчёт только потому, что пролистал список писем.

## Модель данных и схема сейва

Данные хранятся в `career.data["inbox"]` (v2-сейвы без этого ключа лениво читаются как пустые; при `Career.from_save()` `next_id` нормализуется в `int`):

```json
"inbox": {
  "next_id": 1,
  "emitted_keys": ["transfer.received:inc-42"],
  "messages": [
    {
      "id": "msg-1",
      "tab": "email",
      "archived": false,
      "date": "2026-07-04",
      "sender": "Chief Executive",
      "sender_kind": "other_club",
      "sender_club_id": "123",
      "sender_player_id": "",
      "to": "Manager Name",
      "subject": "Loan offer for H. Calhanoglu",
      "body": "CD Leganes have submitted a loan offer...",
      "category": "transfer.received",
      "source_key": "transfer.received:inc-42",
      "read": false,
      "stops_sim": true,
      "action": {
        "kind": "navigate",
        "label": "GO TO TRANSFER CENTRE",
        "route": {
          "tab": "transfers",
          "view": "centre",
          "subtab": "received",
          "player_id": "12345",
          "scout_id": ""
        }
      }
    }
  ]
}
```

### Поля письма

| Поле | Тип | Описание |
|---|---|---|
| `id` | `String` | Монотонный ключ `"msg-<next_id>"`. `next_id` **не сбрасывается** на смене сезона. |
| `tab` | `String` | `"email"` или `"player_chat"`. |
| `archived` | `bool` | Если `true`, письмо отображается во вкладке `ARCHIVE` вместо `tab`. |
| `date` | `String` | `YYYY-MM-DD` — дата карьеры на момент доставки. |
| `sender` | `String` | Отображаемое имя (`Chief Executive`, `Assistant Manager`, `Medical Team`, `Scout <Name>`, `<Player Name>`). |
| `sender_kind` | `String` | `"club"` (герб клуба карьеры) \| `"other_club"` (герб `sender_club_id`, fallback — герб клуба карьеры) \| `"player"` (портрет/силуэт `sender_player_id`) \| `"scout"` (герб клуба карьеры). |
| `sender_club_id` | `String` | Опциональный ID клуба для иконки справа в шапке. |
| `sender_player_id` | `String` | Опциональный ID игрока для портрета/силуэта справа в шапке. |
| `to` | `String` | Имя менеджера (`career.manager.name`). |
| `subject` | `String` | Тема письма (1 строка в списке, полная в шапке). |
| `body` | `String` | Текст письма (поддерживает `\n`). |
| `category` | `String` | Машинный тип (`transfer.received`, `youth.report`, `youth.ultimatum`, и т.д.). |
| `source_key` | `String` | Ключ идемпотентности в пределах сезона. Пишется в `emitted_keys` при создании — повторный `post` с тем же `source_key` (даже если письмо удалено вручную) в том же сезоне игнорируется. |
| `read` | `bool` | `false` до первого выбора письма в UI. |
| `stops_sim` | `bool` | `true` → флажок `⚑` в списке и остановка промотки `NEXT` с автооткрытием почты. |
| `action` | `Dictionary` / `null` | `null` (информационное), `navigate` или `choices`. |

### Единый контракт `route` (`action.kind == "navigate"`)

Все письма-переходы используют **одну** JSON-схему:
```json
{
  "tab": "transfers",
  "view": "centre",
  "subtab": "received",
  "player_id": "12345",
  "scout_id": ""
}
```

| Назначение | `tab` | `view` | `subtab` | `player_id` | `scout_id` | Реакция целевого экрана |
|---|---|---|---|---|---|---|
| Входящий оффер / ответ по входящему | `"transfers"` | `"centre"` | `"received"` | `<id>` | `""` | `CareerTransfersView.open(..., "centre", {"tab": "received", "player_id": id})` — вкладка `RECEIVED`, фокус на строке игрока (если есть). |
| Ответ клуба / контракта по нашему офферу | `"transfers"` | `"centre"` | `"sent"` | `<id>` | `""` | `CareerTransfersView.open(..., "centre", {"tab": "sent", "player_id": id})` — вкладка `SENT`, фокус на строке игрока (если есть). |
| Отчёт взрослого скаута | `"transfers"` | `"network"` | `"reports"` | `<id>` | `""` | `CareerTransfersView.open(..., "network", {"mode": "reports", "player_id": id})`. |
| Состав (прибытие, продление, травма, дискв., истекающий контракт) | `"squad"` | `"centre"` | `""` | `<id>` | `""` | `CareerSquadView.open_centre(player_id)` — сразу открывает `SQUAD CENTRE` с фокусом на игроке `player_id` (если есть в составе). |
| Ежемесячный отчёт молодёжного скаута / перехват | `"academy"` | `"scouts"` | `"reports"` | `<id>` | `<scout_id>` | `CareerAcademyView.open_route(route)` → `YOUTH SCOUTS`, вкладка `REPORTS`, фильтр по `scout_id` (если задан), фокус на `player_id`. |
| Завершение миссии молодёжного скаута | `"academy"` | `"scouts"` | `"scouts"` | `""` | `<scout_id>` | `CareerAcademyView.open_route(route)` → `YOUTH SCOUTS`, вкладка `SCOUTS`, фокус на слоте `scout_id`. |
| Уход из академии | `"academy"` | `"roster"` | `""` | `""` | `""` | `CareerAcademyView.open_route(route)` → `YOUTH ACADEMY`. |

Если целевой объект (`player_id` / `scout_id`) уже устарел или отсутствует, экран просто открывается на нужной вкладке без ошибки.

### Контракт `choices` (`action.kind == "choices"`)

```json
{
  "kind": "choices",
  "handler": "youth.ultimatum",
  "payload": { "player_id": "900000003" },
  "expires_at": "2026-07-18",
  "options": [
    { "id": "promote", "label": "PROMOTE TO FIRST TEAM", "enabled": true, "reason": "" },
    { "id": "wait", "label": "ASK TO WAIT", "enabled": true, "reason": "" },
    { "id": "release", "label": "RELEASE FROM ACADEMY", "enabled": true, "reason": "" }
  ],
  "resolved": false,
  "chosen_id": "",
  "chosen_label": "",
  "resolved_at": "",
  "resolution_note": ""
}
```

- **Регистрация и bootstrap обработчиков:**
  - `CareerInbox.register_handler(name: String, fn: Callable)` — регистрация кастомных обработчиков (удобно для тестов и будущих систем).
  - Встроенный диспетчер `CareerInbox._dispatch_handler(handler, career, catalog, payload, option_id)`: сначала ищет в `_handlers`, затем резолвит встроенные обработчики напрямую (в Этапе 2 — `"youth.ultimatum"` → `CareerYouthAcademy.handle_ultimatum`), чтобы ответ срабатывал сразу после загрузки сейва без предварительного входа в `ACADEMY`.
  - Точный формат ответа обработчика: `{"ok": bool, "error": String, "note": String}`. При неизвестном `handler` возвращается `{"ok": false, "error": "action handler unavailable", "note": ""}`.
- **Актуальное состояние опций:** при отображении неразрешённого `choices`-письма `CareerInbox.refresh_options(career, catalog, msg)` запрашивает опциональный validator обработчика (для `"youth.ultimatum"` проверяет `wage_fund_ok` для `PROMOTE TO FIRST TEAM` и при нехватке бюджета ставит `enabled = false, reason = "INSUFFICIENT BUDGET"`).
- **Выбор и истечение:**
  - Пока `resolved == false`, ручное удаление письма заблокировано (`Delete` возвращает ошибку / неактивен).
  - Успешный выбор выставляет `resolved = true`, `chosen_id`, `chosen_label`, `resolved_at = career.date`, `resolution_note = result["note"]`.
  - По истечении `expires_at` (`today >= expires_at`, `DEFAULT_CHOICE_DEADLINE_DAYS = 14`): `CareerInbox.process_due` вызывает обработчик с `option_id = "__expired__"`, фиксирует `resolved = true`, `chosen_id = "__expired__"`, `resolution_note = result["note"]` (fallback `"EXPIRED"`).
- **Внешнее закрытие:** `CareerInbox.resolve_external(career, msg_id, chosen_id, chosen_label, note)` — позволяет другим подсистемам (например, ручной `Promote`/`Release` на экране `YOUTH ACADEMY`) пометить открытое `choices`-письмо разрешённым.

## Лимиты, очистка и инварианты

- **Сортировка:** новые сверху (`date DESC`, при равной дате числовой суффикс `id DESC`).
- **Лимиты хранения:**
  - Активные (`archived == false`, суммарно `email` + `player_chat`): `MAX_ACTIVE = 100`. При переполнении вытесняются самые старые письма с `read == true` и без неразрешённого `choices` (если таких нет — самые старые без неразрешённого `choices`). Неразрешённое `choices`-письмо никогда не вытесняется.
  - Архив (`archived == true`): `MAX_ARCHIVE = 200`. При переполнении удаляется самое старое архивное письмо.
- **Архивирование и удаление:**
  - Во вкладках `EMAIL` и `PLAYER CHAT`: доступны `ARCHIVE` (`archived = true`, `read = true`) и `DELETE` (заблокировано при неразрешённом `choices`).
  - Во вкладке `ARCHIVE`: доступно **только `DELETE`** (действия `UNARCHIVE` нет).
- **Смена сезона (`CareerSeason.next_season`):**
  - `CareerInbox.reset_season(career)` очищает `messages = []` и `emitted_keys = []` (удаляются и входящие, и архив); `next_id` сохраняется.
  - Сразу после этого вызывается `CareerYouthAcademy.on_season_reset(career)` (Этап 2), сбрасывающий незавершённые ультиматумы.
- **Read-модели без мутации сейва:** `unread_counts(career)`, `latest_preview(career)`, `list_messages(career, tab)` читают `career.data.get("inbox", {})` и **никогда не создают ключ `"inbox"`** в `career.data`.

## Источники писем и формулы `source_key`

### 1. Существующие системы карьеры

| Реальный `event["type"]` | Вкладка | `stops_sim` | Отправитель (`sender_kind`) | `source_key` | `route` |
|---|---|---|---|---|---|
| `transfer.received` | `email` | `true` | `Chief Executive` (`other_club`, `event.club_id`) | `transfer.received:<offer_id>` | `transfers / centre / received / <player_id>` |
| `transfer.incoming.accepted` / `refused` / `expired` | `email` | `false` (`true` для `accepted`) | `Chief Executive` (`other_club`, `event.club_id`) | `transfer.incoming:<offer_id>:<status>:<date>` | `transfers / centre / received / <player_id>` |
| `transfer.departure` | `email` | `false` | `Chief Executive` (`player`, `event.player_id`) | `transfer.departure:<player_id>:<date>` | `squad / centre / "" / ""` |
| `transfer.offer.accepted` / `refused` / `counter` | `email` | `true` | `Chief Executive` (`other_club`, `event.club_id`*) | `transfer.offer:<offer_id>:<status>:<date>` | `transfers / centre / sent / <player_id>` |
| `transfer.contract.accepted` / `refused` / `counter` | `email` | `true` | `Chief Executive` (`player`, `event.player_id`) | `transfer.contract:<player_id>:<status>:<date>` | `transfers / centre / sent / <player_id>` |
| `transfer.completed` | `email` | `false` | `Chief Executive` (`player`, `event.player_id`) | `transfer.completed:<player_id>:<date>` | `squad / centre / "" / <player_id>` |
| `contract.negotiation.accepted` / `refused` / `counter` | `email` | `true` | `Chief Executive` (`player`, `event.player_id`) | `contract.neg:<player_id>:<status>:<date>` | `squad / centre / "" / <player_id>` |
| `scouting.report.ready` | `email` | `false` | `Scout <Name>` (`scout`) | `scouting.report:<player_id>:<date>` | `transfers / network / reports / <player_id>` |
| `scouting.found` | — | — | **Игнорируется** (не создаёт письмо) | — | — |
| `squad.injury` / `squad.suspension` (из `CareerCondition.apply_match_outcome`) | `email` | `false` | `Medical Team` / `Assistant Manager` (`player`) | `squad.<kind>:<player_id>:<date>` | `squad / centre / "" / <player_id>` |
| Истекающий контракт (`check_expiring_contracts`) | `email` | `false` | `Chief Executive` (`player`) | `contract.expiring:<season_start>:<player_id>` | `squad / centre / "" / <player_id>` |

*\*В `CareerTransferOffers.process_due` (стр. 243) добавляется поле `"club_id": CareerWorldMarket.current_club_id(career, player_id, str(player.get("team_id", "")))` в словарь события (объект `player` уже загружен строкой выше), чтобы письмо всегда получало герб клуба-продавца.*

- **Травмы и дисквалификации:** `CareerCondition.apply_match_outcome(...)` меняется с `void` на возврат `Array` словарей новых травм/дисквалификаций игроков клуба карьеры (`{"type": "squad.injury"|"squad.suspension", "player_id": ..., "player_name": ..., "detail": ...}`). `CareerHub._play_current_match()` передаёт этот массив в `CareerInbox.ingest_events(career, catalog, match_events, match_date)` с датой сыгранного матча (до сдвига даты на `match_date + 1`).
- **Истекающие контракты (`CareerInbox.check_expiring_contracts`):** вызывается в `CareerAdvance.tick` при переходе на новый месяц (или 1-го числа). Чтобы не зависеть от реальных системных часов в `career.created_at`, проверяется остаток до конца текущего сезона `days_left = CareerSearch.date_diff_days(today, CareerSeason.season_end(career))`: если `0 <= days_left and days_left <= 186`, то для каждого `player_id` в `career.player_ids` с `int(career.player_contracts[player_id].get("years", 0)) <= 1` отправляется одно напоминание за сезон (`source_key = "contract.expiring:%s:%s" % [career.season_start, player_id]`).

### 2. События Этапа 2 (Молодёжная академия)
Подробно описаны в `2026-12-14-career-youth-academy.md`:
- `youth.report` (`email`, `stops_sim = true`, `source_key = "youth.report:<scout_id>:<started_at>:<reports_sent>"`, `route = academy / scouts / reports / "" / <scout_id>`).
- `youth.mission_done` (`email`, `stops_sim = false`, `source_key = "youth.mission_done:<scout_id>:<started_at>"`, `route = academy / scouts / scouts / "" / <scout_id>`).
- `youth.poached` (`email`, `stops_sim = false`, `source_key = "youth.poached:<player_id>"`, `route = academy / scouts / reports / <player_id> / <scout_id>`).
- `youth.ultimatum` (`player_chat`, `stops_sim = true`, `source_key = "youth.ultimatum:<player_id>:<stage>:<season_start>"`, `action: choices`).
- `youth.left` (`email`, `stops_sim = false`, `source_key = "youth.left:<player_id>:<date>"`, `route = academy / roster / "" / "" / ""`).

## Пошаговый календарь, `CareerAdvance.tick` и остановка `NEXT`

### 1. Изменения в `CareerAdvance.tick`
- Порядок подшагов:
  1. Существующие шаги (`CareerEurope`, `CareerConfederation`, `CareerIncomingOffers`, `CareerWorldMarket`, `CareerTransferOffers`, `CareerTransferContracts`, `CareerSquadActions`, `CareerScouting`).
  2. (Этап 2) `CareerYouthScouting.process_due`, `CareerYouthAcademy.process_due`, `CareerYouthGrowth.process_due`.
  3. `CareerInbox.ingest_events(career, catalog, events, reference)`.
  4. `CareerInbox.check_expiring_contracts(career, catalog, reference)`.
  5. `CareerInbox.process_due(career, catalog, reference)`.
- `CareerAdvance._signature(career)` дополняется числом писем в `inbox`, числом `read == false`, числом неразрешённых `choices` (и в Этапе 2 — счётчиками `youth_*` и `generated_players`), чтобы фоновые изменения всегда ставили `changed = true`.
- `tick()` возвращает дополнительный ключ `"inbox_stop_id": String` — ID первого нового письма, созданного в этот тик с `stops_sim == true` (или `""`).

### 2. Единый шаг дня в `CareerHub` (`_step_calendar_day`)
Чтобы избежать рассинхрона `CareerSeason.advance_to` и `CareerAdvance.tick` и одинаково работать в живом UI и в headless-тестах:
- Вводится единая функция `CareerHub._step_calendar_day(day: String) -> Dictionary`:
  1. Двигает календарь и симулирует чужие матчи за день `day` (`CareerSeason.advance_to` / `advance_days` до `day`).
  2. Вызывает `CareerAdvance.tick(_career, CareerSession.catalog, day)`.
  3. Возвращает `{"inbox_stop_id": String, "intros": Array, "changed": bool}`.
- **В живом режиме (`not UiTransition.instant`):** `_run_advance` на каждом таймер-тике (`ADVANCE_TICK`) шагает `_sim_date` на `+1` день и вызывает `_step_calendar_day(_sim_date)`:
  - Если `not intros.is_empty()`: сохраняет `_pending_inbox_stop_id = step["inbox_stop_id"]`, останавливает промотку и показывает `CareerIntro`. После закрытия `CareerIntro`, если `_pending_inbox_stop_id != ""` — сохраняет сейв, пересобирает снапшот и **открывает `CareerInboxView`** на этом письме (вместо `_resume_advance`); иначе продолжает `_resume_advance`.
  - Иначе, если `step["inbox_stop_id"] != ""`: останавливает промотку (`_advancing = false`), сохраняет сейв, обновляет `CENTRE` (в том числе если `day == match_date` — на фоне уже отображается матч-дэй `PLAY`/`SIMULATION`), и **сразу открывает `CareerInboxView`** на письме `inbox_stop_id`. После закрытия `CareerInboxView` игрок оказывается в `CENTRE` на этом дне (в день матча — прямо перед кнопками `PLAY`/`SIMULATION`).
- **В headless-режиме (`UiTransition.instant == true`):** синхронный цикл `while _career.date < target_date` вызывает то же `_step_calendar_day(next_day)`:
  - `CareerIntro` помечается увиденным сразу (как и раньше).
  - Если `step["inbox_stop_id"] != ""`: цикл **немедленно прерывается** на `next_day`, сейв сохраняется, `_last_inbox_stop_id` запоминается (экран почты в headless не блокирует ввод, но дата карьеры стоит ровно на дне важного письма).
- **Удаление дублирования:** из `_commit_advance` убирается повторный вызов `CareerAdvance.tick` (все пройденные дни уже тикнуты пошагово).
- **После матча (`_play_current_match`):**
  1. Фиксируется результат матча за `match_date`; постматчевые травмы/дисквалификации пишутся в `CareerInbox` на `match_date` (`stops_sim = false`).
  2. `CareerSeason.play_next_match` сдвигает дату на `match_date + 1`, вызывается `CareerAdvance.tick` на `match_date + 1`.
  3. Если на `match_date + 1` (уже следующий день) пришёл `inbox_stop_id != ""`, он сохраняется в `_pending_inbox_stop_id` и открывает `CareerInboxView` сразу после закрытия `MatchOverlay` (при `not UiTransition.instant`).

## UI и навигация

### Иконки
В `assets/ui/icons/` добавляются 3 SVG-иконки в общем стиле (монохромные, `UiIcon`):
- `mail.svg` — закрытый конверт (плитка `INBOX` и непрочитанное письмо в `EMAIL`).
- `mail_open.svg` — открытый конверт (прочитанное письмо в `EMAIL` / `ARCHIVE`).
- `chat.svg` — иконка сообщения/диалога (письма в `PLAYER CHAT`).

### Плитка `INBOX` на `CENTRE`
- В `scenes/career_hub.tscn` узел `NewsTile` перепрофилируется в живую плитку `InboxTile` (или сохраняется имя узла с новой логикой в `career_hub.gd`):
  - Снимается `chip = "SOON"`, выставляется `glyph_name = "mail"`, убирается `FOCUS_NONE` в `career_hub.gd:122`, подключаются `pressed` → `_open_inbox()` и `focus_entered`.
  - Маппинг в `BentoTile`:
    - `title`: `"INBOX"`
    - `subtitle`: тема последнего непрочитанного письма (или последнего письма; если пусто — `"No messages"`)
    - `meta`: отправитель + дата последнего письма (например, `"Chief Executive · 4 JUL 2026"`, пусто если писем нет)
    - `badge`: `""` если непрочитанных `0`, иначе `"%d NEW" % unread`

### Экран `CareerInboxView` (`scripts/ui/career_inbox_view.gd`)
Открывается поверх тела хаба (скрывает главные табы, крошка `CAREER › INBOX`, fade+scale `150/240` мс). При открытии вызывает `UiMusic.block_shortcuts(self)`, при закрытии снимает. Во всех обработчиках ввода `CareerHub` (`_input()`, `_on_nav_moved()`, `_on_nav_confirmed()`, `_on_nav_cancelled()`, `_on_nav_tab_*()`) добавляется гвард `_inbox_open`, чтобы ввод и `Q/E/S` не перехватывались хабом под почтой.

Раскладка (`1920×1080`, `UiTokens` / `UiTheme`):
- **Верхняя полоса вкладок (`UiTabBar`):** `EMAIL` (бейдж непрочитанных), `PLAYER CHAT` (бейдж непрочитанных), `ARCHIVE` (без бейджа).
- **Левая колонка (~46% ширины):** скроллируемый список строк `CareerInboxRow`:
  - Слева — `mail` / `mail_open` / `chat` (`UiIcon`).
  - Центр — отправитель (`Inter 600`) + тема (`Barlow 700`, обрезка многоточием).
  - Справа — дата в едином формате хаба (`CareerScoutReportsFeed._date_label`: **`4 JUL 2026`**) и флажок `⚑` (если `stops_sim == true` и письмо непрочитано или `choices.resolved == false`).
- **Правая колонка (~54% ширины):** карточка письма:
  - Шапка: `DATE` (`4 JUL 2026`), `FROM`, `TO`, `SUBJECT` + герб клуба / портрет-силуэт игрока (`64×64`) справа.
  - Тело письма (`Label`, перенос строк, вертикальный скролл).
  - Нижний блок действий:
    - `action == null` — пусто.
    - `action.kind == "navigate"` — широкая кнопка действия (`↵ <action.label>`).
    - `action.kind == "choices"` и `resolved == false` — вертикальный список кнопок вариантов (`CareerPlayerPane.ActionRow`-стиль; disabled-варианты с тикетом `reason`, например `INSUFFICIENT BUDGET`) + строка `RESPOND BY 18 JUL 2026`.
    - `action.kind == "choices"` и `resolved == true` — строка статуса (`DECISION: <chosen_label>` или `resolution_note`).
- **Пустое состояние:** `NO MESSAGES IN THIS FOLDER`.

### Управление (`UiNav` + `UiHintsBar`) — без конфликтов
- `Up` / `Down`: перемещение по списку писем (сразу помечает письмо `read = true` и обновляет правую панель) или по вариантам `choices`, когда фокус справа.
- `Enter` / `A` (или `Right`):
  - На письме с `navigate` → выполняет переход по `route`.
  - На письме с неразрешённым `choices` → переводит фокус на варианты ответа справа (`Left` / `Esc` / `B` возвращает фокус на список писем); `Enter` / `A` на активном варианте применяет выбор.
- `Q` / `E` / `TAB` (клавиатура), `LB` / `RB` (геймпад) или `Left` / `Right` на `UiTabBar`: переключение вкладок `EMAIL` / `PLAYER CHAT` / `ARCHIVE`.
- `F` (клавиатура) / `Y` (геймпад): `ARCHIVE` (только в `EMAIL` и `PLAYER CHAT`; в `ARCHIVE` скрыто).
- `X` / `Del` (клавиатура) / `X` (геймпад): `DELETE` (заблокировано для неразрешённого `choices`).
- `Esc` / `B`: закрыть Почтовый ящик и вернуться в `CENTRE`.
- Мышь: клик по вкладке, строке письма, кнопке действия / варианта, кнопкам `ARCHIVE` / `DELETE` в нижней панели.

## Архитектура файлов

**Новые файлы:**
- `scripts/career/career_inbox.gd` (`CareerInbox`)
- `scripts/ui/career_inbox_view.gd` (`CareerInboxView`)
- `assets/ui/icons/mail.svg`, `assets/ui/icons/mail_open.svg`, `assets/ui/icons/chat.svg`

**Изменения в существующих файлах:**
- `scripts/career/career.gd` — нормализация `inbox.next_id` в `from_save()`.
- `scripts/career/career_advance.gd` — вызов `CareerInbox` (`ingest_events`, `check_expiring_contracts`, `process_due`), обновление `_signature()`, возврат `inbox_stop_id`.
- `scripts/career/career_transfer_offers.gd` — добавить `"club_id"` в событие `process_due`.
- `scripts/career/career_condition.gd` — возврат массива новых травм/дисквалификаций из `apply_match_outcome()`.
- `scripts/career/career_season.gd` — `CareerInbox.reset_season(career)` в `next_season()`.
- `scripts/ui/career_transfers_view.gd` + `scripts/ui/career_transfer_centre.gd` — параметр `payload` в `open()`, трансляция `subtab → tab/mode`, опциональный фокус `player_id`.
- `scripts/ui/career_squad_view.gd` — `open_centre(player_id := "")`.
- `scripts/ui/career_hub.gd` + `scenes/career_hub.tscn` — живая плитка `INBOX`, хост `CareerInboxView`, `_step_calendar_day`, очередь `CareerIntro → Inbox`, обработка `inbox_stop_id` и гварды `_inbox_open`.

## План проверки (Тесты)

1. `tests/check_career_inbox.gd` (headless):
   - Read-методы без ключа `inbox` не мутируют сейв (`to_save()` идентичен).
   - `post`, дедупликация через `emitted_keys` (включая повторный `post` после `delete`), сортировка, `mark_read`, `archive`, `delete`.
   - Лимиты `100` активных / `200` архивных; неразрешённые `choices` не вытесняются и не удаляются.
   - `choices`: bootstrap диспетчера, успех, ошибка, `resolve_external`, автоистечение через 14 дней (`__expired__`).
   - `CareerInbox.reset_season` в `CareerSeason.next_season` (очистка `messages` и `emitted_keys`, сохранение `next_id`).
   - Интеграция с `CareerAdvance.tick`: `transfer.received`, `transfer.offer.*` (с `club_id`), `scouting.report.ready`, игнор `scouting.found`, `check_expiring_contracts`, `inbox_stop_id`, `changed == true`.
   - Постматчевые события из `CareerCondition.apply_match_outcome`.
   - Round-trip `CareerSaveStore` (`to_save() == from_save().to_save()`).
2. `tests/check_career_inbox_ui.gd` (headless):
   - Живая плитка `INBOX` на `CENTRE` (бейдж, превью, фокус).
   - Открытие/закрытие, `EMAIL / PLAYER CHAT / ARCHIVE`, пометка прочитанным при выборе, независимость от `acknowledged`.
   - `navigate` (точные переходы в `Transfer Centre › received/sent`, `Scouting › reports`, `Squad Centre`), `choices` (инлайн-выбор и disabled при `enabled == false`).
   - `F/Y` Archive, `X/Del` Delete (и только `Delete` в `ARCHIVE`, блокировка удаления неразрешённого `choices`), отсутствие утечки клавиш `Q/E/S` в `CareerHub`.
   - Пошаговая остановка `NEXT` в `UiTransition.instant` ровно на дне важного письма (включая день матча) и симуляция чужих матчей за пройденные дни.
