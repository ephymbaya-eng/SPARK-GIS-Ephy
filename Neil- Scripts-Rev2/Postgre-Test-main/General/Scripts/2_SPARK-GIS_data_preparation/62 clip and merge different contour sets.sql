--extracts project_contours that do NOT overlap with lidar set and creates a new layer

SELECT pc.*, 'IFSAR-5m' source
INTO project_contours_new
FROM project_contours pc
WHERE NOT ST_Intersects(
    pc.geom, 
    ST_Buffer(
        (SELECT ST_ConvexHull(ST_Collect(cmls.geom)) 
         FROM contours_5m_lidar_simp2 cmls), 
        10
    )
);
SELECT st_geometrytype(geom) TYP FROM project_contours_new GROUP BY typ

-- addds in LIDAR contours from a different lauyer
--INSERT INTO project_contours_new (geom, elev, source) SELECT geom , st_zmax(geom), 'contours_5m_lidar_simp2' FROM contours_5m_lidar_simp2
