WITH sq AS ( 
    SELECT 
        cp.id cp_id, 
        cp.rcl_id, 
        st_intersection(st_force2d(cp.xs_geom), pc.geom) int_geom,  --make sure it is 2d to avoid averaging z coords. 
        pc.geom cont_geom, 
        st_force2d(cp.xs_geom) xs_geom -- as above
    FROM png.cand_projects cp
    JOIN png.project_contours pc ON st_intersects(pc.geom, cp.xs_geom)  -- Changed to JOIN
    WHERE 
--    cp.rcl_id IN (52, 46, 49, 81, 142, 72, 69, 120, 51)--comment out FOR ALL rcl_ids i.e. all rivers.
--    AND 
    cp.id IN (28038)
)
--SELECT * FROM sq
,
sqq AS (
SELECT cont_geom, cp_id, rcl_id, st_linefrommultipoint(int_geom) line_geom, ST_Split(cont_geom, xs_geom) split_cont_geom, int_geom, xs_geom
FROM sq WHERE st_geometrytype(sq.int_geom) = 'ST_MultiPoint'
)
, 
--SELECT * FROM sqq
sqqq AS (
SELECT cp_id, rcl_id, line_geom, 
ST_NumGeometries(split_cont_geom) num,  --this is the number of geoms after splitting contour. Should be 3 for a reservoir polygon: 1 upstream, 2 downstream.  
(st_dump(split_cont_geom)).path,
(st_dump(split_cont_geom)).geom,
--generate_series(1, ST_NumGeometries(split_cont_geom)) AS element_index,
--ST_GeometryN(split_cont_geom, generate_series(1, ST_NumGeometries(split_cont_geom))) AS element_geom,
int_geom,
xs_geom
FROM sqq
),
sqqqq AS (
SELECT *,
st_zmax(geom) z,
st_length(line_geom), 
st_makepolygon(ST_AddPoint(geom, ST_StartPoint(geom)) ) poly_geom,
st_area(st_makepolygon(ST_AddPoint(geom, ST_StartPoint(geom)) ))::numeric(10) res_area 
FROM sqqq 
WHERE (st_distance(st_startpoint(line_geom), geom) + st_distance(st_endpoint(line_geom), geom) ) < 1e-3
ORDER BY z   ---add in centroid value and order by for here? 
)
--SELECT st_collect(line_geom) FROM sqqqq GROUP BY z
SELECT 
--st_makeline(int_geom, xs_geom)
st_makeline((int_geom)) dam_axis_geom,  --need a centroid order by fucntion for int_hgeom.
st_length(st_makeline((int_geom))) dam_axis_len,
  CASE 
    WHEN COUNT(*) =1 THEN ST_Union(line_geom)
    ELSE ST_Multi(ST_Union(line_geom))
  END AS dam_axis_geom,
st_length(st_collect(line_geom)) dam_axis_len_sep,
count(*), z,
CASE 
	WHEN count(*) = 1 THEN max(poly_geom)::geometry ---aggregate needed to work with group. 
	ELSE st_collect(poly_geom)
END AS poly_geom 
FROM sqqqq
GROUP BY z

--, sqqqq AS (
--SELECT cp_id, rcl_id, num, element_index,
--CASE 
--	WHEN st_startpoint(line_geom) = st_startpoint(element_geom) AND st_endpoint(line_geom) = st_endpoint(element_geom) THEN 't'
--	WHEN st_startpoint(line_geom) = st_endpoint(element_geom) AND st_endpoint(line_geom) = st_startpoint(element_geom) THEN 't'
--END AS chk,
--st_zmax(element_geom) z,
--st_startpoint(line_geom) line_start, st_endpoint(line_geom) line_end, st_startpoint(element_geom) cont_start, st_endpoint(element_geom) cont_end, 
--element_geom,
--int_geom,
--xs_geom
--FROM sqqq order BY z ASC
--) 
----SELECT * FROM sqqqq
--,
--SELECT 
--chk, rcl_id, cp_id, z, 
--st_area(st_makepolygon(ST_AddPoint(element_geom, ST_StartPoint(element_geom)) ))::numeric(10) res_area,
--st_makepolygon(ST_AddPoint(element_geom, ST_StartPoint(element_geom)) ) poly_geom,
--st_numpoints(element_geom) ele_geom_pts,
--element_geom,
--int_geom
--FROM sqqqq WHERE chk = 't'