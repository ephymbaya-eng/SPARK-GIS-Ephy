# Repository Guidelines

## Project Structure & Module Organization

This directory is the maintained SPARK-GIS SQL library for hydropower studies. Edit this Git copy; OneDrive originals are reference material.

- `0_SPARK-GIS_screen_tools/`: candidate projects, reservoirs, tunnels, and summaries.
- `1_SPARK-GIS_pfs_tools/`: dam geometry and engineering calculations.
- `2_SPARK-GIS_data_preparation/`: rivers, contours, and exclusions.
- `3_SPARK-GIS_utilities/`: database administration and spatial helpers.
- `8_experiments/` and `9_archive/`: exploratory and historical SQL.

Keep project variants under each workflow's `project_specific/` directory. Consult `README.md` for prerequisites and known defects, and `CATALOGUE.md` for script provenance. Database inputs are external; there are no dedicated test or asset directories.

## Build, Test, and Development Commands

There is no build system, package installation, bulk runner, or automated test command. Use DBeaver to execute reviewed statements against PostgreSQL with PostGIS; some 3D operations also require SFCGAL functions.

- `git status --short`: inspect existing changes before editing.
- `git diff --check`: check tracked changes for whitespace errors.
- `SELECT postgis_full_version();`: inspect spatial extension versions in the target database.

Numeric filename prefixes group workflows; they do not define a safe execution sequence. Files may contain independent editor snippets.

## Coding Style & Naming Conventions

Preserve existing numeric prefixes and descriptive filenames. Suffixes `p`, `b`, and `t` commonly identify PNG, Balui, and Trusan variants; verify actual schemas. Use snake_case identifiers and explicit schema qualification. Match surrounding indentation; use two spaces for new blocks. Prefer uppercase SQL keywords and comments explaining units, inputs, and engineering assumptions. No formatter or linter is configured; avoid unrelated reformatting.

## Testing Guidelines

No testing framework or coverage threshold is defined. Validate changed statements on a disposable database copy with representative inputs. Compare row counts, geometry types/SRIDs, elevations, volumes, and costs as applicable. Exercise empty inputs and relevant boundary conditions. Record database versions, inputs, checks, and results; explicitly state when SQL was not executed.

## Commit & Pull Request Guidelines

History uses informal descriptive messages, without an enforced prefix convention. Write concise, action-oriented subjects naming the affected workflow. Keep changes focused. PRs should explain behavior changes, affected schemas, prerequisites, validation, and known limitations; link related issues where available.

## Database Safety & Documentation

Inspect DELETE, DROP, sequence resets, and table rebuilds before execution. Confirm search paths, coordinate units, and function signatures. Update catalogue links when moving scripts; preserve `consolidation-inventory.json` as the historical baseline. Preserve unrelated working-tree changes.

##Other
Do not make mistakes.  
Be brief in your responses so it can be read in one page unless there is a graphic. 
Do not add new table names unless explicitly asked. 
Subqueries should eb labelled sq, sqq, sqqq etc. to make it clear they are not tables (which can have any name). Put a comment after the sq explaining briefly what it is for. 
