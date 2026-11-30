-- Rebuild candidate tunnels using 22b's sizing, power and cost calculations.
-- Defaults follow the PNG tables and q_d flow field used by script 20.
-- Assumes compatible projected metre coordinates, elevations in metres and q_d in m3/s.
DO LANGUAGE plpgsql $$
DECLARE
  project_tbl_src regclass := 'png.cand_projects'::regclass; -- Source project points, cross-sections and flow
  riv_tbl_src regclass := 'png.riv_cl_merged'::regclass; -- River lines for proximity and crossing checks
  tunnel_tbl_dest regclass := 'png.cand_tunnels'::regclass; -- Output tunnels; cleared before rebuilding
  tunnel_id_seq regclass := 'png.cand_tunnels_id_seq'::regclass; -- Output ID sequence; restarted at 1
  tunnel_design_tbl regclass := 'tunnel_table'::regclass; -- Diameter/material lookup; resolved via search_path

  max_project_distance double precision := 10000; -- Maximum plan distance between project points (m)
  river_snap_distance double precision := 1; -- Maximum source-point distance from a river (m); no geometry snapping
  max_tunnel_velocity double precision := 3; -- Design flow velocity used to size tunnel area (m/s)
  diameter_increment double precision := 0.5; -- Round internal diameter to the nearest increment (m)
  min_gross_head double precision := 20; -- Require gross head strictly above this value (m) for a valid tunnel
  min_tunnel_gradient double precision := 0.02; -- Require head / point plan distance above this ratio (m/m), typically 2%
  min_internal_diameter double precision := 2.5; -- Minimum accepted rounded internal diameter (m), inclusive
  power_factor double precision := 0.0085; -- Preserve 22b's flow/head-to-MW factor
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
             round(sqrt(cp1.q_d / $3 / pi() * 4) / $4) * $4 AS req_id_m,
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
      SELECT (c.q_d * c.tunnel_gh * $8)::int4 AS tunnel_mw,
             (
               c.tunnel_length * tt.xa_m2 * $9 * $13
               + c.tunnel_length * tt.sh_a_m2 * $10 * $13
               + c.tunnel_length * tt.lin_a_m2 * $11 * $13
               + c.tunnel_length * tt.reb_t_m2 * $12 * $13
             )::int4 AS tunnel_usd,
             c.*
      FROM candidates AS c
      JOIN %3$s AS tt ON c.req_id_m = tt.intd_m
    )
    INSERT INTO %4$s
      (cp1_id, cp2_id, int_d, tunnel_gh, tunnel_usd, tunnel_geom, tunnel_mw)
    SELECT cp1_id, cp2_id, req_id_m, tunnel_gh, tunnel_usd, tunnel_geom, tunnel_mw
    FROM costed
    WHERE tunnel_gh > $5
      AND tunn_gradient > $6
      AND req_id_m >= $7
  $sql$, project_tbl_src, riv_tbl_src, tunnel_design_tbl, tunnel_tbl_dest)
  USING max_project_distance, river_snap_distance, max_tunnel_velocity,
        diameter_increment, min_gross_head, min_tunnel_gradient,
        min_internal_diameter, power_factor, excavation_rate,
        shotcrete_rate, lining_rate, rebar_rate, cost_uplift;

  GET DIAGNOSTICS affected_rows = ROW_COUNT;
  RAISE NOTICE 'Inserted % candidate tunnels into %', affected_rows, tunnel_tbl_dest;
END $$;

-- Diameter is rounded to the nearest increment, matching 22b (not rounded up).
-- Tunnel length, gross head, power and cost retain 22b's integer conversions.
