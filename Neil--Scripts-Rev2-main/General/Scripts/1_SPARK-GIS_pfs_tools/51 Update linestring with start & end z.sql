UPDATE sg_koyan_waterways SET geom =
(
WITH test AS (SELECT (st_dumppoints(geom)).PATH[2], st_force2d((st_dumppoints(geom)).geom) geom FROM sg_koyan_waterways WHERE id = 8), 
test2 AS (SELECT test.*, st_linelocatepoint(st_linemerge(skw.geom), test.geom) ch FROM test, sg_koyan_waterways skw WHERE id = 8)
SELECT st_makeline(st_force3d(geom, 748 - ch * (748 - 260)) ORDER BY PATH ASC) FROM test2
) WHERE id = 8