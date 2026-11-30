# ![DatAdapt_logo](logo/DatAdapt_logo_vsmall.png) Open Data Project on Global Endogenous Climate Adaptation (DatAdapt)

[![DOI](https://img.shields.io/badge/DOI-10.17605%2FOSF.IO%2FDWH98-blue.svg)](https://doi.org/10.17605/OSF.IO/DWH98)
[![Documentation](https://img.shields.io/badge/docs-website-green.svg)](https://open-and-sustainable.github.io/datadapt/)

DatAdapt provides country-level data on three variables, from 1980 to 2025:

- **hazard**: how often, how widely and how severely eight types of climate-related hazard struck each country in each year, from the ERA5 reanalysis;
- **damage**: the disasters recorded in EM-DAT and their human and economic losses;
- **exposure**: population, area and economy, from the World Bank's World Development Indicators, and capital stock, from the Penn World Table.

The [documentation](https://open-and-sustainable.github.io/datadapt/) describes every table, how it is made and its limitations.

## Data
The data come in two DuckDB databases, `raw/DatAdapt.duckdb` and `processed/DatAdapt.duckdb`, distributed separately from the code in the dataset repository [DatAdapt-database](https://git.nilu.no/ribo/DatAdapt-database), which the pipeline expects in the root of this repository. EM-DAT's raw records are not included, because its licence does not allow redistributing them; the [documentation](https://open-and-sustainable.github.io/datadapt/raw/damage.html) gives the steps to build them.

## Running the pipeline
The pipeline is a Julia project. From the repository root:

1. `fetch_data.sh` fetches the raw data;
2. `compute_hazard_national.sh` computes the raw hazard table from the ERA5 grids;
3. `transform_data.sh` makes the processed tables.

The [documentation](https://open-and-sustainable.github.io/datadapt/) gives what each source needs.

## Citation
If you use DatAdapt, please cite it as:

Boero, R. (2024). *Open Data Project on Global Endogenous Climate Adaptation (DatAdapt)* [Dataset]. OSF. https://doi.org/10.17605/OSF.IO/DWH98

```bibtex
@misc{boero2024datadapt,
  author    = {Boero, Riccardo},
  title     = {Open Data Project on Global Endogenous Climate Adaptation (DatAdapt)},
  year      = {2024},
  publisher = {OSF},
  doi       = {10.17605/OSF.IO/DWH98},
  url       = {https://doi.org/10.17605/OSF.IO/DWH98}
}
```

## Data sources
- **Hazard:** Copernicus Climate Change Service, Climate Data Store (2024): ERA5 post-processed daily statistics on single levels from 1940 to present. Copernicus Climate Change Service (C3S) Climate Data Store (CDS). https://doi.org/10.24381/cds.4991cf48 (accessed in 2026). Licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- **Damage:** Emergency Events Database (EM-DAT), UCLouvain / CRED, Brussels, Belgium, version 2026-07-17, accessed on 2026-07-20, https://www.emdat.be/. Delforge, D., Wathelet, V., Below, R., Lanfredi Sofia, C., Tonnelier, M., van Loenhout, J. A. F., & Speybroeck, N. (2025). EM-DAT: The Emergency Events Database. *International Journal of Disaster Risk Reduction*, 124, 105509. https://doi.org/10.1016/j.ijdrr.2025.105509
- **Damage and exposure (population and life expectancy by age):** United Nations, Department of Economic and Social Affairs, Population Division (2024). *World Population Prospects 2024, Online Edition*. https://population.un.org/wpp/ (accessed on 2026-11-26). Licensed under [CC BY 3.0 IGO](https://creativecommons.org/licenses/by/3.0/igo/).
- **Exposure:** The World Bank: World Development Indicators, https://datatopics.worldbank.org/world-development-indicators/ (accessed on 2026-07-21; GDP in constant 2015 US$ on 2026-11-28). Licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
- **Exposure (capital stock) and PPP conversion:** Groningen Growth and Development Centre (2025). *Penn World Table version 11.0*. DataverseNL. https://doi.org/10.34894/FABVLR (accessed on 2026-11-27). Licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Feenstra, R. C., Inklaar, R., & Timmer, M. P. (2015). The Next Generation of the Penn World Table. *American Economic Review*, 105(10), 3150–3182. https://doi.org/10.1257/aer.20130954
- **Country definitions:** GADM (2022). *GADM database of Global Administrative Areas, version 4.1*. https://gadm.org/ (accessed on 2026-11-19). Free for academic and other non-commercial use; redistribution is not allowed without prior permission ([GADM licence](https://gadm.org/license.html)), so GADM's data are not included in this repository or in the resulting data.

## License
The software in this repository is licensed under the [MIT license](LICENSE).

The resulting data is licensed under the [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/) license.
Generated using Copernicus Climate Change Service information 2026. Neither the European Commission nor ECMWF is responsible for any use that may be made of the Copernicus information or data it contains.
