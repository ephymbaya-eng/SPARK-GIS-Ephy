UPDATE cand_projects 
SET tunnel_geom = sqqq.short_line_geom,
tunn_length = st_3dlength(sqqq.short_line_geom),
tunn_gh = sqqq.gh
FROM (
WITH sq AS ( 
    SELECT 
--    st_3dshortestline(
    cp1.id, 
    st_3dshortestline(st_force3d(cp1.xs_geom, st_z(cp1.point_geom) ),
    st_force3d(cp2.xs_geom, st_z(cp2.point_geom) ) ) short_line_geom,
    (st_z(cp1.point_geom) - st_z(cp2.point_geom)) gh
    FROM cand_projects cp1 JOIN trusan.cand_projects cp2 ON st_Dwithin(cp1.point_geom, cp2.point_geom, 5000)
    WHERE st_z(cp1.point_geom) - st_z(cp2.point_geom) >= 10
AND cp1.id != cp2.id
 ), 
 sqq AS (
  SELECT sq.id, sq.gh, sq.short_line_geom,
         ROW_NUMBER() OVER (PARTITION BY sq.id ORDER BY sq.gh DESC) as rn
  FROM sq
  WHERE NOT EXISTS (
    SELECT 1 FROM trusan.river_cl_zm
    WHERE ST_Crosses(river_cl_zm.geom, sq.short_line_geom)
  )
)
SELECT id, gh, short_line_geom
FROM sqq
WHERE rn = 1
) sqqq
WHERE cand_projects.id = sqqq.id;

UPDATE cand_projects cp SET 
q20 = st_m(cp.point_geom),
res_gh = sq.res_gh
FROM (
SELECT cr.cp_id, (max(z) - st_z(cp.point_geom)) res_gh FROM cand_reservoirs cr JOIN cand_projects cp ON cr.cp_id = cp.id GROUP BY CP_ID, cp.point_geom ORDER BY res_gh DESC
) sq 
WHERE cp.id = sq.cp_id;

UPDATE cand_projects cp SET 
tunn_mw = q20 * tunn_gh * 0.0085,
res_mw = q20 * res_gh * 0.0085,
tot_mw = q20 * (tunn_gh + res_gh) * 0.0085
WHERE q20 * (tunn_gh + res_gh) * 0.0085 > 10;


