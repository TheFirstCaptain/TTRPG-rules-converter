#!/usr/bin/env python3
"""Durable progress and cooperative run controls shared by the dashboard and workers."""
import argparse
import fcntl
import json
from pathlib import Path
import tempfile
import time

ROOT = Path(__file__).resolve().parent
BOOKS = ROOT / "source-books"


def project_path(name):
    project = (BOOKS / name).resolve()
    if not project.is_relative_to(BOOKS) or project == BOOKS or not project.is_dir():
        raise ValueError("Choose a project under source-books")
    return project


def read_state(project, filename, default):
    path = project / filename
    return json.loads(path.read_text()) if path.exists() else default


def save_state(project, filename, value):
    with tempfile.NamedTemporaryFile(mode="w", dir=project, delete=False) as handle:
        json.dump(value, handle)
    Path(handle.name).replace(project / filename)


def control(project):
    return read_state(project, ".conversion-control.json", "run")


def managed_worker_active(project):
    lock = project / ".app-worker.lock"
    if not lock.exists():
        return False
    with lock.open("r") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
        return False


def checkpoint(project, wait=False):
    while (control(project) == "pause" and wait
           and not managed_worker_active(project)):
        time.sleep(0.5)
    if control(project) != "run":
        raise InterruptedError(f"Conversion {control(project)} requested. Saved work is preserved.")


def export_progress(project, step, done=0, total=0):
    save_state(project, ".export-progress.json", dict(step=step, done=done, total=total))


def snapshot(project):
    from contradictions import items
    from review import checklist_rows, sections
    from export_obsidian import MANIFEST
    checklists = list(project.glob("*_Validation_Checklist.md"))
    rows = checklist_rows(checklists[0]) if len(checklists) == 1 else {}
    drafts = list(project.glob("*_Draft.md"))
    validated = list(project.glob("*_Validated.md"))
    pages = len(rows)
    anchored = len(sections((validated or drafts)[0])) if validated or drafts else 0
    triaged = sum(row.get("Triage", "").casefold() in
                  {"text", "mixed", "scanned", "illustration-only", "blank"}
                  or ("Triage" not in row and "triage" in list(row.values())[-1].lower())
                  for row in rows.values())
    reviewed = sum(row.get("Visual review", "").casefold() == "whole page"
                   for row in rows.values())
    manifest = project / "obsidian" / MANIFEST
    assets = json.loads(manifest.read_text()) if manifest.exists() else {}
    config = read_state(project, "obsidian-export.json", {})
    tracker = project / "Progress.md"
    state = dict(project=str(project.relative_to(BOOKS)), total=pages, anchored=anchored,
                triaged=triaged, reviewed=reviewed, validated=bool(validated),
                control=control(project), selected=len(config.get("assets", [])),
                images=sum(path.startswith("assets/") for path in assets),
                notes=sum(path.endswith(".md") for path in assets),
                export=read_state(project, ".export-progress.json", {}),
                appRun=read_state(project, ".app-run.json", {}),
                workerActive=managed_worker_active(project),
                contradictions=items(project),
                tracker=tracker.read_text() if tracker.exists() else "",
                nextPages=[page for page, row in rows.items()
                           if row.get("Visual review", "").casefold() != "whole page"][:8])
    from phase_steps import phase_steps
    state["steps"] = phase_steps(state)
    return state


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["projects", "snapshot", "pause", "run", "stop", "checkpoint", "decide"])
    parser.add_argument("project", nargs="?")
    parser.add_argument("identifier", nargs="?")
    parser.add_argument("ruling", nargs="?")
    args = parser.parse_args()
    if args.action == "projects":
        print(json.dumps(sorted({str(p.parent.relative_to(BOOKS)) for p in BOOKS.rglob("*")
                                if p.is_file() and p.suffix.lower() == ".pdf"
                                and p.parent != BOOKS and "obsidian" not in p.parts})))
        return
    project = project_path(args.project)
    if args.action == "snapshot":
        print(json.dumps(snapshot(project)))
    elif args.action == "decide":
        from contradictions import decide
        if args.identifier is None or args.ruling is None:
            parser.error("decide requires an identifier and ruling")
        decide(project, args.identifier, args.ruling)
    elif args.action == "checkpoint":
        checkpoint(project)
    else:
        save_state(project, ".conversion-control.json", args.action)


if __name__ == "__main__":
    main()
