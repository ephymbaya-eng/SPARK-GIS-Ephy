--progressive lineperge an existing line with lines form another layer 
UPDATE trusan.river_cl_z SET geom = -- change this 
(
SELECT st_linemerge(st_union(geom)) FROM testzm WHERE id IN (38, 37, 36, 31, 32, 30, 29, 28, 25 
--, 21, 22 , 23 ,26
)
)
WHERE fid = 14 -- change this 
