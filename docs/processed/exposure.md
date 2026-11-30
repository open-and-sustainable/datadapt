---
title: Processed exposure data
layout: default
---

# Processed exposure data

The processed table `exposure_country_year` (in `DatAdapt-database/processed/DatAdapt.duckdb`) holds the [World Bank indicators](../raw/exposure.html) and the [capital stock of the Penn World Table](../raw/exposure.html#table-capital_stock) as one row per country and year, on the [shared country map](../index.html#countries), with the money value of the capital stock and of the population. Its money values are in constant 2021 US dollars and, in the columns ending in `_ppp`, in constant 2021 international dollars at purchasing power parity (PPP). It is made by `transform_data("exposure")` (in `transform_data.sh`) in five steps.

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
| `gdp` | GDP, constant 2021 US$ (`NY.GDP.MKTP.KD`, in 2021 dollars in step 3) |
| `gdp_growth_annual_percent` | GDP growth, annual % (`NY.GDP.MKTP.KD.ZG`) |
| `gni_per_capita` | GNI per capita, Atlas method, constant 2021 US$ (`NY.GNP.PCAP.CD`, converted in step 3) |
| `capital_stock` | Capital stock, constant 2021 US$ (step 3) |
| `structures` | Capital stock in residential and non-residential structures, constant 2021 US$ (step 3) |
| `population_value` | Value of the population, constant 2021 US$ (step 5) |
| `exposure_value` | `capital_stock` + `population_value`, constant 2021 US$ (step 5) |
| `gdp_ppp` | GDP, constant 2021 international $ (step 4) |
| `gni_per_capita_ppp` | GNI per capita, Atlas method, constant 2021 international $ (step 4) |
| `capital_stock_ppp` | Capital stock, constant 2021 international $ (step 4) |
| `structures_ppp` | Capital stock in structures, constant 2021 international $ (step 4) |
| `population_value_ppp` | Value of the population, constant 2021 international $ (step 5) |
| `exposure_value_ppp` | `capital_stock_ppp` + `population_value_ppp`, constant 2021 international $ (step 5) |

## Step 3: money values in constant 2021 US$

The money values are put in constant US dollars as the World Bank puts its GDP, in its 2015 dollars, and then in 2021 dollars, the Penn World Table's reference year, with the change in US prices from 2015 to 2021: the US GDP in current over constant 2015 US$ of 2021, a factor of 1.132 (`usd_rebase`, `transform_data` and `capital_stock_country_year` in `src/DatAdapt.jl`):

- `gdp` is the World Bank's GDP in constant 2015 US$ times that factor.
- `gni_per_capita` is the World Bank's GNI per capita (Atlas method, current US$) times the country's GDP in constant 2015 US$ over its GDP in current US$ of the year (`NY.GDP.MKTP.KD` / `NY.GDP.MKTP.CD`), the conversion the World Bank's own constant-price GDP implies, and that factor. It is empty where either GDP is missing.
- `capital_stock` is PWT's capital stock over its GDP, both at current prices and converted at the same exchange rate (`cn` × `pl_n` and `cgdpo` × `pl_gdpo`), times `gdp`. The exchange rate cancels out of the ratio, so `capital_stock` / `gdp` is PWT's own ratio of capital to GDP, and the stock is in the World Bank's prices and currency. PWT's own dollar figures, which [stay in the raw table](../raw/exposure.html#table-capital_stock), are converted at PWT's exchange rate. At current prices they differ from the World Bank-based ones by more than 10% in 1,652 of the 7,314 country-years that have both, mostly in the 1980s and 1990s, where official and market exchange rates diverged: in PWT's own dollars, Iraq's stock in 1992 is 79 times its World Bank GDP, against 4.4 times here.
- `structures` is the part of `capital_stock` in residential and non-residential structures, that is buildings and infrastructure: `capital_stock` times the share of `Nc_Struc` in the current-cost net stocks of the four assets PWT distinguishes (structures, machinery and equipment, transport equipment and other assets), at national prices.

The capital stock joins the World Bank's indicators on the country and year, in 7,339 country-years. It is empty where the World Bank has no GDP in constant 2015 US$, in 342 country-years PWT has a capital stock for: Taiwan, Anguilla, Montserrat and the British Virgin Islands in every year, Djibouti to 2012, the Turks and Caicos Islands to 2006, the Cayman Islands to 2005, and the years before the World Bank's series start for some countries, mostly in the 1980s and early 1990s, such as Palestine, Poland, Romania, Lebanon and Montenegro. Taiwan, Anguilla and Montserrat, which the World Bank has no series for, have no rows. It is also empty where PWT has no value: for every country in 2024 and 2025, before 1990 for the successors of the Soviet Union, Yugoslavia and Czechoslovakia, and in every year for 40 countries of the map, among them Afghanistan, Cuba, North Korea, Somalia, South Sudan, Guyana, Papua New Guinea, Puerto Rico and most Pacific islands. Step 5 fills these gaps from neighbouring countries.

## Step 4: money values in constant 2021 PPP dollars

The money values are also given in constant 2021 international dollars, at purchasing power parity, in the columns ending in `_ppp` (`ppp_factors` in `src/DatAdapt.jl`). The World Bank's PPP series start in 1990, so the conversion comes from the Penn World Table, whose PPPs have the same 2021 base and cover the 1980s. A value in current US$ is multiplied by the country's real GDP at constant 2021 national prices over its GDP at current prices and exchange rates, both from PWT, in the same year (`rgdpna` / (`cgdpo` × `pl_gdpo`)):

- `gdp_ppp` and `gni_per_capita_ppp` are the World Bank's GDP and GNI per capita (Atlas method) in current US$ (`NY.GDP.MKTP.CD` and `NY.GNP.PCAP.CD`) times that factor.
- `capital_stock_ppp` and `structures_ppp` are PWT's ratios of step 3 times `gdp_ppp`.

`gdp_ppp` is in 7,483 country-years of 181 countries, from 1980 (142 countries) to 2023. The PPP values are empty where PWT has no conversion: in 2024 and 2025, before 1990 for the successors of the Soviet Union, Yugoslavia and Czechoslovakia, and in every year for the countries PWT does not cover (step 3); step 5 fills the capital stock's gaps. The World Bank's own GNI per capita at PPP, in current international dollars (`NY.GNP.PCAP.PP.CD`), stays in the [raw table](../raw/exposure.html#table-exposure). In 2021, the year whose prices both use, `gni_per_capita_ppp` is within −16% and +6% of it in 80% of the 178 countries that have both (median −4%).

## Step 5: the value of the capital stock and the population

The money value of what is exposed is given in two parts, the capital stock and the population, and in total, in both bases (`fill_per_capita`, `vsl_of` and `transform_data` in `src/DatAdapt.jl`):

- **Capital stock where there is none.** A country and year without a capital stock takes the average capital stock per person of its land neighbours that have one in that year, times its own population. An island, or a country none of whose neighbours has one, takes the capital stock per person of the nearest country that has one. Neighbours are found on the [country map](../index.html#countries) as for the [value of a death](damage.html#step-3-money-values) in the damage table. The value per person is averaged, not the total, because a total grows with the size of a country: Liechtenstein takes the capital stock per person of Switzerland and Austria, not their capital stock. `structures` is filled the same way. This fills 2,155 country-years in constant US$ and 2,141 in PPP: every year to 2023 of 40 countries and territories without a capital stock, such as Afghanistan, Cuba, Somalia, South Sudan, Puerto Rico and Kosovo; 1980 to at least 1989 for the successors of the Soviet Union, Yugoslavia and Czechoslovakia and for Poland; and the years before a country's series start, such as the 1980s for Romania and Lebanon, Djibouti to 2012 and the Cayman Islands to 2005. North Korea is not filled, as in damage, and Taiwan has no rows. In 2024 and 2025 no country has a capital stock, so it stays empty.
- **The value of the population.** `population_value` is the population (`population_total`) times the damage table's value of a statistical life, `vsl`, of the country and year: the value of the population if every person died. That is the life years left to the population, discounted at 3%, each worth the GNI per capita of the year. As in damage, a country and year without a GNI per capita or a life table takes its neighbours'; the GNI per capita is borrowed in 1,467 country-years of 84 countries in constant US$, and in 2,239 in PPP. North Korea is not valued, as in damage. `population_value` is in 9,926 country-years, and `population_value_ppp` in 9,494, as no country has a PPP conversion in 2024 and 2025.
- **The total.** `exposure_value` is `capital_stock` + `population_value`, so it is empty where either is: in 2024 and 2025, for North Korea, and for Palestine in 1980–1989, which has no population then. It is in 9,494 country-years in each base.

In 2021, the population's value is 6.7 times the capital stock in the median country (6.6 in PPP): for example 4.2 times in Japan, 4.8 in Germany, 8.0 in India and 8.8 in Brazil. Over the 217 countries, it is $2,142 trillion against $358 trillion of capital, in constant 2021 US$.

## Data limitations and assumptions

- **The capital stock is estimated, not observed.** PWT builds it from each country's past investment in each asset, less depreciation.
- **It ends in 2023.** PWT 11.0 has no later year, so the capital stock, the total exposure value and all the PPP values are empty in 2024 and 2025.
- **One conversion for all money values.** In each of the two bases, GNI per capita and the capital stock are converted with the country's GDP prices, not with prices of their own.
- **2015 exchange rates.** The World Bank's constant 2015 US$ convert each country's GDP at constant national prices with its 2015 exchange rate, so differences between countries reflect that year's exchange rates. Turning them into 2021 dollars with US prices keeps those exchange rates. Rebasing each country to its own 2021 prices and exchange rate instead would leave Cuba, Yemen, South Sudan, Eritrea, Liechtenstein and New Caledonia, which have no World Bank GDP for 2021, without values.
- **Two bases, one reference year.** The US$ and PPP values are both in 2021 prices, so they agree for the United States in 2021, and nearly in other years, and elsewhere differ by the country's price level relative to the United States.
- **The PPP conversion is PWT's.** It applies PWT's prices and exchange rates to the World Bank's current-dollar values, so where the two sources differ, the two bases can disagree beyond price levels. Nigeria's GDP in 1980, for example, is $182 billion in constant 2021 US$ but $80 billion in constant 2021 PPP dollars. In 2021, `gni_per_capita_ppp` is more than 25% off the World Bank's own in 12 countries, among them Luxembourg, Singapore, Macao, Bermuda, Angola and Lebanon.
- **The ratio to GDP is PWT's, and in places very high.** The stock is more than 8 times the GDP in Tajikistan and Ukraine from 1994, Nigeria in 1982–2001, Zambia in 1987–1997, Venezuela from 2017 (up to 38 times) and, in fewer years, a dozen other countries. These are PWT's estimates, kept as they are.
- **Neighbours stand in for a missing capital stock.** Their capital per person can be far from the country's own, so where a country's own series starts later, its value can jump in that year. Poland takes Germany's capital per person in the 1980s, $115,000 in 1989 against its own $14,800 in 1990, in constant 2021 US$; Russia goes from $87,200 to $27,100, and Kazakhstan, which takes China's, from $2,260 to $19,700. Most of these jumps are in 1990, in the planned economies of the Soviet Union and of central and eastern Europe. Their neighbours with a capital stock in the 1980s were the market economies of the West, or China, so their capital per person was unlike theirs, a case specific to that period.
- **The value of the population is a lower bound.** It values each person as a death in the damage table, at the income of the life years left, which is far below what people are willing to pay to reduce their risk of death ([damage](damage.html#data-limitations-and-assumptions)). The income is GNI per capita, so the value per person grows with income, as the capital stock does.
