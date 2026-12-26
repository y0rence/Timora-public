"""
Страница https://mytimora.ru/developers — условия и справочник открытого API (developer_docs.md).

Документ один — Markdown рядом с кодом; сервер превращает его в HTML сам (простое подмножество: заголовки,
абзацы, списки, таблицы, блоки кода, `код`, **жирный**, ссылки). Текст наш, но всё равно экранируется.
"""

from __future__ import annotations

import html
import re
from pathlib import Path

SOURCE = Path(__file__).resolve().parent / "developer_docs.md"
_CACHE: dict[str, tuple[float, str]] = {}

_LINK = re.compile(r"\[([^\]]+)\]\((https?://[^)\s]+)\)")
_BARE = re.compile(r"(?<![\"=>/])(https://[A-Za-z0-9./_\-?=&%#]+[A-Za-z0-9/_\-])")


def _inline(text: str) -> str:
    parts = re.split(r"(`[^`]+`)", text)
    out = []
    for part in parts:
        if part.startswith("`") and part.endswith("`") and len(part) > 1:
            out.append(f"<code>{html.escape(part[1:-1])}</code>")
            continue
        chunk = html.escape(part, quote=False)
        chunk = _LINK.sub(lambda m: f'<a href="{html.escape(m.group(2))}">{m.group(1)}</a>', chunk)
        chunk = _BARE.sub(lambda m: f'<a href="{m.group(1)}">{m.group(1)}</a>', chunk)
        chunk = re.sub(r"\*\*([^*]+)\*\*", r"<b>\1</b>", chunk)
        out.append(chunk)
    return "".join(out)


def render(markdown: str) -> str:
    lines = markdown.splitlines()
    out: list[str] = []
    i = 0
    while i < len(lines):
        line = lines[i]
        if line.startswith("```"):
            code = []
            i += 1
            while i < len(lines) and not lines[i].startswith("```"):
                code.append(lines[i])
                i += 1
            out.append(f"<pre><code>{html.escape(chr(10).join(code))}</code></pre>")
            i += 1
            continue
        heading = re.match(r"^(#{1,3}) (.+)$", line)
        if heading:
            level = len(heading.group(1))
            out.append(f"<h{level}>{_inline(heading.group(2))}</h{level}>")
            i += 1
            continue
        if line.startswith("|"):
            rows = []
            while i < len(lines) and lines[i].startswith("|"):
                cells = [cell.strip() for cell in lines[i].strip().strip("|").split("|")]
                if not all(re.fullmatch(r":?-{3,}:?", cell) for cell in cells):
                    rows.append(cells)
                i += 1
            head, body = rows[0], rows[1:]
            out.append("<div class=\"table\"><table><thead><tr>" + "".join(f"<th>{_inline(c)}</th>" for c in head)
                       + "</tr></thead><tbody>" + "".join("<tr>" + "".join(f"<td>{_inline(c)}</td>" for c in row)
                                                           + "</tr>" for row in body) + "</tbody></table></div>")
            continue
        bullet = re.match(r"^(- |\d+\. )(.*)$", line)
        if bullet:
            ordered = bullet.group(1) != "- "
            items = []
            while i < len(lines):
                match = re.match(r"^(- |\d+\. )(.*)$", lines[i])
                if match and (match.group(1) != "- ") == ordered:
                    items.append(match.group(2))
                elif lines[i].startswith("   ") and items and lines[i].strip():
                    items[-1] += " " + lines[i].strip()
                else:
                    break
                i += 1
            tag = "ol" if ordered else "ul"
            out.append(f"<{tag}>" + "".join(f"<li>{_inline(item)}</li>" for item in items) + f"</{tag}>")
            continue
        if not line.strip():
            i += 1
            continue
        paragraph = [line.strip()]
        i += 1
        while i < len(lines) and lines[i].strip() and not re.match(r"^(#{1,3} |```|\||- |\d+\. )", lines[i]):
            paragraph.append(lines[i].strip())
            i += 1
        out.append(f"<p>{_inline(' '.join(paragraph))}</p>")
    return "\n".join(out)


PAGE = """<!doctype html>
<html lang="ru">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>Timora — открытое API</title>
<meta name="description" content="Открытое API Timora: условия для проектов, «Войти через Timora» и справочник.">
<style>
:root { --bg:#F6F6F7; --surface:#FFFFFF; --muted:#F2F2F3; --ink:#141414; --ink2:#6F6F75; --border:#E2E2E4; color-scheme: light dark; }
@media (prefers-color-scheme: dark) { :root { --bg:#101012; --surface:#17171A; --muted:#212127; --ink:#F2F2F4; --ink2:#9A9AA2; --border:#2B2B32; } }
html { -webkit-text-size-adjust: 100%; }
body { margin:0; background:var(--bg); color:var(--ink); font:15px/1.55 -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", Roboto, sans-serif; }
main { max-width:760px; margin:0 auto; padding:max(20px, env(safe-area-inset-top)) 16px calc(36px + env(safe-area-inset-bottom)); }
a { color:inherit; text-underline-offset:2px; }
h1 { font-size:30px; letter-spacing:-.6px; line-height:1.15; margin:18px 0 8px; }
h2 { font-size:21px; letter-spacing:-.3px; margin:34px 0 10px; }
h3 { font-size:16.5px; margin:22px 0 6px; }
p, li { color:var(--ink); }
ul, ol { padding-left:22px; } li { margin:5px 0; }
code { font:13px/1.5 ui-monospace, SFMono-Regular, Menlo, monospace; background:var(--muted); border-radius:6px; padding:1px 5px; word-break:break-word; }
pre { background:var(--surface); border:1px solid var(--border); border-radius:14px; padding:14px; overflow-x:auto; }
pre code { background:none; padding:0; }
.table { overflow-x:auto; border:1px solid var(--border); border-radius:14px; background:var(--surface); margin:10px 0; }
table { border-collapse:collapse; width:100%; min-width:560px; font-size:14px; }
td code, th code { white-space:nowrap; word-break:normal; }
th, td { text-align:left; vertical-align:top; padding:9px 12px; border-bottom:1px solid var(--border); }
tr:last-child td { border-bottom:0; } th { color:var(--ink2); font-weight:600; }
.top { display:flex; align-items:center; gap:7px; font-weight:700; font-size:17px; text-decoration:none; }
.top svg { width:21px; height:21px; }
</style>
</head>
<body><main>
<a class="top" href="https://mytimora.ru/"><svg viewBox="0 0 64 64" aria-hidden="true"><rect x="12" y="16" width="40" height="36" rx="9" fill="none" stroke="currentColor" stroke-width="5"/><path d="M22 10v10M42 10v10M24 34l6 6 11-12" fill="none" stroke="currentColor" stroke-width="5" stroke-linecap="round" stroke-linejoin="round"/></svg>Timora</a>
{body}
</main></body>
</html>
"""


def page() -> str:
    """Готовая страница; пересобирается, только когда меняется developer_docs.md."""
    stamp = SOURCE.stat().st_mtime
    cached = _CACHE.get("page")
    if cached and cached[0] == stamp:
        return cached[1]
    result = PAGE.replace("{body}", render(SOURCE.read_text(encoding="utf-8")))
    _CACHE["page"] = (stamp, result)
    return result
