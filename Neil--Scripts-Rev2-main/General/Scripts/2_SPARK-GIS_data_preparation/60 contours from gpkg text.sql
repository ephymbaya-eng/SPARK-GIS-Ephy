--create geoemtry from text layer and assign SRID.
SELECT fid, (st_setsrid(st_geomfromtext(geom), 32755)) geom, "ELEV" elev INTO png.project_contours FROM png.png_project_contours_gpkg 
CREATE INDEX "sidx_project_contours_geom" ON "png"."project_contours" USING GIST("geom")
VACUUM FULL png.project_contours
ALTER TABLE png.project_contours ADD CONSTRAINT pk_fid PRIMARY KEY (fid)
SELECT ST_NumGeometries(geom) num, st_dump(geom), * FROM png.project_contours ORDER BY num desc
WITH sq AS 
(SELECT (st_isring(geom)) closed, geom FROM png.project_contours)
SELECT closed, count(closed) FROM sq GROUP BY sq.closed
