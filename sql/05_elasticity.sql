-- =====================================================================
-- 05_elasticity.sql
-- Estimate the own-price elasticity of demand: the % change in units
-- sold for a 1% change in price.
--
-- Model (constant elasticity, log-log):
--     ln(units) = b * ln(price) + fixed effects + error
-- In a log-log regression the slope b IS the elasticity.
--
-- Four specifications are compared, from naive to preferred:
--   A  Pooled OLS, all market-weeks, no controls
--   B  National weekly time series (Total U.S. only)
--   C  Market x year fixed effects: compares each market's high-price
--      weeks with its own low-price weeks in the same year, removing
--      market size and year-level trends
--   D  Two-way fixed effects (preferred): C plus week fixed effects,
--      which also remove anything hitting every market in the same
--      week (national supply shocks, Super Bowl, seasonality, COVID)
--
-- Fixed effects are absorbed by demeaning (the "within" transformation).
-- With two sets of effects and a slightly unbalanced panel, demeaning
-- is repeated by alternating projections until it converges (five
-- rounds, and estimates are stable after the first).
--
-- Standard errors are clustered by market-year, so serial correlation
-- across weeks within a market and year does not overstate precision.
-- (Clustering by market alone leaves too few clusters within a region.)
--
-- Output: results/06_elasticity_model_comparison.csv
--         results/07_elasticity_by_region.csv
--         results/08_elasticity_by_year.csv
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Model input: market-level rows, stacked once per grouping
--    'all'    -> every market (headline estimates)
--    'region' -> markets within each HAB region
--    'year'   -> markets within each calendar year
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE model_input AS
SELECT 'all' AS grp_dim, 'All markets' AS grp_value,
       avocado_type, geography, sales_year, week_ending, ln_units AS y, ln_price AS x
FROM sales_clean WHERE geo_level = 'market'
UNION ALL
SELECT 'region', parent_region,
       avocado_type, geography, sales_year, week_ending, ln_units, ln_price
FROM sales_clean WHERE geo_level = 'market' AND parent_region IS NOT NULL
UNION ALL
SELECT 'year', CAST(sales_year AS VARCHAR),
       avocado_type, geography, sales_year, week_ending, ln_units, ln_price
FROM sales_clean WHERE geo_level = 'market';

-- ---------------------------------------------------------------------
-- 2. Demeaned data for each specification, stacked in one table
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE model_demeaned AS
WITH
-- Spec A: pooled, centered only (equivalent to an intercept)
spec_a AS (
    SELECT 'A' AS spec, grp_dim, grp_value, avocado_type, geography,
           geography || '|' || sales_year AS cluster_id,
           y - avg(y) OVER g AS y_dm,
           x - avg(x) OVER g AS x_dm
    FROM model_input
    WHERE grp_dim = 'all'
    WINDOW g AS (PARTITION BY grp_dim, grp_value, avocado_type)
),
-- Spec B: national weekly series, centered
spec_b AS (
    SELECT 'B' AS spec, 'all' AS grp_dim, 'Total U.S.' AS grp_value, avocado_type, geography,
           CAST(week_ending AS VARCHAR) AS cluster_id,     -- one week per cluster = robust (HC) SE
           ln_units - avg(ln_units) OVER (PARTITION BY avocado_type) AS y_dm,
           ln_price - avg(ln_price) OVER (PARTITION BY avocado_type) AS x_dm
    FROM sales_clean
    WHERE geo_level = 'national'
),
-- Spec C: market x year fixed effects
spec_c AS (
    SELECT 'C' AS spec, grp_dim, grp_value, avocado_type, geography,
           geography || '|' || sales_year AS cluster_id,
           y - avg(y) OVER my AS y_dm,
           x - avg(x) OVER my AS x_dm
    FROM model_input
    WINDOW my AS (PARTITION BY grp_dim, grp_value, avocado_type, geography, sales_year)
),
-- Spec D: market x year AND week fixed effects, alternating projections
d0 AS (SELECT * FROM model_input),
d1a AS (SELECT * REPLACE (y - avg(y) OVER my AS y, x - avg(x) OVER my AS x) FROM d0
        WINDOW my AS (PARTITION BY grp_dim, grp_value, avocado_type, geography, sales_year)),
d1b AS (SELECT * REPLACE (y - avg(y) OVER wk AS y, x - avg(x) OVER wk AS x) FROM d1a
        WINDOW wk AS (PARTITION BY grp_dim, grp_value, avocado_type, week_ending)),
d2a AS (SELECT * REPLACE (y - avg(y) OVER my AS y, x - avg(x) OVER my AS x) FROM d1b
        WINDOW my AS (PARTITION BY grp_dim, grp_value, avocado_type, geography, sales_year)),
d2b AS (SELECT * REPLACE (y - avg(y) OVER wk AS y, x - avg(x) OVER wk AS x) FROM d2a
        WINDOW wk AS (PARTITION BY grp_dim, grp_value, avocado_type, week_ending)),
d3a AS (SELECT * REPLACE (y - avg(y) OVER my AS y, x - avg(x) OVER my AS x) FROM d2b
        WINDOW my AS (PARTITION BY grp_dim, grp_value, avocado_type, geography, sales_year)),
d3b AS (SELECT * REPLACE (y - avg(y) OVER wk AS y, x - avg(x) OVER wk AS x) FROM d3a
        WINDOW wk AS (PARTITION BY grp_dim, grp_value, avocado_type, week_ending)),
d4a AS (SELECT * REPLACE (y - avg(y) OVER my AS y, x - avg(x) OVER my AS x) FROM d3b
        WINDOW my AS (PARTITION BY grp_dim, grp_value, avocado_type, geography, sales_year)),
d4b AS (SELECT * REPLACE (y - avg(y) OVER wk AS y, x - avg(x) OVER wk AS x) FROM d4a
        WINDOW wk AS (PARTITION BY grp_dim, grp_value, avocado_type, week_ending)),
d5a AS (SELECT * REPLACE (y - avg(y) OVER my AS y, x - avg(x) OVER my AS x) FROM d4b
        WINDOW my AS (PARTITION BY grp_dim, grp_value, avocado_type, geography, sales_year)),
d5b AS (SELECT * REPLACE (y - avg(y) OVER wk AS y, x - avg(x) OVER wk AS x) FROM d5a
        WINDOW wk AS (PARTITION BY grp_dim, grp_value, avocado_type, week_ending)),
spec_d AS (
    SELECT 'D' AS spec, grp_dim, grp_value, avocado_type, geography,
           geography || '|' || sales_year AS cluster_id,
           y AS y_dm, x AS x_dm
    FROM d5b
)
SELECT * FROM spec_a
UNION ALL SELECT * FROM spec_b
UNION ALL SELECT * FROM spec_c
UNION ALL SELECT * FROM spec_d;

-- ---------------------------------------------------------------------
-- 3. One estimator for every spec and group
--    b        = sum(x*y) / sum(x^2)            (OLS slope on demeaned data)
--    resid    = y - b*x
--    SE (clustered, G clusters)
--             = sqrt( G/(G-1) * sum_g (sum_i x*resid)^2 ) / sum(x^2)
--    Spec B puts each week in its own cluster, which reduces this to a
--    heteroskedasticity-robust (HC1-style) standard error.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE elasticity_estimates AS
WITH slopes AS (
    SELECT spec, grp_dim, grp_value, avocado_type,
           sum(x_dm * y_dm) / sum(x_dm * x_dm) AS b,
           sum(x_dm * x_dm)                    AS sxx,
           sum(y_dm * y_dm)                    AS syy,
           count(*)                            AS n,
           count(DISTINCT geography)           AS n_markets,
           count(DISTINCT cluster_id)          AS n_clusters
    FROM model_demeaned
    GROUP BY ALL
),
resid AS (
    SELECT m.spec, m.grp_dim, m.grp_value, m.avocado_type, m.cluster_id,
           m.x_dm * (m.y_dm - s.b * m.x_dm)  AS score,
           (m.y_dm - s.b * m.x_dm) ^ 2        AS resid_sq
    FROM model_demeaned m
    JOIN slopes s USING (spec, grp_dim, grp_value, avocado_type)
),
cluster_sums AS (
    SELECT spec, grp_dim, grp_value, avocado_type, cluster_id,
           sum(score)    AS score_sum,
           sum(resid_sq) AS rss_part
    FROM resid
    GROUP BY ALL
),
variance AS (
    SELECT spec, grp_dim, grp_value, avocado_type,
           sum(score_sum ^ 2) AS meat,
           sum(rss_part)      AS rss
    FROM cluster_sums
    GROUP BY ALL
)
SELECT
    s.spec, s.grp_dim, s.grp_value, s.avocado_type,
    s.b                                         AS elasticity,
    sqrt(s.n_clusters / (s.n_clusters - 1.0) * v.meat) / s.sxx AS std_error,
    CASE WHEN s.spec = 'B' THEN 'robust (HC)' ELSE 'clustered by market-year' END AS se_type,
    1 - v.rss / s.syy                           AS r2_within,
    s.n                                         AS observations,
    s.n_markets                                 AS markets
FROM slopes s
JOIN variance v USING (spec, grp_dim, grp_value, avocado_type);

-- ---------------------------------------------------------------------
-- 4. Outputs
-- ---------------------------------------------------------------------
COPY (
    SELECT
        spec,
        CASE spec
            WHEN 'A' THEN 'Pooled OLS, no controls'
            WHEN 'B' THEN 'National weekly time series'
            WHEN 'C' THEN 'Market x year fixed effects'
            WHEN 'D' THEN 'Two-way FE: market x year + week (preferred)'
        END                                   AS specification,
        avocado_type,
        round(elasticity, 3)                  AS elasticity,
        round(std_error, 3)                   AS std_error,
        round(elasticity - 1.96 * std_error, 3) AS ci95_low,
        round(elasticity + 1.96 * std_error, 3) AS ci95_high,
        se_type,
        round(r2_within, 3)                   AS r2_within,
        observations,
        markets
    FROM elasticity_estimates
    WHERE grp_dim = 'all'
    ORDER BY avocado_type, spec
) TO 'results/06_elasticity_model_comparison.csv' (HEADER);

COPY (
    SELECT
        grp_value                              AS region,
        avocado_type,
        round(elasticity, 3)                   AS elasticity,
        round(std_error, 3)                    AS std_error,
        round(elasticity - 1.96 * std_error, 3) AS ci95_low,
        round(elasticity + 1.96 * std_error, 3) AS ci95_high,
        CASE WHEN markets < 3 THEN 'not classified'
             WHEN elasticity + 1.96 * std_error < -1 THEN 'elastic'
             WHEN elasticity - 1.96 * std_error > -1 THEN 'inelastic'
             ELSE 'not distinguishable from -1' END AS demand_classification,
        observations,
        markets,
        CASE WHEN markets < 3 THEN 'only 2 markets: low confidence' END AS note
    FROM elasticity_estimates
    WHERE spec = 'D' AND grp_dim = 'region'
    ORDER BY avocado_type, elasticity
) TO 'results/07_elasticity_by_region.csv' (HEADER);

COPY (
    SELECT
        CAST(grp_value AS INTEGER)             AS sales_year,
        avocado_type,
        round(elasticity, 3)                   AS elasticity,
        round(std_error, 3)                    AS std_error,
        round(elasticity - 1.96 * std_error, 3) AS ci95_low,
        round(elasticity + 1.96 * std_error, 3) AS ci95_high,
        observations,
        markets
    FROM elasticity_estimates
    WHERE spec = 'D' AND grp_dim = 'year'
    ORDER BY avocado_type, sales_year
) TO 'results/08_elasticity_by_year.csv' (HEADER);
