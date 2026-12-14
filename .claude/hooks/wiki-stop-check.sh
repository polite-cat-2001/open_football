#!/usr/bin/env bash
# Stop: если за сессию менялся код подсистем, описанных вики, или появились отчёты в
# docs/reports/, а docs/wiki — нет, один раз возвращает агента дописать вики. Второй Stop проходит
# всегда. Какие пути считаются кодом — строка code_re=<ERE> в настройке хуков
# .claude/wiki-hooks.conf; без неё проверка молчит, в том числе про отчёты. Скрипт принадлежит
# плагину и перезаписывается при обновлении контура.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
cd "$root" || exit 0

conf=".claude/wiki-hooks.conf"
code_re=""
if [ -f "$conf" ]; then
  # последняя строка code_re= побеждает; строки-комментарии не начинаются с code_re=
  code_re=$(tr -d '\r' < "$conf" | sed -n 's/^[[:space:]]*code_re=//p' | tail -n 1)
fi
[ -z "$code_re" ] && exit 0

state="${TMPDIR:-/tmp}"
state="${state%/}"
sid=$(jq -r '.session_id // "default"' 2>/dev/null) || sid="default"
sid=${sid//[^A-Za-z0-9._-]/_}         # id сессии идёт в имя файла
sentinel="$state/claude-wiki-stopped-$sid"
[ -f "$sentinel" ] && exit 0          # уже срабатывал в этой сессии — не зацикливаемся

# файлы, изменённые за сессию: незакоммиченные (включая новые файлы в новых каталогах)
# + коммиты после старта сессии; по пути на строку, пробелы и не-ASCII без экранирования
changed=$({
  git -c core.quotepath=off diff --name-only HEAD
  git -c core.quotepath=off ls-files --others --exclude-standard
} 2>/dev/null)
base=$(cat "$state/claude-wiki-head-$sid" 2>/dev/null || true)
if [ -n "$base" ] && git cat-file -e "$base^{commit}" 2>/dev/null; then
  changed="$changed"$'\n'$(git -c core.quotepath=off diff --name-only "$base" HEAD 2>/dev/null || true)
fi
# Вики может жить в отдельном репозитории git (скрытый контур), на который в проекте ведёт
# символическая ссылка docs/wiki. Раскладка того репозитория повторяет проект, поэтому его пути
# (docs/wiki/…, docs/reports/…) добавляются к списку как есть.
wroot=$(git -C docs/wiki rev-parse --show-toplevel 2>/dev/null || true)
if [ -n "$wroot" ] && [ "$wroot" != "$(git rev-parse --show-toplevel 2>/dev/null)" ]; then
  changed="$changed"$'\n'$({
    git -C "$wroot" -c core.quotepath=off diff --name-only HEAD
    git -C "$wroot" -c core.quotepath=off ls-files --others --exclude-standard
  } 2>/dev/null)
  wbase=$(cat "$state/claude-wiki-whead-$sid" 2>/dev/null || true)
  if [ -n "$wbase" ] && git -C "$wroot" cat-file -e "$wbase^{commit}" 2>/dev/null; then
    changed="$changed"$'\n'$(git -C "$wroot" -c core.quotepath=off diff --name-only "$wbase" HEAD 2>/dev/null || true)
  fi
fi
[ -z "${changed//[[:space:]]/}" ] && exit 0

code=$(printf '%s\n' "$changed" | grep -E -- "$code_re" | sort -u)
# отчёты — первоисточники, выводы которых переносятся в вики; handoff нужен только следующей сессии
reports=$(printf '%s\n' "$changed" | grep -E '^docs/reports/' | grep -v -- '-handoff-' | sort -u)
[ -z "$code$reports" ] && exit 0

wiki=$(printf '%s\n' "$changed" | grep -E '^docs/wiki/' | sort -u)
[ -n "$wiki" ] && exit 0              # вики тронута — всё в порядке

touch "$sentinel"
listing() { printf '%s\n' "$1" | head -8 | sed 's/^/  - /'; }

reason=""
if [ -n "$code" ]; then
  reason="За сессию менялся код, а docs/wiki — нет:
$(listing "$code")

Правило из AGENTS.md: обнови страницу(ы) вики для затронутой подсистемы — не создавай новый датированный документ. Если менялся порог, поправь docs/wiki/constants.md; если что-то стало (не)подтверждено — docs/wiki/open-questions.md.

"
fi
if [ -n "$reports" ]; then
  reason="${reason}За сессию появились отчёты, а docs/wiki — нет:
$(listing "$reports")

Правило из AGENTS.md: перенеси выводы отчёта на страницы вики, которых он касается, непроверенное — в docs/wiki/open-questions.md, в log.md — запись docs со ссылкой на отчёт. Сам отчёт не правь.

"
fi

jq -n --arg r "${reason}Если обновление вики в этот раз не нужно (тривиальная правка, эксперимент, откат) — просто скажи это одной строкой и завершай. Повторно этот хук за сессию не сработает." \
  '{decision:"block",reason:$r}'
