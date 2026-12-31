# Data source and acquisition

**Source:** Sturmberg, Bjorn (Australian National University). *Five-minute resolution electricity data from households on the NSW South Coast*, version associated with DOI [10.5281/zenodo.13564093](https://doi.org/10.5281/zenodo.13564093). Source record: https://zenodo.org/records/13564093.

Download `SuRF-property_1.csv` through `SuRF-property_9.csv` from the record individually. Save unchanged under `data/raw/`. Do not substitute other properties or versions. The study uses the first nine files from the larger source collection. The raw data are not included in the delivery archive; this keeps repository size down and avoids republishing individual traces unnecessarily.

The source documentation is associated with the Zenodo record. The previous source review identified Creative Commons Attribution 4.0; the record itself could not be reopened to independently reconfirm its licence in this final audit. Before public redistribution, verify the current record's licence and any associated terms, preserve attribution and identify transformations. The root gitignore excludes raw and household-level hourly data by default. The derived hourly file in the private delivery is provided for reproduction, not an instruction to publish household traces. Do not attempt to identify households.

## Data contract

| Field | Meaning |
|---|---|
| interval_start | Local Sydney interval-start timestamp; five-minute spacing |
| demand | Household reported demand power (kW); not verified net grid import |
| hot_water, air_con | Reported appliance/component power channels (kW), if available |
| solar | Reported solar power (kW); negative values indicate generation where recorded |
| property_id | Integer obtained from the source filename |

Missing channels are not assumed zero. Timestamp conversion resolves repeated autumn clock hours in original file order, then stores UTC. See Notebook 01 and methodology for completeness, quality screens and output schema.

This document is newly reconstructed from the source record and the available data; the user's existing local source_readme.md was not supplied for comparison. Preserve any additional original provenance notes when merging.
