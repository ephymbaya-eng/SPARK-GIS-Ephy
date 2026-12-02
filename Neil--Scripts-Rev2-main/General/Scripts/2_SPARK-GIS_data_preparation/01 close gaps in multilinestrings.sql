-- fix missing gaps by add in another point close to the start point. Will need to check visually. 
WITH sq AS (
    SELECT 
        st_length((st_dump(geom)).geom) as length,
        (st_dump(geom)).path[1] as path,
        (st_dump(geom)).geom as geom 
    FROM river_cl_z --change this  
    WHERE fid = 4  --change this  
)
UPDATE trusan.river_cl_z --change this  
SET geom = (
    SELECT st_addpoint(s1.geom, st_startpoint(s2.geom)) 
    FROM sq s1, sq s2 
    WHERE s1.path = 1 AND s2.path = 2
) 
WHERE fid = 4;