#!/usr/bin/env bash
# PreToolUse (Edit|Write): по пути правимого файла подсказывает страницу вики.
# Вход: JSON на stdin. Выход: JSON с hookSpecificOutput.additionalContext (или ничего).
# Карта «glob → страницы» — в настройке хуков .claude/wiki-hooks.conf, формат описан в самом
# файле. Скрипт принадлежит плагину и перезаписывается при обновлении контура.
set -uo pipefail
set -f   # имена страниц и glob из настройки не раскрываются в пути файлов

f=$(jq -r '.tool_input.file_path // empty' 2>/dev/null) || exit 0
[ -z "$f" ] && exit 0

b=$(basename "$f")
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# Путь от корня репозитория: с ним сравнивается glob, в котором есть /. Корень снимается и в
# виде без символических ссылок: на macOS /var — ссылка на /private/var.
rel=${f#"$root"/}
rel=${rel#"$(cd "$root" && pwd -P)"/}
rel=${rel#./}
conf="$root/.claude/wiki-hooks.conf"

# ── Глоссарий: запись в корневой CONTEXT.md уводится на страницу вики. ─────────
# Скиллы mattpocock (domain-modeling, improve-codebase-architecture) дописывают
# термины по имени CONTEXT.md напрямую; без этой подсказки словарь расщепится.
if [ "$b" = "CONTEXT.md" ] && [ -f "$root/docs/wiki/glossary.md" ]; then
  jq -n --arg c "CONTEXT.md в этом проекте — только указатель. Глоссарий живёт в docs/wiki/glossary.md: термины читаются и дописываются там, в формате \`**Термин**:\` + определение + \`_Avoid_:\`." \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",additionalContext:$c}}'
  exit 0
fi

# ── Страницы из настройки: все строки, чей glob подходит к файлу. ─────────────
[ -f "$conf" ] || exit 0
pages=""
while IFS= read -r line || [ -n "$line" ]; do
  line=${line%$'\r'}
  trimmed=${line#"${line%%[![:space:]]*}"}
  case "$trimmed" in ''|'#'*|code_re=*) continue ;; esac
  case "$trimmed" in *$'\t'*) ;; *) continue ;; esac   # без табуляции — не строка карты
  glob=${trimmed%%$'\t'*}
  glob=${glob%"${glob##*[![:space:]]}"}               # пробелы перед табуляцией не в счёт
  case "$glob" in */*) subject=$rel ;; *) subject=$b ;; esac
  # glob из настройки намеренно без кавычек: это шаблон, а не строка
  case "$subject" in $glob) pages="$pages ${trimmed#*$'\t'}" ;; esac
done < "$conf"

list=""
seen=" "
for p in $pages; do
  case "$seen" in *" $p "*) continue ;; esac
  seen="$seen$p "
  [ -f "$root/docs/wiki/$p.md" ] && list="$list"$'\n'"  - docs/wiki/$p.md"
done
[ -z "$list" ] && exit 0

msg="Правится $b. Актуальное описание этой подсистемы — в вики (читай ПЕРЕД правкой, если ещё не читал):$list"
if [ -f "$root/docs/wiki/constants.md" ]; then
  msg="$msg"$'\n'"Пороги и константы не выводи из прозы — они в docs/wiki/constants.md."
fi
msg="$msg"$'\n'"После правки обнови затронутые страницы вики (правило в AGENTS.md)."

jq -n --arg c "$msg" \
  '{hookSpecificOutput:{hookEventName:"PreToolUse",additionalContext:$c}}'
