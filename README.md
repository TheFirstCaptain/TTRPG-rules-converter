# PDF to Markdown workspace

Each project folder under `source-books/` holds one authoritative PDF, the conversion draft and review records, and an `output/` folder for the deliverables. The approved Markdown is stored in `output/markdown-conversion/` and the Obsidian vault in `output/obsidian-conversion/`. [AGENTS.md](AGENTS.md) describes the conversion and visual review workflow.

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

The independent final validator uses `check` for mechanical checks, then verifies reference destinations and evaluates source ambiguities. Its verdict goes in the report before the conversion agent promotes the checked draft to `output/markdown-conversion/*_Validated.md`.

## Phase 2: Build the Obsidian vault

Begin Phase 2 only after independent validation is complete and the approved Markdown has been promoted to `output/markdown-conversion/*_Validated.md`. Defer all Obsidian work, including previews and image selection, until then.

Use the validated Markdown from Phase 1 and the original PDF to generate the project's Obsidian folders. The Markdown supplies the searchable notes, and the PDF supplies the selected source images.

Run the separate exporter from the workspace root with Python 3.10 or newer:

```sh
python3 export_obsidian.py Warhammer
```

Open the project's `output/obsidian-conversion/` folder as a vault and start at `Rulebook.md`. The export builds subject notes, links from the source navigation, and an index of physical PDF pages. The source discrepancy report is included as a reference note.

For another project, pass its path relative to `source-books/`, such as `"Publisher/New Project"`. The exporter uses top-level navigation when the Markdown has it. An optional `obsidian-export.json` can specify chapter pages, more granular splits, and PDF images. Copy [the example configuration](templates/obsidian-export.example.json) into the project folder as `obsidian-export.json` and replace its sample headings, pages, and crops. Image crops are fractions of page width and height in `[x, y, width, height]` order, measured from the top left. Selected images are rendered with PDFKit and cropped using macOS `sips`.

For each image, `page` is the physical PDF page to render. An optional `target` uses its own physical `page` and Markdown `heading` to place the embed directly below that heading. Leave out `target` to embed at the source page anchor. For a multi-page table, list the crops in source order and give each part the same target beside the searchable transcription.

The exporter verifies links before publishing, preserves unrelated vault files, and protects edited generated files from replacement. Make source corrections in the parent project's consolidated Markdown so future exports include them.

When selecting images, prioritize maps and tables whose layout is difficult to preserve in Markdown. Include rules diagrams, illustrated examples, forms, flowcharts, reference cards, handouts, and puzzles when the visual layout matters. Include subject illustrations when they serve as a reference. Covers, decorative chapter openers, and other decorative artwork are opt-in. Keep map keys, table transcriptions, and form fields searchable alongside the images.

Carry image candidates forward from the Phase 1 checklist and record their selection or omission in the discrepancy report. Export from validated Markdown, open the vault in Obsidian, and check image placement, crop legibility, links inside tables, and the order of multi-page images. Record the reviewed export and source limitations in the discrepancy report.

## Native progress window

From the workspace root, launch the macOS dashboard:

```sh
swift progress.swift DC20
```

Choose a project and switch between Phase 1 and Phase 2. The window refreshes every two seconds using saved checklist rows, the export configuration and the vault manifest. Phase 1 shows whole-page verification progress, including the next queued pages. Phase 2 shows configured images, existing vault counts and live export activity. The final manual inspection remains documented in Progress.md.

Pause and Stop request a safe checkpoint. Resume clears the request. The exporter waits while paused and abandons unfinished staging on Stop. The conversion agent checks the control between review assignments and saves completed evidence before stopping. Resume after Stop requires asking the conversion agent to restart the saved queue (or rerunning the exporter). The dashboard can remain open independently of a run.

## Rulebook Converter macOS app

Run from the workspace root:

```sh
./launch-app.sh
```

This builds and opens `.build/Rulebook Converter.app`. After the first build,
double-click `Rulebook Converter.app` in the workspace root in Finder. The launcher
points to the built application. Rebuild after source changes using
`./build-app.sh`. The bundle uses the workspace in which it was built and the
Codex CLI and PATH captured during the build.

The build generates the macOS app icon from `app/Resources/AppIcon.png` and includes
it in the application bundle. Replace the PNG and rebuild to update the icon.

Choose an existing project or click New Conversion to select a PDF from your Mac or
iCloud Drive. Enter the project name to create a folder under `source-books/` and
copy the PDF with its original filename. The app opens Convert to Markdown, where
you can start the conversion manually. Start / Resume Conversion launches Codex
with the existing authentication, workspace sandbox,
and subagent support. The project checklist remains the durable review queue.
The saved checkpoint, report excerpts, and Codex activity update every two
seconds. Pause and Stop take effect at cooperative checkpoints. Closing the
window or quitting requests Pause and waits for managed workers to save and exit.
Reopen and select Start / Resume to continue. Avoid running a separate manual
review against a project while the app manages it.

Select Obsidian vault after Phase 1 validation to run the separate Phase 2
workflow. The Open Vault button opens an existing vault in Obsidian. For a newly
generated vault that Obsidian has not registered, use its Open folder as vault
option once and select the project's `output/obsidian-conversion/` folder. The
conversion and export logs are stored in each project's `.app-activity.log`.

## Repository layout and tests

- `app/Sources/` contains the AppKit application, typed project state, sidebar and detail views, backend client, and worker controller.
- `app/Resources/` contains the application icon and bundle metadata.
- `converter/` contains the Python project layout, Markdown parsing, review queue, progress tracking, Obsidian export and managed worker modules.
- `tools/` contains the Swift PDFKit harness and standalone progress dashboard.
- `scripts/` contains the build, launch and test commands. The familiar root-level commands remain available.
- `templates/` contains project review and export templates. All project content and run history live under `source-books/`.

Run the regression suite from the workspace root on macOS:

```sh
./scripts/test.sh
```

The suite uses disposable projects for project discovery and import, extraction and promotion paths, Markdown checks, vault generation, protected user edits, run controls, and fingerprint-specific review approval. It also type-checks the AppKit sources. Existing source books and approvals are retained.
