#!/usr/bin/env python3
"""Command-line entry point for project progress and controls."""
from converter.project import ROOT, BOOKS, project_path, project_names, markdown_output, vault_output, validated_markdown_files
from converter.state import read_state, save_state, control, managed_worker_active, checkpoint, export_progress, save_text
from converter.progress import main, snapshot, complete_obsidian_review

if __name__ == "__main__":
    main()
