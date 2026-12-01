DO LANGUAGE plpgsql $$
DECLARE
  counter INTEGER := 0;
  comp_river_cl geometry;  --cumputed river cl. 
  next_geom geometry;
  next_id INTEGER;
BEGIN

DROP TABLE IF EXISTS temp_table;
CREATE TEMP TABLE temp_table AS 
  	SELECT * FROM png.horton_riv_cl3 --CHANGE THIS
--  WHERE st_m(st_endpoint(geom)) > 6000
	order by st_m(st_endpoint(geom)) asc;  --start with smallest riverand work downstream 

RAISE NOTICE 'count temp_table is: % ', count(*) from temp_table; 
DELETE FROM png.riv_cl_merged;  

WHILE true LOOP
  
  -- Get starting river
  SELECT geom INTO comp_river_cl 
  FROM temp_table 
  ORDER BY ST_M(ST_EndPoint(geom)) DESC 
  LIMIT 1;

RAISE NOTICE '%, len: %, comp_river_cl is: % ', counter, st_length(comp_river_cl), st_astext(comp_river_cl);
  
  IF comp_river_cl IS NULL THEN EXIT; END IF;
  
  DELETE FROM temp_table  --what does this do ? 
  WHERE id = (SELECT id FROM temp_table ORDER BY ST_M(ST_EndPoint(geom)) DESC LIMIT 1);
  
  -- Build river network
  LOOP
    -- Find next connecting segment
    SELECT geom, id INTO next_geom, next_id --better than creating a whole new table hudnreds of times. 
    FROM temp_table 
    WHERE ST_Touches(st_startpoint(comp_river_cl), geom) ---CHNAGE THIS TO NOT TOUCHES 
    ORDER BY (st_m(st_startpoint(geom)) - st_m(st_endpoint(geom))) / st_3dlength(geom) DESC 
    LIMIT 1;
    
    IF next_geom IS NULL THEN EXIT; 
		END IF;
    
    comp_river_cl := ST_MakeLine(next_geom, comp_river_cl);
    DELETE FROM temp_table WHERE id = next_id; --take out of temp_tabel as proessed 
    
  END LOOP;
  
  -- Save if long enough
raise notice '%, length is: %', counter, st_length(comp_river_cl);
IF st_length(comp_river_cl) > 1000 THEN
    INSERT INTO png.riv_cl_merged (id, geom, length_2d) 
    VALUES (counter, comp_river_cl, ST_length(comp_river_cl) 
); 
	counter := counter + 1;
  END IF;
  
END LOOP;

END $$;
--SELECT * FROM temp_table;