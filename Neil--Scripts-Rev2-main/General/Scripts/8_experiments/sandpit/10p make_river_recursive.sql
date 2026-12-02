--creates river selections recursively. *** ADDS ALL BRANCHING SEGMENTS ***
WITH RECURSIVE touching_lines AS (
-- Initial query to find the first set of touching lines
SELECT * 
FROM png.river_cl3 a 
WHERE a.id = 18923  
-- Recursive query to find lines that touch the lines found in the previous step
UNION 
SELECT b.* 
FROM png.river_cl3 b
JOIN touching_lines tl ON ST_Touches(tl.geom, b.geom)
WHERE b.id != tl.id  -- Avoid self-joins
)
SELECT * 
--INTO png.test2
FROM touching_lines;
--this works but will select *all* branches