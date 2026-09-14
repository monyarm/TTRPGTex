# TTRPG LaTeX Library

A comprehensive LaTeX library for creating professional tabletop role-playing game (TTRPG) books and documents.

## Overview

This library provides a collection of LaTeX packages, styles, and Lua scripts designed to streamline the creation of TTRPG content. It includes utilities for data management, document formatting, and automated content processing.

## Components

### Core Style
- **ttrpg-core.sty**: Main style file providing the foundation for TTRPG document formatting

### TeX Modules
- **data-access.tex**: Data access and manipulation utilities
- **database.tex**: Database-like functionality for managing TTRPG content
- **handout.tex**: Handout document templates and formatting
- **print-helpers.tex**: Print optimization and helper functions

### Lua Scripts
- **bootstrap.lua**: Initialization and setup routines
- **ogl.lua**: Open Gaming License handling
- **parser.lua**: Content parsing utilities
- **scanner.lua**: Document scanning and processing
- **folder_counter.lua**: Automatic folder and section counting
- **xp.lua**: Experience point calculations and tables
- **utils.lua**: General utility functions
- **pdfkit.lua**: Minimal PDF reader/writer (xref streams, object streams, FlateDecode)
- **formfill.lua**: AcroForm fill → Calculate-JS → baked PDF pipeline
- **coc7-pulp.lua**: Call of Cthulhu 7e (Pulp) investigator-sheet driver

### Bundled Assets
- **templates/CoC7_Investigator_Sheet_Pulp_autocalc.pdf**: Chaosium's Pulp
  Cthulhu autocalc investigator sheet, used under the OneBookShelf Community
  Content program. See the adjacent `.LICENSE.txt`.

## Form filling

Pregen investigators are authored as JSON in a data directory (project-side,
default `data/pregen/`) and typeset with the `\pulpSheet{stem}` /
`\pulpSheets` commands. The pipeline loads the template AcroForm, runs the
sheet's own Calculate JavaScript through Node (`js/acroform_calc.mjs`), then
bakes the resulting values into a static PDF (hidden optional-content layers
are stripped) that `\includepdf` inserts raw. Requires
`lualatex --shell-escape` and `node` on `PATH`.

The `coc7-pulp` JSON schema:

- `attributes`: raw rolled values (pre-×5); the driver multiplies by 5.
- `luck`: starting Luck as shown on the sheet.
- `talents`: array of strings, one per row.
- `portrait`: optional image path for the portrait field (defaults to the
  driver's placeholder).
- `skills.occupation` / `.archetype` / `.personal`: skill name → **points
  allocated** on top of the skill's base %. Multi-slot skills are named with a
  trailing parenthetical, e.g. `"Art/Craft (Photography)"`. The personal pool
  (INT×2) is validated; occupation/archetype pools are not.
- `weapons`: ammo/malfunction default to `-`.

## Requirements

- LuaLaTeX (required for Lua script integration)
- Standard LaTeX packages (specific dependencies may vary by module)

## Usage

Include the core style file in your LaTeX document:

```latex
\usepackage{ttrpg-core}
```

Additional modules can be included as needed for specific functionality.

## Configuration

The `.latexmkrc` file provides build configuration for latexmk users.

## Purpose

This library was created to facilitate the production of custom TTRPG books, providing consistent formatting, automated content management, and specialized utilities for game design and publishing.

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.
