WITH sq AS (
SELECT 
cp.id cp_id,
cp.q30,
st_z(cp.point_geom)::NUMERIC(10,1) twl,  
--((max(cr.res_z) - st_z(cp.point_geom)) * cp.q30 * 0.0085)::int4 dam_mw,
cr.id cr_id,
cr.rcl_id, 
cr.res_z,
cr.res_crest_len,
cr.res_area,
cr.res_vol AS active_res_vol, -- Usable storage (m3) over the top contour interval (typically 10m), not total reservoir volume.
cr.res_geom,
ct.id tunnel_id, ct.tunnel_gh, ct.tunnel_usd, ct.tunnel_mw,
(res_z - st_z(cp.point_geom))::int4 dam_gh
FROM balui.cand_projects cp JOIN balui.cand_reservoirs cr ON cp.id = cr.cp_id
left JOIN balui.cand_tunnels ct ON cp.id = ct.cp1_id   ---PRODCUES A CROSS JOIN 
--WHERE cp.rcl_id >= 97
),
sqq AS (
SELECT
(((dam_gh) + COALESCE (tunnel_gh, 0)) * q30 * 0.0085)::int4 tot_mw,
cp_id, cr_id, tunnel_id , q30,
(dam_gh) + COALESCE (tunnel_gh, 0) total_gh,
dam_gh, res_crest_len,
COALESCE (tunnel_gh, 0) tunn_gh,
(0.0039 * (dam_gh + 5 + 10) ^ 1.5681 * res_crest_len ^ 0.6148 * 1.4 * 10^6 / 2)::int4 dam_cost_usd,  ---10m fdn depth, divided by 2 to align with our FEL-1 experince. 
( (28.002 * q30 + 8341) * 397      + 									--PS sub_structure concrete /m3
(28.002 * q30 + 8341) * 0.1 * 4000 + 		 							--PS sub_structure steel /t
greatest((75.221 * q30 - 8996.3), 0) * 397 +							--PS super_structure concrete /m3. GREATEST to suppress negative values 
greatest((75.221 * q30 - 8996.3), 0)  * 0.1 * 4000 )::int4 ps_cost_usd,  --PS super_structure steel /t. GREATEST to suppress negative values 
( (1.768304 * (((dam_gh) + COALESCE (tunnel_gh, 0)) * q30 * 0.0085)  ^ 0.763)::int4 * 10 ^ 6 ) em_cost_usd,
COALESCE( tunnel_usd, 0)tunnel_cost_usd, 
res_area,
active_res_vol,
(active_res_vol / q30) / (24 * 3600) daily_storage_frac, -- Active storage as a fraction of one day's design discharge, ignoring inflow.
rcl_id,
res_z fsl
--, res_geom
FROM sq
WHERE (((dam_gh) + COALESCE (tunnel_gh, 0)) * q30 * 0.0085)::int4  > 5  ---1st check of minimum capacity
AND dam_gh >= 20
ORDER BY cp_id, cr_id, tunnel_id 
), sqqq AS (
SELECT 
(tot_mw * 10 ^ 6 / res_area)::int4 "pd_w/m²",
( dam_cost_usd + em_cost_usd + tunnel_cost_usd + ps_cost_usd + 1* 10 ^ 7) tot_cost --with 10m allowance for other work areas,
((dam_cost_usd + em_cost_usd + tunnel_cost_usd + 2* 10 ^ 7) / tot_mw)::int4 cost_per_mw, 
* FROM sqq
ORDER BY cost_per_mw ASC
) 
--, sqqqq AS (
SELECT 
ranked.*
FROM (
    SELECT
        sqqq.*,
        RANK() OVER (
            PARTITION BY cp_id
            ORDER BY cost_per_mw ASC
        ) AS rnk
    FROM sqqq
) ranked 
--WHERE rnk = 1
--AND tot_mw > 30
--AND "pd_w/m²" >= 10 
--AND NOT EXISTS (
--    SELECT 1
--    FROM balui.cand_reservoirs cr1
--    JOIN balui.cand_reservoirs cr2
--        ON st_intersects(cr1.res_geom, cr2.res_geom)
--        AND cr1.id != cr2.id
--    WHERE cr1.id IN (329, 1323, 4052, 884, 1983, 1770, 4696, 3012)           -- the already-selected reservoir(s)
--      AND cr2.id = ranked.cr_id -- the candidate being tested
--)
--AND cp_id NOT IN (2321) 
--AND cp_id NOT BETWEEN 2323 AND 2338 --remove values on KAHE loop 
--AND cp_id NOT BETWEEN 38 AND 46 ---exclude smaller ones after DANU-82
--AND cp_id  > 36 ---exclude smaller ones before DANU-82
--AND cp_id NOT BETWEEN 1501 AND 1574 ---filter between BAHA-050 and 006
----AND cp_id NOT BETWEEN 2568 AND 2570
----AND cp_id NOT IN (570, 33, 35, 568, 2336, 2337, 1497, 875, 874, 859)
--AND rcl_id NOT IN (50)  ---stop upstrean rpojects on Upper Balui? 
------AND cp_id in (595, 2322, 1065, 576, 1498, 861, 1887, 36)
--ORDER BY 
----tot_mw desc
----cp_id asc
----dam_gh desc
--cost_per_mw; 
----cp_id  
