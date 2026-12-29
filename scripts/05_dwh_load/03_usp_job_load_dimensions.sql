/* =====================================================================
   05_dwh_load / 03_usp_job_load_dimensions.sql
   JOB 5 - LOAD_DIMENSIONS : promotions, stores (SCD1) -> products, customers (SCD2/1/0)
   Only rows with dq_status = 'VALID' are ever read from staging.
   ===================================================================== */
USE RetailDWH;
GO
CREATE OR ALTER PROCEDURE dwh.usp_job_load_dimensions
    @run_id BIGINT, @batch_id INT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @job BIGINT, @cnt BIGINT;
    EXEC etl.usp_StartJob @run_id, 'LOAD_DIMENSIONS', @job OUTPUT;
    BEGIN TRY
        EXEC dwh.usp_load_dim_promotion @run_id, @batch_id, @job;
        EXEC dwh.usp_load_dim_store     @run_id, @batch_id, @job;
        EXEC dwh.usp_load_dim_product   @run_id, @batch_id, @job;
        EXEC dwh.usp_load_dim_customer  @run_id, @batch_id, @job;
        SELECT @cnt = COUNT(*) FROM stg.customers WHERE batch_id = @batch_id AND dq_status = 'VALID';
        EXEC etl.usp_EndJob @job, 'SUCCEEDED', @rows_in = @cnt, @rows_out = @cnt;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        DECLARE @err NVARCHAR(MAX) = ERROR_MESSAGE(), @step BIGINT;
        SELECT TOP (1) @step = step_run_id FROM etl.StepRunLog WHERE job_run_id = @job AND step_status = 'RUNNING' ORDER BY step_run_id DESC;
        EXEC etl.usp_LogError @run_id, @job, @step;
        EXEC etl.usp_EndJob @job, 'FAILED', @error_message = @err;
        THROW;
    END CATCH
END
GO
