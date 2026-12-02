-- get datatype of column / function 
SELECT pg_typeof(st_length(geom)) FROM wwy_3d WHERE id = 4 ;

--- look at password status of current suers
SELECT * FROM pg_authid WHERE rolpassword IS NOT null;

-- see current query status. 
SELECT usename, query, query_start, application_name, state, client_addr, pid FROM pg_stat_activity ORDER BY state, query_start;

----show blocking queries:
select pid, usename, pg_blocking_pids(pid) as blocked_by, query as blocked_query from pg_stat_activity where cardinality(pg_blocking_pids(pid)) > 0;

---detaield explain for input into Dalibo. 
 EXPLAIN (ANALYZE, COSTS, VERBOSE, BUFFERS, FORMAT JSON)
    SELECT 
        cp.id cp_id, 
        cp.rcl_id, 
        st_intersection(cp.xs_geom, pc.geom) int_geom, 
        pc.geom cont_geom, 
        cp.xs_geom xs_geom
    FROM png.cand_projects cp
    JOIN png.project_contours2 pc ON st_intersects(pc.geom, cp.xs_geom)
WHERE cp.rcl_Id = 272

---get relation size:
SELECT pg_size_pretty(pg_relation_size('cand_reservoirs')) AS size;

---full vaccuum (physically rewrites the entire table and its indexes)
VACUUM FULL cand_reservoirs;

---search pg_stats for previous queries
SELECT
    query,    calls,    total_exec_time AS total_time_ms,    mean_exec_time  AS avg_time_ms,    rows,    (total_exec_time / calls) AS avg_time_per_call_ms,
stats_since
FROM pg_stat_statements WHERE query LIKE '%trusan.contours_5m_int_clipped_catchment_boundary%'
ORDER BY total_exec_time DESC
LIMIT 10; 