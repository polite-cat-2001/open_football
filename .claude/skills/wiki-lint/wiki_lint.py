#!/usr/bin/env python3
"""Механика wiki-lint: всё, что проверяется без чтения страниц.

Запуск: python3 .claude/skills/wiki-lint/wiki_lint.py [корень репозитория]
Без аргумента корень — репозиторий git текущего каталога. Нужны только python3 и git.

Печатает два раздела. «Ошибки» — вики точно сломана, чинится сразу. «Сигналы» — повод прочитать
страницу, а не факт: сигнал становится находкой, только когда агент подтвердил его цитатой.
Скрипт принадлежит плагину и перезаписывается при обновлении контура.
"""

import fnmatch
import re
import subprocess
import sys
from pathlib import Path

WIKI = Path("docs") / "wiki"
REPORTS = Path("docs") / "reports"
CONF = Path(".claude") / "wiki-hooks.conf"
LIMIT = 10  # строк на вид находки: длинный список никто не дочитает

LINK_RE = re.compile(r"\[\[([^\]]+)\]\]")
TICK_RE = re.compile(r"`([^`\n]+)`")
LINE_SUFFIX_RE = re.compile(r":\d+(?:[-–]\d+)?$")
PATH_CHARS_RE = re.compile(r"^[\w.@+~-]+(?:/[\w.@+~-]+)*/?$")
EXT_RE = re.compile(r"\.[A-Za-z0-9]{1,8}$")
COMMENT_RE = re.compile(r"<!--.*?-->", re.S)
TERM_RE = re.compile(r"^\*\*(.+?)\*\*:")


def git(root, *args):
    """stdout команды git; пустая строка, если git недоступен или команда не удалась."""
    try:
        result = subprocess.run(
            ["git", "-c", "core.quotepath=off", *args],
            cwd=root, capture_output=True, text=True, encoding="utf-8", errors="replace",
        )
    except OSError:
        return ""
    return result.stdout if result.returncode == 0 else ""


def read(path):
    return path.read_text(encoding="utf-8", errors="replace")


def link_target(raw):
    """[[страница|подпись]] и [[страница#раздел]] ссылаются на страницу."""
    return raw.split("|")[0].split("#")[0].strip()


def prose_lines(text):
    """(номер строки, строка) вне блоков кода ``` и без кода в обратных кавычках."""
    fenced = False
    for number, line in enumerate(text.splitlines(), 1):
        if line.lstrip().startswith("```"):
            fenced = not fenced
            continue
        if not fenced:
            yield number, TICK_RE.sub(" ", line)


# ── Ссылки и индекс ─────────────────────────────────────────────────────────────


def check_links(pages):
    linked, broken = set(), {}
    for name, text in pages.items():
        for raw in LINK_RE.findall(text):
            target = link_target(raw)
            linked.add(target)
            if target not in pages:
                broken.setdefault(target, []).append(name)
    broken_lines = [f"[[{t}]] ← {', '.join(sorted(set(src)))}" for t, src in sorted(broken.items())]
    orphans = sorted(set(pages) - linked - {"index"})
    index = {link_target(raw) for raw in LINK_RE.findall(pages.get("index", ""))}
    missing = sorted(set(pages) - index - {"index"})
    return broken_lines, orphans, missing


# ── Пути в тексте страниц ───────────────────────────────────────────────────────


def path_candidates(pages):
    """(страница, строка, путь) для кода в обратных кавычках, похожего на путь в репозитории."""
    for name, text in sorted(pages.items()):
        for number, line in enumerate(text.splitlines(), 1):
            for token in TICK_RE.findall(line):
                token = LINE_SUFFIX_RE.sub("", token.strip())
                if token.startswith("./"):
                    token = token[2:]
                if "://" in token or token.startswith(("/", "~")) or not PATH_CHARS_RE.match(token):
                    continue
                if "/" in token or EXT_RE.search(token):
                    yield name, number, token


def known_paths(root):
    """Все файлы, которые когда-либо были в истории HEAD, и их каталоги."""
    files = {p for p in git(root, "log", "--format=", "--name-only", "--no-renames", "HEAD").splitlines() if p}
    dirs = set()
    for path in files:
        parts = path.split("/")[:-1]
        for i in range(1, len(parts) + 1):
            dirs.add("/".join(parts[:i]))
    return files | dirs


def renames(root):
    """Старый путь → новый по истории HEAD; от свежих переименований к старым."""
    mapping = {}
    out = git(root, "log", "-M", "--diff-filter=R", "--name-status", "--format=", "HEAD")
    for line in out.splitlines():
        parts = line.split("\t")
        if len(parts) == 3 and parts[0].startswith("R"):
            mapping.setdefault(parts[1], parts[2])
    return mapping


def check_paths(root, pages):
    missing = [(n, no, p) for n, no, p in path_candidates(pages) if not (root / p).exists()]
    if not missing:
        return []
    known = known_paths(root)
    gone = [(n, no, p) for n, no, p in missing if p.rstrip("/") in known]  # пример или план — не находка
    moved = renames(root) if gone else {}
    lines = []
    for name, number, path in gone:
        target, seen = path.rstrip("/"), set()
        while target in moved and target not in seen:  # цепочка переименований
            seen.add(target)
            target = moved[target]
        hint = f" → теперь {target}" if target != path.rstrip("/") and (root / target).exists() else ""
        lines.append(f"{name}.md:{number} `{path}`{hint}")
    return lines


# ── Настройка хуков ─────────────────────────────────────────────────────────────


def conf_rules(root):
    """(номер строки, glob, [страницы]) из строк карты настройки хуков."""
    conf = root / CONF
    if not conf.is_file():
        return []
    rules = []
    for number, line in enumerate(read(conf).splitlines(), 1):
        line = line.rstrip("\r").strip()
        if not line or line.startswith("#") or line.startswith("code_re=") or "\t" not in line:
            continue
        glob, rest = line.split("\t", 1)
        rules.append((number, glob.strip(), rest.split()))
    return rules


def matches(glob, path):
    """Как у хука подсказки: glob без / — по имени файла, с / — по пути, * захватывает и /."""
    subject = path if "/" in glob else path.rsplit("/", 1)[-1]
    return fnmatch.fnmatchcase(subject, glob)


def check_conf(pages, rules, tracked):
    lines = []
    for number, glob, names in rules:
        for name in names:
            if name not in pages:
                lines.append(f"строка {number}: страницы {name} нет в docs/wiki/")
        if tracked and not any(matches(glob, path) for path in tracked):
            lines.append(f"строка {number}: под шаблон {glob} не подходит ни один файл")
    return lines


# ── Сигналы ─────────────────────────────────────────────────────────────────────


def separate_wiki_root(root):
    """Корень отдельного репозитория git с вики (скрытый контур) или None, если вики в проекте.

    В скрытом контуре docs/wiki — символическая ссылка в другой репозиторий с той же раскладкой.
    """
    top = git(root / WIKI, "rev-parse", "--show-toplevel").strip()
    if not top or Path(top).resolve() == Path(git(root, "rev-parse", "--show-toplevel").strip() or root).resolve():
        return None
    return Path(top)


def check_stale(root, pages, rules):
    """Страницы, после последнего коммита которых менялись файлы под их шаблонами."""
    globs = {}
    for _, glob, names in rules:
        for name in names:
            globs.setdefault(name, []).append(glob)
    found = []
    wiki_root = separate_wiki_root(root)
    for name in sorted(globs):
        if name not in pages:
            continue
        page = (WIKI / f"{name}.md").as_posix()
        if wiki_root:
            # вики в другом репозитории: коммиты проекта отсчитываются от даты правки страницы
            when = git(wiki_root, "log", "-1", "--format=%cI", "--", page).strip()
            since = [f"--since={when}", "HEAD"]
        else:
            when = git(root, "log", "-1", "--format=%H", "--", page).strip()
            since = [f"{when}..HEAD"]
        if not when:
            continue  # страница ещё не в истории
        commits, files, current = [], set(), None
        # заголовок коммита помечен \x01: имя файла может начинаться с любого печатного символа
        out = git(root, "log", "--format=%x01%h %s", "--name-only", *since)
        for line in out.splitlines():
            if line.startswith("\x01"):
                current = line[1:]
            elif line and not line.startswith(WIKI.as_posix() + "/") and any(matches(g, line) for g in globs[name]):
                files.add(line)
                if not commits or commits[-1] != current:
                    commits.append(current)
        if commits:
            shown = ", ".join(sorted(files)[:3]) + (f" и ещё {len(files) - 3}" if len(files) > 3 else "")
            found.append((len(commits), f"{name}.md ← коммитов после правки страницы: {len(commits)}, "
                                        f"последний {commits[0]}; файлы: {shown}"))
    return [line for _, line in sorted(found, key=lambda item: -item[0])]


def check_reports(root, pages):
    """Отчёты, на которые не ссылаются ни log.md, ни вики. Handoff не считается."""
    reports = root / REPORTS
    if not reports.is_dir():
        return []
    log = root / "log.md"
    corpus = "\n".join(pages.values()) + (read(log) if log.is_file() else "")
    lines = []
    for path in sorted(reports.rglob("*")):
        if not path.is_file() or path.name.startswith(".") or "-handoff-" in path.name:
            continue
        if path.stem not in corpus:
            lines.append(path.relative_to(root).as_posix())
    return lines


def avoided_words(glossary):
    """(слово, термин) из строк `_Avoid_:` глоссария; пример в HTML-комментарии не считается."""
    words, term = [], None
    for line in COMMENT_RE.sub("", glossary).splitlines():
        found = TERM_RE.match(line.strip())
        if found:
            term = found.group(1).strip()
        elif line.strip().startswith("_Avoid_:") and term:
            for word in re.split(r"[,;]", line.strip()[len("_Avoid_:"):]):
                word = word.strip().rstrip(".").strip()
                if word and not word.startswith("<"):
                    words.append((word, term))
    return words


def check_synonyms(pages):
    words = avoided_words(pages.get("glossary", ""))
    if not words:
        return []
    patterns = [(re.compile(rf"(?<![\w-]){re.escape(w)}(?![\w-])", re.I), w, t) for w, t in words]
    lines = []
    for name, text in sorted(pages.items()):
        if name == "glossary":
            continue
        for number, line in prose_lines(text):
            for pattern, word, term in patterns:
                if pattern.search(line):
                    lines.append(f"{name}.md:{number} «{word}» — в глоссарии это «{term}»")
    return lines


# ── Отчёт ───────────────────────────────────────────────────────────────────────


def section(title, lines):
    if not lines:
        return [f"  {title}: нет"]
    out = [f"  {title}:"] + [f"    - {line}" for line in lines[:LIMIT]]
    if len(lines) > LIMIT:
        out.append(f"    … и ещё {len(lines) - LIMIT}")
    return out


def main(argv):
    if len(argv) > 1:
        root = Path(argv[1]).resolve()
    else:
        top = git(Path.cwd(), "rev-parse", "--show-toplevel").strip()
        root = Path(top) if top else Path.cwd()
    wiki = root / WIKI
    if not wiki.is_dir():
        print(f"нет {WIKI.as_posix()}/ в {root}: проверять нечего")
        return 0
    pages = {p.stem: read(p) for p in sorted(wiki.glob("*.md"))}
    in_git = bool(git(root, "rev-parse", "--verify", "-q", "HEAD").strip())
    tracked = git(root, "ls-files").splitlines() if in_git else []
    rules = conf_rules(root)
    broken, orphans, missing = check_links(pages)

    out = [f"страниц: {len(pages)}", "", "Ошибки — чинить сразу:"]
    out += section("битые ссылки", broken)
    out += section("сироты (никто не ссылается)", orphans)
    out += section("нет в index.md", missing)
    out += section("пути, которых больше нет", check_paths(root, pages) if in_git else [])
    out += section("настройка хуков .claude/wiki-hooks.conf", check_conf(pages, rules, tracked))
    out += ["", "Сигналы — прочитать страницу и решить:"]
    out += section("возможно, устарели", check_stale(root, pages, rules) if in_git else [])
    out += section("отчёты без ссылки из log.md и вики", check_reports(root, pages))
    out += section("синонимы из _Avoid_ глоссария", check_synonyms(pages))
    if not in_git:
        out += ["", "не репозиторий git или нет коммитов: проверки по истории пропущены"]
    print("\n".join(out))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
