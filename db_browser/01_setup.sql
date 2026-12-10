-- =====================================================================
-- Price Elasticity & Demand Analysis
-- SETUP SCRIPT FOR DB BROWSER FOR SQLITE (version 3.13 or later)
--
-- This is the SQLite translation of sql/01_load_raw.sql, sql/02_clean.sql
-- and the model-fitting part of sql/05_elasticity.sql. The data, rules
-- and models are identical, and the results match the DuckDB version.
--
-- Before running this:
--   1. File > New Database... (save it as avocado.db)
--      Close the "Edit table definition" window that opens (click Cancel).
--   2. File > Import > Table from CSV file... and select ALL EIGHT files in
--      data/raw/ at once (2017-plu-total-hab-data.csv ... 2024-...csv).
--        Table names:                keep the defaults (file name without .csv)
--        Column names in first line: checked
--        Field separator: ,   Quote character: "
--        Trim fields:                UNCHECKED (so the raw data stays as delivered)
--      Click OK.
--
-- Then paste this whole script into the Execute SQL tab, press F5 (Execute all),
-- and press Ctrl+S (Write Changes) to save. It takes a few seconds.
-- The last result should show 45,286 clean rows across 6 groups.
-- =====================================================================

DROP TABLE IF EXISTS elasticity_estimates;
DROP TABLE IF EXISTS model_demeaned;
DROP TABLE IF EXISTS model_input;
DROP VIEW  IF EXISTS sales_clean;
DROP TABLE IF EXISTS sales_weekly;
DROP TABLE IF EXISTS dim_geography;
DROP TABLE IF EXISTS raw_hab_sales;

-- ---------------------------------------------------------------------
-- Step 1: stack the eight yearly files into one raw staging table,
-- exactly as delivered, tagged with the file each row came from.
-- ---------------------------------------------------------------------
CREATE TABLE raw_hab_sales AS
SELECT *, '2017' AS source_file_year FROM "2017-plu-total-hab-data"
UNION ALL SELECT *, '2018' FROM "2018-plu-total-hab-data"
UNION ALL SELECT *, '2019' FROM "2019-plu-total-hab-data"
UNION ALL SELECT *, '2020' FROM "2020-plu-total-hab-data"
UNION ALL SELECT *, '2021' FROM "2021-plu-total-hab-data"
UNION ALL SELECT *, '2022' FROM "2022-plu-total-hab-data"
UNION ALL SELECT *, '2023' FROM "2023-plu-total-hab-data"
UNION ALL SELECT *, '2024' FROM "2024-plu-total-hab-data";

-- ---------------------------------------------------------------------
-- Step 2: geography dimension
-- HAB reports three nested levels in the same file. Mixing them would
-- double count sales, so every geography gets an explicit level.
-- Market -> region assignments follow HAB's regional definitions as
-- packaged in the {avocado} R package (github.com/nikdata/avocado).
-- Four markets HAB added in 2021 are not in that mapping. They stay
-- market-level with no parent region rather than being guessed.
-- ---------------------------------------------------------------------
CREATE TABLE dim_geography AS
WITH market_region(geography, parent_region) AS (
    VALUES
    ('Los Angeles','California'), ('Sacramento','California'), ('San Diego','California'), ('San Francisco','California'),
    ('Chicago','Great Lakes'), ('Cincinnati/Dayton','Great Lakes'), ('Columbus','Great Lakes'), ('Detroit','Great Lakes'),
    ('Grand Rapids','Great Lakes'), ('Indianapolis','Great Lakes'),
    ('Baltimore/Washington','Midsouth'), ('Charlotte','Midsouth'), ('Louisville','Midsouth'), ('Nashville','Midsouth'),
    ('Raleigh/Greensboro','Midsouth'), ('Richmond/Norfolk','Midsouth'), ('Roanoke','Midsouth'), ('South Carolina','Midsouth'),
    ('Albany','Northeast'), ('Boston','Northeast'), ('Buffalo/Rochester','Northeast'), ('Harrisburg/Scranton','Northeast'),
    ('Hartford/Springfield','Northeast'), ('New York','Northeast'), ('Northern New England','Northeast'),
    ('Philadelphia','Northeast'), ('Pittsburgh','Northeast'), ('Syracuse','Northeast'),
    ('St. Louis','Plains'), ('Wichita','Plains'),
    ('Dallas/Ft. Worth','South Central'), ('Houston','South Central'), ('New Orleans/Mobile','South Central'),
    ('Atlanta','Southeast'), ('Jacksonville','Southeast'), ('Miami/Ft. Lauderdale','Southeast'), ('Orlando','Southeast'), ('Tampa','Southeast'),
    ('Boise','West'), ('Denver','West'), ('Las Vegas','West'), ('Phoenix/Tucson','West'), ('Portland','West'),
    ('Seattle','West'), ('Spokane','West'), ('West Tex/New Mexico','West')
),
regions(geography) AS (
    VALUES ('California'), ('Great Lakes'), ('Midsouth'), ('Northeast'),
           ('Plains'), ('South Central'), ('Southeast'), ('West')
),
all_geos AS (
    SELECT DISTINCT trim(Geography) AS geography FROM raw_hab_sales
)
SELECT
    g.geography,
    CASE
        WHEN g.geography = 'Total U.S.'                      THEN 'national'
        WHEN g.geography IN (SELECT geography FROM regions)  THEN 'region'
        ELSE 'market'
    END                AS geo_level,
    mr.parent_region
FROM all_geos g
LEFT JOIN market_region mr ON mr.geography = g.geography
ORDER BY geo_level, g.geography;

-- ---------------------------------------------------------------------
-- Step 3: clean weekly fact table
-- Fixes applied (each one is counted in query 01 of 02_analysis_queries.sql):
--   * 'Conventional ' (trailing space, 3,024 rows) -> 'conventional'
--   * timestamps -> dates ('YYYY-MM-DD')
--   * numeric text -> REAL
--   * exact duplicate rows removed (one row kept per key)
-- ---------------------------------------------------------------------
CREATE TABLE sales_weekly AS
WITH typed AS (
    SELECT
        trim(Geography)                                  AS geography,
        date("Current Year Week Ending")                 AS week_ending,
        lower(trim(Type))                                AS avocado_type,
        CAST("ASP Current Year"          AS REAL)        AS avg_price,
        CAST("Total Bulk and Bags Units" AS REAL)        AS units,
        CAST(NULLIF("4046 Units", '')        AS REAL)    AS units_plu4046_small,
        CAST(NULLIF("4225 Units", '')        AS REAL)    AS units_plu4225_large,
        CAST(NULLIF("4770 Units", '')        AS REAL)    AS units_plu4770_xlarge,
        CAST(NULLIF("TotalBagged Units", '') AS REAL)    AS units_bagged,
        source_file_year
    FROM raw_hab_sales
),
deduped AS (
    SELECT t.*,
           row_number() OVER (PARTITION BY geography, week_ending, avocado_type
                              ORDER BY source_file_year) AS copy_number
    FROM typed t
    WHERE avg_price > 0 AND units > 0          -- logs need positive values
)
SELECT
    d.geography,
    g.geo_level,
    g.parent_region,
    d.week_ending,
    CAST(strftime('%Y', d.week_ending) AS INTEGER) AS sales_year,
    d.avocado_type,
    d.avg_price,
    d.units,
    d.avg_price * d.units                          AS revenue,   -- retail dollar sales
    ln(d.avg_price)                                AS ln_price,
    ln(d.units)                                    AS ln_units,
    d.units_plu4046_small,
    d.units_plu4225_large,
    d.units_plu4770_xlarge,
    d.units_bagged,
    d.source_file_year,
    CAST(NULL AS TEXT)                             AS exclude_reason
FROM deduped d
JOIN dim_geography g ON g.geography = d.geography
WHERE d.copy_number = 1;

-- ---------------------------------------------------------------------
-- Step 4: flag rows that should not feed the models
-- Rows are flagged, not deleted, so every exclusion stays auditable.
--
-- (a) Weeks ending 2017-09-17 through 2017-10-08: the 2017 file is
--     scrambled. National volume drops from ~26M to ~70K units while
--     the market rows sum to ~57M, more than twice a normal week's
--     national total. In every other week the eight regions sum exactly
--     to the national figure (query 02), so the whole four-week block
--     is excluded at every level.
-- (b) Remaining single-week outliers: volume more than 4x above or
--     below, or price more than 2x above or below, the same
--     geography/type's median for that calendar year.
--     SQLite has no median() function, so the median is the average of
--     the middle one or two values after sorting.
-- ---------------------------------------------------------------------
UPDATE sales_weekly
SET exclude_reason = 'scrambled_block_2017'
WHERE week_ending BETWEEN '2017-09-17' AND '2017-10-08';

UPDATE sales_weekly AS s
SET exclude_reason = CASE
        WHEN s.units > 4 * m.med_units OR s.units < m.med_units / 4 THEN 'volume_outlier'
        ELSE 'price_outlier'
    END
FROM (
    WITH ranked AS (
        SELECT geography, avocado_type, sales_year, units, avg_price,
               row_number() OVER (PARTITION BY geography, avocado_type, sales_year ORDER BY units)     AS units_rank,
               row_number() OVER (PARTITION BY geography, avocado_type, sales_year ORDER BY avg_price) AS price_rank,
               count(*)     OVER (PARTITION BY geography, avocado_type, sales_year)                    AS n
        FROM sales_weekly
        WHERE exclude_reason IS NULL
    )
    SELECT geography, avocado_type, sales_year,
           avg(CASE WHEN units_rank IN ((n + 1) / 2, (n + 2) / 2) THEN units END)     AS med_units,
           avg(CASE WHEN price_rank IN ((n + 1) / 2, (n + 2) / 2) THEN avg_price END) AS med_price
    FROM ranked
    GROUP BY geography, avocado_type, sales_year
) AS m
WHERE s.geography    = m.geography
  AND s.avocado_type = m.avocado_type
  AND s.sales_year   = m.sales_year
  AND s.exclude_reason IS NULL
  AND (   s.units     > 4 * m.med_units OR s.units     < m.med_units / 4
       OR s.avg_price > 2 * m.med_price OR s.avg_price < m.med_price / 2);

-- Analysis view: the clean rows every downstream query uses
CREATE VIEW sales_clean AS
SELECT * FROM sales_weekly WHERE exclude_reason IS NULL;

-- ---------------------------------------------------------------------
-- Step 5: fit the elasticity models (from sql/05_elasticity.sql)
--
-- Model (constant elasticity, log-log):
--     ln(units) = b * ln(price) + fixed effects + error
-- In a log-log regression the slope b IS the elasticity.
--
--   A  Pooled OLS, all market-weeks, no controls
--   B  National weekly time series (Total U.S. only)
--   C  Market x year fixed effects
--   D  Two-way fixed effects (preferred): C plus week fixed effects
--
-- Fixed effects are absorbed by demeaning, repeated five times
-- (alternating projections) for the two-way model. Standard errors are
-- clustered by market-year.
-- ---------------------------------------------------------------------

-- 5a. Model input: market-level rows, stacked once per grouping
--     'all' = every market, 'region' = markets within each HAB region,
--     'year' = markets within each calendar year
CREATE TABLE model_input AS
SELECT 'all' AS grp_dim, 'All markets' AS grp_value,
       avocado_type, geography, sales_year, week_ending, ln_units AS y, ln_price AS x
FROM sales_clean WHERE geo_level = 'market'
UNION ALL
SELECT 'region', parent_region,
       avocado_type, geography, sales_year, week_ending, ln_units, ln_price
FROM sales_clean WHERE geo_level = 'market' AND parent_region IS NOT NULL
UNION ALL
SELECT 'year', CAST(sales_year AS TEXT),
       avocado_type, geography, sales_year, week_ending, ln_units, ln_price
FROM sales_clean WHERE geo_level = 'market';

-- 5b. Demeaned data for each specification, stacked in one table
CREATE TABLE model_demeaned AS
WITH
spec_a AS (
    SELECT 'A' AS spec, grp_dim, grp_value, avocado_type, geography,
           geography || '|' || sales_year AS cluster_id,
           y - avg(y) OVER g AS y_dm,
           x - avg(x) OVER g AS x_dm
    FROM model_input
    WHERE grp_dim = 'all'
    WINDOW g AS (PARTITION BY grp_dim, grp_value, avocado_type)
),
spec_b AS (
    SELECT 'B' AS spec, 'all' AS grp_dim, 'Total U.S.' AS grp_value, avocado_type, geography,
           week_ending AS cluster_id,     -- one week per cluster = robust (HC) SE
           ln_units - avg(ln_units) OVER (PARTITION BY avocado_type) AS y_dm,
           ln_price - avg(ln_price) OVER (PARTITION BY avocado_type) AS x_dm
    FROM sales_clean
    WHERE geo_level = 'national'
),
spec_c AS (
    SELECT 'C' AS spec, grp_dim, grp_value, avocado_type, geography,
           geography || '|' || sales_year AS cluster_id,
           y - avg(y) OVER my AS y_dm,
           x - avg(x) OVER my AS x_dm
    FROM model_input
    WINDOW my AS (PARTITION BY grp_dim, grp_value, avocado_type, geography, sales_year)
),
-- Spec D: alternate between removing market x year means (my) and
-- week means (wk), five rounds
d1a AS (SELECT grp_dim, grp_value, avocado_type, geography, sales_year, week_ending,
               y - avg(y) OVER my AS y, x - avg(x) OVER my AS x FROM model_input
        WINDOW my AS (PARTITION BY grp_dim, grp_value, avocado_type, geography, sales_year)),
d1b AS (SELECT grp_dim, grp_value, avocado_type, geography, sales_year, week_ending,
               y - avg(y) OVER wk AS y, x - avg(x) OVER wk AS x FROM d1a
        WINDOW wk AS (PARTITION BY grp_dim, grp_value, avocado_type, week_ending)),
d2a AS (SELECT grp_dim, grp_value, avocado_type, geography, sales_year, week_ending,
               y - avg(y) OVER my AS y, x - avg(x) OVER my AS x FROM d1b
        WINDOW my AS (PARTITION BY grp_dim, grp_value, avocado_type, geography, sales_year)),
d2b AS (SELECT grp_dim, grp_value, avocado_type, geography, sales_year, week_ending,
               y - avg(y) OVER wk AS y, x - avg(x) OVER wk AS x FROM d2a
        WINDOW wk AS (PARTITION BY grp_dim, grp_value, avocado_type, week_ending)),
d3a AS (SELECT grp_dim, grp_value, avocado_type, geography, sales_year, week_ending,
               y - avg(y) OVER my AS y, x - avg(x) OVER my AS x FROM d2b
        WINDOW my AS (PARTITION BY grp_dim, grp_value, avocado_type, geography, sales_year)),
d3b AS (SELECT grp_dim, grp_value, avocado_type, geography, sales_year, week_ending,
               y - avg(y) OVER wk AS y, x - avg(x) OVER wk AS x FROM d3a
        WINDOW wk AS (PARTITION BY grp_dim, grp_value, avocado_type, week_ending)),
d4a AS (SELECT grp_dim, grp_value, avocado_type, geography, sales_year, week_ending,
               y - avg(y) OVER my AS y, x - avg(x) OVER my AS x FROM d3b
        WINDOW my AS (PARTITION BY grp_dim, grp_value, avocado_type, geography, sales_year)),
d4b AS (SELECT grp_dim, grp_value, avocado_type, geography, sales_year, week_ending,
               y - avg(y) OVER wk AS y, x - avg(x) OVER wk AS x FROM d4a
        WINDOW wk AS (PARTITION BY grp_dim, grp_value, avocado_type, week_ending)),
d5a AS (SELECT grp_dim, grp_value, avocado_type, geography, sales_year, week_ending,
               y - avg(y) OVER my AS y, x - avg(x) OVER my AS x FROM d4b
        WINDOW my AS (PARTITION BY grp_dim, grp_value, avocado_type, geography, sales_year)),
d5b AS (SELECT grp_dim, grp_value, avocado_type, geography, sales_year, week_ending,
               y - avg(y) OVER wk AS y, x - avg(x) OVER wk AS x FROM d5a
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

-- 5c. One estimator for every spec and group
--    b     = sum(x*y) / sum(x^2)        (OLS slope on demeaned data)
--    resid = y - b*x
--    SE    = sqrt( G/(G-1) * sum over clusters of (sum of x*resid)^2 ) / sum(x^2)
CREATE TABLE elasticity_estimates AS
WITH slopes AS (
    SELECT spec, grp_dim, grp_value, avocado_type,
           sum(x_dm * y_dm) / sum(x_dm * x_dm) AS b,
           sum(x_dm * x_dm)                    AS sxx,
           sum(y_dm * y_dm)                    AS syy,
           count(*)                            AS n,
           count(DISTINCT geography)           AS n_markets,
           count(DISTINCT cluster_id)          AS n_clusters
    FROM model_demeaned
    GROUP BY spec, grp_dim, grp_value, avocado_type
),
cluster_sums AS (
    SELECT m.spec, m.grp_dim, m.grp_value, m.avocado_type, m.cluster_id,
           sum(m.x_dm * (m.y_dm - s.b * m.x_dm))        AS score_sum,
           sum(power(m.y_dm - s.b * m.x_dm, 2))         AS rss_part
    FROM model_demeaned m
    JOIN slopes s
      ON s.spec = m.spec AND s.grp_dim = m.grp_dim
     AND s.grp_value = m.grp_value AND s.avocado_type = m.avocado_type
    GROUP BY m.spec, m.grp_dim, m.grp_value, m.avocado_type, m.cluster_id
),
variance AS (
    SELECT spec, grp_dim, grp_value, avocado_type,
           sum(power(score_sum, 2)) AS meat,
           sum(rss_part)            AS rss
    FROM cluster_sums
    GROUP BY spec, grp_dim, grp_value, avocado_type
)
SELECT
    s.spec, s.grp_dim, s.grp_value, s.avocado_type,
    s.b                                                         AS elasticity,
    sqrt(s.n_clusters / (s.n_clusters - 1.0) * v.meat) / s.sxx  AS std_error,
    CASE WHEN s.spec = 'B' THEN 'robust (HC)' ELSE 'clustered by market-year' END AS se_type,
    1 - v.rss / s.syy                                           AS r2_within,
    s.n                                                         AS observations,
    s.n_markets                                                 AS markets
FROM slopes s
JOIN variance v
  ON v.spec = s.spec AND v.grp_dim = s.grp_dim
 AND v.grp_value = s.grp_value AND v.avocado_type = s.avocado_type;

-- ---------------------------------------------------------------------
-- Check: row counts by level and type (expect 45,286 clean rows in total)
-- ---------------------------------------------------------------------
SELECT geo_level, avocado_type,
       count(*)                                        AS rows,
       count(*) FILTER (WHERE exclude_reason IS NULL)  AS clean_rows,
       min(week_ending) AS first_week, max(week_ending) AS last_week
FROM sales_weekly
GROUP BY geo_level, avocado_type
ORDER BY geo_level, avocado_type;
