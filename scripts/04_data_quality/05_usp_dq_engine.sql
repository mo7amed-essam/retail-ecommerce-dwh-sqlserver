/* =====================================================================
   04_data_quality / 05_usp_dq_engine.sql
   JOB 4 - DQ_RULES   the rule engine
     1. count rows per entity
     2. run the rules phase by phase (1 = row/uniqueness, 2 = needs phase-1 parents,
        3 = needs orders). After every phase each staged row becomes
        VALID or REJECTED, so later phases only trust VALID parents.
        Every violation is written to dq.RowViolation, one summary row per rule
        to dq.RuleResult  (= RULE RESULT).
     3. circuit breaker: abort when too many rows of an entity are rejected
     4. write rejected rows to dq.Quarantine (immutable JSON payload)
     5. compute dq.DimensionScoreResult (= DIMENSION SCORE)
   Severity ERROR   -> row is rejected and quarantined
   Severity WARNING -> row is loaded, violation is only logged and scored
   ===================================================================== */
USE RetailDWH;
GO
CREATE OR ALTER PROCEDURE dq.usp_job_run_rules
    @run_id BIGINT, @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @job BIGINT, @step BIGINT, @n BIGINT = 0, @total_q BIGINT = 0, @msg NVARCHAR(2000), @sql NVARCHAR(MAX);
    DECLARE @entity VARCHAR(30), @rule_id INT, @rule_code VARCHAR(20), @dim VARCHAR(20), @sev VARCHAR(10), @pred NVARCHAR(MAX);
    DECLARE @phase TINYINT = 1, @failed INT, @evaluated INT, @t0 DATETIME2(3), @maxatt INT, @viol BIGINT;
    DECLARE @rows_in BIGINT = 0;

    EXEC etl.usp_StartJob @run_id, 'DQ_RULES', @job OUTPUT;
    BEGIN TRY
        DELETE dq.RowViolation WHERE run_id = @run_id;
        DELETE dq.RuleResult WHERE run_id = @run_id;
        DELETE dq.DimensionScoreResult WHERE run_id = @run_id;

        /* ---- 1. row counts per entity ---------------------------------- */
        EXEC etl.usp_StartStep @job, 'Count staged rows per entity', @step OUTPUT;
        CREATE TABLE #cnt (entity VARCHAR(30) NOT NULL PRIMARY KEY, total INT NOT NULL, rejected INT NOT NULL DEFAULT 0);
        DECLARE ec CURSOR LOCAL FAST_FORWARD FOR SELECT entity FROM dq.EntityConfig;
        OPEN ec; FETCH NEXT FROM ec INTO @entity;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @sql = N'SELECT @c = COUNT(*) FROM stg.' + QUOTENAME(@entity) + N' WHERE batch_id = @b;';
            EXEC sp_executesql @sql, N'@b INT, @c INT OUTPUT', @batch_id, @evaluated OUTPUT;
            INSERT #cnt (entity, total) VALUES (@entity, @evaluated);
            SET @rows_in += @evaluated;
            FETCH NEXT FROM ec INTO @entity;
        END
        CLOSE ec; DEALLOCATE ec;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @rows_in;

        /* ---- 2. rules, phase by phase ---------------------------------- */
        WHILE @phase <= 3
        BEGIN
            SET @msg = N'Run phase ' + CAST(@phase AS NVARCHAR(2)) + N' rules';
            EXEC etl.usp_StartStep @job, @msg, @step OUTPUT;
            SET @viol = 0;
            DECLARE rc CURSOR LOCAL FAST_FORWARD FOR
                SELECT rule_id, rule_code, entity, dq_dimension, severity, violation_predicate
                  FROM dq.[Rule] WHERE is_active = 1 AND phase = @phase ORDER BY rule_id;
            OPEN rc; FETCH NEXT FROM rc INTO @rule_id, @rule_code, @entity, @dim, @sev, @pred;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                SET @t0 = SYSUTCDATETIME();
                SET @sql = N'INSERT dq.RowViolation (run_id, entity, rule_id, stg_row_id) '
                         + N'SELECT @run_id, @entity, @rule_id, s.stg_row_id FROM stg.' + QUOTENAME(@entity)
                         + N' s WHERE s.batch_id = @batch_id AND (' + @pred + N'); SET @failed = @@ROWCOUNT;';
                BEGIN TRY
                    EXEC sp_executesql @sql, N'@run_id BIGINT, @entity VARCHAR(30), @rule_id INT, @batch_id INT, @failed INT OUTPUT',
                         @run_id, @entity, @rule_id, @batch_id, @failed OUTPUT;
                END TRY
                BEGIN CATCH
                    DECLARE @rm NVARCHAR(2000) = CONCAT(N'Rule ', @rule_code, N' failed to execute: ', ERROR_MESSAGE());
                    THROW 50020, @rm, 1;
                END CATCH
                SELECT @evaluated = total FROM #cnt WHERE entity = @entity;
                INSERT dq.RuleResult (run_id, batch_id, rule_id, rule_code, entity, dq_dimension, severity,
                                      rows_evaluated, rows_failed, pass_pct, duration_ms)
                VALUES (@run_id, @batch_id, @rule_id, @rule_code, @entity, @dim, @sev, @evaluated, @failed,
                        CASE WHEN @evaluated = 0 THEN 100 ELSE CAST(100.0 * (@evaluated - @failed) / @evaluated AS DECIMAL(7,3)) END,
                        DATEDIFF(MILLISECOND, @t0, SYSUTCDATETIME()));
                SET @viol += @failed;
                FETCH NEXT FROM rc INTO @rule_id, @rule_code, @entity, @dim, @sev, @pred;
            END
            CLOSE rc; DEALLOCATE rc;

            /* after the phase: every row is VALID (no ERROR hit so far) or REJECTED */
            DECLARE sc CURSOR LOCAL FAST_FORWARD FOR SELECT entity FROM dq.EntityConfig;
            OPEN sc; FETCH NEXT FROM sc INTO @entity;
            WHILE @@FETCH_STATUS = 0
            BEGIN
                SET @sql = N'UPDATE s SET dq_status = CASE WHEN EXISTS (SELECT 1 FROM dq.RowViolation rv JOIN dq.Rule r ON r.rule_id = rv.rule_id '
                         + N'WHERE rv.run_id = @run_id AND rv.entity = @entity AND rv.stg_row_id = s.stg_row_id AND r.severity = ''ERROR'') THEN ''REJECTED'' ELSE ''VALID'' END '
                         + N'FROM stg.' + QUOTENAME(@entity) + N' s WHERE s.batch_id = @batch_id;';
                EXEC sp_executesql @sql, N'@run_id BIGINT, @entity VARCHAR(30), @batch_id INT', @run_id, @entity, @batch_id;
                FETCH NEXT FROM sc INTO @entity;
            END
            CLOSE sc; DEALLOCATE sc;

            EXEC etl.usp_EndStep @step, 'SUCCEEDED', @viol;
            SET @phase += 1;
        END

        /* ---- 3. circuit breaker ----------------------------------------- */
        EXEC etl.usp_StartStep @job, 'Circuit breaker (reject threshold per entity)', @step OUTPUT;
        DECLARE bc CURSOR LOCAL FAST_FORWARD FOR SELECT entity FROM dq.EntityConfig;
        OPEN bc; FETCH NEXT FROM bc INTO @entity;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @sql = N'UPDATE #cnt SET rejected = (SELECT COUNT(*) FROM stg.' + QUOTENAME(@entity)
                     + N' WHERE batch_id = @b AND dq_status = ''REJECTED'') WHERE entity = @e;';
            EXEC sp_executesql @sql, N'@b INT, @e VARCHAR(30)', @batch_id, @entity;
            FETCH NEXT FROM bc INTO @entity;
        END
        CLOSE bc; DEALLOCATE bc;
        SELECT @msg = STRING_AGG(CAST(CONCAT(c.entity, N' ', CAST(CAST(100.0 * c.rejected / c.total AS DECIMAL(5,1)) AS NVARCHAR(10)), N'% > ', CAST(e.max_reject_pct AS NVARCHAR(10)), N'%') AS NVARCHAR(MAX)), N'; ')
          FROM #cnt c JOIN dq.EntityConfig e ON e.entity = c.entity
         WHERE c.total > 0 AND 100.0 * c.rejected / c.total > e.max_reject_pct;
        IF @msg IS NOT NULL
        BEGIN
            SET @msg = N'Circuit breaker tripped - batch NOT loaded, investigate the source files: ' + @msg;
            EXEC etl.usp_EndStep @step, 'FAILED', NULL, @msg;
            THROW 50010, @msg, 1;
        END
        EXEC etl.usp_EndStep @step, 'SUCCEEDED';

        /* ---- 4. quarantine ---------------------------------------------- */
        EXEC etl.usp_StartStep @job, 'Write rejected rows to dq.Quarantine', @step OUTPUT;
        BEGIN TRAN;
        DECLARE qc CURSOR LOCAL FAST_FORWARD FOR SELECT entity, max_retry_attempts FROM dq.EntityConfig;
        OPEN qc; FETCH NEXT FROM qc INTO @entity, @maxatt;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @sql = N'
INSERT dq.Quarantine (entity, business_key, source_batch_id, first_run_id, stg_row_id, source_file, file_row_seq, payload, row_hash,
                      rule_codes, error_class, status, max_attempts, closed_at, closed_by, resolution_note)
SELECT @e, s.business_key, s.batch_id, @run_id, s.stg_row_id, s.source_file, s.file_row_seq,
       (SELECT s.* FOR JSON PATH, WITHOUT_ARRAY_WRAPPER), s.row_hash, v.rule_codes,
       CASE v.cls WHEN 1 THEN ''SOURCE_DEFECT'' ELSE ''DEPENDENCY'' END,
       x.st, @maxatt,
       CASE WHEN x.st = ''DISCARDED'' THEN SYSUTCDATETIME() END,
       CASE WHEN x.st = ''DISCARDED'' THEN ''SYSTEM'' END,
       CASE WHEN x.st = ''DISCARDED'' THEN N''Exact duplicate of an accepted row in the same batch'' END
  FROM stg.{E} s
  JOIN (SELECT rv.stg_row_id,
               STRING_AGG(CAST(r.rule_code AS NVARCHAR(50)), N'','') WITHIN GROUP (ORDER BY r.rule_code) AS rule_codes,
               MIN(CASE r.error_class WHEN ''SOURCE_DEFECT'' THEN 1 ELSE 2 END) AS cls,
               MIN(CASE WHEN r.rule_code LIKE ''%[_]UNQ[_]%'' THEN 1 ELSE 0 END) AS only_dup
          FROM dq.RowViolation rv JOIN dq.Rule r ON r.rule_id = rv.rule_id
         WHERE rv.run_id = @run_id AND rv.entity = @e AND r.severity = ''ERROR''
         GROUP BY rv.stg_row_id) v ON v.stg_row_id = s.stg_row_id
 CROSS APPLY (SELECT CASE WHEN v.only_dup = 1 AND EXISTS (SELECT 1 FROM stg.{E} a WHERE a.batch_id = s.batch_id
                    AND a.business_key = s.business_key AND a.row_hash = s.row_hash AND a.dq_status = ''VALID'')
                  THEN ''DISCARDED'' ELSE ''OPEN'' END AS st) x
 WHERE s.batch_id = @batch_id AND s.dq_status = ''REJECTED'' AND s.is_retry = 0;';
            SET @sql = REPLACE(@sql, N'{E}', QUOTENAME(@entity));
            EXEC sp_executesql @sql, N'@e VARCHAR(30), @run_id BIGINT, @batch_id INT, @maxatt INT', @entity, @run_id, @batch_id, @maxatt;
            SET @total_q += @@ROWCOUNT;
            FETCH NEXT FROM qc INTO @entity, @maxatt;
        END
        CLOSE qc; DEALLOCATE qc;

        INSERT dq.QuarantineRuleHit (quarantine_id, rule_id)
        SELECT q.quarantine_id, rv.rule_id
          FROM dq.Quarantine q
          JOIN dq.RowViolation rv ON rv.run_id = q.first_run_id AND rv.entity = q.entity AND rv.stg_row_id = q.stg_row_id
          JOIN dq.[Rule] r ON r.rule_id = rv.rule_id AND r.severity = 'ERROR'
         WHERE q.first_run_id = @run_id;
        COMMIT;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @total_q;

        /* ---- 5. dimension scores ---------------------------------------- */
        EXEC etl.usp_StartStep @job, 'Calculate dimension scores', @step OUTPUT;
        CREATE TABLE #sc (entity VARCHAR(30) NOT NULL, dq_dimension VARCHAR(20) NOT NULL, rules_count INT NOT NULL, ev BIGINT NOT NULL, fl BIGINT NOT NULL);
        -- score = share of ROWS that violate none of the rules of the dimension
        INSERT #sc
        SELECT rr.entity, rr.dq_dimension, rr.n, t.total, ISNULL(f.fl, 0)
          FROM (SELECT entity, dq_dimension, COUNT(*) AS n FROM dq.RuleResult WHERE run_id = @run_id GROUP BY entity, dq_dimension) rr
          JOIN #cnt t ON t.entity = rr.entity
          LEFT JOIN (SELECT rv.entity, r.dq_dimension, COUNT(DISTINCT rv.stg_row_id) AS fl
                       FROM dq.RowViolation rv JOIN dq.[Rule] r ON r.rule_id = rv.rule_id
                      WHERE rv.run_id = @run_id GROUP BY rv.entity, r.dq_dimension) f
                 ON f.entity = rr.entity AND f.dq_dimension = rr.dq_dimension;
        INSERT #sc
        SELECT t.entity, 'OVERALL', x.n, t.total, ISNULL(f.fl, 0)
          FROM #cnt t
          CROSS APPLY (SELECT COUNT(*) AS n FROM dq.RuleResult WHERE run_id = @run_id AND entity = t.entity) x
          LEFT JOIN (SELECT entity, COUNT(DISTINCT stg_row_id) AS fl FROM dq.RowViolation WHERE run_id = @run_id GROUP BY entity) f ON f.entity = t.entity;
        INSERT #sc SELECT 'ALL', dq_dimension, SUM(rules_count), SUM(ev), SUM(fl) FROM #sc WHERE entity <> 'ALL' GROUP BY dq_dimension;
        INSERT dq.DimensionScoreResult (run_id, batch_id, entity, dq_dimension, rules_count, rows_evaluated, rows_failed, score_pct, threshold_pct, score_status)
        SELECT @run_id, @batch_id, x.entity, x.dq_dimension, x.rules_count, x.ev, x.fl,
               CAST(CASE WHEN x.ev = 0 THEN 100 ELSE 100.0 * (1.0 - 1.0 * x.fl / x.ev) END AS DECIMAL(7,3)),
               th.threshold_pct,
               CASE WHEN (CASE WHEN x.ev = 0 THEN 100 ELSE 100.0 * (1.0 - 1.0 * x.fl / x.ev) END) >= th.threshold_pct THEN 'PASS'
                    WHEN (CASE WHEN x.ev = 0 THEN 100 ELSE 100.0 * (1.0 - 1.0 * x.fl / x.ev) END) >= th.threshold_pct - th.warn_band_pct THEN 'WARN'
                    ELSE 'FAIL' END
          FROM #sc x JOIN dq.DimensionThreshold th ON th.dq_dimension = x.dq_dimension;
        SET @n = @@ROWCOUNT;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n;

        UPDATE etl.PipelineRunLog SET rows_staged = @rows_in, rows_rejected = @total_q WHERE run_id = @run_id;
        DECLARE @rows_out INT = @rows_in - @total_q;
        EXEC etl.usp_EndJob @job, 'SUCCEEDED', @rows_in = @rows_in, @rows_out = @rows_out, @rows_rejected = @total_q;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        DECLARE @err NVARCHAR(MAX) = ERROR_MESSAGE();
        EXEC etl.usp_LogError @run_id, @job, @step;
        EXEC etl.usp_EndJob @job, 'FAILED', @rows_in = @rows_in, @error_message = @err;
        THROW;
    END CATCH
END
GO
