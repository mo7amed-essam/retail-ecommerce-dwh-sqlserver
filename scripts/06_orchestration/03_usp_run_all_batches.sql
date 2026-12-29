/* =====================================================================
   06_orchestration / 03_usp_run_all_batches.sql
   Runs every PENDING / FAILED batch in order and stops at the first failure.
   EXEC etl.usp_run_all_batches;            -- all 12 quarters
   EXEC etl.usp_run_all_batches @up_to = '2024Q4';
   ===================================================================== */
USE RetailDWH;
GO
CREATE OR ALTER PROCEDURE etl.usp_run_all_batches @up_to CHAR(6) = NULL
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @code CHAR(6), @run BIGINT;
    DECLARE c CURSOR LOCAL FAST_FORWARD FOR
        SELECT batch_code FROM etl.BatchControl
         WHERE batch_status IN ('PENDING', 'FAILED') AND (@up_to IS NULL OR batch_code <= @up_to) ORDER BY batch_id;
    OPEN c; FETCH NEXT FROM c INTO @code;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        PRINT CONCAT(N'>>> running batch ', @code);
        EXEC etl.usp_run_pipeline @code, @run OUTPUT;      -- THROWs on failure => loop stops
        FETCH NEXT FROM c INTO @code;
    END
    CLOSE c; DEALLOCATE c;
END
GO
