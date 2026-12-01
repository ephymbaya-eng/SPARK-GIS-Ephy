-- Rebuild candidate project points and cross-sections using the workflow from 20b.
-- Configure existing tables, the ID sequence and distances below.
-- Distances assume compatible projected geometry coordinates measured in metres.
DO LANGUAGE plpgsql $$
DECLARE
  riv_tbl_src regclass := 'tutoh.riv_cl_merged'::regclass; -- CHANGE: source ZM river reaches.
  project_tbl_dest regclass := 'tutoh.cand_projects'::regclass; -- CHANGE: output table.
  exclusions_tbl regclass := 'tutoh.exclusions_buffer'::regclass; -- CHANGE: polygons in buffer_geom.
  project_id_seq regclass := 'tutoh.cand_projects_id_seq'::regclass; -- CHANGE: output ID sequence.

  chainage_interval double precision := 500; -- CHANGE: spacing between candidate points (m).
  min_reach_length double precision := 1000; -- CHANGE: minimum river length (m), exclusive.
  cross_section_half_width double precision := 200; -- CHANGE: offset on each side (m).
  cells_per_km2 double precision := 1; -- CHANGE: use 1 when river M already stores catchment area (km2).
  specific_flow_per_km2 double precision := 0.12; -- CHANGE: flow per km2 of catchment at design flow (Q_d).
  affected_rows bigint;
BEGIN
  EXECUTE format('DELETE FROM %s', project_tbl_dest);
  EXECUTE format('ALTER SEQUENCE %s RESTART WITH 1', project_id_seq);

  -- Create chainage points outside the buffered exclusion geometries.
  -- M stores the inflowing cell count. Divide by cells_per_km2 for catchment area
  -- in km2, then multiply by specific_flow_per_km2 to calculate q_d.
  EXECUTE format($sql$
    INSERT INTO %s (rcl_id, point_geom, chainage, q_d)
    WITH sq AS (
      SELECT rcl_id,
             (dp).geom AS geom,
             round(ST_LineLocatePoint(riv_geom, (dp).geom)
                   * ST_Length(riv_geom)) AS chainage,
             ST_M((dp).geom) / $3 * $4 AS q_d
      FROM (
        SELECT rcz.id AS rcl_id,
               ST_DumpPoints(ST_LineInterpolatePoints(
                 rcz.geom, $1 / ST_Length(rcz.geom)
               )) AS dp,
               rcz.geom AS riv_geom
        FROM %s AS rcz
        WHERE rcz.length_2d > $2
      ) AS points
    )
    SELECT sq.rcl_id, sq.geom, sq.chainage, sq.q_d
    FROM sq
    WHERE NOT EXISTS (
      SELECT 1 FROM %s AS ex
      WHERE ST_Intersects(sq.geom, ex.buffer_geom)
    )
  $sql$, project_tbl_dest, riv_tbl_src, exclusions_tbl)
  USING chainage_interval, min_reach_length,
        cells_per_km2, specific_flow_per_km2;

  GET DIAGNOSTICS affected_rows = ROW_COUNT;
  RAISE NOTICE 'Inserted % candidate project points into %', affected_rows, project_tbl_dest;

  -- Create cross-sections at the elevation and SRID of each project point.
  -- Materialize offsets once per river reach that has candidate points (PostgreSQL 12+).
  EXECUTE format($sql$
    WITH reach_offsets AS MATERIALIZED (
      SELECT rcz.id AS rcl_id,
             ST_Force2D(ST_OffsetCurve(rcz.geom, $1)) AS left_geom,
             ST_Force2D(ST_OffsetCurve(rcz.geom, -($1::double precision))) AS right_geom
      FROM %2$s AS rcz
      WHERE EXISTS (
        SELECT 1 FROM %1$s AS cp WHERE cp.rcl_id = rcz.id
      )
    )
    UPDATE %1$s AS cp
    SET xs_geom = ST_SetSRID(ST_Force3D(ST_MakeLine(
      ST_ClosestPoint(ro.left_geom, cp.point_geom),
      ST_ClosestPoint(ro.right_geom, cp.point_geom)
    ), ST_Z(cp.point_geom)), ST_SRID(cp.point_geom))
    FROM reach_offsets AS ro
    WHERE ro.rcl_id = cp.rcl_id
  $sql$, project_tbl_dest, riv_tbl_src)
  USING cross_section_half_width;

  GET DIAGNOSTICS affected_rows = ROW_COUNT;
  RAISE NOTICE 'Updated % candidate project cross-sections in %', affected_rows, project_tbl_dest;

  -- Also remove projects whose cross-section intersects a buffered exclusion.
  EXECUTE format($sql$
    DELETE FROM %s AS cp
    WHERE EXISTS (
      SELECT 1 FROM %s AS ex
      WHERE ST_Intersects(cp.xs_geom, ex.buffer_geom)
    )
  $sql$, project_tbl_dest, exclusions_tbl);

  GET DIAGNOSTICS affected_rows = ROW_COUNT;
  RAISE NOTICE 'Removed % candidate projects with excluded cross-sections', affected_rows;
END $$;

-- Optional maintenance and inspection: run separately, using project_tbl_dest above.
-- VACUUM FULL training.cand_projects;
-- SELECT * FROM training.cand_projects ORDER BY id;
