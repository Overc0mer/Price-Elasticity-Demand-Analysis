-- =====================================================================
-- Price Elasticity & Demand Analysis
-- ANALYSIS QUERIES FOR DB BROWSER FOR SQLITE
--
-- Run 01_setup.sql first. Then, in the Execute SQL tab, highlight any
-- one query below and press Ctrl+Enter to run it. To save a result,
-- use the "Save the results view" button above the results grid and
-- choose Export to CSV.
--
-- Query numbers match the CSV files in results/, which come from the
-- DuckDB version in sql/. Both versions return the same numbers.
-- =====================================================================


-- =====================================================================
-- DATA QUALITY  (sql/03_data_quality.sql)
-- =====================================================================

-- Query 01: issue log, one row per issue with the number of rows affected
SELECT 'Raw rows loaded' AS check_name,
       count(*)          AS rows_affected,
       'Eight yearly HAB files, 2017-2024' AS handling
FROM raw_hab_sales
UNION ALL
SELECT 'Type label with trailing space (''Conventional '')',
       count(*),
       'Trimmed and lower-cased so it matches ''conventional'''
FROM raw_hab_sales WHERE Type <> trim(Type)
UNION ALL
SELECT 'Exact duplicate rows (same geography, week, type)',
       (SELECT count(*) FROM raw_hab_sales)
     - (SELECT count(*) FROM (SELECT DISTINCT trim(Geography), "Current Year Week Ending", lower(trim(Type))
                              FROM raw_hab_sales)),
       'Removed. Duplicates carried identical values'
UNION ALL
SELECT 'Rows in scrambled 4-week block (2017-09-17 to 2017-10-08)',
       count(*),
       'Excluded: national total falls ~99% while market rows sum to over 2x a normal national week'
FROM sales_weekly WHERE exclude_reason = 'scrambled_block_2017'
UNION ALL
SELECT 'Single-week volume outliers (>4x or <1/4 of geography-year median)',
       count(*),
       'Flagged and excluded from models'
FROM sales_weekly WHERE exclude_reason = 'volume_outlier'
UNION ALL
SELECT 'Single-week price outliers (>2x or <1/2 of geography-year median)',
       count(*),
       'Flagged and excluded from models'
FROM sales_weekly WHERE exclude_reason = 'price_outlier'
UNION ALL
SELECT 'Markets with no parent region in source mapping',
       count(*),
       'Kept at market level. Added by HAB in 2021'
FROM dim_geography WHERE geo_level = 'market' AND parent_region IS NULL
UNION ALL
SELECT 'Clean rows available for analysis',
       count(*),
       'Rows in the sales_clean view'
FROM sales_clean;


-- Query 02: hierarchy check. Do the eight regions add up to Total U.S.?
WITH weekly AS (
    SELECT week_ending, avocado_type,
           sum(units) FILTER (WHERE geo_level = 'region')   AS region_units,
           max(units) FILTER (WHERE geo_level = 'national') AS national_units
    FROM sales_weekly
    WHERE exclude_reason IS NOT 'scrambled_block_2017'
    GROUP BY week_ending, avocado_type
)
SELECT avocado_type,
       count(*)                                                              AS weeks_checked,
       count(*) FILTER (WHERE abs(region_units / national_units - 1) < 0.001) AS weeks_within_0_1_pct,
       round(max(abs(region_units / national_units - 1)) * 100, 4)            AS max_gap_pct
FROM weekly
GROUP BY avocado_type
ORDER BY avocado_type;


-- Query 03: coverage gaps, stretches where HAB published no weekly data
WITH weeks AS (
    SELECT DISTINCT week_ending
    FROM sales_weekly
    WHERE geo_level = 'national'
),
gaps AS (
    SELECT week_ending                                  AS gap_ends_before,
           lag(week_ending) OVER (ORDER BY week_ending) AS last_week_before_gap,
           CAST(julianday(week_ending)
              - julianday(lag(week_ending) OVER (ORDER BY week_ending)) AS INTEGER) AS days_between
    FROM weeks
)
SELECT last_week_before_gap,
       gap_ends_before,
       days_between,
       CAST(round(days_between / 7.0) AS INTEGER) - 1 AS missing_weeks
FROM gaps
WHERE days_between > 8
ORDER BY last_week_before_gap;


-- =====================================================================
-- DESCRIPTIVE  (sql/04_descriptive.sql)
-- =====================================================================

-- Query 04: annual national totals with year-over-year change
-- Average price is volume-weighted (revenue / units). Weekly averages
-- are used for volume and revenue because 2018 and 2020 are missing weeks.
WITH annual AS (
    SELECT
        avocado_type,
        sales_year,
        count(*)                        AS weeks_reported,
        sum(revenue) / sum(units)       AS avg_price,
        avg(units)                      AS avg_weekly_units,
        avg(revenue)                    AS avg_weekly_revenue
    FROM sales_clean
    WHERE geo_level = 'national'
    GROUP BY avocado_type, sales_year
)
SELECT
    avocado_type,
    sales_year,
    weeks_reported,
    round(avg_price, 3)                                      AS avg_price_usd,
    round(avg_weekly_units / 1e6, 2)                         AS avg_weekly_units_millions,
    round(avg_weekly_revenue / 1e6, 2)                       AS avg_weekly_revenue_usd_millions,
    round(100 * (avg_price / lag(avg_price) OVER w - 1), 1)                   AS price_yoy_pct,
    round(100 * (avg_weekly_units / lag(avg_weekly_units) OVER w - 1), 1)     AS units_yoy_pct,
    round(100 * (avg_weekly_revenue / lag(avg_weekly_revenue) OVER w - 1), 1) AS revenue_yoy_pct
FROM annual
WINDOW w AS (PARTITION BY avocado_type ORDER BY sales_year)
ORDER BY avocado_type, sales_year;


-- Query 05: week-to-week co-movement of price and volume (national series)
-- SQLite has no corr() function, so the Pearson correlation is built
-- from sums:  (n*Sxy - Sx*Sy) / sqrt((n*Sxx - Sx^2) * (n*Syy - Sy^2))
SELECT
    avocado_type,
    count(*) AS weeks,
    round((count(*) * sum(avg_price * units) - sum(avg_price) * sum(units))
          / sqrt((count(*) * sum(avg_price * avg_price) - power(sum(avg_price), 2))
               * (count(*) * sum(units * units)         - power(sum(units), 2))), 3)        AS corr_price_units,
    round((count(*) * sum(ln_price * ln_units) - sum(ln_price) * sum(ln_units))
          / sqrt((count(*) * sum(ln_price * ln_price) - power(sum(ln_price), 2))
               * (count(*) * sum(ln_units * ln_units) - power(sum(ln_units), 2))), 3)     AS corr_log_price_log_units
FROM sales_clean
WHERE geo_level = 'national'
GROUP BY avocado_type
ORDER BY avocado_type;


-- =====================================================================
-- ELASTICITY  (sql/05_elasticity.sql, models fitted in 01_setup.sql)
-- =====================================================================

-- Query 06: model comparison, specs A to D
SELECT
    spec,
    CASE spec
        WHEN 'A' THEN 'Pooled OLS, no controls'
        WHEN 'B' THEN 'National weekly time series'
        WHEN 'C' THEN 'Market x year fixed effects'
        WHEN 'D' THEN 'Two-way FE: market x year + week (preferred)'
    END                                       AS specification,
    avocado_type,
    round(elasticity, 3)                      AS elasticity,
    round(std_error, 3)                       AS std_error,
    round(elasticity - 1.96 * std_error, 3)   AS ci95_low,
    round(elasticity + 1.96 * std_error, 3)   AS ci95_high,
    se_type,
    round(r2_within, 3)                       AS r2_within,
    observations,
    markets
FROM elasticity_estimates
WHERE grp_dim = 'all'
ORDER BY avocado_type, spec;


-- Query 07: elasticity by HAB region (spec D)
SELECT
    grp_value                                 AS region,
    avocado_type,
    round(elasticity, 3)                      AS elasticity,
    round(std_error, 3)                       AS std_error,
    round(elasticity - 1.96 * std_error, 3)   AS ci95_low,
    round(elasticity + 1.96 * std_error, 3)   AS ci95_high,
    CASE WHEN markets < 3 THEN 'not classified'
         WHEN elasticity + 1.96 * std_error < -1 THEN 'elastic'
         WHEN elasticity - 1.96 * std_error > -1 THEN 'inelastic'
         ELSE 'not distinguishable from -1' END AS demand_classification,
    observations,
    markets,
    CASE WHEN markets < 3 THEN 'only 2 markets: low confidence' END AS note
FROM elasticity_estimates
WHERE spec = 'D' AND grp_dim = 'region'
ORDER BY avocado_type, elasticity;


-- Query 08: elasticity by year (spec D)
SELECT
    CAST(grp_value AS INTEGER)                AS sales_year,
    avocado_type,
    round(elasticity, 3)                      AS elasticity,
    round(std_error, 3)                       AS std_error,
    round(elasticity - 1.96 * std_error, 3)   AS ci95_low,
    round(elasticity + 1.96 * std_error, 3)   AS ci95_high,
    observations,
    markets
FROM elasticity_estimates
WHERE spec = 'D' AND grp_dim = 'year'
ORDER BY avocado_type, sales_year;


-- =====================================================================
-- REVENUE IMPACT  (sql/06_revenue_impact.sql)
-- A 1% price increase changes revenue by roughly (1 + elasticity)%.
-- =====================================================================

-- Query 09: price-band analysis (model-free check)
-- Within each market, type and year, weeks are sorted into five price
-- bands. Price, units and revenue are indexed to the market-year
-- average (= 100) and averaged by band.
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
GROUP BY avocado_type, price_band
ORDER BY avocado_type, price_band;


-- Query 10: national revenue scenarios for 2024
-- Constant-elasticity demand: new_units = units * (1 + dp) ^ elasticity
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
JOIN e ON e.avocado_type = b.avocado_type
CROSS JOIN scenarios s
ORDER BY b.avocado_type, s.price_change;


-- Query 11: what a 5% price increase would do to each region's 2024 revenue
-- Plains is left out because its estimate rests on only two markets.
WITH baseline AS (
    SELECT geography AS region, avocado_type, sum(revenue) AS revenue_2024
    FROM sales_clean
    WHERE geo_level = 'region' AND sales_year = 2024
    GROUP BY geography, avocado_type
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
ORDER BY b.avocado_type, revenue_change_pct_if_price_up_5pct DESC;
