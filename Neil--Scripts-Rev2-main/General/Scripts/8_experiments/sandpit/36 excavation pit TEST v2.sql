DO $$
DECLARE
    berm_height_m double precision := 5; -- Declare an integer variable
    slp_1v_xh double precision := 0.2;
    berm_corridor_m double precision := 4;
    cand_geom geometry;
    z_value double precision;
    current_buffer_geom geometry;
    counter integer := 0;
    loop_check bool := true;
    cont_max_z double precision;
    
    -- New variables for TIN generation
    prev_buffer_geom geometry;
    corridor_geom geometry;
    berm_geom geometry;
    donut_tin geometry;
    berm_tin geometry;
    combined_tin geometry;
    geom_excav_tin geometry;
    all_boundaries geometry;
geom_surf_tin geometry;
geom_surf_ps geometry; 
geom_excav_ps geometry;


BEGIN

SELECT geom INTO cand_geom FROM sg_belaga_ph_new WHERE id = 3;

RAISE NOTICE 'cand_geom is: %', st_geometrytype(cand_geom);

IF st_zmax(cand_geom) != st_zmin(cand_geom) THEN
    RAISE NOTICE 'geometry is not level, stopping';
    RETURN;
ELSE
    RAISE NOTICE 'geometry is level, continuing';
    SELECT st_zmax(cand_geom) INTO z_value;
END IF;

SELECT st_force3d(st_buffer(cand_geom, berm_corridor_m), z_value) INTO current_buffer_geom;

--DELETE FROM public.excav_intersections;

-- Drop and recreate table to ensure correct geometry type
DROP TABLE IF EXISTS public.excav_tins;
CREATE TABLE public.excav_tins (
    id SERIAL PRIMARY KEY, 
    tin_geom geometry(TINZ), 
    z_value double precision,
    created_at timestamp DEFAULT NOW()
);

-- Store initial buffer as previous for first iteration
prev_buffer_geom := current_buffer_geom;

WHILE loop_check = true LOOP
        
    -- Increment Z value
    z_value := z_value + berm_height_m;
    
    -- Create berm buffer (inner)
    berm_geom := st_force3d(st_simplify(st_buffer(current_buffer_geom, berm_height_m * slp_1v_xh), 2), z_value);
    INSERT INTO public.excav_intersections (buffer_geom, z_value) VALUES (berm_geom, z_value);
    
    -- Create corridor buffer (outer)
    corridor_geom := st_force3d(st_simplify(st_buffer(berm_geom, berm_corridor_m), 2), z_value);
    INSERT INTO public.excav_intersections (buffer_geom, z_value) VALUES (corridor_geom, z_value);
    
    -- Generate TINs for this level
    BEGIN
        -- Create TIN for the berm area (between previous buffer and current berm)
        IF prev_buffer_geom IS NOT NULL THEN
            -- Create TIN for berm area using ST_Difference
            berm_tin := ST_ConstrainedDelaunayTriangles(
                ST_Difference(berm_geom, prev_buffer_geom)
            );
            
            -- Create TIN for corridor area using ST_Difference
            donut_tin := ST_ConstrainedDelaunayTriangles(
                ST_Difference(corridor_geom, berm_geom)
            );
            
            -- Merge TINs for this level
            combined_tin := ST_Union(berm_tin, donut_tin);
            
            -- Insert combined TIN
            INSERT INTO public.excav_tins (tin_geom, z_value) VALUES (combined_tin, z_value);
            
            RAISE NOTICE 'Created TIN for level % with % triangles', z_value, ST_NumGeometries(combined_tin);
        END IF;
    EXCEPTION WHEN OTHERS THEN --at end of BEGIN/END block . WHEN OTHERS clause catches all exceptions you have not explicitly handled.
            RAISE NOTICE '%: Error creating TIN at level %: %', SQLSTATE, z_value, SQLERRM;
    END;
    
    -- Check contour intersection
    SELECT max(st_zmax(geom)) INTO cont_max_z FROM public.project_contours pc WHERE ST_intersects(corridor_geom, pc.geom);
    
    RAISE NOTICE 'max contour z is %', cont_max_z;
    RAISE NOTICE 'z_value is now %', z_value;
    RAISE NOTICE 'buffer is %', st_astext(corridor_geom);
    
    IF z_value > cont_max_z THEN
        loop_check := false;
        RAISE NOTICE 'z_value greater than contour, terminating loop';
    END IF;
    
    -- Store current berm as previous for next iteration
    prev_buffer_geom := berm_geom;
    current_buffer_geom := corridor_geom;
    
    counter := counter + 1;
    
END LOOP;

-- Create final combined TIN with preserved boundaries
BEGIN
    -- Clear table for final TIN to ensure correct geometry type
    DELETE FROM public.excav_final_tin;

    -- Collect all boundary rings from all levels as constraints
    SELECT ST_Collect(
        ARRAY(
            SELECT ST_ExteriorRing(ei.buffer_geom) 
            FROM public.excav_intersections ei 
            ORDER BY ei.z_value
        )
    ) INTO all_boundaries;
    
    geom_excav_tin := ST_ConstrainedDelaunayTriangles(all_boundaries);     -- Create single constrained TIN with all boundaries as breaklines
    
WITH sq AS (
SELECT st_union(st_force2d(geom_excav_tin)) geom  --converts geom_excav_tin into a 2d polygion for clipping 
) 
SELECT st_constraineddelaunaytriangles(st_union(st_intersection(pc.geom, sq.geom))) geom
INTO geom_surf_tin 		--create a tin from the intersecitoned & unioned contours 
FROM public.project_contours pc, sq
	WHERE ST_Intersects(pc.geom, sq.geom) ;

--SELECT st_dump(st_extrude(geom_surf_tin, 0, 0, -100)) FROM excav_geom_excav_tin;
geom_surf_ps := st_extrude(geom_surf_tin, 0, 0, st_zmin(geom_excav_tin) - st_zmax(geom_surf_tin) -1 ) ;

geom_excav_ps := st_extrude(geom_excav_tin, 0, 0, 100);

    -- Insert the final combined TIN
    INSERT INTO public.excav_final_tin (tin_geom, triangle_count, geom_surf_tin, geom_surf_ps, geom_excav_ps) 
		VALUES (geom_excav_tin, ST_NumGeometries(geom_excav_tin), geom_surf_tin, geom_surf_ps, geom_excav_ps);
    
    RAISE NOTICE 'Created final constrained TIN with % triangles and preserved boundaries', ST_NumGeometries(geom_excav_tin);
END;

RAISE NOTICE 'Loop completed after % iterations', counter; 


END $$;