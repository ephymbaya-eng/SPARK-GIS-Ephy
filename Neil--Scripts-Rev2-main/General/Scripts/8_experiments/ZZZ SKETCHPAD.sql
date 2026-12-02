--get shortest line between contour and reservoir
SELECT st_distance(pc.geom, test.wkb_geometry) dist, st_shortestline(pc.geom, test.wkb_geometry) FROM project_contours pc, test WHERE zmax = 400 ORDER BY dist LIMIT 1

-- to detect slivers https://www.bing.com/search?q=postgis%20detect%20slivers&qs=n&form=QBRE&sp=-1&lq=0&pq=postgis%20detect%20slivers&sc=9-22&sk=&cvid=DE8CC256DC904ACEB7447CF8E44F7593&ntref=1
SELECT st_longestline(geom, geom) FROM png.project_contours WHERE fid = 5248

-- join to pick out spatial difference between 2 layers: 
SELECT cp.point_geom cp, cpb.point_geom  cpb FROM cand_projects cp LEFT JOIN cand_projects_backup cpb ON ST_Dwithin (cp.point_geom, cpb.point_geom, 1) WHERE cpb.point_geom IS NULL

--SELECT st_numgeometries(geom) num FROM project_contours WHERE id = 8235 ORDER BY num NULLS LAST
SELECT id orig_id, (st_dump(geom)).geom INTO png.project_contours_rev FROM project_contours_rev

--update and reproject in one command (in current schema)
SELECT UpdateGeometrySRID('trusan','dams_cl','geom',32755);

--- TEST TO FIND DIFFERNCE BEWTEEN 3D AREAS
SELECT st_length(st_makeline(pts)), len  FROM (
SELECT (cg_3dintersection(dp.geom_rock_tin, st_force3d(dc.geom, 50))) pts, st_length(dc.geom) len
FROM dams_cl dc, dams_polysurfs dp WHERE dc.id = 3 AND dp.id = 3 ---WILL NEED A CASE CHECK TO MAKE SURE IT ISINTERSECTING OR NOT (STICK WITH ORIGINAL). 
) GROUP BY len

--to add in to ensure we don't get separated areas for cand_reservoirs. 
SELECT
  z,
st_area( ST_Collect(res_geom) )  AS geom
FROM png.cand_reservoirs
GROUP BY z;

---make layer_Styyles tabel applicable to all tables. 
SELECT * FROM layer_styles
UPDATE public.layer_styles SET f_table_schema = '%';