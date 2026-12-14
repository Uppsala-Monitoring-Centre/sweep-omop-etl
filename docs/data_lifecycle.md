# SWEEP data lifecycle overview

This document describes the end-to-end SWEEP data lifecycle:

- where the source data comes from and how it is collected
- how it is secured on the server
- how it is loaded into PostgreSQL
- how it is transformed into the OMOP Common Data Model (CDM)
- which external tools consume the resulting data.

## Lifecycle at a glance

```mermaid
flowchart LR
    subgraph Sources[Approved source systems]
        Statistikmyndigheten[SCB]
        Socialstyrelsen[Socialstyrelsen]
        OtherSources[Other approved sources]
    end

    subgraph Transfer[Source-data delivery]
        USB[Encrypted USB delivery]
        SCBDownload[SCB download<br>encrypted in transit]
    end

    subgraph Access[Administrative access]
        Operator[Authorized operator]
        VPN[VPN with MFA]
    end

    subgraph Server[Secured SWEEP server]
        Landing[data/input/<br>source files]
        Decrypt[Decrypt SoS files<br>and extract source files]
        Working[data/input_decrypted<br>working files]
        SWEEP[Raw ETL Sweep<br>validation and schema inference]
        Staged[data/chunks/<br>and checkpoints/]
        Logs[logs/ and run metadata]

        subgraph PostgreSQLTest[PostgreSQL - test environment, port 5433]
            TestRaw[(Raw source schemas)]
            TestVocabularies[(Vocabularies)]
            OMOPETL[OMOP CDM ETL]
            TestOMOP[(OMOP CDM schemas)]
        end

        subgraph PostgreSQLSmoke[PostgreSQL - smoke environment, port 5433]
            SmokeRaw[(Raw smoke schemas)]
            SmokeVocabularies[(Vocabularies)]
            OMOPETLsmoke[OMOP CDM ETL]
            SmokeOMOP[(OMOP smoke schemas)]
        end

        subgraph PostgreSQLProd[PostgreSQL - production environment, port 5432]
            Vocabularies[(Vocabularies)]
            ProdRaw[(Raw production schemas)]
            OMOPETLprod[Production OMOP ETL]
            ProdOMOP[(OMOP CDM production schemas)]
            Results[(Results and study schemas)]
        end

        subgraph Analysis[OMOP analysis tools]
            ARES[ARES / Achilles / DQD]
            ATLAS[ATLAS and WebAPI]
            Strategus[Strategus]
            Studies[Study template repositories]
        end
    end
    
    Statistikmyndigheten -->|Downloaded from SCB platform| SCBDownload
    Socialstyrelsen -->|USB delivered by source| USB
    SCBDownload -->|Downloaded to server| Landing
    USB -->|Connected directly to server| Landing
    Operator -->|Authenticates through| VPN
    VPN -.->|RDP administrative access| Server

    Landing --> Decrypt
    Decrypt --> Working
    Working --> SWEEP
    SWEEP -->|staged mode| Staged
    Staged -->|PostgreSQL COPY| TestRaw
    SWEEP -->|stream or single-pass mode| TestRaw
    SWEEP --> Logs
    Staged --> Logs

    TestRaw --> OMOPETL
    OMOPETL --> TestOMOP
    SmokeRaw --> OMOPETLsmoke
    OMOPETLsmoke --> SmokeOMOP
    TestRaw -->|SQL sampling script| SmokeRaw
    TestRaw -->|Approved pg_dump / pg_restore| ProdRaw
    ProdRaw --> OMOPETLprod
    Vocabularies --> OMOPETLprod
    SmokeVocabularies --> OMOPETLsmoke
    TestVocabularies --> OMOPETL
    OMOPETLprod --> ProdOMOP
    ProdOMOP --> Results
    ProdOMOP --> ARES
    ProdOMOP --> ATLAS
    ProdOMOP --> Strategus
    Results --> Studies

    TestOMOP -.->|Secondary or pre-release access| ARES
    TestOMOP -.->|Secondary or pre-release access| ATLAS
    TestOMOP -.->|Secondary or pre-release access| Strategus

    classDef sensitive fill:#fce8e6,stroke:#b3261e,color:#202124
    classDef analysis fill:#e6f4ea,stroke:#137333,color:#202124
    classDef source fill:#fff4e5,stroke:#b06000,color:#202124
    classDef process fill:#e8f0fe,stroke:#1967d2,color:#202124
    classDef files fill:#f3e8fd,stroke:#7e3fa1,color:#202124

    class TestRaw,TestOMOP,SmokeRaw,SmokeOMOP,ProdRaw,ProdOMOP,Results,Vocabularies,TestVocabularies,SmokeVocabularies sensitive
    class ARES,ATLAS,Strategus,Studies analysis
    class Statistikmyndigheten,Socialstyrelsen,OtherSources,USB,SCBDownload source
    class Operator,VPN,Decrypt,SWEEP,OMOPETL,OMOPETLprod,OMOPETLsmoke process
    class Landing,Working,Staged,Logs files

    style Sources fill:#fffaf0,stroke:#b06000,color:#202124
    style Transfer fill:#fffaf0,stroke:#b06000,color:#202124
    style Access fill:#f4f8ff,stroke:#1967d2,color:#202124
    style Server fill:transparent,stroke:#5f6368,stroke-width:2px
    style PostgreSQLTest fill:#fff7f6,stroke:#b3261e,color:#202124
    style PostgreSQLSmoke fill:#fff7f6,stroke:#b3261e,color:#202124
    style PostgreSQLProd fill:#fff7f6,stroke:#b3261e,color:#202124
    style Analysis fill:#f4fbf5,stroke:#137333,color:#202124
```

## Data sources and acquisition

SWEEP processes pseudonymised, serial-numbered register data from two Swedish agencies.

### Socialstyrelsen (SoS)

Extracts from the Prescribed Drug Register, National Patient Register, National Cancer Register, and Cause of Death Register.

- Delivery arrives on approved USB media as compressed files encrypted with AES-256 via 7-Zip; the decryption password is sent separately by email to the authorised contact.
- The USB device is connected directly to the secured server by authorised staff only. Receipt is handled under chain of custody: who released, transported, received, connected, and returned or destroyed the device is recorded with timestamps.
- Before processing, the USB and copied files are scanned with the approved security tool, and the received files are reconciled against the delivery letter and variable list. Delivery errors must be reported to Socialstyrelsen within the agreed correction window.
- Files are copied into the controlled landing area `data/input/` and decrypted on the server into `data/input_decrypted`, recording who decrypted them and with which tool.

### Statistics Sweden (SCB)

Extracts from the Total Population Register (including migrations) and the LISA database.

- Data is downloaded from the secure SCB delivery platform by the authorised account holder. The download is compressed and encrypted in transit but not source-encrypted, so the downloaded archive must be protected immediately in the approved landing area.
- Each delivery records the account holder, download date and time, operator, received files, and an integrity check (checksum, file count, or manifest where available).
- Downloaded archives and extracted files are malware-scanned before processing, then placed under `data/input/` with decrypted working copies under `data/input_decrypted`.

### Common intake rules

- `data/input/` is the controlled landing area; write access and archiving/deletion schedules are documented, and access is limited to authorised staff.
- At the end of retention, USB contents, server copies, intermediate files, database records, backups, and exports are securely destroyed with documented approval and evidence.
- Files under `data/input_decrypted` are the input to the raw loading pipeline.

## Data security on the server

All processing takes place on a single research server.

- __Access__: Administrative access is via RDP over VPN only. VPN authentication requires Entra ID multi-factor authentication and membership in a dedicated Entra ID group; server roles (user or administrator) are assigned per person through Azure role activation. Access follows least privilege.
- __Encryption__: VPN traffic is encrypted in transit; Socialstyrelsen source files are additionally AES-256 encrypted until decrypted in the controlled landing area. Register data is pseudonymised at source.
- __Database boundary__: Both PostgreSQL instances listen on `localhost` only, with `pg_hba.conf` restricting connections to approved loopback addresses and roles using SCRAM authentication.
- __Backup__: The backup operates a folder-scoped backup of `D:\data\input`. PostgreSQL data directories are outside this scope, so database recovery relies on documented dump procedures rather than the folder backup.

## PostgreSQL architecture

The server hosts two PostgreSQL instances for isolation:

| Environment | Instance / port | Database | Populated by |
| --- | --- | --- | --- |
| Test | `postgresql-x64-18` / `5433` | `swedish_registry_test` | raw-etl-sweep loading |
| Smoke | `postgresql-x64-18` / `5433` | `swedish_registry_smoke` | SQL sampling script drawing a random sample of individuals from test, for lightweight repeatable checks and CI |
| Production | `postgresql-prod` / `5432` | versioned databases, e.g. `swedish_registry_prod_2024_v1` | approved `pg_dump`/`pg_restore` promotion of validated test raw schemas |

Database access uses named login roles granted `NOLOGIN` group roles (`etl_readonly`, `etl_contributor`, administrative roles) with write access confined to approved workspaces; production raw and OMOP tables are read-only for analysis roles. After bulk loads and restores, `VACUUM (FREEZE, ANALYZE)` is run on the affected schemas to maintain visibility-map coverage and planner statistics.

## Loading data into PostgreSQL

The data loading into PostgreSQL is done through a Python pipeline that moves decrypted source files into the database.

- __Input__: `.sas7bdat`, `.csv`, and `.txt` files from `data/input_decrypted`.
- __Processing__: The pipeline validates file structure, infers the target schema, and loads the data. It supports a staged mode (writing CSV chunks under `data/chunks/` that are bulk-loaded with PostgreSQL `COPY`) and stream/single-pass modes that write directly to the database. Checkpoints and run logs support restart and auditability.
- __Target__: Loading always goes to the __test__ environment first (`swedish_registry_test`, raw schemas, port `5433`).

## SWEEP OMOP ETL pipeline

The [omop-etl-sweep repository](index.md) transforms the validated raw register data into the OMOP CDM, running first in test and then in production after promotion.

The pipeline separates responsibilities into three layers:

1. __Orchestrators__ (R) define the pipeline steps and execution order.
2. __Utility and configuration files__ provide logging, environment-specific settings (host, port, database, schemas), and database connections.
3. __SQL files__ contain the transformation logic invoked by the orchestrators.

Outputs are versioned OMOP CDM schemas (e.g. `omop54`) alongside versioned vocabulary schemas (e.g. `ext_vocab_*`) and ETL run/lineage metadata schemas. Source-to-target mappings, transformation rules, exclusions, and code translations are maintained in the repository's mapping documentation, with Rabbit-in-a-Hat used to design and document the mappings. The repository is the authoritative source for dependencies, execution order, validation, reruns, and release criteria. The smoke environment validates that the orchestrators execute end-to-end on sampled data; full data-quality validation runs against the complete test and production outputs.

Promotion to the production datbase of the OMOP CDM schema generated within the test database by the SWEEP omop ETL, preserves the source-data version and vocabulary version, while the ETL version (or git tag) is explicitly store in the schema metadata.

## External tools

Analysis tooling accesses the OMOP data through approved, mostly read-only database roles and must not modify production raw or OMOP tables. Production is the primary analysis environment; test may be used for pre-release access.

| Tool | Purpose |
| --- | --- |
| ARES, with Achilles and the Data Quality Dashboard | OMOP CDM characterization and data-quality assessment; generates the static ARES site from Achilles and DQD results |
| ATLAS and WebAPI | Cohort definition and review against the approved OMOP sources, run locally via Docker |
| Strategus | Specification and execution of standardised OHDSI analytical study workflows in R |
| Study template repository | Common structure for customised study code, including database connection configuration, review, and version control |
| Rabbit-in-a-Hat | Design and documentation of source-to-OMOP mappings supporting the ETL |
| pgAdmin/psql and PostgreSQL client tooling | Database administration, loading verification, and maintenance |

Study results are stored only in approved locations and must not include unauthorized individual-level data.
