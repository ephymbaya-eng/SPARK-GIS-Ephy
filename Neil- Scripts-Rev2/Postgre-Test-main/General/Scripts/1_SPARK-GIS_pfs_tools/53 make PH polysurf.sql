--INSERT INTO select * FROM sg_belaga_ph_new sbp 
WITH sq AS 
(SELECT st_extrude(ST_Polygon('LINESTRING(6 0 0, 18 0 0, 18 0 29.5, 0 0 29.5, 0 0 12.5, 6 0 12.5, 6 0 0)'::geometry, 29874), 0, 42.5, 0) )
SELECT st_translate(sq.st_extrude, st_x(st_centroid(sbp.geom))::NUMERIC(10,2), st_y(st_centroid(sbp.geom))::NUMERIC(10,2), 270.0)  FROM sg_belaga_ph_new sbp, sq WHERE id = 3
--dump it and find surface with loest max + minz?