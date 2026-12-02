INSERT INTO belaga.project_contours (id, geom, elev, "source")
SELECT 
id,
(st_dump(st_setsrid(st_force3d(st_simplify(st_force2d(geom), 2),elev), 29874))).geom,
elev,
'project_contours_tutoh_10m_ifsar' "source"
FROM 
belaga.project_contours_tutoh_10m_ifsar pctmi