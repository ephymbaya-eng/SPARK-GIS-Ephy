---dumps points from linestriongz, and calcs gradient as percent, z_change_m, distance_2d
WITH points AS (
    SELECT 
        (st_dumppoints(wkb_geometry)).path[2] AS point_num,
        (st_dumppoints(wkb_geometry)).geom AS geom
    FROM roads_3d --CHANGE THIS
    WHERE fid = 18
),
with_next AS (
    SELECT 
        point_num,
        geom,
        LEAD(geom) OVER (ORDER BY point_num) AS next_geom
    FROM points
)
SELECT 
    point_num,
    ST_MakeLine(geom, next_geom) AS geom,
    ST_3DDistance(geom, next_geom)::int4 AS distance_m,
    (ST_Z(next_geom) - ST_Z(geom)) z_change_m, 
    ((ST_Z(next_geom) - ST_Z(geom)) / 
     NULLIF(ST_Distance(geom, next_geom), 0)) * 100 
    AS gradient_percent
    INTO public.roads_segment_3d ---CHANGE THIS 
FROM with_next
WHERE next_geom IS NOT NULL
ORDER BY point_num;