/* =====================================================================
   05_dwh_load / 01_usp_load_dim_simple.sql
   SCD Type 1 dimensions: promotions and stores.
   Store REGION is stored in the aggregate fact => an SCD1 overwrite RESTATES
   history, so every month in which the store had sales is registered in
   etl.TouchedPeriod (reason SCD1_RESTATEMENT) and rebuilt later.
   ===================================================================== */
USE RetailDWH;
GO
CREATE OR ALTER PROCEDURE dwh.usp_load_dim_promotion @run_id BIGINT, @batch_id INT, @job BIGINT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @step BIGINT, @n BIGINT, @ins BIGINT, @upd BIGINT;
    EXEC etl.usp_StartStep @job, 'dim_promotion (SCD1): insert new, overwrite changed', @step OUTPUT;
    SELECT promotion_id, promotion_name, promo_type, TRY_CAST(discount_pct AS DECIMAL(5,2)) AS discount_pct,
           TRY_CONVERT(DATE, start_date, 23) AS start_date, TRY_CONVERT(DATE, end_date, 23) AS end_date,
           ROW_NUMBER() OVER (PARTITION BY promotion_id ORDER BY stg_row_id DESC) AS rn
      INTO #p FROM stg.promotions WHERE batch_id = @batch_id AND dq_status = 'VALID';
    DELETE #p WHERE rn > 1;
    BEGIN TRAN;
    UPDATE d SET promotion_name = p.promotion_name, promo_type = p.promo_type, discount_pct = p.discount_pct,
                 start_date = p.start_date, end_date = p.end_date, updated_run_id = @run_id, updated_at = SYSUTCDATETIME()
      FROM dwh.dim_promotion d JOIN #p p ON p.promotion_id = d.promotion_id
     WHERE d.promotion_key > 0 AND (d.promotion_name <> p.promotion_name OR d.promo_type <> p.promo_type OR d.discount_pct <> p.discount_pct
                                   OR d.start_date <> p.start_date OR d.end_date <> p.end_date);
    SET @upd = @@ROWCOUNT;
    INSERT dwh.dim_promotion (promotion_id, promotion_name, promo_type, discount_pct, start_date, end_date, created_run_id)
    SELECT p.promotion_id, p.promotion_name, p.promo_type, p.discount_pct, p.start_date, p.end_date, @run_id
      FROM #p p WHERE NOT EXISTS (SELECT 1 FROM dwh.dim_promotion d WHERE d.promotion_id = p.promotion_id);
    SET @ins = @@ROWCOUNT;
    COMMIT;
    SET @n = @ins + @upd;
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n, N'inserted / updated in message';
END
GO

CREATE OR ALTER PROCEDURE dwh.usp_load_dim_store @run_id BIGINT, @batch_id INT, @job BIGINT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @step BIGINT, @n BIGINT, @ins BIGINT, @upd BIGINT, @msg NVARCHAR(500);
    EXEC etl.usp_StartStep @job, 'dim_store (SCD1): insert new, overwrite changed, detect region restatement', @step OUTPUT;
    SELECT store_id, store_name, store_type, city, country, region, TRY_CONVERT(DATE, open_date, 23) AS open_date, manager,
           ROW_NUMBER() OVER (PARTITION BY store_id ORDER BY stg_row_id DESC) AS rn
      INTO #s FROM stg.stores WHERE batch_id = @batch_id AND dq_status = 'VALID';
    DELETE #s WHERE rn > 1;

    -- stores whose region changes: history of every month with sales is restated
    SELECT d.store_key INTO #region_changed
      FROM dwh.dim_store d JOIN #s s ON s.store_id = d.store_id WHERE d.store_key > 0 AND d.region <> s.region;

    BEGIN TRAN;
    UPDATE d SET store_name = s.store_name, store_type = s.store_type, city = s.city, country = s.country, region = s.region,
                 open_date = s.open_date, manager = s.manager, updated_run_id = @run_id, updated_at = SYSUTCDATETIME()
      FROM dwh.dim_store d JOIN #s s ON s.store_id = d.store_id
     WHERE d.store_key > 0 AND (d.store_name <> s.store_name OR d.store_type <> s.store_type OR d.city <> s.city OR d.country <> s.country
                               OR d.region <> s.region OR ISNULL(d.open_date, '19000101') <> ISNULL(s.open_date, '19000101')
                               OR ISNULL(d.manager, N'') <> ISNULL(s.manager, N''));
    SET @upd = @@ROWCOUNT;
    INSERT dwh.dim_store (store_id, store_name, store_type, city, country, region, open_date, manager, created_run_id)
    SELECT s.store_id, s.store_name, s.store_type, s.city, s.country, s.region, s.open_date, s.manager, @run_id
      FROM #s s WHERE NOT EXISTS (SELECT 1 FROM dwh.dim_store d WHERE d.store_id = s.store_id);
    SET @ins = @@ROWCOUNT;

    -- SCD1 RESTATEMENT -> touched months (aggregate keeps region as an attribute)
    INSERT etl.TouchedPeriod (run_id, batch_id, month_start, touch_reason, detail)
    SELECT @run_id, @batch_id, dd.month_start_date, 'SCD1_RESTATEMENT', CONCAT(N'region change of ', COUNT(DISTINCT f.store_key), N' store(s)')
      FROM dwh.fact_sales f
      JOIN #region_changed rc ON rc.store_key = f.store_key
      JOIN dwh.dim_date dd ON dd.date_key = f.order_date_key
     GROUP BY dd.month_start_date;
    SET @n = @@ROWCOUNT;
    COMMIT;
    SET @msg = CONCAT(N'inserted=', @ins, N'; updated=', @upd, N'; restated months=', @n);
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @upd, @msg;
END
GO
