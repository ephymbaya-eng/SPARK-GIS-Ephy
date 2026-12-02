--creates contours that intersect with contour geometries and then splits them
---how to check if start / end points match. Specific topology check ???
WITH sq AS 
(
SELECT xs_geom, st_intersection(xl.xs_geom, pc.geom) geom, pc.geom cont_geom
FROM contours_dem_burn pc, xs_lines xl WHERE xl.PATH = 10  --CHANGE this 
AND st_intersects(pc.geom, xl.xs_geom)
),
sqq AS
(
SELECT st_linefrommultipoint(geom) xs_zline_geom, 
(st_split(cont_geom, st_linefrommultipoint(geom))) collection
FROM sq WHERE st_geometrytype(sq.geom) = 'ST_MultiPoint'
),
sqqq AS
(
SELECT  xs_zline_geom, generate_series(1, ST_NumGeometries(collection)) as element_index,
        ST_GeometryN(collection, generate_series(1, ST_NumGeometries(collection))) as element_geom
    FROM sqq
    )
    SELECT * FROM sqqq