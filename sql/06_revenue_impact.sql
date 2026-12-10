-- =====================================================================
-- 06_revenue_impact.sql
-- Translate elasticities into what a seller cares about: revenue.
--
-- Rule of thumb: revenue = price x units, so a 1% price increase
-- changes revenue by roughly (1 + elasticity)%.
--   |elasticity| < 1 (inelastic): raising price RAISES revenue
--   |elasticity| > 1 (elastic):   raising price LOWERS revenue
--
-- Output: results/09_price_band_analysis.csv
--         results/10_revenue_scenarios_national.csv
--         results/11_revenue_scenarios_by_region.csv
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Price-band analysis (model-free check)
-- Within each market, type and year, sort the weeks into five price
-- bands from cheapest (1) to most expensive (5). Express each week's
-- price, units and revenue as an index (market-year average = 100),
-- then average the indexes by band. This shows directly, without a
-- regression, how volume and revenue behave in cheap vs pricey weeks.
-- ---------------------------------------------------------------------
COPY (
    WITH banded AS (
        SELECT
            avocado_type,
            ntile(5) OVER my                         AS price_band,
            100 * avg_price / avg(avg_price) OVER my AS price_index,
            100 * units     / avg(units)     OVER my AS units_index,
            100 * revenue   / avg(revenue)   OVER my AS revenue_index
        FROM sales_clean
        WHERE geo_level = 'market'
        WINDOW my AS (PARTITION BY geography, avocado_type, sales_year ORDER BY avg_price, week_ending
                      ROWS BETWEEN UNBOUNDED PRECEDING AND UNBOUNDED FOLLOWING)
    )
    SELECT
        avocado_type,
        price_band,
        CASE price_band WHEN 1 THEN 'Cheapest 20% of weeks'
                        WHEN 5 THEN 'Most expensive 20% of weeks'
                        ELSE 'Middle' END AS band_label,
        count(*)                         AS market_weeks,
        round(avg(price_index), 1)       AS avg_price_index,
        round(avg(units_index), 1)       AS avg_units_index,
        round(avg(revenue_index), 1)     AS avg_revenue_index
    FROM banded
    GROUP BY ALL
    ORDER BY avocado_type, price_band
) TO 'results/09_price_band_analysis.csv' (HEADER);

-- ---------------------------------------------------------------------
-- 2. National revenue scenarios for 2024
-- Constant-elasticity demand: new_units = units * (1 + dp) ^ elasticity
-- Elasticities come from the preferred two-way FE model (spec D).
-- ---------------------------------------------------------------------
COPY (
    WITH baseline AS (
        SELECT avocado_type,
               sum(units)                AS units_2024,
               sum(revenue)              AS revenue_2024,
               sum(revenue) / sum(units) AS price_2024
        FROM sales_clean
        WHERE geo_level = 'national' AND sales_year = 2024
        GROUP BY avocado_type
    ),
    e AS (
        SELECT avocado_type, elasticity
        FROM elasticity_estimates
        WHERE spec = 'D' AND grp_dim = 'all'
    ),
    scenarios(price_change) AS (VALUES (-0.10), (-0.05), (0.05), (0.10))
    SELECT
        b.avocado_type,
        round(e.elasticity, 3)                                   AS elasticity,
        CAST(round(s.price_change * 100) AS INTEGER)             AS price_change_pct,
        round(b.price_2024, 3)                                   AS baseline_price_usd,
        round(b.price_2024 * (1 + s.price_change), 3)            AS scenario_price_usd,
        round(b.units_2024 / 1e6, 1)                             AS baseline_units_millions,
        round(b.units_2024 * power(1 + s.price_change, e.elasticity) / 1e6, 1) AS scenario_units_millions,
        round(b.revenue_2024 / 1e6, 1)                           AS baseline_revenue_usd_millions,
        round(b.revenue_2024 * (1 + s.price_change)
              * power(1 + s.price_change, e.elasticity) / 1e6, 1) AS scenario_revenue_usd_millions,
        round(100 * ((1 + s.price_change) * power(1 + s.price_change, e.elasticity) - 1), 1)
                                                                 AS revenue_change_pct
    FROM baseline b
    JOIN e USING (avocado_type)
    CROSS JOIN scenarios s
    ORDER BY b.avocado_type, s.price_change
) TO 'results/10_revenue_scenarios_national.csv' (HEADER);

-- ---------------------------------------------------------------------
-- 3. Regional view: what a 5% price increase would do to 2024 revenue
-- Uses each region's own elasticity. Plains is left out because its
-- estimate rests on only two markets.
-- ---------------------------------------------------------------------
COPY (
    WITH baseline AS (
        SELECT geography AS region, avocado_type, sum(revenue) AS revenue_2024
        FROM sales_clean
        WHERE geo_level = 'region' AND sales_year = 2024
        GROUP BY ALL
    )
    SELECT
        b.region,
        b.avocado_type,
        round(e.elasticity, 3)                                       AS elasticity,
        round(b.revenue_2024 / 1e6, 1)                               AS revenue_2024_usd_millions,
        round(100 * (power(1.05, 1 + e.elasticity) - 1), 1)          AS revenue_change_pct_if_price_up_5pct,
        round(b.revenue_2024 * (power(1.05, 1 + e.elasticity) - 1) / 1e6, 1)
                                                                     AS revenue_change_usd_millions,
        CASE WHEN e.elasticity - 1.96 * e.std_error > -1 THEN 'price increase raises revenue'
             WHEN e.elasticity + 1.96 * e.std_error < -1 THEN 'price increase lowers revenue'
             ELSE 'unclear: elasticity not distinguishable from -1' END AS direction
    FROM baseline b
    JOIN elasticity_estimates e
      ON e.spec = 'D' AND e.grp_dim = 'region'
     AND e.grp_value = b.region AND e.avocado_type = b.avocado_type
    WHERE e.markets >= 3
    ORDER BY b.avocado_type, revenue_change_pct_if_price_up_5pct DESC
) TO 'results/11_revenue_scenarios_by_region.csv' (HEADER);
