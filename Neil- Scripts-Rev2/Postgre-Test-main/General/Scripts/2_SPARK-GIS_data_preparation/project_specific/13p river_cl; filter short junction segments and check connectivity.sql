-- Exclude junction segments shorter than 100 coordinate units
-- that touch exactly one different-value segment at their start and at least two
-- same-value segments at their end. 
WITH sq AS (
SELECT st_startpoint(geom) sp, 
st_endpoint(geom) ep,
st_length(geom), * FROM horton_riv_cl2 WHERE st_length(geom) < 100) --selects the original short sections
, sqq AS (
SELECT 
count(hov1.*) sp_touch_count, --count of number of sections that are not same id touching short section start point
sq.ep, sq.value, sq.id, sq.geom
FROM sq 
JOIN png.horton_riv_cl2 hov1 ON st_touches(sq.sp, hov1.geom)  --join for sections touching startpoint
WHERE sq.id != hov1.id
AND sq.value != hov1.value
GROUP BY (sq.id, sq.geom, sq.value, sq.ep) -- needs this to keep the key values
),
sqqq AS (
SELECT count(hov2.*) ep_touch_count, sqq.* FROM sqq  --count of number of sections that are not same id touching short section end point
JOIN png.horton_riv_cl2 hov2 ON st_touches(sqq.ep, hov2.geom) --now join for sections touching endpoint
WHERE sqq.id != hov2.id 
AND sqq.value = hov2.value
GROUP BY (sqq.id, sqq.geom, sqq.value, sqq.ep, sqq.sp_touch_count) 
)
SELECT * INTO png.horton_riv_cl3 FROM horton_riv_cl2 WHERE id NOT IN (
SELECT sqqq.id FROM sqqq WHERE ep_touch_count >= 2 AND sp_touch_count =1 ORDER BY id)
