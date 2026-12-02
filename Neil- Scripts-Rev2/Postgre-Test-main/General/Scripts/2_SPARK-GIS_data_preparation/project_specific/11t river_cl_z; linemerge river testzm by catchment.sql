--group river vectors by the catchment polygon they lie in and line_merge into new layer. 
-- River fragments must touch and be split across the catchment boudnaries. 
SELECT 
--    id, 
    fid, river_name,
    COUNT(*) as line_count,
    ST_LineMerge(ST_Union(l.geom)) as geom
--st_numgeometries(ST_Union(l.geom))
        INTO river_cl_z
FROM testzm l 
JOIN catchments_new p ON ST_Within(st_lineinterpolatepoint(l.geom, 0.5), p.geom)
--WHERE st_numpoints(l.geom) > 2  --filters out small fragments
--ORDER BY id 
GROUP BY p.fid, river_name;   

