--SELECT count(geom) FROM balui.test GROUP BY geom ORDER BY count LIMIT 100
--contours_balui_catch_10m_merit_elv pcn, balui.catchments_buffer c 
--WHERE st_intersects(c.geom, pcn.geom) 
--AND c.id = 1 
--ORDER by num   
SELECT * FROM  balui.project_contours LIMIT 100