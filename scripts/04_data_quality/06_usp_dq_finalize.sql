/* =====================================================================
   04_data_quality / 06_usp_dq_finalize.sql
   JOB 8 - FINALIZE_QUARANTINE   (runs only after facts were loaded successfully)
   Quarantine state changes are applied LAST so that a failed run leaves
   the quarantine exactly as it was (the retry is simply attempted again).

     RESOLVED_AUTO       a DEPENDENCY row was replayed from its payload and is now VALID
     RESOLVED_BY_RESEND  a corrected row with the same src_rec_id was loaded
     SUPERSEDED          re-sent but rejected again -> the new quarantine row replaces it
     EXHAUSTED           retried max_retry_attempts batches, still failing -> manual decision
     DISCARDED           closed on purpose (reason + who) via dq.usp_discard_quarantine
   Also: dq.usp_discard_quarantine (manual workflow) and dq.vw_quarantine_aging.
   ===================================================================== */
USE RetailDWH;
GO
CREATE OR ALTER PROCEDURE dq.usp_job_finalize_quarantine
    @run_id BIGINT, @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @job BIGINT, @step BIGINT, @n BIGINT, @sql NVARCHAR(MAX), @e VARCHAR(30);
    DECLARE @released BIGINT = 0, @resent BIGINT = 0, @superseded BIGINT = 0, @exhausted BIGINT = 0, @still BIGINT = 0;
    DECLARE @code CHAR(6) = (SELECT batch_code FROM etl.BatchControl WHERE batch_id = @batch_id);
    DECLARE @note NVARCHAR(500);

    EXEC etl.usp_StartJob @run_id, 'FINALIZE_QUARANTINE', @job OUTPUT;
    BEGIN TRY
        BEGIN TRAN;
        DECLARE ec CURSOR LOCAL FAST_FORWARD FOR SELECT entity FROM dq.EntityConfig;
        OPEN ec; FETCH NEXT FROM ec INTO @e;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            /* a) retry rows that passed -> RESOLVED_AUTO */
            SET @sql = N'
INSERT dq.QuarantineAttempt (quarantine_id, batch_id, run_id, outcome)
SELECT s.quarantine_id, @b, @run, ''RELEASED'' FROM stg.' + QUOTENAME(@e) + N' s
 WHERE s.batch_id = @b AND s.is_retry = 1 AND s.dq_status = ''VALID''
   AND NOT EXISTS (SELECT 1 FROM dq.QuarantineAttempt a WHERE a.quarantine_id = s.quarantine_id AND a.batch_id = @b);
UPDATE q SET status = ''RESOLVED_AUTO'', retry_attempts = q.retry_attempts + 1, closed_at = SYSUTCDATETIME(), closed_by_run_id = @run,
       closed_by = ''SYSTEM'', resolution_note = N''Dependency satisfied - replayed from the quarantine payload in batch '' + @code
  FROM dq.Quarantine q JOIN stg.' + QUOTENAME(@e) + N' s ON s.quarantine_id = q.quarantine_id
 WHERE s.batch_id = @b AND s.is_retry = 1 AND s.dq_status = ''VALID'' AND q.status = ''OPEN'';
SET @cnt = @@ROWCOUNT;';
            EXEC sp_executesql @sql, N'@b INT, @run BIGINT, @code CHAR(6), @cnt BIGINT OUTPUT', @batch_id, @run_id, @code, @n OUTPUT;
            SET @released += @n;

            /* b) corrected row re-sent in this batch -> RESOLVED_BY_RESEND */
            SET @sql = N'
UPDATE q SET status = ''RESOLVED_BY_RESEND'', closed_at = SYSUTCDATETIME(), closed_by_run_id = @run, closed_by = ''SYSTEM'',
       resolution_note = N''Corrected row with the same source record id loaded in batch '' + @code
  FROM dq.Quarantine q
 WHERE q.entity = @e AND q.status = ''OPEN'' AND q.source_batch_id < @b
   AND EXISTS (SELECT 1 FROM stg.' + QUOTENAME(@e) + N' s WHERE s.batch_id = @b AND s.is_retry = 0 AND s.dq_status = ''VALID'' AND s.business_key = q.business_key);
SET @cnt = @@ROWCOUNT;';
            EXEC sp_executesql @sql, N'@b INT, @run BIGINT, @code CHAR(6), @e VARCHAR(30), @cnt BIGINT OUTPUT', @batch_id, @run_id, @code, @e, @n OUTPUT;
            SET @resent += @n;

            /* c) re-sent and rejected again -> old row is SUPERSEDED by the new quarantine row */
            UPDATE old SET status = 'SUPERSEDED', closed_at = SYSUTCDATETIME(), closed_by_run_id = @run_id, closed_by = 'SYSTEM',
                   resolution_note = N'Re-sent in batch ' + @code + N' and rejected again; see the newer quarantine row'
              FROM dq.Quarantine old
             WHERE old.entity = @e AND old.status = 'OPEN' AND old.source_batch_id < @batch_id
               AND EXISTS (SELECT 1 FROM dq.Quarantine nw WHERE nw.entity = old.entity AND nw.business_key = old.business_key
                              AND nw.first_run_id = @run_id AND nw.status = 'OPEN');
            SET @superseded += @@ROWCOUNT;

            /* d) retry rows that failed again -> attempt counter (+ EXHAUSTED at the limit) */
            SET @sql = N'
INSERT dq.QuarantineAttempt (quarantine_id, batch_id, run_id, outcome, failed_rule_codes)
SELECT s.quarantine_id, @b, @run, ''STILL_FAILING'',
       (SELECT STRING_AGG(CAST(r.rule_code AS NVARCHAR(50)), N'','') FROM dq.RowViolation rv JOIN dq.Rule r ON r.rule_id = rv.rule_id AND r.severity = ''ERROR''
         WHERE rv.run_id = @run AND rv.entity = @e AND rv.stg_row_id = s.stg_row_id)
  FROM stg.' + QUOTENAME(@e) + N' s JOIN dq.Quarantine q ON q.quarantine_id = s.quarantine_id AND q.status = ''OPEN''
 WHERE s.batch_id = @b AND s.is_retry = 1 AND s.dq_status = ''REJECTED''
   AND NOT EXISTS (SELECT 1 FROM dq.QuarantineAttempt a WHERE a.quarantine_id = s.quarantine_id AND a.batch_id = @b);
SET @cnt = @@ROWCOUNT;
UPDATE q SET retry_attempts = (SELECT COUNT(*) FROM dq.QuarantineAttempt a WHERE a.quarantine_id = q.quarantine_id)
  FROM dq.Quarantine q JOIN stg.' + QUOTENAME(@e) + N' s ON s.quarantine_id = q.quarantine_id
 WHERE s.batch_id = @b AND s.is_retry = 1 AND s.dq_status = ''REJECTED'' AND q.status = ''OPEN'';';
            EXEC sp_executesql @sql, N'@b INT, @run BIGINT, @e VARCHAR(30), @cnt BIGINT OUTPUT', @batch_id, @run_id, @e, @n OUTPUT;
            SET @still += @n;

            UPDATE dq.Quarantine
               SET status = 'EXHAUSTED', closed_at = SYSUTCDATETIME(), closed_by_run_id = @run_id, closed_by = 'SYSTEM',
                   resolution_note = N'Retry attempts exhausted - needs a manual decision (discard, or fix the parent upstream)'
             WHERE entity = @e AND status = 'OPEN' AND error_class = 'DEPENDENCY' AND retry_attempts >= max_attempts;
            SET @exhausted += @@ROWCOUNT;

            FETCH NEXT FROM ec INTO @e;
        END
        CLOSE ec; DEALLOCATE ec;
        COMMIT;

        EXEC etl.usp_StartStep @job, 'Quarantine bookkeeping summary', @step OUTPUT;
        SET @note = CONCAT(N'released_by_retry=', @released, N'; resolved_by_resend=', @resent, N'; superseded=', @superseded,
                           N'; retry_failed_again=', @still, N'; exhausted=', @exhausted);
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @released, @note;
        UPDATE etl.PipelineRunLog SET rows_released = @released + @resent WHERE run_id = @run_id;
        EXEC etl.usp_EndJob @job, 'SUCCEEDED', @rows_out = @released;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        DECLARE @err NVARCHAR(MAX) = ERROR_MESSAGE();
        EXEC etl.usp_LogError @run_id, @job, @step;
        EXEC etl.usp_EndJob @job, 'FAILED', @error_message = @err;
        THROW;
    END CATCH
END
GO

/* Manual workflow: close a quarantine row on purpose. Reason is mandatory, who is recorded. */
CREATE OR ALTER PROCEDURE dq.usp_discard_quarantine
    @quarantine_id BIGINT, @reason NVARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON;
    IF @reason IS NULL OR LEN(LTRIM(RTRIM(@reason))) < 10
        THROW 50040, 'A meaningful reason (>= 10 characters) is required to discard a quarantine row.', 1;
    UPDATE dq.Quarantine
       SET status = 'DISCARDED', closed_at = SYSUTCDATETIME(), closed_by = SUSER_SNAME(), resolution_note = @reason
     WHERE quarantine_id = @quarantine_id AND status IN ('OPEN', 'EXHAUSTED');
    IF @@ROWCOUNT = 0
        THROW 50041, 'Quarantine row not found or already closed.', 1;
END
GO

/* Aging report: how long do rows sit in quarantine? (alert when open_age_batches grows) */
CREATE OR ALTER VIEW dq.vw_quarantine_aging AS
SELECT q.entity, q.error_class, q.status, COUNT(*) AS rows_count,
       MIN(q.source_batch_id) AS oldest_source_batch_id,
       MAX((SELECT MAX(batch_id) FROM etl.BatchControl WHERE batch_status = 'LOADED') - q.source_batch_id) AS max_open_age_batches
  FROM dq.Quarantine q
 WHERE q.status IN ('OPEN', 'EXHAUSTED')
 GROUP BY q.entity, q.error_class, q.status;
GO
