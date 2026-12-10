-- Run the full pipeline from the project root with the DuckDB CLI:
--     duckdb avocado.duckdb < sql/run_all.sql
-- Results are written to results/ as CSV files.

.read sql/01_load_raw.sql
.read sql/02_clean.sql
.read sql/03_data_quality.sql
.read sql/04_descriptive.sql
.read sql/05_elasticity.sql
.read sql/06_revenue_impact.sql
