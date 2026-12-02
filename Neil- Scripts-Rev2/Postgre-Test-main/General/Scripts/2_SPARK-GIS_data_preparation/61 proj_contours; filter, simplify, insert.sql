-- select sum(st_npoints(st_simplify(geom, 1))) from "10m_contours_ifsar"
INSERT INTO public.project_contours (elev, source, geom)
SELECT 
st_zmax(geom) elev,
'trusan.contours_5m_int_clipped_catchment_boundary' source,
st_setsrid(st_simplify(geom, 2), 29874) geom 
--INTO public.project_contours_test -- CHANGE this
FROM 
contours_5m_int_clipped_catchment_boundary cmiccb
WHERE elev::int % 10 = 0

--if id is not serial id
--SELECT max(id) FROM belaga.project_contours
INSERT INTO belaga.project_contours (id, elev, geom, source) 
SELECT (41124 + (row_number() OVER (ORDER BY st_zmax(geom) asc)) )
, elev::int4,
--st_numgeometries(geom) ng, 
st_setsrid(st_force3d(st_force2d((st_dump(geom)).geom), elev ) , 29874),
'tutoh_contours_10m_clipped_catchment_boundary_simp2'
FROM belaga.tutoh_contours_10m_clipped_catchment_boundary_simp2 tcmccbs 

--to moved from live "project_contours" to holder:
INSERT INTO png.project_contours_merit (id, geom, elev, source) SELECT * FROM project_contours

--to moev from holder into live:
	--echeck the sequence:
SELECT pg_get_serial_sequence('project_contours', 'id');
ALTER SEQUENCE png.cand_tunnels_id_seq RESTART WITH 1;
DELETE FROM png.project_contours; 
INSERT INTO png.project_contours (geom, elev, source) 
SELECT geom, elev, 'FABDEM Medium Contouring 3D' source FROM png.project_contours_fabdem

