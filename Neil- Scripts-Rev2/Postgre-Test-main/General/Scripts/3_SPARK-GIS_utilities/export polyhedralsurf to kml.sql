--need to top and tail the kml text for it to work. 
SELECT (st_union(geom)) 
INTO kml2 
FROM 
(
SELECT ((st_dump(ST_force2d(geom_dam_net_ps))).geom) FROM bela_dams_polysurfs bdp WHERE id IN (15)
)