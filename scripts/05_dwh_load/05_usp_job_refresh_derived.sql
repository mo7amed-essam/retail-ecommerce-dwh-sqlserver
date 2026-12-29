/* =====================================================================
   05_dwh_load / 05_usp_job_refresh_derived.sql
   JOB 6b - REFRESH_DERIVED : aggregate + periodic snapshot for TOUCHED MONTHS

   etl.TouchedPeriod is filled by the earlier jobs:
     NEW_DATA          months that received new facts in this batch
     LATE_FACT         facts whose order month is older than the batch period
     FACT_CORRECTION   re-sent lines that changed
     SCD1_RESTATEMENT  a store region changed (aggregate stores region)
     SCD2_REKEY / SCD2_LATE_VERSION / INFERRED_RESOLVED  dimension history moved

   AGGREGATE (fact_sales_monthly_agg)      additive  -> delete + re-insert ONLY the touched months
   PERIODIC SNAPSHOT (customer x month)    carries running balances (lifetime_*) -> a touched month
                                           changes every LATER month too, so months
                                           >= MIN(touched month) are rebuilt up to the batch end.
   Both are idempotent: running the step again produces the same rows.
   ===================================================================== */
USE RetailDWH;
GO
CREATE OR ALTER PROCEDURE dwh.usp_job_refresh_derived
    @run_id BIGINT, @batch_id INT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @job BIGINT, @step BIGINT, @n BIGINT, @msg NVARCHAR(500), @from DATE, @to DATE, @months INT;
    EXEC etl.usp_StartJob @run_id, 'REFRESH_DERIVED', @job OUTPUT;
    BEGIN TRY
        /* a re-run must not lose months that an earlier FAILED run of this batch had already registered */
        EXEC etl.usp_StartStep @job, 'Adopt touched months left behind by failed runs of this batch', @step OUTPUT;
        UPDATE etl.TouchedPeriod SET run_id = @run_id
         WHERE batch_id = @batch_id AND run_id <> @run_id AND agg_refreshed_run_id IS NULL;
        SET @n = @@ROWCOUNT;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n;

        SELECT DISTINCT month_start INTO #m FROM etl.TouchedPeriod WHERE run_id = @run_id;
        SELECT @months = COUNT(*), @from = MIN(month_start) FROM #m;
        SELECT @to = DATEFROMPARTS(YEAR(period_end), MONTH(period_end), 1) FROM etl.BatchControl WHERE batch_id = @batch_id;

        /* ---- aggregate ------------------------------------------------------ */
        EXEC etl.usp_StartStep @job, 'fact_sales_monthly_agg: rebuild touched months', @step OUTPUT;
        IF @months > 0
        BEGIN
            BEGIN TRAN;
            DELETE a FROM dwh.fact_sales_monthly_agg a
              JOIN dwh.dim_date d ON d.date_key = a.month_start_date_key JOIN #m m ON m.month_start = d.full_date;
            INSERT dwh.fact_sales_monthly_agg (month_start_date_key, category, region, channel_key, order_lines, units, gross_amount,
                                               discount_amount, net_amount, cost_amount, margin_amount, refreshed_run_id)
            SELECT dd.month_start_key, p.category, st.region, f.channel_key, COUNT(*), SUM(f.quantity), SUM(f.gross_amount),
                   SUM(f.discount_amount), SUM(f.net_amount), SUM(f.cost_amount), SUM(f.margin_amount), @run_id
              FROM dwh.fact_sales f
              JOIN dwh.dim_date dd ON dd.date_key = f.order_date_key
              JOIN #m m ON m.month_start = dd.month_start_date
              JOIN dwh.dim_product p ON p.product_key = f.product_key
              JOIN dwh.dim_store st ON st.store_key = f.store_key
             GROUP BY dd.month_start_key, p.category, st.region, f.channel_key;
            SET @n = @@ROWCOUNT;
            UPDATE etl.TouchedPeriod SET agg_refreshed_run_id = @run_id WHERE run_id = @run_id;
            COMMIT;
        END
        ELSE SET @n = 0;
        SET @msg = CONCAT(@months, N' month(s) rebuilt');
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n, @msg;

        /* ---- periodic snapshot ----------------------------------------------- */
        EXEC etl.usp_StartStep @job, 'fact_customer_monthly_snapshot: rebuild from first touched month', @step OUTPUT;
        IF @months > 0
        BEGIN
            SELECT c.customer_bk, dd.month_start_date AS m, COUNT(DISTINCT f.order_id) AS orders, SUM(f.quantity) AS units,
                   SUM(f.net_amount) AS net, SUM(f.margin_amount) AS margin
              INTO #cms
              FROM dwh.fact_sales f
              JOIN dwh.dim_customer c ON c.customer_key = f.customer_key
              JOIN dwh.dim_date dd ON dd.date_key = f.order_date_key
             WHERE c.customer_key > 0
             GROUP BY c.customer_bk, dd.month_start_date;
            SELECT customer_bk, MIN(m) AS first_m INTO #first FROM #cms GROUP BY customer_bk;
            SELECT DISTINCT month_start_date AS m, month_end_date AS me INTO #months
              FROM dwh.dim_date WHERE is_placeholder = 0 AND month_start_date <= @to
               AND month_start_date >= (SELECT MIN(first_m) FROM #first);
            SELECT f.customer_bk, mo.m, mo.me, ISNULL(s.orders, 0) AS orders, ISNULL(s.units, 0) AS units,
                   ISNULL(s.net, 0) AS net, ISNULL(s.margin, 0) AS margin
              INTO #grid
              FROM #first f JOIN #months mo ON mo.m >= f.first_m
              LEFT JOIN #cms s ON s.customer_bk = f.customer_bk AND s.m = mo.m;

            BEGIN TRAN;
            DELETE s FROM dwh.fact_customer_monthly_snapshot s JOIN dwh.dim_date d ON d.date_key = s.snapshot_month_key WHERE d.full_date >= @from;
            ;WITH w AS (
                SELECT g.*,
                       SUM(g.orders) OVER (PARTITION BY g.customer_bk ORDER BY g.m ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS life_orders,
                       SUM(g.net)    OVER (PARTITION BY g.customer_bk ORDER BY g.m ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS life_net,
                       MAX(CASE WHEN g.orders > 0 THEN g.m END) OVER (PARTITION BY g.customer_bk ORDER BY g.m ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS last_m
                  FROM #grid g)
            INSERT dwh.fact_customer_monthly_snapshot (snapshot_month_key, customer_key, orders_in_month, units_in_month, net_sales_in_month,
                   margin_in_month, lifetime_orders, lifetime_net_sales, months_since_last_order, is_active_in_month, lifecycle_status, built_run_id)
            SELECT YEAR(w.m) * 10000 + MONTH(w.m) * 100 + 1, d.customer_key, w.orders, w.units, w.net, w.margin, w.life_orders, w.life_net,
                   DATEDIFF(MONTH, w.last_m, w.m), CASE WHEN w.orders > 0 THEN 1 ELSE 0 END,
                   CASE WHEN w.orders > 0 AND w.life_orders = w.orders THEN 'New'
                        WHEN w.orders > 0 THEN 'Active'
                        WHEN DATEDIFF(MONTH, w.last_m, w.m) BETWEEN 1 AND 2 THEN 'At Risk' ELSE 'Lapsed' END,
                   @run_id
              FROM w
              JOIN dwh.dim_customer d ON d.customer_bk = w.customer_bk AND w.me >= d.valid_from AND w.me < d.valid_to
             WHERE w.m >= @from;
            SET @n = @@ROWCOUNT;
            UPDATE etl.TouchedPeriod SET snap_refreshed_run_id = @run_id WHERE run_id = @run_id;
            COMMIT;
        END
        ELSE SET @n = 0;
        SET @msg = CONCAT(N'months ', CONVERT(CHAR(7), @from, 126), N' .. ', CONVERT(CHAR(7), @to, 126));
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n, @msg;

        EXEC etl.usp_EndJob @job, 'SUCCEEDED', @rows_out = @n;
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
