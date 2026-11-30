-- Rebuild candidate project points and cross-sections using the workflow from 20b.
-- Configure existing tables, the ID sequence and distances below.
-- Distances assume compatible projected geometry coordinates measured in metres.
DO LANGUAGE plpgsql $$
DECLARE
  riv_tbl_src regclass := 'training.riv_cl_merged'::regclass;
  project_tbl_dest regclass := 'training.cand_projects'::regclass;
  population_tbl regclass := 'public.populations'::regclass;
  project_id_seq regclass := 'training.cand_projects_id_seq'::regclass;

  chainage_interval double precision := 500;
  min_reach_length double precision := 1000;
  population_distance double precision := 5000;
  cross_section_half_width double precision := 200; 
  cells_per_km2 double precision := 116.2; -- Cell count per square kilometre
  specific_flow_per_km2 double precision := 0.07; -- Flow per square kilometre of catchment
  affected_rows bigint;
BEGIN
  EXECUTE format('DELETE FROM %s', project_tbl_dest);
  EXECUTE format('ALTER SEQUENCE %s RESTART WITH 1', project_id_seq);

  -- Create chainage points, excluding points near population geometries.
  -- M stores the inflowing cell count. Divide by cells_per_km2 for catchment area
  -- in km2, then multiply by specific_flow_per_km2 to calculate q_d.
  EXECUTE format($sql$
    INSERT INTO %s (rcl_id, point_geom, chainage, q_d)
    WITH sq AS (
      SELECT rcl_id,
             (dp).geom AS geom,
             round(ST_LineLocatePoint(riv_geom, (dp).geom)
                   * ST_Length(riv_geom)) AS chainage,
             ST_M((dp).geom) / $4 * $5 AS q_d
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
      SELECT 1 FROM %s AS p
      WHERE ST_DWithin(sq.geom, p.geom, $3)
    )
  $sql$, project_tbl_dest, riv_tbl_src, population_tbl)
  USING chainage_interval, min_reach_length, population_distance,
        cells_per_km2, specific_flow_per_km2;

  GET DIAGNOSTICS affected_rows = ROW_COUNT;
  RAISE NOTICE 'Inserted % candidate project points into %', affected_rows, project_tbl_dest;

  -- Create cross-sections at the elevation and SRID of each project point.
  -- Materialize offsets once per river reach that has candidate points (PostgreSQL 12+).
  EXECUTE format($sql$
    WITH reach_offsets AS MATERIALIZED (
      SELECT rcz.id AS rcl_id,
             ST_Force2D(ST_OffsetCurve(rcz.geom, $1)) AS left_geom,
             ST_Force2D(ST_OffsetCurve(rcz.geom, -$1)) AS right_geom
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
END $$;

-- Optional maintenance and inspection: run separately, using project_tbl_dest above.
-- VACUUM FULL training.cand_projects;
-- SELECT * FROM training.cand_projects ORDER BY id;
