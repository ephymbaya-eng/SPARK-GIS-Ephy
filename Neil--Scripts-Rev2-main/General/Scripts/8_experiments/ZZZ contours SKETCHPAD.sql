---check if geom is valisd
--SELECT st_isvalid(geom), count(*) FROM project_contours2 pc GROUP BY st_isvalid LIMIT 100

--- to see if tehere is a bounding box or data tarsnfer issue 

--- to see what the longest contoure being pulled for each cp_id 
SELECT 
    cp.id cp_id, 
    pc.id contour_id, 
    ST_NPoints(pc.geom) AS input_vertices,
    pg_size_pretty(pg_column_size(pc.geom)::bigint) AS input_size -- Explicit cast added here
    FROM png.cand_projects cp
JOIN png.project_contours2 pc ON ST_Intersects(pc.geom, cp.xs_geom)
WHERE cp.rcl_Id = 43
ORDER BY pg_column_size(pc.geom) DESC
LIMIT 10;


--to see if vertex density is a bottlementck: 
SELECT 
    cp.id AS cp_id, 
    cp.rcl_id, 
    ST_Envelope(ST_Intersection(cp.xs_geom, pc.geom)) AS int_bbox, 
    ST_Envelope(pc.geom) AS cont_bbox, 
    ST_Envelope(cp.xs_geom) AS xs_bbox
FROM png.cand_projects cp
JOIN png.project_contours2 pc ON ST_Intersects(pc.geom, cp.xs_geom)
WHERE cp.rcl_Id = 43;


---use ST_Subdivide to avoid massive contours. CHECK THSI WORKS WITH AN INDEX?  GEMINI
WITH subdivided_contours AS (
    SELECT 
        id, 
        ST_Subdivide(geom, 512) as geom_part -- Breaks polygon into pieces of max 512 vertices
    FROM png.project_contours2
    WHERE ST_Intersects(geom, (SELECT xs_geom FROM png.cand_projects WHERE rcl_Id = 43 LIMIT 1))
)
SELECT 
    cp.id as cp_id, 
    cp.rcl_id, 
    ST_Intersection(cp.xs_geom, sc.geom_part) as int_geom
FROM png.cand_projects cp
JOIN subdivided_contours sc ON ST_Intersects(sc.geom_part, cp.xs_geom)
WHERE cp.rcl_Id = 43;


---selects contours that touch the original with same elev 
SELECT sq.*, st_relate(sq.geom, pc.geom) FROM project_contours2 pc 
JOIN 
(SELECT * FROM 
project_contours2 pc2 WHERE 
pc2.elev = 0) sq ON st_touches (pc.geom, sq.geom)
WHERE pc.id = 14310

---function to cluster and linemerge proj_contours from orig_id 
WITH sq AS 
(SELECT *, st_clusterintersectingwin(geom) OVER () AS win FROM project_contours WHERE orig_id = 8152)
SELECT win, (st_linemerge(st_collect(geom))) FROM sq GROUP BY win --linemerge will give multiline if 3-way junction


---test relate /  touch / intersection between contours:
SELECT rc1.*, rc2.*, st_relate (rc1.geom, rc2.geom), st_touches(rc1.geom, rc2.geom), st_intersects(rc1.geom, rc2.geom) 
FROM river_cl2 rc1 LEFT OUTER JOIN river_cl2 rc2 ON st_intersects(st_startpoint(rc1.geom), rc2.geom) AND rc1.id <> rc2.id WHERE rc1.id = 51032 