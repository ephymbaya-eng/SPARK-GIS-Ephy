WITH points AS (
  SELECT 
    id,
    generate_series(0, ST_Length(geom)::integer, 100) AS distance,
    geom
  FROM trusan.river_cl_zm rcz 
  WHERE ST_Length(geom) > 0
),
point_coords AS (
  SELECT 
    id,
    distance,
    ST_LineInterpolatePoint(geom, distance / ST_Length(geom)) AS point_geom
  FROM points
  WHERE distance <= ST_Length(geom)
),
segments AS (
  SELECT 
    id,
    distance,
    point_geom AS start_point,
    LEAD(point_geom) OVER (PARTITION BY id ORDER BY distance) AS end_point
  FROM point_coords
)
SELECT 
  id,
  distance,
  ST_MakeLine(start_point, end_point) AS linestring_geom,
  ROUND(((ST_Z(end_point) - ST_Z(start_point)) / 100.0 )::numeric, 2) AS gradient
INTO trusan_segs
  FROM segments
WHERE end_point IS NOT NULL
ORDER BY id, distance;



