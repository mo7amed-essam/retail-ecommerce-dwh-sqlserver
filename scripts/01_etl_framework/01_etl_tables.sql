/*===================================================================
   01_etl_framework / 01_etl_tables.sql
   Control + audit tables.
     etl.BatchControl     one row per quarterly batch (what to load, status)
     etl.PipelineRunLog   ONE ROW PER ENTIRE PIPELINE RUN  (run level)
     etl.JobRunLog        one row per JOB inside a run
     etl.StepRunLog       one row per STEP inside a job
     etl.ErrorLog         every caught error with run/job/step lineage
     etl.FileManifest     what the source says it sent (row count + control total)
     etl.TouchedPeriod    months whose aggregates / snapshots must be rebuilt
=====================================================================*/
USE RetailDWH;
GO

CREATE TABLE etl.BatchControl
(
   batch_id       INT           NOT NULL CONSTRAINT PK_BatchControl PRIMARY KEY,-- e.g. 1
   batch_code     CHAR(6)       NOT NULL CONSTRAINT UQ_BatchControl_code UNIQUE,-- e.g. 2023Q1
   period_start   DATE          NOT NULL,                                       -- e.g. 2023-01-01
   period_end     DATE          NOT NULL,                                       -- e.g. 2023-03-31 inclusive
   folder_path    NVARCHAR(500) NOT NULL,                                       --where the CSVs live(c:\source_data\batch_2023Q1) 
   batch_status   VARCHAR(20)   NOT NULL CONSTRAINT DF_BatchControl_status DEFAULT 'PENDING',
   last_run_id    BIGINT        NULL,
   attempt_count  INT           NOT NULL CONSTRAINT DF_BatchControl_att DEFAULT 0,
   loaded_at      DATETIME2(0)  NULL,
   CONSTRAINT CK_BatchControl_status CHECK (batch_status IN ('PENDING','RUNNING','LOADED','FAILED'))
);

GO

CREATE TABLE etl.PipelineRunLog
(
  run_id          BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_PipelineRunLog PRIMARY KEY,
  pipeline_name   VARCHAR(100)  NOT NULL,
  batch_id        INT           NOT NULL,
  batch_code      CHAR(6)       NOT NULL,
  run_status      VARCHAR(40)   NOT NULL CONSTRAINT DF_PipelineRunLog_status DEFAULT 'RUNNING',
  started_at      DATETIME2(4)  NOT NULL CONSTRAINT DF_PipelineRunLog_started DEFAULT SYSDATETIME(),
  ended_at        DATETIME2(4)  NULL,
  duration_sec    AS DATEDIFF(SECOND,started_at,ended_at),
  triggered_by      SYSNAME       NOT NULL CONSTRAINT DF_PipelineRunLogL_user DEFAULT SUSER_SNAME(),
  host_name         NVARCHAR(128) NULL CONSTRAINT DF_PipelineRunLogL_host DEFAULT HOST_NAME(),
  is_rerun          BIT           NOT NULL CONSTRAINT DF_PipelineRunLog_rerun DEFAULT 0,
  rows_staged       INT           NULL,
  rows_rejected     INT           NULL,      -- new quarantine rows created by this run
  rows_released     INT           NULL,      -- quarantine rows released (retry / resend) by this run
  fact_rows_inserted INT          NULL,
  fact_rows_updated  INT          NULL,
  warnings_count    INT           NOT NULL CONSTRAINT DF_PipelineRunLog_warn DEFAULT 0,
  error_message     NVARCHAR(MAX) NULL,
  CONSTRAINT CK_PipelineRunLog_status CHECK (run_status IN ('RUNNING','SUCCEEDED','SUCCEEDED_WITH_WARNINGS','FAILED'))
);

GO

CREATE TABLE etl.JobRunLog
(
    job_run_id     BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_JobRunLog PRIMARY KEY,
    run_id         BIGINT        NOT NULL CONSTRAINT FK_JobRunLog_run REFERENCES etl.PipelineRunLog(run_id),
    job_seq        INT           NOT NULL,
    job_name       VARCHAR(100)  NOT NULL,
    job_status     VARCHAR(20)   NOT NULL CONSTRAINT DF_JobRunLogL_status DEFAULT 'RUNNING',
    started_at     DATETIME2(3)  NOT NULL CONSTRAINT DF_JobRunLog_start DEFAULT SYSUTCDATETIME(),
    ended_at       DATETIME2(3)  NULL,
    duration_ms    AS DATEDIFF(MILLISECOND, started_at, ended_at),
    rows_in        BIGINT        NULL,
    rows_out       BIGINT        NULL,
    rows_rejected  BIGINT        NULL,
    error_message  NVARCHAR(MAX) NULL,
    CONSTRAINT CK_JobRunLog_status CHECK (job_status IN ('RUNNING','SUCCEEDED','FAILED','SKIPPED'))
);
CREATE INDEX IX_JobRunLog_run ON etl.JobRunLog(run_id, job_seq);

GO

CREATE TABLE etl.TouchedPeriod
(
    touched_id            BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_TouchedPeriod PRIMARY KEY,
    run_id                BIGINT        NOT NULL,
    batch_id              INT           NOT NULL,
    month_start           DATE          NOT NULL,
    touch_reason          VARCHAR(30)   NOT NULL,   -- NEW_DATA | LATE_FACT | FACT_CORRECTION | SCD1_RESTATEMENT | SCD2_REKEY | SCD2_LATE_VERSION | INFERRED_RESOLVED
    detail                NVARCHAR(200) NULL,
    created_at            DATETIME2(3)  NOT NULL CONSTRAINT DF_TP_at DEFAULT SYSUTCDATETIME(),
    agg_refreshed_run_id  BIGINT        NULL,
    snap_refreshed_run_id BIGINT        NULL,
    CONSTRAINT CK_TP_reason CHECK (touch_reason IN ('NEW_DATA','LATE_FACT','FACT_CORRECTION','SCD1_RESTATEMENT','SCD2_REKEY','SCD2_LATE_VERSION','INFERRED_RESOLVED'))
);
CREATE INDEX IX_TouchedPeriod_run ON etl.TouchedPeriod(run_id, month_start);
GO


CREATE TABLE etl.StepRunLog
(
    step_run_id    BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_StepRunLog PRIMARY KEY,
    job_run_id     BIGINT        NOT NULL CONSTRAINT FK_StepRunLog_job REFERENCES etl.JobRunLog(job_run_id),
    run_id         BIGINT        NOT NULL,
    step_seq       INT           NOT NULL,
    step_name      VARCHAR(200)  NOT NULL,
    step_status    VARCHAR(20)   NOT NULL CONSTRAINT DF_StepRunLogL_status DEFAULT 'RUNNING',
    started_at     DATETIME2(3)  NOT NULL CONSTRAINT DF_StepRunLogL_start DEFAULT SYSUTCDATETIME(),
    ended_at       DATETIME2(3)  NULL,
    duration_ms    AS DATEDIFF(MILLISECOND, started_at, ended_at),
    rows_affected  BIGINT        NULL,
    message        NVARCHAR(1000) NULL,
    CONSTRAINT CK_StepRunLog_status CHECK (step_status IN ('RUNNING','SUCCEEDED','FAILED','SKIPPED'))
);
CREATE INDEX IX_StepRunLog_job ON etl.StepRunLog(job_run_id, step_seq);
CREATE INDEX IX_StepRunLog_run ON etl.StepRunLog(run_id);
GO

CREATE TABLE etl.ErrorLog
(
    error_id       BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_ErrorLog PRIMARY KEY,
    run_id         BIGINT        NULL,
    job_run_id     BIGINT        NULL,
    step_run_id    BIGINT        NULL,
    error_number   INT           NULL,
    error_severity INT           NULL,
    error_state    INT           NULL,
    error_procedure NVARCHAR(256) NULL,
    error_line     INT           NULL,
    error_message  NVARCHAR(MAX) NULL,
    logged_at      DATETIME2(3)  NOT NULL CONSTRAINT DF_ErrorLog_at DEFAULT SYSUTCDATETIME()
);
GO

CREATE TABLE etl.FileManifest
(
    batch_id                INT           NOT NULL,
    file_name               NVARCHAR(200) NOT NULL,
    expected_rows           INT           NOT NULL,
    expected_control_total  DECIMAL(18,2) NULL,        -- order_lines.csv only: SUM(qty*price - discount)
    loaded_run_id           BIGINT        NULL,
    CONSTRAINT PK_FileManifest PRIMARY KEY (batch_id, file_name)
);
GO


