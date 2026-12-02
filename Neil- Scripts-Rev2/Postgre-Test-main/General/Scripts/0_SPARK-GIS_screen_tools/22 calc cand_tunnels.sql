---- NEW COMMENT 05/11/26 BY NEIL
-- Rebuild candidate tunnels using velocity-limited sizing and 22b's cost calculations.
-- Defaults follow the PNG tables and q_d flow field used by script 20.
-- Assumes compatible projected metre coordinates, elevations in metres and q_d in m3/s.
DO LANGUAGE plpgsql $$
DECLARE
  project_tbl_src regclass := 'tutoh.cand_projects'::regclass; -- CHANGE: script 20 output.
  riv_tbl_src regclass := 'tutoh.riv_cl_merged'::regclass; -- CHANGE: river reaches.
  tunnel_tbl_dest regclass := 'tutoh.cand_tunnels'::regclass; -- CHANGE: output table.
  tunnel_id_seq regclass := 'tutoh.cand_tunnels_id_seq'::regclass; -- CHANGE: output ID sequence.
  tunnel_design_tbl regclass := 'public.tunnel_table'::regclass; -- CHANGE: diameter/material lookup.

  max_project_distance double precision := 10000; -- Maximum plan distance between project points (m)
  river_snap_distance double precision := 1; -- Maximum source-point distance from a river (m); no geometry snapping
  max_tunnel_velocity double precision := 3; -- Design flow velocity used to size tunnel area (m/s)
  diameter_increment double precision := 0.5; -- Round internal diameter UP to this increment (m)
  min_gross_head double precision := 10; -- Require gross head strictly above this value (m) for a valid tunnel
  min_tunnel_gradient double precision := 0.01; -- Require head / point plan distance above this ratio (m/m), typically 2%
  min_internal_diameter double precision := 2.5; -- Minimum accepted rounded internal diameter (m), inclusive
  excavation_rate double precision := 117; -- USD/m3
  shotcrete_rate double precision := 284; -- USD/m3
  lining_rate double precision := 406; -- USD/m3
  rebar_rate double precision := 1738; -- USD/tonne
  cost_uplift double precision := 1.50; -- Allowance for omitted steel lining/surge costs
  affected_rows bigint; -- Inserted row count for the progress notice
BEGIN
  EXECUTE format('DELETE FROM %s', tunnel_tbl_dest);
  EXECUTE format('ALTER SEQUENCE %s RESTART WITH 1', tunnel_id_seq);

  EXECUTE format($sql$
    WITH candidates AS (
      SELECT cp1.id AS cp1_id,
             cp2.id AS cp2_id,
             ST_3DShortestLine(cp1.xs_geom, cp2.xs_geom) AS tunnel_geom,
             ST_3DDistance(cp1.xs_geom, cp2.xs_geom)::int4 AS tunnel_length,
             (ST_Z(cp1.point_geom) - ST_Z(cp2.point_geom))::int4 AS tunnel_gh,
             (ST_Z(cp1.point_geom) - ST_Z(cp2.point_geom))
               / NULLIF(ST_Distance(cp1.point_geom, cp2.point_geom), 0) AS tunn_gradient,
             cp1.q_d,
             cp1.q_d / $3 AS tunn_area_m2,
             sqrt(cp1.q_d / $3 / pi() * 4) AS id_m,
             ceil(sqrt(cp1.q_d / $3 / pi() * 4) / $4) * $4 AS req_id_m,
             rcm.id AS rcm_id
      FROM %1$s AS cp1
      JOIN %1$s AS cp2 ON ST_DWithin(cp1.point_geom, cp2.point_geom, $1)
      JOIN %2$s AS rcm ON ST_DWithin(cp1.point_geom, rcm.geom, $2)
      WHERE cp1.id != cp2.id
        AND NOT EXISTS (
          SELECT 1 FROM %2$s AS crossed_river
          WHERE ST_Crosses(crossed_river.geom, ST_ShortestLine(cp1.xs_geom, cp2.xs_geom))
        )
    ), costed AS (
      SELECT (
               c.tunnel_length * tt.xa_m2 * $8 * $12
               + c.tunnel_length * tt.sh_a_m2 * $9 * $12
               + c.tunnel_length * tt.lin_a_m2 * $10 * $12
               + c.tunnel_length * tt.reb_t_m2 * $11 * $12
             )::int4 AS tunnel_usd,
             c.*
      FROM candidates AS c
      JOIN %3$s AS tt ON c.req_id_m = tt.intd_m
    )
    INSERT INTO %4$s
      (cp1_id, cp2_id, int_d, tunnel_gh, tunnel_usd, tunnel_geom)
    SELECT cp1_id, cp2_id, req_id_m, tunnel_gh, tunnel_usd, tunnel_geom
    FROM costed
    WHERE tunnel_gh > $5
      AND tunn_gradient > $6
      AND req_id_m >= $7
  $sql$, project_tbl_src, riv_tbl_src, tunnel_design_tbl, tunnel_tbl_dest)
  USING max_project_distance, river_snap_distance, max_tunnel_velocity,
        diameter_increment, min_gross_head, min_tunnel_gradient,
        min_internal_diameter, excavation_rate,
        shotcrete_rate, lining_rate, rebar_rate, cost_uplift;

  GET DIAGNOSTICS affected_rows = ROW_COUNT;
  RAISE NOTICE 'Inserted % candidate tunnels into %', affected_rows, tunnel_tbl_dest;
END $$;

-- Round diameter up so design-flow velocity does not exceed max_tunnel_velocity.
-- Tunnel length, gross head and cost retain 22b's integer conversions.
