--- dumps line to points, compute new Z on lininterp between mol and twl, then rebuild with ST_MakeLine
WITH sq AS 
(
SELECT id, 345 mol, 100 twl, (st_dumppoints(geom)).path[2], ---CHANGE THIS
st_force2d((st_dumppoints(geom)).geom) points, geom
FROM wwy_3d WHERE id = 4 ---CHANGE THIS
ORDER BY path)
UPDATE wwy_3d SET geom = line FROM st_makeline(ARRAY (SELECT
st_force3d(points, st_linelocatepoint(geom, points) *(twl - mol) + mol)
FROM sq)) line
WHERE id = 4 ---CHANGE THIS
 