# Retail & E-commerce Data Warehouse (SQL Server)

A portfolio-grade, **batch-driven data warehouse** for a retail + e-commerce business.
Three years of sales (**2023-01-01 → 2025-12-31**) arrive as **CSV files in 12 quarterly batches**
that contain **deliberately planted data problems**. The warehouse must survive them: strict
data-quality gates, quarantine + retry, late-arriving data, SCD history, full audit, reconciliation.

| Topic | What is implemented |
|---|---|
| Fact tables | **Transactional** (`fact_sales`), **Periodic snapshot** (`fact_customer_monthly_snapshot`), **Accumulating snapshot** (`fact_order_fulfillment_acc`), **Factless** (`fact_promotion_coverage`), **Aggregate** (`fact_sales_monthly_agg`) |
| Dimensions | `dim_date` (**role-playing ×7**), `dim_customer` (**SCD2 + SCD1 + SCD0**), `dim_product` (**SCD2 + SCD1 + SCD0**), `dim_store` (SCD1), `dim_channel`, `dim_payment_method`, `dim_promotion` (SCD1) – all **conformed** across facts |
| Late-arriving data | **Inferred members** (late dimension), **timeline rebuild / version splitting** (late SCD2 version), **point-in-time loading + touched-month rebuild** (late fact), **reject + retry** for parents an inferred member cannot replace |
| Touched months | `etl.TouchedPeriod` drives the rebuild of the **aggregate** (touched months) and **periodic snapshot** (first touched month → batch end); **SCD1 restatement** (store region) is handled the same way |
| Data quality | **86 rule-driven checks** in 5 dimensions (completeness, validity, uniqueness, consistency, accuracy), 3 execution phases, severity ERROR/WARNING, circuit breaker |
| Results tables | `dq.RuleResult`, `dq.DimensionScoreResult`, `dq.ReconciliationResult` (+ `dq.RowViolation` drill-down) |
| Bad data | `dq.Quarantine` (immutable JSON payload) · **retry** of DEPENDENCY rows · **re-send** for SOURCE_DEFECT rows · manual discard with reason |
| Audit | `etl.PipelineRunLog` (entire run) · `etl.JobRunLog` (each job) · `etl.StepRunLog` (each step) · `etl.ErrorLog` |

> **Why not "fix in place" in quarantine?** See `docs/05_quarantine_and_retry.md`. Short version:
> the quarantine payload is *evidence* and never edited; defects are fixed **at the source** and re-sent
> (matched by `src_rec_id`), while rows that were only waiting for a parent are **replayed automatically**.

## Repository layout

```
retail-ecommerce-dwh/
├── README.md
├── deploy/
│   ├── deploy_all.sql            # builds everything in order (sqlcmd :r)
│   ├── deploy.sh / deploy.ps1    # deploy + register batches + run 12 batches + assertions
├── data_generator/
│   ├── generate_source_data.py   # deterministic CSV generator with planted issues
│   └── gen_dq_rule_catalogue.py  # source of the 86 rules -> sql/04_data_quality/03_seed_dq_config.sql
├── source_data/
│   ├── batch_2023Q1 … batch_2025Q4/   # 8 CSV files + _manifest.csv each
│   └── _ground_truth/planted_issues.csv, batch_summary.csv
├── sql/
│   ├── 00_setup/                 # database + schemas (stg, etl, dq, dwh)
│   ├── 01_etl_framework/         # BatchControl, PipelineRunLog, JobRunLog, StepRunLog, ErrorLog, TouchedPeriod + logging procs
│   ├── 02_staging/               # 8 raw tables + load views, usp_job_load_staging (BULK INSERT, retry)
│   ├── 03_dwh_model/             # dimensions, 5 fact tables, role-playing views, seeds (dim_date, unknown members)
│   ├── 04_data_quality/          # rule tables, results, quarantine, engine, retry intake, finalize, reconciliation
│   ├── 05_dwh_load/              # SCD1 / SCD2 loaders, inferred members, facts, aggregate + snapshot refresh
│   ├── 06_orchestration/         # usp_run_pipeline (1 batch), usp_run_all_batches, usp_register_batches
│   ├── 07_monitoring_and_analytics/   # monitoring views + business queries for every fact type
│   └── 08_tests/                 # post-run assertions + detection audit (planted vs found)
└── docs/                         # 8 markdown docs, diagrams (dot/png/svg), RetailDWH_Project_Documentation.pdf (+ its builder)
```

## Quick start

Requirements: SQL Server **2017+** (Developer edition is fine), `sqlcmd`, read access of the SQL Server
service account to the `source_data` folder. Python 3.9+ only if you want to regenerate the CSVs.

```bash
# Linux / macOS / Docker SQL Server (path as seen by the SQL Server process)
./deploy/deploy.sh localhost /var/opt/mssql/data/source_data
```

Or step by step: `sqlcmd -i deploy/deploy_all.sql` → `EXEC etl.usp_register_batches N'<path>'` →
`EXEC etl.usp_run_all_batches` (or `EXEC etl.usp_run_pipeline '2023Q1'` for one batch) →
`sql/08_tests/01_post_run_assertions.sql`.


## Architecture (renders on GitHub)

```mermaid
flowchart TB
  CSV[/"CSV batch every 3 months<br/>8 files + _manifest.csv"/] --> J1["JOB 1 LOAD_STAGING<br/>BULK INSERT + retry"]
  J1 --> J2["JOB 2 DQ_RETRY_INTAKE<br/>replay DEPENDENCY quarantine rows"]
  J2 --> J3["JOB 3 DQ_RULES<br/>86 rules · 3 phases"]
  J3 -->|REJECTED| Q[("dq.Quarantine<br/>immutable JSON payload")]
  J3 --> BR{"circuit<br/>breaker"}
  BR -->|too many rejects| F["batch FAILED<br/>safe to re-run"]
  BR -->|ok| J4["JOB 4 LOAD_DIMENSIONS<br/>SCD1 · SCD2 · SCD0"]
  J4 --> J5["JOB 5 LOAD_FACTS<br/>inferred members · MERGE"]
  J5 --> TP[("etl.TouchedPeriod")]
  TP --> J6["JOB 6 REFRESH_DERIVED<br/>aggregate + snapshot"]
  J6 --> J7["JOB 7 RECONCILE"]
  J7 -->|blocking FAIL| F
  J7 --> J8["JOB 8 FINALIZE_QUARANTINE"]
  J8 --> OK["batch LOADED"]
  Q -. retry .-> J2
```

```mermaid
erDiagram
  dim_date ||--o{ fact_sales : order_date
  dim_customer ||--o{ fact_sales : ""
  dim_product ||--o{ fact_sales : ""
  dim_store ||--o{ fact_sales : ""
  dim_channel ||--o{ fact_sales : ""
  dim_payment_method ||--o{ fact_sales : ""
  dim_promotion ||--o{ fact_sales : ""
  dim_date ||--o{ fact_order_fulfillment_acc : "6 role-playing dates"
  dim_customer ||--o{ fact_order_fulfillment_acc : ""
  dim_customer ||--o{ fact_customer_monthly_snapshot : ""
  dim_date ||--o{ fact_customer_monthly_snapshot : snapshot_month
  dim_date ||--o{ fact_promotion_coverage : ""
  dim_product ||--o{ fact_promotion_coverage : ""
  dim_store ||--o{ fact_promotion_coverage : ""
  dim_promotion ||--o{ fact_promotion_coverage : ""
  dim_date ||--o{ fact_sales_monthly_agg : month
  dim_channel ||--o{ fact_sales_monthly_agg : ""
```






