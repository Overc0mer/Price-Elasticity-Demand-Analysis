-- =====================================================================
-- 04_descriptive.sql
-- National picture before any modeling: how price, volume and revenue
-- moved year to year for conventional and organic avocados.
-- Output: results/04_national_annual.csv, results/05_price_volume_correlation.csv
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Annual national totals with year-over-year change
-- Average price is volume-weighted (revenue / units), not a simple
-- mean of weekly prices, so high-volume weeks count for more.
-- Weekly averages are used for volume and revenue because 2018 and 2020
-- are missing several weeks of data.
-- ---------------------------------------------------------------------
COPY (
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
        GROUP BY ALL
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
    ORDER BY avocado_type, sales_year
) TO 'results/04_national_annual.csv' (HEADER);

-- ---------------------------------------------------------------------
-- 2. Week-to-week co-movement of price and volume (national series)
-- A negative correlation is the first sign of a downward-sloping
-- demand curve. The models in 05 estimate its size.
-- ---------------------------------------------------------------------
COPY (
    SELECT
        avocado_type,
        count(*)                                  AS weeks,
        round(corr(avg_price, units), 3)          AS corr_price_units,
        round(corr(ln_price, ln_units), 3)        AS corr_log_price_log_units
    FROM sales_clean
    WHERE geo_level = 'national'
    GROUP BY avocado_type
    ORDER BY avocado_type
) TO 'results/05_price_volume_correlation.csv' (HEADER);
