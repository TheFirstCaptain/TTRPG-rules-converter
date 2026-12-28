#!/usr/bin/env python3
"""Command-line entry point for page review."""
from converter.review import main
from converter.checklist import sections, checklist_rows, update_progress
from converter.project import only
from converter.markdown import check_markdown

if __name__ == "__main__":
    main()
