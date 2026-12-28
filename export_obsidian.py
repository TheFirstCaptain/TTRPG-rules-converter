#!/usr/bin/env python3
"""Build an Obsidian vault from a page-anchored Markdown conversion."""

import argparse
from bisect import bisect_right
from dataclasses import dataclass
from hashlib import sha256
import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from progress_state import checkpoint, export_progress, validated_markdown_files, vault_output


ROOT = Path(__file__).resolve().parent
SOURCE_BOOKS = (ROOT / "source-books").resolve()
MANIFEST = ".pdf-export.json"
PAGE = re.compile(r'^<a id="page-(\d+)"></a>\s*$')
PAGE_HEADING = re.compile(r"^#{2,6} PDF page \d+\s*$")
HEADING = re.compile(r"^#{2,6} (.+?)\s*$")
NAV_ITEM = re.compile(r"(?m)^( *)- \[([^\]\n]+)\]\(#page-(\d+)\)[^\n]*$")
PAGE_LINK = re.compile(r"\[([^\]\n]+)\]\(#page-(\d+)\)")
WIKILINK = re.compile(r"!?\[\[([^\]\n]+)\]\]")
TABLE_DIVIDER = re.compile(r"\s*\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)*\|?\s*")
FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")


@dataclass(frozen=True)
class Entry:
    level: int
    title: str
    page: int


@dataclass(frozen=True)
class Section:
    start: int
    title: str
    path: str


def key(title):
    return " ".join(title.replace("\ufffc", "").casefold().split())


def slug(title):
    return re.sub(r"[^a-z0-9]+", "-", key(title)).strip("-") or "section"


def outside_fences(lines):
    """Yield source line indices where headings and page anchors have meaning."""
    fence = ""
    for index, line in enumerate(lines):
        marker = FENCE.match(line)
        if fence:
            if marker and marker[1].startswith(fence) and not marker[2].strip():
                fence = ""
        elif marker:
            fence = marker[1]
        else:
            yield index


def parse_source(source):
    lines = source.splitlines()
    pages = {}
    headings = {}
    page = None
    for index in outside_fences(lines):
        line = lines[index]
        if match := PAGE.fullmatch(line):
            page = int(match[1])
            if page in pages:
                raise ValueError(f"Duplicate physical page anchor {page}.")
            pages[page] = index
        elif page and (match := HEADING.fullmatch(line)) and not PAGE_HEADING.fullmatch(line):
            headings.setdefault((page, key(match[1])), index)
    if not pages or list(pages) != list(range(1, len(pages) + 1)):
        raise ValueError("Expected consecutive physical page anchors starting at page 1.")
    entries = [
        Entry(len(match[1]), " ".join(match[2].replace("\ufffc", "").split()), int(match[3]))
        for match in NAV_ITEM.finditer("\n".join(lines[:pages[1]]))
    ]
    return lines, pages, headings, entries


def plan_sections(pages, headings, entries, config):
    sections = {}

    def add(start, title, group):
        sections.setdefault(start, Section(start, title, f"notes/{group}/{slug(title)}"))

    add(pages[1], config.get("opening", "Rulebook Text"), "front-matter")
    chapters = config.get("chapters")
    if chapters is None:
        chapters = {entry.page: entry.title for entry in reversed(entries) if entry.level == 0}
    else:
        chapters = {int(page): title for page, title in chapters.items()}

    for page, title in sorted(chapters.items()):
        add(pages[page], title, slug(title))

    ordered_chapters = sorted(chapters)
    for entry in entries:
        if not entry.level:
            continue
        chapter_index = bisect_right(ordered_chapters, entry.page) - 1
        if chapter_index < 0:
            continue
        chapter_page = ordered_chapters[chapter_index]
        chapter = chapters[chapter_page]
        group = slug(chapter)
        depth = config.get("navigation_depths", {}).get(chapter)
        named = entry.title in config.get("sections", [])
        prefix = any(entry.title.startswith(prefix) for prefix in config.get("section_prefixes", []))
        if not (named or prefix or (depth is not None and entry.level >= depth)):
            continue
        position = headings.get((entry.page, key(entry.title)))
        if chapter in config.get("page_sections", []):
            position = pages.get(entry.page)
        if position is not None:
            add(position, entry.title, group)

    for item in config.get("extra_sections", []):
        page = item["page"]
        position = headings[(page, key(item["heading"]))] if "heading" in item else pages[page]
        add(position, item["title"], slug(item["group"]))

    ordered = [sections[start] for start in sorted(sections)]
    if len({section.path for section in ordered}) != len(ordered):
        raise ValueError("The export plan contains duplicate note paths.")
    return ordered


def wiki(path, label):
    return f"[[{path}|{label}]]"


def table_rows(lines, visible):
    rows = set()
    for index in visible:
        line = lines[index]
        if "|" not in line or not TABLE_DIVIDER.fullmatch(line):
            continue
        header = index - 1
        if header not in visible or "|" not in lines[header]:
            continue
        rows.add(header)
        row = index + 1
        while row in visible and "|" in lines[row]:
            rows.add(row)
            row += 1
    return rows


def build_notes(source, config, report):
    lines, pages, headings, entries = parse_source(source)
    sections = plan_sections(pages, headings, entries, config)
    starts = [section.start for section in sections]
    page_starts = list(pages.values())
    by_start = {section.start: section for section in sections}
    visible = set(outside_fences(lines))
    tables = table_rows(lines, visible)

    def note_at(index):
        return sections[bisect_right(starts, index) - 1]

    def page_target(page):
        return f"{note_at(pages[page]).path}#PDF page {page}"

    def nav_target(entry):
        index = headings.get((entry.page, key(entry.title)), pages[entry.page])
        for position in (index, pages[entry.page]):
            section = by_start.get(position)
            if section and key(section.title) == key(entry.title):
                return section.path
        heading = HEADING.fullmatch(lines[index])
        if heading and not PAGE.fullmatch(lines[index]):
            return f"{note_at(index).path}#{heading[1]}"
        return page_target(entry.page)

    assets = {}
    assets_by_line = {}
    for item in config.get("assets", []):
        page = item["page"]
        if page not in pages:
            raise ValueError(f"Invalid asset page {page}.")
        filename = slug(item["title"]) + ".png"
        path = f"assets/pdf-export/{filename}"
        if path in assets:
            raise ValueError(f"Duplicate asset path {path}.")
        position = pages[page]
        if "target" in item:
            target = item["target"]
            target_page, heading = target["page"], target["heading"]
            position = headings.get((target_page, key(heading)))
            if position is None:
                raise ValueError(
                    f"Image {item['title']!r} targets missing heading {heading!r} "
                    f"on physical page {target_page}."
                )
        assets[path] = item
        assets_by_line.setdefault(position, []).append((path, item["title"]))

    title = next((line[2:] for line in lines[:pages[1]] if line.startswith("# ")), "Rulebook")
    home = [f"# {title}", "", "## Notes", ""]
    notes = {}
    last_group = None
    for index, section in enumerate(sections):
        end = starts[index + 1] if index + 1 < len(starts) else len(lines)
        first_page = bisect_right(page_starts, section.start)
        last_page = bisect_right(page_starts, end - 1)
        page_label = str(first_page) if first_page == last_page else f"{first_page}–{last_page}"
        group = section.path.split("/")[1]
        if last_group != group:
            home.extend(["", f"### {group.replace('-', ' ').title()}", ""])
            last_group = group
        home.append(f"- {wiki(section.path, section.title)} · PDF {page_label}")
        body = [f"# {section.title}", "", wiki("Rulebook", "Rulebook home"),
                "", f"Source PDF pages {page_label}", ""]
        for line_index in range(section.start, end):
            line = lines[line_index]
            if line_index in visible:
                if PAGE_HEADING.fullmatch(line):
                    continue
                if match := PAGE.fullmatch(line):
                    line = f"## PDF page {match[1]}"
                else:
                    separator = r"\|" if line_index in tables else "|"
                    line = PAGE_LINK.sub(
                        lambda m: f"[[{page_target(int(m[2]))}{separator}{m[1]}]]", line
                    )
            body.append(line)
            for asset, caption in assets_by_line.get(line_index, []):
                body.extend(["", caption, "", f"![[{asset}]]", ""])
        notes[section.path + ".md"] = "\n".join(body).rstrip() + "\n"

    if entries:
        home.extend(["", wiki("Contents", "Source navigation")])
        contents = ["# Contents", "", wiki("Rulebook", "Rulebook home"), ""]
        for entry in entries:
            contents.append(f"{' ' * entry.level}- {wiki(nav_target(entry), entry.title)} · PDF {entry.page}")
        notes["Contents.md"] = "\n".join(contents) + "\n"
    if report:
        home.extend(["", wiki("Source Review", "Source review and open issues")])
        notes["Source Review.md"] = report
    home.extend(["", "## PDF pages", ""])
    for first in range(1, len(pages) + 1, 10):
        links = [wiki(page_target(page), str(page)) for page in range(first, min(first + 10, len(pages) + 1))]
        home.append(" · ".join(links) + "  ")
    notes["Rulebook.md"] = "\n".join(home).rstrip() + "\n"
    validate_links(notes, assets)
    return notes, assets


def validate_links(notes, assets):
    targets = {path.removesuffix(".md"): body for path, body in notes.items()}
    headings = {
        path: {lines[index].lstrip("# ").strip() for index in outside_fences(lines) if lines[index].startswith("#")}
        for path, body in targets.items()
        for lines in [body.splitlines()]
    }
    for source, body in notes.items():
        lines = body.splitlines()
        text = "\n".join(lines[index] for index in outside_fences(lines))
        for match in WIKILINK.finditer(text):
            target, _, _ = match[1].partition("|")
            target = target.removesuffix("\\")
            path, _, anchor = target.partition("#")
            if path in assets and not anchor:
                continue
            if path not in targets or (anchor and anchor not in headings[path]):
                raise ValueError(f"Unresolved link in {source}: {target}")


def write_assets(project, assets, stage, scratch):
    renders = scratch / "renders"
    module_cache = scratch / "swift-cache"
    for page in sorted({item["page"] for item in assets.values()}):
        checkpoint(project, wait=True)
        subprocess.run(
            ["swift", "-module-cache-path", str(module_cache), str(ROOT / "convert.swift"),
             "render", str(project), str(page), str(page), str(renders)], check=True, cwd=ROOT
        )
    for index, (path, item) in enumerate(assets.items()):
        checkpoint(project, wait=True)
        export_progress(project, "Preparing images", index, len(assets))
        original = renders / f"page-{item['page']}.png"
        destination = stage / path
        destination.parent.mkdir(parents=True, exist_ok=True)
        if "crop" not in item:
            shutil.copyfile(original, destination)
            continue
        x, y, width, height = item["crop"]
        if min(x, y) < 0 or min(width, height) <= 0 or x + width > 1 or y + height > 1:
            raise ValueError(f"Invalid crop for {path}.")
        info = subprocess.check_output(["sips", "-g", "pixelWidth", "-g", "pixelHeight", original], text=True)
        pixel_width, pixel_height = (int(value) for value in re.findall(r"pixel(?:Width|Height): (\d+)", info))
        subprocess.run(
            ["sips", "-c", str(round(height * pixel_height)), str(round(width * pixel_width)),
             "--cropOffset", str(round(y * pixel_height)), str(round(x * pixel_width)),
             original, "--out", destination], check=True, stdout=subprocess.DEVNULL
        )


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


def export(project, config):
    candidates = [*project.glob("*_Draft.md"), *validated_markdown_files(project)]
    if len(candidates) != 1:
        raise ValueError("Expected one validated Markdown file under output/markdown-conversion for export.")
    if not candidates[0].name.endswith("_Validated.md"):
        raise ValueError("Complete Phase 1 and independent validation before exporting to Obsidian. Expected a _Validated.md file under output/markdown-conversion.")
    checkpoint(project, wait=True)
    export_progress(project, "Building notes and checking links")
    reports = list(project.glob("*_Validation_Report.md"))
    report = reports[0].read_text() if len(reports) == 1 else ""
    notes, assets = build_notes(candidates[0].read_text(), config, report)
    destination = vault_output(project)
    manifest = destination / MANIFEST
    if (destination.is_symlink() or manifest.is_symlink()
            or not destination.resolve().is_relative_to(project.resolve())):
        raise ValueError("The vault and export manifest must be local files or directories.")
    destination.parent.mkdir(parents=True, exist_ok=True)
    previous = json.loads(manifest.read_text()) if manifest.is_file() else {}
    paths = notes.keys() | assets.keys()

    for path in previous:
        relative = Path(path)
        current = destination / relative
        if relative.is_absolute() or ".." in relative.parts or not current.resolve().is_relative_to(destination.resolve()):
            raise ValueError(f"Invalid generated path in {MANIFEST}: {path}")
        if current.exists() and digest(current) != previous[path]:
            raise ValueError(f"Generated file has local edits: {current}")
    for path in paths - previous.keys():
        if (destination / path).exists():
            raise ValueError(f"Export would overwrite an existing file: {destination / path}")

    with tempfile.TemporaryDirectory(prefix=".obsidian-export-", dir=project) as name:
        scratch = Path(name)
        stage = scratch / "new"
        if destination.exists():
            shutil.copytree(destination, stage, symlinks=True)
        else:
            stage.mkdir()
        for path in previous:
            (stage / path).unlink(missing_ok=True)
        for index, (path, body) in enumerate(notes.items()):
            checkpoint(project, wait=True)
            export_progress(project, "Writing notes", index, len(notes))
            output = stage / path
            if not output.resolve().is_relative_to(stage.resolve()):
                raise ValueError(f"Export path leaves the vault: {path}")
            output.parent.mkdir(parents=True, exist_ok=True)
            output.write_text(body)
        for path in assets:
            if not (stage / path).resolve().is_relative_to(stage.resolve()):
                raise ValueError(f"Asset path leaves the vault: {path}")
        export_progress(project, "Preparing images", 0, len(assets))
        write_assets(project, assets, stage, scratch)
        checkpoint(project, wait=True)
        export_progress(project, "Publishing vault")
        (stage / MANIFEST).write_text(json.dumps({path: digest(stage / path) for path in sorted(paths)}, indent=2) + "\n")
        backup = scratch / "old"
        if destination.exists():
            destination.rename(backup)
        try:
            stage.rename(destination)
        except OSError:
            if backup.exists():
                backup.rename(destination)
            raise
    export_progress(project, "Vault generated — inspection pending", len(assets), len(assets))
    print(f"Exported and checked {len(notes)} notes and {len(assets)} images in {destination}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path, help="PDF project folder under source-books")
    args = parser.parse_args()
    project = args.project.resolve()
    if SOURCE_BOOKS not in project.parents:
        project = (SOURCE_BOOKS / args.project).resolve()
    if SOURCE_BOOKS not in project.parents or not project.is_dir():
        parser.error("Use a project folder under source-books in this workspace.")
    config = project / "obsidian-export.json"
    try:
        lock = os.open(project, os.O_RDONLY)
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            export(project, json.loads(config.read_text()) if config.is_file() else {})
        finally:
            os.close(lock)
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
