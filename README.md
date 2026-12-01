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
- **facing-pages.tex**: Even-page and two-page facing-spread helpers
- **coc7-character.tex**: TeX accessors for the computed character statistics

### Lua Scripts
- **bootstrap.lua**: Initialization and setup routines
- **ogl.lua**: Open Gaming License handling
- **parser.lua**: Content parsing utilities
- **randomtable.lua**: CSV-driven dN and d66 random-table rendering
- **scanner.lua**: Document scanning and processing
- **folder_counter.lua**: Automatic folder and section counting
- **xp.lua**: Experience point calculations and tables
- **utils.lua**: General utility functions
- **pdfkit.lua**: Minimal PDF reader/writer (xref streams, object streams, FlateDecode)
- **formfill.lua**: AcroForm fill → Calculate-JS → baked PDF pipeline
- **coc7-pulp.lua**: Call of Cthulhu 7e (Pulp) investigator-sheet driver
- **coc7-character.lua**: Derives CoC7 / Pulp character statistics from
  creation data (see below)
- **recommendations.lua**: Shared Appendix N recommendations renderer
- **source-credits.lua**: Generic typed source-credit and bibliography renderer
- **comic-credits.lua**: Compatibility wrapper for legacy comic credits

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

## Facing pages

`\BeginFacingSpread` starts a group on a fresh even page, including when the
current even page already has content. Put the verso content first, separate it
from the recto content with `\newpage`, then close the group with
`\EndFacingSpread`. `\BeginEvenPage` also starts a fresh even page, except that
it does nothing when the current page is already even and empty.

## Random tables

`\RandomTable{csv}` renders the existing dN format. A d66 CSV uses its first
two data columns for integer d6 values and at least one remaining result
column. A typical header is `die1,die2,Result`; it must be followed by exactly
36 data rows, one for each pair of d6 values, with every row matching the
header's field count. Input order is ignored and output is sorted numerically
by the two dice. Header and result cells are emitted as TeX fragments, so LaTeX
macros pass through and literal table separators must be escaped (for example,
`\&`). Use it with `\RandomTable[die=d66]{csv}`.

## Character statistics (CoC7 / Pulp)

`lua/coc7-character.lua` turns character-*creation* data into finished
statistics for both rulesets at once, so an entry never states a final value.
Point all the macros at the entry currently being typeset; the scanner writes
each entry's JSON path to `\currentsource`, which `token.get_macro()` hands to
Lua.

    \cocSevenReferenceDir{data}          % where the rulebook data files live
    \cocStat{variant}{key}               % hp, mp, san, max_san, luck, mov, db, build
    \cocAttr{variant}{STAT}              % STR CON DEX INT SIZ POW APP EDU, after age
    \cocLabel{variant}{key}              % occupation, age, archetype, core, talents
    \cocHasLabel{variant}{key}           % "true"/"false", for conditionals
    \cocVariantLabel{variant}            % "Call of Cthulhu 7e", "Pulp Cthulhu", …
    \cocSkillRows{variant}               % whole skill list, emitted from Lua
    \cocWeaponRows                       % weapon rows with both percentages
    \cocWarningRows                      % rulebook warnings, emitted from Lua
    \cocWarningCount
    \ifcocPulp{then}{else}  \ifcocLabel{variant}{key}{then}{else}
    \ifcocWarnings{then}{else}

Variants are `base` (Call of Cthulhu 7e), `gaslight`, and `pulp`. Reference
content — skill defaults, occupations, pulp archetypes, pulp talents — is **not**
in the library. Occupation entries may list `aliases`, which matters because the
rulebooks cross-reference heavily ("Chauffeur – see Driver"); `M.set_reference_dir()` points it at the project's own `data/`
directory, and the files there are documented in the project's
`CHARACTER_DATA.md`. Keeping the tables with the project lets it own its
rulebook data and lets the build verify every character against it.

Two implementation notes worth knowing before extending it:

- Reference files are read once, eagerly, in `M.set_reference_dir()`. Reading
  them later would emit `\openin` dependency tokens into the middle of an
  `\edef` or `\ifx` comparison and corrupt it.
- `\ifcocPulp` and friends expand their argument before comparing with `\ifx`
  rather than using etoolbox's `\ifstrequal`, which compares `\detokenized`
  arguments and therefore cannot see through a macro.

## Source credits

`\sourceCredits[field]{dir,dir,...}` scans the given JSON directories and
reads the named field (default `sources`), falling back to legacy `comics`
records when needed. `\entrySourceCredit[field]` prints the credit line for the
entry currently being typeset, creators included. Records may provide `id`, `kind`, `title`, `issue`, `date`,
`publisher`, `creators`, `rights`, and `notes`. Legacy records using
`title`, `issues`, and `years` are merged by title; duplicate issue and year
ranges are normalized without inferring rights or public-domain status.

`\sourceBibliography{dir,dir,...}` renders the same records with their
available metadata. `\sourceCreditSpec{2-4,6}` formats one issue or year
range. The existing `\comicCredits` and `\comicCreditSpec` commands remain
available for `comics` data.

## Configuration

The `.latexmkrc` file provides build configuration for latexmk users.

## Purpose

This library was created to facilitate the production of custom TTRPG books, providing consistent formatting, automated content management, and specialized utilities for game design and publishing.

## License

This project is licensed under the MIT License - see the [LICENSE](LICENSE) file for details.
