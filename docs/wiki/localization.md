# Локализация (18 языков)

Система мультиязычного интерфейса OpenFootball: единый реестр 18 языков, рантайм-переключение без перезапуска (`UiLocale`), словарь и форматтеры (`UiText`), типографический fallback для всех письменностей (`UiTheme`), анимированный выбор языка с развевающимся флагом (`LanguagePickerView`) и структурированное хранение текстов карьеры (`key + params`).

Исходная спека — `docs/superpowers/specs/2026-12-22-localization-and-language-picker.md`.

## Поддерживаемые языки (18)

Реестр живёт в `scripts/data/locale_registry.gd` (`class_name LocaleRegistry`):

| Код | Название (native) | Флаг (`assets/ui/flags/*.svg`) | Правило плюрализации (CLDR) |
|---|---|---|---|
| `en` | English | `gb.svg` | `en_like` |
| `es` | Español | `es.svg` | `en_like` |
| `pt-BR` | Português (Brasil) | `br.svg` | `fr_like` |
| `fr` | Français | `fr.svg` | `fr_like` |
| `de` | Deutsch | `de.svg` | `en_like` |
| `it` | Italiano | `it.svg` | `en_like` |
| `ru` | Русский | `ru.svg` | `ru` (`one/few/many/other`) |
| `tr` | Türkçe | `tr.svg` | `en_like` |
| `pl` | Polski | `pl.svg` | `pl` (`one/few/many/other`) |
| `nl` | Nederlands | `nl.svg` | `en_like` |
| `id` | Bahasa Indonesia | `id.svg` | `other_only` |
| `vi` | Tiếng Việt | `vi` (`vn.svg`) | `other_only` |
| `zh-CN` | 简体中文 | `cn.svg` | `other_only` |
| `ja` | 日本語 | `jp.svg` | `other_only` |
| `ko` | 한국어 | `ko` (`kr.svg`) | `other_only` |
| `ar` | العربية | `sa.svg` | `ar` (`zero/one/two/few/many/other`) |
| `hi` | हिन्दी | `hi` (`in.svg`) | `fr_like` |
| `bn` | বাংলা | `bn` (`bd.svg`) | `fr_like` |

- `LocaleRegistry.match_os_locale(os_locale)` сопоставляет системную локаль ОС с ближайшим поддерживаемым кодом (дефолт `"en"`).
- Все 18 SVG-флагов в `assets/ui/flags/*.svg` имеют унифицированный размер `600×400` (3:2) и импортированы с `mipmaps/generate=true`.

## Архитектура рантайма

### `UiLocale` (autoload)

`scripts/ui/ui_locale.gd` — autoload `UiLocale`, зарегистрирован в `project.godot` раньше `UiNav` и `UiMusic`.

- **Хранение:** `[general] language` в `SettingsStore` (`user://settings.cfg`). Пустая строка не пишется на диск — её отсутствие сигнализирует о первом запуске.
- **API:** `current_locale()`, `set_locale(code, save_to_disk := true)`, `has_saved_locale()`, `reset_for_tests(code := "en")`, сигнал `locale_changed(code: String)`.
- **Headless-изоляция:** под `--headless` автолоад принудительно стартует в `"en"` и никогда не читает/не модифицирует пользовательский `user://settings.cfg`, чтобы headless-тесты были детерминированными.
- **LTR-фиксация раскладки на арабском:** при `TranslationServer.set_locale("ar_SA")` Godot 4 автоматически переворачивает `Control.layout_direction` в RTL, ломая ручные bento-сетки и карточки. `UiLocale` через `_pin_ltr_layout()` и подписку `get_tree().node_added` фиксирует `Control.LAYOUT_DIRECTION_LTR` на корневых `Control`-узлах, сохраняя при этом нативный HarfBuzz `DIRECTION_AUTO` (справа налево) внутри текста `Label`/`RichTextLabel`.

### `UiText`

`scripts/data/ui_text.gd` (`class_name UiText`) — единая точка перевода и форматирования:

- `t(key, params = {})` / `t_for(locale, key, params = {})` — подстановка `{var}`, fallback на `en.json`, затем сам ключ.
- `plural(base_key, count, params = {})` — выбор CLDR-суффикса `.zero`/`.one`/`.two`/`.few`/`.many`/`.other` по правилам 6 семейств.
- `pos(code)` — локализованные аббревиатуры 15 позиций (`GK`, `CB`, `ST`, …) из `pos.*`.
- `country_slug(name)` / `country(name)` — перевод всех 108 стран БД + `National Teams` через `country.*`.
- `upper(text)` — регистрозависимый uppercase (не трогает CJK/Arabic/Devanagari/Bengali; учитывает турецкое `i → İ`).
- `ltr_isolate(text)` — оборачивает смешанные числа/счета/названия клубов в `\u2066...\u2069` для корректного отображения внутри арабских строк.
- **Единые форматтеры:** `format_money(amount, compact := true)`, `format_month(month, short := true)`, `format_weekday(day_idx, short := true)`, `format_date(year, month, day, short := true)`, `format_years(years)`. `UiCalendarLocale.weekday_labels()` делегирует напрямую в `UiText.upper(UiText.format_weekday(day_idx, true))`.
- **`resolve_record(rec, fallback_text := "")`** — динамическая сборка локализованных записей карьеры (сообщения инбокса, задачи совета, новости, вакансии, скаутинг) с поддержкой 6 токенов в параметрах: `_k` (вложенный ключ), `_plural`, `_money`, `_date`, `_pos`, `_country` + legacy-фолбэк на `fallback_text`, если запись пришла из старого сохранения без `key`.

## Словари и глоссарий

- Словари лежат в `assets/data/locales/<code >.json` (18 файлов). В `en.json` 2 394 скалярных ключа + 35 плюральных баз (2 464 ключа, включая 108 стран БД, 15 `pos.*` и 19 `tournament.*`); в `ar.json` 2 604 ключа с полным набором из 6 форм CLDR.
- Терминологический глоссарий для всех 18 языков — `docs/localization/glossary.json` (15 уникальных `pos.*` не длиннее 4 графем + 27 канонических футбольных терминов).
- Реальные имена футболистов, клубов, стадионов и пользовательские имена (например, отправитель в `PLAYER CHAT`) намеренно **не** переводятся. На экранной клавиатуре (`UiOnScreenKeyboard`) раскладка букв остаётся QWERTY, переводятся 4 служебные кнопки (`SPACE`, `DEL`, `CLEAR`, `APPLY`).

## Типографика и шрифтовой fallback

В `assets/ui/fonts/` вендорированы OFL variable-шрифты (лицензии и источники зафиксированы в `ASSET_CREDITS.md`; для всех `FontVariation.variation_opentype` используется целочисленный FourCC-тег `WGHT_TAG = 2003265652`, т.к. строковый ключ `"wght"` в Godot 4 игнорируется):

- `RobotoCondensed-Variable.ttf` — основной display-шрифт заголовков (`UiTheme.barlow(...)`) единым файлом для всех 12 европейских, кириллических и вьетнамских языков (`ratio = 1.172`, мягкие округлые формы, фолбэк `Inter` только для 5 стрелок `←↑→↓↔`).
- `NotoSansArabicUI-Variable.ttf` — арабский UI-вариант (ratio `1.36` вместо `2.11` у обычного `NotoSansArabic`, не раздувает высоту английских `Label`).
- `NotoSansDevanagari-Variable.ttf` — хинди.
- `NotoSansBengali-Variable.ttf` — бенгальский.

В `scripts/ui/ui_theme.gd`:
- `UiTheme.build(false)` собирает `assets/ui/theme/ui_theme.tres` **без** `SystemFont` (детерминированный кроссплатформенный ресурс).
- `UiTheme.load_or_build()` один раз на загруженную тему прикрепляет рантаймовый CJK `SystemFont` (`_attach_cjk_fallbacks()`) для `zh-CN`/`ja`/`ko`.
- `GpfGamePlan` использует шрифты темы `UiTheme.barlow(...)` / `UiTheme.inter(...)` вместо прямых `preload("*.ttf")`.

## Экран выбора языка и развевающийся флаг

Файлы:
- `shaders/ui_waving_flag.gdshader` — 2-гармонический шейдер развевающейся ткани (`pin` у древка, освещение по `slope`, `time_override` для детерминированных тестов/скриншотов, `border_color`).
- `scenes/ui/language_picker.tscn` + `scripts/ui/language_picker.gd` (`LanguagePickerView`).
- `scenes/language_first_run.tscn` + `scripts/ui/language_first_run.gd` — полноэкранная обёртка первого запуска.

Два режима работы `LanguagePickerView`:
1. **`FIRST_RUN`:** `BootScreen` проверяет `not UiLocale.has_saved_locale()` (вне `--headless`) и ведёт на `scenes/language_first_run.tscn` перед `main_menu.tscn`. Выбор фокусирует язык ОС (из `match_os_locale`); подтверждение сохраняет `[general] language` и переходит в главное меню.
2. **`SETTINGS_OVERLAY`:** открывается поверх текущего экрана на `CanvasLayer layer = 9` с затемнением `0.62`, управляется хост-маршрутизацией ввода (`MainMenu` и `SettingsScreen` форвардят `UiNav`/мышь при `_language_open == true`, а в `_exit_tree()`/`dismiss()` вызывают `close_immediate()`).
- Левая колонка показывает развевающийся флаг (`256×171`), нативное и английское название языка; правая — сетку 3×6 из 18 языков с мгновенным превью текста.
- Плитка `LANGUAGE` в `MainMenu` (7-я плитка в 4×2 `SettingsGrid`, оставляя 8-й слот под будущий `DATAPACKS`) и в `SettingsScreen` (8-я плитка, всегда активна) настраивается единым хелпером `LanguagePickerView.apply_settings_tile(tile)` через `BentoTile.set_flag()` (`114×76` 3:2 рамка с адаптивной обводкой и тенью).
- Чтобы длинные переводы (`ПАРАМЕТРЫ МАТЧА`, `ВЫБОР СТОРОНЫ`) не обрезались на 1×1 плитках, `BentoTile._layout_content()` мягко ужимает размер заголовка до 75% базового перед включением ellipsis.

## Контракт сохранений карьеры

Все генераторы карьеры (`CareerInbox`, `CareerBoard`, `CareerJobs`, `CareerYouthAcademy`, `CareerAdvance`, `CareerTransfers*`, `CareerFinances`, `CareerYouthScouting`, `CareerIntro`, `CareerSeason`) сохраняют структурированные `{key, params}` (или `title_key`/`body_key`/`params`) рядом с fallback-строками. `Career.from_save()` нормализует сохранённые параметры через `_normalize_loc_params()`, а UI читает тексты через `UiText.resolve_record()` и обновляется вживую по `UiLocale.locale_changed` — включая старые сохранения без ключей.

## Как добавить новый язык

1. Добавить 3:2 SVG-флаг (`600×400`, `mipmaps/generate=true`) в `assets/ui/flags/<code>.svg` и запись в `LocaleRegistry.LANGUAGES` (`scripts/data/locale_registry.gd`).
2. Если письменность не покрыта текущими шрифтами — добавить OFL-шрифт в `assets/ui/fonts/`, подключить в `UiTheme` и пересобрать `ui_theme.tres` (`tools/build_ui_theme.gd`), проверив сохранение вертикальных метрик в `tests/check_main_menu_layout.gd`.
3. Добавить словарь `assets/data/locales/<code>.json` и колонку в `docs/localization/glossary.json`.
4. Прогнать `python tools/check_locales.py` (8 проверок: паритет ключей, CLDR-плюрали, плейсхолдеры, пустые строки, непереведённые утечки, `pos.*` ≤ 4 графем и уникальность, покрытие cmap шрифтов, `--audit-hardcoded`).

## Проверки и тесты

```powershell
python tools/check_locales.py
godot --headless --path . -s res://tests/check_localization_core.gd
godot --headless --path . -s res://tests/check_language_picker.gd
godot --headless --path . -s res://tests/check_live_locale_switch.gd
godot --headless --path . -s res://tests/check_ui_text_encoding.gd
```
