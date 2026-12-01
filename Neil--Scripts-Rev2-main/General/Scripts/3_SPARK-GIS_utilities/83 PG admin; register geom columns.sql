--check if table is in geom columns view : 
SELECT * FROM public.geometry_columns WHERE 
f_table_schema = 'belaga'
AND f_table_name = 'dams_cl'

--register exisiting geom columsn in geometry_columsn view
SELECT Populate_Geometry_Columns('balui.cand_reservoirs'::regclass);

--change the SRID
SELECT UpdateGeometrySRID('belaga', 'dams_cl', 'geom', 29874);