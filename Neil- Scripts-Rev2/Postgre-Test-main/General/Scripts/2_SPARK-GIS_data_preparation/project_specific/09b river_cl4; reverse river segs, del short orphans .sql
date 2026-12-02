--reverses linestringzm where m value (flow area) of startpoint is higher than endpoint i.e. rievr is flowing in wrong direction
SELECT id, 
CASE 
	WHEN startm > endm then st_reverse(geom)
	ELSE geom
	END AS geom
INTO river_cl2 ---CHANGE THIS
FROM 
(SELECT st_m(st_startpoint(geom)) startm, st_m(st_endpoint(geom)) endm, st_summary(geom), st_astext(geom), * FROM river_cl_zm)

--remove orphan lines (that do not touch other line features, exlucding self-intersections)
DELETE FROM river_cl2 WHERE id IN (
SELECT rc1.id
FROM river_cl2 rc1 LEFT OUTER JOIN river_cl2 rc2 ---CHANGE THIS
ON st_intersects(st_startpoint(rc1.geom), rc2.geom) AND rc1.id <> rc2.id --creates nulls 
WHERE st_length(rc1.geom) < 100   --make sure we are only focusing on short stubs. 
AND rc2.id IS NULL) --only see the items that are null (i.e. no matching right join)

--remove other end orphan lines 
DELETE FROM river_cl2 WHERE id IN (
SELECT rc1.id
FROM river_cl2 rc1 LEFT OUTER JOIN river_cl2 rc2 ---CHANGE THIS
ON st_intersects(st_endpoint(rc1.geom), rc2.geom) AND rc1.id <> rc2.id --creates nulls 
WHERE st_length(rc1.geom) < 100 
AND rc2.id IS NULL) 


---find short reversed sections, delete them and extent endpoint of us seciton to startpoint of ds seciton (INSPECT INTERMEDIATE RESULTS FIRST!)
WITH sqq AS (  
    DELETE FROM river_cl2_danum t  ---CHANGE THIS
    USING (   ---both sides of join have same names e.g. come from same table 
        SELECT
            rcd.id          AS rcd_id,
            ds_cl.id        AS ds_cl_id,
            ds_cl.geom      AS ds_cl_geom,
            us_cl.id        AS us_cl_id
        FROM balui.river_cl2_danum rcd		---CHANGE THIS
        JOIN balui.river_cl2_danum ds_cl ON ST_Intersects(ST_StartPoint(rcd.geom), ds_cl.geom)		---CHANGE THIS
        JOIN balui.river_cl2_danum us_cl ON ST_Intersects(ST_EndPoint(rcd.geom), us_cl.geom)  		---CHANGE THIS
        WHERE ST_Length(rcd.geom) < 100
          AND rcd.id != ds_cl.id
          AND rcd.id != us_cl.id
          AND ST_Equals(ST_EndPoint(rcd.geom),   ST_EndPoint(us_cl.geom))
          AND ST_Equals(ST_StartPoint(rcd.geom), ST_StartPoint(ds_cl.geom))
    ) sq
    WHERE t.id = sq.rcd_id
    RETURNING sq.*   ---returns values from DELETE sq for use in the UPDATE of geom 
)
UPDATE river_cl2_danum AS test
SET geom = ST_SetPoint(test.geom, -1, ST_StartPoint(test1.geom))  ---chaneg last poitn of us line to start poitn of 
FROM sqq 
JOIN river_cl2_danum test1 ON test1.id = sqq.ds_cl_id    -- join ds directly, no subquery needed
WHERE test.id = sqq.us_cl_id;