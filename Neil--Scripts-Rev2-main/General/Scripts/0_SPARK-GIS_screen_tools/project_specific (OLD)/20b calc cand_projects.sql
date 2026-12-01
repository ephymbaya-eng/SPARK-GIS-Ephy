-- need to test that this runs ok 
DELETE FROM balui.cand_projects;
ALTER SEQUENCE balui.cand_projects_id_seq RESTART WITH 1; 
----
---- CREATE RIVER CHAINAGES AND POINTS
INSERT INTO balui.cand_projects (rcl_id,  point_geom, chainage, q_d) 
WITH sq AS ( 
    SELECT 
        rcl_id, 
        --(dp).path[1], 
        (dp).geom, 
        round(st_linelocatepoint(riv_geom, (dp).geom) * st_length(riv_geom)) chainage 
    FROM (
        SELECT 
            id rcl_id, 
            st_dumppoints(st_lineinterpolatepoints(geom,
                1000 -- CHANGE THIS. INTERVAL OF chainage points along river
                / st_length(geom) )) dp, 
            rcz.geom riv_geom
        FROM balui.riv_cl_merged rcz WHERE length_2d > 1000 
    ) sq
)
SELECT  
sq.* FROM sq WHERE NOT EXISTS
(
    SELECT 1 FROM public.populations p -- change this 
    WHERE st_dwithin(sq.geom, p.geom, 5000) )
--LEFT JOIN balui.protected_areas_balui p ON st_intersects(sq.geom, st_Transform(p.geom, st_SRID(sq.geom)) )--can make this work as a join? 
--WHERE st_coveredby(sq.geom, st_Transform(p.geom, st_SRID(sq.geom)) ) IS NULL --test this way as ST_Covered

;

-- CREATE xs_geom 
UPDATE balui.cand_projects cp
SET xs_geom = st_setsrid(st_force3d(st_Makeline(
    st_closestpoint(st_force2d((ST_Offsetcurve(rcz.geom, 200))), cp.point_geom), --CHANGE width OF dam section TO left
    st_closestpoint(st_force2d((ST_Offsetcurve(rcz.geom, -200))), cp.point_geom) --CHANGE width OF dam SECTION TO right
), st_z(cp.point_geom) ), st_SRID(cp.point_geom))
FROM balui.riv_cl_merged rcz --CHANGE THIS
WHERE rcz.id = cp.rcl_id ;
--AND cp.rcl_id IN (41, 43, 45) --USE THIS FOR adding in selected reach points only. 
VACUUM FULL cand_projects;
SELECT * FROM cand_projects ORDER BY id;

----BELOW TO ONLY ADD POINTS IN FOR DANUM. 
--INSERT INTO balui.cand_projects (rcl_id,  point_geom, chainage, q30) 
--WITH sq AS ( 
--    SELECT 
--        rcl_id, 
--        --(dp).path[1], 
--        (dp).geom, 
--        round(st_linelocatepoint(riv_geom, (dp).geom) * st_length(riv_geom)) chainage,
--        st_m((dp).geom) * 0.11 q30,
--        st_setsrid(st_force3d(st_Makeline(
--    st_closestpoint(st_force2d((ST_Offsetcurve(riv_geom, 200))), (dp).geom), --CHANGE width OF dam section TO left
--    st_closestpoint(st_force2d((ST_Offsetcurve(riv_geom, -200))), (dp).geom) --CHANGE width OF dam SECTION TO right
--), st_z((dp).geom) ), st_SRID((dp).geom)) xs_geom
--    FROM (
--        SELECT 
--            id rcl_id, 
--            st_dumppoints(st_lineinterpolatepoints(geom,
--                1000 -- CHANGE THIS. INTERVAL OF chainage points along river
--                / st_length(geom) )) dp, 
--            rcz.geom riv_geom
--        FROM balui.riv_cl_merged rcz WHERE length_2d > 1000
--        AND rcz.id >= 97
--    ) sq
--)
--SELECT  
--sq.* FROM sq   
--WHERE NOT EXISTS
--(
--    SELECT 1 FROM balui.exclusions_buffer p -- change this 
--    WHERE st_intersects(sq.geom, p.geom) )