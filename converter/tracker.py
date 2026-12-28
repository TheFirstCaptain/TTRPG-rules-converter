"""Structured review evidence stored in the project progress tracker."""

import re

from .project import ROOT
from .state import save_text

PHASE_TWO_STEPS = (
    "Review image candidates",
    "Configure image crops",
    "Generate Obsidian vault",
    "Inspect crops and embeds",
    "Review in Obsidian",
)
STATUSES = {"Pending", "In progress", "Blocked", "Done"}
FINGERPRINT = re.compile(r"Export manifest SHA-256:\s*`([a-fA-F0-9]{64})`")


def tracker_rows(text):
    """Read status and evidence from the Phase 1 and Phase 2 tables."""
    rows = {}
    for line in text.splitlines():
        if line.startswith("|"):
            cells = [cell.strip() for cell in re.split(r"(?<!\\)\|", line.strip("|"))]
            if len(cells) >= 2 and cells[1] in STATUSES:
                rows[cells[0]] = (cells[1], cells[2] if len(cells) > 2 else "")
    return rows


def manifest_fingerprint(text):
    matches = FINGERPRINT.findall(text)
    return matches[-1].lower() if matches else None


def update_vault_steps(project, updates):
    """Update only the specified Phase 2 rows, retaining legacy review notes."""
    path = project / "Progress.md"
    template = (ROOT / "templates/Progress.md").read_text()
    text = path.read_text() if path.exists() else template
    before, separator, phase_two = text.partition("## Phase 2")
    if not separator:
        phase_two = template.split("## Phase 2", 1)[1]
        before = text.rstrip() + "\n\n"
        separator = "## Phase 2"
    rows = tracker_rows(phase_two)
    if not all(step in rows for step in PHASE_TWO_STEPS):
        phase_two = phase_two.rstrip() + "\n\n| Step | Status | Evidence or current scope |\n| --- | --- | --- |\n"
        for name in PHASE_TWO_STEPS:
            if name not in rows:
                phase_two += f"| {name} | Pending | |\n"
    for name, (status, evidence) in updates.items():
        if name not in PHASE_TWO_STEPS or status not in STATUSES:
            raise ValueError(f"Invalid Phase 2 step: {name}, {status}")
        pattern = rf"(?m)^\| {re.escape(name)} \| [^|]* \| .*? \|[ \t]*$"
        replacement = f"| {name} | {status} | {evidence} |"
        phase_two, count = re.subn(pattern, lambda _: replacement, phase_two)
        if count != 1:
            raise ValueError(f"Expected one {name} row in the Phase 2 tracker.")
    save_text(path, before + separator + phase_two)
