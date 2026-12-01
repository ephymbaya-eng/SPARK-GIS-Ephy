SELECT bc.elevation contour_elev,
st_intersection(st_force2d(tw.geom), st_force2d(bc.geom)) inter, 
st_distance(st_startpoint(tw.geom),st_intersection(st_force2d(tw.geom), st_force2d(bc.geom))) dist
FROM trusan_wwy tw, base_contours bc WHERE 
  ST_Intersects(tw.geom, bc.geom)
  ORDER BY dist

--SELECT 
--  c.elevation contour_elev,
--  st_force2d(ST_Intersection(p.geom, c.geom)) AS inter_geom
----  ST_X(ST_Intersection(p.geom, c.geom)) AS x,
----  ST_Y(ST_Intersection(p.geom, c.geom)) AS y
----INTO test 
--FROM 
--  trusan_wwy p,
--  base_contours c
--WHERE 
--  ST_Intersects(p.geom, c.geom)
----  AND ST_Dimension(ST_Intersection(p.geom, c.geom)) = 0
--ORDER BY 
--  ST_Distance(ST_StartPoint(p.geom), ST_Intersection(p.geom, c.geom));