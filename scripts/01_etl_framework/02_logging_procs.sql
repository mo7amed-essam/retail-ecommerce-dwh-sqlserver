/* =====================================================================
   01_etl_framework / 02_logging_procs.sql
   Logging helpers used by EVERY job. Logging happens OUTSIDE the data
   transaction of a step, so a rollback never erases the audit trail.
   ===================================================================== */
   USE RetailDWH;

   GO

CREATE OR ALTER PROCEDURE etl.usp_StartJob
      @run_id BIGINT , @job_name VARCHAR(100) , @job_run_id BIGINT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    INSERT etl.JobRunLog(run_id,job_seq,job_name)
    select @run_id ,ISNULL(MAX(job_seq),0)+1 ,@job_name
    from etl.JobRunLog 
    where run_id = @run_id
    set @job_run_id = SCOPE_IDENTITY();
END
GO

CREATE OR ALTER PROCEDURE etl.usp_EndJob
    @job_run_id BIGINT, @status VARCHAR(20) = 'SUCCEEDED',
    @rows_in BIGINT = NULL, @rows_out BIGINT = NULL, @rows_rejected BIGINT = NULL,
    @error_message NVARCHAR(MAX) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE etl.JobRunLog
        SET job_status = @status, ended_at = SYSUTCDATETIME(),
            rows_in = @rows_in, rows_out = @rows_out, rows_rejected = @rows_rejected,
            error_message = @error_message
        WHERE job_run_id = @job_run_id;
END
GO 


CREATE OR ALTER PROCEDURE etl.usp_StartStep
    @job_run_id BIGINT, @step_name VARCHAR(200), @step_run_id BIGINT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @run_id BIGINT = (SELECT run_id FROM etl.JobRunLog WHERE job_run_id = @job_run_id);
    INSERT etl.StepRunLog (job_run_id, run_id, step_seq, step_name)
    SELECT @job_run_id, @run_id, ISNULL(MAX(step_seq), 0) + 1, @step_name
    FROM etl.StepRunLog WHERE job_run_id = @job_run_id;
    SET @step_run_id = SCOPE_IDENTITY();
END
GO

CREATE OR ALTER PROCEDURE etl.usp_EndStep
    @step_run_id BIGINT, @status VARCHAR(20) = 'SUCCEEDED',
    @rows_affected BIGINT = NULL, @message NVARCHAR(1000) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    UPDATE etl.StepRunLog
       SET step_status = @status, ended_at = SYSUTCDATETIME(),
           rows_affected = @rows_affected, message = @message
     WHERE step_run_id = @step_run_id;
END
GO

/* Call from inside a CATCH block (ERROR_* functions are visible here). */
CREATE OR ALTER PROCEDURE etl.usp_LogError
    @run_id BIGINT = NULL, @job_run_id BIGINT = NULL, @step_run_id BIGINT = NULL
AS
BEGIN
    SET NOCOUNT ON;
    INSERT etl.ErrorLog (run_id, job_run_id, step_run_id, error_number, error_severity, error_state,
                         error_procedure, error_line, error_message)
    VALUES (@run_id, @job_run_id, @step_run_id, ERROR_NUMBER(), ERROR_SEVERITY(), ERROR_STATE(),
            ERROR_PROCEDURE(), ERROR_LINE(), ERROR_MESSAGE());
    IF @step_run_id IS NOT NULL
        EXEC etl.usp_EndStep @step_run_id, 'FAILED', NULL, @message = N'See etl.ErrorLog';
END
GO

/* Generic helper: register touched months (distinct) for the current run. */
CREATE OR ALTER PROCEDURE etl.usp_AddTouchedMonth
    @run_id BIGINT, @batch_id INT, @month_start DATE, @reason VARCHAR(30), @detail NVARCHAR(200) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS (SELECT 1 FROM etl.TouchedPeriod
                   WHERE run_id = @run_id AND month_start = @month_start AND touch_reason = @reason)
        INSERT etl.TouchedPeriod (run_id, batch_id, month_start, touch_reason, detail)
        VALUES (@run_id, @batch_id, @month_start, @reason, @detail);
END
GO

