/* =====================================================================
   06_orchestration / 01_usp_register_batches.sql
   Registers the 12 quarterly batches (2023Q1 .. 2025Q4) in etl.BatchControl.
   @root_path = folder that contains batch_2023Q1, batch_2023Q2, ...
    on Linux use '/' paths  on windows use '\' paths)
   ===================================================================== */


USE RetailDWH;
GO
CREATE OR ALTER PROCEDURE etl.usp_register_batches  @root_path NVARCHAR(MAX) 
AS
BEGIN
   SET NOCOUNT ON;
   declare @sep NCHAR(1) = CASE WHEN @root_path LIKE N'%\%' THEN N'\' ELSE N'/' END;
   IF RIGHT(@root_path,1) in (N'\' , N'/')SET @root_path = LEFT(@root_path,LEN(@root_path)-1);

   WITH Q AS(SELECT value as id ,   2023 + (value - 1) / 4  AS [year], ((value - 1) %4) + 1 as [quarter] FROM generate_series(1,12,1))

   MERGE INTO  etl.BatchControl as t
   USING (select id as batch_id ,
                 CONCAT([year] , 'Q' , [quarter]) AS batch_code,
                 DATEFROMPARTS([year] , 3 * [quarter] - 2 , 1) AS period_start,
                 EOMONTH(DATEFROMPARTS([year], 3 * [quarter], 1)) AS period_end ,
                 CONCAT(@root_path , @sep , N'batch_' , CONCAT([year] , 'Q' , [quarter])) AS folder_path
         from Q)s 
       ON t.batch_id = s.batch_id
    WHEN MATCHED THEN UPDATE SET t.folder_path = s.folder_path
    WHEN NOT MATCHED THEN INSERT (batch_id, batch_code, period_start, period_end, folder_path) 
                          VALUES (s.batch_id, s.batch_code, s.period_start, s.period_end, s.folder_path);


END
GO

/* =====================================================================
   Test usp_register_batches
   input -> root_path
   EXEC ETL.usp_register_batches @root_path = N'c:\retail-ecommerce-dwh\'
   select * from etl.batchcontrol
   ===================================================================== */
