--   EXPLAIN analyze
DELETE FROM balui.cand_tunnels;
ALTER SEQUENCE balui.cand_tunnels_id_seq RESTART WITH 1;
WITH sq AS 
(
SELECT  
    cp1.id cp1_id, 
    cp2.id cp2_id,
    st_3dshortestline(cp1.xs_geom, cp2.xs_geom) tunnel_geom,
      st_3ddistance(cp1.xs_geom, cp2.xs_geom)::int4 tunnel_length,
    (st_z(cp1.point_geom) - st_z(cp2.point_geom))::int4 tunnel_gh,
((st_z(cp1.point_geom) - st_z(cp2.point_geom) )  / st_distance(cp1.point_geom, cp2.point_geom)) tunn_gradient,
cp1.q30,
cp1.q30 / 3 tunn_area_m2, --CHANGE THIS. Max tunnel velocity. 
sqrt(cp1.q30 / 3 / pi() * 4 ) id_m,
ROUND(sqrt(cp1.q30 / 3 / pi() * 4 ) * 2) / 2  req_id_m,
    rcm.id rcm_id
    FROM balui.cand_projects cp1 JOIN balui.cand_projects cp2 ON ST_Dwithin(cp1.point_geom, cp2.point_geom, 10000)  --CHANGE THIS
    JOIN balui.riv_cl_merged rcm ON ST_Dwithin(cp1.point_geom, rcm.geom, 1) --ensure snapping to riv_cl
    WHERE  
    NOT EXISTS ( ---check that it does not cross the river layer
    SELECT 1 FROM  balui.riv_cl_merged rcm  --CHANGE THIS
    WHERE ST_Crosses(rcm.geom,  st_shortestline(cp1.xs_geom, cp2.xs_geom))
    )
AND cp1.id != cp2.id 
ORDER BY tunnel_gh DESC
), sqq AS (
SELECT 
(q30 * tunnel_gh * 0.0085)::int4 tunnel_mw, 
(
(tunnel_length * xa_m2 * 117 * 1.50) + --excavation vol /m3.  50% Uplift added as steel lining / surge not included. 
(tunnel_length * sh_a_m2 * 284 * 1.50) + --shotcrete /m3  50% Uplift added as steel lining / surge not included. 
(tunnel_length * lin_a_m2 * 406 * 1.50) +  --conc lining /m3 50% Uplift added as steel lining / surge not included. 
(tunnel_length * reb_t_m2 * 1738 * 1.50) --rebar for conc lining t 50% Uplift added as steel lining / surge not included. 
)::int4 tunnel_usd,
sq.*
FROM sq 
JOIN tunnel_table tt
ON sq.req_id_m = intd_m
)
INSERT INTO balui.cand_tunnels (cp1_id, cp2_id, int_d, tunnel_gh, tunnel_usd, tunnel_geom, tunnel_mw) 
SELECT 
--(tunnel_usd / tunnel_mw)::int4 usd_mw,
cp1_id, cp2_id, req_id_m, tunnel_gh, tunnel_usd, tunnel_geom, tunnel_mw
--, sqq.*
FROM sqq
WHERE
--cp1_id = 833
gh > 20
AND tunn_gradient > 0.02
AND req_id_m >= 2.5 
--AND rcm_id NOT IN (56, 62)
--and tunnel_mw > 40
--GROUP BY cp1_id 
--ORDER BY usd_mw
