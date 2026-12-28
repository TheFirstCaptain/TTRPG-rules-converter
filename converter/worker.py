"""Run a managed Codex conversion using the existing durable project files."""
import argparse
import fcntl
import json
import subprocess
import sys

from .project import ROOT, project_path, validated_markdown_files
from .state import control, save_state
from .checklist import checklist_rows, whole_page_review
from .progress import snapshot
from .contradictions import pending


def reviewed_pages(project):
    checklist = next(project.glob("*_Validation_Checklist.md"), None)
    if checklist is None:
        return 0
    return sum(whole_page_review(row) for row in checklist_rows(checklist).values())


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("project")
    parser.add_argument("phase", choices=["conversion", "vault"])
    parser.add_argument("codex")
    args = parser.parse_args()
    project = project_path(args.project)
    with (project / ".app-worker.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            parser.exit(1, "A managed worker is already running for this project.\n")
        if args.phase == "vault" and not validated_markdown_files(project):
            parser.exit(1, "Phase 1 validation is required.\n")
        save_state(project, ".app-run.json", {"phase": args.phase, "status": "running"})
        try:
            if args.phase == "conversion" and not any(project.glob("*_Validation_Checklist.md")):
                subprocess.run(["swift", "convert.swift", "init", args.project], cwd=ROOT, check=True)
            if control(project) != "run":
                return
            task = ("Complete Phase 1 through independent validation and promotion."
                    if args.phase == "conversion" else
                    "Complete Phase 2, including image decisions, export, crop inspection and Obsidian review.")
            prompt = (
                f"Project: {json.dumps(args.project)}. {task} Follow AGENTS.md. "
                "This is an app-managed run. At every required control checkpoint, if pause or stop "
                "is requested, finish saving completed evidence, stop reviewers, refresh the tracker, "
                "and return from the session promptly. The app will launch a fresh session from the "
                "durable queue on Resume. Do not wait for resume inside this session. "
                "Check the control before any new work. Do not enter the other phase. "
                "Report active reviewer assignments and page ranges in commentary."
            )
            if args.phase == "conversion":
                prompt += (" Use small review packets (python3 review.py next with --batch-size 3) "
                           "to limit context use. Wait for reviewer results and merge them before "
                           "returning. If blocked, record the specific blocker in Progress.md.")
            stalled = 0
            while control(project) == "run":
                if args.phase == "conversion" and pending(project):
                    save_state(project, ".app-run.json", {"phase": args.phase, "status": "clarification"})
                    return
                before = reviewed_pages(project)
                result = subprocess.run([args.codex, "exec", "--json", "--subagents",
                                         "--sandbox", "workspace-write", "-C", str(ROOT), prompt],
                                        cwd=ROOT, stdin=subprocess.DEVNULL)
                if control(project) != "run":
                    break
                if result.returncode:
                    raise RuntimeError(f"Codex exited with status {result.returncode}")
                if args.phase == "conversion" and pending(project):
                    save_state(project, ".app-run.json", {"phase": args.phase, "status": "clarification"})
                    return
                if args.phase == "vault" or validated_markdown_files(project):
                    break
                after = reviewed_pages(project)
                stalled = 0 if after > before else stalled + 1
                if stalled >= 2:
                    raise RuntimeError("Two Codex sessions returned without completing a review page "
                                       "or promoting the draft. Inspect the activity and checkpoint, "
                                       "then resume.")
                print("Codex returned before validation. Continuing from the saved review queue.",
                      flush=True)
        except Exception as error:
            print(str(error), file=sys.stderr, flush=True)
            save_state(project, ".app-run.json", {"phase": args.phase, "status": "error"})
            sys.exit(1)
        finally:
            if control(project) != "run":
                save_state(project, ".app-run.json", {"phase": args.phase, "status": control(project)})
        if control(project) == "run":
            if args.phase == "conversion":
                complete = bool(validated_markdown_files(project))
            else:
                complete = snapshot(project, managed_lock_held=True)["phaseStatuses"]["vault"] == "Done"
            save_state(project, ".app-run.json", {"phase": args.phase,
                       "status": "complete" if complete else "returned"})


if __name__ == "__main__":
    main()
