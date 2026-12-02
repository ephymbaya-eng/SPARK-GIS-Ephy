
DO $$

DECLARE  
dam_id 				integer := 3;
rock_bgl 			real;
g_dam_buff_pg	geometry;
g_rock_tin		geometry;
g_rock_ps 		geometry;
g_dam_full_ps 	geometry;
g_dam_net_ps		geometry;
min_z_under_dam_cl 	real;
dam_height_above_fdn real;
conts_under_dam 	int;
crest_height_masl	real;
dam_base_level_masl	real;
crest_width			real;
dam_cl_pl 			geometry;
dam_cl_pl_net		geometry; 	
toe_pl 				geometry;
heel_pl 			geometry;
dam_cl_geom		 	geometry;

BEGIN

rock_bgl := (SELECT rock_bgl_m FROM png.dams_cl dc WHERE dc.id = dam_id);

IF NOT EXISTS (SELECT true FROM png.dams_cl WHERE id = dam_id) 
	THEN
	raise notice 'dam_id not found in cl table !';
	return;
elsif rock_bgl > 0 
	then 
	raise notice 'rock_bgl is greater than 0 (i.e. above ground level)';
	return ;
END IF;

min_z_under_dam_cl := (SELECT min(st_zmin(pc.geom)) FROM png.dams_cl dc JOIN png.project_contours pc ON ST_Intersects(dc.geom, pc.geom)
WHERE dc.id = dam_id GROUP BY dc.id);

RAISE NOTICE 'min_z_under_dam is: %', min_z_under_dam_cl; 

crest_height_masl		:= (SELECT fsl + freeboard FROM png.dams_cl where id = dam_id);
crest_width 			:= (SELECT crest_width_m FROM png.dams_cl where id = dam_id); 
dam_height_above_fdn 	:= crest_height_masl - min_z_under_dam_cl - rock_bgl;
dam_base_level_masl		:= crest_height_masl - dam_height_above_fdn * 1.2;   ---why 1.2 ???

RAISE NOTICE 'crest_height_masl: %', crest_height_masl; 
RAISE NOTICE 'dam_height_above_fdn: %', dam_height_above_fdn; 
RAISE NOTICE 'dam_base_level_masl	: %', dam_base_level_masl	; 

-- MAKE THE LOWER LINES AS GEOMS FOR LATER CONVEX HULL AND BUFFER. 
dam_cl_pl 	:= (SELECT st_force2d(geom) from png.dams_cl bdc WHERE bdc.id = dam_id);
heel_pl 	:= (SELECT st_force3d(st_offsetcurve (dam_cl_pl, - (crest_width / 2 + dam_height_above_fdn * us_1v_xh)), dam_base_level_masl) FROM png.dams_cl bdc WHERE bdc.id = dam_id);
toe_pl 		:= (SELECT st_force3d(st_offsetcurve (dam_cl_pl, (crest_width / 2 + dam_height_above_fdn * ds_1v_xh)), dam_base_level_masl) FROM png.dams_cl bdc WHERE bdc.id = dam_id);	

RAISE NOTICE 'toe_pl is: %', st_astext(toe_pl);
RAISE NOTICE 'heel_pl is: %', st_astext(heel_pl);
g_dam_buff_pg	:= (SELECT st_buffer(st_convexhull(st_collect(toe_pl, heel_pl)), 20, 'endcap=square join=round') ); 
RAISE NOTICE 'g_dam_buff_pg is: %', st_astext(g_dam_buff_pg);

--CAN WE BUFFER THE BELOW ONTO A POLYSURF RATHER THEN SEPARATE PLs? OR USE THE SEPARATE PLS IN LINE EQN ABOVE
g_dam_buff_pg	:= (SELECT st_buffer(st_convexhull(st_collect(toe_pl, heel_pl)), 20, 'endcap=square join=mitre') ); 

g_rock_tin := (
SELECT st_translate(
st_constraineddelaunaytriangles (
st_union (st_intersection(pc.geom, g_dam_buff_pg)
)
), 0, 0, rock_bgl)  -- howmuch TO DROP the rock layer BY . X and Y are 0. 
)
FROM png.project_contours pc 
WHERE ST_Intersects(pc.geom, g_dam_buff_pg ) ;

g_rock_ps := (SELECT st_extrude(g_rock_tin, 0, 0, - (st_zmax(g_rock_tin) - dam_base_level_masl + 1) ) ); -- move polysurf tin down by at least 1m below lowest point of dam full

dam_cl_pl_net := cg_3dintersection(g_rock_tin, st_force3d(dam_cl_pl, crest_height_masl)) ;
RAISE NOTICE 'dam_cl_pl_net is: %', ST_AsText(dam_cl_pl_net);
 
IF ST_NumGeometries(cg_3dintersection(g_rock_tin, st_force3d(dam_cl_pl, crest_height_masl))) != 2 
THEN 
RAISE NOTICE 'dam_cl_pl_net is not 2, ST_AsText(dam_cl_pl_net): %', ST_AsText(dam_cl_pl_net);
ELSE
dam_cl_pl_net := st_makeline(dam_cl_pl_net);
RAISE NOTICE 'st_angle: %, len is: %, pi is %', abs(ST_Angle(dam_cl_pl, dam_cl_pl_net) - pi() ), ST_Length(dam_cl_pl), pi();
	IF abs(ST_Angle(dam_cl_pl, (dam_cl_pl_net)) - pi() ) < 1
			THEN
		dam_cl_pl := ST_Reverse(dam_cl_pl_net);		
			ELSE
		dam_cl_pl := dam_cl_pl_net;
			END IF;
--RAISE NOTICE 'dam_cl_pl_net is: %, len is: %', ST_AsText(dam_cl_pl_net), ST_Length(dam_cl_pl_net);
RAISE NOTICE 'st_angle: %, len is: %', ST_Angle(dam_cl_pl, dam_cl_pl_net), ST_Length(dam_cl_pl);
END IF;

SELECT 
st_extrude(
st_makepolygon(  --must be a polygon TO be extruded 
st_makeline(
ARRAY[
--toe_pl,
st_force3d(st_startpoint(st_offsetcurve(dam_cl_pl, crest_width / 2)), crest_height_masl),  --NOTE: positive distance the offset is on the left side of input line
st_force3d(st_startpoint(st_offsetcurve(dam_cl_pl, crest_width / - 2)), crest_height_masl),
--heel_pl 
 st_force3d(st_startpoint(st_offsetcurve(dam_cl_pl, - (crest_width / 2 + dam_height_above_fdn * us_1v_xh))), dam_base_level_masl),
--toe_pl 
st_force3d(st_startpoint(st_offsetcurve(dam_cl_pl, (crest_width / 2 + dam_height_above_fdn * ds_1v_xh))), dam_base_level_masl), --this 50 value IS diff BETWEEN top level and bottom level 
st_force3d(st_startpoint(st_offsetcurve(dam_cl_pl, crest_width / 2)), crest_height_masl)
] )
) 
, st_x(st_endpoint(dam_cl_pl)) - st_x(st_startpoint(dam_cl_pl)), st_y(st_endpoint(dam_cl_pl)) - st_y(st_startpoint(dam_cl_pl)), 0  --sd line so don't extrude z value
) geom
INTO g_dam_full_ps
FROM png.dams_cl dc 
WHERE id = dam_id 
; -- correct dam id;

---check if areas are covered
IF 
(SELECT st_covers(st_union(geom_rock), st_union(geom_dam)) FROM (
SELECT st_force2d((st_dump(g_dam_full_ps)).geom) geom_dam,
st_force2d((st_dump(g_rock_tin)).geom) geom_rock) ) != true
	THEN
	raise notice 'dam area is larger than tin; cannot create separate volumes';
 	ELSE 
g_dam_net_ps	:= st_3ddifference(g_dam_full_ps, g_rock_ps); 
END IF;

DELETE FROM png.dams_polysurfs WHERE id = dam_id;

INSERT INTO png.dams_polysurfs (id, geom_dam_buff_pg, geom_rock_tin, geom_dam_full_ps, rock_bgl_m, geom_rock_ps, geom_dam_net_ps, dam_height_above_fdn, dam_cl_pl) 
						VALUES (dam_id, g_dam_buff_pg, g_rock_tin, g_dam_full_ps, rock_bgl, g_rock_ps, g_dam_net_ps, dam_height_above_fdn, dam_cl_pl);

UPDATE png.dams_polysurfs dp SET vol_dam_net_m3 = st_volume(dp.geom_dam_net_ps) WHERE dp.id = dam_id;
UPDATE png.dams_polysurfs dp SET fdn_area_m2 = st_3darea(ST_3dintersection(dp.geom_dam_full_ps, dp.geom_rock_tin)) where dp.id = dam_id;

END;

$$
;

