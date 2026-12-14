<p align="center">
  <img src="assets/readme/Paperico_Visuals_Tilted.jpg" width="100%" alt="Paperico 1.4 visual overview — unified library, bilingual reader, method groups, literature relations graph and chemistry reactions library.">
</p>

<p align="center">
  <img src="./assets/readme/hero.en.svg" width="100%" alt="Paperico — a local-first, bring-your-own-key native macOS paper reading workbench.">
</p>

<div align="center">

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Release](https://img.shields.io/badge/download-v1.4.0-0A84FF)](https://github.com/juliusloon/paperico/releases)

English · [简体中文](README.md)

</div>

## What is Paperico

Paperico is a native macOS app for deep-reading research papers. Import a PDF, let MinerU
recover its structure, then read original and translation side by side with a logic-chain
outline, method cards, inline body editing, a chemistry molecule/reaction workbench, a
literature-relations graph and full-height continuous PDF reading. Ask questions with
selections, methods, figures or chemical evidence attached; valid block citations jump
straight back to their evidence.

Your library lives in your own sandbox, API keys stay in the macOS Keychain, and the app
connects directly to the services you configure. **Local-first, bring-your-own-key, no relay
server.**

<p align="center">
  <img src="assets/readme/Paperico_Homepage.jpg" width="100%" alt="Paperico's unified library home view: project sidebar and domain distribution ring on the left, Papers/Relations/Reactions view switchers at the top, and paper rows with reading progress rings and molecule/reaction badges.">
</p>

## Why it's different

Ordinary PDF readers optimize *viewing a document*. Paperico restructures the paper into a
logic chain of typed blocks with stable ids — one coordinate system shared by the outline,
the translation, chat citations, method cards and annotations.

- **Structure, not pages.** MinerU recovers headings, paragraphs, figures, tables and
  equations with their positions (with table `colspan` sanitization and captionless-figure
  linking); front matter, references and publisher boilerplate are separated out. You read
  a re-typeset bilingual surface — serif body, offline KaTeX — with inline body editing
  (edit text, translations, captions, LaTeX, merge/split/retranslate blocks) next to a
  logic-chain outline and margin evidence rail, and every jump lands on the exact block or
  full-height PDF region.
- **Complete translation, aligned to the source.** Short papers use one streaming LLM
  request; long papers are translated in bounded batches before a full-paper request
  produces the TL;DR, contributions, difficulty estimate and method index, with optional
  per-role LLM overrides for translation, summary, chat and notes (note synthesis clamps
  reasoning effort to keep output budget). Block ids, source anchors, anchor recall and
  completeness are strictly validated alongside deterministic JSON quote repair. Saved
  complete responses recover locally without a model call; continuing an interrupted
  long-paper task reuses validated batches and generates only the unfinished parts.
- **Answers pinned to evidence.** Attach a selection, figure, method card or molecule/reaction
  to the question; replies cite block ids that jump straight back to their source paragraph or
  flash the region in the original PDF. Method entities merge across the whole library
  into persistent groups you curate — rename, regroup, delete — and every new paper is
  analyzed against your curated index, so one card lists every paper and paragraph where
  a method appears; truncated note drafts can be continued in one click.
- **Chemistry workbench & literature relations.** The AI model recommends recognition ranges
  from text and captions, and you preview and confirm physical PDF pages or single-molecule
  crops before anything is sent to `MinerU.Chem` (alongside inline text extraction and a
  built-in catalyst dictionary). Local RDKit computes SVG depictions, canonical SMILES and
  formulas, powering a cross-paper Reactions Library with SMARTS/SMILES substructure search
  and a native Liquid Glass literature-relations graph backed by shared molecules, methods,
  domains and evidence-checked upstream/downstream links.
- **Local-first, BYOK, built to survive.** The pipeline checkpoints cloud and chemistry tasks,
  continues queued jobs without re-uploading, reconciles jobs interrupted by a restart, dedups
  imports by content hash and keeps a restorable trash — while library files stay in the
  sandbox and all four credentials live in Keychain. Closing the window keeps the app,
  pipelines and MCP running in the background until `⌘Q`; parsing and AI requests send
  content directly to your configured services.
- **Your library speaks MCP.** An opt-in localhost server in Settings → MCP gives any
  Streamable-HTTP client 11 read-only tools (including `get_chemistry`) plus 6 per-paper
  resource kinds: metadata, brief, bilingual blocks, chat, notes and chemistry. The bearer
  token lives in the Keychain, reads never trigger paid calls, and trash stays sealed off.

| | PDF reader / translation plugin | Chat-with-PDF service | Paperico |
|---|---|---|---|
| Reading surface | fixed pages, overlay translation | snippet viewer | re-typeset bilingual reader + full-height PDF + inline body editor, block-accurate jumps |
| Paper understanding | — | per-file chat | TL;DR, contributions, difficulty, logic chain, method index |
| Q&A evidence | — | page-level at best | block-id citations → paragraph, chemical evidence or PDF region |
| Chemistry & reactions | — | — | confirm-before-submit OCSR + local RDKit/substructure search + reaction/molecule library |
| Across papers | — | — | merged method groups + Liquid Glass relations graph + reactions library |
| Notes & exports | manual copying | manual copying | synthesized Markdown notes (with continuation), BibTeX/RIS, SDF/SMI/CSV/TSV/JSON |
| AI agent access | — | — | read-only MCP server: 11 tools + 6 paper resource kinds, localhost + Keychain token |
| Data & models | local files | vendor cloud | sandbox + Keychain, your own endpoints (with per-role overrides) |

<p align="center">
  <img src="assets/readme/Paperico_Reading.jpg" width="100%" alt="Paperico's bilingual reader: logic-chain outline and floating navigation on the left, re-typeset bilingual text with offline KaTeX, floating inline-editing toolbar and margin molecule badge in the center, and paper brief plus persistent evidence chat on the right.">
</p>

## What you get

- **Unified Library** — shared project/domain sidebar and domain distribution ring across three lenses (**Papers**, **Relations**, **Reactions**); search (including molecule labels, formulas and SMILES), sorting, bulk moves, PDF deduplication, Zotero import, plus **BibTeX (`.bib`)**, **RIS (`.ris`)** and batch **Markdown note (`.md`)** exports.
- **Tasks & per-role models** — a pending/failed queue with stop, reparse and retranslate; override endpoint, model and parameters per role (`translation`, `summary`, `chat`, `notes`).
- **Bilingual reader & inline body editor** — original and translation, logic-chain outline, margin molecule/reaction evidence rail, full-height continuous PDFKit reading with saved progress; edit text/translations/captions/LaTeX inline, merge/split/toggle-heading/delete/undo or retranslate selected blocks, and customize reader shortcuts (defaults `⌥L`, `⌥R`, `⌥2`, `⌥1`).
- **Chemistry workbench & reactions library** — model-recommended scope with page/crop confirmation before `MinerU.Chem` submission, optional independent Chem Key, persistent task recovery, built-in catalyst dictionary, local RDKit SVG/SMILES/substructure search, chemical vs. computational reaction records, and `.sdf` / `.smi` / `.csv` / `.tsv` / `.json` export.
- **Literature relations** — multi-project/multi-domain membership, native Liquid Glass graph and list views linking shared molecules, methods and domains, plus reviewable upstream/downstream inferences grounded in source evidence.
- **Evidence chat** — attach selections, methods, figures or chemical records; citations locate their source paragraph or PDF position, with opt-in library-wide search.
- **Method groups** — persistent groups for the cross-paper method index (eight presets, drag between groups, duplicate-name checks); your curated identities steer how new papers are analyzed.
- **Notes** — synthesize selected messages into Markdown notes, continue truncated drafts in one click, and export individually or in batch.
- **Trash** — deleting preserves PDFs, extracted content, chemistry data, conversations and notes until you restore or permanently delete them.
- **MCP** — opt-in localhost access with 11 read-only tools (including `get_chemistry`), 6 resource kinds and figures; copy client configuration from settings. See the [connection guide](docs/mcp.md).
- **Native desktop** — Liquid Glass, light/dark appearance, accent colors, offline KaTeX and RDKit rendering, closing the window (`❌` / `⌘W`) keeps the app running in the background until `⌘Q` (reopen via Dock or `⌘1`–`⌘4`), and an About page with opt-in update checks.

See the [release notes](docs/releases/v1.4.0.md) and the [architecture review](docs/architecture.md).

<p align="center">
  <img src="assets/readme/Paperico_Methods.jpg" width="100%" alt="Paperico's cross-paper method groups view: eight preset method groups and a method distribution ring on the left, paired with searchable cross-paper method entries, definitions, paper links and category pills on the right.">
</p>

## Run

**Install:** download `Paperico-1.4.0.dmg` from the
[latest release](https://github.com/juliusloon/paperico/releases), drag Paperico into
Applications and replace any older copy. The DMG is not Developer ID signed or notarized;
distribution signing options are described in the [macOS development guide](macos/README.md).

**Build from source** — requires Xcode 26+; the app supports macOS 15+ (Liquid Glass on
macOS 26+, system materials on older versions). Verified on macOS 27 / Xcode 27,
Apple Silicon:

```bash
git clone https://github.com/juliusloon/paperico.git
cd paperico
./script/build_and_run.sh
```

The script builds and opens the app and selects a standard-path Xcode if Command Line Tools
are currently selected. You can also open `macos/Paperico.xcodeproj` and run the Paperico
scheme on My Mac. The Codex Run action uses the same script.

First session:

1. Import PDFs into the library — papers are kept locally even before any service is configured.
2. In Settings → AI Model, save your model endpoint, model ID and API key, then test connectivity; optionally override parameters per role (`translation`, `summary`, `chat`, `notes`).
3. In Settings → PDF Parser, configure a MinerU cloud token or your self-hosted MinerU Gradio endpoint, and optionally save a separate Chem Key.
4. Start pending papers from the processing tasks sheet; in the reader, confirm recommended pages or molecule crops for chemistry recognition, or toggle inline body editing.
5. While reading, click evidence citations or margin chemistry badges to jump to their blocks or full-height PDF positions; switch workspace views with `⌘1`–`⌘4`.
6. Optionally enable Settings → MCP to let external assistants read the library read-only; closing the window (`❌` / `⌘W`) keeps Paperico and MCP running in the background until you quit with `⌘Q` (click the Dock icon to reopen).

**Local-first does not mean offline AI.** Cloud MinerU receives your PDF; the model endpoint
receives the text and conversation context needed for each task. The app connects directly
to your configured services. Paperico does not operate a relay.

### Library-aware chat (optional)

“Allow chat to reference the library” is off by default. While off, chat reads only the current paper.
When enabled, the assistant may send other papers' compact briefs or original blocks to your configured
model service. Chat shows the number of papers consulted and library queries made in the current turn.

After testing connectivity in Settings, tool-capable models can use five read-only library tools, with
at most 3 tool rounds, 8 calls and 24,000 characters of tool context. These tools work with MCP disabled
and do not modify papers or notes. Unsupported or unverified providers use local keyword ranking to
select up to 4 paper briefs, followed by one answer-generation request. If a previously supported provider
rejects tools, the turn fails visibly; the next question uses compatible retrieval.

Validated citations distinguish papers, methods and evidence. Cross-paper evidence opens a source card
with an action to open and locate the paper, then return to the original conversation. Sources must have
been supplied to the model in the current turn. See the [acceptance guide](macos/scripts/e2e/README.md)
for opt-in citation evaluation; real PDFs and generated reports remain local.

### Migrate from Zotero

For Zotero 7–10:

1. Export a collection using **BibTeX**.
2. Enable **Export Files** and retain the `.bib` and PDF folder structure.
3. In Paperico's library, choose **Import Zotero export**, the folder and a destination project.

Import reads local files without network calls or modifying Zotero. Paired metadata is treated as manual authority.
Duplicate PDFs or identifiers are skipped; unmatched entries and invalid attachments appear in the result summary.
When services are configured, subsequent parsing and analysis use the normal service data flow.

## How it works

<p align="center">
  <img src="./assets/readme/pipeline.en.svg" width="100%" alt="The Paperico pipeline in five stages — import a PDF with SHA-256 deduplication, parse it with MinerU into typed blocks with positions, run streaming LLM analysis that produces translation, roles, methods and a TL;DR, translating long papers in bounded batches before a full-paper summary, read and ask with evidence citations that jump back to the exact block or PDF region, and turn selected answers into Markdown notes — all feeding one local sandboxed library with an opt-in read-only MCP server.">
</p>

| Directory | Responsibility |
|---|---|
| `macos/Paperico/App/` | Startup, dependency injection, routing, themes and native window lifecycle |
| `macos/Paperico/Stores/` | Separate settings, project, paper, reader, chat and MCP state |
| `macos/Paperico/Core/` | Persistence, job gates, pipeline, chemistry workflows, service clients and export formatters |
| `macos/Paperico/Pages/`, `Components/` | Pages, reader, relations graph, reactions library and reusable controls |
| `macos/Paperico/Resources/`, `reader-renderer/` | Offline KaTeX/RDKit assets, catalyst dictionary and reader/body-editor scripts |
| `macos/MCP/` | Standalone read-only MCP server SwiftPM package |
| `macos/Tests/`, `macos/Package.swift` | Core and MCP tests without UI startup or external API calls |
| `script/` | Repository-level build, run and verification entrypoints |
| `docs/` | Current architecture and releases |

## Data and upgrades

The sandboxed app stores its library under:

```text
~/Library/Containers/com.paperico.native/Data/Library/Application Support/Paperico/
├── library.json          # versioned projects, papers, domains, hashes and trash records
├── knowledge/
│   └── entities.json     # cross-paper canonical molecule entities
├── pdfs/                 # original PDFs
├── papers/<id>/          # sources, blocks, entities, chat, notes and chem/ (revisions, recommendations, reactions)
├── mineru_output/<id>/   # extracted content and figures
├── analyses/<id>/        # raw analysis responses
└── logs/                 # optional diagnostics
```

Service configuration, appearance, reading progress and custom shortcuts use UserDefaults.
AI API keys, MinerU tokens, Chem keys and MCP tokens live in the unified protected macOS
Keychain record. Storage failures are surfaced; corrupt or newer-version indexes are not
silently replaced with an empty library.

1.4.0 upgrades the library to schema v3 (after the v2 upgrade in 1.1.0) and keeps a
pre-migration index backup. Older versions explicitly refuse to open schema v3 libraries.
Authors, year, venue and identifiers are recognized after new parsing; existing completed
papers can be backfilled via right-click or batch **Recognize Metadata**.

The unversioned native JSON index from the migration is compatible.
**The old backend SQLite library and Fernet credentials remain separate and are not
automatically converted.** Keep the old database and storage directory when upgrading.
Back up the entire native data directory, including trash-referenced files; credentials
require separate Keychain management.

## Validate and package

```bash
./script/check.sh                    # core tests and full app build
./script/check.sh --with-backend     # also backend tests, lint and DTO contract check (when the retired snapshot exists)
./script/build_and_run.sh --verify   # build, launch and verify the process
./macos/scripts/make_dmg.sh CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=
```

The DMG is written to `macos/build/`. You can package locally; GitHub Actions also runs CI
and builds release DMGs on version tags, preserving existing assets with the same names.
Default builds use ad-hoc signing and are not Developer ID signed or Apple notarized. See the [macOS development guide](macos/README.md)
for distribution signing options.

See [CONTRIBUTING.md](CONTRIBUTING.md) and [SECURITY.md](SECURITY.md).

[MIT](LICENSE) © 2026 juliusloon.
