DELETE FROM cand_reservoirs rp;

WITH sq AS ( SELECT cp.id cp_id, rcl_id, st_intersection(cp.xs_geom, pc.geom) int_geom, pc.geom cont_geom, xs_geom 
FROM trusan.contours_dem_burn pc, trusan.cand_projects cp -- CHANGE THIS. SOURCE contour & SOURCE xs_lines
WHERE st_intersects(pc.geom, cp.xs_geom) 
--AND cp.fid = 1 --comment out FOR ALL rcl_ids i.e. all rivers.
)
--SELECT * FROM sq
,
sqq AS (
SELECT cp_id, rcl_id, st_linefrommultipoint(int_geom) line_geom, st_split(cont_geom, xs_geom) split_cont_geom, int_geom
FROM sq WHERE st_geometrytype(sq.int_geom) = 'ST_MultiPoint'
)
,
--SELECT * FROM sqq
sqqq AS (
SELECT cp_id, rcl_id, line_geom, ST_NumGeometries(split_cont_geom) num,  --this is the number of geoms after splittinbg. Shoudl be 3 for a reservoir polygon.  
generate_series(1, ST_NumGeometries(split_cont_geom)) AS element_index,
ST_GeometryN(split_cont_geom, generate_series(1, ST_NumGeometries(split_cont_geom))) AS element_geom 
FROM sqq
)
, sqqqq AS (
SELECT cp_id, rcl_id, num, element_index,
CASE 
	WHEN st_startpoint(line_geom) = st_startpoint(element_geom) AND st_endpoint(line_geom) = st_endpoint(element_geom) THEN 't'
	WHEN st_startpoint(line_geom) = st_endpoint(element_geom) AND st_endpoint(line_geom) = st_startpoint(element_geom) THEN 't'
END AS chk,
st_zmax(element_geom) z,
st_startpoint(line_geom) line_start, st_endpoint(line_geom) line_end, st_startpoint(element_geom) cont_start, st_endpoint(element_geom) cont_end, 
element_geom  
FROM sqqq order BY z ASC
)
INSERT INTO cand_reservoirs(rcl_id, cp_id, z, res_area, res_geom, element_geom) -- inserts results INTO TARGET TABLE 
SELECT rcl_id, cp_id, z, 
st_area(st_makepolygon(ST_AddPoint(element_geom, ST_StartPoint(element_geom)) ))::numeric(10) res_area,
st_makepolygon(ST_AddPoint(element_geom, ST_StartPoint(element_geom)) ) poly_geom,
element_geom
FROM sqqqq 
WHERE chk = 't' 
AND NOT EXISTS (
    SELECT 1 FROM population p -- change this 
    WHERE st_intersects(st_makepolygon(ST_AddPoint(element_geom, ST_StartPoint(element_geom)) ), p.geom) 
    )
ORDER BY rcl_id, cp_id, z;

-- sorts reservoirs by z and then calculates the volume using trapezoidal method. 
UPDATE cand_reservoirs 
SET res_vol = calc.volume
FROM (
    SELECT id, -- assuming you have a primary key
           (z - LAG(z) OVER (PARTITION BY cp_id ORDER BY z ASC)) * res_area AS volume
    FROM cand_reservoirs
) calc
WHERE cand_reservoirs.id = calc.id;