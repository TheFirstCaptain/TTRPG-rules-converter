"""Page review queue and durable checkpoint handling."""

import re
from .markdown import parse_source
from .project import ROOT
from .state import save_text

def sections(path):
    lines, pages, _, _ = parse_source(path.read_text())
    starts = list(pages.values())
    ends = starts[1:] + [len(lines)]
    return {page: "\n".join(lines[start + 1:end]).strip()
            for (page, start), end in zip(pages.items(), ends)}


def checklist_rows(path):
    columns = None
    rows = {}
    for line in path.read_text().splitlines():
        if not line.startswith("|"):
            continue
        cells = [cell.strip() for cell in re.split(r"(?<!\\)\|", line)[1:-1]]
        if not cells:
            continue
        if cells[0] == "PDF page":
            columns = cells
        elif cells[0].isdigit():
            if columns is None or len(cells) != len(columns) or int(cells[0]) in rows:
                raise ValueError(f"Malformed or duplicate checklist row: {line}")
            rows[int(cells[0])] = dict(zip(columns, cells))
    return rows


PAGE_TYPES = {"text", "mixed", "scanned", "illustration-only", "blank"}


def has_triage(row):
    triage = row.get("Triage", "")
    if triage:
        return triage.casefold() in PAGE_TYPES
    return bool(re.search(r"\btriage\b", list(row.values())[-1], re.I))


def whole_page_review(row):
    return row.get("Visual review", "").casefold() == "whole page"


def pending_pages(rows):
    return {
        page: ("Triage and compare. " if not has_triage(row) else "Compare outstanding features. ")
        + list(row.values())[-1]
        for page, row in rows.items()
        if not has_triage(row) or not whole_page_review(row)
    }


def update_progress(path, summary):
    start = "<!-- review checkpoint -->"
    end = "<!-- end review checkpoint -->"
    text = path.read_text() if path.exists() else (ROOT / "templates/Progress.md").read_text()
    block = f"{start}\n\n## Review queue checkpoint\n\n{summary}\n\n{end}"
    if start in text:
        first = text.index(start)
        last = text.index(end, first) + len(end)
        updated = text[:first] + block + text[last:]
    else:
        updated = text.rstrip() + "\n\n" + block + "\n"
    if updated != text:
        save_text(path, updated)


