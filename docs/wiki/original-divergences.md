# Расхождения с оригиналом

Единственный дом для мест, где порт **сознательно** отличается от GameplayFootball. По образцу
[[constants]]: другие страницы ссылаются сюда, а не заводят свой список.

Заведена 2026-08-04 вместе с решением портировать игру целиком (спека
`docs/superpowers/specs/2026-08-04-full-port-scope-roadmap-design.md`). До этого расхождения были
рассыпаны по [[open-questions]] и комментариям в коде.

## Зачем страница существует

Две причины, и вторая важнее.

1. **Правило «ноль тюнинга» действует до конца порта.** Числа берутся из оригинала как есть, даже когда
   кажутся неверными. Отступление допустимо только вынужденное — техническая невозможность, — а не по
   вкусу. Раз отступлений мало и каждое обосновано, они должны быть перечислимы.
2. **Это белый список для диффа трасс.** Приёмка фаз 5–11 — сравнение трассы нашего порта с трассой
   патченого оригинала (см. [[gameplayfootball-port]]). Известные расхождения обязаны исключаться из
   отчёта, иначе дифф зашумляется и его перестают читать.

**Правило ведения:** новое расхождение допускается только вместе со строкой в этой таблице. Расхождение,
которое сняли, — удаляется, а не помечается сделанным.

Машиночитаемая выжимка отсюда — `tools/trace_whitelist.txt` (`<колонка>|<условие>|<ссылка>`, условие —
`always`, `tick<N`, `tick>N` или `kind=B`). Ведётся руками и **строго вторична**: строка попадает в
файл, только если ей соответствует строка таблицы на этой странице. Сейчас правил в нём нет, и это
разобранный результат, а не незаполненный файл — разбор по каждому пункту таблиц лежит комментарием в
самом файле. Общая причина: белый список исключает **поле**, а незакрытый шов (`MentalImage`,
суррогатный `HasPossession`, RNG) отравляет все поля разом — такие расхождения снимаются требованием к
сценарию и предупреждением диффа о выходе за безопасную область, а не колонкой в списке.

## Постоянные

Останутся после конца порта.

| Расхождение | Почему | Где |
|---|---|---|
| Коллизии мяч↔тело по **AABB сегментов костей**, а не по геометрии узлов тела | у нас нет их Geometry-узлов: `GetDerivedPosition` заменён серединой сегмента, `AABB::GetRadius` — полудиагональю, паддинг 0.12 | `Gpf.BallBodyCollider` ← `match.cpp:1926-2045` |
| `touch_bodypart` по **ближайшей кости**, а не по Geometry-сегментам | та же причина; сегмент имеет протяжённость, кость — точка. Разница не замерена, мерить надо вместе с предыдущим пунктом | `AnimCollection.AddExtraTouches` ← `animcollection.cpp:883-911` |
| **Шейдеры** воспроизводятся на Godot-шейдерах, а не переносятся | 7 пар `.vert`/`.frag` написаны под их пайплайн, униформы и граф сцены; обвязку мы не портируем. Единственное вынужденное отступление в графике | `data/media/shaders/` |
| **UI переносится по функциям**, без повторения внешнего вида | их `menu` — 4822 строки на несуществующей у нас GUI-системе | `menu/`, фаза 10 |
| «RED ALERT» (пустая коллекция отбора) **перезапускает клип с кадра 0** вместо `exit(1)` | падение процесса — неприемлемая реакция в редакторе | `Gpf.HumanoidBase` ← `humanoid.cpp:338-340` |
| `Uniform` достигает `max` с вероятностью ~2⁻²⁵ | округление `ulong→float`; у оригинала честный `[0,1)` | `Gpf.GpfRng` |
| **Двусторонняя XPBD-сетка ворот (`BoxNetSim` × 2)** вместо жёсткой коробки `NET_BOUNCE` + одностороннего `netsim::Net` | перенос из лаб (2026-12-28, Этап 1): физически сопряжённый контакт мяча и капсул игроков с 4-панельной европейской сеткой в `Match` (`goalBoxNets[0..1]`), авто-сон, презентационный шаг с защитой от телепорта на thin-client и шейдер FIFA Pristine Grid (`use_vertex_normal=true`, `use_pristine_grid=true`); эталон `gpf_core_parity_golden.json` перенесён на OpenFootball v2 (`NET_NODE_COUNT=1740`) | `gdextension/gpf_core/src/onthepitch/{net/box_net_sim,match,ball}.{hpp,cpp}`, `scripts/match/gpf_goal_nets.gd` |
| **Обновлённые удары с игры, пенальти-Паненка (`Q+D`/`LB+X`), 13 Mixamo-клипов в `gpf_data/media/animations/shot/` и калибровка `ElizaController`** | перенос из лаб (2026-12-28, Этап 2): кривая обычного удара по `visibleGauge` (низовой `0..18%`, оверчардж `> 65%`, компенсация air drag, лёгкий топспин), штрафы с места (`-22%`) и с разворота `> 55°` (`-34%`, `180_turn` с места), 50/50 чередование Mixamo/Native кручёных (`Humanoid::lastCurlWasMixamo`), бисекционный солвер черпачка и пенальти-Паненки, 2 Mixamo-клипа стандартов с ограничением коридора щитов `|x| <= pitchHalfW + 3.2`, `|y| <= pitchHalfH + 3.2`, немедленный requeue нырка вратаря на пенальти и перемаппинг `ElizaController` под новую шкалу заряда | `gdextension/gpf_core/src/onthepitch/player/{humanoid/humanoid*,controller/{human,eliza}controller}.cpp`, `teamAIcontroller.cpp`, `scripts/match/gpf_hud.gd` |
| **Обновлённые штрафные, прямые штрафные ИИ, синхронный прыжок стенки, аналоговый `NetHIDDevice` и v29 `Snapshot`** | перенос из лаб (2026-12-28, Этап 3): свободный `heading` без магнита к центру ворот (`UpdateFreeKickInput`, закрутка на разбеге, удар низом под стенку в конусе `~31°`, обводящий с топспином `28..40 rad/s` и мягким разбросом от `technical_shot`), прямые штрафные ИИ (~85% над стенкой / ~15% низом под стенку), предиктивный прыжок стенки (`timeToKick + estFlight <= 0.50 с`, строго на `Shot`, не на `ShortPass`/`HighPass`) и фикс коллизий стенки `IsFreeKickWallBlocking`, строго аналоговые оси `NetHIDDevice::GetButtonValue()`, `setPieceLowShot`/`setPieceCurl` в v29 `Snapshot` и подсказки + бейдж `LOW SHOT` в `GpfHud` | `gdextension/gpf_core/src/onthepitch/{setpiece/setpiecepresentation,teamAIcontroller,match}.cpp`, `net/{nethiddevice,matchsnapshot}.cpp`, `scripts/match/gpf_hud.gd` |
| **17 Mixamo-клипов вратаря в `gpf_data/media/animations/keeper_v2/` + C++ фундамент `KeeperV2Clips`/`KeeperV2Brain`** | перенос из лаб (2026-12-28, Этап 4 ч. 1 + доводка плавности прыжков): 8 клипов перемещения (`mixamo_gk_{idle,idle_ball,sidestep,miss,jog_back,jog_back_diag,jog_fwd_diag,jog_strafe_r}.anim`) и 9 необрезанных клипов прыжков/ловлей (`mixamo_{diving_save_9,body_block_far,body_block_compact_l,body_block_compact_r,catch_scoop,catch_middle,catch_head,catch_top_jump,catch_out_jump}.anim` с полноценным толчком и подъёмом, как в `keeper_v2_lab`) загружаются штатно через `GpfVfs` и хешируются `NetGetAnimationHash()`, но исключены из `AnimCollection::CrudeSelection()` для полевых; добавлен `Animation::IsMirrored()`, реестр 38 клипов `KeeperV2Clips` и 1:1 C++ порт `KeeperV2Brain` с `debug_keeper_v2_evaluate` (100% паритет с GDScript на 12 эталонных ударах) | `gpf_data/media/animations/keeper_v2/`, `gdextension/gpf_core/src/onthepitch/player/keeper_v2/keeper_v2_{clips,brain}.{hpp,cpp}`, `utils/animation.{hpp,cpp}`, `onthepitch/player/humanoid/animcollection.cpp` |
| **C++ `KeeperV2Motor` / `KeeperV2Contact` / `KeeperV2Controller` вместо штатного `GoalieDefaultStrategy` в 11v11 матче** | перенос из лаб (2026-12-28, Этап 4 ч. 2): 11-состояний FSM вратаря, парабола полёта, скольжение по газону (`11.5 м/с²`), отход `>= 0.95 м` и ввод `<= 4.0 с` (включая `IHIDevice` человека и запрет ввода в серии пенальти), 15-точечный скелетный FK + анатомический дотяг рук/ноги и swept-капсулы (`BallBodyCollider` пропускает активного вратаря), прямая подача 14 костей в `HumanoidBase::SetDirectWorldPose` / `TemporalSmoother`, динамическая перепривязка на `team->GetGoalie()`, делегирование в `Humanoid` на ударе от ворот / бьющем стандарте / вне штрафной / умышленном пасе назад ногой (`e_TouchType_Intentional_Kicked`); изолировано от `keeper_v2_lab.tscn` флагом `cppKeeperV2Enabled = !soloArenaMode` | `gdextension/gpf_core/src/onthepitch/player/keeper_v2/keeper_v2_{motor,contact,controller}.{hpp,cpp}`, `match.{hpp,cpp}`, `player/player.cpp`, `player/humanoid/humanoidbase.{hpp,cpp}`, `player/humanoid/humanoid.cpp`, `gdextension/src/gpf_runtime_node.{h,cpp}` |
| **Сетевой протокол v30 (`SnapshotPlayer::bodyPitch` + `SnapshotKeeperIk[2]`), 5-слойный `GpfKeeperIk` и сброс IK в `GpfReplay`** | перенос из лаб (2026-12-28, Этап 4 ч. 3): тонкий клиент получает `bodyPitch`, точный 3D корень `Z` (`exactRootZ` без двойного суммирования с ключом анимации) и `SnapshotKeeperIk[0..1]` с интерполяцией в `BlendSnapshots`, а `GpfRuntimeNode::get_player_pose()` отдаёт единые 12 ключей `gk_*` на хосте и клиенте; `GpfKeeperIk` выполняет все 5 слоёв из `keeper_v2_ik.gd` (Head Gaze, live micro-correction `<= 0.65 м` с запретом при `gk_wrong_penalty_guess`, 3-Zone Arm IK + `gk_force_two_hands`, trailing-leg/reflex Foot IK, `GpfHands` + floor clamp), `GpfActors.apply_poses(..., ball_pos_override)` и `GpfReplay` передают реплейную позицию мяча и сбрасывают состояние IK на старте/финише повтора | `gdextension/gpf_core/src/net/{nettypes,matchsnapshot}.{hpp,cpp}`, `onthepitch/{match,player/playerbase,player/humanoid/humanoidbase}.{hpp,cpp}`, `gdextension/src/gpf_runtime_node.{h,cpp}`, `scripts/match/{gpf_keeper_ik,gpf_actors,gpf_replay}.gd` |

## Временные

Снимаются известной вехой. Пункт, доживший до конца порта, переезжает наверх — но только явным решением.

| Расхождение | Почему сейчас | Снимается |
|---|---|---|
| **Потоки случайных чисел у сторон разные**, хотя генератор уже один: `GpfRng` (xorshift64\*) и там, и тут | одинаковый генератор с одинаковым сидом даёт одинаковую *последовательность*, но у эталона из неё тянут 22 игрока, судья и `TeamAI`, а у порта — один гуманоид. На одного потребителя приходят **разные числа**. Фаза 5 дала не совпадение потоков, а воспроизводимость эталона от прогона к прогону (раньше сид шёл от `std::time`) — этого хватает, чтобы отличать расхождение порта от шума эталона, и только на это фаза 5 опиралась | **фаза 9** — полное совпадение требует пер-игроковых потоков на **обеих** сторонах, а это уже отступление от оригинала; решается вместе с 11-на-11, когда потребители сойдутся |
| **`MentalImage` не портирован** — задержка восприятия нулевая, всюду объективный `Ball.Predict` | главное системное приближение порта: его видят ранние выходы `SelectAnim`, crude query, `NeedTouch`, `CalculateMovementSmuggle`, перебор касаний, `touchPos`, маска частоты ReQueue. Ветка «в памяти мяч не там, где он есть» мертва — обе стороны сравнения один и тот же `Predict`. 14 мест помечены в коде «ШОВ MentalImage» | **фаза 8** |
| **Статы и рост из заглушек**: все статы 0.6, `zMultiplier` отсутствует (все игроки 1.92 м) | нет `PlayerData` — БД оригинала не читается | **фаза 8** (чтение `database.sqlite`) |
| **`AI_GetPass`/`AI_GetShotDirection` не портированы** — направление и сила идут из `TouchInfo` как есть | вне скоупа фаз 1–4. У удара безвредно (рефайненный `ballDirection` дальше не читается), у паса — реальное упрощение | **фаза 9** |
| **Швы матч-слоя суррогатны**: `HasPossession` = «мяч ближе 1.6 м и ниже 1 м», `AllowLastDitch` жёстко `false`, владение 1.0, `teamId = 0`, `GetSide = -1`, `focusDistance = 0`, `closestOpponentDistance = 1000`, `OppLastTouchBias = 0`; у камеры фазы 7 — владеющий = единственный игрок лабы, `FadingTeamPossessionAmount = 1.0` у обеих команд (сдвиг «в сторону атаки» обнуляется арифметикой самой формулы, `match.cpp:739`), забивший для scorer-cam = единственный игрок | в лабе нет матча, команд и соперников. Каждый суррогат меняет поведение, а не только числа | **фаза 8** |
| **Сетка ворот в GDScript-матче** — наш `NetSim` вместо их пружинной модели | их сетка портирована фазой 7 (физика `ball.cpp:331-408` в `Gpf.Ball` за флагом `NettingEnabled`, детект гола — собственность лаб-оркестратора) и живёт в `stadium_lab`; замороженный GDScript-матч остаётся на `NetSim`, пока его не заместит матч-слой | **фаза 8**; `NetSim` уезжает в `legacy/` вместе с остальным замещённым |
| **Поле в размерах FIFA** (105×68) в GDScript-матче вместо их 110×72 | ядро и лабы порта живут в их размерах (`GpfPitch`), поле оригинала пришло в `stadium_lab` фазой 7; презентация замороженного матча остаётся FIFA до замещения | **фаза 8** |

## Не расхождения, хотя выглядят как они

Частая ошибка следующего захода — «починить» одно из этого. Всё перечисленное **верно оригиналу** и
сверено с исходником; подробности и цифры — [[gameplayfootball-port]] и [[open-questions]].

- **Карта геометрических офсетов всегда пуста, а `CalculateGeomOffsets` ниоткуда не вызывается** —
  так и в оригинале. Единственный вызов стоит в `HumanoidBase::Process` (`humanoidbase.cpp:719`), но
  игроки исполняют полный override `Humanoid::Process` (`humanoid.cpp:92`), который базу не зовёт;
  голый `HumanoidBase` достаётся только судьям (`playerofficial.cpp:30`), и там тело функции целиком
  закомментировано. **Не «чинить» вызовом из тика**: офсеты крутят кости, а `BallBodyCollider` считает
  столкновение мяча с телом по отрезкам костей — это правка физики касаний, которую фазы 8–9 обязаны
  сверять с оригиналом. Тело функции ждёт фазы 9 (`.scratch/oracle/issues/15`), разбор —
  `.scratch/oracle/issues/14`. Заодно не расхождение и то, что карта живёт **полем**
  `AnimationApplier.Offsets`, а не параметром `Apply`: тип через мост GDScript не проходит, поведение
  идентично, шов тот же, что у `_movementHistory`.
- **Дискард смаггла разворачивает доводку ОТ мяча** (`humanoid.cpp:2788`) — баг самого оригинала
  (`std::min` вместо `std::max` при `L < 0.20 м`). **2026-12-17 осознанно исправлено** в `of_port`
  (включено по умолчанию через `Match::BallTouchDebugConfig` вместе с комплектом правок касания и
  дриблинга, проверенным в `scenes/lab/dribble_lab.tscn`):
  - `syncHumanoidSmoother = true` — сглаживание `HumanoidBase` (`TemporalSmoother`) кормится на
    каждом 10 мс тике в `PreparePutBuffers` наравне с `Ball`, без пропусков на 60 Гц и дублей на
    240+ Гц; в `gpf_actors.gd` корневая кость `"player"` делит на `model_scale` только `X/Y`
    (как C++ `zMultiplier`).
  - `fixSmuggleDiscard = true` — `std::max(smuggleDistance, std::max(0.0f, L - maxSmuggleDiscardDistance))`.
  - `dribbleForwardSmuggleFloor = 0.12f` — минимальный дотяг вперёд на спринте для `BallControl`/`Trap`.
  - `disableControlledBallCollisions = false` — оставлено `false`, чтобы не терять страховочный
    приём быстрых навесов, пасов и верховых бросков вратаря в `Movement`.
  - `fixTurnBallRollout = true` — на разворотах с владением (`180`/`135`/`90`, не при `Trap`)
    гарантирует выкат мяча перед игроком к концу анимации, убирая откат назад и залипание мяча под корпусом.
  - Настройка темпа дриблинга (только на ведении `!isTrap`, не на приёме) поверх новой физики газона (`052c5d1`):
    `walkDribblePowerScale = 1.06f` (кроме Close Dribble), `sprintDribblePowerScale = 1.32f`,
    `knockOnMultiplier = 1.35f`, `Ball::linearFriction = 2.05f` (при сохранении `friction = 0.013f` для чистых пасов низом).
- **Скобочный баг `NeedTouch`** (`:1828`): сравнение внутри вызова `FloatToEnumVelocity`, первое условие
  всегда false.
- **Сложение enum-стороны с радианами** в CULL WRONG ROTATIONAL SIDE (`animcollection.cpp:619`).
- **Два разных `GetMaxVelocity`** в одном `CalculatePhysicsVector` — второй вызывается заново, без
  touch-множителя.
- **Перепутанные оси** в блоке качения мяча; **не взаимно-обратная** пара `GetAngles`/`SetAngles`.
- **`LongPass` отсутствует** в списке `smoothFactor = 0.8`.
- Мёртвые ветки, портированные дословно: `Mod*`-флаги, action-sustain-смаггл, мягкое квантование
  последних кадров, lenient-проход отбора, bump-прерывание.
