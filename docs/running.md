# Running the pipeline

This page describes how to configure and run the pipeline, what each orchestrator does, and how to test and monitor a run. For how the pipeline is organized, see the [Overview](overview.md). Setting up R, `renv` and database credentials is described in the repository [README](https://github.com/Uppsala-Monitoring-Centre/sweep-omop-etl#readme).

## Configuration

All orchestrators read a YAML configuration file. The file is chosen by the `CONFIG_PATH` environment variable (default `config/settings.yaml`); the repository provides one per environment:

- **`config/settings.local.yaml`** - Local configuration
- **`config/settings.test.yaml`** - Test configuration (test/dev database)
- **`config/settings.smoke.yaml`** - CI/smoke test configuration (smaller sample)
- **`config/settings.prod.yaml`** - Production configuration (full data)

Key configuration sections:

```yaml
project:
  name: omop_etl
  log_dir: logs

source_db:
  host: "127.0.0.1"
  port: 5433
  dbname: "swedish_registry_test"
  user_env: "DB_USER"
  # Optional: read password from an environment variable when needed by psql.
  # password_env: "DB_PASSWORD"

schemas:
  INPUT_SCHEMA: "raw_2024"
  OUTPUT_SCHEMA: "omop54"
  metadata_schema: "metadata"
  cdm_schema: "omop54"
  cdm_version: "5.4"
  ext_vocab_schema: "ext_vocab_2026_08"

sampling:
  input_schema: "raw_2024"
  output_schema: "raw_sample"
  # Optional: per-database password env vars for cross-db sampling/FDW.
  # Defaults to source_db.password_env when omitted.
  # input_password_env: "DB_PASSWORD"
  # output_password_env: "DB_PASSWORD"
  # Optional. Defaults to source_db.dbname when omitted.
  # Set these only when sampling input/output are in different databases.
  # input_dbname: swedish_registry_test
  # output_dbname: swedish_registry_test
  # Optional cross-database FDW bootstrap (executed in output DB).
  # fdw_auto_setup: true
  # fdw_server_name: sampling_input_db_server
  # fdw_local_schema: raw_2024_fdw

vocabularies:
  dir_path: "D:/vocabularies/athena/athena_2026_08"
  external:
    icd10se_codes_tsv_path: "D:/vocabularies/external_vocabularies_mapping/ICD10-SE to ICD10-WHO/icd-10-se.tsv"
    lisa_tpr_map_csv_path: "vocabularies/external/tpr_lisa_external_vocab.csv"
    nplid_to_rxnorm_csv_path: "D:/vocabularies/nplid_to_drug_exposure.csv"
```

## Running the orchestrators

Run the orchestrators in this order, interactively or from a terminal (for example `Rscript R/orchestrators/03_omop_orchestrator.R`):

1. [`00_sample_generator.R`](../R/orchestrators/00_sample_generator.R) (optional, for workshop or sample data)
2. [`01_setup_CDM.R`](../R/orchestrators/01_setup_CDM.R) (once per environment, unless re-initializing)
3. [`02_setup_ext_vocab.R`](../R/orchestrators/02_setup_ext_vocab.R) (when the external vocabularies change)
4. [`03_omop_orchestrator.R`](../R/orchestrators/03_omop_orchestrator.R) (main ETL run)
5. [`04_indices_FK.R`](../R/orchestrators/04_indices_FK.R) (indexes and foreign keys)

### Sample generator

**Purpose:** Creates a sample dataset for testing and workshops.

- Runs [`sql/sampling/sample_generator.sql`](../sql/sampling/sample_generator.sql)
- Randomly selects `run.sample_size` unique LopNrs from `grunduppgifter`, with a fixed seed so the sample is reproducible (500,000 in the test and production configurations, 100,000 in the smoke configuration)
- Filters all source tables for these LopNrs

```yaml
run:
  sample_size: 500000  # Adjustable
```

### CDM setup

**Purpose:** Initializes the configured OMOP CDM schema and loads the standard vocabularies selected for the ETL release.

1. **Create OMOP schema:**
    - Generates OMOP CDM DDL using the `CommonDataModel` package
    - Translates it to the PostgreSQL dialect via `SqlRender`
    - Executes it via DBI
2. **Load Athena vocabularies:**
    - Loads the Athena CSV files from the configured `vocabularies.dir_path` using `psql` bulk copy (`\copy`)
    - Tables: CONCEPT, VOCABULARY, DOMAIN, CONCEPT_CLASS, CONCEPT_RELATIONSHIP, etc.
3. **Create primary keys:**
    ```r
    CommonDataModel::createPrimaryKeys(cdmVersion = "5.4")
    ```

The DDL comes from `sql/5.4/postgresql/OMOPCDM_postgresql_5.4_ddl.sql` and the primary keys from `OMOPCDM_postgresql_5.4_primary_keys.sql`.

### External vocabulary setup

**Purpose:** Creates and loads custom Swedish vocabulary mappings not available in Athena. The mappings themselves are described in [Vocabulary mappings](vocabulary.md).

1. **Create the external vocabulary schema and tables:** runs [`ext_vocab_1a_varunr_rxnorm.sql`](../sql/external_vocabularies/ext_vocab_1a_varunr_rxnorm.sql).
2. **Load the NPLID → RxNorm mapping:** loads the semicolon-separated file configured in `vocabularies.external.nplid_to_rxnorm_csv_path` into `nplid_rxnorm`.
3. **Create the VARUNR → RxNorm mapping:** runs [`ext_vocab_1_varunr_rxnorm.sql`](../sql/external_vocabularies/ext_vocab_1_varunr_rxnorm.sql), which joins VARUNR codes with the NPLID mappings.
4. **Create the ICD-10-SE → ICD-10-WHO mapping:** loads Socialstyrelsen's ICD-10-SE code list (`vocabularies.external.icd10se_codes_tsv_path`) into `icd10se_codes` and runs [`ext_vocab_2_icd10se_icd10.sql`](../sql/external_vocabularies/ext_vocab_2_icd10se_icd10.sql), which maps each ICD-10-SE code to its longest prefix that is a valid Athena ICD10 code.
5. **Create the mappings to standard concepts:**
    - [`ext_vocab_3_icd10se_who_snomed.sql`](../sql/external_vocabularies/ext_vocab_3_icd10se_who_snomed.sql) - ICD-10-SE → SNOMED
    - [`ext_vocab_4_icd10who_snomed.sql`](../sql/external_vocabularies/ext_vocab_4_icd10who_snomed.sql) - ICD-10-WHO → SNOMED
6. **Load the TPR/LISA mapping:** reads [`vocabularies/external/tpr_lisa_external_vocab.csv`](../vocabularies/external/tpr_lisa_external_vocab.csv), stops if a description + code pair appears twice, runs [`ext_vocab_5_lisa_tpr_map.sql`](../sql/external_vocabularies/ext_vocab_5_lisa_tpr_map.sql) and loads the file into `lisa_tpr_map`.

Each load is recorded in `metadata.external_vocab_loads` with the source file paths and their SHA-256 checksums (see [Vocabulary mappings](vocabulary.md#standard-omop-vocabularies)). The external vocabulary files take about 5 GB.

### ETL orchestrator

**Purpose:** Runs the SQL transformations that convert the Swedish register data to the OMOP CDM.

The orchestrator runs the 14 SQL files under [`sql/omop/`](../sql/omop/) in a fixed order, from `00_create_functions.sql` to `10_metadata.sql`, and logs input and output row counts for each step. The ordered list, with what each step builds, is in [Transformation rules](transformation.md#execution-order). It reads the source tables from the configured `INPUT_SCHEMA` and writes to `OUTPUT_SCHEMA`.

**Source tables:**

- `grunduppgifter` - Basic person information
- `dors` - Death records
- `migrationer` - Immigration and emigration events
- `lmed` - Medication dispensing (drugs)
- `par_sv`, `par_ov` - Inpatient and outpatient care
- `can` - Cancer register
- `lisa_2005`-`lisa_2023` - Annual LISA socioeconomic data

**OMOP CDM output tables:**

- PERSON, DEATH, OBSERVATION_PERIOD
- VISIT_OCCURRENCE
- DRUG_EXPOSURE, DRUG_ERA
- CONDITION_OCCURRENCE, CONDITION_ERA
- OBSERVATION, MEASUREMENT, PROCEDURE_OCCURRENCE
- CDM_SOURCE (metadata)

Each run is recorded in `metadata.etl_runs`; see [Logging and run metadata](#logging-and-run-metadata).

### Indexes and foreign keys

**Purpose:** Finalizes the OMOP database by creating indexes and foreign key constraints.

1. **Create indexes for query performance:**
    ```r
    CommonDataModel::writeIndex(
      targetDialect = "postgresql",
      cdmVersion = "5.4",
      outputfolder = "sql/5.4/postgresql/",
      cdmDatabaseSchema = cdm_schema
    )
    ```
    This generates `OMOPCDM_postgresql_5.4_indices.sql`, which creates indexes on frequently queried columns (person_id, concept_id, dates).
2. **Create foreign key constraints:**
    ```r
    fk <- CommonDataModel::createForeignKeys(cdmVersion = "5.4")

    fk_pg <- fk |>
      SqlRender::render(cdmDatabaseSchema = cdm_schema) |>
      SqlRender::translate(targetDialect = "postgresql")

    dbExecute(con, fk_pg)
    ```
    This enforces referential integrity between OMOP tables, using the DDL from `OMOPCDM_postgresql_5.4_constraints.sql`.

`04_indices_FK.R` always creates both the indexes and the foreign keys. To skip them (for example for a faster test run), do not run this step.

## Testing

Run the unit tests with:

```r
testthat::test_dir("tests/testthat")
```

They cover the database connection, ETL run tracking, helper functions, and configuration loading.

Run the orchestrator smoke tests with:

```r
Rscript -e "testthat::test_file('tests/testthat/test-orchestrators-smoke.R')"
```

The smoke tests use `config/settings.smoke.yaml`, which samples 100,000 persons and requires the external mapping files configured there.

## Logging and run metadata

Each orchestrator writes a log file named `<prefix>_YYYY-MM-DD_HH-MM-SS.log` to the configured `project.log_dir` (default `logs/`):

- `run_sample_generator_YYYY-MM-DD_HH-MM-SS.log` - Sample generation
- `run_setup_cdm_YYYY-MM-DD_HH-MM-SS.log` - CDM setup
- `run_setup_ext_vocab_YYYY-MM-DD_HH-MM-SS.log` - External vocabulary setup
- `run_omop_etl_YYYY-MM-DD_HH-MM-SS.log` - ETL execution
- `run_indices_fk_YYYY-MM-DD_HH-MM-SS.log` - Indexes and foreign keys

The ETL orchestrator also records each run in `etl_runs` in the configured metadata schema:

- **Run lifecycle:** `started_at`, `finished_at`, `status` (`running`, `completed` or `failed`)
- **Version:** `etl_version`, derived from the git tag (e.g. `omop-etl-v1.1.0`) or, for untagged commits, the commit hash (`dev-a1b2c3d`); also `git_commit`, `git_branch`, `git_tag` and `is_dirty`
- **Run context:** `config_path`, `input_schema`, `output_schema`, `run_user` (the system user), `ext_vocab_schema`, `ext_vocab_load_id`, `athena_vocabulary_version`
- **Execution summary:** `files_processed`, `successful_files`, `failed_files`, `error_message`

For example, to list the latest runs:

```sql
SELECT
  run_id,
  started_at,
  finished_at - started_at AS runtime,
  run_user,
  etl_version,
  status,
  files_processed,
  successful_files
FROM metadata.etl_runs
ORDER BY run_id DESC
LIMIT 10;
```

Recommendation for faster postgres scans

PostgreSQL maintenance: `VACUUM (FREEZE, ANALYZE)`

Bulk-loaded and freshly transformed tables have no visibility-map bits set and no planner statistics yet, and `raw`/`omop` schemas in this workflow are effectively write-once/read-many afterward. Run `VACUUM (FREEZE, ANALYZE)` at each of the following points, once the preceding step has finished:

1. __After loading raw source data__ (e.g. after building `raw_2024` via the external CSV-loading scripts, or after restoring a `pg_dump` of that schema into another database): run it on the raw schema before starting the ETL. `pg_dump`/restore does not carry over freeze status or statistics, so re-run it after every restore.
2. __After running `03_omop_orchestrator.R` and `04_indices_FK.R`__: run it on the `OUTPUT_SCHEMA` (e.g. `omop54`) once both the main ETL run and `04_indices_FK.R` (indexes/foreign keys) have completed. Run it once, after the full pipeline finishes, rather than after each of the two steps separately.
3. __After running smoke tests__ (`RUN_SMOKE=true`): run it on the smoke schemas (e.g. `raw_smoke`, `omop_smoke`) if you plan to keep querying them, so the same visibility-map/statistics benefits apply there too.

Example, using `psql` and `\gexec` to generate and run one `VACUUM` per table in a schema (do not use a `DO $$ ... $$` block — `VACUUM` cannot run inside a transaction block):

```powershell
@"
SELECT format('VACUUM (FREEZE, ANALYZE, VERBOSE) %I.%I;', schemaname, tablename)
FROM pg_tables WHERE schemaname = 'raw_2024';
\gexec
"@ | Set-Content -Path "$env:TEMP\vacuum_raw_2024.sql" -Encoding utf8

psql -h 127.0.0.1 -p 5433 -U etl_admin -d swedish_registry_test -f "$env:TEMP\vacuum_raw_2024.sql"
Notes:

VACUUM scans the whole table and, with FREEZE, rewrites every tuple header, so it takes noticeably longer than ANALYZE alone on large tables; budget time for it in a maintenance window.
Ensure sufficient free disk space for the temporary WAL growth generated while freezing, especially for large schemas.
