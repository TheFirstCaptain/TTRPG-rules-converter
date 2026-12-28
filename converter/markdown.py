"""Shared page-anchored Markdown parsing and mechanical validation."""

from dataclasses import dataclass
import re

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


def key(title):
    return " ".join(title.replace("\ufffc", "").casefold().split())


def slug(title):
    return re.sub(r"[^a-z0-9]+", "-", key(title)).strip("-") or "section"


def outside_fences(lines, *, require_closed=False):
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
    if fence and require_closed:
        raise ValueError("Unclosed Markdown fence")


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


def cells(line):
    line = line.strip().removeprefix("|").removesuffix("|")
    return re.split(r"(?<!\\)\|", line)


def check_rendered_markdown(source):
    lines, pages, _, _ = parse_source(source)
    visible = set(outside_fences(lines))
    errors = []
    for index in sorted(visible):
        line = lines[index]
        for match in PAGE_LINK.finditer(line):
            if int(match[2]) not in pages:
                errors.append(f"Line {index + 1}: missing physical page {match[2]}")
        if "|" not in line or not TABLE_DIVIDER.fullmatch(line):
            continue
        width = len(cells(line))
        if index - 1 not in visible or len(cells(lines[index - 1])) != width:
            errors.append(f"Line {index + 1}: table header and divider have different widths")
        row = index + 1
        while row in visible and lines[row].lstrip().startswith("|"):
            if len(cells(lines[row])) != width:
                errors.append(f"Line {row + 1}: table row has a different width from its header")
            row += 1
    if errors:
        raise ValueError("\n".join(errors))
    print("Physical page links resolve and Markdown table widths match.")


def check_markdown(path):
    text = path.read_text()
    lines = text.splitlines()
    source = "\n".join(lines[index] for index in outside_fences(lines, require_closed=True))
    if re.search(r"No text returned by extraction\.|\[(?:TODO|TBD|unreadable)\]|\ufffd", source, re.I):
        raise ValueError("Possible unresolved extraction placeholder")
    print("Balanced Markdown fences and no known extraction placeholders.")
    check_rendered_markdown(text)


