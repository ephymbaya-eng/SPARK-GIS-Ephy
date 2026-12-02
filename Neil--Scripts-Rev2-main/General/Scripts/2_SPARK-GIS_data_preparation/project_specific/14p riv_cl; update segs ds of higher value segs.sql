--with horton segs, all segs must have same or higher value than us_segs. 
-- this script checks for segs with lower value than touching us_segs . 
WITH sq AS (
SELECT st_startpoint(geom) sp, 
st_endpoint(geom) ep,
st_length(geom), * FROM horton_riv_cl3 WHERE st_length(geom) < 100) --selects the original short sections
, sqq AS (
SELECT 
sq.sp, 
sq.ep, sq.value, sq.id, sq.geom
FROM sq 
JOIN png.horton_riv_cl3 us_segs ON st_equals(sq.sp, st_endpoint(us_segs.geom))  --join for sections touching startpoint
WHERE sq.id != us_segs.id
AND (sq.value) < (us_segs.value)
ORDER BY sq.id
)
--UPDATE png.horton_riv_cl3 SET value = (value + 1) WHERE id IN 
(SELECT * FROM sqq)