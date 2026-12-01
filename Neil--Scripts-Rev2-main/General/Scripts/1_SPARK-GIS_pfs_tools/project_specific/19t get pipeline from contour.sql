-- selects nearest contour that is lower than z current value, calculates the open channel based on start and end fracitonand calcualtes the penstock length
WITH sq AS
(
SELECT pt.PATH, pt.geom AS point_geom, pt.chainage, cdb.*, pt.geom <-> cdb.geom dist
--, st_distance(pt.geom, cdb.geom) m 
FROM points_table pt, contours_dem_burn cdb WHERE st_z(pt.geom) > st_zmax(cdb.geom) 
AND pt."path" = 10
ORDER BY dist
LIMIT 1
)
select
--st_summary(st_split(geom, st_lineinterpolatepoint(geom, st_linelocatepoint(geom, geomm))) 
--(st_length(st_split(geom, st_Makeline(point_geom, st_closestpoint(geom, point_geom))) ) ),
--st_length(geom)
st_length(st_linesubstring(sq.geom, st_linelocatepoint(sq.geom, point_geom), st_linelocatepoint(sq.geom, pt.geom)) ) length,
st_length(st_simplify(st_linesubstring(sq.geom, st_linelocatepoint(sq.geom, point_geom), st_linelocatepoint(sq.geom, pt.geom)), 2 ) ) canal_length,
st_3dshortestline(st_linesubstring(sq.geom, st_linelocatepoint(sq.geom, point_geom), st_linelocatepoint(sq.geom, pt.geom)), pt.geom) penstock_length
FROM sq, points_table pt WHERE pt."path" = 12
