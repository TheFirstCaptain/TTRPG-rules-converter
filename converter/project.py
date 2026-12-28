"""Repository and project filesystem layout."""

from hashlib import sha256
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BOOKS = (ROOT / "source-books").resolve()
MANIFEST = ".pdf-export.json"


def project_path(name):
    project = (BOOKS / name).resolve()
    if not project.is_relative_to(BOOKS) or project == BOOKS or not project.is_dir():
        raise ValueError("Choose a project under source-books")
    return project


def project_name(project):
    return str(project.relative_to(BOOKS))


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


def only(paths, label):
    paths = list(paths)
    if len(paths) != 1:
        raise ValueError(f"Expected exactly one {label}")
    return paths[0]


def consolidated_markdown(project):
    return only((*project.glob("*_Draft.md"), *validated_markdown_files(project)),
                "consolidated Markdown")


def digest(path):
    hash_value = sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            hash_value.update(chunk)
    return hash_value.hexdigest()
