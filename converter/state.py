"""Atomic state files and cooperative run controls."""

import fcntl
import json
import os
from contextlib import contextmanager
from pathlib import Path
import tempfile
import time

def read_state(project, filename, default):
    path = project / filename
    value = json.loads(path.read_text()) if path.exists() else default
    if not isinstance(value, type(default)):
        raise ValueError(f"Invalid state in {filename}: expected {type(default).__name__}.")
    return value


def save_state(project, filename, value):
    save_text(project / filename, json.dumps(value))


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


def export_progress(project, step, done=0, total=0, manifest_fingerprint=None):
    previous = read_state(project, ".export-progress.json", {})
    progress = dict(step=step, done=done, total=total)
    fingerprint = manifest_fingerprint or previous.get("manifestFingerprint")
    if fingerprint:
        progress["manifestFingerprint"] = fingerprint
    save_state(project, ".export-progress.json", progress)


@contextmanager
def export_lock(project):
    """Serialize publishing and final approval, including CLI exports."""
    descriptor = os.open(project, os.O_RDONLY)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("An Obsidian export is already running for this project.") from None
        yield
    finally:
        os.close(descriptor)


def export_active(project):
    try:
        with export_lock(project):
            return False
    except ValueError:
        return True


def save_text(path, text):
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent,
                                     delete=False) as handle:
        handle.write(text)
    Path(handle.name).replace(path)


