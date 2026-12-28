#!/usr/bin/env python3
"""Command-line entry point for Obsidian export."""
from converter.obsidian import main, export, build_notes, validate_links
from converter.project import ROOT, BOOKS as SOURCE_BOOKS, MANIFEST, digest
from converter.markdown import PAGE, FENCE, PAGE_LINK, TABLE_DIVIDER, outside_fences, parse_source

if __name__ == "__main__":
    main()
