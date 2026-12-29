/* =====================================================================
   06_orchestration / 02_usp_run_pipeline.sql
   ONE PIPELINE RUN = ONE BATCH.   EXEC etl.usp_run_pipeline '2023Q1';

   Jobs (each logs itself in etl.JobRunLog / etl.StepRunLog):
     1 LOAD_STAGING          CSV -> stg (retry on file errors), manifest, standardise
     2 DQ_RETRY_INTAKE       replay open DEPENDENCY quarantine rows
     3 DQ_RULES              rules, rule results, circuit breaker, quarantine, dimension scores
     4 LOAD_DIMENSIONS       SCD1 / SCD2 / SCD0, inferred members resolved, late versions
     5 LOAD_FACTS            inferred members, accumulating, transactional, events, factless
     6 REFRESH_DERIVED       aggregate + periodic snapshot for touched months
     7 RECONCILE             source -> staging -> DQ -> DWH -> aggregate / snapshot
     8 FINALIZE_QUARANTINE   release / resolve / supersede / exhaust quarantine rows
   The whole run is logged in etl.PipelineRunLog (ONE ROW per run) and any
   failure leaves the batch FAILED, safe to re-run (every step is idempotent).
   Rules of the game: batches load strictly in order; a LOADED batch is final
   (corrections arrive as data in a later batch - they are never re-processed).
   ===================================================================== */
USE RetailDWH;
GO
CREATE OR ALTER PROCEDURE etl.usp_run_pipeline
    @batch_code CHAR(6), @run_id BIGINT = NULL OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @batch_id INT, @status VARCHAR(20), @prev_status VARCHAR(20), @warn INT, @final VARCHAR(30), @err NVARCHAR(MAX);

    SELECT @batch_id = batch_id, @status = batch_status FROM etl.BatchControl WHERE batch_code = @batch_code;
    IF @batch_id IS NULL THROW 50050, 'Unknown batch code - register batches first (etl.usp_register_batches).', 1;
    IF @status = 'LOADED' THROW 50051, 'Batch already LOADED. Corrections must arrive as data in a later batch.', 1;
    IF @status = 'RUNNING' THROW 50052, 'Batch is currently RUNNING (or a previous run died). Set its status to FAILED to re-run.', 1;
    SELECT @prev_status = batch_status FROM etl.BatchControl WHERE batch_id = @batch_id - 1;
    IF @batch_id > 1 AND ISNULL(@prev_status, '') <> 'LOADED' THROW 50053, 'The previous batch is not LOADED. Batches must load in order.', 1;

    INSERT etl.PipelineRunLog (pipeline_name, batch_id, batch_code, is_rerun)
    VALUES ('RetailDWH_QuarterlyBatch', @batch_id, @batch_code, CASE WHEN @status = 'FAILED' THEN 1 ELSE 0 END);
    SET @run_id = SCOPE_IDENTITY();
    UPDATE etl.BatchControl SET batch_status = 'RUNNING', last_run_id = @run_id, attempt_count = attempt_count + 1 WHERE batch_id = @batch_id;

    BEGIN TRY
        EXEC stg.usp_job_load_staging          @run_id, @batch_id;
        EXEC dq.usp_job_retry_intake           @run_id, @batch_id;
        EXEC dq.usp_job_run_rules              @run_id, @batch_id;
        EXEC dwh.usp_job_load_dimensions       @run_id, @batch_id;
        EXEC dwh.usp_job_load_facts            @run_id, @batch_id;
        EXEC dwh.usp_job_refresh_derived       @run_id, @batch_id;
        EXEC dq.usp_job_reconcile              @run_id, @batch_id;
        EXEC dq.usp_job_finalize_quarantine    @run_id, @batch_id;

        SELECT @warn = (SELECT COUNT(*) FROM dq.ReconciliationResult WHERE run_id = @run_id AND recon_status <> 'PASS')
                     + (SELECT COUNT(*) FROM dq.DimensionScoreResult WHERE run_id = @run_id AND entity <> 'ALL' AND dq_dimension <> 'OVERALL' AND score_status = 'FAIL');
        SET @final = CASE WHEN @warn > 0 THEN 'SUCCEEDED_WITH_WARNINGS' ELSE 'SUCCEEDED' END;
        UPDATE etl.PipelineRunLog SET run_status = @final, ended_at = SYSUTCDATETIME(), warnings_count = @warn WHERE run_id = @run_id;
        UPDATE etl.BatchControl SET batch_status = 'LOADED', loaded_at = SYSUTCDATETIME() WHERE batch_id = @batch_id;
    END TRY
    BEGIN CATCH
        SET @err = ERROR_MESSAGE();
        UPDATE etl.PipelineRunLog SET run_status = 'FAILED', ended_at = SYSUTCDATETIME(), error_message = @err WHERE run_id = @run_id;
        UPDATE etl.BatchControl SET batch_status = 'FAILED' WHERE batch_id = @batch_id;
        THROW;
    END CATCH
END
GO
