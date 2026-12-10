# Data

`raw/` holds the eight yearly retail scan files published by the **Hass Avocado Board (HAB)**, unmodified:
weekly average selling price and unit volume for conventional and organic Hass avocados, January 2017 through
December 2024, for the total U.S., 8 HAB regions and 50 metro markets.

- Original source: Hass Avocado Board, category data (https://hassavocadoboard.com/category-data/). The board
  publishes these files to registered users free of charge.
- Copies used here come from the `data-raw/` folder of the MIT-licensed {avocado} R package by Nikhil Agarwal
  (https://github.com/nikdata/avocado), which also supplied the market-to-region mapping used in `02_clean.sql`.

Columns used: `Geography`, `Current Year Week Ending`, `Type`, `ASP Current Year` (average selling price per
avocado, USD, not inflation-adjusted) and `Total Bulk and Bags Units` (number of avocados sold).

`hab_sales_2017_2024.csv` is the same eight files stacked into one, unchanged, with a `source_file_year` column
added to record which yearly file each row came from. It exists so DB Browser for SQLite can load the data in a
single import.
