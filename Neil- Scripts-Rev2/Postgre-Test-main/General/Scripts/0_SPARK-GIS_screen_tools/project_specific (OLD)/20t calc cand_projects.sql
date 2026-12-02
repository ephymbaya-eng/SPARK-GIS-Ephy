-- need to test that this runs ok 
DELETE FROM cand_projects;
--
-- CREATE RIVER CHAINAGES 
INSERT INTO cand_projects (rcl_id,  point_geom, chainage)
WITH sq AS (
    SELECT 
        rcl_id, 
        --(dp).path[1], 
        (dp).geom, 
        st_linelocatepoint(riv_geom, (dp).geom) * st_length(riv_geom) chainage 
    FROM (
        SELECT 
            id rcl_id, 
            st_dumppoints(st_lineinterpolatepoints(geom,
                400 -- CHANGE THIS. INTERVAL OF chainage points along river
                / st_length(geom) 
            )) dp, 
            rcz.geom riv_geom
        FROM trusan.river_cl_zm rcz -- CHANGE THIS. source river_zm_cl file
    ) sq
)
SELECT * FROM sq 
WHERE NOT EXISTS (
    SELECT 1 FROM population p -- change this 
    WHERE st_coveredby(sq.geom, p.buffer_geom) --clasue needed otherwise you GET one ROW FOR EACH point that IS NOT covered 
)
;

-- CREATE xs_geom 
UPDATE trusan.cand_projects
SET xs_geom = st_setsrid((st_Makeline(
    st_closestpoint(st_force2d((ST_Offsetcurve(rcz.geom, 150))), cand_projects.point_geom), --CHANGE width OF dam section TO left
    st_closestpoint(st_force2d((ST_Offsetcurve(rcz.geom, -150))), cand_projects.point_geom) --CHANGE width OF dam SECTION TO right
)), 32650)
FROM trusan.river_cl_zm rcz
WHERE rcz.id = cand_projects.rcl_id ;
