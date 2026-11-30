-- Screen reservoir/tunnel options, then save the cheapest passing options per project.
-- Run 23 create cand_summary.sql once first. Every reservoir also gets a dam-only option.
-- Equal cheapest costs are retained. Rank is internal and is not stored.
-- Cost components and totals are whole USD; cost_per_mw is rounded only for output.
DO LANGUAGE plpgsql $$
DECLARE
  project_tbl_src regclass := 'training.cand_projects'::regclass; -- Project points and design flow
  reservoir_tbl_src regclass := 'training.cand_reservoirs'::regclass; -- Reservoir geometries and active slice volumes
  tunnel_tbl_src regclass := 'training.cand_tunnels'::regclass; -- Available tunnels and their costs
  summary_tbl_dest regclass := 'training.cand_summary'::regclass; -- Output table, refreshed each run
  other_costs_usd numeric := 1e7; -- Other work areas, included once in every option's total
  min_dam_head double precision := 20; -- Minimum dam gross head (m), inclusive
  min_capacity_mw double precision := 30; -- Capacity must exceed this threshold (MW)
  min_power_density double precision := 10; -- Minimum reservoir power density (W/m2), inclusive
  power_factor double precision := 0.0085; -- Flow times head to MW, matching 23b
  dam_freeboard double precision := 5; -- Additional dam height above water level (m)
  dam_foundation_depth double precision := 10; -- Additional foundation depth for dam cost (m)
  dam_cost_multiplier double precision := 0.7; -- 23b's 1.4 uplift / 2 calibration
  -- Statistical dam cost (million USD): a * height^b * crest_length^c * multiplier.
  dam_cost_a numeric := 0.0039;
  dam_cost_b numeric := 1.5681;
  dam_cost_c numeric := 0.6148;
  -- Powerhouse concrete volumes (m3): a * design flow (m3/s) + b.
  ph_substructure_a numeric := 28.002;
  ph_substructure_b numeric := 8.341e3;
  ph_superstructure_a numeric := 75.221;
  ph_superstructure_b numeric := -8.9963e3; -- Superstructure volume is clamped to zero
  ph_concrete_usd_per_m3 numeric := 397;
  ph_steel_t_per_m3 numeric := 0.1; -- Steel tonnes per m3 of concrete
  ph_steel_usd_per_t numeric := 4e3;
  -- Statistical electromechanical cost (million USD): a * capacity_mw^b.
  em_cost_a numeric := 1.768304;
  em_cost_b numeric := 0.763;
  ambiguous_storage boolean; -- Detect multiple reservoir options at the same project/elevation
  affected_rows bigint; -- Insert count for the progress notice
BEGIN
  -- Summing different reservoir alternatives at the same level would double-count storage.
  EXECUTE format($sql$
    SELECT EXISTS (
      SELECT 1 FROM %s GROUP BY cp_id, res_z HAVING count(*) > 1
    )
  $sql$, reservoir_tbl_src) INTO ambiguous_storage;
  IF ambiguous_storage THEN
    RAISE NOTICE 'Multiple reservoirs at a project/elevation: screening continues; cumulative storage is NULL from each affected project''s first ambiguous elevation upward';
  END IF;

  RAISE NOTICE 'Cumulative storage sums available source slices only; deleted levels cannot be reconstructed here';
  EXECUTE format('DELETE FROM %s', summary_tbl_dest);

  EXECUTE format($sql$
    WITH source_slices AS (
      SELECT cr.*,
             count(*) OVER (PARTITION BY cp_id, res_z) AS slices_at_level
      FROM %2$s AS cr
    ), storage AS (
      -- Compute before screening and before multiplying rows by tunnel options.
      -- Source res_vol is active storage over one contour interval, typically 10m.
      SELECT cr.*,
             -- Preserve alternatives, but do not sum across ambiguous reservoir branches.
             CASE WHEN max(slices_at_level) OVER w = 1
                       AND count(res_vol) OVER w = count(*) OVER w
                  THEN sum(res_vol) OVER w END AS cumul_res_vol
      FROM source_slices AS cr
      WINDOW w AS (PARTITION BY cp_id ORDER BY res_z
                   RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)
    ), options AS (
      SELECT cp.id AS cp_id, cr.id AS cr_id, t.tunnel_id, cr.rcl_id,
             cp.q_d, t.tunn_gh, cr.res_z - ST_Z(cp.point_geom) AS dam_gh,
             cr.res_z AS fsl, cr.res_crest_len, cr.res_area,
             cr.res_vol AS active_res_vol, cr.cumul_res_vol, cr.res_geom,
             t.tunnel_cost_usd
      FROM %1$s AS cp
      JOIN storage AS cr ON cr.cp_id = cp.id
      CROSS JOIN LATERAL (
        SELECT NULL::bigint AS tunnel_id, 0::double precision AS tunn_gh,
               0::numeric AS tunnel_cost_usd
        UNION ALL
        SELECT ct.id, ct.tunnel_gh, round(ct.tunnel_usd::numeric, 0)
        FROM %3$s AS ct WHERE ct.cp1_id = cp.id
          AND ct.tunnel_gh >= 0 AND ct.tunnel_usd >= 0
      ) AS t
      WHERE cp.q_d > 0 AND cr.res_area > 0 AND cr.res_crest_len > 0
        AND cr.res_vol >= 0
        AND cr.res_z - ST_Z(cp.point_geom) >= $2
    ), hydraulics AS (
      SELECT o.*, dam_gh + tunn_gh AS total_gh,
             (dam_gh + tunn_gh) * q_d * $5 AS tot_mw,
             active_res_vol / q_d / 8.64e4 AS daily_storage_frac
      FROM options AS o
    ), screened AS (
      SELECT h.*, tot_mw * 1e6 / res_area AS power_density
      FROM hydraulics AS h
      WHERE tot_mw > $3 AND tot_mw * 1e6 / res_area >= $4
    ), costs AS (
      SELECT s.*,
        round(($9 * power(dam_gh + $6 + $7, $10)
          * power(res_crest_len, $11) * $8 * 1e6)::numeric, 0) AS dam_cost_usd,
        round((($12 * q_d + $13) * $16
          + ($12 * q_d + $13) * $17 * $18
          + greatest($14 * q_d + $15, 0) * $16
          + greatest($14 * q_d + $15, 0) * $17 * $18)::numeric, 0) AS ps_cost_usd,
        round(($19 * power(tot_mw, $20) * 1e6)::numeric, 0) AS em_cost_usd,
        round($1::numeric, 0) AS other_costs_usd
      FROM screened AS s
    ), totals AS (
      SELECT c.*, dam_cost_usd + tunnel_cost_usd + ps_cost_usd
                  + em_cost_usd + other_costs_usd AS tot_cost
      FROM costs AS c
    ), metrics AS (
      SELECT t.*, tot_cost / tot_mw::numeric AS cost_per_mw
      FROM totals AS t
    ), ranked AS (
      SELECT m.*, RANK() OVER (PARTITION BY cp_id ORDER BY cost_per_mw) AS rnk
      FROM metrics AS m
    )
    INSERT INTO %4$s (
      cp_id, cr_id, tunnel_id, rcl_id, q_d, tunn_gh, dam_gh, total_gh,
      fsl, res_crest_len, res_area, active_res_vol, cumul_res_vol, daily_storage_frac,
      tot_mw, "pd_w/m²", dam_cost_usd, tunnel_cost_usd, ps_cost_usd, em_cost_usd,
      other_costs_usd, tot_cost, cost_per_mw
    )
    SELECT cp_id, cr_id, tunnel_id, rcl_id, q_d, tunn_gh, dam_gh, total_gh,
      fsl, res_crest_len, res_area, active_res_vol, cumul_res_vol, daily_storage_frac,
      tot_mw, power_density, dam_cost_usd, tunnel_cost_usd, ps_cost_usd, em_cost_usd,
      other_costs_usd, tot_cost, round(cost_per_mw, 0)
    FROM ranked WHERE rnk = 1
  $sql$, project_tbl_src, reservoir_tbl_src, tunnel_tbl_src, summary_tbl_dest)
  USING other_costs_usd, min_dam_head, min_capacity_mw, min_power_density,
        power_factor, dam_freeboard, dam_foundation_depth, dam_cost_multiplier,
        dam_cost_a, dam_cost_b, dam_cost_c,
        ph_substructure_a, ph_substructure_b, ph_superstructure_a, ph_superstructure_b,
        ph_concrete_usd_per_m3, ph_steel_t_per_m3, ph_steel_usd_per_t,
        em_cost_a, em_cost_b;

  GET DIAGNOSTICS affected_rows = ROW_COUNT;
  RAISE NOTICE 'Saved % passing best-cost options into %', affected_rows, summary_tbl_dest;
END $$;

-- Cumulative storage assumes nested contours and complete source slices; active storage drives daily_storage_frac.
-- Duplicate project/elevation rows make cumulative storage unknown at that and all higher levels.
