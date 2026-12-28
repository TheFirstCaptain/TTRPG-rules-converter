"""Regression coverage for durable project state and conversion outputs."""
from pathlib import Path
import tempfile
import sys
from types import SimpleNamespace
import unittest
from unittest.mock import patch

from converter import project, progress, worker
from converter.checklist import checklist_rows, sections
from converter.contradictions import decide, items
from converter.markdown import check_markdown, parse_source
from converter.obsidian import export, build_notes
from converter.state import checkpoint, export_lock, save_state, read_state
from converter.tracker import update_vault_steps

MARKDOWN = '# Test rules\n\n<a id="page-1"></a>\n## PDF page 1\n\nTest rules.\n'
CHECKLIST = ("| PDF page | Text extraction | Triage | Visual review | Scope and open issues |\n"
             "| --- | --- | --- | --- | --- |\n"
             "| 1 | Text returned | text | Whole page | Compared all content. |\n")


class ProjectTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.books = Path(self.temp.name).resolve()
        patcher = patch.object(project, "BOOKS", self.books)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.folder = self.books / "Example Project"
        self.folder.mkdir()
        (self.folder / "rules.pdf").write_bytes(b"%PDF-test")

    def validated(self):
        output = project.markdown_output(self.folder)
        output.mkdir(parents=True, exist_ok=True)
        path = output / "rules_Validated.md"
        path.write_text(MARKDOWN)
        (self.folder / "rules_Validation_Report.md").write_text("# Report\n")
        (self.folder / "rules_Validation_Checklist.md").write_text(CHECKLIST)
        return path

    def inspection_completed(self):
        fingerprint = project.digest(project.vault_output(self.folder) / project.MANIFEST)
        evidence = f"Inspected test output. Export manifest SHA-256: `{fingerprint}`."
        update_vault_steps(self.folder, {
            "Review image candidates": ("Done", "Reviewed."),
            "Configure image crops": ("Done", "Configured."),
            "Inspect crops and embeds": ("Done", evidence),
        })
        return fingerprint

    def test_project_discovery_skips_outputs(self):
        vault = project.vault_output(self.folder)
        vault.mkdir(parents=True)
        (vault / "reference.pdf").write_bytes(b"%PDF-test")
        self.assertEqual(project.project_names(), ["Example Project"])
        self.assertEqual(project.project_path("Example Project"), self.folder)
        with self.assertRaises(ValueError):
            project.project_path("..")

    def test_pending_and_clarification_statuses(self):
        state = progress.snapshot(self.folder)
        self.assertEqual(state["phaseStatuses"], {"conversion": "Pending", "vault": "Pending"})
        save_state(self.folder, "contradictions.json", [
            {"id": "a", "page": "1", "title": "Conflict", "conflict": "A or B",
             "proposed": "A", "ruling": ""}
        ])
        state = progress.snapshot(self.folder)
        self.assertEqual(state["phaseStatuses"]["conversion"], "Blocked")
        self.assertEqual(state["phaseStatuses"]["vault"], "Pending")
        decide(self.folder, "a", "A")
        self.assertEqual(items(self.folder)[0]["ruling"], "A")

    def test_export_and_review_approval_is_fingerprint_specific(self):
        validated = self.validated()
        export(self.folder, {})
        old_fingerprint = self.inspection_completed()
        self.assertTrue(progress.snapshot(self.folder)["reviewReady"])
        progress.complete_obsidian_review(self.folder)
        state = progress.snapshot(self.folder)
        self.assertEqual(state["phaseStatuses"]["vault"], "Done")
        self.assertEqual(state["reviewFingerprint"], old_fingerprint)
        report = self.folder / "rules_Validation_Report.md"
        original_report = report.read_text()
        progress.complete_obsidian_review(self.folder)
        self.assertEqual(report.read_text(), original_report)

        # Publish changed output. The old approval stays in the report as history.
        validated.write_text(MARKDOWN.replace("Test rules.", "Changed rules."))
        export(self.folder, {})
        state = progress.snapshot(self.folder)
        self.assertNotEqual(state["manifestFingerprint"], old_fingerprint)
        self.assertEqual(state["steps"]["vault"][-2]["status"], "Pending")
        self.assertEqual(state["steps"]["vault"][-1]["status"], "Pending")
        self.assertFalse(state["reviewReady"])
        self.assertIn(old_fingerprint, report.read_text())
        # Even stale tracker rows cannot re-approve the changed export.
        update_vault_steps(self.folder, {
            "Inspect crops and embeds": ("Done", f"Export manifest SHA-256: `{old_fingerprint}`."),
            "Review in Obsidian": ("Done", f"Export manifest SHA-256: `{old_fingerprint}`."),
        })
        state = progress.snapshot(self.folder)
        self.assertEqual(state["steps"]["vault"][-2]["status"], "Pending")
        self.assertEqual(state["steps"]["vault"][-1]["status"], "Pending")
        with self.assertRaises(ValueError):
            progress.complete_obsidian_review(self.folder)
        self.inspection_completed()
        progress.complete_obsidian_review(self.folder)
        self.assertEqual(progress.snapshot(self.folder)["phaseStatuses"]["vault"], "Done")

    def test_unchanged_export_keeps_review_and_user_files(self):
        self.validated()
        export(self.folder, {})
        self.inspection_completed()
        # A preexisting agent review can record the manifest fingerprint directly.
        fingerprint = project.digest(project.vault_output(self.folder) / project.MANIFEST)
        update_vault_steps(self.folder, {
            "Review in Obsidian": ("Done", f"Export manifest SHA-256: `{fingerprint}`.")
        })
        extra = project.vault_output(self.folder) / "User Note.md"
        extra.write_text("User content")
        export(self.folder, {})
        self.assertEqual(extra.read_text(), "User content")
        self.assertEqual(progress.snapshot(self.folder)["phaseStatuses"]["vault"], "Done")

    def test_export_protects_edits_and_review_rejects_changed_files(self):
        self.validated()
        export(self.folder, {})
        self.inspection_completed()
        note = project.vault_output(self.folder) / "Rulebook.md"
        note.write_text("User edit")
        with self.assertRaisesRegex(ValueError, "local edits"):
            export(self.folder, {})
        with self.assertRaisesRegex(ValueError, "missing or changed"):
            progress.complete_obsidian_review(self.folder)
        self.assertEqual(note.read_text(), "User edit")

    def test_export_requires_validation_and_respects_stop(self):
        (self.folder / "rules_Draft.md").write_text(MARKDOWN)
        with self.assertRaisesRegex(ValueError, "Phase 1"):
            export(self.folder, {})
        save_state(self.folder, ".conversion-control.json", "stop")
        with self.assertRaises(InterruptedError):
            checkpoint(self.folder)

    def test_legacy_approval_with_report_fingerprint_remains_valid(self):
        self.validated()
        export(self.folder, {})
        fingerprint = self.inspection_completed()
        (self.folder / "rules_Validation_Report.md").write_text(
            f"# Report\n\n## User-approved Obsidian review\n\n- User reviewed. Export manifest SHA-256: `{fingerprint}`.\n")
        update_vault_steps(self.folder, {"Review in Obsidian": ("Done", "User reviewed.")})
        self.assertEqual(progress.snapshot(self.folder)["phaseStatuses"]["vault"], "Done")

    def test_review_cannot_race_export(self):
        self.validated()
        export(self.folder, {})
        self.inspection_completed()
        with export_lock(self.folder):
            with self.assertRaisesRegex(ValueError, "already running"):
                progress.complete_obsidian_review(self.folder)

    def test_worker_returns_for_source_clarification(self):
        (self.folder / "rules_Draft.md").write_text(MARKDOWN)
        (self.folder / "rules_Validation_Checklist.md").write_text(CHECKLIST)
        save_state(self.folder, "contradictions.json", [
            {"id": "a", "page": "1", "title": "Conflict", "conflict": "A or B",
             "proposed": "A", "ruling": ""}
        ])
        with patch.object(sys, "argv", ["app_worker.py", self.folder.name, "conversion", "fake-codex"]), \
             patch.object(worker.subprocess, "run") as run:
            worker.main()
            run.assert_not_called()
        self.assertEqual(read_state(self.folder, ".app-run.json", {})["status"], "clarification")

    def test_worker_records_stop_and_can_resume_to_promotion(self):
        draft = self.folder / "rules_Draft.md"
        draft.write_text(MARKDOWN)
        (self.folder / "rules_Validation_Checklist.md").write_text(CHECKLIST)

        def stopped(*args, **kwargs):
            save_state(self.folder, ".conversion-control.json", "stop")
            return SimpleNamespace(returncode=0)

        with patch.object(sys, "argv", ["app_worker.py", self.folder.name, "conversion", "fake-codex"]), \
             patch.object(worker.subprocess, "run", side_effect=stopped):
            worker.main()
        self.assertEqual(read_state(self.folder, ".app-run.json", {})["status"], "stop")
        self.assertTrue(draft.exists())

        def promoted(*args, **kwargs):
            output = project.markdown_output(self.folder)
            output.mkdir(parents=True)
            draft.rename(output / "rules_Validated.md")
            return SimpleNamespace(returncode=0)

        save_state(self.folder, ".conversion-control.json", "run")
        with patch.object(sys, "argv", ["app_worker.py", self.folder.name, "conversion", "fake-codex"]), \
             patch.object(worker.subprocess, "run", side_effect=promoted):
            worker.main()
        self.assertEqual(read_state(self.folder, ".app-run.json", {})["status"], "complete")
        self.assertFalse(draft.exists())

    def test_worker_records_complete_vault_from_current_review(self):
        self.validated()
        export(self.folder, {})
        self.inspection_completed()
        progress.complete_obsidian_review(self.folder)
        with patch.object(sys, "argv", ["app_worker.py", self.folder.name, "vault", "fake-codex"]), \
             patch.object(worker.subprocess, "run", return_value=SimpleNamespace(returncode=0)):
            worker.main()
        self.assertEqual(read_state(self.folder, ".app-run.json", {})["status"], "complete")

    def test_snapshot_queue_includes_missing_triage(self):
        (self.folder / "rules_Draft.md").write_text(MARKDOWN)
        (self.folder / "rules_Validation_Checklist.md").write_text(CHECKLIST.replace("| text |", "| Pending |"))
        state = progress.snapshot(self.folder)
        self.assertEqual(state["reviewed"], 1)
        self.assertEqual(state["triaged"], 0)
        self.assertEqual(state["nextPages"], [1])

    def test_batched_snapshot_isolates_corrupt_state(self):
        other = self.books / "Broken"
        other.mkdir()
        (other / "rules.pdf").write_bytes(b"%PDF-test")
        for invalid_state in ("{", "[]"):
            with self.subTest(invalid_state=invalid_state):
                (other / ".app-run.json").write_text(invalid_state)
                results = {entry["name"]: entry for entry in progress.snapshots()}
                self.assertIn("error", results["Broken"])
                self.assertIn("snapshot", results["Example Project"])


class MarkdownTests(unittest.TestCase):
    def test_parser_and_notes(self):
        lines, pages, _, _ = parse_source(MARKDOWN)
        self.assertEqual(list(pages), [1])
        notes, assets = build_notes(MARKDOWN, {}, "")
        self.assertIn("Rulebook.md", notes)
        self.assertFalse(assets)
        self.assertTrue(any("Test rules." in note for note in notes.values()))

    def test_checklist_and_validation(self):
        with tempfile.TemporaryDirectory() as directory:
            p = Path(directory)
            checklist = p / "Checklist.md"
            checklist.write_text(CHECKLIST)
            self.assertEqual(checklist_rows(checklist)[1]["Visual review"], "Whole page")
            draft = p / "Draft.md"
            draft.write_text(MARKDOWN)
            self.assertIn("Test rules.", sections(draft)[1])
            check_markdown(draft)
            draft.write_text(MARKDOWN + "\n[Wrong page](#page-2)\n")
            with self.assertRaisesRegex(ValueError, "missing physical page"):
                check_markdown(draft)


if __name__ == "__main__":
    unittest.main()
