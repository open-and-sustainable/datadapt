---
title: Processed damage data
layout: default
---

# Processed damage data

The processed table `damage_country_event_year` (in `DatAdapt-database/processed/DatAdapt.duckdb`) sums the losses of the [raw EM-DAT records](../raw/damage.html) by country, disaster type and year, with every event assigned to a present-day country on the [shared country map](../index.html#countries), and has a row for every country, disaster type and year, with losses of 0 where EM-DAT has no record. It is made by `transform_data("damage")` (in `transform_data.sh`) in three steps.

## Step 1: each event in a present-day country

EM-DAT's own code is kept as `ISO_EMDAT`, and `ISO` takes the country the event is assigned to (`locate_damage_events` in `src/CountryMapping.jl`):

- **Former states.** Events coded to a state that no longer exists, such as Czechoslovakia or Yugoslavia, take the successor state they occurred in. Each one was reviewed by hand, reading the successor from the event's `Location` or its GADM units; the result is in `country_mappings/damage_former_states.csv`.
- **Contested areas.** Events whose GADM units all lie in Kosovo (`XKO`) or Western Sahara (`ESH`) are assigned to that area. Events that cover a contested area together with the country that administers it keep EM-DAT's code, since their losses cannot be split.
- **Territories merged into a country.** Events in territories that another country's World Bank series include take that country's code: Réunion, Martinique, Guadeloupe, French Guiana and Mayotte become France (`FRA`), the Canary Islands Spain (`ESP`) and the Azores Portugal (`PRT`).
- **All other events** keep EM-DAT's code.

Events that cannot be located are left out: a former state with no usable location, or an event spread over two successor states or several contested areas, whose losses cannot be split.

## Step 2: sums by country, disaster type and year

The located records are grouped by country, disaster type and start year (`src/DataTransform/damage_country_event_year.prql`). A disaster type's losses in a year are the sums over its records; a sum is 0 where no record of the group reports that loss.

The disaster types are the [hazard event types](../raw/hazard.html#table-hazard). EM-DAT's subtypes split two of its types as hazard does: Extreme temperature into `Extreme temperature (heat)` (Heat wave) and `Extreme temperature (cold)` (Cold wave, Severe winter conditions), and Mass movement (wet) into `Mass movement (wet, avalanche)` (Avalanche (wet)) and `Mass movement (wet, landslide)` (Landslide (wet), Mudslide, Rockfall (wet), Sudden Subsidence (wet)). The other types are EM-DAT's. Glacial lake outburst flood has no hazard counterpart and stays a type of its own.

The table then has a row for every country of the map, each of the nine disaster types and every year from 1980 to 2025 (`balance_damage` in `src/DatAdapt.jl`): 94,790 rows in 241 countries, 7,082 of them with records. Where EM-DAT has no record, `record_count` and the losses are 0 and `iso_emdat` is empty. A country that came into being after 1980 has these rows only from that year, since before it the country did not exist (`COUNTRY_START_YEAR` in `src/CountryMapping.jl`):

- 1986: Aruba, Micronesia and the Marshall Islands;
- 1991: the fifteen successors of the Soviet Union, Slovenia, Croatia and North Macedonia;
- 1992: Bosnia and Herzegovina;
- 1993: Czechia, Slovakia and Eritrea;
- 1994: Palau;
- 2002: Timor-Leste;
- 2006: Serbia and Montenegro;
- 2007: Saint-Barthélemy and Saint-Martin;
- 2008: Kosovo;
- 2010: Curaçao, Sint Maarten, and Bonaire, Sint Eustatius and Saba;
- 2011: South Sudan.

Before that year a country has only the rows of the events assigned to it in step 1: 38 rows, such as the Soviet Union's events in Russia and EM-DAT's records for South Sudan in 2008–2010. Germany and Yemen have rows from 1980, since every event of the two states that united in each is assigned to it.

| Column | Content |
|---|---|
| `country_code` | Country, on the shared country map |
| `event_type` | Hazard event type, from EM-DAT's disaster type and subtype (see above) |
| `year` | Year the disasters started |
| `iso_emdat` | The EM-DAT codes of the group's records, separated by `;` |
| `record_count` | Number of EM-DAT records in the group, 0 where there are none |
| `total_deaths` | Sum of `Total Deaths` |
| `total_injured` | Sum of `No. Injured` |
| `total_affected` | Sum of `No. Affected` |
| `total_homeless` | Sum of `No. Homeless` |
| `total_damage` | Economic damage: sum of `Total Damage ('000 US$)`, converted in step 3 |
| `vsl` | Value of one death in the country and year (step 3) |
| `deaths_value` | `total_deaths` × `vsl` |
| `injuries_value` | `total_injured` × 0.047 × `vsl` |
| `total_damage_monetized` | `total_damage` + `deaths_value` + `injuries_value` |
| `total_damage_ppp`, `vsl_ppp`, `deaths_value_ppp`, `injuries_value_ppp`, `total_damage_monetized_ppp` | The same five values in constant 2021 international $ (step 3) |

The money columns, `total_damage` to `total_damage_monetized`, are in constant 2021 US dollars, and those ending in `_ppp` in constant 2021 international dollars at purchasing power parity (step 3).

## Step 3: money values

The money values are put in constant 2021 US dollars as the World Bank puts its GDP, and deaths and injuries are valued in money and added to the economic damage, for a total that also covers the many events whose economic damage EM-DAT does not record (`value_damage` in `src/DatAdapt.jl`). This is the one step where damage draws on other data: the UN's population and life tables, and the World Bank's GDP and GNI per capita and the Penn World Table's GDP from the [raw exposure data](../raw/exposure.html).

- **Economic damage.** EM-DAT records damage in thousands of US dollars of the year of the event. `total_damage` is the sum times 1,000 and the World Bank's conversion of the country and year to constant US$: its GDP in constant 2015 US$ over its GDP in current US$ (`NY.GDP.MKTP.KD` / `NY.GDP.MKTP.CD`), the conversion the World Bank's own constant-price GDP implies, times the change in US prices from 2015 to 2021 (1.132), as for [exposure](exposure.html#step-3-money-values-in-constant-2021-us), so it is in constant 2021 US$. EM-DAT's own inflation adjustment (`Total Damage, Adjusted ('000 US$)`, with the US consumer price index) is not used.
- **PPP.** Every money value is also given in constant 2021 international dollars, at purchasing power parity, in the columns ending in `_ppp`. EM-DAT's damage and the GNI per capita in current US$ are multiplied by the country's real GDP at constant 2021 national prices over its GDP at current prices and exchange rates, both from the Penn World Table, in the same year (`rgdpna` / (`cgdpo` × `pl_gdpo`)), as for [exposure](exposure.html#step-4-money-values-in-constant-2021-ppp-dollars). The World Bank's own PPP series start in 1990.

- **A death** is valued at the life years it costs. For every age, the life expectancy e at that age in the country and year ([UN life tables](../raw/damage.html#population-and-life-expectancy-by-age)) is turned into its present value at a 3% discount rate, (1 − 1.03<sup>−e</sup>) / 0.03 years, and the values are averaged with the population of each age as weights, so a victim is taken to be of the population's age. Each of these years is worth the country's GNI per capita (Atlas method) of the same year, converted to constant 2021 US$ as the economic damage is. The result is the value of a statistical life, `vsl`.
- **An injury** is valued at 4.7% of `vsl`, the value of a moderate injury (MAIS 2) in the US Department of Transportation's *Departmental Guidance: Treatment of the Value of Preventing Fatalities and Injuries in Preparing Economic Analyses* (March 2021), Table 2. That table derives each injury's value from the quality-adjusted life years it costs relative to a death, so the share holds whatever the value of a death. EM-DAT does not record how severe injuries are, and counts as injured anyone who needs immediate medical assistance.
- **The homeless and the affected are not valued.** The loss of a home is part of the economic damage, and the number affected says more about exposure than about losses.

Where the inputs are missing:

- **No World Bank conversion.** `total_damage`, and with it `total_damage_monetized`, is empty where the World Bank does not have the country's GDP in both constant and current US$ for the year: 15,544 of the 94,790 rows. Of the 7,082 rows with records, 248 are empty, in 44 countries. Among them are Taiwan and North Korea in every year, Afghanistan, Yemen and South Sudan in many years, Djibouti to 2010, Syria from 2023, Cuba from 2021, and the 1980s for Mozambique, Vietnam, Poland and the Soviet Union's successors. Most of the other empty rows are of the 25 countries and territories with no conversion in any year, such as Western Sahara, Gibraltar, Montserrat and uninhabited islands such as Bouvet Island.
- **No GNI per capita or no life table.** A country and year without a converted GNI per capita (the World Bank has no GNI per capita, or no GDP to convert it with) or without a life table takes the average of its land neighbours on the [country map](../index.html#countries) that have one in that year. An island, or a country none of whose neighbours has one, takes the value of the nearest country that has one. Two countries are land neighbours where their outlines, simplified to about 500 m, come within about 1 km of each other, and distances are measured between outlines, across the antimeridian where shorter. The outlines are GADM's, from the GeoPackage the hazard data use (`country_mappings/source_maps/gadm_4.1/`), so this step needs it too. This fills the GNI per capita of 18,399 of the 94,790 rows. Of the 7,082 rows with records it fills 240, 140 of them with deaths or injuries, mostly in years the World Bank has no figure for, such as the 1980s for Vietnam, Mozambique and the Soviet Union's successors, 1983–2007 for Nigeria, and recent years for Afghanistan, Yemen, South Sudan, Syria and Cuba. The life tables cover every country with deaths or injuries; the UN codes Kosovo `XKX`, which is matched to `XKO`.
- **No PPP conversion.** The `_ppp` columns are empty where PWT has no conversion: 25,061 of the 94,790 rows. Of the 7,082 rows with records, 810 are empty: the 400 of 2024 and 2025, which PWT 11.0 does not reach, and 410 in 41 countries PWT does not cover in those years, such as Afghanistan, Cuba, North Korea, Papua New Guinea, Puerto Rico, the Pacific islands and the Soviet Union's successors before 1990. The other way round, 118 rows with records have their damage in PPP but not in constant US$, such as Taiwan's, which PWT covers and the World Bank does not. In PPP, neighbours fill the GNI per capita of 501 rows with records, 293 of them with deaths or injuries. In 2024 and 2025 no country has one, so `vsl_ppp` is empty.
- **Taiwan and North Korea** have no GNI per capita in the World Bank's data, and their neighbours' incomes are far from theirs, so their money columns are empty.
- **No economic damage.** Economic damage that EM-DAT does not record counts as 0, so the total of such a row is the value of its deaths and injuries alone.

## Data limitations and assumptions

- **A 0 is no recorded disaster.** EM-DAT records only disasters that meet its [entry criteria](../raw/damage.html#source-data), such as 10 or more deaths or 100 or more people affected, so a row with no record means no such disaster was recorded, not that there was no loss.

- **The value of a death is a lower bound.** Valuing a life year at GNI per capita counts what a death costs in income, about 20 to 25 times GNI per capita. Estimates of what people are willing to pay to reduce their risk of death are far higher: the US Department of Transportation's value of a statistical life is $9.1 million for 2012, about 173 times the US GNI per capita of that year, against 22.5 times, about $1.4 million in 2021 dollars, here.
- **Totals are underestimates where economic damage is not recorded.** Of the 5,159 rows with deaths or injuries, 2,980 (4,358 events) have no economic damage in EM-DAT, and their total is the value of their deaths and injuries alone.
- **Victims are of the population's age.** EM-DAT does not record the ages of the dead, so the life years lost are the population's average.
- **Injuries are all moderate.** EM-DAT does not record how severe injuries are.
- **Neighbours stand in for missing incomes.** A neighbour's income can be far from the country's own. Cuba, for example, an island whose last World Bank figure is $8,978 for 2019 (in 2021 dollars), takes for 2020–2025 the GNI per capita of Haiti, its nearest country, $938 to $1,566.
- **One conversion for all money values.** In each of the two bases, damage and GNI per capita are converted with the country's GDP prices, not with prices of their own.
- **Two bases.** Both are in 2021 prices, but the US$ values use the World Bank's conversion and 2015 exchange rates, and the PPP values PWT's, so they differ by more than price levels wherever the two sources' prices and exchange rates differ (see [exposure](exposure.html#data-limitations-and-assumptions)).
