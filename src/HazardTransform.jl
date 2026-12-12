module HazardTransform

# Hazard transformation from the ERA5 grids to national annual values, as set
# out in docs/raw/hazard.md, the "manual" cited below. It runs in three
# stages, one latitude band of grid cells at a time:
#
#   1. daily indicators for each cell, 1950-2025, as one continuous record;
#   2. marginal and copula fits for each cell on the baseline 1950-1979;
#   3. joint extremes and return periods for each cell-day, then the national
#      annual values.
#
# Every grid year must be on local disk, laid out like HazardDataFetch.GRID_DIR
# (<grid_dir>/<year>/era5_<variable>_<statistic>_<year>.nc).

using Dates
using NCDatasets
import DataFrames
using DataFrames: DataFrame
import DuckDB
using DuckDB: DBInterface
using Random
using Statistics: mean, std
import Distributions
using Distributions: UnivariateDistribution, Normal, Gamma, LogNormal, Exponential, Beta,
    Gumbel, cdf, ccdf, fit_mle, loglikelihood
import Copulas

using ..CDSAPI: logmsg
using ..HazardDataFetch: VARIABLE_STATS, GRID_DIR, nc_path, find_data_variable,
    get_unit_assignment

# Band checkpoints (stage 3), beside the grids and ignored by git like them.
const BANDS_DIR = "DatAdapt-database/raw/era5_bands"

# The whole daily record, its baseline (manual, Step 1) and the years the
# national values cover.
const RECORD_YEARS = 1950:2025
const BASELINE_YEARS = 1950:1979
const MAIN_YEARS = 1980:2025

# ---------------------------------------------------------------------------
# Indicators and event types (manual, Step 2)
# ---------------------------------------------------------------------------

"""
    Indicator(name, sources, window, reduce, threshold)

A daily indicator for one grid cell. On each day it looks back over `window`
days, the day itself included. `sources` are (variable, statistic) pairs in
native ERA5 units; with several sources their daily values are added first
(surface + sub-surface runoff). `reduce` is `:sum`, `:mean`, or `:count_below`,
the number of days in the window whose value is below `threshold`.
"""
struct Indicator
    name::String
    sources::Vector{Tuple{String, String}}
    window::Int
    reduce::Symbol
    threshold::Float64
end
Indicator(name, sources, window, reduce) = Indicator(name, sources, window, reduce, NaN)

"""
    EventIndicator(indicator, direction, required = false)

An indicator as one event type uses it. `direction` is `:high` or `:low`,
the side on which the indicator's extremes lie for that type. Low-extreme
indicators are reversed before the copula is fitted (manual, Step 3).
`required` marks a precondition of the type: where it is almost always zero,
the type has no extremes (manual, Step 3, "Indicators that are almost always
zero").
"""
struct EventIndicator
    indicator::Indicator
    direction::Symbol
    required::Bool
end
EventIndicator(indicator, direction) = EventIndicator(indicator, direction, false)

"""
    EventType(name, indicators, reference)

One hazard definition. `reference` is `:whole_year` or `:time_of_year`, the
baseline each day is compared with (manual, Step 1).
"""
struct EventType
    name::String
    indicators::Vector{EventIndicator}
    reference::Symbol
end

const T2M_MIN = ("2m_temperature", "daily_minimum")
const T2M_MAX = ("2m_temperature", "daily_maximum")
const D2M = ("2m_dewpoint_temperature", "daily_mean")
const GUST = ("instantaneous_10m_wind_gust", "daily_maximum")
const MSLP = ("mean_sea_level_pressure", "daily_minimum")
const CAPE = ("convective_available_potential_energy", "daily_maximum")
const TP = ("total_precipitation", "daily_sum")
const SF = ("snowfall", "daily_sum")
const SD = ("snow_depth", "daily_mean")
const SRO = ("surface_runoff", "daily_sum")
const SSRO = ("sub_surface_runoff", "daily_sum")
const SWVL3 = ("volumetric_soil_water_layer_3", "daily_mean")

# A dry day has less than 1 mm of precipitation (Zhang et al., 2011); ERA5
# precipitation is in metres of water equivalent.
const DRY_DAY_M = 0.001

# Daily amounts below 0.1 mm, and negative ones, count as zero (manual, Step 3,
# "What counts as zero"). They are set to zero before the windows are summed.
const ZERO_FLOOR_M = 0.0001
const ZERO_FLOOR_SOURCES = [TP, SF, SRO, SSRO, SD]

# Sources bounded by 0 and 1, the only ones the beta distribution is tried on.
const BOUNDED_SOURCES = [SWVL3]

# Look-back windows follow the rule in the manual (Step 2, "Time step and
# look-back windows"). Indicators shared by several event types are defined
# once, so they are computed once.
const PRECIPITATION_1D = Indicator("precipitation_1d", [TP], 1, :sum)
const PRECIPITATION_5D = Indicator("precipitation_5d", [TP], 5, :sum)
const RUNOFF_5D = Indicator("runoff_5d", [SRO, SSRO], 5, :sum)
const SOIL_MOISTURE_1D = Indicator("soil_moisture_1d", [SWVL3], 1, :mean)
const SNOWFALL_5D = Indicator("snowfall_5d", [SF], 5, :sum)
const SNOW_DEPTH_1D = Indicator("snow_depth_1d", [SD], 1, :mean)
const TMAX_1D = Indicator("tmax_1d", [T2M_MAX], 1, :mean)
const TMAX_3D = Indicator("tmax_3d", [T2M_MAX], 3, :mean)
const TMAX_30D = Indicator("tmax_30d", [T2M_MAX], 30, :mean)
const TMIN_3D = Indicator("tmin_3d", [T2M_MIN], 3, :mean)
const DEWPOINT_1D = Indicator("dewpoint_1d", [D2M], 1, :mean)
const DEWPOINT_3D = Indicator("dewpoint_3d", [D2M], 3, :mean)
const GUST_1D = Indicator("gust_1d", [GUST], 1, :mean)
const MSLP_MIN_1D = Indicator("mslp_min_1d", [MSLP], 1, :mean)
const CAPE_1D = Indicator("cape_1d", [CAPE], 1, :mean)
const DRY_DAYS_90D = Indicator("dry_days_90d", [TP], 90, :count_below, DRY_DAY_M)

high(i) = EventIndicator(i, :high)
low(i) = EventIndicator(i, :low)
required(i) = EventIndicator(i, :high, true)

# The eight hazard definitions of the manual (Step 2, "Indicators by EM-DAT
# type"), named after the EM-DAT disaster types they characterise.
const EVENT_TYPES = [
    EventType("Flood",
        [high(PRECIPITATION_5D), high(PRECIPITATION_1D), high(RUNOFF_5D), high(SOIL_MOISTURE_1D)],
        :whole_year),
    EventType("Mass movement (wet, landslide)",
        [high(PRECIPITATION_5D), high(SOIL_MOISTURE_1D)],
        :whole_year),
    EventType("Mass movement (wet, avalanche)",
        [required(SNOWFALL_5D), required(SNOW_DEPTH_1D), high(TMAX_1D)],
        :time_of_year),
    EventType("Storm",
        [high(GUST_1D), low(MSLP_MIN_1D), high(PRECIPITATION_1D), high(CAPE_1D)],
        :whole_year),
    EventType("Extreme temperature (heat)",
        [high(TMAX_3D), high(TMIN_3D), high(DEWPOINT_3D)],
        :whole_year),
    EventType("Extreme temperature (cold)",
        [low(TMIN_3D), low(TMAX_3D), high(SNOWFALL_5D)],
        :whole_year),
    EventType("Drought",
        [high(TMAX_30D), high(DRY_DAYS_90D), low(SOIL_MOISTURE_1D)],
        :time_of_year),
    EventType("Wildfire",
        [high(TMAX_1D), low(DEWPOINT_1D), high(GUST_1D), low(SOIL_MOISTURE_1D)],
        :whole_year),
]

"All distinct indicators used by the event types, each listed once."
all_indicators() = unique(ei.indicator for e in EVENT_TYPES for ei in e.indicators)

"All distinct (variable, statistic) sources the indicators read."
all_sources() = unique(src for ind in all_indicators() for src in ind.sources)

# ---------------------------------------------------------------------------
# Reading a latitude band from every grid year
# ---------------------------------------------------------------------------

grid_path(grid_dir, (variable, statistic), year) =
    joinpath(grid_dir, string(year), basename(nc_path(variable, statistic, year)))

"Every day from 1 January of the first year to 31 December of the last."
record_dates(years::UnitRange{Int}) = collect(Date(first(years), 1, 1):Day(1):Date(last(years), 12, 31))

"""
    read_band(grid_dir, source, years, rows, cells) -> Matrix{Float32}

Read one (variable, statistic) source for the given cells from every year's
grid file, as one continuous daily record. The result has one row per day of
`record_dates(years)` and one column per cell. `rows` is the range of latitude
indices the band covers, and every cell (a CartesianIndex of longitude and
latitude index) must lie in it. Missing values become NaN.

Errors if a year's file is absent, if its grid differs from the first year's,
or if its days are not exactly that calendar year.
"""
function read_band(grid_dir::String, source::Tuple{String, String}, years::UnitRange{Int},
                   rows::UnitRange{Int}, cells::Vector{CartesianIndex{2}})
    all(c -> c[2] in rows, cells) || error("Cells outside latitude rows $rows")
    out = Matrix{Float32}(undef, length(record_dates(years)), length(cells))
    offset = 0
    ref_lon = ref_lat = nothing
    for year in years
        path = grid_path(grid_dir, source, year)
        isfile(path) || error("Missing grid file $path")
        NCDataset(path) do ds
            lon = Float64.(ds["longitude"][:])
            lat = Float64.(ds["latitude"][:])
            if ref_lon === nothing
                ref_lon, ref_lat = lon, lat
            elseif lon != ref_lon || lat != ref_lat
                error("Grid of $path differs from that of $(first(years))")
            end
            days = Date.(ds["valid_time"][:])
            days == collect(Date(year, 1, 1):Day(1):Date(year, 12, 31)) ||
                error("$path does not hold exactly the days of $year")
            v = ds[find_data_variable(ds)]
            dimnames(v) == ("longitude", "latitude", "valid_time") ||
                error("Unexpected dimension order $(dimnames(v)) in $path")
            slab = v[:, rows, :]
            r0 = first(rows) - 1
            @inbounds for (k, c) in enumerate(cells), t in eachindex(days)
                out[offset + t, k] = coalesce(slab[c[1], c[2] - r0, t], NaN32)
            end
            offset += length(days)
        end
    end
    return out
end

# ---------------------------------------------------------------------------
# Daily indicators
# ---------------------------------------------------------------------------

# Each day's value over the `w` days ending on it. The first w - 1 days have
# no full window and stay NaN, as does any window holding a NaN. Summing each
# window directly, rather than with a running total, keeps a window of zeros
# exactly zero.
function rolling!(y::AbstractVector{Float32}, x::AbstractVector{Float32}, w::Int, mean::Bool)
    fill!(y, NaN32)
    @inbounds for t in w:length(x)
        s = 0.0
        for k in (t - w + 1):t
            s += x[k]
        end
        y[t] = Float32(mean ? s / w : s)
    end
    return y
end

# Number of days in the `w`-day window below `threshold`, NaN while the window
# is not full or holds a NaN.
function rolling_count_below!(y::AbstractVector{Float32}, x::AbstractVector{Float32},
                              w::Int, threshold::Float64)
    fill!(y, NaN32)
    below = 0
    nans = 0
    @inbounds for t in eachindex(x)
        v = x[t]
        isnan(v) ? (nans += 1) : (v < threshold && (below += 1))
        if t > w
            u = x[t - w]
            isnan(u) ? (nans -= 1) : (u < threshold && (below -= 1))
        end
        if t >= w && nans == 0
            y[t] = below
        end
    end
    return y
end

"Set values below `floor`, negative ones included, to zero. NaN stays NaN."
function floor_small!(x::AbstractArray{Float32}, floor::Real)
    f = Float32(floor)
    @inbounds for i in eachindex(x)
        x[i] < f && (x[i] = 0.0f0)
    end
    return x
end

"""
    compute_indicator(ind, sources) -> Matrix{Float32}

Compute an indicator for every day and cell, from `sources`, a Dict of
(variable, statistic) => day × cell matrix as returned by `read_band`.
"""
function compute_indicator(ind::Indicator, sources::AbstractDict)
    x = copy(sources[ind.sources[1]])
    for src in ind.sources[2:end]
        x .+= sources[src]
    end
    y = similar(x)
    for k in axes(x, 2)
        xk = view(x, :, k)
        yk = view(y, :, k)
        if ind.reduce === :sum
            rolling!(yk, xk, ind.window, false)
        elseif ind.reduce === :mean
            rolling!(yk, xk, ind.window, true)
        elseif ind.reduce === :count_below
            rolling_count_below!(yk, xk, ind.window, ind.threshold)
        else
            error("Unknown reduction $(ind.reduce) for $(ind.name)")
        end
    end
    return y
end

"""
    band_indicators(grid_dir, years, rows, cells) -> (dates, indicators)

Stage 1 for one latitude band: read every source the indicators need and
compute every indicator, for each day of `years` and each of `cells`.
`indicators` maps each indicator's name to a day × cell matrix; `dates` gives
the day of each row.
"""
function band_indicators(grid_dir::String, years::UnitRange{Int},
                         rows::UnitRange{Int}, cells::Vector{CartesianIndex{2}})
    sources = Dict{Tuple{String, String}, Matrix{Float32}}()
    for src in all_sources()
        logmsg("Rows $rows: reading $(src[1]) / $(src[2]), $(first(years))-$(last(years))...")
        sources[src] = read_band(grid_dir, src, years, rows, cells)
        src in ZERO_FLOOR_SOURCES && floor_small!(sources[src], ZERO_FLOOR_M)
    end
    indicators = Dict(ind.name => compute_indicator(ind, sources) for ind in all_indicators())
    return (dates = record_dates(years), indicators = indicators)
end

# ---------------------------------------------------------------------------
# Stage 2: marginal and copula fits (manual, Step 3)
# ---------------------------------------------------------------------------

# An indicator is left out of a cell's copula when fewer than this many of its
# baseline reference days differ from its most common value (manual, Step 3,
# "Indicators that are almost always zero" and "Indicators that never vary").
const MIN_INFORMATIVE_DAYS = 30

# Probabilities are kept this far inside (0, 1), where copula densities and
# return periods stay finite.
const U_EPS = 1e-10

# A day is a joint extreme above this quantile of the Kendall distribution.
const JOINT_EXTREME_LEVEL = 0.95

# Days either side of a calendar day in the time-of-year window (manual, Step 1).
const SEASON_HALF_WIDTH = 15

# Seed of the draws that spread tied values, fixed so results are reproducible.
const TIE_SEED = 1950

zero_mass(ind::Indicator) = ind.reduce !== :count_below && all(in(ZERO_FLOOR_SOURCES), ind.sources)
is_count(ind::Indicator) = ind.reduce === :count_below
bounded(ind::Indicator) = all(in(BOUNDED_SOURCES), ind.sources)

"""
    most_common(x) -> (value, others)

The most common non-NaN value of `x`, and how many non-NaN values differ from
it. `(NaN, 0)` when every value is NaN.
"""
function most_common(x::AbstractVector{<:Real})
    v = sort!(filter(!isnan, collect(x)))
    isempty(v) && return (NaN, 0)
    best, best_n = v[1], 0
    i = 1
    while i <= length(v)
        j = i
        while j < length(v) && v[j + 1] == v[i]
            j += 1
        end
        if j - i + 1 > best_n
            best, best_n = v[i], j - i + 1
        end
        i = j + 1
    end
    return (Float64(best), length(v) - best_n)
end

# ---------------------------------------------------------------------------
# Marginals
# ---------------------------------------------------------------------------

"""
    fit_gumbel(x) -> Gumbel

Maximum-likelihood fit of the Gumbel distribution for maxima, which
Distributions.jl does not provide. The scale β solves
β = mean(x) - Σ xᵢ e^(-xᵢ/β) / Σ e^(-xᵢ/β), found by Newton's method kept
inside a bracket; the location then follows in closed form.
"""
function fit_gumbel(x::AbstractVector{Float64})
    n = length(x)
    m = minimum(x)
    sd = std(x)
    (isfinite(sd) && sd > 0) || error("A Gumbel fit needs values that vary")
    ybar = mean(x) - m
    # The likelihood equation in β and its derivative, on values shifted to
    # start at zero so that the weights e^(-y/β) stay within [0, 1]. The
    # equation rises with β, so it has one root.
    function equation(β)
        sw = swy = swy2 = 0.0
        @inbounds for xi in x
            y = xi - m
            w = exp(-y / β)
            sw += w
            swy += w * y
            swy2 += w * y * y
        end
        my = swy / sw
        return β - ybar + my, 1 + (swy2 / sw - my^2) / β^2
    end
    β = sqrt(6) * sd / π
    lo, hi = 0.0, Inf
    for _ in 1:200
        f, df = equation(β)
        f < 0 ? (lo = β) : (hi = β)
        (abs(f) <= 1e-12 * β || hi - lo <= 1e-14 * β) && break
        next = β - f / df
        if !(lo < next < hi)
            next = isfinite(hi) ? (lo + hi) / 2 : 2β
        end
        β = next
    end
    μ = m - β * log(sum(xi -> exp(-(xi - m) / β), x) / n)
    return Gumbel(μ, β)
end

"""
    Fitted(family, dist, aic)

A candidate distribution fitted by maximum likelihood (manual, Step 3,
"Candidate distributions"). For `:gumbel_min`, the Gumbel for minima, `dist` is
the Gumbel for maxima fitted to the negated values.
"""
struct Fitted
    family::Symbol
    dist::UnivariateDistribution
    aic::Float64
end

fitted_cdf(g::Fitted, x::Real) = g.family === :gumbel_min ? ccdf(g.dist, -x) : cdf(g.dist, x)

const FAMILY_TYPES = Dict(:normal => Normal, :gamma => Gamma, :lognormal => LogNormal,
                          :exponential => Exponential, :beta => Beta)

"The candidates whose range holds every value of `x`."
function candidate_families(x::AbstractVector{Float64}, bounded::Bool)
    families = [:normal, :gumbel_max, :gumbel_min]
    all(>(0), x) && append!(families, [:gamma, :lognormal, :exponential])
    bounded && all(v -> 0 < v < 1, x) && push!(families, :beta)
    return families
end

function fit_family(family::Symbol, x::AbstractVector{Float64})
    if family === :gumbel_max
        d = fit_gumbel(x)
        ll = loglikelihood(d, x)
    elseif family === :gumbel_min
        d = fit_gumbel(-x)
        ll = loglikelihood(d, -x)
    else
        d = fit_mle(FAMILY_TYPES[family], x)
        ll = loglikelihood(d, x)
    end
    k = family === :exponential ? 1 : 2
    return Fitted(family, d, 2k - 2ll)
end

"""
    best_fit(x, bounded) -> Fitted

The candidate with the lowest AIC (manual, Step 3). Candidates that cannot be
fitted to `x` are skipped; it errors if none can.
"""
function best_fit(x::AbstractVector{Float64}, bounded::Bool)
    best = nothing
    for family in candidate_families(x, bounded)
        g = try
            fit_family(family, x)
        catch err
            err isa InterruptException && rethrow()
            continue
        end
        isfinite(g.aic) || continue
        (best === nothing || g.aic < best.aic) && (best = g)
    end
    best === nothing && error("No candidate distribution could be fitted to $(length(x)) values")
    return best
end

"""
    Marginal

An indicator's fitted marginal in one cell, on one baseline reference
(manual, Step 3). `kind` is one of:

- `:continuous`, with `g` fitted to every value;
- `:zero_mass`, a share `p0` of zero days and `g` fitted to the other days;
- `:count`, a whole number from 0 to `cap`, with a share `pcap` of days at
  the cap and `g` fitted to the other days, truncated to the counts it covers
  (`glo` and `ghi` are G at the truncation bounds).
"""
struct Marginal
    kind::Symbol
    g::Fitted
    p0::Float64
    cap::Int
    pcap::Float64
    glo::Float64
    ghi::Float64
end

count_upper(m::Marginal) = m.pcap > 0 ? m.cap - 0.5 : m.cap + 0.5

"Fit an indicator's marginal to its values `x` on the baseline reference days."
function fit_marginal(ind::Indicator, x::AbstractVector{Float64})
    if zero_mass(ind)
        nz = count(<=(0), x)
        g = best_fit(nz > 0 ? x[x .> 0] : x, false)
        return Marginal(:zero_mass, g, nz / length(x), 0, 0.0, 0.0, 1.0)
    elseif is_count(ind)
        cap = ind.window
        ncap = count(>=(cap), x)
        g = best_fit(ncap > 0 ? x[x .< cap] : x, false)
        upper = ncap > 0 ? cap - 0.5 : cap + 0.5
        return Marginal(:count, g, 0.0, cap, ncap / length(x),
                        fitted_cdf(g, -0.5), fitted_cdf(g, upper))
    else
        return Marginal(:continuous, best_fit(x, bounded(ind)), 0.0, 0, 0.0, 0.0, 1.0)
    end
end

# The count marginal below the cap: G truncated to the counts it covers and
# scaled to the share of days below the cap.
function count_cdf(m::Marginal, y::Float64)
    y <= -0.5 && return 0.0
    y >= count_upper(m) && return 1 - m.pcap
    return (1 - m.pcap) * (fitted_cdf(m.g, y) - m.glo) / (m.ghi - m.glo)
end

"""
    prob_range(m, x) -> (lo, hi)

The probability range the marginal gives value `x`: one point for a
continuous value, and for a tied value (a zero day, a whole-number count) the
range its probability is drawn from (manual, Step 3, "Tied values are spread
at random").
"""
function prob_range(m::Marginal, x::Real)
    if m.kind === :continuous
        F = fitted_cdf(m.g, x)
        return (F, F)
    elseif m.kind === :zero_mass
        x <= 0 && return (0.0, m.p0)
        F = m.p0 + (1 - m.p0) * fitted_cdf(m.g, x)
        return (F, F)
    else
        k = round(Int, x)
        m.pcap > 0 && k >= m.cap && return (1 - m.pcap, 1.0)
        return (count_cdf(m, k - 0.5), count_cdf(m, k + 0.5))
    end
end

"""
    pit(m, x, v, reversed) -> Float64

The probability u of value `x`, with `v`, a uniform draw, placing it within
its range, and reversed (1 - u) for a low-extreme indicator.
"""
function pit(m::Marginal, x::Real, v::Float64, reversed::Bool)
    lo, hi = prob_range(m, x)
    u = clamp(lo + v * (hi - lo), U_EPS, 1 - U_EPS)
    return reversed ? 1 - u : u
end

"""
    tie_draws(cell, n) -> Dict{String, Vector{Float64}}

Uniform draws for one grid cell, one per day for each indicator, that spread
tied values (manual, Step 3). They depend only on the cell and the indicator,
so a day keeps the same draw in the fits and when it is classified, and an
indicator shared by several event types has one draw per day.
"""
function tie_draws(cell::CartesianIndex{2}, n::Int)
    Dict(ind.name => rand(Xoshiro(((TIE_SEED * 10_000 + cell[1]) * 1_000 + cell[2]) * 100 + k), n)
         for (k, ind) in enumerate(all_indicators()))
end

# ---------------------------------------------------------------------------
# Archimedean copulas and their Kendall distribution
# ---------------------------------------------------------------------------

"""
    Archimedean(family, θ, dim)

A fitted Archimedean copula, `:clayton`, `:frank`, `:gumbel` or `:joe`, with
the parameterisation of Copulas.jl. `:single` stands for an event type with
one indicator left, whose own probability is the joint value.
"""
struct Archimedean
    family::Symbol
    θ::Float64
    dim::Int
end

# The generator ψ, with C(u) = ψ(Σ ψ⁻¹(uᵢ)), and its inverse.
function generator(C::Archimedean, s::Float64)
    θ = C.θ
    if C.family === :clayton
        iszero(θ) && return exp(-s)
        return 1 + θ * s <= 0 ? 0.0 : exp(-log1p(θ * s) / θ)
    elseif C.family === :frank
        iszero(θ) && return exp(-s)
        return -log1p(exp(-s) * expm1(-θ)) / θ
    elseif C.family === :gumbel
        return exp(-s^(1 / θ))
    elseif C.family === :joe
        return 1 - (-expm1(-s))^(1 / θ)
    end
    error("Unknown copula family $(C.family)")
end

function inv_generator(C::Archimedean, u::Float64)
    θ = C.θ
    if C.family === :clayton
        iszero(θ) && return -log(u)
        return expm1(-θ * log(u)) / θ
    elseif C.family === :frank
        iszero(θ) && return -log(u)
        return -log(expm1(-θ * u) / expm1(-θ))
    elseif C.family === :gumbel
        return (-log(u))^θ
    elseif C.family === :joe
        return -log1p(-(1 - u)^θ)
    end
    error("Unknown copula family $(C.family)")
end

"The joint value C(u₁, …, uₘ) of one day (manual, Step 3)."
function joint_value(C::Archimedean, u::AbstractVector{<:Real})
    C.family === :single && return Float64(u[1])
    s = 0.0
    for ui in u
        s += inv_generator(C, Float64(ui))
    end
    return generator(C, s)
end

"""
    kendall(C, t) -> Float64

The Kendall distribution K_C(t) = P(C(U) ≤ t) of an Archimedean copula in
dimension d, in closed form (Barbe et al., 1996):

    K_C(t) = Σₖ₌₀^(d-1) (-s)ᵏ ψ⁽ᵏ⁾(s) / k!,  s = ψ⁻¹(t),

with ψ the generator. The terms are written out for each family, for up to
four indicators.
"""
function kendall(C::Archimedean, t::Float64)
    t <= 0 && return 0.0
    t >= 1 && return 1.0
    C.family === :single && return t
    d = C.dim
    d <= 4 || error("The Kendall distribution is written out for up to 4 indicators, not $d")
    θ = C.θ
    K = t
    if C.family === :clayton || iszero(θ)
        # Clayton, and independence (θ = 0 for Clayton and Frank):
        # term k is t Lᵏ Π_{j<k} (1 + jθ) / k!, with L = (1 - t^θ) / θ
        L = iszero(θ) ? -log(t) : -expm1(θ * log(t)) / θ
        a = 1.0
        for k in 1:d-1
            a *= (1 + (k - 1) * θ) * L / k
            K += t * a
        end
    elseif C.family === :frank
        # (-1)ᵏ ψ⁽ᵏ⁾(s) = (1/θ) Σₙ nᵏ⁻¹ yⁿ with y = 1 - e^(-θt), summed in
        # closed form
        s = inv_generator(C, t)
        e = exp(θ * t)
        L = expm1(θ * t) / θ
        y = -expm1(-θ * t)
        D = (L, L * e, L * e^2 * (1 + y))
        for k in 1:d-1
            K += s^k / factorial(k) * D[k]
        end
    elseif C.family === :gumbel
        # ψ(s) = exp(-s^a), a = 1/θ; with x = -log t, sᵏ ψ⁽ᵏ⁾(s) is t times
        # a polynomial in x
        a = 1 / θ
        x = -log(t)
        D = (a * x,
             a^2 * x^2 - a * (a - 1) * x,
             a^3 * x^3 - 3 * a^2 * (a - 1) * x^2 + a * (a - 1) * (a - 2) * x)
        for k in 1:d-1
            K += t * D[k] / factorial(k)
        end
    elseif C.family === :joe
        # ψ(s) = 1 - zᵃ with z = 1 - e^(-s), a = 1/θ; the terms are sums of
        # sᵏ z^(a-j) wʲ, w = 1 - z, computed in logs because z can be tiny
        a = 1 / θ
        lz = θ * log1p(-t)
        z = exp(lz)
        w = -expm1(lz)
        s = z < 0.5 ? -log1p(-z) : -log(w)
        ls = s > 0 ? log(s) : lz
        c2 = a * (a - 1)
        coefs = ((a,), (a, -c2), (a, -3c2, c2 * (a - 2)))
        for k in 1:d-1
            term = 0.0
            for (j, c) in enumerate(coefs[k])
                iszero(c) && continue
                term += c * exp(k * ls + (a - j) * lz) * w^j
            end
            K += term / factorial(k)
        end
    else
        error("Unknown copula family $(C.family)")
    end
    return clamp(K, t, 1.0)
end

"The joint value t with K_C(t) = p, by bisection."
function kendall_quantile(C::Archimedean, p::Float64)
    lo, hi = 0.0, 1.0
    for _ in 1:200
        mid = (lo + hi) / 2
        kendall(C, mid) < p ? (lo = mid) : (hi = mid)
        hi - lo <= 1e-15 && break
    end
    return (lo + hi) / 2
end

"The Kendall return period, in years, of a day with joint value `c` (manual, Step 4)."
return_period_years(C::Archimedean, c::Float64) = 1 / (365.25 * (1 - kendall(C, c)))

# The return period of a day at the joint-extreme threshold, about 20 days
const THRESHOLD_RETURN_PERIOD = 1 / (365.25 * (1 - JOINT_EXTREME_LEVEL))

# Return periods are capped here in the severity: beyond about three times
# the 30-year baseline they come from the fitted tails alone
const SEVERITY_CAP_YEARS = 100.0

"""
    severity(T) -> Float64

The severity of a cell-day in joint extreme with return period `T` years:
1 + log10(T / THRESHOLD_RETURN_PERIOD), with `T` held between the threshold
and SEVERITY_CAP_YEARS. Every extreme cell-day counts at least 1, and a
100-year day about 4.26 (manual, Step 4).
"""
severity(T::Real) = 1 + log10(clamp(T, THRESHOLD_RETURN_PERIOD, SEVERITY_CAP_YEARS) /
                              THRESHOLD_RETURN_PERIOD)

const COPULA_FAMILIES = (:clayton => Copulas.ClaytonCopula, :frank => Copulas.FrankCopula,
                         :gumbel => Copulas.GumbelCopula, :joe => Copulas.JoeCopula)

# The largest θ searched. Every family is then close to complete dependence
# (Kendall's τ of 0.98 for Frank, above 0.99 for the others), and the Frank
# Kendall distribution stays within floating-point range.
const THETA_MAX = 200.0
# The smallest step from a bound of θ, or from independence, searched.
const THETA_STEP = 1e-6
# Points of the coarse scan of θ before it is refined.
const THETA_GRID = 24

"""
    theta_range(family, d) -> (θ, lo, hi)

The values of θ searched for a family in dimension `d`: θ(x) for x in
[lo, hi]. The whole range Copulas.jl allows is covered, up to `THETA_MAX`:
θ > -1/(d - 1) for Clayton, any θ for Frank in two dimensions and θ ≥ 0 in
more, θ ≥ 1 for Gumbel and Joe. On x the likelihood varies about evenly from
near independence to near complete dependence.
"""
function theta_range(family::Symbol, d::Int)
    if family === :clayton
        b = 1 / (d - 1)
        return (x -> exp(x) - b, log(THETA_STEP), log(THETA_MAX + b))
    elseif family === :frank && d == 2
        return (sinh, -asinh(THETA_MAX), asinh(THETA_MAX))
    elseif family === :frank
        return (exp, log(THETA_STEP), log(THETA_MAX))
    elseif family === :gumbel || family === :joe
        return (x -> 1 + exp(x), log(THETA_STEP), log(THETA_MAX - 1))
    end
    error("Unknown copula family $family")
end

"""
    brent_minimum(f, a, b, x, fx; tol = 1e-8) -> (x, f(x))

The minimum of `f` on [a, b] by Brent's method, starting from a point `x` in
[a, b] where f is `fx` and no higher than at a and b: parabolic interpolation,
with a golden-section step whenever the parabola cannot be trusted.
"""
function brent_minimum(f, a::Float64, b::Float64, x::Float64, fx::Float64;
                       tol::Float64 = 1e-8)
    g = (3 - sqrt(5)) / 2
    w = v = x
    fw = fv = fx
    d = e = 0.0
    for _ in 1:200
        m = (a + b) / 2
        tol1 = tol * abs(x) + 1e-10
        tol2 = 2tol1
        abs(x - m) <= tol2 - (b - a) / 2 && break
        golden = true
        if abs(e) > tol1
            r = (x - w) * (fx - fv)
            q = (x - v) * (fx - fw)
            p = (x - v) * q - (x - w) * r
            q = 2(q - r)
            q > 0 ? (p = -p) : (q = -q)
            if abs(p) < abs(q * e / 2) && p > q * (a - x) && p < q * (b - x)
                e, d = d, p / q
                u = x + d
                (u - a < tol2 || b - u < tol2) && (d = x < m ? tol1 : -tol1)
                golden = false
            end
        end
        if golden
            e = x < m ? b - x : a - x
            d = g * e
        end
        u = abs(d) >= tol1 ? x + d : x + (d > 0 ? tol1 : -tol1)
        fu = f(u)
        if fu <= fx
            u < x ? (b = x) : (a = x)
            v, fv, w, fw, x, fx = w, fw, x, fx, u, fu
        else
            u < x ? (a = u) : (b = u)
            if fu <= fw || w == x
                v, fv, w, fw = w, fw, u, fu
            elseif fu <= fv || v == x || v == w
                v, fv = u, fu
            end
        end
    end
    return x, fx
end

"The coordinate x of `theta_range` at which a family takes the value θ, kept within the range searched."
function theta_coordinate(family::Symbol, d::Int, θ::Float64)
    _, lo, hi = theta_range(family, d)
    x = if family === :clayton
        log(max(θ + 1 / (d - 1), THETA_STEP))
    elseif family === :frank && d == 2
        asinh(θ)
    elseif family === :frank
        log(max(θ, THETA_STEP))
    else
        log(max(θ - 1, THETA_STEP))
    end
    return clamp(x, lo, hi)
end

# log(1 - eˣ) for x < 0, and log(eʸ - 1) for y > 0, accurate at both ends
log1mexp(x::Float64) = x < -0.6931471805599453 ? log1p(-exp(x)) : log(-expm1(x))
logexpm1(y::Float64) = y > 18 ? y + log1p(-exp(-y)) : log(expm1(y))
# log|e^(-v) - 1| and log|eᵛ - 1| for v of either sign
log_abs_expm1_neg(v::Float64) = v > 0 ? log1mexp(-v) : logexpm1(-v)
log_abs_expm1(v::Float64) = v > 0 ? logexpm1(v) : log1mexp(v)

"""
    copula_loglikelihood(family, θ, U) -> Float64

The log-likelihood of an Archimedean copula for `U` (indicators × days, 2 to
4 indicators), equal to Copulas.jl's but in closed form and without
allocating. The density of an Archimedean copula with generator ψ is

    c(u) = |ψ⁽ᵈ⁾(s)| Πᵢ |(ψ⁻¹)'(uᵢ)|,  s = Σᵢ ψ⁻¹(uᵢ),

with the derivative ψ⁽ᵈ⁾ written out for each family; for Gumbel and Joe it
is a polynomial with positive coefficients (Hofert et al., 2012), summed in
logs. -Inf if a day lies outside the copula's support.
"""
function copula_loglikelihood(family::Symbol, θ::Float64, U::AbstractMatrix{Float64})
    d = size(U, 1)
    2 <= d <= 4 || error("The copula likelihood is written out for 2 to 4 indicators, not $d")
    family in (:clayton, :frank) && iszero(θ) && return 0.0  # independence
    ll = 0.0
    if family === :clayton
        c0 = 0.0
        for k in 1:d-1
            c0 += log1p(k * θ)
        end
        g = 1 / θ + d
        @inbounds for j in axes(U, 2)
            # log(1 + θs), where 1 + θs = Σᵢ uᵢ^-θ - (d - 1)
            amax = -Inf
            slogu = 0.0
            for i in 1:d
                lu = log(U[i, j])
                slogu += lu
                amax = max(amax, -θ * lu)
            end
            L = if amax <= 50
                y = 0.0
                for i in 1:d
                    y += expm1(-θ * log(U[i, j]))
                end
                y > -1 ? log1p(y) : -Inf
            else
                t = -(d - 1) * exp(-amax)
                for i in 1:d
                    t += exp(-θ * log(U[i, j]) - amax)
                end
                amax + log(t)
            end
            isfinite(L) || return -Inf
            ll += c0 - g * L - (θ + 1) * slogu
        end
    elseif family === :frank
        lt = log(abs(θ))
        le = log_abs_expm1_neg(θ)
        @inbounds for j in axes(U, 2)
            s = 0.0
            dpsi = 0.0
            for i in 1:d
                u = U[i, j]
                s += le - log_abs_expm1_neg(θ * u)
                dpsi += lt - log_abs_expm1(θ * u)
            end
            z = -expm1(-θ) * exp(-s)
            one_minus_z = -expm1(-s) + exp(-θ - s)
            q = d == 2 ? 1.0 : d == 3 ? 1 + z : 1 + 4z + z^2
            ll += -lt + (le - s) + log(q) - d * log(one_minus_z) + dpsi
        end
    elseif family === :gumbel
        a = 1 / θ
        # Coefficient of xᵏ, k = 1…d, in sᵈ |ψ⁽ᵈ⁾(s)| / ψ(s) with x = s^(1/θ)
        c = d == 2 ? (a * (1 - a), a^2, 0.0, 0.0) :
            d == 3 ? (a * (1 - a) * (2 - a), 3a^2 * (1 - a), a^3, 0.0) :
                     (a * (1 - a) * (2 - a) * (3 - a), a^2 * (1 - a) * (11 - 7a), 6a^3 * (1 - a), a^4)
        @inbounds for j in axes(U, 2)
            # log s with s = Σᵢ (-log uᵢ)^θ, summed in logs
            m = -Inf
            dpsi = 0.0
            for i in 1:d
                u = U[i, j]
                l = log(-log(u))
                m = max(m, θ * l)
                dpsi += log(θ) + (θ - 1) * l - log(u)
            end
            t = 0.0
            for i in 1:d
                t += exp(θ * log(-log(U[i, j])) - m)
            end
            ls = m + log(t)
            x = exp(a * ls)
            p = 0.0
            for k in d:-1:1
                p = (p + c[k]) * x
            end
            ll += -x - d * ls + log(p) + dpsi
        end
    elseif family === :joe
        α = 1 / θ
        # Coefficient of xᵏ, k = 1…d, in |ψ⁽ᵈ⁾(s)| / (α zᵅ) with z = 1 - e⁻ˢ and
        # x = e⁻ˢ / z: the Stirling number S(d, k) times (1 - α)(2 - α)…(k - 1 - α)
        coef = d == 2 ? (1.0, 1 - α, 0.0, 0.0) :
               d == 3 ? (1.0, 3(1 - α), (2 - α) * (1 - α), 0.0) :
                        (1.0, 7(1 - α), 6(2 - α) * (1 - α), (3 - α) * (2 - α) * (1 - α))
        lcoef = map(c -> c > 0 ? log(c) : -Inf, coef)
        @inbounds for j in axes(U, 2)
            # log s with s = Σᵢ -log(1 - (1 - uᵢ)^θ), summed in logs
            m = -Inf
            dpsi = 0.0
            for i in 1:d
                l1u = log1p(-U[i, j])
                lv = θ * l1u
                lpsi = lv < -30 ? lv : log(-log1mexp(lv))
                m = max(m, lpsi)
                dpsi += log(θ) + lv - l1u - log1mexp(lv)
            end
            t = 0.0
            for i in 1:d
                lv = θ * log1p(-U[i, j])
                lpsi = lv < -30 ? lv : log(-log1mexp(lv))
                t += exp(lpsi - m)
            end
            ls = m + log(t)
            s = exp(ls)
            lz = s > 1e-8 ? log(-expm1(-s)) : ls + log1p(-s / 2)
            lx = s > 30 ? -s : s > 1e-8 ? -log(expm1(s)) : -ls - log1p(s / 2)
            # log of Σₖ coefₖ xᵏ, summed in logs because x can be huge or tiny
            mp = -Inf
            for k in 1:d
                mp = max(mp, lcoef[k] + k * lx)
            end
            sp = 0.0
            for k in 1:d
                sp += exp(lcoef[k] + k * lx - mp)
            end
            ll += log(α) + α * lz + mp + log(sp) + dpsi
        end
    else
        error("Unknown copula family $family")
    end
    return isnan(ll) ? -Inf : ll
end

"""
    fit_theta(family, U; start = NaN) -> (θ, loglikelihood)

The maximum-likelihood θ of one family for `U` (indicators × days, on the
probability scale), with the likelihood of `copula_loglikelihood`. θ is
scanned on a coarse grid over its whole range, then refined by Brent's method
between the grid points next to the best one. Given a `start`, such as the θ
of the neighbouring calendar day, the search instead brackets the maximum by
steps outward from it, and falls back to the grid if that fails. Copulas.jl's
own fit is not used: on ERA5 data its quasi-Newton search often stopped at
independence, or ran out of iterations far from the optimum.
"""
function fit_theta(family::Symbol, U::AbstractMatrix{Float64}; start::Float64 = NaN)
    d = size(U, 1)
    θ, lo, hi = theta_range(family, d)
    nll(x) = (ll = copula_loglikelihood(family, θ(x), U); isfinite(ll) ? -ll : Inf)
    h = (hi - lo) / (THETA_GRID - 1)
    if isfinite(start)
        x = theta_coordinate(family, d, start)
        fx = nll(x)
        step = h / 8
        for _ in 1:8
            isfinite(fx) || break
            a, b = max(x - step, lo), min(x + step, hi)
            fa, fb = nll(a), nll(b)
            if fx <= fa && fx <= fb
                x, v = brent_minimum(nll, a, b, x, fx)
                return θ(x), -v
            end
            fa < fb ? ((x, fx) = (a, fa)) : ((x, fx) = (b, fb))
            step *= 2
        end
    end
    xs = range(lo, hi; length = THETA_GRID)
    vals = map(nll, xs)
    i = argmin(vals)
    isfinite(vals[i]) || return (NaN, -Inf)
    x, v = brent_minimum(nll, xs[max(i - 1, 1)], xs[min(i + 1, end)], xs[i], vals[i])
    return θ(x), -v
end

"""
    fit_families(U; starts = nothing) -> (copula, thetas)

Fit the four Archimedean families to `U` (`fit_theta`) and return the most
likely as an `Archimedean`, with the θ of every family in the order of
`COPULA_FAMILIES`. `starts`, if given, holds a starting θ for each family.
"""
function fit_families(U::AbstractMatrix{Float64}; starts = nothing)
    best = nothing
    best_ll = -Inf
    thetas = fill(NaN, length(COPULA_FAMILIES))
    for (k, (family, _)) in enumerate(COPULA_FAMILIES)
        θ, ll = fit_theta(family, U; start = starts === nothing ? NaN : starts[k])
        thetas[k] = θ
        if isfinite(ll) && ll > best_ll
            best, best_ll = Archimedean(family, θ, size(U, 1)), ll
        end
    end
    best === nothing && error("No copula family could be fitted to $(size(U, 2)) days")
    return best, thetas
end

"""
    fit_copula(U) -> Archimedean

Fit the four Archimedean families to `U` (indicators × days, on the
probability scale) by maximum likelihood (`fit_theta`), and keep the most
likely. Each family has one parameter, so that is also the lowest AIC.
"""
fit_copula(U::AbstractMatrix{Float64}) = first(fit_families(U))

# ---------------------------------------------------------------------------
# Fits for one event type and one cell
# ---------------------------------------------------------------------------

"""
    EventFit

An event type's fit in one cell, on one baseline reference. `used` lists the
positions, among the type's indicators, of those in the copula, with their
marginals and whether each is reversed. A day is a joint extreme when its
joint value is above `threshold`. With `has_extremes` false the cell has no
extremes of the type on this reference, because a precondition is absent.
`thetas` holds the fitted θ of every copula family (empty with fewer than two
indicators), the starting point for the neighbouring calendar day.
"""
struct EventFit
    has_extremes::Bool
    used::Vector{Int}
    marginals::Vector{Marginal}
    reversed::Vector{Bool}
    copula::Archimedean
    threshold::Float64
    thetas::Vector{Float64}
end

const NO_EXTREMES = EventFit(false, Int[], Marginal[], Bool[], Archimedean(:single, NaN, 0), Inf,
                             Float64[])

"""
    fit_event(e, X, V; previous = nothing) -> EventFit

Stage 2 for one event type, cell and baseline reference. Column j of `X`
holds the type's j-th indicator on the reference days, and column j of `V`
the uniform draws that spread its tied values. `previous`, the fit of the
neighbouring calendar day, gives the copula search its starting θ when it
used the same indicators.
"""
function fit_event(e::EventType, X::AbstractMatrix{<:Real}, V::AbstractMatrix{Float64};
                   previous::Union{Nothing, EventFit} = nothing)
    kept = Int[]
    for (j, ei) in enumerate(e.indicators)
        value, others = most_common(view(X, :, j))
        if others >= MIN_INFORMATIVE_DAYS
            push!(kept, j)
        elseif ei.required && !(value > 0)
            # A precondition that is almost always absent, such as snow for
            # Avalanche. One that never varies from a non-zero value, such as
            # snow depth on a glacier, is always met and is just left out.
            return NO_EXTREMES
        end
    end
    isempty(kept) && return NO_EXTREMES
    rows = [r for r in axes(X, 1) if all(j -> !isnan(X[r, j]), kept)]
    marginals = [fit_marginal(e.indicators[j].indicator, Float64.(X[rows, j])) for j in kept]
    reversed = [e.indicators[j].direction === :low for j in kept]
    U = Matrix{Float64}(undef, length(kept), length(rows))
    for (a, j) in enumerate(kept), (b, r) in enumerate(rows)
        U[a, b] = pit(marginals[a], X[r, j], V[r, j], reversed[a])
    end
    if length(kept) == 1
        C, thetas = Archimedean(:single, NaN, 1), Float64[]
    else
        warm = previous !== nothing && previous.used == kept && !isempty(previous.thetas)
        C, thetas = fit_families(U; starts = warm ? previous.thetas : nothing)
    end
    return EventFit(true, kept, marginals, reversed, C, kendall_quantile(C, JOINT_EXTREME_LEVEL),
                    thetas)
end

"Day of the year on a 366-day calendar, so 29 February is day 60 in every year."
calendar_day(d::Date) = dayofyear(Date(2000, month(d), day(d)))

"Distance in days between two days of the 366-day calendar, across the new year."
calendar_distance(a::Int, b::Int) = (δ = abs(a - b); min(δ, 366 - δ))

"Positions of the days, given by their calendar days, in the time-of-year window of calendar day `c`."
season_rows(cdays::AbstractVector{Int}, c::Int) =
    findall(k -> calendar_distance(k, c) <= SEASON_HALF_WIDTH, cdays)

"""
    fit_cell(series, draws, dates; baseline = BASELINE_YEARS) -> Dict{String, Vector{EventFit}}

Stage 2 for one grid cell. `series` maps each indicator's name to its daily
values on `dates` (stage 1), and `draws` maps it to the draws of `tie_draws`.
Each event type gets one fit on a whole-year reference, or 366 on a
time-of-year reference, one per calendar day, in calendar order so that each
day's copula search starts from the previous day's θ.
"""
function fit_cell(series::AbstractDict, draws::AbstractDict, dates::Vector{Date};
                  baseline::UnitRange{Int} = BASELINE_YEARS)
    base = findall(d -> year(d) in baseline, dates)
    cdays = calendar_day.(dates[base])
    fits = Dict{String, Vector{EventFit}}()
    for e in EVENT_TYPES
        names = [ei.indicator.name for ei in e.indicators]
        X = reduce(hcat, [series[n][base] for n in names])
        V = reduce(hcat, [draws[n][base] for n in names])
        fits[e.name] = if e.reference === :whole_year
            [fit_event(e, X, V)]
        else
            day_fits = EventFit[]
            for c in 1:366
                rows = season_rows(cdays, c)
                push!(day_fits, fit_event(e, view(X, rows, :), view(V, rows, :);
                                          previous = isempty(day_fits) ? nothing : day_fits[end]))
            end
            day_fits
        end
    end
    return fits
end

# ---------------------------------------------------------------------------
# Stage 3: joint extremes, return periods and national values (manual, Step 4)
# ---------------------------------------------------------------------------

"""
    classify_cell(fits, series, draws, dates, days) -> Dict{String, NamedTuple}

Stage 3 for one grid cell, on the days at positions `days` of `dates`. For
each event type it gives `extreme`, whether each day is a joint extreme, and
`T`, each day's Kendall return period in years, NaN where the type cannot
occur that day (manual, Step 4).
"""
function classify_cell(fits::AbstractDict, series::AbstractDict, draws::AbstractDict,
                       dates::Vector{Date}, days::AbstractVector{Int})
    cdays = [calendar_day(dates[d]) for d in days]
    out = Dict{String, NamedTuple{(:extreme, :T), Tuple{BitVector, Vector{Float64}}}}()
    for e in EVENT_TYPES
        names = [ei.indicator.name for ei in e.indicators]
        extreme = falses(length(days))
        T = fill(NaN, length(days))
        u = Vector{Float64}(undef, length(names))
        for (k, d) in enumerate(days)
            f = e.reference === :whole_year ? fits[e.name][1] : fits[e.name][cdays[k]]
            f.has_extremes || continue
            m = length(f.used)
            complete = true
            for a in 1:m
                name = names[f.used[a]]
                x = series[name][d]
                if isnan(x)
                    complete = false
                    break
                end
                u[a] = pit(f.marginals[a], x, draws[name][d], f.reversed[a])
            end
            complete || continue
            c = joint_value(f.copula, view(u, 1:m))
            extreme[k] = c > f.threshold
            T[k] = return_period_years(f.copula, c)
        end
        out[e.name] = (extreme = extreme, T = T)
    end
    return out
end

"""
    band_partials(results, shares, dates, days) -> (daily, peak)

A band's share of the national values. `results` holds `classify_cell`'s
output for each cell, and `shares` each cell's countries, as pairs of country
code and the cell's area weight in that country; a cell on a border counts for
each of its countries. `daily` has the area in joint extreme per country, day
and event type, only where it is above zero, and that area weighted by each
cell-day's `severity`; `peak` has the highest return
period per country, year and event type, over every cell the country shares
in, only where one is defined.
"""
function band_partials(results::AbstractVector, shares::AbstractVector,
                       dates::Vector{Date}, days::AbstractVector{Int})
    n = length(days)
    day_years = year.(dates[days])
    years = unique(day_years)
    year_index = day_years .- first(years) .+ 1
    acc = Dict{Tuple{String, String}, NTuple{3, Vector{Float64}}}()
    for (k, res) in enumerate(results), (country, a) in shares[k], e in EVENT_TYPES
        area, severe, peak = get!(() -> (zeros(n), zeros(n), fill(NaN, length(years))),
                                  acc, (country, e.name))
        r = res[e.name]
        @inbounds for t in 1:n
            if r.extreme[t]
                area[t] += a
                severe[t] += a * severity(r.T[t])
            end
            T = r.T[t]
            # Highest defined return period; true also while the peak is NaN
            if !isnan(T) && !(T <= peak[year_index[t]])
                peak[year_index[t]] = T
            end
        end
    end
    daily = DataFrame(country_code = String[], date = Date[], event_type = String[],
                      extreme_area = Float64[], severity_area = Float64[])
    peak = DataFrame(country_code = String[], year = Int[], event_type = String[],
                     peak_return_period_years = Float64[])
    for ((country, etype), (area, severe, peaks)) in sort!(collect(acc); by = first)
        for t in 1:n
            area[t] > 0 && push!(daily, (country, dates[days[t]], etype, area[t], severe[t]))
        end
        for (i, y) in enumerate(years)
            isnan(peaks[i]) || push!(peak, (country, y, etype, peaks[i]))
        end
    end
    return daily, peak
end

sql_path(path::String) = "'" * replace(path, "'" => "''") * "'"

function write_parquet(df::DataFrame, path::String)
    con = DuckDB.DB()
    try
        DuckDB.register_data_frame(con, df, "t")
        DBInterface.execute(con, "COPY t TO $(sql_path(path)) (FORMAT parquet)")
    finally
        DBInterface.close!(con)
    end
end

band_name(rows::UnitRange{Int}) = "band_$(first(rows))-$(last(rows))"
band_done(out_dir::String, rows::UnitRange{Int}) = isfile(joinpath(out_dir, band_name(rows) * ".done"))

# A band's cells are fitted and saved in chunks of this many, so that a run
# that stops loses at most the chunk in progress in each band being worked on
# (about 10 minutes on 6 threads), plus the band's reading (about 12 minutes).
const CHUNK_CELLS = 200

chunk_name(r::UnitRange{Int}) = "cells_$(first(r))-$(last(r))"
chunk_done(dir::String, r::UnitRange{Int}) = isfile(joinpath(dir, chunk_name(r) * ".done"))
cell_chunks(n::Int, size::Int) = [i:min(i + size - 1, n) for i in 1:size:n]

"""
    run_band(grid_dir, out_dir, rows, cells, shares;
             years = RECORD_YEARS, baseline = BASELINE_YEARS, main = MAIN_YEARS,
             chunk_cells = CHUNK_CELLS) -> Bool

All three stages for the cells of one latitude band (`rows`), with each cell's
countries and area weights in them (`shares`, as in `band_partials`). The cells are taken in chunks of `chunk_cells`;
each chunk's two tables of `band_partials` go to Parquet files in the band's
folder of `out_dir`, followed by a `.done` marker for the chunk, and a marker
for the band once every chunk is done. A band already done is skipped, and
`false` returned; otherwise only the chunks not yet done are computed. Cells
are fitted in parallel on Julia's threads.
"""
function run_band(grid_dir::String, out_dir::String, rows::UnitRange{Int},
                  cells::Vector{CartesianIndex{2}}, shares::AbstractVector;
                  years::UnitRange{Int} = RECORD_YEARS,
                  baseline::UnitRange{Int} = BASELINE_YEARS,
                  main::UnitRange{Int} = MAIN_YEARS, chunk_cells::Int = CHUNK_CELLS)
    band_done(out_dir, rows) && return false
    dir = joinpath(out_dir, band_name(rows))
    mkpath(dir)
    started = time()
    todo = [r for r in cell_chunks(length(cells), chunk_cells) if !chunk_done(dir, r)]
    if !isempty(todo)
        logmsg("Rows $rows: $(sum(length, todo)) of $(length(cells)) cells to do.")
        dates, indicators = band_indicators(grid_dir, years, rows, cells)
        days = findall(d -> year(d) in main, dates)
        for r in todo
            results = Vector{Any}(undef, length(r))
            Threads.@threads :dynamic for i in eachindex(r)
                k = r[i]
                cell = cells[k]
                try
                    series = Dict(name => view(m, :, k) for (name, m) in indicators)
                    draws = tie_draws(cell, length(dates))
                    fits = fit_cell(series, draws, dates; baseline)
                    results[i] = classify_cell(fits, series, draws, dates, days)
                catch err
                    err isa InterruptException && rethrow()
                    logmsg("Rows $rows: cell (lon $(cell[1]), lat $(cell[2])) failed.")
                    rethrow()
                end
            end
            daily, peak = band_partials(results, shares[r], dates, days)
            base = joinpath(dir, chunk_name(r))
            for (df, suffix) in ((daily, "_daily.parquet"), (peak, "_peak.parquet"))
                write_parquet(df, base * suffix * ".tmp")
                mv(base * suffix * ".tmp", base * suffix; force = true)
            end
            touch(base * ".done")
            logmsg("Rows $rows: cells $(first(r))-$(last(r)) of $(length(cells)) saved.")
        end
    end
    touch(joinpath(out_dir, band_name(rows) * ".done"))
    logmsg("Rows $rows: done in $(round((time() - started) / 60; digits = 1)) min.")
    return true
end

"""
    land_bands(grid_dir; band_rows = 4) -> (bands, assignment)

The latitude bands of `band_rows` grid rows that hold land cells, each as a
named tuple of its `rows`, its `cells` and their `shares` (each cell's
countries and area weights in them), from the assignment of grid cells to
countries on the map shared with damage and exposure (also returned).
"""
function land_bands(grid_dir::String; band_rows::Int = 4)
    first_grid = grid_path(grid_dir, first(all_sources()), first(RECORD_YEARS))
    assignment = get_unit_assignment(first_grid)
    n_lat = NCDataset(ds -> length(ds["latitude"]), first_grid)
    cell_shares = Dict{CartesianIndex{2}, Vector{Pair{String, Float64}}}()
    for code in sort!(collect(keys(assignment)))
        v = assignment[code]
        for (c, w) in zip(v.cells, v.weights)
            push!(get!(Vector{Pair{String, Float64}}, cell_shares, c), code => w)
        end
    end
    bands = NamedTuple[]
    for r in 1:band_rows:n_lat
        rows = r:min(r + band_rows - 1, n_lat)
        cells = sort!([c for c in keys(cell_shares) if c[2] in rows])
        isempty(cells) && continue
        push!(bands, (rows = rows, cells = cells, shares = [cell_shares[c] for c in cells]))
    end
    return bands, assignment
end

"""
    claim_band(out_dir, rows, run_id) -> Bool

Claim a band for this process within the run `run_id`: true for the first
process of the run to ask, false for every other. A claim is a folder, whose
creation succeeds only once. A new run, after a stop, has a new id, so
claims left by processes that stopped do not block it.
"""
function claim_band(out_dir::String, rows::UnitRange{Int}, run_id::String)
    dir = joinpath(out_dir, "claims", run_id)
    mkpath(dir)
    try
        mkdir(joinpath(dir, band_name(rows)))
        return true
    catch err
        err isa Base.IOError && ispath(joinpath(dir, band_name(rows))) && return false
        rethrow()
    end
end

"""
    run_bands(run_id; grid_dir = GRID_DIR, out_dir = BANDS_DIR, band_rows = 4) -> Int

One of the processes of a run: work through the land bands not yet done,
largest first, taking each one no other process of the run `run_id` has
claimed. Several processes started with the same `run_id` share the bands
between them (see compute_hazard_national.sh). Returns the number of bands
this process worked on.
"""
function run_bands(run_id::String; grid_dir::String = GRID_DIR, out_dir::String = BANDS_DIR,
                   band_rows::Int = 4)
    bands, _ = land_bands(grid_dir; band_rows)
    sort!(bands; by = b -> length(b.cells), rev = true)
    n = 0
    for b in bands
        band_done(out_dir, b.rows) && continue
        claim_band(out_dir, b.rows, run_id) || continue
        run_band(grid_dir, out_dir, b.rows, b.cells, b.shares)
        n += 1
    end
    left = count(b -> !band_done(out_dir, b.rows), bands)
    logmsg("Worked on $n bands; $left of $(length(bands)) bands not done yet.")
    return n
end

"""
    combine_bands(out_dir, bands, country_areas; main = MAIN_YEARS) -> DataFrame

The national values (manual, Step 4) from the checkpoints of every band in
`bands`, which must all be done. `country_areas` has each country's code and
total area weight A, the sum of its cells' area weights in it. One row per country, year of `main`
and event type, with `extreme_area_days`, `severity_area_days`, `peak_extent`
and `peak_return_period_years` (missing where the type cannot occur).
"""
function combine_bands(out_dir::String, bands::AbstractVector{UnitRange{Int}},
                       country_areas::DataFrame; main::UnitRange{Int} = MAIN_YEARS)
    missing_bands = [b for b in bands if !band_done(out_dir, b)]
    isempty(missing_bands) ||
        error("$(length(missing_bands)) bands are not done yet, first $(first(missing_bands))")
    grid = DataFrame(
        [(country_code = r.country_code, year = y, event_type = e.name, area = r.area)
         for r in eachrow(country_areas) for y in main for e in EVENT_TYPES])
    files(suffix) = "[" * join((sql_path(joinpath(out_dir, band_name(b), "*" * suffix))
                                for b in bands), ", ") * "]"
    con = DuckDB.DB()
    try
        DuckDB.register_data_frame(con, grid, "grid")
        return DataFrame(DBInterface.execute(con, """
            WITH day_area AS (
                SELECT country_code, date, event_type, sum(extreme_area) AS area,
                       sum(severity_area) AS severity
                FROM read_parquet($(files("_daily.parquet")))
                GROUP BY ALL),
            year_area AS (
                SELECT country_code, year(date) AS year, event_type,
                       sum(area) AS area_days, sum(severity) AS severity_days,
                       max(area) AS peak_area
                FROM day_area
                GROUP BY ALL),
            year_peak AS (
                SELECT country_code, year, event_type,
                       max(peak_return_period_years) AS peak_return_period_years
                FROM read_parquet($(files("_peak.parquet")))
                GROUP BY ALL)
            SELECT g.country_code, g.year, g.event_type,
                   coalesce(a.area_days, 0) / g.area AS extreme_area_days,
                   coalesce(a.severity_days, 0) / g.area AS severity_area_days,
                   coalesce(a.peak_area, 0) / g.area AS peak_extent,
                   p.peak_return_period_years
            FROM grid g
            LEFT JOIN year_area a USING (country_code, year, event_type)
            LEFT JOIN year_peak p USING (country_code, year, event_type)
            ORDER BY g.country_code, g.year, g.event_type
            """))
    finally
        DBInterface.close!(con)
    end
end

"""
    hazard_country_year(; grid_dir = GRID_DIR, out_dir = BANDS_DIR, band_rows = 4) -> DataFrame

The national values from the checkpoints of every land band, which
`run_bands` must have completed first (see compute_hazard_national.sh).
Errors if any band is not done.
"""
function hazard_country_year(; grid_dir::String = GRID_DIR, out_dir::String = BANDS_DIR,
                             band_rows::Int = 4)
    bands, assignment = land_bands(grid_dir; band_rows)
    country_areas = DataFrame(country_code = collect(keys(assignment)),
                              area = [sum(v.weights) for v in values(assignment)])
    return combine_bands(out_dir, [b.rows for b in bands], country_areas)
end

end # module HazardTransform
