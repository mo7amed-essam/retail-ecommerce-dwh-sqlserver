/* =====================================================================
   04_data_quality / 07_usp_dq_reconcile.sql
   JOB 7 - RECONCILE   results land in dq.ReconciliationResult
   Layers:  SOURCE (manifest) -> STAGING -> DQ -> DWH facts -> AGG / SNAPSHOT
   is_blocking = 1  : our own pipeline must balance, otherwise the run FAILS
   is_blocking = 0  : the SOURCE sent something different from what it declared
                      (duplicates, malformed numbers) - reported, not our fault
   ===================================================================== */
USE RetailDWH;
GO
CREATE OR ALTER PROCEDURE dq.usp_AddRecon
    @run_id BIGINT, @batch_id INT, @code VARCHAR(40), @name NVARCHAR(200), @from VARCHAR(20), @to VARCHAR(20),
    @entity VARCHAR(30), @src DECIMAL(24,4), @tgt DECIMAL(24,4), @tol DECIMAL(18,4), @blocking BIT, @warn_only BIT = 0
AS
BEGIN
    SET NOCOUNT ON;
    INSERT dq.ReconciliationResult (run_id, batch_id, check_code, check_name, layer_from, layer_to, entity, source_value, target_value, tolerance, recon_status, is_blocking)
    VALUES (@run_id, @batch_id, @code, @name, @from, @to, @entity, @src, @tgt, @tol,
            CASE WHEN ABS(ISNULL(@tgt, 0) - ISNULL(@src, 0)) <= @tol THEN 'PASS' WHEN @warn_only = 1 THEN 'WARN' ELSE 'FAIL' END,
            @blocking);
END
GO

CREATE OR ALTER PROCEDURE dq.usp_job_reconcile
    @run_id BIGINT, @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @job BIGINT, @step BIGINT, @n BIGINT = 0, @fails INT, @msg NVARCHAR(2000);
    DECLARE @src DECIMAL(24,4), @tgt DECIMAL(24,4), @e VARCHAR(30);
    DECLARE @from_month DATE, @to_month DATE;

    EXEC etl.usp_StartJob @run_id, 'RECONCILE', @job OUTPUT;
    BEGIN TRY
        DELETE dq.ReconciliationResult WHERE run_id = @run_id;

        /* ------------------------------------------------ per entity counts */
        EXEC etl.usp_StartStep @job, 'Source -> staging -> DQ -> quarantine balances', @step OUTPUT;
        CREATE TABLE #es (entity VARCHAR(30) PRIMARY KEY, total INT, file_rows INT, valid_rows INT, rejected_rows INT, rejected_new INT);
        INSERT #es
        SELECT 'stores' AS entity, COUNT(*) AS total,
               SUM(CASE WHEN is_retry = 0 THEN 1 ELSE 0 END) AS file_rows,
               SUM(CASE WHEN dq_status = 'VALID' THEN 1 ELSE 0 END) AS valid_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' THEN 1 ELSE 0 END) AS rejected_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' AND is_retry = 0 THEN 1 ELSE 0 END) AS rejected_new
          FROM stg.stores WHERE batch_id = @batch_id
        UNION ALL
        SELECT 'products' AS entity, COUNT(*) AS total,
               SUM(CASE WHEN is_retry = 0 THEN 1 ELSE 0 END) AS file_rows,
               SUM(CASE WHEN dq_status = 'VALID' THEN 1 ELSE 0 END) AS valid_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' THEN 1 ELSE 0 END) AS rejected_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' AND is_retry = 0 THEN 1 ELSE 0 END) AS rejected_new
          FROM stg.products WHERE batch_id = @batch_id
        UNION ALL
        SELECT 'customers' AS entity, COUNT(*) AS total,
               SUM(CASE WHEN is_retry = 0 THEN 1 ELSE 0 END) AS file_rows,
               SUM(CASE WHEN dq_status = 'VALID' THEN 1 ELSE 0 END) AS valid_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' THEN 1 ELSE 0 END) AS rejected_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' AND is_retry = 0 THEN 1 ELSE 0 END) AS rejected_new
          FROM stg.customers WHERE batch_id = @batch_id
        UNION ALL
        SELECT 'promotions' AS entity, COUNT(*) AS total,
               SUM(CASE WHEN is_retry = 0 THEN 1 ELSE 0 END) AS file_rows,
               SUM(CASE WHEN dq_status = 'VALID' THEN 1 ELSE 0 END) AS valid_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' THEN 1 ELSE 0 END) AS rejected_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' AND is_retry = 0 THEN 1 ELSE 0 END) AS rejected_new
          FROM stg.promotions WHERE batch_id = @batch_id
        UNION ALL
        SELECT 'promotion_coverage' AS entity, COUNT(*) AS total,
               SUM(CASE WHEN is_retry = 0 THEN 1 ELSE 0 END) AS file_rows,
               SUM(CASE WHEN dq_status = 'VALID' THEN 1 ELSE 0 END) AS valid_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' THEN 1 ELSE 0 END) AS rejected_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' AND is_retry = 0 THEN 1 ELSE 0 END) AS rejected_new
          FROM stg.promotion_coverage WHERE batch_id = @batch_id
        UNION ALL
        SELECT 'orders' AS entity, COUNT(*) AS total,
               SUM(CASE WHEN is_retry = 0 THEN 1 ELSE 0 END) AS file_rows,
               SUM(CASE WHEN dq_status = 'VALID' THEN 1 ELSE 0 END) AS valid_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' THEN 1 ELSE 0 END) AS rejected_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' AND is_retry = 0 THEN 1 ELSE 0 END) AS rejected_new
          FROM stg.orders WHERE batch_id = @batch_id
        UNION ALL
        SELECT 'order_lines' AS entity, COUNT(*) AS total,
               SUM(CASE WHEN is_retry = 0 THEN 1 ELSE 0 END) AS file_rows,
               SUM(CASE WHEN dq_status = 'VALID' THEN 1 ELSE 0 END) AS valid_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' THEN 1 ELSE 0 END) AS rejected_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' AND is_retry = 0 THEN 1 ELSE 0 END) AS rejected_new
          FROM stg.order_lines WHERE batch_id = @batch_id
        UNION ALL
        SELECT 'order_events' AS entity, COUNT(*) AS total,
               SUM(CASE WHEN is_retry = 0 THEN 1 ELSE 0 END) AS file_rows,
               SUM(CASE WHEN dq_status = 'VALID' THEN 1 ELSE 0 END) AS valid_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' THEN 1 ELSE 0 END) AS rejected_rows,
               SUM(CASE WHEN dq_status = 'REJECTED' AND is_retry = 0 THEN 1 ELSE 0 END) AS rejected_new
          FROM stg.order_events WHERE batch_id = @batch_id;

        INSERT dq.ReconciliationResult (run_id, batch_id, check_code, check_name, layer_from, layer_to, entity, source_value, target_value, tolerance, recon_status, is_blocking)
        SELECT @run_id, @batch_id, 'SRC_STG_ROWS', N'File row count vs manifest', 'SOURCE', 'STAGING', t.entity, m.expected_rows, t.file_rows, 0,
               CASE WHEN m.expected_rows = t.file_rows THEN 'PASS' ELSE 'FAIL' END, 0
          FROM #es t JOIN etl.FileManifest m ON m.batch_id = @batch_id AND m.file_name = t.entity + '.csv';

        INSERT dq.ReconciliationResult (run_id, batch_id, check_code, check_name, layer_from, layer_to, entity, source_value, target_value, tolerance, recon_status, is_blocking)
        SELECT @run_id, @batch_id, 'STG_DQ_BALANCE', N'Staged rows = VALID + REJECTED', 'STAGING', 'DQ', entity, total, valid_rows + rejected_rows, 0,
               CASE WHEN total = valid_rows + rejected_rows THEN 'PASS' ELSE 'FAIL' END, 1
          FROM #es;

        INSERT dq.ReconciliationResult (run_id, batch_id, check_code, check_name, layer_from, layer_to, entity, source_value, target_value, tolerance, recon_status, is_blocking)
        SELECT @run_id, @batch_id, 'DQ_QUARANTINE_BALANCE', N'Newly rejected rows = rows written to quarantine', 'DQ', 'QUARANTINE', t.entity, t.rejected_new,
               (SELECT COUNT(*) FROM dq.Quarantine q WHERE q.first_run_id = @run_id AND q.entity = t.entity), 0,
               CASE WHEN t.rejected_new = (SELECT COUNT(*) FROM dq.Quarantine q WHERE q.first_run_id = @run_id AND q.entity = t.entity) THEN 'PASS' ELSE 'FAIL' END, 1
          FROM #es t;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED';

        /* ------------------------------------------------ control total */
        EXEC etl.usp_StartStep @job, 'Control total of order_lines vs manifest', @step OUTPUT;
        SELECT @src = expected_control_total FROM etl.FileManifest WHERE batch_id = @batch_id AND file_name = 'order_lines.csv';
        SELECT @tgt = SUM(TRY_CAST(quantity AS INT) * TRY_CAST(unit_price AS DECIMAL(18,2)) - TRY_CAST(discount_amount AS DECIMAL(18,2)))
          FROM stg.order_lines WHERE batch_id = @batch_id AND is_retry = 0;
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'SRC_STG_CONTROL_TOTAL', N'SUM(qty*price-discount) vs manifest control total', 'SOURCE', 'STAGING', 'order_lines', @src, @tgt, 0.01, 0;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED';

        /* ------------------------------------------------ DQ -> DWH */
        EXEC etl.usp_StartStep @job, 'Valid staged rows vs warehouse facts', @step OUTPUT;
        SELECT @src = COUNT(*) FROM stg.order_lines WHERE batch_id = @batch_id AND dq_status = 'VALID';
        SELECT @tgt = COUNT(*) FROM stg.order_lines l JOIN dwh.fact_sales f ON f.order_id = l.order_id AND f.line_no = TRY_CAST(l.line_no AS INT)
         WHERE l.batch_id = @batch_id AND l.dq_status = 'VALID';
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'DQ_FACT_SALES_ROWS', N'VALID order lines all present in fact_sales', 'DQ', 'DWH', 'order_lines', @src, @tgt, 0, 1;

        SELECT @src = SUM(TRY_CAST(l.quantity AS INT) * TRY_CAST(l.unit_price AS DECIMAL(18,2)) - TRY_CAST(l.discount_amount AS DECIMAL(18,2)))
          FROM stg.order_lines l WHERE l.batch_id = @batch_id AND l.dq_status = 'VALID';
        SELECT @tgt = SUM(f.net_amount) FROM stg.order_lines l JOIN dwh.fact_sales f ON f.order_id = l.order_id AND f.line_no = TRY_CAST(l.line_no AS INT)
         WHERE l.batch_id = @batch_id AND l.dq_status = 'VALID';
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'DQ_FACT_SALES_AMOUNT', N'Net amount of VALID lines = fact_sales net_amount', 'DQ', 'DWH', 'order_lines', @src, @tgt, 0.01, 1;

        SELECT @src = COUNT(DISTINCT order_id) FROM stg.orders WHERE batch_id = @batch_id AND dq_status = 'VALID';
        SELECT @tgt = COUNT(DISTINCT a.order_id) FROM stg.orders o JOIN dwh.fact_order_fulfillment_acc a ON a.order_id = o.order_id WHERE o.batch_id = @batch_id AND o.dq_status = 'VALID';
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'DQ_ACC_ORDERS', N'VALID orders all present in the accumulating snapshot', 'DQ', 'DWH', 'orders', @src, @tgt, 0, 1;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED';

        /* ------------------------------------------------ DWH internal */
        EXEC etl.usp_StartStep @job, 'Fact <-> accumulating snapshot <-> aggregate <-> periodic snapshot', @step OUTPUT;
        SELECT @src = COUNT(DISTINCT order_id) FROM dwh.fact_sales;
        SELECT @tgt = COUNT(*) FROM dwh.fact_order_fulfillment_acc WHERE line_count > 0;
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'FACT_ACC_ORDER_COUNT', N'Orders with lines: fact_sales vs accumulating snapshot', 'DWH', 'DWH', 'fact_sales', @src, @tgt, 0, 1;

        SELECT @src = SUM(net_amount) FROM dwh.fact_sales;
        SELECT @tgt = SUM(order_net_amount) FROM dwh.fact_order_fulfillment_acc;
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'FACT_ACC_AMOUNT', N'Net amount: fact_sales vs accumulating snapshot', 'DWH', 'DWH', 'fact_sales', @src, @tgt, 0.01, 1;

        SELECT @from_month = MIN(month_start) FROM etl.TouchedPeriod WHERE run_id = @run_id;
        SELECT @to_month = DATEFROMPARTS(YEAR(period_end), MONTH(period_end), 1) FROM etl.BatchControl WHERE batch_id = @batch_id;
        IF @from_month IS NOT NULL
        BEGIN
            SELECT @src = SUM(f.net_amount) FROM dwh.fact_sales f JOIN dwh.dim_date d ON d.date_key = f.order_date_key
             WHERE d.month_start_date IN (SELECT month_start FROM etl.TouchedPeriod WHERE run_id = @run_id);
            SELECT @tgt = SUM(a.net_amount) FROM dwh.fact_sales_monthly_agg a JOIN dwh.dim_date d ON d.date_key = a.month_start_date_key
             WHERE d.full_date IN (SELECT month_start FROM etl.TouchedPeriod WHERE run_id = @run_id);
            EXEC dq.usp_AddRecon @run_id, @batch_id, 'FACT_AGG_NET', N'Touched months: fact_sales net = aggregate net', 'DWH', 'AGG', 'fact_sales_monthly_agg', @src, @tgt, 0.01, 1;

            SELECT @src = COUNT(*) FROM dwh.fact_sales f JOIN dwh.dim_date d ON d.date_key = f.order_date_key
             WHERE d.month_start_date IN (SELECT month_start FROM etl.TouchedPeriod WHERE run_id = @run_id);
            SELECT @tgt = SUM(a.order_lines) FROM dwh.fact_sales_monthly_agg a JOIN dwh.dim_date d ON d.date_key = a.month_start_date_key
             WHERE d.full_date IN (SELECT month_start FROM etl.TouchedPeriod WHERE run_id = @run_id);
            EXEC dq.usp_AddRecon @run_id, @batch_id, 'FACT_AGG_LINES', N'Touched months: fact_sales rows = aggregate order_lines', 'DWH', 'AGG', 'fact_sales_monthly_agg', @src, @tgt, 0, 1;

            SELECT @src = SUM(f.net_amount) FROM dwh.fact_sales f JOIN dwh.dim_date d ON d.date_key = f.order_date_key
             WHERE f.customer_key > 0 AND d.month_start_date >= @from_month AND d.month_start_date <= @to_month;
            SELECT @tgt = SUM(s.net_sales_in_month) FROM dwh.fact_customer_monthly_snapshot s JOIN dwh.dim_date d ON d.date_key = s.snapshot_month_key
             WHERE d.full_date >= @from_month AND d.full_date <= @to_month;
            EXEC dq.usp_AddRecon @run_id, @batch_id, 'FACT_SNAPSHOT_NET', N'Rebuilt months: fact_sales net (known customers) = snapshot net', 'DWH', 'SNAPSHOT', 'fact_customer_monthly_snapshot', @src, @tgt, 0.01, 1;
        END

        SELECT @src = 0, @tgt = COUNT(*) FROM (SELECT customer_bk FROM dwh.dim_customer WHERE customer_key > 0 GROUP BY customer_bk HAVING SUM(CAST(is_current AS INT)) <> 1) x;
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'DIM_CUSTOMER_ONE_CURRENT', N'Every customer has exactly one current version', 'DWH', 'DWH', 'dim_customer', @src, @tgt, 0, 1;
        SELECT @src = 0, @tgt = COUNT(*) FROM (SELECT product_bk FROM dwh.dim_product WHERE product_key > 0 GROUP BY product_bk HAVING SUM(CAST(is_current AS INT)) <> 1) x;
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'DIM_PRODUCT_ONE_CURRENT', N'Every product has exactly one current version', 'DWH', 'DWH', 'dim_product', @src, @tgt, 0, 1;

        SELECT @src = 0, @tgt = COUNT(*) FROM (
            SELECT valid_from, valid_to, LEAD(valid_from) OVER (PARTITION BY customer_bk ORDER BY valid_from) AS nxt,
                   ROW_NUMBER() OVER (PARTITION BY customer_bk ORDER BY valid_from) AS rn
              FROM dwh.dim_customer WHERE customer_key > 0) t
         WHERE (nxt IS NOT NULL AND valid_to <> nxt) OR (nxt IS NULL AND valid_to <> '99991231') OR (rn = 1 AND valid_from <> '19000101');
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'DIM_CUSTOMER_TIMELINE', N'SCD2 customer versions are contiguous (no gaps / overlaps)', 'DWH', 'DWH', 'dim_customer', @src, @tgt, 0, 1;
        SELECT @src = 0, @tgt = COUNT(*) FROM (
            SELECT valid_from, valid_to, LEAD(valid_from) OVER (PARTITION BY product_bk ORDER BY valid_from) AS nxt,
                   ROW_NUMBER() OVER (PARTITION BY product_bk ORDER BY valid_from) AS rn
              FROM dwh.dim_product WHERE product_key > 0) t
         WHERE (nxt IS NOT NULL AND valid_to <> nxt) OR (nxt IS NULL AND valid_to <> '99991231') OR (rn = 1 AND valid_from <> '19000101');
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'DIM_PRODUCT_TIMELINE', N'SCD2 product versions are contiguous (no gaps / overlaps)', 'DWH', 'DWH', 'dim_product', @src, @tgt, 0, 1;

        /* facts must point to the version that was valid on the order date (late versions re-key facts) */
        SELECT @src = 0, @tgt = COUNT(*) FROM dwh.fact_sales f
          JOIN dwh.dim_customer c ON c.customer_key = f.customer_key AND c.customer_key > 0
          JOIN dwh.dim_date d ON d.date_key = f.order_date_key
         WHERE d.full_date < c.valid_from OR d.full_date >= c.valid_to;
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'FACT_POINT_IN_TIME_CUSTOMER', N'fact_sales points to the customer version valid on the order date', 'DWH', 'DWH', 'fact_sales', @src, @tgt, 0, 1;
        SELECT @src = 0, @tgt = COUNT(*) FROM dwh.fact_sales f
          JOIN dwh.dim_product p ON p.product_key = f.product_key AND p.product_key > 0
          JOIN dwh.dim_date d ON d.date_key = f.order_date_key
         WHERE d.full_date < p.valid_from OR d.full_date >= p.valid_to;
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'FACT_POINT_IN_TIME_PRODUCT', N'fact_sales points to the product version valid on the order date', 'DWH', 'DWH', 'fact_sales', @src, @tgt, 0, 1;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED';

        /* ------------------------------------------------ informational */
        EXEC etl.usp_StartStep @job, 'Late-arriving dimension monitors', @step OUTPUT;
        SELECT @src = 0, @tgt = COUNT(*) FROM dwh.dim_customer WHERE is_inferred = 1;
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'INFERRED_CUSTOMERS_OPEN', N'Inferred customers still waiting for their real record', 'DWH', 'DWH', 'dim_customer', @src, @tgt, 0, 0, 1;
        SELECT @src = 0, @tgt = COUNT(*) FROM dwh.dim_product WHERE is_inferred = 1;
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'INFERRED_PRODUCTS_OPEN', N'Inferred products still waiting for their real record', 'DWH', 'DWH', 'dim_product', @src, @tgt, 0, 0, 1;
        SELECT @src = 0, @tgt = COUNT(*) FROM dwh.fact_sales WHERE customer_key = -1 OR product_key = -1;
        EXEC dq.usp_AddRecon @run_id, @batch_id, 'FACT_UNKNOWN_KEYS', N'Facts pointing to the Unknown member', 'DWH', 'DWH', 'fact_sales', @src, @tgt, 0, 0, 1;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED';

        SELECT @fails = COUNT(*) FROM dq.ReconciliationResult WHERE run_id = @run_id AND recon_status = 'FAIL' AND is_blocking = 1;
        SELECT @n = COUNT(*) FROM dq.ReconciliationResult WHERE run_id = @run_id;
        IF @fails > 0
        BEGIN
            SELECT @msg = STRING_AGG(CAST(check_code + N' (' + ISNULL(entity, N'') + N')' AS NVARCHAR(MAX)), N', ')
              FROM dq.ReconciliationResult WHERE run_id = @run_id AND recon_status = 'FAIL' AND is_blocking = 1;
            SET @msg = N'Blocking reconciliation failures: ' + @msg;
            THROW 50030, @msg, 1;
        END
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
