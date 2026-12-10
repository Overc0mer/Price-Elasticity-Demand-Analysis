-- =====================================================================
-- 02_clean.sql
-- Build two clean tables from the raw staging table:
--   dim_geography : every HAB geography tagged as national / region /
--                   market, with each market's parent region
--   sales_weekly  : one typed row per geography x week x avocado type,
--                   with retail revenue derived from price x units
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Geography dimension
-- HAB reports three nested levels in the same file. Mixing them would
-- double count sales, so every geography gets an explicit level.
-- Market -> region assignments follow HAB's regional definitions as
-- packaged in the {avocado} R package (github.com/nikdata/avocado).
-- Four markets HAB added in 2021 are not in that mapping. They stay
-- market-level with no parent region rather than being guessed.
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE dim_geography AS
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
LEFT JOIN market_region mr USING (geography)
ORDER BY geo_level, geography;

-- ---------------------------------------------------------------------
-- 2. Clean weekly fact table
-- Fixes applied (each one is counted in 03_data_quality.sql):
--   * 'Conventional ' (trailing space, 3,024 rows) -> 'Conventional'
--   * timestamps -> DATE
--   * numeric text -> DOUBLE
--   * exact duplicate rows removed (one row kept per key)
-- ---------------------------------------------------------------------
CREATE OR REPLACE TABLE sales_weekly AS
WITH typed AS (
    SELECT
        trim(Geography)                                        AS geography,
        CAST(CAST("Current Year Week Ending" AS TIMESTAMP) AS DATE) AS week_ending,
        lower(trim(Type))                                      AS avocado_type,
        CAST("ASP Current Year"          AS DOUBLE)            AS avg_price,
        CAST("Total Bulk and Bags Units" AS DOUBLE)            AS units,
        CAST("4046 Units"                AS DOUBLE)            AS units_plu4046_small,
        CAST("4225 Units"                AS DOUBLE)            AS units_plu4225_large,
        CAST("4770 Units"                AS DOUBLE)            AS units_plu4770_xlarge,
        CAST("TotalBagged Units"         AS DOUBLE)            AS units_bagged,
        source_file_year
    FROM raw_hab_sales
)
SELECT
    t.geography,
    g.geo_level,
    g.parent_region,
    t.week_ending,
    year(t.week_ending)                AS sales_year,
    t.avocado_type,
    t.avg_price,
    t.units,
    t.avg_price * t.units              AS revenue,   -- retail dollar sales
    ln(t.avg_price)                    AS ln_price,
    ln(t.units)                        AS ln_units,
    t.units_plu4046_small,
    t.units_plu4225_large,
    t.units_plu4770_xlarge,
    t.units_bagged,
    t.source_file_year
FROM typed t
JOIN dim_geography g USING (geography)
WHERE t.avg_price > 0 AND t.units > 0          -- logs need positive values
QUALIFY row_number() OVER (
    PARTITION BY t.geography, t.week_ending, t.avocado_type
    ORDER BY t.source_file_year
) = 1;

-- ---------------------------------------------------------------------
-- 3. Flag rows that should not feed the models
-- Rows are flagged, not deleted, so every exclusion stays auditable.
--
-- (a) Weeks ending 2017-09-17 through 2017-10-08: the 2017 file is
--     scrambled. National volume drops from ~26M to ~70K units while
--     the market rows sum to ~57M, more than twice a normal week's national total.
--     In every other week the eight regions sum exactly to the
--     national figure (checked in 03_data_quality.sql), so the whole
--     four-week block is excluded at every level.
-- (b) Remaining single-week outliers: volume more than 4x above or
--     below, or price more than 2x above or below, the same
--     geography/type's median for that calendar year.
-- ---------------------------------------------------------------------
ALTER TABLE sales_weekly ADD COLUMN exclude_reason VARCHAR;

UPDATE sales_weekly
SET exclude_reason = 'scrambled_block_2017'
WHERE week_ending BETWEEN DATE '2017-09-17' AND DATE '2017-10-08';

UPDATE sales_weekly AS s
SET exclude_reason = CASE
        WHEN s.units > 4 * m.med_units OR s.units < m.med_units / 4 THEN 'volume_outlier'
        ELSE 'price_outlier'
    END
FROM (
    SELECT geography, avocado_type, sales_year,
           median(units)     AS med_units,
           median(avg_price) AS med_price
    FROM sales_weekly
    WHERE exclude_reason IS NULL
    GROUP BY ALL
) AS m
WHERE s.geography    = m.geography
  AND s.avocado_type = m.avocado_type
  AND s.sales_year   = m.sales_year
  AND s.exclude_reason IS NULL
  AND (   s.units     > 4 * m.med_units OR s.units     < m.med_units / 4
       OR s.avg_price > 2 * m.med_price OR s.avg_price < m.med_price / 2);

-- Analysis view: the clean rows every downstream query uses
CREATE OR REPLACE VIEW sales_clean AS
SELECT * FROM sales_weekly WHERE exclude_reason IS NULL;

SELECT geo_level, avocado_type,
       count(*)                                        AS rows,
       count(*) FILTER (WHERE exclude_reason IS NULL)  AS clean_rows,
       min(week_ending) AS first_week, max(week_ending) AS last_week
FROM sales_weekly
GROUP BY ALL
ORDER BY geo_level, avocado_type;
