"""Mechanical link and Markdown table checks for the independent reviewer."""
import re

from export_obsidian import PAGE_LINK, TABLE_DIVIDER, outside_fences, parse_source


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
