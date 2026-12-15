# Career Office (Финансы, Ожидания руководства, Сводка карьеры, Вакансии, Молодёжка) — v1

Status: draft (ready for audit & staged implementation), 2026-12-15.  
Зависимости: `scripts/career/career.gd`, `scripts/career/career_factory.gd`, `scripts/career/career_advance.gd`, `scripts/career/career_season.gd`, `scripts/career/career_squad.gd`, `scripts/career/career_squad_actions.gd`, `scripts/career/career_transfer_offers.gd`, `scripts/career/career_transfer_contracts.gd`, `scripts/career/career_incoming_offers.gd`, `scripts/career/career_scouting.gd`, `scripts/career/career_youth_scouting.gd`, `scripts/career/career_youth_academy.gd`, `scripts/career/career_inbox.gd`, `scripts/ui/career_hub.gd`, `scripts/ui/career_hub_model.gd`, `scripts/ui/career_squad_view.gd`, `scripts/ui/career_academy_view.gd`.  
Связанные спеки: `docs/superpowers/specs/2026-12-14-career-inbox.md`, `docs/superpowers/specs/2026-12-14-career-youth-academy.md`.

---

## 1. Проблема и цель

Сейчас вкладка `OFFICE` в хабе карьеры остаётся единственным плейсхолдером (`CareerHubModel.PLACEHOLDER_TABS = ["office"]`), а экономика клуба сведена к одному полю `career.balance` с грубым правилом `4 × ФОТ <= balance` без доходов, расходов, распределения бюджета, целей руководства, репутации тренера, истории карьеры и смены клуба. При этом `ACADEMY` занимает отдельную верхнюю вкладку, хотя логически относится к управлению клубом и компактно помещается в `OFFICE`.

**Цель:** превратить `OFFICE` в полноценный управленческий центр менеджера в дизайн-системе OpenFootball (`UiTokens`, `BentoTile`, `UiTabBar`, `UiHintsBar`, английский UI, высокая читаемость с расстояния ТВ/дивана), объединяющий:
1. Сквозную верхнюю шапку менеджера в хабе (`Club Crest · Manager · Club | TRUST | AUTH`).
2. Двухбюджетную финансовую модель (`transfer_budget` + `wage_budget`, ползунок `52:1`) с операционным P&L сезона, финансовым журналом и бесшовным переводом всех существующих трансферов/контрактов/скаутов/академии.
3. Ожидания руководства (`Board Expectations`), доверие текущего клуба (`TRUST`), сквозной авторитет карьеры (`AUTH`), предупреждения, увольнение и режим «без клуба» (`UNEMPLOYED`).
4. Просмотр вакансий (`Browse Jobs`), входящие предложения, самостоятельные заявки в **любой клуб мира** (ответ 1–4 месяца), добровольную отставку (`RESIGN`), механику удержания руководством (`Board Counter-Offer`) и немедленную смену клуба (включая переход в другую страну/лигу посреди сезона).
5. Сводку по карьере (`My Career`) с переключением `OVERALL / BY SEASON` и архивацией сезонов/клубов.
6. Перенос Молодёжного состава и Молодёжных скаутов из отдельной вкладки `ACADEMY` в единую переключаемую плитку внутри `OFFICE`.

---

## 2. Цели и границы (Scope / Non-Goals)

### Входит в v1
- **Вкладки хаба:** 4 вкладки в нашем скоупе — `CENTRE · SQUAD · TRANSFERS · OFFICE` (`ACADEMY` удаляется из верхнего бара; `CareerHub` остаётся открытым для добавления 5-й вкладки параллельным агентом — без жёстких индексов `3`/`4` в роутинге).
- **`INBOX` только в `CENTRE`:** почтовый ящик не дублируется в `OFFICE`, бейдж непрочитанных писем остаётся на `CENTRE`.
- **Удаление заглушки `CHANGE CLUB` из `SQUAD`:** из `CareerSquadView.OVERVIEW_TILES` убирается отключённая плитка `"change"` (смена клуба теперь живёт в `OFFICE › BROWSE JOBS`).
- **Сквозная шапка менеджера (`CareerHeaderBar`):** полоса `56 px` над `TabBar` внутри `PanelWrap`; герб, имя тренера, клуб (или `UNEMPLOYED`), крупные бейджи `TRUST` и `AUTH`.
- **Пять крупных плиток на лендинге `OFFICE`:** `BOARD EXPECTATIONS`, `FINANCES`, переключаемая `YOUTH ACADEMY / YOUTH SCOUTS` (мышь / правый стик / `Z` / `X`), `MY CAREER`, `BROWSE JOBS`.
- **Реальная финансовая модель (`CareerFinances`):** `transfer_budget`, `wage_budget`, ползунок `52:1`, операционный P&L сезона (`OVERVIEW`), журнал операций с фильтрами `ALL / TRANSFERS / CLUB OPS` и месячной агрегацией рутины (`TRANSACTIONS`), сезонный расчёт нового бюджета, перевод всех существующих трат/проверок (`CareerSquad`, `CareerTransferOffers`, `CareerTransferContracts`, `CareerIncomingOffers`, `CareerSquadActions`, `CareerScouting`, `CareerYouthScouting`, `CareerYouthAcademy`) и ленивая миграция v2-сейвов.
- **Руководство и рейтинги (`CareerBoard`):** `TRUST` (`0–100`) и `AUTH` (`0–100`), 5 категорий задач на 1 сезон с приоритетами, живой прогресс, предупреждения и увольнение.
- **Вакансии и смена клуба (`CareerJobs`):** входящие предложения (успешному тренеру и перед окнами в `UNEMPLOYED`), заявки в любой клуб мира (до 3 активных, ответ 1–4 месяца через `Inbox`, быстрый письменный отказ в течение 6 мес. после отказа без блокировки кнопки), `RESIGN`, `Board Counter-Offer` (при `TRUST >= 85`, 1 раз за сезон), немедленная смена клуба с синхронизацией календаря новой лиги, полноценный режим `UNEMPLOYED`.
- **Сводка по карьере (`CareerSummary`):** `OVERALL / BY SEASON`, все ключевые метрики, косметическая зарплата менеджера, архивация при смене сезона и смене клуба.

### Не входит в v1 (Non-Goals)
- Влияние `AUTH` на мораль игроков и трансферные переговоры (в v1 `AUTH` влияет только на вакансии, одобрение заявок и зарплату менеджера).
- Многосезонные (2–3 года) задачи руководства — в v1 все цели односезонные.
- Сборные команды (national team jobs / вкладка сборных в `My Career`).
- Неустойка за расторжение контракта игрока (`Release Player` остаётся бесплатным, только возвращает недельную зарплату в `wage_budget`).
- Симуляция реальных продаж футболок / мерча (категория `Brand Exposure` использует только измеримые игровые цели).
- Повышение `SAVE_VERSION` — остаётся `version = 2` с ленивой инициализацией новых блоков на старых сейвах.

---

## 3. Компоновка хаба, шапка менеджера и лендинг `OFFICE`

### 3.1. Главные вкладки хаба (`CareerHubModel`)
- `TABS` и `TAB_IDS` обновляются до `["CENTRE", "SQUAD", "TRANSFERS", "OFFICE"]` и `["centre", "squad", "transfers", "office"]`.
- `PLACEHOLDER_TABS` становится пустым `[]`.
- Во избежание конфликтов с параллельной веткой, добавляющей 5-ю вкладку: `CareerHub._apply_tab()`, `_on_inbox_route()` и переходы по вкладкам определяют текущую секцию **по `tab_id` (`CareerHubModel.TAB_IDS[_tab]`)**, а не по зашитым индексам `0..3`.
- Старые сейвы, где `career.hub_tab == "academy"`, при загрузке в `CareerHub._ready()` мягко переводятся на `"office"`.
- Маршруты `Inbox` с `route.tab == "academy"` (`youth.report`, `youth.mission_done`, `youth.poached`, `youth.ultimatum`) в `CareerHub._on_inbox_route()` автоматически маршрутизируются в `office` (`office_view.open_route(...)` → `youth_roster` или `youth_scouts`), чтобы старые письма и генераторы `CareerYouthScouting`/`CareerYouthAcademy` не ломались. Новые письма также могут писать `tab: "office"`.

### 3.2. Сквозная шапка менеджера (`CareerHeaderBar`, `scripts/ui/career_header_bar.gd`)
В `CareerHub._layout()` внутри `PanelWrap` над `TabBar` выделяется полоса:
- Высота: `HEADER_H := 56.0`, зазор до `TabBar`: `HEADER_GAP := 10.0`.
- Суммарная высота `PanelWrap`: `56 + 10 + 52 + 10 + 626.4 + 16 + 36 ≈ 806.4 px` (из `1080 px` — по ~137 px свободных полей сверху и снизу, без пересечения с 5-й вкладкой).
- **Геометрия внутри `1480 × 56`**:
  - **Левая плашка** (тёмная поверхность `UiTokens.DARK_BG` / `UiTokens.SURFACE` с акцентной левой линейкой `4 px`):
    - `[Герб клуба 38×38]` (в `UNEMPLOYED` — нейтральная иконка портфеля/тренера)
    - **Имя менеджера** (`Barlow 700, 24 px`) + **Клуб · Лига** (`Inter 500, 15 px`, в `UNEMPLOYED` — `UNEMPLOYED · FREE AGENT`).
  - **Правая группа бейджей** (крупные, высококонтрастные, табличные цифры для чтения с дивана):
    - **`TRUST`** (скрыт в `UNEMPLOYED`): подпись `TRUST` (`Inter 600, 12 px`) + цифра `0..100` (`Barlow 700, 28 px`), цвет индикатора по порогам: `>= 75` зелёный/лайм, `50..74` нейтральный/янтарный, `< 50` красный.
    - **`AUTH`** (виден всегда): подпись `AUTH` (`Inter 600, 12 px`) + цифра `0..100` (`Barlow 700, 28 px`) в акцентной рамке.
- **Видимость:** отображается на всех вкладках хаба и их встроенных подэкранах (`OFFICE`, `SQUAD`, `TRANSFERS`, `INBOX`), автоматически скрывается на полноэкранных оверлеях (`CareerMatchOverlay`, `CareerTournamentView`, `GpfGamePlan`, `CareerTournamentIntro`).
- Не получает клавиатурный/геймпадный фокус (`focus_mode = FOCUS_NONE`).

### 3.3. Лендинг `OFFICE` (`CareerOfficeView`, `scripts/ui/career_office_view.gd`)
Хост следует контракту `CareerTransfersView` / `CareerAcademyView`: сигналы `changed`, `view_changed`, `view_opening(view)`, `exit_requested`, `tab_requested(delta)`, `edge_requested(direction)`, анимация подэкранов fade+scale `150/240 мс`, крошки `CAREER › OFFICE › <VIEW>`.

**5-плиточная асимметричная сетка в области `1480 × 626.4` (`GAP = 10`):**
- **Верхний ряд** (`height ≈ 348 px`):
  1. **`BOARD EXPECTATIONS`** (слева, ширина ~`880 px`): крупная цифра `TRUST` + вердикт (`ON TRACK` / `EXCEEDING` / `AT RISK` / `CRITICAL`), 2–3 приоритетные активные задачи с живым статусом. В `UNEMPLOYED` — приглушённая карточка `UNAVAILABLE WHILE UNEMPLOYED`.
  2. **`FINANCES`** (справа, ширина ~`590 px`): 3 чётких блока с крупными цифрами — **PROFIT** (со стрелкой ▲/▼ и цветом), **TRANSFER BUDGET**, **WAGE BUDGET** (`/wk`). В `UNEMPLOYED` — заблокирована.
- **Нижний ряд** (`height ≈ 268 px`):
  3. **`YOUTH` (переключаемая плитка, ширина ~`580 px`)**: два режима в одной плитке — **`YOUTH ACADEMY`** (число воспитанников `N / 16`, бейдж `ULTIMATUM` при наличии) и **`YOUTH SCOUTS`** (активные скауты `N / 3`, бейдж `N NEW` при новых отчётах). В правом нижнем углу — **2-точечный индикатор со стрелками/кликом** и подсказка переключения (`R` на геймпаде / `Z` `X` на клавиатуре). В `UNEMPLOYED` — заблокирована.
     - Переключение режима:
       - Мышь: клик по точкам/стрелкам (или колесо прокрутки при наведении) переключает режим без открытия; клик по телу плитки открывает текущий режим.
       - Геймпад: горизонтальный наклон **правого стика** (`JOY_AXIS_RIGHT_X`, deadzone `0.55`, антидребезг пока стик не вернётся в центр) при фокусе на плитке.
       - Клавиатура: клавиши **`Z` / `X`** (или **`[` / `]`**) при фокусе на плитке (не конфликтуют с `Q`/`E` переключения вкладок и со стрелками навигации по сетке).
     - Нажатие `A/Enter` открывает `CareerYouthRosterView` (в режиме `YOUTH ACADEMY`) или `CareerYouthScoutsView` (в режиме `YOUTH SCOUTS`) — оба существующих компонента встраиваются прямо в `CareerOfficeView` без переписывания.
  4. **`MY CAREER`** (центр, ширина ~`440 px`): иконка профиля, число клубов, трофеев и текущая зарплата менеджера. Активна **всегда** (включая `UNEMPLOYED`).
  5. **`BROWSE JOBS`** (справа, ширина ~`440 px`): иконка портфеля, бейдж `N OFFERS` (если есть входящие предложения) и счётчик `M PENDING` (если есть активные заявки). Активна **всегда** (включая `UNEMPLOYED`).

**Навигация по сетке `OFFICE`:** через общий `UiFocusGrid` по реальным прямоугольникам плиток (`Up` с верхнего ряда → полоса вкладок; `Left/Right` с края → `edge_requested`; `B/Esc` с лендинга → возврат на `CENTRE`, из подэкрана → на лендинг `OFFICE`). В `UNEMPLOYED` заблокированные плитки пропускаются фокусом — начальный фокус при входе в `OFFICE` встаёт на `BROWSE JOBS`.

---

## 4. Финансовая модель (`CareerFinances`, `scripts/career/career_finances.gd`)

### 4.1. Принцип разделения контуров
Чтобы избежать софтлоков (когда еженедельные зарплаты съедают трансферный бюджет во время переговоров), модель разделяет два связанных, но защищённых контура (как в FIFA):
1. **Оперативные бюджеты (`transfer_budget` и `wage_budget`)** — жёсткие лимиты, которыми управляет менеджер в течение сезона:
   - `transfer_budget` (int, €) — доступно на трансферные суммы, арендные взносы, выкуп по клаусе и найм скаутов (взрослых и молодёжных).
   - `wage_budget` (int, €/нед) — **свободный** недельный лимит сверх текущего ФОТ (основа + академия + зарезервированные зарплаты `pending_transfers`), доступный на новые контракты, продления, подписание юниоров (`€500/нед`) и перевод в основу.
   - **Ползунок распределения (`allocate`):** переводит средства между бюджетами по фиксированному курсу **`WAGE_MULTIPLIER = 52`** (`€52` трансферного бюджета ↔ `€1/нед` зарплатного):
     - Общий пул `pool = transfer_budget + wage_budget * 52`.
     - При выборе доли трансферного бюджета `ratio ∈ [0.0, 1.0]` (шаг `1%`, ускоренный шаг `5%` на `LB/RB` или `Shift`):
       - `new_wage = int(floor(float(pool) * (1.0 - ratio) / 52.0))`
       - `new_transfer = pool - new_wage * 52`
     - Инвариант: `new_transfer >= 0`, `new_wage >= 0`, и `new_transfer + new_wage * 52 == pool` (без утечки и генерации денег из-за округлений).
2. **Сезонный P&L (`revenue`, `expenses`, `profit = revenue - expenses`, `club_worth`, `club_worth_forecast`)** — операционная экономика клуба:
   - Регулярные билеты домашних матчей, ежемесячная доля ТВ-прав и еженедельный ФОТ пишутся в P&L сезона и в журнал операций, влияют на **`club_worth`**, выполнение **финансовых задач руководства** и размер **нового сезонного бюджета**, но **не** списываются из текущего `transfer_budget` посреди сезона.
   - Призовые за кубковые раунды / еврокубки и сделки на трансферном рынке влияют **и** на P&L, **и** на `transfer_budget` (поступления: +fee в `transfer_budget` и +в `revenue`; траты: −fee из `transfer_budget` и +в `expenses`).

### 4.2. Инициализация и сезонное пополнение
- **Стартовый бюджет клуба** (при создании карьеры или при переходе в новый клуб):
  - Пусть `squad_value` — сумма рыночных стоимостей состава клуба, `weekly_bill` — текущий недельный ФОТ (основа + академия).
  - Базовый сезонный пул: `base_pool = maxi(1_000_000, round_1000(squad_value * 0.25))` (согласовано с текущей константой `CareerSquad.STARTING_BALANCE_RATIO = 0.25`).
  - Разбивка `80% / 20%`:
    - `wage_budget = maxi(2_000, int(floor(base_pool * 0.20 / 52.0)))` (округляется до `€100`), но не больше `floor(base_pool / 52.0)`.
    - `transfer_budget = maxi(0, base_pool - wage_budget * 52)`.
  - Сохраняются `starting_transfer_budget = transfer_budget` и `starting_wage_budget = wage_budget` для отображения на вкладке `BUDGET`.
- **Ленивая миграция v2-сейвов** (`ensure_initialized(career, catalog)`):
  - Если в сейве нет `career.data["finances"]`: берётся текущий `bal = int(career.balance)` (если `null` → считается через `base_pool`), раскладывается в `80% / 20%` (`wage_budget` + `transfer_budget`), текущие записи `career.transfer_history` текущего сезона (где `from_club_id == club_id` или `to_club_id == club_id`) переносятся в `ledger` и `revenue`/`expenses`, чтобы экран `FINANCES` не был пустым на уже идущей карьере.
  - Поле `career.balance` поддерживается синхронизированным с `transfer_budget` как read-mirror для обратной совместимости внешних читателей; все записи идут строго через `CareerFinances`.
- **На смене сезона (`CareerFinances.on_season_rollover(career, catalog, review)`):**
  - Рассчитываются **итоговые призовые лиги** (по `tier` и итоговому `position`) и добавляются в закрываемый сезон перед сбросом.
  - Новый базовый пул `next_pool = maxi(1_000_000, round_1000(squad_value * 0.22 + clamp(last_profit, -0.30 * base, +0.40 * base) * 0.50 + league_prize))`, где `squad_value` считается уже после `rollover_values`.
  - Новый пул делится `80% / 20%` на `transfer_budget` и `wage_budget` (с гарантированным минимумом `wage_budget >= maxi(2_000, round_100(weekly_bill * 0.08))`, если `next_pool` позволяет).
  - Сбрасываются сезонные счётчики `revenue`, `expenses`, `ledger`, `monthly_rollups`, обновляются `starting_*`.

### 4.3. Статьи доходов, расходов и оценка стоимости клуба
| Статья | Когда начисляется | P&L | `transfer_budget` | Отражение в `TRANSACTIONS` |
|---|---|---|---|---|
| Покупка / аренда игрока | `CareerTransferContracts.sign` | `expenses += fee` | `−fee` | Отдельная строка (`transfers`) |
| Продажа / аренда игрока | `CareerIncomingOffers._execute_departure` | `revenue += fee` | `+fee` | Отдельная строка (`transfers`) |
| Найм скаута (взрослый / молодёжный) | `CareerScouting.hire` / `CareerYouthScouting.hire` | `expenses += price` | `−price` | Отдельная строка (`club_ops`) |
| Призовые за кубковый раунд / континент. победу | После сыгранного кубкового/континент. матча | `revenue += prize` | `+prize` | Отдельная строка (`club_ops`) |
| Бонус бюджета от совета (`Board Counter-Offer`) | При принятии удержания | — (капитальный взнос) | `+bonus` | Отдельная строка (`club_ops`) |
| Билеты домашнего матча | После каждого **домашнего** матча (`on_match_played`) | `revenue += gate` | не меняется | Ежемесячная сводка (`club_ops`) |
| ТВ-выплаты | 1-го числа каждого месяца сезона (`process_due`) | `revenue += tv_month` | не меняется | Ежемесячная сводка (`club_ops`) |
| Недельный ФОТ (основа + академия) | Каждые 7 дней (`process_due`) | `expenses += weekly_bill` | не меняется | Ежемесячная сводка (`club_ops`) |

**Детерминированные формулы (без RNG):**
- **Билеты домашнего матча (`gate`):** `stadium_cap = clampi(club.stadium_capacity, 3000, 90000)` (fallback по тиру: T1 `30000`, T2 `15000`, T3+ `6000`); `fill = clampf(0.55 + (trust - 50) * 0.004 + (0.12 if cup_or_continental else 0.0), 0.40, 0.98)`; `ticket_price` по тиру лиги (T1 `€38`, T2 `€22`, T3 `€14`, T4+ `€9`); `gate = round_100(stadium_cap * fill * ticket_price)`.
- **ТВ-выплата в месяц (`tv_month`):** по тиру и классу лиги (топ-5 T1: `€3.5M/мес`, прочие T1: `€1.0M/мес`, T2: `€350K/мес`, T3+: `€100K/мес`), масштабируется коэффициентом престижа клуба `0.6..1.5`.
- **Призовые (`prize`):**
  - Выигрыш в раунде национального кубка: T1 `€250K` → 1/4 `€500K` → 1/2 `€1M` → победа в финале `€3M` (масштабируется по тиру страны).
  - Континентальный матч: победа в лиговом этапе `€1.5M` (UCL) / `€600K` (UEL) / `€350K` (UECL), ничья — 35%; прочие конфедерации — 40% от UEL.
  - Итог лиги на смене сезона: по месту в таблице (например, топ-5 T1: 1-е место `€25M`, пропорционально вниз до 20-го `€6M`; остальные тиры — с коэффициентом тира).
- **Цена клуба (`club_worth`) и прогноз (`club_worth_forecast`):**
  - `club_worth = squad_market_value + stadium_cap * 1_500 + maxi(0, transfer_budget) + profit`.
  - `club_worth_forecast = club_worth + projected_remaining_season_net` (линейная экстраполяция оставшихся домашних матчей, месяцев ТВ и недель ФОТ до `season_end`).

### 4.4. Перевод существующих систем на `CareerFinances`
Все проверки и списания проходят через единый API `CareerFinances`:
- `can_afford_transfer(career, amount: int) -> bool`: `amount <= transfer_budget`.
- `can_afford_wage(career, delta_weekly_wage: int) -> bool`: `delta_weekly_wage <= wage_budget` (если `delta <= 0`, всегда `true`).
- `spend_transfer(career, amount: int, kind: String, meta: Dictionary) -> bool`
- `credit_transfer(career, amount: int, kind: String, meta: Dictionary) -> void`
- `adjust_wage_budget(career, delta_weekly_wage: int) -> void` (вычитает `delta_weekly_wage`, при продаже/расторжении передаётся `-old_wage`, т.е. зарплата возвращается в `wage_budget`).

**Точная таблица изменений в существующих модулях:**
1. **`CareerSquad.wage_fund_ok(career, replace_id, weekly_wage)`**: вычисляет `old_wage` (если `replace_id` уже в `career.player_ids`, берёт `player_contracts[replace_id].weekly_wage`, иначе `0`) и проверяет `CareerFinances.can_afford_wage(career, weekly_wage - old_wage)`. *(Примечание: в `CareerYouthAcademy.promote_to_first_team` уже передаётся `senior_wage - YOUTH_WEEKLY_WAGE` при `replace_id = ""`, что совпадает с `delta_weekly_wage`!)*
2. **`CareerTransferOffers`**: `_affordable` / `max_offer` читают `transfer_budget` вместо `career.balance`.
3. **`CareerTransferContracts.sign`**:
   - Проверяет `CareerFinances.can_afford_wage(career, payable_wage)` и `CareerFinances.can_afford_transfer(career, fee)`.
   - Списывает `fee` через `CareerFinances.spend_transfer(...)` (пишет запись в `ledger` с `player_id`, `player_name`, `club_id`, `weekly_wage`, `kind`).
   - Сразу резервирует `payable_wage` из `wage_budget` (`CareerFinances.adjust_wage_budget(career, payable_wage)`), ставя `wage_reserved: true` на `pending_transfers` (если `execute_on > career.date`, при последующем `execute_pending` повторного списания нет!).
4. **`CareerIncomingOffers._execute_departure`**:
   - **До** `_remove_player(career, player_id)` читает `old_wage = player_contracts[player_id].weekly_wage`.
   - Зачисляет `fee` через `CareerFinances.credit_transfer(...)` (запись в `ledger`).
   - Возвращает `old_wage` в `wage_budget` через `CareerFinances.adjust_wage_budget(career, -old_wage)`.
5. **`CareerSquadActions`**:
   - Продление (`_commit_renewal` / `sign`): читает `old_wage`, проверяет `can_afford_wage(career, new_wage - old_wage)`, после подписи вызывает `adjust_wage_budget(career, new_wage - old_wage)`.
   - `release_player`: до удаления контракта читает `old_wage`, вызывает `adjust_wage_budget(career, -old_wage)`.
6. **`CareerScouting.hire` и `CareerYouthScouting.hire`**: проверяют `can_afford_transfer` и списывают `price` через `spend_transfer(..., "scout_hire", ...)`.
7. **`CareerYouthAcademy`**:
   - `sign_from_report`: проверяет `can_afford_wage(career, YOUTH_WEEKLY_WAGE)`, после добавления вызывает `adjust_wage_budget(career, YOUTH_WEEKLY_WAGE)`.
   - `promote_to_first_team`: проверяет `can_afford_wage(career, senior_wage - YOUTH_WEEKLY_WAGE)`, после перевода вызывает `adjust_wage_budget(career, senior_wage - YOUTH_WEEKLY_WAGE)`.
   - `release` / просрочка ультиматума: возвращает `YOUTH_WEEKLY_WAGE` через `adjust_wage_budget(career, -YOUTH_WEEKLY_WAGE)`.
8. **Существующие UI-экраны**: подписи `CLUB BALANCE` в `career_squad_view.gd` (Finance), `career_transfer_offer.gd`, `career_transfer_contract.gd`, `career_negotiation.gd`, `career_scouting_view.gd`, `career_youth_scouts_view.gd`, `career_scout_hire_modal.gd` обновляются на `TRANSFER BUDGET` и `WAGE BUDGET` (в зависимости от того, какой бюджет расходует экран).

---

## 5. Руководство, `TRUST` и `AUTH` (`CareerBoard`, `scripts/career/career_board.gd`)

### 5.1. Престиж клуба (`club_prestige`, `0..100`)
Единая детерминированная формула (используется и для целей руководства, и для `AUTH`, и для `Browse Jobs`):
- Средний OVR топ-11 состава (`top11_ovr`, обычно `50..88`) + поправка тира лиги (`tier 1: +8`, `tier 2: 0`, `tier 3: -8`, `tier 4+: -14`) + поправка топ-5 ассоциаций (`ENG/ESP/GER/ITA/FRA: +6`, прочие УЕФА топ-15: +2).
- `prestige = clampi(int(roundf((top11_ovr - 45.0) * 1.9 + tier_bonus + assoc_bonus)), 15, 98)`.
  - Примеры: топ-клуб АПЛ/Ла Лиги (top11 ~84) → ~88–94; середняк T1 (top11 ~75) → ~68–74; T2 (top11 ~68) → ~45–52; T3/T4 (top11 ~60) → ~20–32.

### 5.2. Два рейтинга менеджера
1. **`TRUST` (`0..100`, доверие текущего клуба):**
   - При старте карьеры или вступлении в новый клуб: `75`.
   - Вердикты для UI: `>= 85` (`EXCEEDING`), `65..84` (`ON TRACK`), `50..64` (`STEADY`), `40..49` (`AT RISK`), `< 40` (`CRITICAL`).
   - Обновление по ходу сезона:
     - **После каждого матча (`on_match_played`):** победа над более сильным (+2..+3), ожидаемая победа (+1), ничья с сильным (+1), ничья со слабым (−1), поражение (−2..−4); вылет на ранней стадии кубка ниже цели (−4); выход в следующий раунд кубка/еврокубка (+2..+4).
     - **Ежемесячная сверка прогресса задач (`process_due`, 1-го числа):** сравнение текущего места в таблице с целевым (если сыграно ≥5 туров лиги), прогресса молодёжных/финансовых/брендовых задач (с весами по приоритету: `CRITICAL × 1.5`, `HIGH × 1.2`, `MEDIUM × 1.0`, `LOW × 0.7`, `VERY LOW × 0.4`), сдвиг `TRUST` в `[-6, +5]` за месяц.
     - **Финальная оценка в конце сезона (`evaluate_season`):** по каждой из 5 категорий выставляется `completed` / `partial` / `failed`, рассчитывается итоговый `TRUST`.
2. **`AUTH` (`0..100`, сквозной авторитет карьеры):**
   - На старте новой карьеры: `clampi(club_prestige - 10, 25, 65)` (новый менеджер получает стартовый кредит авторитета от уровня первого клуба, но не становится легендой с 1-го дня).
   - Не сбрасывается при смене клуба и сохраняется в `UNEMPLOYED`.
   - Изменения:
     - Победа в лиге: `+6` (T1 топ-5: `+8`, T2+: `+4`).
     - Повышение в классе: `+5`.
     - Национальный кубок: `+4`; континентальный кубок: `+9`.
     - Выполнение/перевыполнение всех критических целей сезона: `+3`.
     - Серия из 8+ матчей без поражений или победа над клубом с `prestige >= own + 15`: `+1` (с лимитом до `+3` за сезон).
     - Вылет в низший дивизион: `−7`.
     - Увольнение советом директоров: `−10` (в диапазоне `−8..−12` в зависимости от `TRUST`).
     - Добровольная отставка посреди сезона: `−3` (в межсезонье после окончания матчей: `0`).

### 5.3. Категории и шаблоны задач (`Board Expectations`)
При старте сезона (или при вступлении в клуб посреди сезона — с пропорциональным масштабированием по доле оставшихся матчей) генерируется 1–2 конкретные цели в каждой активной категории, с приоритетом `priority ∈ {"critical", "high", "medium", "low", "very_low"}`:

1. **`domestic` (`DOMESTIC SUCCESS`)** — всегда активна:
   - Лига (по рангу силы клуба внутри лиги): `win_league` (топ-2), `qualify_continental` / `top_four` (топ-25%), `top_half` (25–55%), `avoid_relegation` (нижние 30%), `gain_promotion` (для лидеров T2+).
   - Кубок (если у страны есть кубок в `competitions`): `cup_win` / `cup_semi` / `cup_quarter` / `cup_round_of_16` по силе клуба.
2. **`continental` (`CONTINENTAL SUCCESS`)** — активна **только** если клуб участвует в континентальном турнире в этом сезоне:
   - `continental_top_8` / `continental_top_24` / `continental_win` / `continental_round` (соответствует реальной структуре `career.data["continental"]`).
3. **`youth` (`YOUTH DEVELOPMENT`)** — всегда активна:
   - `youth_sign`: подписать `1–3` игроков в молодёжную академию.
   - `youth_promote`: перевести `1–2` воспитанников в основу (если в академии есть игроки ≥15 лет или приоритет ≥ `medium`).
   - `youth_play`: дать воспитанникам (сгенерированным игрокам клуба) сыграть суммарно `N` матчей (например, `5–15`, масштабируется на остаток сезона).
4. **`finances` (`FINANCES`)** — всегда активна:
   - `finish_profit`: завершить сезон с `profit >= X` (по масштабу клуба).
   - `keep_transfer_budget`: сохранить не менее `X` трансферного бюджета к концу сезона.
   - `wage_growth_cap`: удержать рост недельного ФОТ в пределах `+10%..+20%` от старта сезона.
5. **`brand` (`BRAND EXPOSURE`)** — всегда активна, только измеримые игровые цели:
   - `sign_star`: подписать игрока с `OVR >= club_top11_ovr + 2` (или `>= 80` для топ-клубов).
   - `home_wins`: одержать `N` побед в домашних матчах лиги.
   - `unbeaten_streak`: провести серию из `N` (4–7) матчей без поражений.
   - `beat_rivals_top`: одержать `N` (2–3) побед над командами из топ-4 таблицы.

### 5.4. Предупреждения и увольнение
- `TRUST < 50` (впервые за сезон): письмо в `Inbox` (`category = "board.warning"`, `stops_sim = true`, кнопка `VIEW EXPECTATIONS` → `office/board`).
- `TRUST < 40` (впервые за сезон): письмо `board.final_warning` (`stops_sim = true`, предупреждение о риске отставки).
- **Увольнение по ходу сезона:** проверяется после каждого матча, если сыграно `>= maxi(10, int(ceil(total_league_matches * 0.30)))` матчей лиги **и** `TRUST < 30`.
- **Увольнение в конце сезона:** проверяется в `evaluate_season` перед/при закрытии сезона — если итоговый `TRUST < 45`.
- **Эффект увольнения (`CareerJobs.enter_unemployed(career, catalog, "sacked")`):**
  - Закрывается текущий stint в `CareerSummary`, вычитается штраф `AUTH` (`−8..−12`).
  - `career.data["unemployed"] = true`, `career.data["club_id"] = ""`, `career.data["last_club_id"] = old_club_id`, `career.data["last_league_id"] = old_league_id`.
  - Очищаются клубные активные переговоры/задачи/финансы/академия в памяти менеджера (состав старого клуба со всеми `club_deltas` остаётся в мировом состоянии).
  - Генерируются 2–4 стартовых предложения от клубов уровня `AUTH - 12 .. AUTH` (`CareerJobs.generate_offer_batch`).
  - Отправляется письмо `board.sacked` (`stops_sim = true`, `action.kind = "navigate"`, `route = {tab: "office", view: "jobs"}`, `label = "VIEW JOB OFFERS"`). Игрок может сразу выбрать клуб или закрыть почту и остаться `UNEMPLOYED`.

---

## 6. Вакансии, заявки, удержание и смена клуба (`CareerJobs`, `scripts/career/career_jobs.gd`)

### 6.1. Входящие предложения (`offers`)
1. **Во время работы в клубе (unsolicited offers):**
   - Проверяется 1 раз в месяц (с повышением шанса в мае–июне и ноябре–декабре), максимум **2 входящих предложения за сезон**.
   - Условие: `TRUST >= 72` или клуб идёт минимум на 2 позиции выше целевой, либо `AUTH >= club_prestige + 5`.
   - Пул: глобальный микс (~50% клубы текущей страны/континента, ~50% клубы других лиг мира), с `club_prestige` в диапазоне `[own_prestige, min(98, AUTH + 10)]` (не слабее текущего клуба).
   - Доставляется письмом в `Inbox` (`category = "jobs.offer"`, `stops_sim = true`, `action.kind = "choices"`, `handler = "jobs.offer"`, опции `ACCEPT OFFER` / `DECLINE`, дедлайн `14` дней) и дублируется в списке `BROWSE JOBS › OFFERS`.
2. **В режиме `UNEMPLOYED`:**
   - При увольнении — сразу 2–4 предложения.
   - Далее — автоматически **перед каждым трансферным окном**: **1 июня** (перед летним окном) и **15 декабря** (перед зимним окном).
   - Генерируется свежая пачка из 3–5 клубов (глобальный микс ~50% регион последнего клуба + ~50% мир, `prestige` в диапазоне `[max(15, AUTH - 15), min(98, AUTH + 4)]`), старые просроченные офферы очищаются.
   - В `Inbox` приходит письмо `jobs.window_offers` (`stops_sim = true`, `action.kind = "navigate"`, `route = {tab: "office", view: "jobs"}`, `label = "BROWSE OFFERS"`), останавливающее промотку календаря.

### 6.2. Самостоятельные заявки в любой клуб мира (`applications`)
- В `BROWSE JOBS › APPLY` доступен пикер **всех клубов базы** (`Country → League → Club`, переиспользующий паттерн `TeamCatalog` / поиска) с отображением престижа клуба, его текущей лиги, силы состава и ориентировочного шанса (`HIGH` / `MODERATE` / `LOW` / `UNLIKELY`).
- **Лимит:** до **3 активных заявок одновременно** (можно отозвать любую через `WITHDRAW` до ответа). Подача в собственный текущий клуб недоступна.
- **Срок рассмотрения:** детерминированно через `CareerRng` в диапазоне **30–120 дней (1–4 месяца)** — `reply_date = add_days(career.date, rng.randint(30, 120))`.
- **Повторная заявка после отказа (без блокировки кнопки!):**
  - Если данный клуб уже отклонял заявку менее **180 дней (6 месяцев)** назад (`rejected_clubs[club_id]`), кнопка `APPLY` **остаётся доступной**, заявка принимается, но `reply_date` ставится на **2–5 дней** и гарантированно приходит вежливый отказ в `Inbox` (`category = "jobs.application_rejected"`, `stops_sim = false`) с явной причиной: `"We reviewed your candidacy recently on <date> and our board's position has not changed. Please consider applying again later."`
- **Критерий одобрения (для обычной заявки):**
  - `effective_auth = AUTH + (clampi((TRUST - 70) / 5, -6, +6) if employed else 0)`.
  - `diff = effective_auth - club_prestige`:
    - `diff >= -3`: вероятность `0.75..0.95`
    - `diff ∈ [-12, -4]`: линейно `0.15..0.60`
    - `diff < -12`: `0.00..0.05` (реалистичный отказ топ-клуба новичку из 4-й лиги).
  - При **одобрении**: заявка переводится в `offers`, в `Inbox` приходит письмо `jobs.application_approved` (`stops_sim = true`, `action.kind = "choices"`, `handler = "jobs.offer"`, `ACCEPT OFFER` / `DECLINE`, дедлайн `14` дней).
  - При **отказе**: пишется `rejected_clubs[club_id] = career.date`, приходит письмо `jobs.application_rejected` (`stops_sim = true`, причина: нехватка репутации / клуб доволен текущим курсом).

### 6.3. Добровольная отставка (`RESIGN`) и удержание (`Board Counter-Offer`)
- Кнопка **`RESIGN`** видна в `BROWSE JOBS` **всегда**, пока менеджер возглавляет клуб.
- **Триггер `Board Counter-Offer`:** срабатывает при нажатии `RESIGN` **или** при попытке принять чужой оффер (`ACCEPT OFFER` из `BROWSE JOBS` или из `Inbox`), если одновременно выполняются 3 условия:
  1. Менеджер сейчас в клубе (`not unemployed`).
  2. `TRUST >= 85`.
  3. В этом сезоне в текущем клубе удержание ещё не предлагалось (`board.retention_offered_season != career.season_start`).
- **Условия контр-предложения совета:**
  - `salary_bonus = round_100(current_salary * 0.25)` (`+25%` к зарплате менеджера).
  - `budget_bonus = round_1000(maxi(starting_transfer_budget, transfer_budget) * 0.15)` (`+15%` к трансферному бюджету).
  - `board.retention_offered_season = career.season_start` фиксируется сразу при показе (защита от фарма).
  - Показывается модалка `UiModal` (`THE BOARD WANTS YOU TO STAY`):
    - **`STAY & ACCEPT TERMS`**: начисляет `salary_bonus` и `budget_bonus` (с записью в `finance_ledger`), отклоняет внешний оффер (если триггером был оффер) и резолвит соответствующее письмо в `Inbox` через `resolve_external`.
    - **`LEAVE ANYWAY`**: выполняет уход (отставку в `UNEMPLOYED` с `AUTH -3` если сезон не окончен, либо немедленный переход в новый клуб).

### 6.4. Немедленная смена клуба (`CareerJobs.switch_club(career, catalog, new_club_id, offer)`)
Атомарная процедура перехода (из другого клуба или из `UNEMPLOYED`):
1. **Закрытие старого клуба** (если не `UNEMPLOYED`):
   - Финализация текущего stint'а и дозапись статистики текущего сезона в `CareerSummary` (чтобы матчи/трофеи, сыгранные за старый клуб в этом сезоне, не потерялись).
   - Очистка активных клубных переговоров (`transfer_offers`, `transfer_contracts`, `incoming_offers`, `negotiations`, `pending_transfers`, `pending_departures`, `shortlist`, `scouting`).
   - `club_deltas` и `generated_players` **НЕ удаляются** — старый клуб сохраняет свой изменённый состав в симуляции мира.
2. **Вступление в новый клуб `new_club_id`**:
   - `career.data["unemployed"] = false`, `career.data["club_id"] = str(new_club_id)`.
   - Вычисление `new_league_id`: если `new_club_id` уже присутствует в `career.league_club_ids` той же лиги (смена клуба внутри текущей лиги) — **сохраняются существующие `league_id`, `league_club_ids`, `schedule`, `results`, `competitions`, `season_start`** (таблица и календарь не ломаются!).
   - Если переход в **другую лигу/страну** (или из `UNEMPLOYED`):
     - Определяется `new_league_id` клуба, выбирается окно сезона, покрывающее `career.date` (`LeagueRegulations.window_for_season` / ближайшая граница `<= career.date`).
     - Строится сезон `CareerCompetitions.build_season(...)` для `new_club_id`.
     - Все фикстуры новой лиги/кубков с `fixture.date < career.date` детерминированно досимулируются в фоне (`CareerSeason.simulate` + `ensure_stages` / `CareerCompetitions.ensure`), чтобы менеджер вступил в живую середину реальной таблицы на текущей дате `career.date`.
   - Обновление состава нового клуба: `roster = CareerSquad.roster(catalog, career, new_club_id, false)` → пересборка `player_ids`, `lineup`, `bench`, `role_assignments`, `player_contracts`, `player_values`, `player_ages`, `shirt_numbers`, сброс `player_transfers`, очистка устаревшего `player_state`.
   - Свежие клубные подсистемы: `CareerFinances.init_for_club(...)`, `CareerYouthScouting.reset_for_club(...)`, `CareerYouthAcademy.reset_for_club(...)`, `CareerBoard.init_for_club(..., remaining_ratio)` (`TRUST = 75`).
   - Менеджер: обновляется `manager_salary` из оффера (или по престижу клуба + `AUTH`), открывается новый stint в `CareerSummary`, удаляется принятый оффер и все прочие активные заявки/офферы (кроме архива писем), приходит приветственное письмо нового совета директоров (`board.welcome`, `stops_sim = false`).

### 6.5. Режим `UNEMPLOYED` в календаре и хабе
- `CareerFactory.snapshot(catalog, career)`: при `bool(career.data.get("unemployed", false))` возвращает валидный снимок с `"unemployed": true`, `"club": {}`, `"season": {"season_end": next_offer_window_date, "next": null}`, чтобы `CareerHub` и `CareerLoad` работали без сбоев.
- `CareerSeason.advance_unemployed(career, target_date)`: сдвигает `career.data["date"] = target_date` без ограничения на `season_end` (разрешает переходить границы годов).
- `CareerAdvance.tick(career, catalog, reference)`: когда `unemployed == true`, пропускает клубные шаги (`IncomingOffers`, `TransferOffers`, `TransferContracts`, `SquadActions`, `Scouting`, `YouthScouting`, `YouthAcademy`, `Finances.process_due`, `Board.process_due`, `Inbox.check_expiring_contracts`), но **выполняет**: `CareerWorldMarket.process_days`, `CareerJobs.process_due` (ответы по заявкам 1–4 мес. + пред-оконные пачки офферов 1 июня / 15 декабря), `CareerInbox.process_due`.
- В `CENTRE` при `UNEMPLOYED`: карточка календаря показывает `FREE AGENT · NEXT OFFERS <дата>` и кнопку `SIMULATE` (промотка останавливается автоматически на любом `stops_sim` письме — офферах окна или ответе по заявке; остановить вручную можно в любой момент); `INBOX` активен; `TableTile` и `TransferTile` заменены информационной карточкой статуса без клуба / быстрой ссылкой в `BROWSE JOBS`. Вкладки `SQUAD` и `TRANSFERS` при попытке выбора показывают статус `JOIN A CLUB FIRST` (или неактивны в `UiTabBar`).

---

## 7. Сводка по карьере (`CareerSummary`, `scripts/career/career_summary.gd`)

### 7.1. Собираемые данные и архивация
Поскольку `career.results` очищается на смене сезона, все исторические показатели пишутся инкрементально в `career.data["career_summary"]`:
- **После каждого матча (`on_match_played`):** обновляется текущий открытый сезон (в разрезе текущего клуба): `played`, `won`, `drawn`, `lost`, `gf`, `ga`, `biggest_win` (`{score, opponent_name, date, diff}`), `biggest_defeat` (`{score, opponent_name, date, diff}`).
- **На каждой трансферной сделке клуба (`on_transfer`):** обновляются `record_fee_paid` (`{amount, player_name, date}`), `record_fee_received` (`{amount, player_name, date}`), `total_spent`, `total_earned`.
- **На смене сезона (`on_season_complete`) и при смене клуба:** фиксируются трофеи (`league_titles`, `domestic_cups`, `continental_cups`), итоговое место в лиге, финализируется сезонная запись (`seasons[]`) и обновляется список клубов (`clubs_managed[]` с периодами работы `from_date..to_date`).
- **Зарплата менеджера (`manager_salary`, €/нед):** косметическая величина, инициализируется по `club_prestige` и `AUTH` (`€5K/нед` для T4 до `€120K/нед` для топ-клуба), повышается при `Board Counter-Offer` (`+25%`) и обновляется по условиям нового оффера при смене клуба (`0` в `UNEMPLOYED`).

### 7.2. UI `MY CAREER` (`scripts/ui/career_summary_view.gd`)
Вместо перегруженной таблицы FIFA 18 делаем чистый, просторный экран в дизайн-системе OpenFootball, читаемый с расстояния:
- **Верхняя карточка менеджера**: герб текущего клуба (или `FREE AGENT`), имя и национальность менеджера, текущая зарплата (`WEEKLY SALARY`), крупные бейджи `AUTH` и `CLUBS MANAGED`.
- **Переключатель режима (`UiTabBar` / pill-селектор)**: **`OVERALL`** ↔ **`BY SEASON`** (при `BY SEASON` — горизонтальный выбор конкретного сезона `2026/27`, `2027/28`, …, с указанием клуба/клубов за этот сезон; навигация `Q`/`E`, `LB`/`RB`, клик мышью).
- **Блок трофеев и достижений (крупные KPI-карточки)**: `LEAGUE TITLES`, `DOMESTIC CUPS`, `CONTINENTAL CUPS`, `WIN RATE %`.
- **Блок матчевой статистики**: крупная полоса `P · W · D · L · GF · GA · GD` + две выразительные карточки `BIGGEST WIN` (счёт + соперник + дата) и `BIGGEST DEFEAT`.
- **Блок трансферной статистики**: `RECORD TRANSFER` (игрок + сумма), `TOTAL EARNED`, `TOTAL SPENT`, плюс компактная лента истории клубов (`CAREER TIMELINE`, при ≥2 клубах).

---

## 8. Схема сохранения (`SAVE_VERSION = 2`)

Новые ключи в `career.data` (все опциональные — старые v2-сейвы загружаются без ошибок и лениво инициализируются; `Career.from_save()` нормализует все целочисленные поля через `_as_int`):

```json
{
  "unemployed": false,
  "last_club_id": "",
  "last_league_id": "",
  "manager_salary": 45000,
  "manager_authority": 58,

  "finances": {
    "transfer_budget": 42000000,
    "wage_budget": 185000,
    "starting_transfer_budget": 50000000,
    "starting_wage_budget": 200000,
    "revenue": 14500000,
    "expenses": 21200000,
    "last_payroll_date": "2026-09-07",
    "last_tv_month": "2026-09",
    "next_ledger_id": 12,
    "ledger": [
      {
        "id": "tx-1",
        "date": "2026-07-14",
        "category": "transfers",
        "kind": "transfer_in",
        "amount": -8000000,
        "label": "Transfer In: Player Name",
        "player_id": "12345",
        "player_name": "Player Name",
        "club_id": "418",
        "weekly_wage": 32000
      }
    ],
    "monthly_rollups": {
      "2026-08:gate": { "amount": 2400000, "count": 2 },
      "2026-08:wages": { "amount": -4800000, "count": 4 },
      "2026-08:tv": { "amount": 3500000, "count": 1 }
    }
  },

  "board": {
    "trust": 78,
    "season_start": "2026-07-01",
    "starting_weekly_wage": 1200000,
    "warning_sent": false,
    "final_warning_sent": false,
    "retention_offered_season": "",
    "last_monthly_eval": "2026-09",
    "objectives": [
      {
        "id": "obj-dom-league",
        "category": "domestic",
        "priority": "critical",
        "kind": "top_four",
        "title": "Finish in the top 4",
        "target": 4,
        "progress": 3,
        "status": "on_track"
      }
    ]
  },

  "jobs": {
    "next_offer_id": 4,
    "last_unsolicited_month": "2026-10",
    "unsolicited_this_season": 0,
    "last_window_batch": "",
    "offers": [
      {
        "id": "job-1",
        "club_id": "5",
        "league_id": "IT1",
        "prestige": 82,
        "salary": 75000,
        "transfer_budget": 60000000,
        "source": "unsolicited",
        "created_at": "2026-12-01",
        "expires_at": "2026-12-15",
        "inbox_msg_id": "msg-42"
      }
    ],
    "applications": [
      {
        "id": "app-1",
        "club_id": "131",
        "league_id": "ES1",
        "submitted_at": "2026-10-10",
        "reply_date": "2027-01-04",
        "quick_reject": false
      }
    ],
    "rejected_clubs": {
      "418": "2026-09-12"
    }
  },

  "career_summary": {
    "clubs": [
      {
        "club_id": "5",
        "club_name": "AC Milan",
        "league_id": "IT1",
        "from_date": "2026-07-01",
        "to_date": "",
        "exit_reason": ""
      }
    ],
    "seasons": [
      {
        "season_label": "2026/27",
        "season_start": "2026-07-01",
        "club_id": "5",
        "club_name": "AC Milan",
        "league_id": "IT1",
        "final_position": 0,
        "played": 12,
        "won": 8,
        "drawn": 2,
        "lost": 2,
        "gf": 24,
        "ga": 11,
        "league_titles": 0,
        "domestic_cups": 0,
        "continental_cups": 0,
        "biggest_win": { "score": "4-0", "diff": 4, "opponent": "Verona", "date": "2026-09-18" },
        "biggest_defeat": null,
        "record_fee_paid": { "amount": 25500000, "player_name": "Rodriguez", "date": "2026-07-20" },
        "record_fee_received": null,
        "total_spent": 48000000,
        "total_earned": 12500000
      }
    ]
  }
}
```

---

## 9. Новые события и маршруты `CareerInbox`

### 9.1. Новые маршруты `navigate`
| Назначение | `tab` | `view` | `subtab` |
|---|---|---|---|
| Предупреждение руководства / задачи | `"office"` | `"board"` | `""` |
| Финансы / бюджет | `"office"` | `"finances"` | `"overview"` \| `"budget"` |
| Вакансии / увольнение / офферы окна | `"office"` | `"jobs"` | `"offers"` |
| Молодёжные отчёты / академия (legacy `"academy"` тоже маппится сюда) | `"office"` | `"youth_scouts"` \| `"youth_roster"` | `"reports"` \| `"scouts"` \| `""` |

### 9.2. Новый встроенный обработчик `choices`
- `handler = "jobs.offer"`, `payload = {"offer_id": "job-1", "club_id": "5"}`:
  - `validate_offer`: если оффер уже неактивен/удалён → дизейблит `ACCEPT OFFER` с причиной `OFFER EXPIRED`.
  - `handle_offer(career, catalog, payload, option_id)`:
    - `"decline"` / `"__expired__"`: удаляет оффер из `jobs.offers`, возвращает `{"ok": true, "note": "OFFER DECLINED"}`.
    - `"accept"`:
      - Если срабатывает `Board Counter-Offer` (`not unemployed and trust >= 85 and retention_offered_season != season_start`): возвращает `{"ok": true, "needs_retention_confirm": true, "retention": {...}, "offer_id": ...}` без немедленной резолюции письма — UI (`CareerHub`/`CareerInboxView`) открывает модалку удержания, и уже выбор в ней либо вызывает `CareerJobs.accept_retention(...)` + `resolve_external(..., "declined")`, либо `CareerJobs.commit_switch_club(...)` + `resolve_external(..., "accepted")`.
      - Иначе сразу выполняет `CareerJobs.switch_club(...)` и возвращает `{"ok": true, "switched_club": true, "note": "JOINED <Club>"}`.

---

## 10. Этапы реализации и план верификации

Реализация разбивается на **5 последовательных, независимо тестируемых этапов**:

### Этап 1 — Новая финансовая модель и перевод трансферов/скаутов/академии
- **Файлы:** `scripts/career/career_finances.gd` (новый), правки `career.gd`, `career_factory.gd`, `career_squad.gd`, `career_squad_actions.gd`, `career_transfer_offers.gd`, `career_transfer_contracts.gd`, `career_incoming_offers.gd`, `career_scouting.gd`, `career_youth_scouting.gd`, `career_youth_academy.gd`, `career_advance.gd`, `career_season.gd` + обновление UI-подписей бюджета.
- **Тесты:** новый `tests/check_career_finances.gd` (инициализация 80/20, ползунок `52:1` с сохранением пула, резерв зарплаты для `pending_transfers`, возврат зарплаты при продаже и расторжении, билеты/ТВ/ФОТ в P&L без списания `transfer_budget`, сезонный rollover, ленивая миграция старого v2-сейва) + прогон и актуализация всех существующих `tests/check_career_*`.

### Этап 2 — Руководство (`TRUST` / `AUTH`), задачи и сводка карьеры
- **Файлы:** `scripts/career/career_board.gd` (новый), `scripts/career/career_summary.gd` (новый), интеграция в `career.gd`, `career_factory.gd`, `career_advance.gd`, `career_season.gd`, `career_hub.gd` (постматчевый коммит).
- **Тесты:** `tests/check_career_board.gd` (престиж, генерация 5 категорий, Continental только при участии, живой прогресс после матчей/трансферов/молодёжки, предупреждения `<50`/`<40`, пороги увольнения `<30` после 30% сезона и `<45` в конце, изменения `AUTH`), `tests/check_career_summary.gd` (матчевые и трансферные рекорды, `OVERALL` vs `BY SEASON`, архивация при `next_season`, round-trip сейва).

### Этап 3 — Вакансии, заявки, отставка, удержание, смена клуба и режим `UNEMPLOYED`
- **Файлы:** `scripts/career/career_jobs.gd` (новый), интеграция в `career_inbox.gd` (`jobs.offer` handler), `career_factory.gd` (unemployed snapshot), `career_season.gd` (`advance_unemployed`), `career_advance.gd` (unemployed tick).
- **Тесты:** `tests/check_career_jobs.gd` (глобальные входящие офферы, до 3 заявок с ответом 1–4 мес., быстрый письменный отказ в течение 6 мес. после отказа, `RESIGN` и `Board Counter-Offer` при `TRUST >= 85` с защитой от повторного фарма, смена клуба внутри своей лиги с сохранением таблицы, смена клуба в другую страну с досимуляцией календаря, полный цикл `UNEMPLOYED` → пред-оконные офферы 1 июня / 15 декабря → вступление в новый клуб).

### Этап 4 — Шапка менеджера, лендинг `OFFICE` (с переносом молодёжки) и UI `FINANCES` / `BOARD`
- **Файлы:** `scripts/ui/career_header_bar.gd`, `scripts/ui/career_office_view.gd`, `scripts/ui/career_finances_view.gd`, `scripts/ui/career_board_view.gd`, правки `career_hub_model.gd`, `career_hub.gd`, `career_squad_view.gd` (удаление `CHANGE CLUB`), адаптация `CareerYouthRosterView`/`CareerYouthScoutsView` под хост `OFFICE`.
- **Тесты:** `tests/check_career_office_ui.gd` (4 вкладки, сквозная шапка `TRUST`/`AUTH`, 5-плиточная сетка, переключение плитки молодёжки мышью / правым стиком / `Z`/`X`, роут `Inbox` → `"academy"`/`"office"`, экраны `FINANCES` [Overview/Transactions/Budget slider] и `BOARD`, проверка отсутствия перекрытий в `1920×1080`).

### Этап 5 — UI `MY CAREER`, `BROWSE JOBS`, модалка удержания и `UNEMPLOYED` в хабе + полировка
- **Файлы:** `scripts/ui/career_summary_view.gd`, `scripts/ui/career_jobs_view.gd`, интеграция модалки `Board Counter-Offer` в `CareerHub`/`CareerInboxView`/`CareerJobsView`, UI режима `UNEMPLOYED` на `CENTRE` и `OFFICE`, обновление `docs/wiki/карьера.md`.
- **Тесты:** `tests/check_career_jobs_ui.gd` (полный сквозной UI-сценарий: просмотр офферов, подача заявки через Country→League→Club, `RESIGN` с модалкой удержания, переход в другой клуб с обновлением шапки и хаба, цикл `UNEMPLOYED` → `SIMULATE` → стоп на письме окна → принятие нового клуба, переключение `OVERALL / BY SEASON` в `MY CAREER`).
