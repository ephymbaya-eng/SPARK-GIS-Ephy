--merges segemented and unordered river zm lines within a specified catchment. Linemerge will drop m-value (see next script)
SELECT '9' catchment, st_linemerge(st_collect(geom)) geom 
INTO river_cl_z 
FROM
(
SELECT st_lineinterpolatepoint(t.geom, 0.5), t.* FROM catchments c, "TESTzm" t, rivers r
WHERE c.fid = 9 --SELECT cactment number
AND st_within(t.geom, c.geom)
AND st_dwithin(st_lineinterpolatepoint(t.geom, 0.5), r.geom, 100) --ONLY select river lines whuich have their midpoint WITHIN 100m OF sketched riverlines 
) sq
