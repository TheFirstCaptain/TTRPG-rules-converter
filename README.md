# PDF to Markdown workspace

Each project folder under `source-books/` holds one authoritative PDF, one searchable Markdown conversion, and its review records. [AGENTS.md](AGENTS.md) describes the conversion and visual review workflow.

Git ignores the entire `source-books/` directory, including PDFs, extractions, converted Markdown, and Obsidian exports. Git also ignores PDF files anywhere in the workspace.

## Phase 1: Convert PDF to Markdown

### Start a project

The harness uses Swift and macOS PDFKit. Install the Xcode Command Line Tools if Swift is unavailable. From the workspace root, create a folder under `source-books/` and place the source PDF directly inside it, then run:

```sh
swift convert.swift init "New Project"
```

This creates a page-anchored `*_Draft.md`, a `*_Validation_Checklist.md`, a `*_Validation_Report.md`, and an archived initial extraction in `source/`. Existing conversion files are protected from overwrite. PDFKit extracts selectable text. Image-only text and complex layouts are handled during conversion and review.

The review command creates `Progress.md` from [the tracker template](templates/Progress.md) when needed. The checklist records the durable state of each page.

### Triage the extraction

Compare each page render with the initial extraction. In the checklist, classify the page as text, mixed, scanned, illustration-only, or blank. Flag layout and content that need reconstruction, including multi-column text, sidebars, tables, forms, and text inside images. Pages with selectable text still need this pass. Use OCR selectively for missing text and verify any recovered transcription against the PDF.

The initial conversion is complete when every physical page has an anchor and a recorded triage result. Visual verification of the reconstructed Markdown follows.

### Run or resume review

Ask the lead conversion agent to complete Phase 1 in one continuous coordinated run with up to three parallel reviewers assigned non-overlapping pages. The lead integrates page-specific corrections and findings into the shared files. It follows [AGENTS.md](AGENTS.md), saving each page's evidence and immediately continuing through packets until independent validation approves the conversion. Progress reports and checkpoints occur during the active run. The task ends only after validation and promotion, an explicit user pause, or a blocker that prevents further authorized work.

```sh
python3 review.py next "New Project"
python3 review.py status "New Project"
python3 review.py check "New Project"
```

Run `next` after a restart or context loss. It verifies the intake PDF hash, refreshes the checkpoint in `Progress.md`, and renders the next incomplete pages into a temporary packet. Each page has a Markdown file with the PDF image, draft text, initial extraction, and existing checklist notes. Use `--batch-size` to adjust packet size. Save review results in the project files before moving on.

The independent final validator uses `check` for mechanical checks, then verifies reference destinations and evaluates source ambiguities. Its verdict goes in the report before the conversion agent promotes the checked draft to `*_Validated.md`.

## Phase 2: Build the Obsidian vault

Begin Phase 2 only after independent validation is complete and the approved Markdown has been promoted to `*_Validated.md`. Defer all Obsidian work, including previews and image selection, until then.

Use the validated Markdown from Phase 1 and the original PDF to generate the project's Obsidian folders. The Markdown supplies the searchable notes, and the PDF supplies the selected source images.

Run the separate exporter from the workspace root with Python 3.10 or newer:

```sh
python3 export_obsidian.py Warhammer
```

Open the project's `obsidian/` folder as a vault and start at `Rulebook.md`. The export builds subject notes, links from the source navigation, and an index of physical PDF pages. The source discrepancy report is included as a reference note.

For another project, pass its path relative to `source-books/`, such as `"Publisher/New Project"`. The exporter uses top-level navigation when the Markdown has it. An optional `obsidian-export.json` can specify chapter pages, more granular splits, and PDF images. Copy [the example configuration](templates/obsidian-export.example.json) into the project folder as `obsidian-export.json` and replace its sample headings, pages, and crops. Image crops are fractions of page width and height in `[x, y, width, height]` order, measured from the top left. Selected images are rendered with PDFKit and cropped using macOS `sips`.

For each image, `page` is the physical PDF page to render. An optional `target` uses its own physical `page` and Markdown `heading` to place the embed directly below that heading. Leave out `target` to embed at the source page anchor. For a multi-page table, list the crops in source order and give each part the same target beside the searchable transcription.

The exporter verifies links before publishing, preserves unrelated vault files, and protects edited generated files from replacement. Make source corrections in the parent project's consolidated Markdown so future exports include them.

When selecting images, prioritize maps and tables whose layout is difficult to preserve in Markdown. Include rules diagrams, illustrated examples, forms, flowcharts, reference cards, handouts, and puzzles when the visual layout matters. Include subject illustrations when they serve as a reference. Covers, decorative chapter openers, and other decorative artwork are opt-in. Keep map keys, table transcriptions, and form fields searchable alongside the images.

Carry image candidates forward from the Phase 1 checklist and record their selection or omission in the discrepancy report. Export from validated Markdown, open the vault in Obsidian, and check image placement, crop legibility, links inside tables, and the order of multi-page images. Record the reviewed export and source limitations in the discrepancy report.
