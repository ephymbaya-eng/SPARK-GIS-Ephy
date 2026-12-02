-- USED TO FIND BEST ROUTE e.g. FOR MAIN ACCESS TUNNEL 
SELECT find_shortest_line_with_gradient(  
    ST_GeomFromText('POINT Z(0 0 100)'),  -- First geometry with Z
    ST_GeomFromText('POINT Z(100 100 150)'),  -- Second geometry with Z
    0.1  -- Maximum allowed gradient (50% or 0.5)
);
--SELECT ST_Z(ST_3dClosestPoint(ST_GeomFromText('POINT Z(0 0 100)'), ST_GeomFromText('POINT Z(100 100 150)')))