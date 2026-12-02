-- Start with the smallest endpoint M, append connecting segments with the same value, write to riv_cl_merged.
DO LANGUAGE plpgsql $$
DECLARE
  -- regclass resolves schema-qualified names and checks that both tables exist.
  	riv_tbl_src regclass := 'png.horton_riv_cl3'::regclass;
  	riv_tbl_dest regclass := 'png.riv_cl_merged'::regclass; 
	counter INTEGER := 0;
  	comp_river RECORD;
  	next_geom geometry;
  	next_id INTEGER;
BEGIN

DROP TABLE IF EXISTS holder;

EXECUTE format ('CREATE TEMP TABLE holder AS 
  SELECT * FROM %s ORDER BY st_m(st_endpoint(geom)) ASC', riv_tbl_src);

RAISE NOTICE 'count holder is: % ', (SELECT count(*) FROM holder);

EXECUTE format ('DELETE FROM %s ', riv_tbl_dest);
--DELETE FROM png.riv_cl_merged; 

WHILE true LOOP
  
  -- Get starting river with the smallest endpoint M
  SELECT id, geom, value INTO comp_river 
  FROM holder 
  ORDER BY ST_M(ST_EndPoint(geom)) ASC, id ASC
  LIMIT 1;
  
  RAISE NOTICE '%, len: %, comp_river_cl is: % ', counter, st_length(comp_river.geom), st_astext(comp_river.geom);

  IF comp_river.geom IS NULL THEN EXIT; END IF;  --exists loop when no more geom to process. 
  
  DELETE FROM holder 
  WHERE id = comp_river.id;
  
  -- Build river network
  LOOP
    -- Find a segment whose start equals the current reach's end, with the same value
    SELECT geom, id INTO next_geom, next_id --better than creating a whole new table hudnreds of times. 
    FROM holder 
    WHERE ST_Equals(ST_EndPoint(comp_river.geom), ST_StartPoint(geom))
      AND value = comp_river.value
    ORDER BY (st_m(st_startpoint(geom)) - st_m(st_endpoint(geom))) / st_3dlength(geom) DESC 
    LIMIT 1;
    
    IF next_geom IS NULL THEN EXIT; 
		END IF;
    
    comp_river.geom := ST_MakeLine(comp_river.geom, next_geom);
    DELETE FROM holder WHERE id = next_id;
    
  END LOOP;
  
  -- Save if long enough
  RAISE NOTICE '%, length is: %', counter, st_length(comp_river.geom);
  IF st_length(comp_river.geom) > 1000 THEN
    EXECUTE format(
      'INSERT INTO %s (id, geom, length_2d, start_z, end_z, value)
       VALUES ($1, $2, round(ST_Length($2)),
         ST_Z(ST_StartPoint($2)), ST_Z(ST_EndPoint($2)), $3 )',
      riv_tbl_dest
    ) USING counter, comp_river.geom, comp_river.value;
	counter := counter + 1;
  END IF;
  
END LOOP;

END $$;
