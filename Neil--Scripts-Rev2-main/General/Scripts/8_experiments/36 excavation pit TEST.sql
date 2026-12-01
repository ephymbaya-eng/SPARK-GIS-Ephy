DO $$
DECLARE
    berm_height_m double precision := 5; -- Declare an integer variable
	slp_1v_xh double precision := 0.2;
	berm_corridor_m double precision := 4;
	cand_geom geometry;
	z_value double precision; 
	buffer_geom geometry;
	counter integer := 0 ;
	loop_check bool := true;
	cont_max_z double precision; 
	
BEGIN

select geom into cand_geom FROM sg_belaga_ph_new WHERE id = 3;

raise notice 'cand_geom is: %', st_geometrytype(cand_geom);

if st_zmax(cand_geom) != st_zmin(cand_geom) then 
	raise notice 'geometry is not level, stopping';
return;
	else
	raise notice 'geometry is level, continuing';
	select st_zmax(cand_geom) into z_value;
end if;

select st_force3d(st_buffer(cand_geom, berm_corridor_m), z_value) into buffer_geom;

delete from public.excav_intersections ;
--create table public.excav_intersections as SELECT buffer_geom, z_value;

--while loop_check = true loop
while loop_check = true loop
	  raise notice 'statements %', counter;
	--insert buffer_geom into public.excav_intersections;  MAKE THIS WORK 
	z_value := z_value + berm_height_m;
	buffer_geom := st_force3d(st_simplify (st_buffer(buffer_geom, berm_height_m * slp_1v_xh), 2), z_value) ;
	insert into public.excav_intersections (buffer_geom, z_value) VALUES (buffer_geom, z_value); 
	buffer_geom := st_force3d(st_simplify (st_buffer(buffer_geom, berm_corridor_m), 2), z_value) ;
	insert into public.excav_intersections (buffer_geom, z_value) VALUES (buffer_geom, z_value); 
	cont_max_z := max(st_zmax(geom)) from public.project_contours pc where ST_intersects (buffer_geom, pc.geom) ;
	raise notice 'max contour z is %', cont_max_z ;
	raise notice 'z_value is now %', z_value;
	raise notice 'buffer is %', st_astext(buffer_geom);
	if z_value > cont_max_z then 
		loop_check := false;
		raise notice 'z_value greater than contour, terminating loop';
	end if; 
--	counter := counter + 1; 
end loop;

-- REDUCE THE NUMBER POINTS IN A BUFFER,. TRY ON THE LARGEST BUFFER AND SEE HOW MANY. 

END $$;
--LANGUAGE plpgsql;

--SELECT * FROM _x;
--SELECT
--    ST_DelaunayTriangles(
--        ST_Union(ST_GeomFromText('POLYGON((175 150, 20 40,
--            50 60, 125 100, 175 150))'),
--        ST_Buffer(ST_GeomFromText('POINT(110 170)'), 20)
--        ))
--     As  dtriag;