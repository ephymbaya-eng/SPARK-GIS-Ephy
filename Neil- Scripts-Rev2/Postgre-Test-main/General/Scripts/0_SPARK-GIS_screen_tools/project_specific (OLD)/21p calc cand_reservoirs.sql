DELETE FROM png.cand_reservoirs rp;
ALTER SEQUENCE png.cand_reservoirs_id_seq  RESTART WITH 1; 
--EXPLAIN ANALYZE 
WITH sq AS ( 
    SELECT 
        cp.id cp_id, 
        cp.rcl_id, 
        st_force2d(cp.xs_geom) xs_geom2d  ---needed as 2d, otherwise z values are interpolated
    FROM png.cand_projects cp
--    WHERE  ---for testing only
----    cp.id IN (566)
--	rcl_id in (292) 
), 
sqq AS MATERIALIZED ( 
    SELECT
        st_intersection(sq.xs_geom2d, pc.geom) AS int_geom,
        pc.id,
        pc.geom AS cont_geom,
        sq.*
    FROM sq
    JOIN png.project_contours pc
      ON pc.geom && sq.xs_geom2d  ---THIS FROM CHATBOT. ADDED IN JOIN, WAS: FROM sq, png.project_contours pc WHERE st_intersects(pc.geom, sq.xs_geom2d)
     AND st_intersects(pc.geom, sq.xs_geom2d)
     AND st_geometrytype(
           st_intersection(sq.xs_geom2d, pc.geom)
         ) = 'ST_MultiPoint'
),
sqqq AS (
SELECT st_zmax(cont_geom) res_z, 
CASE 
	WHEN st_IsRing(cont_geom) THEN (ST_Split(ST_Makepolygon (cont_geom), xs_geom2d) ) ---test if ring (circular contour), if so then makepolygon then split
ELSE (ST_Split(cont_geom, xs_geom2d)) 
END AS test,
st_linefrommultipoint(int_geom) line_geom, ---creates crestline of res at that height
* FROM sqq ),
sqqqq AS (
SELECT 
(st_dump(test)).geom res_geom, * FROM sqqq
)
, sqqqqq AS MATERIALIZED (   ---CHATBOT ADDED IN MATERIALIZED. 
SELECT ST_GeometryType(res_geom), ST_GeometryType(res_geom) = 'ST_LineString',
CASE 
	WHEN ST_GeometryType(res_geom) = 'ST_Polygon' THEN res_geom  ---straight pass-through
	WHEN ST_GeometryType(res_geom) = 'ST_LineString' ---check if contour end-points match interseciton poitns, if so then makepolygon by adding Startpoint
		AND ST_Equals(ST_Collect(ST_StartPoint(res_geom), ST_EndPoint(res_geom)), int_geom)
        THEN ST_MakePolygon(ST_AddPoint(res_geom, ST_StartPoint(res_geom)))
	END AS res_geom, 
	res_z, line_geom, cp_id, xs_geom2d, rcl_id  --, * 
	FROM  
sqqqq ORDER BY res_z ASC 
)
INSERT INTO png.cand_reservoirs (rcl_id, cp_id, res_z, res_area, res_geom, res_cl_geom, res_crest_len, res_vol)
SELECT
rcl_id, cp_id, res_z, round(st_area(res_geom) ), res_geom, 
--line_geom, st_length(line_geom),
(st_dump(st_intersection(xs_geom2d, res_geom)) ).geom, --added in to avoid issue with dam length.
st_length(st_intersection(xs_geom2d, res_geom)) res_crest_len, 
round (coalesce (lag(st_area(res_geom), 1) OVER (PARTITION BY cp_id ORDER BY res_z asc), 0.0) + st_area(res_geom) ) / 2 * 10  res_vol  ----magic number for contour interval to calc res volume. 
--, st_length(line_geom),  st_intersects(res_geom, st_offsetcurve(xs_geom2d, -0.1) ), * 
FROM sqqqqq where st_intersects(res_geom, st_offsetcurve(xs_geom2d, -0.1) ) AND res_geom IS NOT NULL ;

--DELETE FROM png.cand_reservoirs cr WHERE id IN (
--SELECT 
--cr.id
----eb.name, (eb.merit_elv_m - 5) - res_z diff, cr.* 
--FROM png.cand_reservoirs cr, png.exclusions_buffer eb
--WHERE 
--st_intersects(cr.res_geom, eb.buffer_geom) 
--AND "group" = 'village' AND (eb.merit_elv_m - 5) < res_z 
--) ; 

DELETE FROM png.cand_reservoirs cr --delete reserovirs that do NOT interect a river (e.g. small perches). 
WHERE NOT EXISTS (
    SELECT 1
    FROM png.riv_cl_merged rcm
    WHERE ST_Intersects(cr.res_geom, rcm.geom)
);

