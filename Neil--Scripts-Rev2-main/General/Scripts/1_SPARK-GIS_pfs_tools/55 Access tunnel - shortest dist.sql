WITH test AS (SELECT (st_dump(st_lineinterpolatepoints(skw.geom, 10 / st_3dlength (skw.geom) )) ).geom
FROM phase2.sg_koyan_waterways skw WHERE skw.id = 8
)
SELECT
test.geom, min (ST_3ddistance(test.geom, pc.geom)) threedist

--st_makeline(test.geom, st_3dclosestpoint(pc.geom, test.geom)) linegeom   --create a pointer 
INTO threedresults  --CHANGE this 
FROM test
, phase2."10m_contours_simp2" pc GROUP BY test.geom