SELECT cp.q30, round(cp.q30 * 10 * 0.009) mw, 
round((cp.q30 * 10 * 0.009) * 1000000 /  res_area) w_m²,
sq.* FROM 
(SELECT round(st_distance(st_startpoint(element_geom), st_endpoint (element_geom)))  dist_10m, round(min(z) 
	OVER (PARTITION BY cp_id ORDER BY cp_id, z) ) min_z, * FROM png.cand_reservoirs 
) sq LEFT JOIN png.cand_projects cp ON sq.cp_id = cp.id
WHERE round(z) = (min_z + 10)
AND dist_10m BETWEEN 110 AND 130
AND q30 > 100
ORDER BY  dist_10m
