"""Durable source clarification queue shared by the app and conversion agents."""
from progress_state import read_state, save_state, managed_worker_active

FILENAME = "contradictions.json"


def items(project):
    return read_state(project, FILENAME, [])


def pending(project):
    return [item for item in items(project) if not item.get("ruling")]


def decide(project, identifier, ruling):
    if managed_worker_active(project):
        raise ValueError("Wait for the conversion worker to finish before recording a ruling.")
    entries = items(project)
    for entry in entries:
        if entry["id"] == identifier:
            entry["ruling"] = ruling.strip()
            save_state(project, FILENAME, entries)
            return
    raise ValueError("Contradiction no longer exists.")
