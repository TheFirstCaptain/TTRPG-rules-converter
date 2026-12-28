"""Dashboard snapshots and review confirmation."""

import argparse
from datetime import date
from hashlib import sha256
import fcntl
import json
import re

from .project import MANIFEST, project_path, project_name, project_names, validated_markdown_files, vault_output, only, digest, consolidated_markdown
from .state import control, managed_worker_active, checkpoint, read_state, save_state, save_text, export_lock, export_active, export_progress
from .checklist import checklist_rows, sections, has_triage, whole_page_review, pending_pages
from .contradictions import items, decide
from .phase_steps import phase_steps, phase_statuses, project_status
from .tracker import tracker_rows, manifest_fingerprint, update_vault_steps

def snapshot(project, *, managed_lock_held=False, export_lock_held=False):
    checklists = list(project.glob("*_Validation_Checklist.md"))
    rows = checklist_rows(only(checklists, "validation checklist")) if checklists else {}
    drafts = list(project.glob("*_Draft.md"))
    validated = validated_markdown_files(project)
    pages = len(rows)
    anchored = len(sections(consolidated_markdown(project))) if validated or drafts else 0
    triaged = sum(has_triage(row) for row in rows.values())
    reviewed = sum(whole_page_review(row) for row in rows.values())
    vault = vault_output(project)
    manifest = vault / MANIFEST
    manifest_bytes = manifest.read_bytes() if manifest.is_file() else None
    assets = json.loads(manifest_bytes) if manifest_bytes else {}
    if not isinstance(assets, dict) or any(not isinstance(value, str) for value in assets.values()):
        raise ValueError(f"Invalid export manifest: {manifest.name}.")
    fingerprint = sha256(manifest_bytes).hexdigest() if manifest_bytes else None
    config = read_state(project, "obsidian-export.json", {})
    tracker = project / "Progress.md"
    tracker_text = tracker.read_text() if tracker.is_file() else ""
    review_status, review_evidence = tracker_rows(tracker_text).get("Review in Obsidian", ("Pending", ""))
    approved = manifest_fingerprint(review_evidence)
    if review_status == "Done" and not approved:
        # Older user approvals recorded the digest only in the report.
        reports = list(project.glob("*_Validation_Report.md"))
        if len(reports) == 1:
            approvals = re.findall(r"(?ms)^## User-approved Obsidian review\s*\n(.*?)(?=^## |\Z)",
                                   reports[0].read_text())
            approved = manifest_fingerprint("\n".join(approvals))
    state = dict(project=project_name(project), folderPath=str(project),
                vaultPath=str(vault) if fingerprint and (vault / "Rulebook.md").is_file() else None,
                total=pages, anchored=anchored,
                triaged=triaged, reviewed=reviewed, validated=bool(validated),
                control=control(project), selected=len(config.get("assets", [])),
                images=sum(path.startswith("assets/") for path in assets),
                notes=sum(path.endswith(".md") for path in assets),
                export=read_state(project, ".export-progress.json", {}),
                appRun=read_state(project, ".app-run.json", {}),
                workerActive=not managed_lock_held and managed_worker_active(project),
                exportActive=not export_lock_held and export_active(project),
                manifestFingerprint=fingerprint, reviewFingerprint=approved,
                contradictions=items(project),
                tracker=tracker_text,
                nextPages=list(pending_pages(rows))[:8])
    state["steps"] = phase_steps(state)
    state["phaseStatuses"] = phase_statuses(state)
    state["statusLabel"] = project_status(state)
    vault_steps = state["steps"]["vault"]
    state["reviewReady"] = all(step["status"] == "Done" for step in vault_steps[:-1]) and vault_steps[-1]["status"] != "Done"
    return state


def snapshots():
    """One batched read for all projects, isolating failures to their own rows."""
    results = []
    for name in project_names():
        try:
            results.append({"name": name, "snapshot": snapshot(project_path(name))})
        except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
            results.append({"name": name, "error": str(error)})
    return results


def record_generated_export(project, fingerprint, changed, asset_count):
    updates = {
        "Generate Obsidian vault": ("Done", f"Published vault. Export manifest SHA-256: `{fingerprint}`.")
    }
    if changed:
        updates.update({
            "Inspect crops and embeds": ("Pending", "Inspect the newly generated export."),
            "Review in Obsidian": ("Pending", "Review the newly generated export in Obsidian."),
        })
    update_vault_steps(project, updates)
    export_progress(project, "Vault generated — inspection pending", asset_count, asset_count,
                    manifest_fingerprint=fingerprint)


def complete_obsidian_review(project):
    with (project / ".app-worker.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("Wait for the active worker to finish before recording your review.") from None
        with export_lock(project):
            state = snapshot(project, managed_lock_held=True, export_lock_held=True)
            steps = state["steps"]["vault"]
            if not all(step["status"] == "Done" for step in steps[:-1]):
                raise ValueError("Complete validation, image selection, export and crop inspection first.")
            if steps[-1]["status"] == "Done":
                return

            report = only(project.glob("*_Validation_Report.md"), "validation report")
            vault = vault_output(project)
            manifest_bytes = (vault / MANIFEST).read_bytes()
            entries = json.loads(manifest_bytes)
            for relative, expected in entries.items():
                path = vault / relative
                if not path.resolve().is_relative_to(vault.resolve()) or not path.is_file() or digest(path) != expected:
                    raise ValueError(f"Generated vault file is missing or changed: {relative}. Reconcile it before approving.")
            fingerprint = sha256(manifest_bytes).hexdigest()
            evidence = ("User confirmed navigation, linked tables, embedded images and multi-page image order "
                        f"in Obsidian. Export manifest SHA-256: `{fingerprint}`.")
            record = (f"- {date.today().isoformat()}: {evidence} Reviewed export contains "
                      f"{state['notes']} notes and {state['images']} images.")
            report_text = report.read_text()
            if record not in report_text:
                save_text(report, report_text.rstrip() + "\n\n## User-approved Obsidian review\n\n" + record + "\n")
            update_vault_steps(project, {"Review in Obsidian": ("Done", evidence)})


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["projects", "snapshot", "snapshots", "pause", "run", "stop", "checkpoint", "decide", "complete-review"])
    parser.add_argument("project", nargs="?")
    parser.add_argument("identifier", nargs="?")
    parser.add_argument("ruling", nargs="?")
    args = parser.parse_args()
    if args.action == "projects":
        print(json.dumps(project_names()))
        return
    if args.action == "snapshots":
        print(json.dumps(snapshots()))
        return
    if args.project is None:
        parser.error("a project name is required")
    try:
        project = project_path(args.project)
        if args.action == "snapshot":
            print(json.dumps(snapshot(project)))
        elif args.action == "decide":
            if args.identifier is None or args.ruling is None:
                parser.error("decide requires an identifier and ruling")
            decide(project, args.identifier, args.ruling)
        elif args.action == "complete-review":
            complete_obsidian_review(project)
        elif args.action == "checkpoint":
            checkpoint(project)
        else:
            save_state(project, ".conversion-control.json", args.action)
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
