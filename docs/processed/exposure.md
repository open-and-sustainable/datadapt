---
title: Processed exposure data
layout: default
---

# Processed exposure data

The processed table `exposure_country_year` (in `DatAdapt-database/processed/DatAdapt.duckdb`) holds the [World Bank indicators](../raw/exposure.html) and the [capital stock of the Penn World Table](../raw/exposure.html#table-capital_stock) as one row per country and year, on the [shared country map](../index.html#countries). Its money values are in constant 2015 US dollars, except the GNI per capita at purchasing power parity. It is made by `transform_data("exposure")` (in `transform_data.sh`) in three steps.

## Step 1: economies only, on the shared codes

The World Bank's aggregates are left out: its regions, income groups, lending groups and the world, as listed in `country_mappings/exposure_world_bank_aggregates.csv` (from the World Bank's own country list), together with the rows that have no country code. Kosovo's World Bank code `XKX` becomes `XKO`, the code used for damage and hazard (`locate_exposure` in `src/CountryMapping.jl`). The Penn World Table's codes are already the map's.

## Step 2: one column per indicator

The long raw table is turned into one row per country and year, with one column per indicator (`src/DataTransform/exposure_country_year.prql`). A value is empty where the World Bank has none.

| Column | Content |
|---|---|
| `country_code` | Country, on the shared country map |
| `year` | Year, 1980–2025 |
| `population_total` | Population, total (`SP.POP.TOTL`) |
| `surface_area_sq_km` | Surface area, km² (`AG.SRF.TOTL.K2`) |
| `population_density` | Population density, people per km² of land area (`EN.POP.DNST`) |
| `gdp` | GDP, constant 2015 US$ (`NY.GDP.MKTP.KD`) |
| `gdp_growth_annual_percent` | GDP growth, annual % (`NY.GDP.MKTP.KD.ZG`) |
| `gni_per_capita` | GNI per capita, Atlas method, constant 2015 US$ (`NY.GNP.PCAP.CD`, converted in step 3) |
| `gni_per_capita_ppp_usd` | GNI per capita, PPP, current international $ (`NY.GNP.PCAP.PP.CD`) |
| `capital_stock` | Capital stock, constant 2015 US$ (step 3) |
| `structures` | Capital stock in residential and non-residential structures, constant 2015 US$ (step 3) |

## Step 3: money values in constant 2015 US$

The money values are put in constant 2015 US dollars as the World Bank puts its GDP (`transform_data` and `capital_stock_country_year` in `src/DatAdapt.jl`):

- `gdp` is the World Bank's GDP in constant 2015 US$, as published.
- `gni_per_capita` is the World Bank's GNI per capita (Atlas method, current US$) times the country's GDP in constant 2015 US$ over its GDP in current US$ of the year (`NY.GDP.MKTP.KD` / `NY.GDP.MKTP.CD`), the conversion the World Bank's own constant-price GDP implies. It is empty where either GDP is missing.
- `capital_stock` is PWT's capital stock over its GDP, both at current prices and converted at the same exchange rate (`cn` × `pl_n` and `cgdpo` × `pl_gdpo`), times `gdp`. The exchange rate cancels out of the ratio, so `capital_stock` / `gdp` is PWT's own ratio of capital to GDP, and the stock is in the World Bank's prices and currency. PWT's own dollar figures, which [stay in the raw table](../raw/exposure.html#table-capital_stock), are converted at PWT's exchange rate. At current prices they differ from the World Bank-based ones by more than 10% in 1,652 of the 7,314 country-years that have both, mostly in the 1980s and 1990s, where official and market exchange rates diverged: in PWT's own dollars, Iraq's stock in 1992 is 79 times its World Bank GDP, against 4.4 times here.
- `structures` is the part of `capital_stock` in residential and non-residential structures, that is buildings and infrastructure: `capital_stock` times the share of `Nc_Struc` in the current-cost net stocks of the four assets PWT distinguishes (structures, machinery and equipment, transport equipment and other assets), at national prices.

The capital stock joins the World Bank's indicators on the country and year, in 7,339 country-years. It is empty where the World Bank has no GDP in constant 2015 US$, in 342 country-years PWT has a capital stock for: Taiwan, Anguilla, Montserrat and the British Virgin Islands in every year, Djibouti to 2012, the Turks and Caicos Islands to 2006, the Cayman Islands to 2005, and the years before the World Bank's series start for some countries, mostly in the 1980s and early 1990s, such as Palestine, Poland, Romania, Lebanon and Montenegro. Taiwan, Anguilla and Montserrat, which the World Bank has no series for, have no rows. It is also empty where PWT has no value: for every country in 2024 and 2025, before 1990 for the successors of the Soviet Union, Yugoslavia and Czechoslovakia, and in every year for 40 countries of the map, among them Afghanistan, Cuba, North Korea, Somalia, South Sudan, Guyana, Papua New Guinea, Puerto Rico and most Pacific islands. Nothing is filled in.

## Data limitations and assumptions

- **The capital stock is estimated, not observed.** PWT builds it from each country's past investment in each asset, less depreciation.
- **It ends in 2023.** PWT 11.0 has no later year, so 2024 and 2025 are empty.
- **One conversion for all money values.** GNI per capita and the capital stock are converted with the country's GDP prices in US dollars, the ratio of its GDP in constant to current US$, not with prices of their own.
- **2015 exchange rates.** The World Bank's constant 2015 US$ convert each country's GDP at constant national prices with its 2015 exchange rate, so differences between countries reflect that year's exchange rates.
- **GNI per capita at PPP is in current international dollars.** It is the one money value not in constant 2015 US$, as the World Bank publishes it.
- **The ratio to GDP is PWT's, and in places very high.** The stock is more than 8 times the GDP in Tajikistan and Ukraine from 1994, Nigeria in 1982–2001, Zambia in 1987–1997, Venezuela from 2017 (up to 38 times) and, in fewer years, a dozen other countries. These are PWT's estimates, kept as they are.
