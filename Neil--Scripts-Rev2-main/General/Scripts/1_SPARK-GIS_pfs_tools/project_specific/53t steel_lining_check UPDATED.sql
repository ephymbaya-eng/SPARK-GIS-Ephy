WITH sq AS (SELECT
    skw.id wwy_id, 2400 rock_dens, --CHANGE THIS
    650 res_elev_masl, --CHANGE THIS
    1.1 sf, --sf = Safety Factor - CHANGE THIS
    generate_series(0, floor(st_3dlength(skw.geom))::int, 20) chainage, --CHANGE THIS: chainage INTERVAL
    st_3dlineinterpolatepoint(st_geometryn(skw.geom, 1), 
    (generate_series(0, floor(st_3dlength(skw.geom) / 20)::int) * 20) / st_3dlength(skw.geom)) chainage_point, --CHANGE THIS: chainage INTERVAL
    skw.geom line_geom,
    st_3dlength(skw.geom) line_length
FROM
    trusan.wwy_3d skw --CHANGE THIS 
WHERE 
    id = 21), --CHANGE THIS 
sqq AS (
SELECT
wwy_id,
chainage,
chainage_point, 
 lsq.contour_id_v,
    lsq."L",
    lsq.closest_cont_point_v, 
    rock_dens,
	res_elev_masl,
	sf
    FROM sq
CROSS JOIN LATERAL (
    SELECT 
        pc.id AS contour_id_v,
        ST_3DShortestLine(chainage_point, pc.geom) AS "L",
        ST_3Dclosestpoint(pc.geom, chainage_point) AS closest_cont_point_v
    FROM balui.project_contours pc  --CHANGE THIS ----------------------------------
    WHERE ST_Dwithin(pc.geom, chainage_point, 1000)  --maybe do the Dwithin selction FIRST?
    ORDER BY ST_3DDistance(chainage_point, pc.geom) ASC
    LIMIT 1
) AS lsq
)
,
sqqq AS
(
SELECT  *, ((1000.0 / (rock_dens / sf)) * (res_elev_masl - st_z(chainage_point)) ) req_L_v, --density OF water 
(st_z(closest_cont_point_v) - st_z(chainage_point)) act_L_v
FROM sqq 
)
INSERT INTO trusan.steel_lining --CHANGE THIS
SELECT 
sqqq.*,   
lsq2.closest_point_on_contour_h,
    lsq2.closest_contour_id_h,
    shortest_line_h,
    st_length(shortest_line_h) "act_L_h"  
--INTO trusan.steel_lining --CHANGE THIS
    FROM sqqq 
CROSS JOIN LATERAL (
    SELECT
        pc.id AS closest_contour_id_h,
        ST_3dclosestpoint(pc.geom, chainage_point) AS closest_point_on_contour_h,
        st_3dshortestline(chainage_point, pc.geom) shortest_line_h
    FROM balui.project_contours pc -------CHANGE THIS
    WHERE 
    st_zmax(pc.geom) <= ( ceil(st_z(chainage_point) / 10.0) * 10 )  --round up TO nerest 10 
    ORDER BY ST_Distance(pc.geom, chainage_point) ASC  -- 2D distance for horizontal
    LIMIT 1
) AS lsq2;