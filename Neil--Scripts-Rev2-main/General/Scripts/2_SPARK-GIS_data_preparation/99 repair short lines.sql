-- how to repair lines e.g. if startpoitn has shortest distance than  line? 
-- maybe do a case or a add point. 
SELECT st_distance(st_geometryn(geom, 2), st_geometryn(geom, 1)) FROM river_cl_z