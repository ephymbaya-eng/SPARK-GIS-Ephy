DO LANGUAGE plpgsql $$
DECLARE
    -- Parameters
    start_z real := 640;  
    end_z real := 540; 
    -- [Chainage, Elevation]
    drop_shaft_coords real[][] := ARRAY[[2937, 640], [2937, 540]]; --drop shaft X and z values
    wwy_id int4 := 21;   

    -- Variables
    line_geom geometry;
    line_len_2d real;
    point real[];
    rec RECORD;
    idx int := 1; 
BEGIN
    -- Get the 2D base geometry
    SELECT ST_Force2D(geom) INTO line_geom FROM trusan.wwy_3d WHERE id = wwy_id;
    
    IF line_geom IS NULL THEN
        RAISE EXCEPTION 'No geometry found for ID %', wwy_id;
    END IF;

    line_len_2d := ST_Length(line_geom);

    -- Prepare temp table with order tracking
    DROP TABLE IF EXISTS temp_line;
    CREATE TEMPORARY TABLE temp_line (
        points geometry, 
        frac real, 
        known_z real,
        insert_order int
    );

    -- 1. Insert original vertices (Assigned order 0 to keep them as "base")
    INSERT INTO temp_line (points, frac, insert_order)
    SELECT 
        ST_Force2D((ST_DumpPoints(line_geom)).geom), 
        ST_LineLocatePoint(line_geom, ST_Force2D((ST_DumpPoints(line_geom)).geom)),
        0
    FROM trusan.wwy_3d WHERE id = wwy_id;

    -- 2. Insert drop shafts using the manual index
    FOREACH point SLICE 1 IN ARRAY drop_shaft_coords LOOP
        IF point[1] > line_len_2d THEN
            RAISE NOTICE 'Skipping point: Chainage % is greater than line length %', point[1], line_len_2d;
            CONTINUE;
        END IF; 

        INSERT INTO temp_line (points, frac, known_z, insert_order) 
        VALUES (
            ST_LineInterpolatePoint(line_geom, point[1] / line_len_2d), 
            point[1] / line_len_2d,
            point[2],
            idx
        );
        idx := idx + 1;
    END LOOP;

    -- Set boundary elevations
    UPDATE temp_line SET known_z = start_z WHERE frac = 0;
    UPDATE temp_line SET known_z = end_z WHERE frac = 1;

    -- 3. Interpolation Logic
    DROP TABLE IF EXISTS final_points;
    CREATE TEMPORARY TABLE final_points AS
    WITH groups AS (
        -- Create 'islands' of known Z values
        SELECT *,
            COUNT(known_z) OVER (ORDER BY frac, insert_order) as grp_prev,
            COUNT(known_z) OVER (ORDER BY frac DESC, insert_order DESC) as grp_next
        FROM temp_line
    ),
    bounds AS (
        -- Find the nearest surrounding known elevations
        SELECT *,
            FIRST_VALUE(known_z) OVER (PARTITION BY grp_prev ORDER BY frac, insert_order) as prev_z,
            FIRST_VALUE(known_z) OVER (PARTITION BY grp_next ORDER BY frac DESC, insert_order DESC) as next_z,
            FIRST_VALUE(frac) OVER (PARTITION BY grp_prev ORDER BY frac, insert_order) as prev_f,
            FIRST_VALUE(frac) OVER (PARTITION BY grp_next ORDER BY frac DESC, insert_order DESC) as next_f
        FROM groups
    ),
    interpolated AS (
        SELECT 
            ST_SetSRID(
                ST_MakePoint(
                    ST_X(points), 
                    ST_Y(points), 
                    COALESCE(
                        known_z, 
                        prev_z + (frac - prev_f) * (next_z - prev_z) / NULLIF(next_f - prev_f, 0)
                    )
                ), 
                ST_SRID(line_geom)
            ) as points_3d,
            frac,
            insert_order
        FROM bounds
    )
    -- Use DISTINCT ON to handle duplicate chainages (points at the exact same location)
    SELECT DISTINCT ON (frac, insert_order) * FROM interpolated 
    ORDER BY frac, insert_order;

    -- Final Visual Feedback
    FOR rec IN SELECT ST_AsText(points_3d) as pt, frac FROM final_points ORDER BY frac LOOP
        RAISE NOTICE 'Result Point: % at Fraction %', rec.pt, rec.frac;
    END LOOP;

--added this in to update the table afterwards. 
UPDATE trusan.wwy_3d SET geom = (SELECT st_makeline(points_3d ORDER BY frac, insert_order) FROM final_points) WHERE id = wwy_id; 

END $$;

--SELECT * FROM temp_line ORDER BY frac;
--INSERT INTO trusan.wwy_3d (id, name, geom) VALUES (8, 'Trusan 2 - 3d', (SELECT st_makeline(fp.points_3d ORDER BY frac) FROM final_points fp)); 
-- SELECT *,
--            COUNT(known_z) OVER (ORDER BY frac) as grp_prev,
--            COUNT(known_z) OVER (ORDER BY frac DESC) as grp_next
--        FROM temp_line ORDER BY frac;
--SELECT 
--st_3dlength(st_makeline(points_3d ORDER BY frac, insert_order))
----*  
--FROM final_points