# Overview

The SWEEP OMOP ETL is an R and SQL pipeline that transforms Swedish register data into OMOP CDM tables in PostgreSQL. This page describes how the pipeline is organized and how the mapping is documented. How to configure and run it is described in [Running the pipeline](running.md).

Mapping uses the OMOP CDM version and vocabulary release available at the time of execution. The `cdm_source.vocabulary_version` value comes from the loaded Athena `VOCABULARY` table. Each ETL run also records the Athena release (`athena_vocabulary_version`) and the external vocabulary load it used (`ext_vocab_load_id`, which links to the source file paths and SHA-256 checksums in `metadata.external_vocab_loads`) in `metadata.etl_runs`; see [Vocabulary mappings](vocabulary.md#standard-omop-vocabularies).

## Pipeline stages

The pipeline consists of four required stages and an optional step that prepares a sample database. Each is run by an R orchestrator under [`R/orchestrators/`](../R/orchestrators/):

| Stage | Orchestrator | What it does |
|---|---|---|
| Optional: sample generator | [`00_sample_generator.R`](../R/orchestrators/00_sample_generator.R) | Draws a sample of persons from the raw data for testing and workshops |
| 1. CDM setup | [`01_setup_CDM.R`](../R/orchestrators/01_setup_CDM.R) | Creates the OMOP CDM schema and loads the Athena vocabularies |
| 2. External vocabulary setup | [`02_setup_ext_vocab.R`](../R/orchestrators/02_setup_ext_vocab.R) | Loads the Swedish mappings that are not available in Athena |
| 3. ETL execution | [`03_omop_orchestrator.R`](../R/orchestrators/03_omop_orchestrator.R) | Runs the SQL transformations listed in [Transformation rules](transformation.md#execution-order) |
| 4. Post-processing | [`04_indices_FK.R`](../R/orchestrators/04_indices_FK.R) | Creates indexes and foreign keys |

```mermaid
flowchart TD
  A([YAML configuration]) --> C["01_setup_CDM.R<br/>Initialize the OMOP CDM"]
  C --> D["02_setup_ext_vocab.R<br/>Load Swedish mappings"]
  D --> E["03_omop_orchestrator.R<br/>Transform register data"]
  E --> F["04_indices_FK.R<br/>Finalize the database"]

  C --> C1[Create OMOP schema]
  C --> C2[Load Athena vocabularies]
  C --> C3[Create primary keys]

  D --> D1[Create ext_vocab schema]
  D --> D2[Load ICD-10-SE mappings]
  D --> D3[Load NPL-RxNorm mappings]
  D --> D4[Build derived vocabulary tables]

  E --> E1[Execute 14 SQL ETL steps]
  E --> E2[Track run metadata]

  F --> F1[Create indexes]
  F --> F2[Create foreign keys]

  subgraph OPTIONAL[Optional sample database preparation]
    RAW[(Raw data)] --> B["00_sample_generator.R<br/>Create a sample database"]
    B --> SAMPLE[(Sample database)]
  end

  classDef config fill:#e8eef5,stroke:#64748b,color:#172033,stroke-width:1.5px;
  classDef sample fill:#dceeff,stroke:#3982b8,color:#12324a,stroke-width:1.5px;
  classDef data fill:#f7f9fb,stroke:#8b9aaa,color:#334155;
  classDef cdm fill:#d9e8f5,stroke:#39749b,color:#17364a,stroke-width:1.5px;
  classDef vocabulary fill:#d8f0ed,stroke:#3a8b7d,color:#153c38,stroke-width:1.5px;
  classDef etl fill:#e5f1dc,stroke:#71934b,color:#2b3d1c,stroke-width:1.5px;
  classDef post fill:#fff0d6,stroke:#c18a32,color:#4b3515,stroke-width:1.5px;
  classDef detail fill:#f7f9fb,stroke:#c5ced8,color:#334155;

  class A config;
  class C,C1,C2,C3 cdm;
  class D,D1,D2,D3,D4 vocabulary;
  class E,E1,E2 etl;
  class F,F1,F2 post;
  class B sample;
  class RAW,SAMPLE data;
  class C1,C2,C3,D1,D2,D3,D4,E1,E2,F1,F2 detail;
```

## Databases and schemas

The pipeline can be run on a sample dataset (for testing and workshops) or on the full production data.

**PostgreSQL instances:**

- **Production** (port 5432): `swedish_registry_prod_2024_v1` (set in `config/settings.prod.yaml`)
- **Test/Development** (port 5433): `swedish_registry_test` (test), `swedish_registry_smoke` (smoke tests)

**Database schemas:**

- `raw_YYYY` - Source Swedish register data for the year covered by the source data
- `omop54` - OMOP CDM v5.4 output tables (`omop_smoke` in the smoke-test configuration)
- `ext_vocab_YYYY_MM` - External vocabulary mappings for year YYYY and month MM (~5GB, includes ICD10-SE, NPL-RxNorm)
- `etl_common` - Shared ETL functions
- `metadata` - ETL run tracking and versioning

## How the mapping is documented

The mapping is documented in three complementary places (see [Sources of truth](index.md#sources-of-truth)):

- **SQL files** under [`sql/omop/`](../sql/omop/) and [`sql/external_vocabularies/`](../sql/external_vocabularies/): the executable transformation applied to the database.
- **ETL specification workbook** ([`SWEEP_ETL_specification.xlsx`](SWEEP_ETL_specification.xlsx), shown on the [Mapping register](mapping_register.md) page): the detailed, reviewable register of destination fields, source fields, transformation rules, vocabulary mappings, and open questions.
- **These pages**: explain the pipeline and summarize the mapping decisions, so that the logic can be read without opening the workbook or SQL files.

### Workbook format

The workbook organizes mappings into sheets by target table and records one or more input data rows per destination field. Its columns are:

| Column | Purpose |
|---|---|
| Destination field | OMOP destination column |
| Source field(s) | Register field, intermediate field, or upstream OMOP field |
| Logic | Join, filter, calculation, concept assignment, or derivation |
| Comment | Rationale, domain interpretation, or data-quality rule |
| Notes | Open question, limitation, requested data improvement, or follow-up |

Example row:

| Destination field | Source field(s) | Logic | Comment | Notes |
|---|---|---|---|---|
| `drug_concept_id` | `lmed$varunr` and `ext_vocab.varunr_to_concept_final` | Left join the source drug code to the external mapping and retain only standard Drug concepts; use `0` when no mapping is found | VARUNR to RxNorm/RxNorm Extension. Implemented in `sql/omop/05_lmed_to_drug_exposure.sql`. | Mapping coverage and unmapped-code handling remain under review. |

For drug exposure, VARUNR is the concept-mapping key, while the current SQL stores ATC in `drug_source_value`. The workbook's `drug_concept_id` row documents the mapping key; the source-value choice is documented separately in [Vocabulary mappings](vocabulary.md#drug-mappings).

### Mapping inventory

The workbook covers the following transformation groups:

| Mapping group | Source tables | OMOP outputs | Main logic file |
|---|---|---|---|
| Person and cohort eligibility | `grunduppgifter`, `lmed`, `migrationer`, `dors` | `person` | [`01_grunduppgifter_to_person.sql`](../sql/omop/01_grunduppgifter_to_person.sql) |
| Death | `grunduppgifter`, `dors` | `death` | [`02_grunduppgifter_and_dors_to_death.sql`](../sql/omop/02_grunduppgifter_and_dors_to_death.sql) |
| Observation periods | `tpr`, `migrationer`, `dors` | `observation_period` | [`03_tpr_and_dors_to_observation_period.sql`](../sql/omop/03_tpr_and_dors_to_observation_period.sql) |
| Visits | `par_ov`, `par_sv` | `visit_occurrence` | [`04_par_to_visit_occurrence.sql`](../sql/omop/04_par_to_visit_occurrence.sql) |
| Drug exposure | `lmed` | `drug_exposure` | [`05_lmed_to_drug_exposure.sql`](../sql/omop/05_lmed_to_drug_exposure.sql) |
| Inpatient clinical events | `par_sv` | `condition_occurrence`, `measurement`, `procedure_occurrence`, `observation` | [`06a_parsv_to_condition_measurement_procedure_observation.sql`](../sql/omop/06a_parsv_to_condition_measurement_procedure_observation.sql) |
| Outpatient clinical events | `par_ov` | `condition_occurrence`, `measurement`, `procedure_occurrence`, `observation` | [`06b_parov_to_condition_measurement_procedure_observation.sql`](../sql/omop/06b_parov_to_condition_measurement_procedure_observation.sql) |
| Death-related clinical events | `dors` | `condition_occurrence`, `measurement`, `procedure_occurrence`, `observation` | [`06c_dors_to_condition_measurement_procedure_observation.sql`](../sql/omop/06c_dors_to_condition_measurement_procedure_observation.sql) |
| Cancer clinical events | `can` | `condition_occurrence`, `measurement`, `procedure_occurrence`, `observation` | [`06d_can_to_condition_measurement_procedure_observation.sql`](../sql/omop/06d_can_to_condition_measurement_procedure_observation.sql) |
| Demographic and LISA observations | `grunduppgifter`, `lisa_2005`-`lisa_2023` | `observation` | [`07_grunduppgifter_lisa_to_observation.sql`](../sql/omop/07_grunduppgifter_lisa_to_observation.sql) |
| Drug eras | `drug_exposure` | `drug_era` | [`08_drug_era.sql`](../sql/omop/08_drug_era.sql) |
| Condition eras | `condition_occurrence` | `condition_era` | [`09_condition_era.sql`](../sql/omop/09_condition_era.sql) |
| CDM metadata | ETL configuration and run metadata | `cdm_source` | [`10_metadata.sql`](../sql/omop/10_metadata.sql) |

### Workbook coverage

The current workbook contains these sheets:

| Workbook sheet | OMOP fields covered | Main review focus |
|---|---|---|
| `person` | `person_id`, demographic fields, source values | SWEEP eligibility, data-quality and plausibility constraints, sex concept mapping |
| `death` | death date, death type, cause fields | Duplicate death records, incomplete dates, data lock point, cause-of-death mapping |
| `observation_period` | period identifier, person, start/end dates, period type | Migration-event cleaning, residency at the anchor date, multiple periods, merging of overlapping and adjacent periods |
| `visit_occurrence` | visit identifier, person, visit concept, dates, type | Inpatient/outpatient source integration and overlapping visits |
| `drug_exposure` | exposure identifier, person, drug concepts, dates, type, quantity | Product exclusions, VARUNR mapping, exposure end-date rules |
| `condition_occurrence` | condition identifier, person, concepts, dates, source values, visit | ICD-10 and cancer source mapping, domain routing, duplicate clinical events |
| `observation` | person, observation concept/source, value, date | Country of birth, county, civil status, education level, disposable income, and routed non-condition clinical events |
| `measurement` | measurement identifier, person, concept, date, type, source value | ICD-10-SE codes from PAR and the cause-of-death register routed to the Measurement domain via ICD-10-WHO → SNOMED CT; type concept per source register |
| `procedure_occurrence` | procedure identifier, person, concept, date, type, source value | ICD-10-SE codes from PAR and the cause-of-death register routed to the Procedure domain via ICD-10-WHO → SNOMED CT; type concept per source register |

The `measurement` and `procedure_occurrence` sheets document records from PAR (`par_sv`, `par_ov`) and the cause-of-death register (`dors`). Cancer register records that `06d_can_to_condition_measurement_procedure_observation.sql` routes to these tables are not yet documented in the workbook.

### Documented decision areas

The mapping documentation records decisions that affect interpretation or reproducibility, including:

- cohort inclusion and exclusion criteria;
- incomplete-date imputation and observation-window censoring;
- source-to-OMOP vocabulary translation and unmapped-code handling;
- routing records between `condition_occurrence`, `measurement`, `procedure_occurrence`, and `observation`;
- duplicate handling and generated identifiers;
- dependencies on external vocabulary tables;
- known limitations and items listed as `to fix` in the SQL comments.
