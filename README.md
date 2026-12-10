# Price Elasticity & Demand Analysis (SQL)

How much do sales volume and revenue respond when prices change? This project answers that for U.S. Hass
avocados using eight years of weekly retail scan data (2017–2024, 50 metro markets, ~45,800 records). The whole
pipeline (loading, cleaning, data-quality checks, regression and revenue simulation) is written in SQL and runs
in DuckDB or in DB Browser for SQLite.

## Key findings

1. **Conventional avocado demand is price-inelastic.** A 1% price increase cuts units sold by about **0.80%**
   (95% CI −0.84 to −0.76). Because volume falls by less than price rises, **higher prices raise revenue**:
   a 10% national price increase in 2024 would have lowered volume by ~7% and raised revenue by ~1.9%.
2. **Organic demand is elastic.** A 1% price increase cuts units by about **1.35%** (95% CI −1.45 to −1.25),
   so price cuts, not increases, grow organic revenue: a 10% cut would have raised 2024 revenue by ~3.8%.
3. **Conventional demand has become less price-sensitive over time.** The elasticity moved from −0.86 to
   −0.99 in 2017–2018 to about −0.61 in 2023–2024, consistent with avocados shifting from treat to staple.
4. **Regional differences are real but don't change the direction.** For conventional avocados, every region
   with enough data is inelastic, from −0.66 (South Central) to −0.90 (West). Organic ranges from −1.14
   (California) to −1.98 (South Central).
5. **Model choice matters.** A naive pooled regression understates both elasticities and, for organic, gets
   the revenue conclusion backwards (−0.41, which would suggest price increases pay). Controlling for market
   size, year, and nationwide weekly shocks is what produces credible estimates.

## Data

Hass Avocado Board (HAB) retail scan data: weekly average selling price and units sold, by avocado type
(conventional / organic), for the total U.S., 8 HAB regions and 50 markets. See [`data/README.md`](data/README.md)
for source and licensing.

| | |
|---|---|
| Period | Jan 2017 – Dec 2024 (405 weeks, two reporting gaps) |
| Raw rows | 45,812 |
| Clean rows used | 45,286 |
| Revenue | Derived as average selling price × units (retail dollar sales) |

## Method

### 1. Load and clean (`01_load_raw.sql`, `02_clean.sql`)
- All eight files are loaded as text first so nothing is silently mis-typed, then cast explicitly.
- A geography dimension tags every row as **national, region or market**. HAB stacks all three levels in one
  file, so summing them together would triple-count sales.
- Every exclusion is **flagged, not deleted**, so it can be audited (`exclude_reason` column).

### 2. Data-quality checks (`03_data_quality.sql`)

| Issue found | Rows | Handling |
|---|---:|---|
| `'Conventional '` label with a trailing space (2019–2020 files) | 3,024 | Trimmed |
| Exact duplicate rows | 2 | Removed |
| Scrambled block, weeks ending 2017-09-17 to 2017-10-08 | 432 | Excluded (see below) |
| Single-week volume outliers (>4× or <¼ of that geography's yearly median) | 50 | Excluded |
| Single-week price outliers (>2× or <½ of that geography's yearly median) | 42 | Excluded |
| Reporting gaps: Dec 2018 (4 weeks), Nov 2020 – Jan 2021 (9 weeks) | — | Documented. Annual figures use weekly averages |

**The scrambled block.** For four weeks in fall 2017, national volume drops from ~26 million to ~70,000
avocados while the market rows sum to ~57 million, more than twice a normal week's national total. A hierarchy check shows that
in every other week the eight regions sum to the national total to within 0.001%, so the four-week block is a
file error and is excluded at every level.

Re-running the models with the 92 flagged single-week outliers included moves the headline elasticities by
less than 0.02.

### 3. Elasticity models (`05_elasticity.sql`)

Constant-elasticity demand, estimated as a log-log regression where the slope is the elasticity:

```
ln(units) = β · ln(price) + fixed effects + error
```

Four specifications, from naive to preferred:

| Spec | Description | Conventional | Organic |
|---|---|---:|---:|
| A | Pooled OLS across all market-weeks, no controls | −0.66 (0.17) | −0.41 (0.17) |
| B | National weekly time series | −0.68 (0.05) | −1.08 (0.14) |
| C | Market × year fixed effects | −0.66 (0.02) | −0.97 (0.04) |
| **D** | **Two-way FE: market × year + week (preferred)** | **−0.80 (0.02)** | **−1.35 (0.05)** |

Standard errors in parentheses, clustered by market-year (spec B: heteroskedasticity-robust).

- **Spec A** mixes big and small markets, so it mostly measures that large cities buy more avocados, not how
  buyers respond to price.
- **Spec C** compares each market's expensive weeks with its own cheap weeks in the same year.
- **Spec D** also removes anything that hits every market in the same week: national supply shortfalls,
  Super Bowl and Cinco de Mayo demand spikes, seasonality, and COVID shifts. What's left is mostly local price
  variation such as retailer promotions, which is the variation closest to a demand response.

**Doing regression in SQL.** Fixed effects are absorbed with the within transformation: subtract group means
with window functions, then compute the slope as Σxy / Σx². With two sets of fixed effects and a slightly
unbalanced panel, demeaning alternates between the two groupings until it converges (five rounds, and the estimate
is stable after one). Clustered standard errors are computed from per-cluster score sums in the same query.

### 4. Revenue impact (`06_revenue_impact.sql`)

Revenue = price × units, so a 1% price increase changes revenue by about (1 + elasticity)%.

**Model-free check: price bands.** Within each market and year, weeks are sorted into five price bands, and
price, units and revenue are indexed to the market-year average (= 100):

| Band | Conventional price | Units | Revenue | Organic price | Units | Revenue |
|---|---:|---:|---:|---:|---:|---:|
| Cheapest 20% of weeks | 83.2 | 113.6 | 95.1 | 83.8 | 117.5 | 99.2 |
| Most expensive 20% | 117.2 | 90.1 | 106.5 | 116.6 | 86.1 | 101.4 |

For conventional avocados, expensive weeks bring in about 12% more revenue than cheap weeks, matching the
inelastic estimate. For organic, revenue is nearly flat across bands. Bands include nationwide swings that spec D
removes, so they point to organic demand near unit elasticity when prices move everywhere at once, and more
elastic when one market moves on its own.

**2024 national scenarios** (spec D elasticities, constant-elasticity demand):

| Price change | Conventional revenue | Organic revenue |
|---:|---:|---:|
| −10% | −2.1% | +3.8% |
| −5% | −1.0% | +1.8% |
| +5% | +1.0% | −1.7% |
| +10% | +1.9% | −3.3% |

Region-level scenarios are in `results/11_revenue_scenarios_by_region.csv`.

## Limitations

- **Observational data, not an experiment.** Spec D strips out market, year and nationwide weekly shocks, but a
  local demand shock that also moves local prices would still bias the estimate toward zero.
- **Average selling price** blends regular and promotional prices and package sizes. It is not a shelf price.
- **No cross-price effects.** Conventional and organic are modeled separately, so shoppers switching between them
  is not estimated.
- **Plains region** has only two markets (one starting in 2021), so its estimates are reported but not classified.
- Prices are nominal, but week fixed effects already absorb general inflation.

## How to run

**Option A: DB Browser for SQLite (no code setup)**

Requires DB Browser for SQLite 3.13 or later, which includes the math functions (`ln`, `power`, `sqrt`) the
models need. The SQLite scripts in `db_browser/` apply the same cleaning rules and models as the DuckDB scripts
and return the same numbers as every file in `results/`.

1. *File > New Database*, save as `avocado.db`, and cancel the table editor that opens.
2. *File > Import > Table from CSV file*, select all eight files in `data/raw/` at once, keep the default table
   names (the file name without `.csv`), keep "Column names in first line" checked, **uncheck "Trim fields"** so
   the raw data comes in as delivered, and click OK. If you import the files one at a time, name each table
   after its file in the same way.
3. In the *Execute SQL* tab, paste `db_browser/01_setup.sql`, press **F5**, then **Ctrl+S** to save. The last
   result should show 45,286 clean rows across 6 groups.
4. Paste `db_browser/02_analysis_queries.sql`, highlight any one query, and press **Ctrl+Enter** to run it.
   Query numbers match the files in `results/`.

**Option B: DuckDB command line**

Requires the [DuckDB](https://duckdb.org/docs/installation/) command-line tool (tested on version 2.0). From the
project root:

```bash
duckdb avocado.duckdb < sql/run_all.sql
```

The run takes about two seconds and writes every table above to `results/` as CSV.

## Project structure

```
├── data/raw/                     8 yearly HAB files (2017–2024)
├── sql/
│   ├── 01_load_raw.sql           Load raw CSVs as text
│   ├── 02_clean.sql              Geography dimension, typed fact table, exclusion flags
│   ├── 03_data_quality.sql       Issue log, hierarchy check, coverage gaps
│   ├── 04_descriptive.sql        National annual trends, price-volume correlation
│   ├── 05_elasticity.sql         Log-log fixed-effects regressions, clustered SEs
│   ├── 06_revenue_impact.sql     Price bands, revenue scenarios
│   └── run_all.sql               Runs 01–06 in order
├── db_browser/
│   ├── 01_setup.sql              SQLite version: load, clean, flag, fit models
│   └── 02_analysis_queries.sql   SQLite version: queries 01–11, one per results file
└── results/                      CSV output of every analysis
```

**SQL techniques used:** CTEs, window functions (partitioned means, `ntile`, `lag`), `QUALIFY` for
deduplication, `UPDATE … FROM` for flagging, a dimension table built from `VALUES`, conditional aggregation with
`FILTER`, statistical aggregates (`corr`), and OLS regression with fixed effects and clustered standard errors
written in plain SQL.
