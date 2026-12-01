INSERT INTO 
balui.riverline_chainages (catch_area_km2, elev_masl, id, name, PATH, chainage, geom, river_length) 
SELECT 
st_m(rcm_geom) catch_area_km2, st_z(rcm_geom) elev_masl, id, name, PATH, chainage, geom, river_length
--INTO riverline_chainages 
FROM (
SELECT sq.id, sq.name,
--st_linelocatepoint
(dp).PATH[1],
round(ST_LineLocatePoint(st_reverse(sq.riv_geom), (dp).geom) * river_length) chainage,
(dp).geom,
river_length,
st_lineinterpolatepoint(rcm.geom, ST_LineLocatePoint(rcm.geom, (dp).geom) ) rcm_geom 
FROM
(
SELECT            
id,
name,   
st_dumppoints(
  ST_Collect(
    ST_StartPoint(st_reverse(geom)),
    st_lineinterpolatepoints(st_reverse(geom), 1000 / st_length(geom))
  )
) dp,
st_length(geom) river_length,
geom riv_geom
                FROM balui.riverline_updated
                WHERE id >= 11
                ) sq, balui.riv_cl_merged rcm
                WHERE ST_DWithin((dp).geom, rcm.geom, 100)
--                ORDER BY st_linelocatepoint
);