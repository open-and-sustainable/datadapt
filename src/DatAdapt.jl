module DatAdapt

using DataFrames
import Dates
import DuckDB
using DuckDB: DBInterface

# Time period covered by the database; actual table coverage is
# recorded in each database's metadata table
const START_YEAR = 1980
const END_YEAR = 2025
# The hazard grids also cover the baseline 1950-1979, which the national
# values are measured against (docs/raw/hazard.md, Step 1)
const BASELINE_START_YEAR = 1950

# Define the database paths as constants
const DB_PATH_RAW = "DatAdapt-database/raw/DatAdapt.duckdb"
const DB_PATH_PROCESSED = "DatAdapt-database/processed/DatAdapt.duckdb"
# The raw EM-DAT records live in their own local file, which the dataset
# repository ignores: EM-DAT's licence does not allow redistributing them
const DB_PATH_DAMAGE = "DatAdapt-database/raw/DatAdapt_damage.duckdb"

# Include and use the renamed modules
include("CDSAPI.jl")
include("DatabaseAccess.jl")
include("ExposureDataFetch.jl")
include("DamageDataFetch.jl")
include("HazardDataFetch.jl")
include("HazardTransform.jl")
include("CountryMapping.jl")

using .CDSAPI: logmsg
using .DatabaseAccess
using .ExposureDataFetch
using .DamageDataFetch
using .HazardDataFetch

# Citations of the three sources for the metadata tables, as in "Data
# sources" on the documentation website; the metadata column `updated`
# gives the date of access
const EXPOSURE_SOURCE = "The World Bank: World Development Indicators, " *
    "https://datatopics.worldbank.org/world-development-indicators/, " *
    "licensed under CC BY 4.0; original sources of each indicator in " *
    "https://open-and-sustainable.github.io/datadapt/raw/exposure.html"
const CAPITAL_STOCK_SOURCE = "Groningen Growth and Development Centre (2025): " *
    "Penn World Table version 11.0. DataverseNL. https://doi.org/10.34894/FABVLR, " *
    "licensed under CC BY 4.0; Feenstra, R. C., Inklaar, R., & Timmer, M. P. " *
    "(2015). The Next Generation of the Penn World Table. American Economic " *
    "Review, 105(10), 3150-3182. https://doi.org/10.1257/aer.20130954"
const DAMAGE_SOURCE = "Emergency Events Database (EM-DAT), UCLouvain / CRED, " *
    "Brussels, Belgium, https://www.emdat.be/; Delforge, D., Wathelet, V., " *
    "Below, R., Lanfredi Sofia, C., Tonnelier, M., van Loenhout, J. A. F., & " *
    "Speybroeck, N. (2025). EM-DAT: The Emergency Events Database. " *
    "International Journal of Disaster Risk Reduction, 124, 105509. " *
    "https://doi.org/10.1016/j.ijdrr.2025.105509"
# The Copernicus notice names the year the data are generated in
hazard_source(year::Int = Dates.year(Dates.today())) =
    "Copernicus Climate Change Service, Climate Data Store (2024): ERA5 " *
    "post-processed daily statistics on single levels from 1940 to present. " *
    "Copernicus Climate Change Service (C3S) Climate Data Store (CDS). " *
    "https://doi.org/10.24381/cds.4991cf48, licensed under CC BY 4.0; " *
    "national values by src/HazardTransform.jl " *
    "(https://open-and-sustainable.github.io/datadapt/raw/hazard.html). " *
    "Generated using Copernicus Climate Change Service information $year. " *
    "Neither the European Commission nor ECMWF is responsible for any use " *
    "that may be made of the Copernicus information or data it contains."

function fetch_exposure_data()
    E_data = ExposureDataFetch.fetch_exposure_data(START_YEAR, END_YEAR)
    DatabaseAccess.with_connection(DB_PATH_RAW) do con
        DatabaseAccess.write_duckdb_table!(E_data, con, "exposure")
        DatabaseAccess.update_metadata!(con, "exposure", START_YEAR, END_YEAR,
            EXPOSURE_SOURCE)
    end
end

# Capital stock by country, from the Penn World Table, for exposure. Pass `dir`
# to keep the downloaded files between runs.
function fetch_capital_stock_data(; dir::String = mktempdir())
    capital = ExposureDataFetch.fetch_capital_stock_data(START_YEAR, END_YEAR; dir = dir)
    DatabaseAccess.with_connection(DB_PATH_RAW) do con
        DatabaseAccess.write_duckdb_table!(capital, con, "capital_stock")
        DatabaseAccess.update_metadata!(con, "capital_stock", extrema(capital.year)...,
            CAPITAL_STOCK_SOURCE)
    end
    logmsg("Wrote $(nrow(capital)) rows to table capital_stock in $DB_PATH_RAW.")
end

function fetch_damage_data()
    D_data = DamageDataFetch.fetch_damage_data(START_YEAR, END_YEAR)
    DatabaseAccess.with_connection(DB_PATH_DAMAGE) do con
        DatabaseAccess.write_duckdb_table!(D_data, con, "damage")
        DatabaseAccess.update_metadata!(con, "damage", START_YEAR, END_YEAR,
            DAMAGE_SOURCE)
    end
end

const WPP_SOURCE = "United Nations, Department of Economic and Social Affairs, " *
    "Population Division (2024). World Population Prospects 2024, Online " *
    "Edition. https://population.un.org/wpp/, licensed under CC BY 3.0 IGO; " *
    "estimates to 2023, medium-variant projections from 2024"

# Population and life expectancy by single age, for the life years lost to
# disaster deaths in the damage domain. The UN files are large (about 530
# MB); pass `dir` to keep them between runs.
function fetch_life_table_data(; dir::String = mktempdir())
    population, life_expectancy =
        DamageDataFetch.fetch_life_table_data(START_YEAR, END_YEAR; dir = dir)
    DatabaseAccess.with_connection(DB_PATH_RAW) do con
        DatabaseAccess.write_duckdb_table!(population, con, "population_by_age")
        DatabaseAccess.update_metadata!(con, "population_by_age", START_YEAR, END_YEAR,
            WPP_SOURCE)
        DatabaseAccess.write_duckdb_table!(life_expectancy, con, "life_expectancy_by_age")
        DatabaseAccess.update_metadata!(con, "life_expectancy_by_age", START_YEAR, END_YEAR,
            WPP_SOURCE)
    end
end

# Hazard comes in two steps. The fetch only downloads the ERA5 grids, for the
# baseline 1950-1979 and the main period alike, since the national values are
# computed from the grids cell by cell; compute_hazard_national then writes
# those values to the raw database.
function fetch_hazard_data()
    HazardDataFetch.fetch_hazard_data(BASELINE_START_YEAR, END_YEAR)
end

"""
    compute_hazard_national() -> nothing

Combine the checkpoints of every latitude band into the national annual
hazard values (`HazardTransform.hazard_country_year`) and write them to the
table `hazard` of the raw database, from which `transform_data("hazard")`
makes the processed table. The bands are computed first by
`HazardTransform.run_bands`, in several processes: run
compute_hazard_national.sh, which does both. Errors, writing nothing, if any
band is not done.
"""
function compute_hazard_national()
    national = HazardTransform.hazard_country_year()
    DatabaseAccess.with_connection(DB_PATH_RAW) do con
        DatabaseAccess.write_duckdb_table!(national, con, "hazard")
        DatabaseAccess.update_metadata!(con, "hazard", START_YEAR, END_YEAR, hazard_source())
    end
    logmsg("Wrote $(nrow(national)) rows to table hazard in $DB_PATH_RAW.")
    return nothing
end

# Deaths and injuries of the processed damage table are valued in money
# (docs/processed/damage.md). A death is worth the life years the country's
# population had left that year, each valued at the country's GNI per capita of
# the year and discounted at DISCOUNT_RATE; a conservative lower bound for the
# value of a statistical life (VSL).
const DISCOUNT_RATE = 0.03
# An injury is worth INJURY_SHARE of a death: the value of a moderate injury
# (MAIS 2) in US Department of Transportation, Departmental Guidance: Treatment
# of the Value of Preventing Fatalities and Injuries in Preparing Economic
# Analyses (March 2021), Table 2.
const INJURY_SHARE = 0.047
# GNI per capita, Atlas method (current US$), and GDP in current and constant
# 2015 US$, from the raw exposure table
const GNI_PER_CAPITA = "NY.GNP.PCAP.CD"
const GDP_CURRENT = "NY.GDP.MKTP.CD"
const GDP_CONSTANT = "NY.GDP.MKTP.KD"
# The year whose prices and dollars the processed money values are in, the
# Penn World Table's reference year
const BASE_YEAR = 2021
# How the processed tables state their money values, for their metadata
const MONEY_NOTE = "Money values in constant 2021 US\$, converted from current " *
    "US\$ as the World Bank converts its GDP: times the country's GDP in " *
    "constant 2015 US\$ over its GDP in current US\$ of the year " *
    "(NY.GDP.MKTP.KD / NY.GDP.MKTP.CD), and from 2015 to 2021 US dollars " *
    "times the US GDP in current over constant 2015 US\$ of 2021."

"""
    usd_rebase(exposure) -> Float64

The change in US prices from 2015 to BASE_YEAR, which turns constant 2015 US\$
into constant BASE_YEAR US\$: the US GDP in current US\$ over its GDP in
constant 2015 US\$ in BASE_YEAR, from the located exposure table `exposure`.
"""
function usd_rebase(exposure::DataFrame)
    value(indicator) = only(row.value for row in eachrow(exposure)
                            if row.country_code == "USA" && row.year == BASE_YEAR &&
                               row.indicator == indicator && !ismissing(row.value))
    return value(GDP_CURRENT) / value(GDP_CONSTANT)
end

"""
    constant_usd_factors(exposure) -> Dict{Tuple{String, Int}, Float64}

The conversion of current US\$ to constant 2021 US\$ for each country and year
of the located exposure table `exposure` (long format, see
`CountryMapping.locate_exposure`): the World Bank's, its GDP in constant 2015
US\$ over its GDP in current US\$, times `usd_rebase`. Countries and years
without both have none.
"""
function constant_usd_factors(exposure::DataFrame)
    gdp(indicator) = Dict((row.country_code, row.year) => row.value for row in eachrow(exposure)
                          if row.indicator == indicator && !ismissing(row.value))
    current, constant = gdp(GDP_CURRENT), gdp(GDP_CONSTANT)
    rebase = usd_rebase(exposure)
    return Dict(key => constant[key] / value * rebase
                for (key, value) in current if value > 0 && haskey(constant, key))
end

# How the processed tables state their money values in PPP, for their metadata
const PPP_NOTE = "The columns ending in _ppp are in constant 2021 international \$ " *
    "(PPP), converted from current US\$ with the Penn World Table: times the " *
    "country's real GDP at constant 2021 national prices over its GDP at current " *
    "prices and exchange rates of the year (rgdpna / (cgdpo × pl_gdpo))."

"""
    ppp_factors(capital) -> Dict{Tuple{String, Int}, Float64}

The conversion of current US\$ to constant 2021 international \$ (PPP) for each
country and year of the raw table `capital_stock` (PWT 11.0): its real GDP at
constant 2021 national prices, in 2021 US\$ at 2021 PPPs (`rgdpna`), over its
GDP at current prices and exchange rates, its GDP at current PPPs times their
price level (`cgdpo` × `pl_gdpo`). Countries and years without these have none.
PWT's country codes are the country map's.
"""
function ppp_factors(capital::DataFrame)
    return Dict((String(row.countrycode), Int(row.year)) => row.rgdpna / (row.cgdpo * row.pl_gdpo)
                for row in eachrow(capital)
                if !any(ismissing, (row.rgdpna, row.cgdpo, row.pl_gdpo)) &&
                   row.cgdpo * row.pl_gdpo > 0)
end
# The World Bank has no GNI per capita for Taiwan or North Korea, and their
# neighbours' are far from theirs, so their losses are not valued.
const NOT_VALUED = Set(["TWN", "PRK"])

# The present value of T years, one a year from now, at rate r: what a
# death costs in years of income
present_years(T::Real, r::Real) = (1 - (1 + r)^(-T)) / r

"""
    discounted_life_years(rows, r) -> Dict{Tuple{String, Int}, Float64}

The present value of the life years a death costs in each country and year,
at rate `r`: `present_years` of the life expectancy at each age, averaged with
the population of each age as weights, so a victim is taken to be of the
population's age. `rows` holds `code`, `year`, the population `pop` and the
life expectancy `ex` of each age; a country that several rows' codes belong
to (France with its overseas departments) is averaged over all of them.
"""
function discounted_life_years(rows::DataFrame, r::Real)
    totals = Dict{Tuple{String, Int}, Tuple{Float64, Float64}}()
    for row in eachrow(rows)
        key = (String(row.code), Int(row.year))
        weighted, pop = get(totals, key, (0.0, 0.0))
        totals[key] = (weighted + row.pop * present_years(row.ex, r), pop + row.pop)
    end
    return Dict(key => weighted / pop for (key, (weighted, pop)) in totals if pop > 0)
end

"""
    read_life_years() -> Dict{Tuple{String, Int}, Float64}

The discounted life years of a death (`discounted_life_years` at
DISCOUNT_RATE) in each country and year of the raw UN tables
population_by_age and life_expectancy_by_age, under the codes of the country
map.
"""
function read_life_years()
    rows = DatabaseAccess.with_connection(DB_PATH_RAW; readonly = true) do con
        DataFrame(DBInterface.execute(con, """
            SELECT p.ISO3_code AS code, p.Time AS year, p.PopTotal AS pop, l.ex AS ex
            FROM population_by_age p
            JOIN life_expectancy_by_age l USING (ISO3_code, Time, AgeGrpStart)"""))
    end
    un_codes = CountryMapping.life_table_codes(HazardDataFetch.HAZARD_UNITS_PATH)
    on_map = Dict(zip(un_codes.un_code, un_codes.code))
    rows.code = [get(on_map, code, code) for code in rows.code]
    return discounted_life_years(rows, DISCOUNT_RATE)
end

"""
    money_bases(exposure, capital) -> Vector{NamedTuple}

The two bases of the processed money values, each as (`suffix`, `factor`,
`gni`): constant 2021 US\$ (suffix "", `constant_usd_factors` of the located
exposure table `exposure`) and constant 2021 international \$ (suffix "_ppp",
`ppp_factors` of the raw table `capital_stock`), with `gni` the GNI per capita
of each country and year of `exposure` converted with `factor`.
"""
function money_bases(exposure::DataFrame, capital::DataFrame)
    return map((("", constant_usd_factors(exposure)), ("_ppp", ppp_factors(capital)))) do (suffix, factor)
        gni = Dict((row.country_code, row.year) => row.value * factor[(row.country_code, row.year)]
                   for row in eachrow(exposure)
                   if row.indicator == GNI_PER_CAPITA && !ismissing(row.value) &&
                      haskey(factor, (row.country_code, row.year)))
        (suffix = suffix, factor = factor, gni = gni)
    end
end

# Whether the value of a death in a country and year takes neighbouring
# countries' GNI per capita or life table
borrows_vsl(gni::AbstractDict, life_years::AbstractDict, code::AbstractString, year::Integer) =
    !(code in NOT_VALUED) && !(haskey(gni, (code, year)) && haskey(life_years, (code, year)))

"""
    vsl_of(gni, life_years, code, year, neighbours) -> Union{Missing, Float64}

The value of one death in the country and year: its discounted life years
times its GNI per capita, each the average of its land neighbours', or the
nearest country's for an island, where it has none
(`CountryMapping.fill_from_map`). Missing for the countries in NOT_VALUED.
"""
function vsl_of(gni::AbstractDict, life_years::AbstractDict, code::AbstractString,
                year::Integer, neighbours::AbstractDict)
    code in NOT_VALUED && return missing
    return CountryMapping.fill_from_map(life_years, code, year, neighbours) *
           CountryMapping.fill_from_map(gni, code, year, neighbours)
end

# Whether a money value of a country and year is to be filled per person from
# neighbouring countries
borrows_per_capita(total, population, code::AbstractString) =
    ismissing(total) && !ismissing(population) && !(code in NOT_VALUED)

"""
    fill_per_capita(totals, population, country_years, neighbours) -> Vector{Union{Missing, Float64}}

`totals`, a money value of each (country, year) of `country_years`, with its
gaps filled per person: a country and year without a value takes its
population times the average value per person its land neighbours have in that
year, or the nearest country's for an island (`CountryMapping.fill_from_map`),
so a small country does not take the totals of large ones. Missing where the
population is, and for the countries in NOT_VALUED.
"""
function fill_per_capita(totals::AbstractVector, population::AbstractVector,
                         country_years::AbstractVector, neighbours::AbstractDict)
    per_capita = Dict(key => t / p for (t, p, key) in zip(totals, population, country_years)
                      if !ismissing(t) && !ismissing(p) && p > 0)
    return Union{Missing, Float64}[
        borrows_per_capita(t, p, code) ?
            p * CountryMapping.fill_from_map(per_capita, code, year, neighbours) :
            (ismissing(t) ? missing : Float64(t))
        for (t, p, (code, year)) in zip(totals, population, country_years)]
end

"""
    value_damage(damage) -> DataFrame

Put the money values of the processed damage table in constant 2021 US\$,
converted as the World Bank converts its GDP (`constant_usd_factors`), and add
the money value of its deaths and injuries:

- `total_damage`: EM-DAT's damage, in thousands of current US\$, times 1,000
  and the conversion of the country and year; missing where the World Bank has
  no conversion;
- `vsl`: the value of one death in the country and year, its discounted life
  years times its GNI per capita, converted the same way;
- `deaths_value` and `injuries_value`: `total_deaths` × `vsl` and
  `total_injured` × INJURY_SHARE × `vsl`;
- `total_damage_monetized`: `total_damage` + `deaths_value` +
  `injuries_value`;
- the same five columns in constant 2021 international \$ (PPP), ending in
  `_ppp`, converted with the Penn World Table (`ppp_factors`) in place of the
  World Bank.

A country and year with no converted GNI per capita, or no life table, takes
the average of its land neighbours, or the nearest country's for an island
(`CountryMapping.fill_from_map`). The value columns are empty for the
countries in NOT_VALUED.
"""
function value_damage(damage::DataFrame)
    exposure, capital = DatabaseAccess.with_connection(DB_PATH_RAW; readonly = true) do con
        (DataFrame(DBInterface.execute(con, "SELECT * FROM exposure WHERE indicator IN " *
             "('$GNI_PER_CAPITA', '$GDP_CURRENT', '$GDP_CONSTANT')")),
         DataFrame(DBInterface.execute(con, "SELECT * FROM capital_stock")))
    end
    exposure = CountryMapping.locate_exposure(exposure)
    life_years = read_life_years()
    country_years = [(String(row.country_code), Int(row.year)) for row in eachrow(damage)]

    # Constant 2021 US$ (World Bank), then constant 2021 international $ (PWT)
    bases = money_bases(exposure, capital)
    borrowed = [[borrows_vsl(b.gni, life_years, code, year) for (code, year) in country_years]
                for b in bases]
    lacking = unique(first.(country_years[reduce(.|, borrowed)]))
    neighbours = isempty(lacking) ? Dict{String, NamedTuple}() :
        HazardDataFetch.map_neighbours(lacking)

    valued = copy(damage)
    for ((suffix, factor, gni), filled) in zip(bases, borrowed)
        column(name) = name * suffix
        valued[!, column("total_damage")] = Union{Missing, Float64}[d * 1000 * get(factor, key, missing)
            for (d, key) in zip(damage.total_damage, country_years)]
        vsl = [vsl_of(gni, life_years, code, year, neighbours) for (code, year) in country_years]
        valued[!, column("vsl")] = vsl
        valued[!, column("deaths_value")] = valued.total_deaths .* vsl
        valued[!, column("injuries_value")] = valued.total_injured .* INJURY_SHARE .* vsl
        valued[!, column("total_damage_monetized")] = valued[!, column("total_damage")] .+
            valued[!, column("deaths_value")] .+ valued[!, column("injuries_value")]
        logmsg("Valued $(nrow(valued)) rows$(isempty(suffix) ? "" : " in PPP"); " *
               "$(count(ismissing, valued[!, column("total_damage")])) have no conversion " *
               "for their damage; $(count(filled)) rows take neighbouring countries' GNI " *
               "per capita or life table, $(count(ismissing, vsl)) are not valued.")
    end
    return valued
end

"""
    balance_damage(damage, countries) -> DataFrame

Every country in `countries`, every disaster type of `damage` and every year
from 1980, or from the year the country came into being
(`CountryMapping.COUNTRY_START_YEAR`), to 2025: where EM-DAT has no record, a
row with no records and 0 deaths, injured, affected, homeless and damage. Rows
of events located in a country before it came into being are kept as they are.
"""
function balance_damage(damage::DataFrame, countries::AbstractVector{<:AbstractString})
    types = sort!(unique(damage.event_type))
    present = Set(zip(damage.country_code, damage.event_type, damage.year))
    added = [(c, t, y) for c in countries
             for y in max(START_YEAR, get(CountryMapping.COUNTRY_START_YEAR, c, START_YEAR)):END_YEAR
             for t in types if !((c, t, y) in present)]
    none = DataFrame(country_code = String[a[1] for a in added],
                     event_type = String[a[2] for a in added],
                     year = Int[a[3] for a in added])
    none.iso_emdat = fill(missing, nrow(none))
    none.record_count = zeros(Int, nrow(none))
    for col in ("total_deaths", "total_injured", "total_affected", "total_homeless", "total_damage")
        none[!, col] = zeros(nrow(none))
    end
    return sort!(vcat(damage, none; cols = :setequal), [:country_code, :year, :event_type])
end

"""
    capital_stock_country_year(capital, gdp) -> DataFrame

The capital stock of every country and year of the raw table `capital_stock`
that has one and has a GDP in `gdp`, the World Bank's GDP keyed by (country,
year), as `country_code`, `year` and:

- `capital_stock`: PWT's capital stock over its GDP, both at current prices
  and converted at the same exchange rate (`cn` × `pl_n` over `cgdpo` ×
  `pl_gdpo`), times the GDP in `gdp`, so the stock is in that GDP's prices and
  currency;
- `structures`: its residential and non-residential structures, the share of
  `Nc_Struc` in the current-cost net stock of the four assets, missing where
  any of them is.

PWT's country codes are the country map's.
"""
function capital_stock_country_year(capital::DataFrame, gdp::AbstractDict)
    rows = filter(capital) do row
        !any(ismissing, (row.cn, row.pl_n, row.cgdpo, row.pl_gdpo)) &&
            row.cgdpo * row.pl_gdpo > 0 && haskey(gdp, (row.countrycode, row.year))
    end
    stock = Float64[row.cn * row.pl_n / (row.cgdpo * row.pl_gdpo) * gdp[(row.countrycode, row.year)]
                    for row in eachrow(rows)]
    assets = rows.Nc_Struc .+ rows.Nc_Mach .+ rows.Nc_TraEq .+ rows.Nc_Other
    structures = Union{Missing, Float64}[(ismissing(a) || a <= 0) ? missing : k * s / a
                                         for (k, s, a) in zip(stock, rows.Nc_Struc, assets)]
    return DataFrame(country_code = String.(rows.countrycode), year = Int.(rows.year),
                     capital_stock = stock, structures = structures)
end

function transform_data(table::String)
    if table == "damage"
        # Process the "damage" table, with each event assigned to the
        # present-day country it occurred in
        damage = DatabaseAccess.with_connection(DB_PATH_DAMAGE) do con
            DataFrame(DBInterface.execute(con, "SELECT * FROM damage"))
        end
        located = CountryMapping.locate_damage_events(damage)
        D_processed = DatabaseAccess.executePRQL(DB_PATH_DAMAGE,
            "src/DataTransform/damage_country_event_year.prql";
            tables = Dict("damage_located" => located))
        nrow(D_processed) > 0 || error("The damage PRQL step returned no rows; nothing written.")
        D_processed = balance_damage(D_processed,
            CountryMapping.map_countries(HazardDataFetch.HAZARD_UNITS_PATH))
        D_processed = value_damage(D_processed)
        DatabaseAccess.with_connection(DB_PATH_PROCESSED) do con
            DatabaseAccess.write_duckdb_table!(D_processed, con, "damage_country_event_year")
            DatabaseAccess.update_metadata!(con, "damage_country_event_year",
                START_YEAR, END_YEAR,
                "Derived from the raw tables damage, population_by_age, " *
                "life_expectancy_by_age, exposure and capital_stock. Every country of the map, disaster " *
                "type and year from 1980, or from the year the country came into being; " *
                "where EM-DAT has no record, the losses are 0. Disaster types are the " *
                "hazard event types, with Extreme temperature and Mass movement (wet) " *
                "split by EM-DAT subtype. " *
                MONEY_NOTE * " " * PPP_NOTE * " Sources: " * DAMAGE_SOURCE *
                "; " * WPP_SOURCE * "; " * EXPOSURE_SOURCE * "; " * CAPITAL_STOCK_SOURCE)
        end
    elseif table == "exposure"
        # Process the "exposure" table, countries only, with codes aligned
        # to the ones used for damage, and add the capital stock
        exposure, capital = DatabaseAccess.with_connection(DB_PATH_RAW; readonly = true) do con
            (DataFrame(DBInterface.execute(con, "SELECT * FROM exposure")),
             DataFrame(DBInterface.execute(con, "SELECT * FROM capital_stock")))
        end
        located = CountryMapping.locate_exposure(exposure)
        E_processed = DatabaseAccess.executePRQL(DB_PATH_RAW,
            "src/DataTransform/exposure_country_year.prql";
            tables = Dict("exposure_located" => located))
        nrow(E_processed) > 0 || error("The exposure PRQL step returned no rows; nothing written.")
        # Money values in constant 2021 US$: the World Bank's GDP in constant
        # 2015 US$ turned into 2021 dollars, GNI per capita converted as the
        # World Bank converts its GDP, and the capital stock PWT's ratio of
        # capital to GDP times that GDP.
        # The same in constant 2021 international $ (PPP), converted from
        # current US$ with the Penn World Table
        bases = money_bases(located, capital)
        factor, ppp = bases[1].factor, bases[2].factor
        E_processed.gdp = E_processed.gdp .* usd_rebase(located)
        to_base(values, f) = Union{Missing, Float64}[v * get(f, (c, y), missing)
            for (v, c, y) in zip(values, E_processed.country_code, E_processed.year)]
        E_processed.gni_per_capita = to_base(E_processed.gni_per_capita_current_usd, factor)
        E_processed.gdp_ppp = to_base(E_processed.gdp_current_usd, ppp)
        E_processed.gni_per_capita_ppp = to_base(E_processed.gni_per_capita_current_usd, ppp)
        by_country_year(col) = Dict((row.country_code, row.year) => row[col]
                                    for row in eachrow(E_processed) if !ismissing(row[col]))
        gdp, gdp_ppp = by_country_year(:gdp), by_country_year(:gdp_ppp)
        E_processed = leftjoin(E_processed, capital_stock_country_year(capital, gdp),
                               on = [:country_code, :year])
        E_processed = leftjoin(E_processed,
            rename(capital_stock_country_year(capital, gdp_ppp),
                   :capital_stock => :capital_stock_ppp, :structures => :structures_ppp),
            on = [:country_code, :year])
        # A country and year without a capital stock takes its neighbours'
        # per person, times its own population. The population is valued
        # as the deaths of the damage table, each person at the value of a
        # statistical life, and the exposure is the capital stock and the
        # population's value together
        life_years = read_life_years()
        country_years = [(String(c), Int(y)) for (c, y) in zip(E_processed.country_code, E_processed.year)]
        pop = E_processed.population_total
        stocks = [col * b.suffix for b in bases for col in ("capital_stock", "structures")]
        lacking = unique(code for (i, (code, year)) in enumerate(country_years)
                         if any(borrows_vsl(b.gni, life_years, code, year) for b in bases) ||
                            any(borrows_per_capita(E_processed[i, col], pop[i], code) for col in stocks))
        neighbours = isempty(lacking) ? Dict{String, NamedTuple}() :
            HazardDataFetch.map_neighbours(lacking)
        for (suffix, _, gni) in bases
            column(name) = name * suffix
            own = count(!ismissing, E_processed[!, column("capital_stock")])
            for col in ("capital_stock", "structures")
                E_processed[!, column(col)] = fill_per_capita(E_processed[!, column(col)], pop,
                                                              country_years, neighbours)
            end
            E_processed[!, column("population_value")] = pop .*
                [vsl_of(gni, life_years, code, year, neighbours) for (code, year) in country_years]
            E_processed[!, column("exposure_value")] = E_processed[!, column("capital_stock")] .+
                E_processed[!, column("population_value")]
            logmsg("Exposure$(isempty(suffix) ? "" : " in PPP"): " *
                   "$(count(!ismissing, E_processed[!, column("capital_stock")]) - own) " *
                   "country-years take their capital stock per person from neighbouring " *
                   "countries; $(count(!ismissing, E_processed[!, column("population_value")])) " *
                   "have a population value and $(count(!ismissing, E_processed[!, column("exposure_value")])) " *
                   "an exposure value.")
        end
        E_processed = sort!(select(E_processed, :country_code, :year, :population_total,
            :surface_area_sq_km, :population_density, :gdp, :gdp_growth_annual_percent,
            :gni_per_capita, :capital_stock, :structures, :population_value, :exposure_value,
            :gdp_ppp, :gni_per_capita_ppp, :capital_stock_ppp, :structures_ppp,
            :population_value_ppp, :exposure_value_ppp), [:country_code, :year])
        DatabaseAccess.with_connection(DB_PATH_PROCESSED) do con
            DatabaseAccess.write_duckdb_table!(E_processed, con, "exposure_country_year")
            DatabaseAccess.update_metadata!(con, "exposure_country_year",
                START_YEAR, END_YEAR, "Derived from the raw tables exposure, capital_stock, " *
                "population_by_age and life_expectancy_by_age. A country and year with no " *
                "capital stock takes the average capital stock per person of its land " *
                "neighbours, or of the nearest country for an island, times its population. " *
                "population_value is the population times the value of a statistical life " *
                "of the damage table, and exposure_value is capital_stock plus " *
                "population_value. " * MONEY_NOTE * " " * PPP_NOTE * " Sources: " *
                EXPOSURE_SOURCE * "; " * CAPITAL_STOCK_SOURCE * "; " * WPP_SOURCE)
        end
    elseif table == "hazard"
        # Process the national hazard values of the raw database (see
        # compute_hazard_national); adjustments for the processed database
        # go in the PRQL step
        H_processed = DatabaseAccess.executePRQL(DB_PATH_RAW,
            "src/DataTransform/hazard_country_year.prql")
        nrow(H_processed) > 0 || error("The hazard PRQL step returned no rows; nothing written.")
        # All hazards together: the severity-weighted area-days of the event
        # types summed, one row per country and year
        H_total = sort!(combine(groupby(H_processed, [:country_code, :year]),
                                :severity_area_days => sum => :severity_area_days),
                        [:country_code, :year])
        DatabaseAccess.with_connection(DB_PATH_PROCESSED) do con
            DatabaseAccess.write_duckdb_table!(H_processed, con, "hazard_country_year")
            DatabaseAccess.update_metadata!(con, "hazard_country_year",
                START_YEAR, END_YEAR, "Derived from the raw hazard table. Source: " * hazard_source())
            DatabaseAccess.write_duckdb_table!(H_total, con, "hazard_total_country_year")
            DatabaseAccess.update_metadata!(con, "hazard_total_country_year",
                START_YEAR, END_YEAR, "Derived from the raw hazard table: severity_area_days " *
                "summed over the event types of each country and year. Source: " * hazard_source())
        end
    else
        println("Table name not recognized. Please provide a valid table name.")
    end
end

end # module DatAdapt
