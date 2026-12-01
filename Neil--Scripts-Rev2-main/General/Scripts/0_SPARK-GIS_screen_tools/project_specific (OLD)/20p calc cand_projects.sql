-- need to test that this runs ok . ADDED THIS IN. 
DELETE FROM png.cand_projects;
ALTER SEQUENCE png.cand_projects_new_id_seq RESTART WITH 1; 
----
---- CREATE RIVER CHAINAGES AND POINTS
INSERT INTO png.cand_projects (rcl_id,  point_geom, chainage, q_d) 
WITH sq AS ( 
    SELECT 
        rcl_id, 
        --(dp).path[1], 
        (dp).geom, 
        round(st_linelocatepoint(riv_geom, (dp).geom) * st_length(riv_geom)) chainage,
        st_m((dp).geom) / 116.2 * 0.07 q_d
    FROM (
        SELECT 
            id rcl_id, 
            st_dumppoints(st_lineinterpolatepoints(geom,
                500 -- CHANGE THIS. INTERVAL OF chainage points along river
                / st_length(geom) )) dp,
            rcz.geom riv_geom
        FROM png.riv_cl_merged rcz WHERE length_2d > 500 
    ) sq
)
SELECT  
sq.* FROM sq 
--WHERE NOT EXISTS
--(
--    SELECT 1 FROM public.populations p -- change this 
--    WHERE st_dwithin(sq.geom, p.geom, 5000) )
LEFT JOIN png.protected_areas_png p ON st_intersects(sq.geom, st_Transform(p.geom, st_SRID(sq.geom)) )--can make this work as a join? 
WHERE st_coveredby(sq.geom, st_Transform(p.geom, st_SRID(sq.geom)) ) IS NULL --test this way as ST_Covered

;

-- CREATE xs_geom 
UPDATE png.cand_projects cp
SET xs_geom = st_setsrid(st_force3d(st_Makeline(
    st_closestpoint(st_force2d((ST_Offsetcurve(rcz.geom, 200))), cp.point_geom), --CHANGE width OF dam section TO left
    st_closestpoint(st_force2d((ST_Offsetcurve(rcz.geom, -200))), cp.point_geom) --CHANGE width OF dam SECTION TO right
), st_z(cp.point_geom) ), st_SRID(cp.point_geom))
FROM png.riv_cl_merged rcz --CHANGE THIS
WHERE rcz.id = cp.rcl_id ;
--AND cp.rcl_id IN (41, 43, 45) --USE THIS FOR adding in selected reach points only. 
VACUUM FULL cand_projects;
SELECT * FROM cand_projects ORDER BY id;