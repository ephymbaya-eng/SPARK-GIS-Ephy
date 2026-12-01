--- default btree index (for reacnes and equality tests):
CREATE INDEX project_contours2_elev ON png.project_contours (elev)

---above for pk id 

--- 2d geom index 
CREATE INDEX cand_projects_xs_geom ON png.cand_projects USING gist (xs_geom)

---check what is in the geoemtry columsn afterwards
SELECT * FROM public.geometry_columns where f_table_schema = 'belaga'