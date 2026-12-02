--UPDATE exclusions SET buffer_m = 5000 WHERE "group" = 'Terrestrial and Inland Waters Protected Areas'
--SELECT DISTINCT("group") FROM exclusions 

WITH catchment_union AS (
    SELECT st_union(geom) geom FROM catchments
),
buffered AS (
    SELECT e.*, st_buffer(e.geom, buffer_m) buffer_geom
    FROM exclusions e
    WHERE buffer_m IS NOT NULL
)
SELECT b.*
--INTO exclusions_buffer
FROM buffered b
JOIN catchment_union c ON st_intersects(b.buffer_geom, c.geom)
ORDER BY id ASC
