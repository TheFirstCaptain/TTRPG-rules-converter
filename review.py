#!/usr/bin/env python3
"""Resume Phase 1 from the durable checklist without relying on chat history."""

import argparse
from hashlib import sha256
from pathlib import Path
import re
from itertools import groupby
import subprocess
import tempfile

from export_obsidian import ROOT, SOURCE_BOOKS, PAGE, FENCE
from progress_state import checkpoint, validated_markdown_files


def only(paths, label):
    paths = list(paths)
    if len(paths) != 1:
        raise ValueError(f"Expected exactly one {label}")
    return paths[0]


def sections(path):
    text = path.read_text()
    starts = list(re.finditer(PAGE.pattern, text, re.M))
    ends = [match.start() for match in starts[1:]] + [len(text)]
    return {int(match[1]): text[match.end():end].strip()
            for match, end in zip(starts, ends)}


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
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                                         delete=False) as handle:
            handle.write(updated)
        Path(handle.name).replace(path)


def run(args):
    folder = (SOURCE_BOOKS / args.project).resolve()
    if not folder.is_relative_to(SOURCE_BOOKS) or folder == SOURCE_BOOKS:
        raise ValueError("Use a project folder under source-books")
    pdf = only((p for p in folder.iterdir() if p.is_file() and p.suffix.lower() == ".pdf"), "source PDF")
    report = only(folder.glob("*_Validation_Report.md"), "validation report")
    checklist = only(folder.glob("*_Validation_Checklist.md"), "validation checklist")
    draft = only((*folder.glob("*_Draft.md"), *validated_markdown_files(folder)), "consolidated Markdown")
    intake = report.read_text()
    fingerprint = re.search(r"SHA-256:\s*`([a-fA-F0-9]{64})`", intake)
    with pdf.open("rb") as source:
        digest = sha256()
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    if not fingerprint or fingerprint[1].lower() != digest.hexdigest():
        raise ValueError("Source PDF SHA-256 differs from the intake record or the record is missing")

    swift = ["swift", *args.swift_option, str(ROOT / "convert.swift")]
    if args.action == "check":
        subprocess.run([*swift, "check", str(folder)], check=True)
    pages = sections(draft)
    rows = checklist_rows(checklist)
    if not rows or list(rows) != list(pages) or list(rows) != list(range(1, len(rows) + 1)):
        raise ValueError("Markdown anchors and checklist rows must match in physical page order")

    pending = {}
    for page, row in rows.items():
        triage = row.get("Triage", "")
        notes = list(row.values())[-1]
        triaged = triage.casefold() in {"text", "mixed", "scanned", "illustration-only", "blank"}
        if not triage:
            triaged = bool(re.search(r"\btriage\b", notes, re.I))
        if not triaged or row.get("Visual review", "").casefold() != "whole page":
            pending[page] = ("Triage and compare. " if not triaged else "Compare outstanding features. ") + notes

    if args.action == "check":
        if pending:
            raise ValueError(f"{len(pending)} pages still need visual review")
        check_markdown(draft)
        return

    summary = f"{len(rows) - len(pending)} of {len(rows)} pages have triage and whole-page review."
    if pending:
        selected = list(pending)[:args.batch_size]
        summary += "\n\nNext review items\n\n" + "\n".join(
            f"- Physical {page}. {pending[page]}" for page in selected
        )
    else:
        summary += (" The conversion is already named Validated." if draft.stem.endswith("_Validated")
                    else " Ready for independent final validation.")
    update_progress(folder / "Progress.md", summary)
    print(summary, flush=True)
    if args.action == "next":
        checkpoint(folder)
    if args.action == "next" and pending:
        archive = only((folder / "source").glob("*_Initial_Extract.md"), "initial extraction")
        extracted = sections(archive)
        packet = Path(tempfile.mkdtemp(prefix="conversion-review-"))
        for _, group in groupby(enumerate(selected), key=lambda item: item[1] - item[0]):
            consecutive = [page for _, page in group]
            subprocess.run([*swift, "render", str(folder), str(consecutive[0]),
                            str(consecutive[-1]), str(packet)],
                           check=True, stdout=subprocess.DEVNULL)
        for page in selected:
            (packet / f"page-{page}.md").write_text(
                f"# Physical page {page}\n\n{pending[page]}\n\n"
                f"![PDF render](page-{page}.png)\n\n"
                f"## Current conversion\n\n{pages[page]}\n\n"
                f"## Initial extraction\n\n{extracted.get(page, '')}\n"
            )
        print(f"Review packet: {packet}")
        print(f"Discrepancy report: {report}")


def check_markdown(path):
    text = path.read_text()
    lines = text.splitlines()
    visible = []
    fence = None
    for line in lines:
        marker = FENCE.match(line)
        if fence:
            if marker and marker[1].startswith(fence) and not marker[2].strip():
                fence = None
        elif marker:
            fence = marker[1]
        else:
            visible.append(line)
    if fence:
        raise ValueError("Unclosed Markdown fence")
    source = "\n".join(visible)
    if re.search(r"No text returned by extraction\.|\[(?:TODO|TBD|unreadable)\]|\ufffd", source, re.I):
        raise ValueError("Possible unresolved extraction placeholder")
    print("Balanced Markdown fences and no known extraction placeholders.")
    from review_render import check_rendered_markdown
    check_rendered_markdown(text)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("status", "next", "check"))
    parser.add_argument("project")
    parser.add_argument("--batch-size", type=int, default=16)
    parser.add_argument("--swift-option", action="append", default=[],
                        help="Forward a Swift driver argument. Use --swift-option=VALUE.")
    args = parser.parse_args()
    if args.batch_size < 1:
        parser.error("--batch-size must be positive")
    try:
        run(args)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
