module CountryMapping

using CSV
using DataFrames
using JSON

export locate_damage_events, locate_exposure, life_table_codes, fill_from_map

# EM-DAT events coded to states that no longer exist, each assigned to the
# present-day country it occurred in. Reviewed by hand, event by event: the
# successor is read from the event's Location text, or from its GADM codes
# where EM-DAT has them. An empty successor means the event cannot be located.
const FORMER_STATES_PATH = "country_mappings/damage_former_states.csv"

# Countries are kept at the finest level all three variables share, so an area
# is kept apart only where World Bank exposure has its own series for it.
#
# GADM 4.1 country codes of contested areas kept apart from the country that
# administers them, because that country's World Bank series exclude them:
# Kosovo, which has its own series (Serbia's excluding it in every year), and
# Western Sahara, which Morocco's surface area leaves out. GADM's other
# contested areas are counted in the administering country's series, so their
# events stay with the country EM-DAT records. Matches the hazard map in
# country_mappings/hazard_units.csv.
const CONTESTED_AREAS = Set(["XKO", "ESH"])

# EM-DAT codes for territories that the World Bank series of another country
# include: France's overseas departments, the Canary Islands and the Azores.
const DAMAGE_RECODE = Dict("REU" => "FRA", "MTQ" => "FRA", "GLP" => "FRA",
                           "GUF" => "FRA", "MYT" => "FRA",
                           "SPI" => "ESP", "AZO" => "PRT")

# GADM country codes of the admin units EM-DAT lists for an event. A GADM GID
# begins with the three-character country code (e.g. "XKO.3_1", "GHA7_2").
function gadm_countries(units)
    (ismissing(units) || isempty(units)) && return Set{String}()
    gids = String[]
    for unit in JSON.parse(units)
        gid = something(get(unit, "gid_2", nothing), get(unit, "gid_1", nothing),
                        get(unit, "gid_0", nothing), Some(nothing))
        gid === nothing || push!(gids, first(gid, 3))
    end
    return Set(gids)
end

"""
    locate_damage_events(damage) -> DataFrame

Assign each EM-DAT event to the present-day country it occurred in. The EM-DAT
code is kept as `ISO_EMDAT` and `ISO` holds the assigned country:

- events coded to a former state take the successor from the reviewed table;
- events whose GADM units all lie in one contested area are assigned to it;
- all other events keep their EM-DAT code, including those that cover a
  contested area together with the country that administers it, since their
  losses cannot be split;
- territories that another country's World Bank series include are merged
  into that country.

Events that cannot be located (a former state with no usable Location, or
units spread over several contested areas) are dropped.
"""
function locate_damage_events(damage::DataFrame)
    former = CSV.read(FORMER_STATES_PATH, DataFrame; types = String)
    successor = Dict(row."DisNo." => coalesce(row.successor, "") for row in eachrow(former))

    located = copy(damage)
    located.ISO_EMDAT = located.ISO
    located.ISO = map(eachrow(located)) do row
        haskey(successor, row."DisNo.") && return successor[row."DisNo."]
        countries = gadm_countries(row."GADM Admin Units")
        if !isempty(countries) && issubset(countries, CONTESTED_AREAS)
            return length(countries) == 1 ? only(countries) : ""
        end
        return get(DAMAGE_RECODE, row.ISO, row.ISO)
    end
    return filter(row -> !isempty(row.ISO), located)
end

"""
    map_countries(units_path) -> Vector{String}

The countries of the shared map, from the map table at `units_path`.
"""
map_countries(units_path::String) =
    sort!(unique(skipmissing(CSV.read(units_path, DataFrame; types = String).code)))

# The year each country of the map that came into being after 1980 did so, as
# a state or as a territory of its own. Before that year a country has no
# damage rows other than those of the events located in it: it did not exist,
# so no record is not a loss of 0. Germany and Yemen are not listed: every
# event of the two states that united in each is assigned to it.
const COUNTRY_START_YEAR = Dict(
    # The Soviet Union: the Baltic states' independence was recognized in
    # September 1991, the other republics' at its dissolution in December
    "ARM" => 1991, "AZE" => 1991, "BLR" => 1991, "EST" => 1991, "GEO" => 1991,
    "KAZ" => 1991, "KGZ" => 1991, "LTU" => 1991, "LVA" => 1991, "MDA" => 1991,
    "RUS" => 1991, "TJK" => 1991, "TKM" => 1991, "UKR" => 1991, "UZB" => 1991,
    # Yugoslavia, then Serbia and Montenegro, then Kosovo's declaration
    "SVN" => 1991, "HRV" => 1991, "MKD" => 1991, "BIH" => 1992,
    "SRB" => 2006, "MNE" => 2006, "XKO" => 2008,
    # Czechoslovakia
    "CZE" => 1993, "SVK" => 1993,
    # Eritrea from Ethiopia, Timor-Leste (Indonesian to 1999, then under the
    # UN) and South Sudan from Sudan
    "ERI" => 1993, "TLS" => 2002, "SSD" => 2011,
    # The Trust Territory of the Pacific Islands
    "FSM" => 1986, "MHL" => 1986, "PLW" => 1994,
    # The Netherlands Antilles: Aruba left them in 1986, and they were
    # dissolved in 2010
    "ABW" => 1986, "CUW" => 2010, "SXM" => 2010, "BES" => 2010,
    # Separated from Guadeloupe
    "BLM" => 2007, "MAF" => 2007)

# World Bank aggregates (regions, income groups, lending groups, the world),
# as classified by the World Bank's own country list
# (https://api.worldbank.org/v2/country, region "Aggregates"), downloaded
# 2026-11-04. The API returns some aggregates with an empty country code.
const WB_AGGREGATES_PATH = "country_mappings/exposure_world_bank_aggregates.csv"

# World Bank codes that differ from the ones used for damage (GADM's).
const EXPOSURE_RECODE = Dict("XKX" => "XKO")

"""
    locate_exposure(exposure) -> DataFrame

Keep only the World Bank's economies, dropping its aggregates, and recode
those whose World Bank code differs from the one used for damage. The raw
table keeps the API's year and value as text; they are turned into numbers
here, so the processed table holds numbers.
"""
function locate_exposure(exposure::DataFrame)
    aggregates = Set(CSV.read(WB_AGGREGATES_PATH, DataFrame; types = String).code)
    located = filter(row -> !ismissing(row.country_code) && !isempty(row.country_code) &&
                            !(row.country_code in aggregates), exposure)
    located.country_code = [get(EXPOSURE_RECODE, code, code) for code in located.country_code]
    located.year = [parse(Int, string(y)) for y in located.year]
    located.value = Union{Missing, Float64}[(v === missing || v === nothing) ? missing : parse(Float64, string(v))
                                            for v in located.value]
    return located
end

# UN World Population Prospects codes that differ from GADM's.
const LIFE_TABLE_RECODE = Dict("XKX" => "XKO")

"""
    life_table_codes(units_path) -> DataFrame

The country of the shared map that each UN life-table code belongs to, for the
UN codes that differ from it (`un_code`, `code`): territories the map merges
into another country, as listed in the map table at `units_path` (France's
overseas departments, Jersey and Guernsey), and Kosovo, which the UN codes
`XKX`. The UN's other codes are the map's.
"""
function life_table_codes(units_path::String)
    units = CSV.read(units_path, DataFrame; types = String)
    codes = DataFrame(un_code = String[], code = String[])
    for row in eachrow(units)
        (ismissing(row.code) || occursin('.', row.gadm_code) || row.gadm_code == row.code) && continue
        push!(codes, (row.gadm_code, row.code))
    end
    for (un_code, code) in LIFE_TABLE_RECODE
        push!(codes, (un_code, code))
    end
    return codes
end

"""
    fill_from_map(values, code, year, neighbours) -> Union{Missing, Float64}

A country's value in a year, from `values`, keyed by (country, year), where it
has one. Otherwise the average of the values its land neighbours have in that
year or, for an island or a country none of whose neighbours has one, the value
of the nearest country that has one. `neighbours[code]` holds the country's
land neighbours (`touching`) and every other country, nearest first
(`by_distance`), as `HazardDataFetch.map_neighbours` gives them; a country not
on the map gets no value.
"""
function fill_from_map(values::AbstractDict, code::AbstractString, year::Integer,
                       neighbours::AbstractDict)
    haskey(values, (code, year)) && return values[(code, year)]
    haskey(neighbours, code) || return missing
    around = [values[(c, year)] for c in neighbours[code].touching if haskey(values, (c, year))]
    isempty(around) || return sum(around) / length(around)
    for c in neighbours[code].by_distance
        haskey(values, (c, year)) && return values[(c, year)]
    end
    return missing
end

end # module CountryMapping
