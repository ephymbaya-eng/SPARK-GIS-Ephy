# SPARK-GIS SQL library

This Git `Scripts` folder is the maintained working library for hydropower GIS preparation, screening and engineering studies. The OneDrive originals remain a source/reference copy; ongoing edits should be made here. Consolidation preserved SQL bytes and filenames, including existing uncommitted work. No SQL was executed or corrected.

## Find a script

[QGIS Python tools](qgis_python_tools/README.md) contains standalone Processing tools, including approximate MERIT raster-to-ZM river extraction, separately from the SQL workflows below.

| Folder | Use |
|---|---|
| `0_SPARK-GIS_screen_tools` | Candidate sites, reservoirs, tunnels and project summaries |
| `1_SPARK-GIS_pfs_tools` | Dam solids, waterways, profiles, lining and access calculations |
| `2_SPARK-GIS_data_preparation` | Rivers, contours, exclusions and geometry preparation |
| `3_SPARK-GIS_utilities` | Database administration, spatial helpers and KML export |
| `8_experiments` | Sketchpads, proofs of concept and excavation experiments; original sandpit grouped separately |
| `9_archive` | The existing local OLD reservoir script |

[CATALOGUE.md](CATALOGUE.md) lists all 97 original scripts, their origins, current locations, schema mentions, purposes, related workflows and review status. There are 61 SQL files here: the original 14 plus 47 imports. The 36 OneDrive `999_superceded` files remain external and are linked in the catalogue. External links require access to the original OneDrive location on this computer.

[consolidation-inventory.json](consolidation-inventory.json) records original absolute and relative paths, destination mappings, original byte lengths, SHA-256 hashes, detected operations and the Git status before consolidation. Hashes describe this consolidation baseline, not future revisions.

## Workflow and prerequisites

These are manually selected SQL scripts for a PostgreSQL database with PostGIS. The 3D dam operations also require the SFCGAL-backed functions used by the scripts, including the available `CG_*`/`ST_*` variants. Check installed function signatures and geometry support in the target database; this folder does not provision a complete database or specify a tested version combination.

Use a SQL client such as DBeaver. Prepare the relevant river and contour layers first, then choose a project-specific screening sequence or individual engineering calculation. There is no bulk runner: numeric prefixes indicate workflow families, not a safe instruction to execute every file in order. Some files contain several independent editor snippets.

For PNG screening, the existing `20p`, `21p`, `22p` and `23p` files are navigation starting points. They are not a validated end-to-end pipeline: the `23p` query still uses older reservoir column names. The callable `trusan.make_dam_geom(dam_id integer)` in `1_SPARK-GIS_pfs_tools/35_02 make_dam_geom; define function.sql` is the starting point for the current dam workflow. Its input parameters are stored in `trusan.dams_cl`, and results go to `trusan.dams_polysurfs`. The associated table-creation script targets `public`, so schema alignment is required before use.

Existing database inputs include project contours, river centrelines with elevation/measurement values, candidate tables, population/protected-area layers, and engineering tables. Costing uses an external `tunnel_table`; waterways and lining calculations require their own existing tables. Definitions for many inputs, sequences and helper functions are outside this library.

Inspect each script's schema, unqualified table names/search path, IDs, coordinate system, elevation units, contour interval, flow conversion and cost assumptions before selecting statements to run. Distances expressed as metres assume suitable coordinate units. `ST_SetSRID` assigns a coordinate-system label; it does not transform coordinates.

## Project variants and compatibility

Generic scripts remain at the top level of each workflow folder. Project variants with `b`, `p`, or `t` filename suffixes live in that workflow's `project_specific/` subfolder. For example, `0_SPARK-GIS_screen_tools/23 calc cand_summary.sql` is separate from `0_SPARK-GIS_screen_tools/project_specific/23b summary; cand_projects.sql`. This organization preserves SQL contents; generic scripts may still have project-specific defaults that need configuring. Experiments and archives retain their existing locations.

Suffixes often correspond to schema usage: `p` files commonly reference `png`, `b` files `balui`, and `t` files `trusan`. They are not version numbers or a guarantee of schema consistency; inspect actual statements. Unqualified names depend on the database search path, and some files mix schemas.

| Related tools | Material differences retained |
|---|---|
| Candidate generation `20p` / `20b` / `20t` | Approximately 500 / 1,000 / 400 m site spacing; protected-area versus population exclusions; different river inputs and cross-section widths |
| Reservoirs `21p` / `21b` / `21t` | PNG and Balui use `res_z` and `res_cl_geom`; older Trusan code uses `z` and `element_geom`. PNG uses materialized intermediate queries and a bounding-box filter. Balui enables village exclusions that PNG comments out. Volume assumptions differ and must be reviewed before aggregation. |
| Tunnels `22p` / `22t` / `22b` | PNG and Trusan select one highest-head option per site; Balui stores multiple options in `cand_tunnels` and estimates diameters and costs. Search radii and flow inputs differ. |
| Dam `35p` / current `35_02` | Older PNG anonymous block versus callable Trusan function with additional geometry checks and vertical top-face support. Old `rock_bgl` expects nonpositive offsets; the current function expects nonnegative depth and shifts rock down internally. Do not transfer signed values directly. |
| Waterway `51t` / `52t` | Simple endpoint elevation interpolation versus intermediate constraints and explicit vertical drop shafts |

## Known issues retained for later review

These are observations from source inspection, not a complete functional audit. Nothing listed here was fixed during consolidation.

- `20b calc cand_projects.sql`: four INSERT target columns but only three SELECT values.
- `21b calc cand_reservoirs.sql`: missing comma before the volume expression.
- `22b calc_tunnels.sql`: final filter uses `gh`, while the query exposes `tunnel_gh`; review against the external `tunnel_table` definition rather than assuming an intended binding.
- `23p window fn; cand_reservoirs crest length and dam height.sql`: uses `z` and `element_geom`, unlike the current PNG reservoir writer.
- `35t RUN make_dam_geom .sql`: calls `make_dam_geom(2, -10)`, incompatible with the included single-argument function. An external overload would be needed; none is defined in the inventoried SQL.
- `sandpit/36 RUN make_dam_geom_w_spill.sql`: calls a function whose definition is not present in the inventoried SQL. Retained as an experiment requiring compatibility review.
- `53t steel_lining_check UPDATED.sql`: combines Trusan waterways/results with Balui contours. Confirm the intended terrain source before reuse.
- `23t create cand_outputs view .sql`: filters to one reservoir row per project before its window SUM, so `max_vol` is not a sum over all original elevation slices.
- `22p calc_tunnels.sql`: `kw_m` references `tunn_mw` in the same UPDATE that assigns it, so it uses the pre-update value. Review this calculation before relying on the output.

Many scripts DELETE and rebuild results, reset sequences, UPDATE geometry, DROP/CREATE tables or views, or run VACUUM FULL. Sketchpads also contain writes. The inventory's operation flags are a simple text scan, not a SQL parser or a guarantee of read-only behaviour. No script should be classified as safe solely from its filename or folder.

## Consolidation boundaries

The OneDrive source and its historical archive were left unchanged. DBeaver's existing project link still points to OneDrive; it is a reference location, not an automatically synchronised copy of this library. No project configuration, SQL interface or database object was changed. Existing Git edits were preserved, including the already-deleted root-level `35p` file; an imported copy now lives in the prefeasibility folder. No files were staged, committed or pushed.

Verification checks the 61 destination hashes and filenames, all 83 unchanged OneDrive originals, the 36 external archive references, catalogue links, and the DBeaver project-file hash against the recorded baseline. Functional validation remains future work against a suitable database.
