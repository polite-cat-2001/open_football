# Asset Credits

| Asset | Source | Author | License | Notes |
|---|---|---|---|---|
| assets/models/footballer.glb | Adobe Mixamo | Adobe | Mixamo (royalty-free) | Модель + idle/run, собрано в игровую форму .glb; сырые FBX не распространяются |

## GameplayFootball animation dataset (assets/gpf/)

- Источник: GameplayFootball, © Bastiaan Konings Schuiling. Данные взяты из форка FootballCPP (github.com/Churikov0112/FootballCPP); первоисточник-форк — github.com/vi3itor/GameplayFootball.
- Файлы: `assets/gpf/animations/**` (293 `.anim` + 3 `.anim.util`), `assets/gpf/player.object`.
- Лицензия: Apache License 2.0 — текст в `assets/gpf/LICENSE-GameplayFootball`.
- Клубные лого/киты из оригинала НЕ копировались (трейдмарки).

## GameplayFootball media (assets/gpf/media/)

- Источник и лицензия — те же, что у датасета анимаций выше (Apache 2.0,
  `assets/gpf/LICENSE-GameplayFootball`).
- Пути **зеркалят оригинал**: `data/media/<путь>` → `assets/gpf/media/<путь>`. Благодаря этому
  якоря `media/...` внутри `.ase` и в комментариях порта остаются честными, а конвейер сборки
  `.glb` читает исходники из репозитория, без второго проекта на диске.
- Что лежит (101 файл, фаза 7 порта): все 29 `.ase` и все 7 `.object`-обёрток оригинала;
  59 текстур фазы — всё, на что ссылаются `*BITMAP` четырёх `.ase` стадиона/поля/ворот/мяча,
  плюс вход генератора газона (`textures/pitch/seamlessgrass08.png`, `overlay.png`), набор из
  16 адбордов, фолбэк диффуза `textures/orange.jpg`, ТВ-лого `menu/tvlogo.png` для HUD; все 6 `.wav`.
- Чего нет: остальные текстуры меню (кроме ТВ-лого), гербы команд и соревнований, шрифты (`fonts/`),
  текстуры игроков и причёсок — это фазы 8 и 10. Клубные лого/киты не поедут никогда (трейдмарки).
- Файлы помечены read-only: это исходники оригинала, правится не они, а порт. Атрибут локальный,
  git его не переносит — на свежем клоне выставляется заново (`.import`-сайдкары Godot трогать
  нельзя, движок их перезаписывает):

  ```powershell
  Get-ChildItem -Recurse -File assets/gpf/media |
      Where-Object { $_.Extension -ne '.import' } |
      ForEach-Object { $_.IsReadOnly = $true }
  ```
- Границу набора стережёт `tests/check_gpf_media.gd`.

## Окружение GDExtension-слайса (assets/models/gpf_stadium.glb, gpf_pitch.glb, gpf_goals.glb)

- Источник: GameplayFootball, `data/media/objects/stadiums/test/test.ase`, `pitch.ase` и `data/media/objects/goals/goals.ase`; Apache 2.0 (см. `assets/gpf/LICENSE-GameplayFootball`).
- `gpf_stadium.glb` собран `tools/build_gpf_stadium.py`; текстуры (`greenish_floor`, `concrete`, `floor01wall`, `seat01`, рекламные щиты) запечены в GLB.
- `gpf_pitch.glb` хранит только геометрию четырёх чанков; видимую траву и разметку генерирует процедурный C++-генератор.
- `gpf_goals.glb` — `mat00_white` (белая рамка обоих ворот) и статическая сетка; статическая сетка скрыта, её заменяет динамическая C++ NetSim.

## Модель игрока-заглушки (assets/models/gpf_fullbody.glb)

- Источник: та же GameplayFootball, Apache 2.0 (лицензия там же). Геометрия и веса —
  `data/media/objects/players/models/fullbody.ase`, текстуры кожи, бутс и подошв —
  `data/media/objects/players/textures/{skin.jpg,shoe.jpg,shoe_sole.jpg}`.
- Причёски — `data/media/objects/players/hairstyles/{bald,short01,short02,medium01,medium02,long01}.ase`,
  цвета волос — `data/media/objects/players/textures/hair/{black,blonde,brown,darkblonde,red}.png`;
  варианты кожи — `data/media/objects/players/textures/skin01..04.png`, киты вратаря и судьи —
  `goalie_kit.png` и `referee_kit.png`. Копии текстур для рантайма лежат в `assets/models/players/`.
- Собирается `tools/build_gpf_fullbody.py` из локальной копии оригинала (в репозиторий
  сам `.ase` не кладётся, только результат сборки).
- Кит (футболка/шорты/гетры) **не из оригинала**: клубные формы `databases/default/images_teams/`
  — трейдмарки, не берём. Текстура кита рисуется скриптом по раскладке, документированной
  в `databases/default/template_kit.png`.

## UI-ассеты Controller Select (assets/ui/)

- Источник: GameplayFootball, `data/media/menu/controller/keyboard_small.png` и
  `controller_small.png`, шрифт `data/media/fonts/alegreya/AlegreyaSansSC-ExtraBold.ttf`;
  Apache 2.0 (см. `assets/gpf/LICENSE-GameplayFootball`).
- Используются экраном `scenes/controller_select.tscn` (порт `SideSelectPage`).

## UI-редизайн: главное меню (assets/ui/)

- **Шрифты**: `assets/ui/fonts/BarlowCondensed-{SemiBold,Bold,ExtraBold}.ttf`
  (Barlow Condensed, Jeremy Tribby) и `assets/ui/fonts/Inter-Variable.ttf`
  (Inter, Rasmus Andersson) — оба SIL Open Font License 1.1, тексты лицензий
  `assets/ui/fonts/OFL-BarlowCondensed.txt` и `assets/ui/fonts/OFL-Inter.txt`.
  Источник: Google Fonts (`github.com/google/fonts`, `ofl/barlowcondensed`, `ofl/inter`).
- **Фон**: `assets/ui/menu/stadium.jpg` — стоковое фото стадиона из прототипа
  `gf-ui-prototype/web/public/stadium.jpg`; бесплатная лицензия, подтверждено владельцем.
- **Иконки**: `assets/ui/icons/*.svg` — перенос инлайн-SVG из
  `gf-ui-prototype/web/src/lib/Glyph.svelte` (штрихи переведены в белый для тонирования
  `modulate`).
- **Тема**: `assets/ui/theme/ui_theme.tres` — генерируется `tools/build_ui_theme.gd`
  из `scripts/ui/ui_tokens.gd` / `scripts/ui/ui_theme.gd`.

## UI-звуки меню (assets/ui/sfx/)

- `nav.ogg` — Kenney «Interface Sounds» (2020), `tick_001`; CC0, kenney.nl/assets/interface-sounds.
- `confirm.ogg`, `back.ogg`, `open.ogg`, `close.ogg` — Kenney «UI Audio» (2012),
  CC0 (creativecommons.org/publicdomain/zero/1.0/), источник kenney.nl/assets/ui-audio.
- В оригинале GameplayFootball звуков меню нет: это новые файлы. Играет `scripts/ui/ui_sfx.gd`
  (autoload `UiSfx`) на сигналы `UiNav` и `UiTransition`; громкость идёт через мастер-шину
  Godot, звук матча — отдельно, через OpenAL рантайма.

## Локализация: флаги и дополнительные шрифты (assets/ui/flags/, assets/ui/fonts/)

- **Флаги языков (`assets/ui/flags/*.svg`, 18 файлов 3:2):** `gb`, `es`, `br`, `fr`, `de`, `it`, `ru`, `tr`, `pl`, `nl`, `id`, `vn`, `cn`, `jp`, `kr`, `sa`, `in`, `bd`.
  Источник: `country-flag-icons` (`github.com/catamphetamine/country-flag-icons`, директория `3x2`), лицензия MIT.
  Нормализованы до `width="600" height="400"` с сохранением исходного `viewBox` 3:2; импортируются с мипмапами (`mipmaps/generate = true`).
- **Шрифты fallback-цепочки (SIL Open Font License 1.1, Google Fonts `github.com/google/fonts`):**
  - `assets/ui/fonts/RobotoCondensed-Variable.ttf` (Roboto Condensed, Christian Robertson / Google; основной display-шрифт заголовков для латиницы, кириллицы, польского, турецкого и вьетнамского) — `OFL-RobotoCondensed.txt`.
  - `assets/ui/fonts/SofiaSansCondensed-Variable.ttf` (Sofia Sans Condensed, Lettersoup) — `OFL-SofiaSansCondensed.txt`.
  - `assets/ui/fonts/NotoSansArabicUI-Variable.ttf` (Noto Sans Arabic UI, Google — UI-метрики высоты строки) — `OFL-NotoSansArabic.txt`.
  - `assets/ui/fonts/NotoSansDevanagari-Variable.ttf` (Noto Sans Devanagari, Google) — `OFL-NotoSansDevanagari.txt`.
  - `assets/ui/fonts/NotoSansBengali-Variable.ttf` (Noto Sans Bengali, Google) — `OFL-NotoSansBengali.txt`.
- Для CJK (`zh-CN`, `ja`, `ko`) используется runtime `SystemFont`-fallback без добавления файлов шрифтов в репозиторий.
