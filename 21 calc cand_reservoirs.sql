-- Rebuild candidate reservoirs from project cross-sections and contours, based on 21b.
-- Configure existing tables and the ID sequence below. Defaults retain 21b's png layers.
-- Geometry coordinates and contour elevations must use compatible metre units.
DO LANGUAGE plpgsql $$
DECLARE
  project_tbl_src regclass := 'png.cand_projects'::regclass; 
  contour_tbl_src regclass := 'png.project_contours'::regclass;
  reservoir_tbl_dest regclass := 'png.cand_reservoirs'::regclass;
  reservoir_id_seq regclass := 'png.cand_reservoirs_id_seq1'::regclass;
  exclusion_tbl regclass := 'png.protected_areas_png'::regclass;
  riv_tbl_src regclass := 'png.riv_cl_merged'::regclass;

  contour_interval double precision := 10;
  reservoir_side_offset double precision := -0.1;
  affected_rows bigint;
BEGIN
  EXECUTE format('DELETE FROM %s', reservoir_tbl_dest);
  EXECUTE format('ALTER SEQUENCE %s RESTART WITH 1', reservoir_id_seq);

  -- Intersect 2D cross-sections with contours, split contours and form reservoir polygons.
  EXECUTE format($sql$
    WITH sections AS (
      SELECT cp.id AS cp_id, cp.rcl_id, ST_Force2D(cp.xs_geom) AS xs_geom2d
      FROM %s AS cp --where rcl_id = 101
    ), intersections AS (
      SELECT s.*,
             pc.geom AS cont_geom,
             ST_Intersection(s.xs_geom2d, pc.geom) AS int_geom
      FROM sections AS s
      JOIN %s AS pc ON ST_Intersects(pc.geom, s.xs_geom2d)
      WHERE ST_GeometryType(ST_Intersection(s.xs_geom2d, pc.geom)) = 'ST_MultiPoint'
    ), split_contours AS (
      SELECT i.*,
             ST_ZMax(cont_geom) AS res_z,
             CASE
               WHEN ST_IsRing(cont_geom)
                 THEN ST_Split(ST_MakePolygon(cont_geom), xs_geom2d)
               ELSE ST_Split(cont_geom, xs_geom2d)
             END AS split_geom
      FROM intersections AS i
    ), pieces AS (
      SELECT s.*, (ST_Dump(split_geom)).geom AS piece_geom
      FROM split_contours AS s
    ), polygons AS (
      SELECT cp_id, rcl_id, res_z, xs_geom2d,
             CASE
               WHEN ST_GeometryType(piece_geom) = 'ST_Polygon' THEN piece_geom
               WHEN ST_GeometryType(piece_geom) = 'ST_LineString'
                 AND ST_Equals(
                   ST_Collect(ST_StartPoint(piece_geom), ST_EndPoint(piece_geom)),
                   int_geom
                 )
                 THEN ST_MakePolygon(ST_AddPoint(piece_geom, ST_StartPoint(piece_geom)))
             END AS res_geom
      FROM pieces
    )
    INSERT INTO %s
      (rcl_id, cp_id, res_z, res_area, res_geom, res_cl_geom, res_crest_len, res_vol)
    SELECT rcl_id, cp_id, res_z, round(ST_Area(res_geom)), res_geom,
           (ST_Dump(ST_Intersection(xs_geom2d, res_geom))).geom,
           ST_Length(ST_Intersection(xs_geom2d, res_geom)),
           round((
             coalesce(lag(ST_Area(res_geom), 1)
               OVER (PARTITION BY cp_id ORDER BY res_z ASC), 0.0)
             + ST_Area(res_geom)
           ) / 2 * $1) AS res_vol
    FROM polygons
    WHERE res_geom IS NOT NULL
      AND ST_Intersects(res_geom, ST_OffsetCurve(xs_geom2d, $2))
  $sql$, project_tbl_src, contour_tbl_src, reservoir_tbl_dest)
  USING contour_interval, reservoir_side_offset;

  GET DIAGNOSTICS affected_rows = ROW_COUNT;
  RAISE NOTICE 'Inserted % candidate reservoirs into %', affected_rows, reservoir_tbl_dest;

  -- Preserve 21b's interval-volume calculation; res_vol is not a cumulative sum.
  -- Remove reservoirs intersecting protected areas, transformed to the reservoir SRID.
  EXECUTE format($sql$
    DELETE FROM %s AS cr
    WHERE EXISTS (
      SELECT 1 FROM %s AS pa
      WHERE ST_Intersects(cr.res_geom, ST_Transform(pa.geom, ST_SRID(cr.res_geom)))
    )
  $sql$, reservoir_tbl_dest, exclusion_tbl);

  GET DIAGNOSTICS affected_rows = ROW_COUNT;
  RAISE NOTICE 'Removed % candidate reservoirs intersecting protected areas in %', affected_rows, exclusion_tbl;

  -- Remove perched polygons that do not intersect any river line.
  EXECUTE format($sql$
    DELETE FROM %s AS cr
    WHERE NOT EXISTS (
      SELECT 1 FROM %s AS rcm
      WHERE ST_Intersects(cr.res_geom, rcm.geom)
    )
  $sql$, reservoir_tbl_dest, riv_tbl_src);

  GET DIAGNOSTICS affected_rows = ROW_COUNT;
  RAISE NOTICE 'Removed % candidate reservoirs without a river intersection', affected_rows;
END $$;
