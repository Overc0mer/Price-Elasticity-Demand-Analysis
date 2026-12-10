-- =====================================================================
-- 01_load_raw.sql
-- Load the eight yearly Hass Avocado Board (HAB) retail scan files
-- (2017-2024) into one raw staging table, exactly as delivered.
-- Every column is loaded as text so nothing is silently coerced;
-- typing and cleaning happen in 02_clean.sql.
-- =====================================================================

CREATE OR REPLACE TABLE raw_hab_sales AS
SELECT
    *,
    regexp_extract(filename, '(\d{4})-plu-total-hab-data\.csv', 1) AS source_file_year
FROM read_csv(
    'data/raw/*-plu-total-hab-data.csv',
    header        = true,
    all_varchar   = true,
    union_by_name = true,
    filename      = true
);

-- Row counts per source file, as a first sanity check
SELECT
    source_file_year,
    count(*)                                 AS row_count,
    min("Current Year Week Ending")          AS first_week,
    max("Current Year Week Ending")          AS last_week
FROM raw_hab_sales
GROUP BY source_file_year
ORDER BY source_file_year;
