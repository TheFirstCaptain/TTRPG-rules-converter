#!/usr/bin/env python3
"""Durable progress and cooperative run controls shared by the dashboard and workers."""
import argparse
from datetime import date
from hashlib import sha256
import fcntl
import json
import os
import re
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


def markdown_output(project):
    return project / "output" / "markdown-conversion"


def vault_output(project):
    return project / "output" / "obsidian-conversion"


def validated_markdown_files(project):
    return list(markdown_output(project).glob("*_Validated.md"))


def project_names():
    projects = []
    for directory, subdirectories, filenames in os.walk(BOOKS):
        folder = Path(directory)
        if folder == BOOKS:
            continue
        if any(Path(name).suffix.lower() == ".pdf" and (folder / name).is_file()
               for name in filenames):
            projects.append(str(folder.relative_to(BOOKS)))
            # Output and extraction folders belong to this project, even if they contain PDFs.
            subdirectories[:] = [name for name in subdirectories
                                 if name not in {"output", "obsidian", "source"}]
    return sorted(projects)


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
    validated = validated_markdown_files(project)
    pages = len(rows)
    anchored = len(sections((validated or drafts)[0])) if validated or drafts else 0
    triaged = sum(row.get("Triage", "").casefold() in
                  {"text", "mixed", "scanned", "illustration-only", "blank"}
                  or ("Triage" not in row and "triage" in list(row.values())[-1].lower())
                  for row in rows.values())
    reviewed = sum(row.get("Visual review", "").casefold() == "whole page"
                   for row in rows.values())
    manifest = vault_output(project) / MANIFEST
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


def save_text(path, text):
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                                     delete=False) as handle:
        handle.write(text)
    Path(handle.name).replace(path)


def complete_obsidian_review(project):
    from export_obsidian import MANIFEST, digest
    from review import only

    with (project / ".app-worker.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("Wait for the active worker to finish before recording your review.")
        state = snapshot(project)
        steps = state["steps"]["vault"]
        if not all(step["status"] == "Done" for step in steps[:-1]):
            raise ValueError("Complete validation, image selection, export and crop inspection first.")
        if steps[-1]["status"] == "Done":
            return

        tracker = project / "Progress.md"
        text = state["tracker"]
        before, separator, phase_two = text.partition("## Phase 2")
        pattern = r"(?m)^\| Review in Obsidian \| [^|]* \| .*? \|[ \t]*$"
        evidence = "User confirmed navigation, linked tables, embedded images and multi-page image order in Obsidian."
        updated, count = re.subn(pattern, f"| Review in Obsidian | Done | {evidence} |", phase_two)
        if not separator or count != 1:
            raise ValueError("Expected one Review in Obsidian row in the Phase 2 tracker.")
        report = only(project.glob("*_Validation_Report.md"), "validation report")
        vault = vault_output(project)
        manifest = vault / MANIFEST
        manifest_bytes = manifest.read_bytes()
        entries = json.loads(manifest_bytes)
        for relative, expected in entries.items():
            path = vault / relative
            if not path.resolve().is_relative_to(vault.resolve()) or not path.is_file() or digest(path) != expected:
                raise ValueError(f"Generated vault file is missing or changed: {relative}. Reconcile it before approving.")
        fingerprint = sha256(manifest_bytes).hexdigest()
        record = (f"- {date.today().isoformat()}: {evidence} Reviewed export contains "
                  f"{state['notes']} notes and {state['images']} images. "
                  f"Export manifest SHA-256: `{fingerprint}`.")
        report_text = report.read_text()
        if record not in report_text:
            save_text(report, report_text.rstrip() + "\n\n## User-approved Obsidian review\n\n" + record + "\n")
        save_text(tracker, before + separator + updated)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["projects", "snapshot", "pause", "run", "stop", "checkpoint", "decide", "complete-review"])
    parser.add_argument("project", nargs="?")
    parser.add_argument("identifier", nargs="?")
    parser.add_argument("ruling", nargs="?")
    args = parser.parse_args()
    if args.action == "projects":
        print(json.dumps(project_names()))
        return
    project = project_path(args.project)
    if args.action == "snapshot":
        print(json.dumps(snapshot(project)))
    elif args.action == "decide":
        from contradictions import decide
        if args.identifier is None or args.ruling is None:
            parser.error("decide requires an identifier and ruling")
        decide(project, args.identifier, args.ruling)
    elif args.action == "complete-review":
        complete_obsidian_review(project)
    elif args.action == "checkpoint":
        checkpoint(project)
    else:
        save_state(project, ".conversion-control.json", args.action)


if __name__ == "__main__":
    main()
