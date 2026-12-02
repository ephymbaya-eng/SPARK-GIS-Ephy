--EXPLAIN ANALYZE
-- Separate node view: OR REPLACE cannot remove columns from an existing band view.
DROP VIEW IF EXISTS training.dijkstra_test;
CREATE OR REPLACE VIEW training.dijkstra_test AS
WITH sq AS ( -- Select project pair and calculate surge elevation.
    SELECT
        cp1.id cp1_id, --startpoint
        cp2.id cp2_id, --endpoint
        st_3ddistance(cp1.point_geom, cp2.point_geom)::int4 total_dist,
        round(st_z(cp1.point_geom) - st_z(cp2.point_geom)) gh,
--        ceil(((st_z(cp1.point_geom) - st_z(cp2.point_geom)) * 1.2 + st_z(cp1.point_geom)) / 10) * 10 AS surge_elev,
		ceil(((st_z(cp1.point_geom) - st_z(cp2.point_geom)) * 1.2 + st_z(cp2.point_geom)) / 10) * 10 AS surge_elev,
--		(st_z(cp1.point_geom) - st_z(cp2.point_geom)) AS gh,
        round(st_z(cp1.point_geom)) start_elev,
        round(st_z(cp2.point_geom)) end_elev,
        cp1.xs_geom AS start_xs,
        cp2.xs_geom AS end_xs,
        cp1.point_geom AS cp1_point,
        cp2.point_geom AS cp2_point,
--        st_3dlength(st_3dshortestline(cp1.xs_geom, cp2.xs_geom)) geom,
        st_3dshortestline(cp1.xs_geom, cp2.xs_geom) AS short_line_geom,
        cp1.*
    FROM training.cand_projects cp1
    JOIN training.cand_projects cp2
      ON ST_DWithin(cp1.point_geom, cp2.point_geom, 10000)
    WHERE cp1.id = 1493 AND cp2.id = 860
--      AND cp1.id != cp2.id
      AND st_z(cp1.point_geom) - st_z(cp2.point_geom) >= 20 --min geom diff check.
),
sqq AS ( -- Select nearby contours and construct connector lines.
SELECT
cp1_point,
cp2_point,
sq.surge_elev, sq.gh, sqqqqqqq.id pc_id, sqqqqqqq.elev pc_elev,
st_addpoint(st_addpoint(sqqqqqqq.adit_geom,
st_startpoint(sqqqqqqq.penstock_geom) ), st_endpoint(sqqqqqqq.penstock_geom)) tunnel_geom,
--penstock_geom ),
sqqqqqqq.geom pc_geom,
sqqqqqqq.adit_length
--, sq.*
FROM sq
JOIN LATERAL (
    SELECT sqqqqqq.id, sqqqqqq.elev, sqqqqqq.geom, st_shortestline(start_xs, sqqqqqq.geom) adit_geom, st_shortestline(sqqqqqq.geom, end_xs) penstock_geom, (sqqqqqq.geom <-> sq.start_xs)::int4 AS adit_length,
    surge_elev,
    (sqqqqqq.geom <-> sq.start_xs)::int4 dist
    FROM (
        SELECT id, elev, geom
        FROM training.project_contours
        WHERE elev IN (sq.surge_elev, sq.surge_elev - 10) OFFSET 0    -- now a simple column ref, btree-friendly. Used to pre-screen contours on ch
    ) AS sqqqqqq -- Filter contours to the two target elevations.
    ORDER BY sqqqqqq.geom <-> sq.start_xs ASC --order by 2d Cartesian distance operator
    LIMIT 2
) AS sqqqqqqq ON TRUE ) -- Select the two nearest contour features.
--SELECT * FROM sqq
,
sqqq AS ( -- Extract contour sections between projected tunnel endpoints.
SELECT
st_linesubstring(pc_geom, st_linelocatepoint (pc_geom, st_endpoint(tunnel_geom)), st_linelocatepoint (pc_geom, st_startpoint(tunnel_geom)) ) substr, tunnel_geom, st_length(tunnel_geom) tunn_length,
* FROM sqq)
--SELECT st_numpoints(substr), * FROM sqqq
-- Next stage: build candidate edges and reject band-interior intersections.
, sqqqq AS ( -- Close the upper/lower contour band in plan.
  -- Follow the upper line, return along the lower line, then close the ring.
  -- Force 2D because the contours have different elevations; this is a plan band.
  SELECT sqqqqqqqq.*,
         ST_MakePolygon(ST_AddPoint(
           ST_MakeLine(ARRAY[ST_Force2D(upper_geom), ST_Reverse(ST_Force2D(lower_geom))]),
           ST_StartPoint(ST_Force2D(upper_geom))
         )) AS band_geom
  FROM (
    SELECT
      (SELECT pc_elev FROM sqqq WHERE pc_elev = surge_elev) AS upper_elev,
      (SELECT pc_elev FROM sqqq WHERE pc_elev = surge_elev - 10) AS lower_elev,
      (SELECT substr FROM sqqq WHERE pc_elev = surge_elev) AS upper_geom,
      (SELECT substr FROM sqqq WHERE pc_elev = surge_elev - 10) AS lower_geom
  ) AS sqqqqqqqq -- Put upper/lower elevations and geometries on one row.
  WHERE upper_geom IS NOT NULL AND lower_geom IS NOT NULL
),
sqqqqq AS ( -- Extract upper-contour nodes within the two-times-distance limit.
  SELECT dp.path[1]::bigint AS node_id,
         ST_Force2D(dp.geom) AS geom
  FROM sqqqq
  CROSS JOIN sq
  CROSS JOIN LATERAL ST_DumpPoints(upper_geom) AS dp
  WHERE ST_IsValid(band_geom)
    -- Elliptical node filter: plan distances via the point <= twice the direct distance.
    AND ST_Distance(sq.cp1_point, dp.geom) + ST_Distance(dp.geom, sq.cp2_point)
        <= 2.0 * ST_Distance(sq.cp1_point, sq.cp2_point)
)
, sqqqqqqqqq AS ( -- Create edges that avoid the band interior.
  SELECT
    row_number() OVER (ORDER BY a.node_id, b.node_id) AS edge_id,
    a.node_id AS source,
    b.node_id AS target,
    ST_Distance(a.geom, b.geom) AS cost,
    ST_MakeLine(a.geom, b.geom) AS geom
  FROM sqqqqq AS a
  JOIN sqqqqq AS b ON a.node_id < b.node_id AND ST_DWithin(a.geom, b.geom, 5000) -- Maximum edge length: 500 m
  CROSS JOIN sqqqq
  WHERE NOT ST_Relate(
    ST_MakeLine(a.geom, b.geom),
    sqqqq.band_geom,
    'T********'
  )
)
SELECT *
FROM sqqqqqqqqq
--ORDER BY edge_id;
