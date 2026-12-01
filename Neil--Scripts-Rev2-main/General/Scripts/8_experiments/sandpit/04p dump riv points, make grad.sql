WITH sq AS
(SELECT id, (st_dumppoints(geom)).PATH, (st_dumppoints(geom)).geom FROM png.riv_cl_merged rcm),
sqq AS 
(
SELECT *, st_z (geom) z, 
LEAD (st_z(geom)) OVER (PARTITION BY id ORDER BY PATH) lead_z,
LEAD (geom) OVER (PARTITION BY id ORDER BY PATH) lead_geom
FROM sq
)
SELECT id, PATH, 
(z - lead_z),
(st_distance(geom, lead_geom)),
(z - lead_z) / 
(st_distance(geom, lead_geom)) grad,
st_makeline(geom, lead_geom) geom
FROM sqq
--need to do PARTITION BY id 
