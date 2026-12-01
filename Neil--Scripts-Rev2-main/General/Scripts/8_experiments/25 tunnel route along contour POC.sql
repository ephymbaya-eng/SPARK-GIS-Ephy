--SELECT round(615.1000366210938 - 354.5702510424834, -1), * FROM balui.cand_projects WHERE id in (2329, 1823)
WITH sq AS (
SELECT  pc.*, st_closestpoint(cp.point_geom, pc.geom) cont_point, cp.*
--, st_distance(pc.geom, cp.point_geom), pc.*, cp.* 
FROM training.cand_projects cp CROSS JOIN LATERAL (
  SELECT * FROM balui.project_contours pc
  WHERE pc.elev = round((615.1000366210938 - 354.5702510424834) * 1.2 + 354.5702510424834, -1 )
  ORDER BY pc.geom <-> cp.point_geom
    LIMIT 1 ) pc
WHERE cp.id in (2329) 
),
sqq AS (
SELECT 
(st_split(geom, st_makeline(st_closestpoint(sq.geom, sq.point_geom), st_closestpoint(sq.geom, test2.point_geom))) ),
st_makeline(st_closestpoint(sq.geom, sq.point_geom), st_closestpoint(sq.geom, test2.point_geom)) blade
--, sq.* 
--st_makeline( ARRAY [sq.point_geom, cont_point, st_closestpoint(sq.geom, test2.point_geom), test2.point_geom ])
FROM sq, training.cand_projects test2 WHERE 
test2.id = 2092
),
sqqq AS (
SELECT (st_dump(st_split)).PATH[1], (st_dump(st_split)).geom line_geom, blade FROM sqq
)
SELECT st_convexhull(st_collect(st_collect(st_force2d(line_geom), blade)))  FROM sqqq WHERE path IN (7, 5, 9)
--SELECT st_makepolygon(ST_AddPoint(line_geom, ST_StartPoint(line_geom))), blade FROM sqqq
--next steps: select contour one interval below
---name last cont to value as steel_pipe
--name steel piep as dropshaft 
--name balde as 'direct_route'
---get locatepoitn of dropshaft and cont_point, use CASE to check and reverse if necessary to get shortened contour
---if no. of interseciotn potins >2, create the polygons and 
---create points using ST_Addpoint(start)
---only select those that intersect next lowest contour. 
---convexhull then split those that do not interect the direct route. 
