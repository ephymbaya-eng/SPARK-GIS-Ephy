-- make new table from existing river z cl, and sample m values from unorderd zm lines
SELECT 
    rcz.fid,
    ST_MakeLine(ARRAY(
        SELECT fourdgeom 
        FROM (
            SELECT 
                (st).path[1] pth, 
                (st).geom, 
                l.geom,
                st_force4d((st).geom, 0, st_interpolatepoint(l.geom, (st).geom)) fourdgeom
            FROM (
                SELECT st_dumppoints(rcz.geom) st
            ) sq
            CROSS JOIN LATERAL (
                SELECT
                    l.geom,
                    l.geom <-> (st).geom AS distance
                FROM trusan."testzm" l -- unordered zm lines WITH m-values
                ORDER BY l.geom <-> (st).geom
                LIMIT 1
            ) l
        ) sqq 
        ORDER BY pth
    )) geom
INTO trusan.river_cl_zm
FROM trusan.river_cl_z rcz; --chatbot added this TO iterate through each line in river_cl_z. 
