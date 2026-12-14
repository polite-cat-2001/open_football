#!/usr/bin/env bash
# SessionStart: впрыскивает компактное оглавление вики + запоминает HEAD сессии.
# Оглавление генерируется из docs/wiki/index.md, поэтому не устаревает.
set -uo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
idx="$root/docs/wiki/index.md"
[ -f "$idx" ] || exit 0

# запомнить HEAD на старте сессии — Stop-хук сравнит с ним, чтобы увидеть
# коммиты, сделанные за сессию (а не только незакоммиченные правки)
# (состояние сессии — в $TMPDIR, как и у Stop-хука)
state="${TMPDIR:-/tmp}"
state="${state%/}"
input=$(cat)
sid=$(printf '%s' "$input" | jq -r '.session_id // "default"' 2>/dev/null) || sid="default"
sid=${sid//[^A-Za-z0-9._-]/_}         # id сессии идёт в имя файла
start=$(printf '%s' "$input" | jq -r '.source // "startup"' 2>/dev/null) || start="startup"
head_file="$state/claude-wiki-head-$sid"
# resume и compact продолжают ту же сессию: HEAD и флажок Stop-хука остаются со старта, иначе
# Stop не увидит коммитов до сжатия контекста и вернёт агента второй раз
case "$start" in
  startup|clear) fresh=1 ;;
  *) if [ -f "$head_file" ]; then fresh=0; else fresh=1; fi ;;
esac
if [ "$fresh" = 1 ]; then
  git -C "$root" rev-parse HEAD > "$head_file" 2>/dev/null || true
  rm -f "$state/claude-wiki-stopped-$sid" "$state/claude-wiki-whead-$sid" 2>/dev/null || true
  # вики в отдельном репозитории git (скрытый контур): его HEAD запоминается так же
  wroot=$(git -C "$root/docs/wiki" rev-parse --show-toplevel 2>/dev/null || true)
  if [ -n "$wroot" ] && [ "$wroot" != "$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)" ]; then
    git -C "$wroot" rev-parse HEAD > "$state/claude-wiki-whead-$sid" 2>/dev/null || true
  fi
fi

toc=$(python3 - "$idx" <<'PY'
import re, sys
rows = []
for line in open(sys.argv[1], encoding='utf-8'):
    m = re.match(r'^\|\s*\[\[([^\]]+)\]\]\s*\|\s*(.+?)\s*\|\s*$', line)
    if m:
        rows.append(f"  {m.group(1)}.md — {m.group(2)}")
print("\n".join(rows))
PY
) || exit 0

[ -z "$toc" ] && exit 0

msg="Вики проекта (docs/wiki/, живое состояние — читать вместо вывода из кода/прозы). Начиная задачу, найди здесь страницы затронутой подсистемы и прочитай их до кода:
$toc
Каталог: docs/wiki/index.md · Датированные первоисточники (не редактировать): docs/reports/"

jq -n --arg c "$msg" \
  '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:$c},suppressOutput:true}'
