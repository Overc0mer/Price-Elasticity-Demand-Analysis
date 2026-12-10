-- =====================================================================
-- 03_data_quality.sql
-- Document every issue found in the raw files and how it was handled.
-- Output: results/01_data_quality_log.csv, results/02_hierarchy_check.csv,
--         results/03_coverage_gaps.csv
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Issue log: one row per issue, with the number of rows affected
-- ---------------------------------------------------------------------
COPY (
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
           count(*) - count(DISTINCT (trim(Geography), "Current Year Week Ending", lower(trim(Type)))),
           'Removed. Duplicates carried identical values'
    FROM raw_hab_sales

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
    FROM sales_clean
) TO 'results/01_data_quality_log.csv' (HEADER);

-- ---------------------------------------------------------------------
-- 2. Hierarchy check: do the eight regions add up to Total U.S.?
-- If they do (outside the excluded block), the region rows can be
-- trusted and the national/region/market levels must never be summed
-- together.
-- ---------------------------------------------------------------------
COPY (
    WITH weekly AS (
        SELECT week_ending, avocado_type,
               sum(units) FILTER (WHERE geo_level = 'region')   AS region_units,
               max(units) FILTER (WHERE geo_level = 'national') AS national_units
        FROM sales_weekly
        WHERE exclude_reason IS DISTINCT FROM 'scrambled_block_2017'
        GROUP BY ALL
    )
    SELECT avocado_type,
           count(*)                                                            AS weeks_checked,
           count(*) FILTER (WHERE abs(region_units / national_units - 1) < 0.001) AS weeks_within_0_1_pct,
           round(max(abs(region_units / national_units - 1)) * 100, 4)          AS max_gap_pct
    FROM weekly
    GROUP BY avocado_type
    ORDER BY avocado_type
) TO 'results/02_hierarchy_check.csv' (HEADER);

-- ---------------------------------------------------------------------
-- 3. Coverage gaps: stretches where HAB published no weekly data
-- ---------------------------------------------------------------------
COPY (
    WITH weeks AS (
        SELECT DISTINCT week_ending
        FROM sales_weekly
        WHERE geo_level = 'national'
    ),
    gaps AS (
        SELECT week_ending                                  AS gap_ends_before,
               lag(week_ending) OVER (ORDER BY week_ending) AS last_week_before_gap,
               week_ending - lag(week_ending) OVER (ORDER BY week_ending) AS days_between
        FROM weeks
    )
    SELECT last_week_before_gap,
           gap_ends_before,
           days_between,
           CAST(round(days_between / 7.0) AS INTEGER) - 1 AS missing_weeks
    FROM gaps
    WHERE days_between > 8
    ORDER BY last_week_before_gap
) TO 'results/03_coverage_gaps.csv' (HEADER);
