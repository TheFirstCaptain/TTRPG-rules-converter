"""Resume Phase 1 from the durable review queue."""

import argparse
import re
from itertools import groupby
from pathlib import Path
import subprocess
import tempfile

from .project import ROOT, project_path, only, consolidated_markdown, digest
from .checklist import checklist_rows, sections, update_progress, pending_pages
from .markdown import check_markdown
from .state import checkpoint

def run(args):
    folder = project_path(args.project)
    pdf = only((p for p in folder.iterdir() if p.is_file() and p.suffix.lower() == ".pdf"), "source PDF")
    report = only(folder.glob("*_Validation_Report.md"), "validation report")
    checklist = only(folder.glob("*_Validation_Checklist.md"), "validation checklist")
    draft = consolidated_markdown(folder)
    intake = report.read_text()
    fingerprint = re.search(r"SHA-256:\s*`([a-fA-F0-9]{64})`", intake)
    if not fingerprint or fingerprint[1].lower() != digest(pdf):
        raise ValueError("Source PDF SHA-256 differs from the intake record or the record is missing")

    swift = ["swift", *args.swift_option, str(ROOT / "convert.swift")]
    if args.action == "check":
        subprocess.run([*swift, "check", str(folder)], check=True)
    pages = sections(draft)
    rows = checklist_rows(checklist)
    if not rows or list(rows) != list(pages) or list(rows) != list(range(1, len(rows) + 1)):
        raise ValueError("Markdown anchors and checklist rows must match in physical page order")

    pending = pending_pages(rows)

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
