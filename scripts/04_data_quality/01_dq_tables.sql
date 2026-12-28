/* =====================================================================
   04_data_quality / 01_dq_tables.sql
   Rule-driven data-quality framework.

   CONFIG      dq.EntityConfig, dq.Rule, dq.DimensionThreshold, dq.RefGeo, dq.RefCategory
   RESULTS     dq.RowViolation  (row x rule, drill-down)
               dq.RuleResult    (RULE RESULT:      rows evaluated / failed per rule)
               dq.DimensionScoreResult (DIMENSION SCORE: score per entity x DQ dimension)
               dq.ReconciliationResult (RECONCILIATION RESULT: source->stg->dq->dwh->agg)
   QUARANTINE  dq.Quarantine, dq.QuarantineRuleHit, dq.QuarantineAttempt
   AUDIT       dq.PlantedIssue (ground truth from the data generator, for detection audit)
   ===================================================================== */
USE RetailDWH;
GO

CREATE TABLE dq.EntityConfig
(
    entity              VARCHAR(30) NOT NULL CONSTRAINT PK_dq_EntityConfig PRIMARY KEY,
    max_reject_pct      DECIMAL(5,2) NOT NULL,        -- circuit breaker: abort the load when more rows are rejected
    max_retry_attempts  INT          NOT NULL CONSTRAINT DF_dq_EC_retry DEFAULT 3
);
GO

CREATE TABLE dq.[Rule]
(
    rule_id               INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_dq_Rule PRIMARY KEY,
    rule_code             VARCHAR(20)  NOT NULL CONSTRAINT UQ_dq_Rule_code UNIQUE,
    entity                VARCHAR(30)  NOT NULL CONSTRAINT FK_dq_Rule_entity REFERENCES dq.EntityConfig(entity),
    dq_dimension          VARCHAR(20)  NOT NULL,
    severity              VARCHAR(10)  NOT NULL,    -- ERROR = row is quarantined, WARNING = row loads, violation is logged
    error_class           VARCHAR(20)  NOT NULL CONSTRAINT DF_dq_Rule_class DEFAULT 'SOURCE_DEFECT',  -- SOURCE_DEFECT: needs a source fix / re-send ; DEPENDENCY: retry when parent arrives
    phase                 TINYINT      NOT NULL,    -- 1 = single-row / uniqueness, 2 = needs parents of phase 1, 3 = needs orders
    rule_description      NVARCHAR(300) NOT NULL,
    violation_predicate   NVARCHAR(MAX) NOT NULL,   -- T-SQL boolean over alias s (stg row); TRUE = violation
    is_active             BIT          NOT NULL CONSTRAINT DF_dq_Rule_active DEFAULT 1,
    CONSTRAINT CK_dq_Rule_dim CHECK (dq_dimension IN ('COMPLETENESS','VALIDITY','UNIQUENESS','CONSISTENCY','ACCURACY')),
    CONSTRAINT CK_dq_Rule_sev CHECK (severity IN ('ERROR','WARNING')),
    CONSTRAINT CK_dq_Rule_class CHECK (error_class IN ('SOURCE_DEFECT','DEPENDENCY'))
);
GO

CREATE TABLE dq.DimensionThreshold
(
    dq_dimension  VARCHAR(20) NOT NULL CONSTRAINT PK_dq_DimThreshold PRIMARY KEY,   -- includes 'OVERALL'
    threshold_pct DECIMAL(6,3) NOT NULL,
    warn_band_pct DECIMAL(6,3) NOT NULL CONSTRAINT DF_dq_DT_band DEFAULT 1.0        -- WARN when within this many points below the threshold
);
GO

CREATE TABLE dq.RefGeo       (city NVARCHAR(100) NOT NULL, country NVARCHAR(100) NOT NULL, CONSTRAINT PK_dq_RefGeo PRIMARY KEY (city, country));
CREATE TABLE dq.RefCategory  (category NVARCHAR(100) NOT NULL, subcategory NVARCHAR(100) NOT NULL, CONSTRAINT PK_dq_RefCategory PRIMARY KEY (category, subcategory));
GO

CREATE TABLE dq.RowViolation
(
    run_id      BIGINT      NOT NULL,
    entity      VARCHAR(30) NOT NULL,
    rule_id     INT         NOT NULL,
    stg_row_id  BIGINT      NOT NULL,
    CONSTRAINT PK_dq_RowViolation PRIMARY KEY (run_id, entity, stg_row_id, rule_id)
);
GO

CREATE TABLE dq.RuleResult
(
    result_id      BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_dq_RuleResult PRIMARY KEY,
    run_id         BIGINT       NOT NULL,
    batch_id       INT          NOT NULL,
    rule_id        INT          NOT NULL,
    rule_code      VARCHAR(20)  NOT NULL,
    entity         VARCHAR(30)  NOT NULL,
    dq_dimension   VARCHAR(20)  NOT NULL,
    severity       VARCHAR(10)  NOT NULL,
    rows_evaluated INT          NOT NULL,
    rows_failed    INT          NOT NULL,
    pass_pct       DECIMAL(7,3) NOT NULL,
    executed_at    DATETIME2(3) NOT NULL CONSTRAINT DF_dq_RR_at DEFAULT SYSUTCDATETIME(),
    duration_ms    INT          NULL
);
CREATE INDEX IX_dq_RuleResult_run ON dq.RuleResult(run_id, entity, dq_dimension);
GO

CREATE TABLE dq.DimensionScoreResult
(
    score_id       BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_dq_DimScore PRIMARY KEY,
    run_id         BIGINT       NOT NULL,
    batch_id       INT          NOT NULL,
    entity         VARCHAR(30)  NOT NULL,          -- 'ALL' = whole batch
    dq_dimension   VARCHAR(20)  NOT NULL,          -- 'OVERALL' = across dimensions
    rules_count    INT          NOT NULL,
    rows_evaluated BIGINT       NOT NULL,
    rows_failed    BIGINT       NOT NULL,
    score_pct      DECIMAL(7,3) NOT NULL,
    threshold_pct  DECIMAL(6,3) NOT NULL,
    score_status   VARCHAR(5)   NOT NULL,          -- PASS | WARN | FAIL
    calculated_at  DATETIME2(3) NOT NULL CONSTRAINT DF_dq_DS_at DEFAULT SYSUTCDATETIME()
);
CREATE INDEX IX_dq_DimScore_run ON dq.DimensionScoreResult(run_id, entity, dq_dimension);
GO

CREATE TABLE dq.ReconciliationResult
(
    recon_id       BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_dq_Recon PRIMARY KEY,
    run_id         BIGINT        NOT NULL,
    batch_id       INT           NOT NULL,
    check_code     VARCHAR(40)   NOT NULL,
    check_name     NVARCHAR(200) NOT NULL,
    layer_from     VARCHAR(20)   NOT NULL,         -- SOURCE | STAGING | DQ | DWH | AGG
    layer_to       VARCHAR(20)   NOT NULL,
    entity         VARCHAR(30)   NULL,
    source_value   DECIMAL(24,4) NULL,
    target_value   DECIMAL(24,4) NULL,
    difference     AS (target_value - source_value),
    tolerance      DECIMAL(18,4) NOT NULL CONSTRAINT DF_dq_Recon_tol DEFAULT 0,
    recon_status   VARCHAR(5)    NOT NULL,         -- PASS | FAIL | WARN
    is_blocking    BIT           NOT NULL,         -- a blocking FAIL marks the whole run FAILED
    checked_at     DATETIME2(3)  NOT NULL CONSTRAINT DF_dq_Recon_at DEFAULT SYSUTCDATETIME()
);
CREATE INDEX IX_dq_Recon_run ON dq.ReconciliationResult(run_id, layer_from, layer_to);
GO

CREATE TABLE dq.Quarantine
(
    quarantine_id      BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_dq_Quarantine PRIMARY KEY,
    entity             VARCHAR(30)   NOT NULL,
    business_key       NVARCHAR(200) NULL,                -- source system record id (src_rec_id)
    source_batch_id    INT           NOT NULL,
    first_run_id       BIGINT        NOT NULL,
    stg_row_id         BIGINT        NOT NULL,
    source_file        NVARCHAR(200) NULL,
    file_row_seq       INT           NULL,
    payload            NVARCHAR(MAX) NOT NULL CONSTRAINT CK_dq_Q_json CHECK (ISJSON(payload) = 1),  -- IMMUTABLE evidence of the rejected row
    row_hash           VARBINARY(32) NULL,
    rule_codes         NVARCHAR(500) NULL,
    error_class        VARCHAR(20)   NOT NULL,
    status             VARCHAR(20)   NOT NULL CONSTRAINT DF_dq_Q_status DEFAULT 'OPEN',
    quarantined_at     DATETIME2(3)  NOT NULL CONSTRAINT DF_dq_Q_at DEFAULT SYSUTCDATETIME(),
    retry_attempts     INT           NOT NULL CONSTRAINT DF_dq_Q_att DEFAULT 0,
    max_attempts       INT           NOT NULL CONSTRAINT DF_dq_Q_max DEFAULT 3,
    closed_at          DATETIME2(3)  NULL,
    closed_by_run_id   BIGINT        NULL,
    closed_by          SYSNAME       NULL,                -- 'SYSTEM' or a login (manual discard)
    resolution_note    NVARCHAR(500) NULL,
    CONSTRAINT CK_dq_Q_status CHECK (status IN ('OPEN','RESOLVED_AUTO','RESOLVED_BY_RESEND','SUPERSEDED','DISCARDED','EXHAUSTED','VOIDED_BY_RERUN')),
    CONSTRAINT CK_dq_Q_class  CHECK (error_class IN ('SOURCE_DEFECT','DEPENDENCY'))
);
CREATE INDEX IX_dq_Quarantine_open ON dq.Quarantine(status, error_class, entity) INCLUDE (business_key, source_batch_id);
CREATE INDEX IX_dq_Quarantine_bk   ON dq.Quarantine(entity, business_key);
CREATE UNIQUE INDEX UX_dq_Quarantine_row ON dq.Quarantine(first_run_id, entity, stg_row_id);
GO

CREATE TABLE dq.QuarantineRuleHit
(
    quarantine_id BIGINT NOT NULL CONSTRAINT FK_dq_QRH_q REFERENCES dq.Quarantine(quarantine_id),
    rule_id       INT    NOT NULL CONSTRAINT FK_dq_QRH_r REFERENCES dq.[Rule](rule_id),
    CONSTRAINT PK_dq_QRH PRIMARY KEY (quarantine_id, rule_id)
);
GO

CREATE TABLE dq.QuarantineAttempt
(
    attempt_id        BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_dq_QAttempt PRIMARY KEY,
    quarantine_id     BIGINT        NOT NULL CONSTRAINT FK_dq_QA_q REFERENCES dq.Quarantine(quarantine_id),
    batch_id          INT           NOT NULL,
    run_id            BIGINT        NOT NULL,
    outcome           VARCHAR(15)   NOT NULL,         -- RELEASED | STILL_FAILING
    failed_rule_codes NVARCHAR(500) NULL,
    attempted_at      DATETIME2(3)  NOT NULL CONSTRAINT DF_dq_QA_at DEFAULT SYSUTCDATETIME(),
    CONSTRAINT UQ_dq_QA UNIQUE (quarantine_id, batch_id)
);
GO

CREATE TABLE dq.PlantedIssue
(
    batch_code          CHAR(6)       NOT NULL,
    entity              VARCHAR(30)   NOT NULL,
    file_row_seq        INT           NOT NULL,
    expected_rule_code  VARCHAR(20)   NOT NULL,
    issue_description   NVARCHAR(300) NULL,
    resolution_plan     VARCHAR(30)   NULL
);
CREATE INDEX IX_dq_PlantedIssue ON dq.PlantedIssue(batch_code, entity, file_row_seq);
GO
