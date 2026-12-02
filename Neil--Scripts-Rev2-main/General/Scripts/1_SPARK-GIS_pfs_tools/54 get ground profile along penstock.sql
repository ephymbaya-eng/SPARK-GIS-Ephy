--gets intersection points, replaces Z value with that of intersecting contour, and makes a new line form it. 
WITH sq AS 
(SELECT 
st_force3d(st_force2d((st_dump((ST_Intersection(tw.geom, pc.geom)))).geom), st_zmax(pc.geom)) point_geom,
               tw.geom line_geom
    FROM public.sg_koyan_waterways tw -- CHANGE THIS
JOIN public.project_contours pc -- CHANGE THIS
    ON ST_Intersects(tw.geom, pc.geom)
WHERE tw.id = 12 -- CHANGE THIS
),
sqq AS (
SELECT st_linelocatepoint(line_geom, point_geom) frac, * FROM sq ORDER by frac
),
sqqq AS (
SELECT st_makeline(point_geom) draped_line FROM sqq)
SELECT 
sl.chainage, sl.chainage_point, st_lineinterpolatepoint(draped_line, st_linelocatepoint(draped_line, sl.chainage_point)), 
(st_z(st_lineinterpolatepoint(draped_line, st_linelocatepoint(draped_line, sl.chainage_point)) ) - st_z(chainage_point) )::int gw_depth_m,
(st_z(st_lineinterpolatepoint(draped_line, st_linelocatepoint(draped_line, sl.chainage_point)) ) - st_z(chainage_point) )::int * 2.5 * 9.81 wp_kn, -- CHANGE THIS. TUNN DIA
(st_z(st_lineinterpolatepoint(draped_line, st_linelocatepoint(draped_line, sl.chainage_point)) ) - st_z(chainage_point) )::int * 9.81 wp_kpa
FROM steel_lining sl, sqqq  -- CHANGE THIS
WHERE chainage = 3840