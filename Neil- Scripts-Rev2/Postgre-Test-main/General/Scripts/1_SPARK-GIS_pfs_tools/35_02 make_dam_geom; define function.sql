---this only needs to be run once on your schema; thereafter you can run with "SELECT trusan.make_dam_geom(7)" and view resulst in "dams_polysurfs" table. 
---change the schema name from "public" to your schema
CREATE OR REPLACE FUNCTION trusan.make_dam_geom(dam_id integer) 
 RETURNS void
 LANGUAGE plpgsql
AS $function$

DECLARE  
v_rock_bgl 				real;
g_dam_buff_pg			geometry;
g_rock_tin				geometry;
g_rock_ps 				geometry;
g_dam_full_ps 			geometry;
g_dam_net_ps			geometry;
v_min_z_under_dam_cl 	real;
v_dam_height_above_fdn 	real;
v_crest_level			real;
v_dam_base_level		real;
v_crest_width			real;
v_us_1v_xh				real;
v_ds_1v_xh				real;
v_crest_face_height		real;
v_dam_body_height		real;
g_dam_cl_pl 			geometry;
g_dam_cl_pl_net			geometry; 	
g_toe_pl 				geometry;
g_heel_pl 				geometry;


BEGIN

SELECT 
dc.rock_bgl_m,
dc.fsl + dc.freeboard,
dc.crest_width_m,
st_force2d(dc.geom), --initially required as 2d for offsetting the dam base levels. 
us_1v_xh,
ds_1v_xh,
vert_top_face_m
INTO
v_rock_bgl,
v_crest_level,
v_crest_width,
g_dam_cl_pl, 
v_us_1v_xh,
v_ds_1v_xh,
v_crest_face_height
 
FROM trusan.dams_cl dc WHERE dc.id = dam_id;

IF NOT EXISTS (SELECT true FROM trusan.dams_cl WHERE id = dam_id) 
	THEN
	raise EXCEPTION 'dam_id not found in cl table !';
--	return 	;
elsif v_rock_bgl < 0 
	then 
	raise EXCEPTION 'v_rock_bgl is less than 0 (i.e. above ground level)';
--	return ;
END IF;
 
v_min_z_under_dam_cl := (SELECT min(st_zmin(pc.geom)) FROM trusan.dams_cl dc JOIN trusan.project_contours pc ON ST_Intersects(dc.geom, pc.geom)
WHERE dc.id = dam_id GROUP BY dc.id);


IF v_crest_face_height IS NULL THEN v_crest_face_height := 0;
ELSIF v_crest_face_height < 0 THEN RAISE EXCEPTION 'v_crest_face_height less than 0!';
END IF;

v_dam_height_above_fdn 	:= v_crest_level - v_min_z_under_dam_cl + v_rock_bgl ;  ---SUBTRACT vert_top_face_m
v_dam_base_level		:= v_crest_level - (v_dam_height_above_fdn ) * 1.2;   ---why 1.2 ???	Make sure dam is always in rock. 
v_dam_body_height		:= v_crest_level - v_crest_face_height - v_dam_base_level;

RAISE NOTICE 'v_crest_face_height: %', v_crest_face_height; 
RAISE NOTICE 'min_z_under_dam is: %', v_min_z_under_dam_cl; 
RAISE NOTICE 'v_crest_level: %', v_crest_level; 
RAISE NOTICE 'v_dam_height_above_fdn : %', v_dam_height_above_fdn; 
RAISE NOTICE 'v_dam_base_level	: %', v_dam_base_level	; 
RAISE NOTICE 'v_dam_body_height	: %', v_dam_body_height	;

-- MAKE THE LOWER LINES AS GEOMS FOR LATER CONVEX HULL AND BUFFER. 
g_heel_pl 	:= st_force3d(st_offsetcurve (g_dam_cl_pl, - (v_crest_width / 2 + v_dam_body_height * v_us_1v_xh )), v_dam_base_level); --1.2 need to add into actual poly below. COORD MISMATCH.
g_toe_pl 	:= st_force3d(st_offsetcurve (g_dam_cl_pl, (v_crest_width / 2 + v_dam_body_height * v_ds_1v_xh )), v_dam_base_level);	

RAISE NOTICE 'g_toe_pl is: %', st_astext(g_toe_pl);
RAISE NOTICE 'g_heel_pl is: %', st_astext(g_heel_pl);
g_dam_buff_pg	:= (SELECT st_buffer(st_convexhull(st_collect(g_toe_pl, g_heel_pl)), 20, 'endcap=square join=mitre') ); 

g_rock_tin := (
SELECT st_translate(
st_constraineddelaunaytriangles (
st_union (st_intersection(pc.geom, g_dam_buff_pg)
)
), 0, 0, - v_rock_bgl)  -- howmuch TO DROP the rock layer BY . X and Y are 0. 
)
FROM trusan.project_contours pc 
WHERE ST_Intersects(pc.geom, g_dam_buff_pg ) ; 

g_dam_cl_pl := st_force3d(g_dam_cl_pl, v_crest_level);
RAISE NOTICE '1. g_dam_cl_pl is %', ST_AsText(g_dam_cl_pl);
g_dam_cl_pl_net := cg_3dintersection(g_rock_tin, g_dam_cl_pl );
RAISE NOTICE '2. g_dam_cl_pl_net is %', ST_AsText(g_dam_cl_pl_net);
 
IF ST_NumGeometries(g_dam_cl_pl_net) > 2 THEN 
	RAISE EXCEPTION 'g_dam_cl_pl_net greater than 2, break into separate dams:  %', ST_AsText(g_dam_cl_pl_net);
ELSIF ST_NumGeometries(g_dam_cl_pl_net ) < 2 THEN 
	RAISE NOTICE 'g_dam_cl_pl_net is not 2, ST_AsText(g_dam_cl_pl_net): %', ST_AsText(g_dam_cl_pl_net);
g_dam_cl_pl_net := g_dam_cl_pl ;
ELSE 
g_dam_cl_pl_net := st_makeline(g_dam_cl_pl_net);
END IF;

RAISE NOTICE 'st_angle sin abs: %, g_dam_cl_pl len is: %', (cos(ST_Angle(g_dam_cl_pl, g_dam_cl_pl_net) ) ), ST_Length(g_dam_cl_pl);
	IF (cos(ST_Angle(g_dam_cl_pl, g_dam_cl_pl_net) ) ) < 0.9 --check if the 
			THEN
		g_dam_cl_pl_net := ST_Reverse(g_dam_cl_pl_net);		
			ELSE
		g_dam_cl_pl_net := g_dam_cl_pl_net;
			END IF;
--RAISE NOTICE 'g_dam_cl_pl_net is: %, len is: %', ST_AsText(g_dam_cl_pl_net), ST_Length(g_dam_cl_pl_net);
RAISE NOTICE 'st_angle: %, g_dam_cl_pl_net len is: %', ST_Angle(g_dam_cl_pl, g_dam_cl_pl_net), ST_Length(g_dam_cl_pl_net);



g_dam_full_ps :=   --added this in. 
st_extrude(
st_makepolygon(  --must be a polygon TO be extruded 
st_makeline(
ARRAY[ 
st_force3d(st_startpoint(st_offsetcurve(g_dam_cl_pl_net, v_crest_width / 2)), v_crest_level),   --NOTE: positive distance the offset is on the left side of input line
st_force3d(st_startpoint(st_offsetcurve(g_dam_cl_pl_net, v_crest_width / - 2)), v_crest_level), ---ST_OffsetCurve returns 2D line from 3D line, hence needs ST_Force3D. 
CASE WHEN v_crest_face_height = 0 THEN NULL ELSE
	st_translate(st_force3d(st_startpoint(st_offsetcurve(g_dam_cl_pl_net, v_crest_width / - 2)), v_crest_level), 0, 0, - v_crest_face_height) END,
 st_force3d(st_startpoint(st_offsetcurve(g_dam_cl_pl_net, - (v_crest_width / 2 + v_dam_body_height * v_us_1v_xh))), v_dam_base_level),
st_force3d(st_startpoint(st_offsetcurve(g_dam_cl_pl_net, (v_crest_width / 2 + v_dam_body_height * v_ds_1v_xh))), v_dam_base_level),
CASE WHEN v_crest_face_height = 0 THEN NULL ELSE 
	st_translate(st_force3d(st_startpoint(st_offsetcurve(g_dam_cl_pl_net, v_crest_width / 2)), v_crest_level), 0, 0, - v_crest_face_height) END,
st_force3d(st_startpoint(st_offsetcurve(g_dam_cl_pl_net, v_crest_width / 2)), v_crest_level)
] )
) 
, st_x(st_endpoint(g_dam_cl_pl_net)) - st_x(st_startpoint(g_dam_cl_pl_net)), st_y(st_endpoint(g_dam_cl_pl_net)) - st_y(st_startpoint(g_dam_cl_pl_net)), 0  --sd line so don't extrude z value
) geom
; 

RAISE NOTICE 'g_dam_cl_pl_net is: %, creating g_rock_ps', ST_AsText(g_dam_cl_pl_net);
g_rock_ps := st_extrude(g_rock_tin, 0, 0, - (st_zmax(g_rock_tin) - v_dam_base_level - 1) ) ; -- move polysurf tin down by at least 1m below lowest point of dam full

---check if areas are covered
IF st_zmin(g_dam_full_ps) > st_zmin(g_rock_tin)
    THEN RAISE EXCEPTION 'dam_id %: dam base % is above rock_tin % ! 1.2 factor insufficient for this valley geometry', dam_id, st_zmin(g_dam_full_ps), st_zmin(g_rock_tin);
ELSIF (SELECT st_covers(st_union(geom_rock), st_union(geom_dam)) FROM (
    SELECT st_force2d((st_dump(g_dam_full_ps)).geom) geom_dam,
           st_force2d((st_dump(g_rock_tin)).geom) geom_rock) ) != true
    THEN RAISE EXCEPTION 'dam_id %: dam area is larger than tin!  increase g_dam_buff_pg value ', dam_id;
ELSE
    g_dam_net_ps := st_3ddifference(g_dam_full_ps, g_rock_ps);
END IF;

DELETE FROM trusan.dams_polysurfs WHERE id = dam_id;

INSERT INTO trusan.dams_polysurfs 
	(id, geom_dam_buff_pg, 
	geom_rock_tin, 
	geom_dam_full_ps, 
	rock_bgl_m, 
	geom_rock_ps, 
	geom_dam_net_ps, 
	dam_height_above_fdn, 
	geom_dam_cl_net, 
	length_dam_cl_pl_net,
	vol_dam_net_m3,
	fdn_area_m2
	 ) 
		VALUES 
	(dam_id, 
	g_dam_buff_pg, 
	g_rock_tin, 
	g_dam_full_ps, 
	v_rock_bgl, 
	g_rock_ps, 
	g_dam_net_ps, 
	v_dam_height_above_fdn, 
	g_dam_cl_pl_net, 
	ST_Length(g_dam_cl_pl_net),
	st_volume(g_dam_net_ps),
	ST_3darea( ST_3dintersection(g_dam_full_ps, g_rock_tin) ) ); 

END;
 
$function$ 

---TO ADD INTO geom_tin_net TO REMOVE UNNECESSARY TRIANGLES (TAKES 69s BEFORE, 23s after removing unnecesasry TRIANGS FOR 1: TUTOH#177) :
--WITH sq AS 
--(
--SELECT 
--ST_Force2D((ST_Dump(geom_dam_full_ps)).geom) geom, geom_rock_tin, geom_dam_full_ps
-- FROM trusan.dams_polysurfs where id = 1
--),
--sqq AS (
--SELECT 
--st_convexhull(st_collect(geom ) ) dam_conv_hull,  
--(st_dump(geom_rock_tin)).PATH[1], (st_dump(geom_rock_tin)).geom tins_geom, geom_dam_full_ps
--FROM sq
--GROUP BY geom_rock_tin, geom_dam_full_ps
--)
--SELECT st_3ddifference(geom_dam_full_ps, st_collect(tins_geom)), geom_dam_full_ps FROM sqq WHERE st_intersects(dam_conv_hull,  tins_geom)
--GROUP BY geom_dam_full_ps