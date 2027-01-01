# Индекс вики

Живое описание проекта OpenFootball (Godot 4.7 / GDScript, аркадный футбол, FIFA-масштаб поля,
Windows-only). Страницы здесь **поддерживаются в актуальном состоянии**: обновляй существующую
страницу, а не создавай новый датированный документ. Датированные спеки и планы задач лежат в
`docs/superpowers/specs/` и `docs/superpowers/plans/` и **не редактируются** — это первоисточники
на момент задачи.

Начинать с [[architecture]]. Хронология проекта (вехи, крупные фичи, отвергнутые подходы) —
append-only `log.md` в корне репозитория.

⚠️ **С 2026-08-04 проект в режиме полного порта.** Портируется вся игра GameplayFootball, а не только
ядро: судья, командный ИИ, стандарты, поле, сетка, камеры, ассеты, UI. Большинство страниц ниже описывают
подсистемы, которые **будут замещены** и уедут в `legacy/` — они верны на сегодня, но развивать их
перестали. Читать сначала [[gameplayfootball-port]] и [[original-divergences]], спека решения —
`docs/superpowers/specs/2026-08-04-full-port-scope-roadmap-design.md`.

## Ядро и презентация

| Страница | О чём |
|---|---|
| [[architecture]] | один «мозг» match_manager, сквозная схема, компонент-мозги, инварианты |
| [[player-factory]] | `PlayerFactory`/`Team`/`PlayerConfig`, ИИ как `Brain`-компонент, ростер |
| [[presentation-assets]] | `PlayerVisual`, AnimationTree, конвейер Mixamo → Godot |
| [[pitch-camera]] | система координат поля (FIFA), камеры (broadcast / 3-е лицо) |

## Движение и мяч

| Страница | О чём |
|---|---|
| [[locomotion]] | `PlayerMotor`: velocity+inertia, слои коллизий |
| [[ball-dribbling]] | `ball_controller`: `BallState`, lead-follow дриблинг, отскок, curl |
| [[tackle-fall]] | слайд-подкат, два радиуса попадания, анимационная цепочка падения |

## Атака

| Страница | О чём |
|---|---|
| [[pass-system]] | пять типов паса, `PassSystem`, авто-наводка, приём, стенка, перехват |
| [[shot-system]] | `ShotSystem`: настильный/черпачок/кручёный, непрерывный прицел, очередь |

## Ворота и вратарь

| Страница | О чём |
|---|---|
| [[goal-net]] | объёмная Verlet-сетка, стоп мяча, поток гола (Law 10), заморозка ИИ |
| [[goalkeeper]] | ИИ-сейвер → HANDS/OUTFIELD/RETURNING, бэк-пас, два голкипера |

## Стандартные положения

| Страница | О чём |
|---|---|
| [[set-pieces-intent-seam]] | per-actor intent-шов, `SetPiecePresentation`, судья, общий контур |
| [[kickoff]] | kickoff — единственный с реальной диспетчеризацией судьёй |
| [[penalty]] | `PenaltyController`/`PenaltyLogic`, P и Alt+K (в наши ворота) |
| [[free-kick]] | `FreeKickController`/`FreeKickLogic`, стенка, curl |
| [[corner]] | `CornerController`, навес head/standard/свеча, короткая опция |
| [[goal-kick]] | `GoalKickController`, бьёт вратарь, две расчистки |
| [[throw-in]] | `ThrowInController`, мяч в руках, правило 2 м |

## Оболочка и данные

| Страница | О чём |
|---|---|
| [[team-catalog]] | `SqliteReader`/`TeamCatalog`/`ShellState`, экран выбора лиг и команд из базы |
| [[регламенты-и-пирамиды]] | `LeagueRegulations`/`league_pyramids.json`: сезонные окна, фазы, границы дивизионов, дыры в данных |
| [[пайплайн-данных]] | TM → канон → генераторы → импорт → единая БД; добавление лиги, картинки, пост-импортные слияния |
| [[карьера]] | вход в карьеру: `Career`/`CareerSaveStore`, создание/загрузка, экраны Start/New/Load |
| [[stats-formation]] | `PlayerStats`/`Formation`, нормализация схемы, экран состава, эталон C++ |
| [[match-package]] | `MatchPackage`, прематч, `set_match_package` в C++, статы/позиции без чтения базы |
| [[game-plan]] | `GpfGamePlan`: вкладки, bench/reserve, READY, фото/радар, сетевые правки состава |
| [[input-controllers]] | выбор стороны/устройства, `InputSetup`, геймпад и клавиатура в C++ |
| [[ui-design-system]] | `UiTokens`/`UiTheme`/`UiNav`/`UiTransition`, общий Stage/`UiScreen`, бенто-меню, `SideSelectView`/`TeamSelectView`/`KitSelectView`/`MatchHubView`, сетевые меню/OSK/Back-голосование |
| [[settings]] | общий экран SettingsScreen в главном меню/паузе/хабе, `SettingsStore` (`user://settings.cfg`), мост настроек в C++ |
| [[localization]] | 18 языков, `UiLocale`/`UiText` (CLDR-плюрали, `resolve_record`), шрифтовой fallback, `LanguagePickerView` с развевающимся флагом, `tools/check_locales.py` |
| [[music]] | `UiMusic`: треки из `assets/music`, шафл, фейды, тишина в матче, now-playing пилюля, music volume |
| [[patches]] | двухуровневая патч-система (`0..1` DB + `0..N` overlay), `PatchRegistry`/`TournamentNames`/`PatchManagerView`, чистая базовая поставка и аудит |

## Порт ядра

| Страница | О чём |
|---|---|
| [[gdextension-port]] | действующий трек: оригинальный C++ runtime в GDExtension, первый срез с игроком и мячом |
| [[gameplayfootball-port]] | исторический C#-порт: .anim-датасет, варпинг, смагглы, физика мяча, лаб-сцены, оракул и фазы 5–11 |
| [[original-divergences]] | где порт сознательно отличается от GameplayFootball; белый список для диффа трасс |

## Операционное

| Страница | О чём |
|---|---|
| [[constants]] | все настраиваемые числа в одном месте, сверено с кодом |
| [[conventions]] | InputMap, «грабли, о которые убьёшься», отладочные флаги |
| [[ui-testing]] | три уровня проверки UI: живой прогон с MCP, headless layout/focus, Svelte-эталон |
| [[glossary]] | имена предметной области и запрещённые синонимы |
| [[open-questions]] | что не доведено, что отложено и почему |

## Первоисточники (не редактировать)

- `docs/superpowers/specs/`, `docs/superpowers/plans/` — датированные спеки и планы отдельных задач.
- `docs/football_reference.md` — полный свод правил FIFA + гейм-дизайн-справочник.
- `AGENTS.md` / `OPENCODE.md` — короткие гайды агента (трип-вайры + указатель сюда).
- `ASSET_CREDITS.md` — провенанс/лицензии ассетов.
