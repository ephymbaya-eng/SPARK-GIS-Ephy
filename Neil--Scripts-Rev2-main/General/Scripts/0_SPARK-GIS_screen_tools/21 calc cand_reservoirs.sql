-- Rebuild candidate reservoirs from project cross-sections and contours, based on 21b.
-- Configure existing tables and the ID sequence below.
-- Geometry coordinates and contour elevations must use compatible metre units.
DO LANGUAGE plpgsql $$
DECLARE
  project_tbl_src regclass := 'tutoh.cand_projects'::regclass; -- CHANGE: script 20 output.
  contour_tbl_src regclass := 'tutoh.project_contours'::regclass; -- CHANGE: Z contours.
  reservoir_tbl_dest regclass := 'tutoh.cand_reservoirs'::regclass; -- CHANGE: output table.
  reservoir_id_seq regclass := 'tutoh.cand_reservoirs_id_seq'::regclass; -- CHANGE: output ID sequence.
  exclusion_tbl regclass := 'tutoh.exclusions_buffer'::regclass; -- CHANGE: polygons in buffer_geom.
  riv_tbl_src regclass := 'tutoh.riv_cl_merged'::regclass; -- CHANGE: river reaches.

  contour_interval double precision := 10; -- CHANGE: contour spacing (m) for interval volume.
  reservoir_side_offset double precision := -0.1; -- CHANGE: side probe offset (m); sign selects side.
  affected_rows bigint;
BEGIN
  -- Combined levels can have multipart reservoir and crest geometries.
  EXECUTE format('ALTER TABLE %s ALTER COLUMN res_geom TYPE geometry USING res_geom::geometry', reservoir_tbl_dest);
  EXECUTE format('ALTER TABLE %s ALTER COLUMN res_cl_geom TYPE geometry USING res_cl_geom::geometry', reservoir_tbl_dest);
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
      SELECT cp_id, rcl_id, res_z, xs_geom2d, int_geom,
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
    ), eligible_polygons AS (
      SELECT cp_id, rcl_id, res_z, res_geom,
             CASE
               -- The polygon closing edge can miss the section by subnanometres.
               -- Use the two actual contour crossings to retain the full crest.
               WHEN ST_NumGeometries(int_geom) = 2 THEN
                 ST_LineSubstring(xs_geom2d,
                   LEAST(
                     ST_LineLocatePoint(xs_geom2d, ST_GeometryN(int_geom, 1)),
                     ST_LineLocatePoint(xs_geom2d, ST_GeometryN(int_geom, 2))
                   ),
                   GREATEST(
                     ST_LineLocatePoint(xs_geom2d, ST_GeometryN(int_geom, 1)),
                     ST_LineLocatePoint(xs_geom2d, ST_GeometryN(int_geom, 2))
                   )
                 )
               ELSE ST_CollectionExtract(ST_Intersection(xs_geom2d, res_geom), 2)
             END AS crest_geom
      FROM polygons
      WHERE res_geom IS NOT NULL
        AND ST_Intersects(res_geom, ST_OffsetCurve(xs_geom2d, $2))
    ), level_geometries AS (
      -- One reservoir per project/elevation; union prevents overlapping areas counting twice.
      SELECT cp_id, rcl_id, res_z,
             ST_Multi(ST_UnaryUnion(ST_Collect(res_geom))) AS res_geom,
             ST_Multi(ST_CollectionExtract(ST_UnaryUnion(ST_Collect(crest_geom)), 2)) AS res_cl_geom
      FROM eligible_polygons
      WHERE ST_Length(crest_geom) > 0
      GROUP BY cp_id, rcl_id, res_z
    ), levels AS (
      SELECT *, ST_Area(res_geom) AS level_area
      FROM level_geometries
      WHERE ST_Length(res_cl_geom) > 0
    )
    INSERT INTO %s
      (rcl_id, cp_id, res_z, res_area, res_geom, res_cl_geom, res_crest_len, res_vol)
    SELECT rcl_id, cp_id, res_z, round(level_area), res_geom,
           res_cl_geom,
           ST_Length(res_cl_geom),
           round((
             coalesce(lag(level_area, 1)
               OVER (PARTITION BY cp_id ORDER BY res_z ASC), 0.0)
             + level_area
           ) / 2 * $1) AS res_vol
    FROM levels
  $sql$, project_tbl_src, contour_tbl_src, reservoir_tbl_dest)
  USING contour_interval, reservoir_side_offset;

  GET DIAGNOSTICS affected_rows = ROW_COUNT;
  RAISE NOTICE 'Inserted % candidate reservoirs into %', affected_rows, reservoir_tbl_dest;

  -- Preserve 21b's interval-volume calculation; res_vol is not a cumulative sum.
  -- Remove reservoirs intersecting buffered exclusions, transformed to the reservoir SRID.
  EXECUTE format($sql$
    DELETE FROM %s AS cr
    WHERE EXISTS (
      SELECT 1 FROM %s AS pa
      WHERE ST_Intersects(cr.res_geom, ST_Transform(pa.buffer_geom, ST_SRID(cr.res_geom)))
    )
  $sql$, reservoir_tbl_dest, exclusion_tbl);

  GET DIAGNOSTICS affected_rows = ROW_COUNT;
  RAISE NOTICE 'Removed % candidate reservoirs intersecting buffered exclusions in %', affected_rows, exclusion_tbl;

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
