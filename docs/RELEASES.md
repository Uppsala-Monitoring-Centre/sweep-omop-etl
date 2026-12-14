# Release Documentation

<!-- markdownlint-disable MD024 -->

This document provides detailed information about each OMOP ETL release.

## Versioning

The project uses **Semantic Versioning** (MAJOR.MINOR.PATCH), with git tags of the form `omop-etl-vMAJOR.MINOR.PATCH`:

| Event | Version Change | Example | Reasoning |
| :-- | :-- | :-- | :-- |
| Vocabulary update | Bump MINOR | v1.0.0 -> v1.1.0 | New vocabulary = new feature data |
| Raw data update | Bump MAJOR | v1.1.0 -> v2.0.0 | New raw data year = breaking change in data lineage |
| Bug fix | Bump PATCH | v1.1.0 -> v1.1.1 | Code fix only |
| ETL code feature | Bump MINOR | v1.1.1 -> v1.2.0 | New mapping logic added |

Examples:

- `omop-etl-v1.2.0` - ATC fallback for drug mapping and observation-period fixes (ETL code feature)
- `omop-etl-v1.2.1` - Bug fix
- `omop-etl-v1.3.0` - New Athena vocabulary release
- `omop-etl-v2.0.0` - New raw data year

## Release process

1. **Update `CHANGELOG.md`** with the release notes, and rename `## [Unreleased]` to `## Version omop-etl-vMAJOR.MINOR.PATCH`. `release.ps1` stops if this heading is missing.
2. **Run the release script** (see the examples below):
    ```powershell
    .\scripts\release.ps1 -Version "1.2.0" -Message "ATC fallback for drug mapping and observation-period fixes"
    ```
3. **Push to git:**
    ```bash
    git push
    git push origin omop-etl-v1.2.0
    ```
4. **Run the ETL** with the production configuration.
5. **Document the results** on this page, using the template below.

### `release.ps1` examples

```powershell
# Normal release: commits CHANGELOG.md and docs/RELEASES.md, and creates the annotated tag
.\scripts\release.ps1 -Version "1.2.0" -Message "ATC fallback for drug mapping and observation-period fixes"

# Dry-run style usage: show the release flow without making git changes
.\scripts\release.ps1 -Version "1.2.0" -Message "ATC fallback for drug mapping and observation-period fixes" -SkipGit

# Bug fix release: same flow, with a patch version
.\scripts\release.ps1 -Version "1.2.1" -Message "Fix <short description>"
```

Notes:

- `-Version` must match `MAJOR.MINOR.PATCH`.
- `-Message` becomes the annotated git tag message.
- `-SkipGit` skips the commit and tag steps, which is useful for validating the script flow before releasing.
- The script expects a matching release heading in `CHANGELOG.md` before it creates the tag.

### Tagging manually

Without the script, create and push the annotated tag yourself:

```powershell
git tag -a omop-etl-v1.2.0 -m "ATC fallback for drug mapping and observation-period fixes"
git push origin omop-etl-v1.2.0
```

## Database naming convention

Production databases are named `swedish_registry_prod_<raw data year>_v<n>`. The current production database is `swedish_registry_prod_2024_v1`.

- `swedish_registry_prod_2024_v1` - 2024 raw data, first production database
- `swedish_registry_prod_2024_v2` - 2024 raw data, rebuilt with a new vocabulary or ETL release

A new source-data or vocabulary release creates a new database instead of replacing the earlier one, so older study outputs stay reproducible. Which raw data, vocabulary and ETL version each database contains is recorded in `metadata.etl_runs`.

## Release Template

Use this template when documenting a new release.

Copy this section under `## Releases` and replace the placeholders with release-specific values. Fill Environment Details, the run date, run time and user under ETL Statistics, and the config file from the "Values for the release entry" query under Verification Queries; the row counts come from the "Verify record counts" query.

If you are documenting a real release, the heading should be `Release vMAJOR.MINOR.PATCH` under `## Releases`.

### Release vMAJOR.MINOR.PATCH

**Release Date:** YYYY-MM-DD  
**Git Tag:** `omop-etl-vMAJOR.MINOR.PATCH`  
**Database:** `swedish_registry_prod_YYYY_vN`  
**Status:** In progress | Released

One sentence on what this release is.

#### Environment Details

- **Raw Data Schema:** `raw_YYYY`
- **Vocabulary Schema:** `ext_vocab_YYYY_MM`
- **OMOP Schema:** `omop54`
- **Athena Version:** v5.0 YYYYMMDD
- **External Vocabularies:** load `N` (`ext_vocab_load_id`); file paths and SHA-256 checksums are in `metadata.external_vocab_loads`

#### ETL Statistics

- Total persons: X
- Total drug exposures: X
- Total conditions: X
- Total visits: X
- Run time: Xh XXmin
- Run date: YYYY-MM-DD
- Run by: [username]

#### Configuration

- Config file: `config/settings.prod.yaml`
- Vocabularies path: `D:/vocabularies/athena/athena_YYYY_MM/`
- Log file: `logs/run_omop_etl_YYYY-MM-DD_HH-MM-SS.log`

#### Changes in This Release

Summary of the `CHANGELOG.md` entry for this version.

##### Added

- ...

##### Changed

- ...

##### Fixed

- ...

#### Known Issues

- ...

#### Data Quality Notes

- ...

#### Verification Queries

These queries check the release; they do not need to be copied into the release entry.

```sql
-- Verify record counts
SELECT 'person' AS table_name, COUNT(*) AS count FROM omop54.person
UNION ALL
SELECT 'observation_period', COUNT(*) FROM omop54.observation_period
UNION ALL
SELECT 'visit_occurrence', COUNT(*) FROM omop54.visit_occurrence
UNION ALL
SELECT 'condition_occurrence', COUNT(*) FROM omop54.condition_occurrence
UNION ALL
SELECT 'drug_exposure', COUNT(*) FROM omop54.drug_exposure
UNION ALL
SELECT 'death', COUNT(*) FROM omop54.death;

-- Values for the release entry (latest completed run of this release)
SELECT
  r.run_id,
  r.started_at::date                AS run_date,
  r.finished_at - r.started_at      AS run_time,
  r.run_user                        AS run_by,
  r.config_path,
  r.input_schema                    AS raw_data_schema,
  r.output_schema                   AS omop_schema,
  r.ext_vocab_schema                AS vocabulary_schema,
  r.athena_vocabulary_version       AS athena_version,
  r.ext_vocab_load_id,
  l.icd10_path, l.icd10_sha256,
  l.nplid_path, l.nplid_sha256,
  l.lisa_tpr_map_path, l.lisa_tpr_map_sha256
FROM metadata.etl_runs r
LEFT JOIN metadata.external_vocab_loads l ON l.load_id = r.ext_vocab_load_id
WHERE r.git_tag = 'omop-etl-vMAJOR.MINOR.PATCH'
  AND r.status = 'completed'
ORDER BY r.run_id DESC
LIMIT 1;
```

Using `pg_stat_user_tables`

```powershell
psql -h 127.0.0.1 -p 5432 -U etl_admin -d swedish_registry_prod_2024_v1 -c "SELECT schemaname, relname, n_live_tup AS approx_rows FROM pg_stat_user_tables WHERE schemaname IN ('raw_2024', 'omop54') ORDER BY schemaname, relname;"
```

## Releases

Add new releases below in reverse chronological order (newest first).

### Release History

### Release v1.2.0 (In Progress)

**Release Date:** In progress  
**Git Tag:** `omop-etl-v1.2.0`  
**Database:** TBD  
**Status:** In progress

#### Environment Details

- **Raw Data Schema:** TBD
- **Vocabulary Schema:** TBD
- **OMOP Schema:** `omop54`
- **Athena Version:** TBD

#### ETL Statistics

- Total persons: TBD
- Total drug exposures: TBD
- Total conditions: TBD
- Total visits: TBD
- Run time: TBD
- Run date: TBD
- Run by: TBD

#### Configuration

- Config file: `config/settings.prod.yaml`
- Vocabularies path: `D:/vocabularies/athena/athena_2026_08/`
- Log file: TBD

#### Changes in This Release

Details are in `CHANGELOG.md` under `## [Unreleased]`.

##### Added

- Add an ATC fallback to the drug mapping: when a VARUNR has no exact match in the NPLID mapping file, the ATC code of the dispensing record is used to find a Clinical Drug, Clinical Drug Form or Ingredient. On the smoke data this raises the share of mapped drug records from 91.0% to 97.3%.
- Add the `period_start` rule to `etl_common.parse_par_date`, imputing partial dates to the first day of the known month or year.
- Add a documentation website built with MkDocs, including a Mapping register page generated from `docs/SWEEP_ETL_specification.xlsx`.

##### Fixed

- Apply the merge of overlapping, touching and 1-day-gap observation periods, and drop periods with start after end (`03_tpr_and_dors_to_observation_period.sql`).
- Impute partial migration dates in the direction that never counts time abroad as observed, and discard undated (`0`) migration dates.
- Order same-day emigration and immigration events emigration first, so observation periods are stable between runs.
- Consider persons whose first migration event is an emigration after 2005-07-01 resident on 2005-07-01 also when they later immigrate again.
- Apply the same migration date handling in `01_grunduppgifter_to_person.sql`, so persons are no longer wrongly excluded from PERSON.
- Impute `YYYY0000` dates to June 30 with the `midpoint` rule in `etl_common.parse_par_date`, instead of returning NULL.

#### Data Quality Notes

- Final ETL statistics must be recorded after the production run.

### Release v1.1.2

**Release Date:** 2026-09-01  
**Git Tag:** `omop-etl-v1.1.2`  
**Database:** `swedish_registry_prod_2024_v1`  
**Status:** Released

First release used to produce a production OMOP CDM database.

#### Environment Details

- **Raw Data Schema:** `raw_2024`
- **Vocabulary Schema:** `ext_vocab_2024_02`
- **OMOP Schema:** `omop54`
- **Athena Version:** TODO

#### ETL Statistics

- Total persons: TBD
- Total drug exposures: TBD
- Total conditions: TBD
- Total visits: TBD
- Run time: TBD
- Run date: TBD
- Run by: TBD

#### Configuration

- Config file: `config/settings.prod.yaml`
- Vocabularies path: TBD
- Log file: TBD

#### Changes in This Release

##### Fixed

- Disable `drug_exposure_observation_check` and `condition_occurrence_observation_check` QC queries; the correlated `EXISTS`-based observation-period checks could run for multiple days without a supporting index on `observation_period.person_id`, stalling the ETL run.

#### Known Issues

- `drug_exposure_observation_check` and `condition_occurrence_observation_check` QC queries are temporarily disabled pending a performant rewrite (single join/aggregation instead of correlated `EXISTS` subqueries).

#### Data Quality Notes

- Final ETL statistics must be recorded after the production run.

### Release v1.1.1

**Release Date:** 2026-08-25  
**Git Tag:** `omop-etl-v1.1.1`  
**Database:** none (no production database was produced with this release)  
**Status:** Released

#### Environment Details

- **Raw Data Schema:** `raw_2024`
- **Vocabulary Schema:** `ext_vocab_2024_02`
- **OMOP Schema:** `omop54`
- **Athena Version:** TODO

#### ETL Statistics

- Total persons: TBD
- Total drug exposures: TBD
- Total conditions: TBD
- Total visits: TBD
- Run time: TBD
- Run date: TBD
- Run by: TBD

#### Configuration

- Config file: `config/settings.prod.yaml`
- Vocabularies path: TBD
- Log file: TBD

#### Changes in This Release

##### Fixed

- Replace NULL-sensitive `NOT IN` anti-join with `NOT EXISTS` in person and death ETL SQL.
- Reuse materialized ETL intermediates (cleaned migration events, observed persons, parsed DORS death dates) instead of recomputing expensive parsing/cleaning logic.
- Align valid date logic for inpatient data in `visit_occurrence` ETL with attrition table logic.

#### Known Issues

- Observation-period overlap handling still requires review.
- VARUNR-to-RxNorm mapping coverage requires confirmation.
- Dedicated workbook mappings for `measurement` and `procedure_occurrence` are still pending.

#### Data Quality Notes

- Some incomplete source dates are imputed according to transformation-specific rules.
- Unmapped vocabulary values may receive concept ID `0`.
- Final ETL statistics must be recorded after the production run.

### Release v1.1.0

**Release Date:** 2026-08-19  
**Git Tag:** `omop-etl-v1.1.0`  
**Database:** none (no production database was produced with this release)  
**Status:** Released

First ETL release that maps the source data to the OMOP CDM 5.4.

#### Environment Details

- **Raw Data Schema:** `raw_2026`
- **Vocabulary Schema:** `ext_vocab_2026_02`
- **OMOP Schema:** `omop54`
- **Athena Version:** TODO

#### ETL Statistics

- Total persons: TBD
- Total drug exposures: TBD
- Total conditions: TBD
- Total visits: TBD
- Run time: TBD
- Run date: TBD
- Run by: TBD

#### Configuration

- Config file: `config/settings.prod.yaml`
- Vocabularies path: TBD
- Log file: TBD

#### Changes in This Release

##### Added

- Add `run_user` capture to ETL metadata for auditability.
- Add cross-database sampling support with optional `postgres_fdw` bootstrap.
- Add per-database password environment variable support for sampling connections.
- Add environment-specific configuration files for local, test, smoke, and production workflows.
- Add release documentation (`CHANGELOG.md`, `docs/RELEASES.md`) and release automation support.
- Add detailed ETL mapping, transformation, vocabulary, and data-quality documentation.
- Add `condition_type_concept_id` to the condition check query for enhanced data mapping.

##### Changed

- Refactor configuration loading to support explicit `config_path` values and `CONFIG_PATH` environment overrides.
- Centralize database credential resolution and extend connector support for user environment-variable aliases.
- Parameterize `EXT_VOCAB_SCHEMA` across OMOP and mapping SQL to avoid hardcoded schema names.
- Update README guidance and test configuration handling to match the new settings layout.
- Update Azure validation workflow configuration to avoid pipeline errors.
- Update configuration files and `.gitignore` for the revised local and environment-specific workflow.
- Improve SQL comments and formatting for drug exposure and drug era transformations.
- Rename `load_csv_or_stop` to support both CSV and XLSX formats.
- Update README and ETL mapping documentation for clarity.

##### Fixed

- Remove records with `NULL` source values when they cannot produce valid OMOP records.
- Fix `run_status` tracking bug (using super-assignment in error handler).
- Fix NA handling in git tag version detection.
- Fix death-record date filtering beyond the data lock point.
- Fix FDW remote schema handling by quoting identifiers and synchronizing server options.
- Fix index/FK rerun behavior by rendering conditionally and making index creation idempotent.
- Fix smoke-test alignment issues introduced by the configuration refactor.
- Fix transformations that populate multiple OMOP tables by removing invalid source rows before insertion.
- Fix foreign key creation failing on PostgreSQL by using positional (`$1`, `$2`) instead of named (`?schema`) query placeholders, which RPostgres does not support.
- Fix missing comma in `condition_check` query causing a SQL syntax error.
- Fix missing comma in drug era and condition era scripts.
- Remove redundant `WITH` keyword in `max_observation_period` definition in drug era and condition era scripts.
- Enhance observation period handling in death record processing (`dors_to_condition`).
- Fix typos in README smoke test instructions.

#### Known Issues

- Observation-period overlap handling still requires review.
- VARUNR-to-RxNorm mapping coverage requires confirmation.
- Dedicated workbook mappings for `measurement` and `procedure_occurrence` are still pending.

#### Data Quality Notes

- Some incomplete source dates are imputed according to transformation-specific rules.
- Unmapped vocabulary values may receive concept ID `0`.
- Final ETL statistics must be recorded after the production run.

#### Verification Queries

Use the template verification queries above.

### Release v1.0.0

**Release Date:** 2026-06-24  
**Git Tag:** `omop-etl-v1.0.0`  
**Database:** `swedish_registry`  
**Status:** Released

#### Known Issues

The DORS logic was not correct and needed refactoring, so no production OMOP database was produced with this ETL version. The tag message ("ETL version that produced first production OMOP5.4 CDM") predates this decision: the first production database was produced with v1.1.2.

Summary is maintained in `CHANGELOG.md` under `## Version omop-etl-v1.0.0`.

<!-- markdownlint-enable MD024 -->
