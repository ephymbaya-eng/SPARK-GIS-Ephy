UPDATE png.cand_projects cp
SET tunnel_geom = sqqq.short_line_geom,
tunn_length = st_3dlength(sqqq.short_line_geom),
tunn_gh = sqqq.gh
FROM (
WITH sq AS ( 
    SELECT 
    cp1.id, 
    st_3dshortestline(cp1.xs_geom,
    cp2.xs_geom) short_line_geom,
    (st_z(cp1.point_geom) - st_z(cp2.point_geom)) gh,
    rcm.id rcm_id,
    rcm.gradient riv_grad
    FROM png.cand_projects cp1 JOIN png.cand_projects cp2 ON ST_Dwithin(cp1.point_geom, cp2.point_geom, 8000)  --CHANGE THIS
    JOIN png.riv_cl_merged rcm ON ST_Dwithin(cp1.point_geom, rcm.geom, 1) 
    WHERE st_z(cp1.point_geom) - st_z(cp2.point_geom) >= 10  --CHANGE THIS. min m difference bewteen upstream and 
--    AND rcm.gradient > 0.01 ---calcualte on selected river gradients 
    --     AND cp1.rcl_id IN (41, 43, 45) --if wanting to import only selcted layers
AND cp1.id != cp2.id
 ), 
 sqq AS (
  SELECT sq.id, sq.gh, sq.short_line_geom,
         ROW_NUMBER() OVER (PARTITION BY sq.id ORDER BY sq.gh DESC) as rn --picks the tunnel with greatest gh (rank 1)
  FROM sq
  WHERE NOT EXISTS ( ---check that it does not cross the river layer
    SELECT 1 FROM  png.riv_cl_merged  --CHANGE THIS
    WHERE ST_Crosses(riv_cl_merged.geom, sq.short_line_geom)
  )
)
SELECT id, gh, short_line_geom
FROM sqq
WHERE rn = 1
) sqqq
WHERE cp.id = sqqq.id;

UPDATE png.cand_projects  cp SET 
q30 = st_m(cp.point_geom) / 116.2026673 * 0.07 --convert num cells to m³/s. CHANGE THIS
,  --CHANGE THIS
res_gh = 0; -- ASSUME NO HEAD FROM RESERVOIR . IF NEEDED, RUN calc_reservoirs and uncomment below. 
--sq.res_gh FROM (
--SELECT cr.cp_id, (max(z) - st_z(cp.point_geom)) res_gh FROM cand_reservoirs cr JOIN png.cand_projects  cp ON cr.cp_id = cp.id GROUP BY CP_ID, cp.point_geom ORDER BY res_gh DESC
--) sq WHERE cp.id = sq.cp_id
;

UPDATE png.cand_projects cp SET  
tunn_mw = q30 * tunn_gh * 0.0085, --efficiency factor (85%) and convert kW to MW
res_mw = q30 * res_gh * 0.0085,   --efficiency factor (85%) and convert kW to MW
kw_m = (tunn_mw * 1000 / tunn_length),
tunn_grad = (tunn_gh / tunn_length)
--tot_mw = q30 * (tunn_gh + res_gh) * 0.0085  --efficiency factor (85%) and convert kW to MW
WHERE (q30 * (tunn_gh + res_gh) * 0.0085) > 10; 

SELECT * FROM png.cand_projects ORDER BY id;