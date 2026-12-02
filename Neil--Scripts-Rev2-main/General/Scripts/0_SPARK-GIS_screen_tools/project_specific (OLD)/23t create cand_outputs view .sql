-- selects key projects and calaculates max reservoir volume 
DROP VIEW IF EXISTS cand_outputs;
CREATE OR REPLACE VIEW cand_outputs AS
SELECT 
    cp.*,
    sq.max_area,
--    sq.res_area,
    (tot_mw * POWER(10, 6)) / NULLIF(max_area, 0) AS pd,
    tot_mw * 1000 / tunn_length kw_m,
    sq.max_vol,
    (sq.max_vol / (q20 * 3600 * 8760))::numeric(10,2) vol_maf,
    sq.res_fsl,
    sq.res_geom
FROM cand_projects cp 
JOIN (
    SELECT 
        res_area AS max_area,
        cp_id,
        z AS res_fsl,
        res_geom,
        SUM(res_vol) OVER (PARTITION BY cp_id) AS max_vol
    FROM (
        SELECT 
            res_area,
            cp_id,
            res_geom,
            z,
            res_vol,
            ROW_NUMBER() OVER (PARTITION BY cp_id ORDER BY res_area DESC) as rn
        FROM cand_reservoirs
    ) ranked
    WHERE rn = 1
) sq ON cp.id = sq.cp_id
WHERE tot_mw IS NOT null
ORDER BY pd;