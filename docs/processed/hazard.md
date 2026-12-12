---
title: Processed hazard data
layout: default
---

# Processed hazard data

The processed table `hazard_country_year` (in `DatAdapt-database/processed/DatAdapt.duckdb`) holds the national annual hazard values, one row per country, year and event type. It is made by `transform_data("hazard")` (in `transform_data.sh`) from the [raw table `hazard`](../raw/hazard.html), through `src/DataTransform/hazard_country_year.prql`.

The raw table is already on the [shared country map](../index.html#countries) and in the shape used for analysis, so the processed table has the same rows and columns:

| Column | Content |
|---|---|
| `country_code` | Country, on the shared country map |
| `year` | Calendar year, 1980–2025 |
| `event_type` | One of the eight event types (see the [raw data](../raw/hazard.html#table-hazard)) |
| `extreme_area_days` | Share of the country in a joint extreme, summed over the days of the year, in days |
| `severity_area_days` | The same, with each cell-day weighted by its severity, from 1 at the threshold to 4.26 for a 100-year day, in days |
| `peak_extent` | Largest share of the country in a joint extreme on a single day, from 0 to 1 |
| `peak_return_period_years` | Return period of the most extreme cell-day of the year, in years |

How each value is computed is set out on the [raw hazard page](../raw/hazard.html#hazard-transformation-method).

## All hazards together

The processed table `hazard_total_country_year` sums the severity-weighted area-days of the eight event types, one row per country and year:

| Column | Content |
|---|---|
| `country_code` | Country, on the shared country map |
| `year` | Calendar year, 1980–2025 |
| `severity_area_days` | `severity_area_days` of `hazard_country_year`, summed over the event types |

The sum is meant to put all hazards together, so a weather situation that is extreme for several types counts once for each. A storm, for example, can be a joint extreme for Storm, Flood and Mass movement (wet, landslide) on the same days, as these types share their rain indicators, and heat, drought and wildfire share the maximum temperature.

Every cell is measured against its own 1950–1979 climate, so the value expected in a year of that climate is the same everywhere. A joint extreme is a day beyond the 95th percentile, so each type is expected to have 5% of 365.25 days, about 18.3 extreme area-days, and, as the severity of an extreme cell-day averages 1 + 1 / ln 10 ≈ 1.43 under the fitted distributions, about 26.2 severity-weighted area-days. Avalanche is the exception, as it counts only where and when there is snow. In a baseline year, a country's total is therefore expected to be about 183 for the seven other types, plus its avalanche share.
