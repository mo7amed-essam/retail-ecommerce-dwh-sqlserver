/* =====================================================================
   05_dwh_load / 04_usp_job_load_facts.sql
   JOB 6 - LOAD_FACTS
     1. infer missing customers / products (late-arriving dimension)
     2. order headers  -> fact_order_fulfillment_acc (ACCUMULATING SNAPSHOT, created at order time)
     3. order lines    -> fact_sales (TRANSACTIONAL; idempotent MERGE with row hash;
                          point-in-time dimension lookups; late-arriving facts flagged)
     4. order events   -> accumulating snapshot milestones (role-playing date keys + lags)
     5. refresh order totals on the accumulating snapshot
     6. promotion coverage -> fact_promotion_coverage (FACTLESS)
   Every inserted / updated month is registered in etl.TouchedPeriod.
   ===================================================================== */
USE RetailDWH;
GO
CREATE OR ALTER PROCEDURE dwh.usp_job_load_facts
    @run_id BIGINT, @batch_id INT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @job BIGINT, @step BIGINT, @n BIGINT, @msg NVARCHAR(500), @period_start DATE;
    DECLARE @fact_ins BIGINT = 0, @fact_upd BIGINT = 0, @c_inf BIGINT = 0, @p_inf BIGINT = 0;
    SELECT @period_start = period_start FROM etl.BatchControl WHERE batch_id = @batch_id;

    EXEC etl.usp_StartJob @run_id, 'LOAD_FACTS', @job OUTPUT;
    BEGIN TRY
        /* ---- 1. inferred members ----------------------------------------- */
        EXEC etl.usp_StartStep @job, 'Late-arriving dimensions: create INFERRED customers and products', @step OUTPUT;
        BEGIN TRAN;
        INSERT dwh.dim_customer (customer_bk, first_name, last_name, city, country, segment, loyalty_tier, valid_from, valid_to, is_current,
                                 src_effective_date, scd2_hash, is_inferred, inferred_batch_id, created_run_id)
        SELECT DISTINCT o.customer_id, N'Unknown (inferred)', N'Unknown', N'Unknown', N'Unknown', N'Unknown', N'Unknown',
               '19000101', '99991231', 1, NULL, HASHBYTES('SHA2_256', N'inferred'), 1, @batch_id, @run_id
          FROM stg.orders o
         WHERE o.batch_id = @batch_id AND o.dq_status = 'VALID' AND o.customer_id IS NOT NULL
           AND NOT EXISTS (SELECT 1 FROM dwh.dim_customer d WHERE d.customer_bk = o.customer_id);
        SET @c_inf = @@ROWCOUNT;
        INSERT dwh.dim_product (product_bk, sku, product_name, unit_cost, list_price, status, category, subcategory, brand, valid_from, valid_to,
                                is_current, src_effective_date, scd2_hash, is_inferred, inferred_batch_id, created_run_id)
        SELECT DISTINCT l.product_id, CONCAT(N'INFERRED-', l.product_id), N'Unknown (inferred)', NULL, NULL, 'Unknown', N'Unknown', N'Unknown', N'Unknown',
               '19000101', '99991231', 1, NULL, HASHBYTES('SHA2_256', N'inferred'), 1, @batch_id, @run_id
          FROM stg.order_lines l
         WHERE l.batch_id = @batch_id AND l.dq_status = 'VALID'
           AND NOT EXISTS (SELECT 1 FROM dwh.dim_product d WHERE d.product_bk = l.product_id);
        SET @p_inf = @@ROWCOUNT;
        COMMIT;
        SET @msg = CONCAT(N'inferred customers=', @c_inf, N'; inferred products=', @p_inf);
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n, @msg;

        /* ---- 2. order headers -> accumulating snapshot ---------------------- */
        EXEC etl.usp_StartStep @job, 'fact_order_fulfillment_acc: create rows for new orders', @step OUTPUT;
        SELECT o.order_id, TRY_CONVERT(DATE, o.order_date, 23) AS order_date, o.customer_id, o.store_id, o.channel, o.payment_method, o.promotion_id,
               ROW_NUMBER() OVER (PARTITION BY o.order_id ORDER BY o.stg_row_id DESC) AS rn
          INTO #hdr FROM stg.orders o
         WHERE o.batch_id = @batch_id AND o.dq_status = 'VALID' AND NOT EXISTS (SELECT 1 FROM dwh.fact_order_fulfillment_acc a WHERE a.order_id = o.order_id);
        DELETE #hdr WHERE rn > 1;
        BEGIN TRAN;
        INSERT dwh.fact_order_fulfillment_acc (order_id, customer_key, store_key, channel_key, payment_method_key, promotion_key, order_date_key,
                                               placed_ts, is_late_arriving, arrival_batch_id, created_run_id)
        SELECT h.order_id,
               CASE WHEN h.customer_id IS NULL THEN -2 ELSE ISNULL(c.customer_key, -1) END,
               ISNULL(st.store_key, -1), ISNULL(ch.channel_key, -1), ISNULL(pm.payment_method_key, -1),
               CASE WHEN h.promotion_id IS NULL THEN 0 ELSE ISNULL(pr.promotion_key, -1) END,
               YEAR(h.order_date) * 10000 + MONTH(h.order_date) * 100 + DAY(h.order_date),
               CAST(h.order_date AS DATETIME2(0)),
               CASE WHEN h.order_date < @period_start THEN 1 ELSE 0 END, @batch_id, @run_id
          FROM #hdr h
          LEFT JOIN dwh.dim_customer c ON c.customer_bk = h.customer_id AND h.order_date >= c.valid_from AND h.order_date < c.valid_to AND c.customer_key > 0
          LEFT JOIN dwh.dim_store st ON st.store_id = h.store_id
          LEFT JOIN dwh.dim_channel ch ON ch.channel_code = h.channel
          LEFT JOIN dwh.dim_payment_method pm ON pm.payment_code = h.payment_method
          LEFT JOIN dwh.dim_promotion pr ON pr.promotion_id = h.promotion_id;
        SET @n = @@ROWCOUNT;
        COMMIT;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n;

        /* ---- 3. order lines -> fact_sales (MERGE) --------------------------- */
        EXEC etl.usp_StartStep @job, 'fact_sales: MERGE valid order lines (insert / correct / skip unchanged)', @step OUTPUT;
        SELECT l.order_id, TRY_CAST(l.line_no AS INT) AS line_no, l.product_id, TRY_CAST(l.quantity AS INT) AS qty,
               TRY_CAST(l.unit_price AS DECIMAL(12,2)) AS price, TRY_CAST(l.discount_amount AS DECIMAL(12,2)) AS disc,
               ROW_NUMBER() OVER (PARTITION BY l.order_id, l.line_no ORDER BY l.stg_row_id DESC) AS rn
          INTO #l0 FROM stg.order_lines l WHERE l.batch_id = @batch_id AND l.dq_status = 'VALID';
        DELETE #l0 WHERE rn > 1;

        SELECT l.order_id, l.line_no, a.order_date_key, a.customer_key, ISNULL(p.product_key, -1) AS product_key, a.store_key, a.channel_key,
               a.payment_method_key, a.promotion_key, l.qty, l.price,
               CAST(l.qty * l.price AS DECIMAL(14,2)) AS gross_amount, l.disc AS discount_amount,
               CAST(l.qty * l.price - l.disc AS DECIMAL(14,2)) AS net_amount,
               ISNULL(p.unit_cost, 0) AS unit_cost,
               CAST(l.qty * ISNULL(p.unit_cost, 0) AS DECIMAL(14,2)) AS cost_amount,
               CAST(l.qty * l.price - l.disc - l.qty * ISNULL(p.unit_cost, 0) AS DECIMAL(14,2)) AS margin_amount,
               CASE WHEN dd.full_date < @period_start THEN 1 ELSE 0 END AS is_late,
               HASHBYTES('SHA2_256', CONCAT(l.product_id, N'|', l.qty, N'|', l.price, N'|', l.disc)) AS row_hash
          INTO #src
          FROM #l0 l
          JOIN dwh.fact_order_fulfillment_acc a ON a.order_id = l.order_id
          JOIN dwh.dim_date dd ON dd.date_key = a.order_date_key
          LEFT JOIN dwh.dim_product p ON p.product_bk = l.product_id AND dd.full_date >= p.valid_from AND dd.full_date < p.valid_to AND p.product_key > 0;

        CREATE TABLE #mo (act NVARCHAR(10), order_date_key INT, is_late BIT);
        BEGIN TRAN;
        MERGE dwh.fact_sales AS t
        USING #src AS s ON t.order_id = s.order_id AND t.line_no = s.line_no
        WHEN MATCHED AND t.row_hash <> s.row_hash THEN
            UPDATE SET t.product_key = s.product_key, t.quantity = s.qty, t.unit_price = s.price, t.gross_amount = s.gross_amount,
                       t.discount_amount = s.discount_amount, t.net_amount = s.net_amount, t.unit_cost = s.unit_cost,
                       t.cost_amount = s.cost_amount, t.margin_amount = s.margin_amount, t.row_hash = s.row_hash,
                       t.last_batch_id = @batch_id, t.updated_run_id = @run_id, t.updated_at = SYSUTCDATETIME()
        WHEN NOT MATCHED BY TARGET THEN
            INSERT (order_id, line_no, order_date_key, customer_key, product_key, store_key, channel_key, payment_method_key, promotion_key,
                    quantity, unit_price, gross_amount, discount_amount, net_amount, unit_cost, cost_amount, margin_amount,
                    is_late_arriving, arrival_batch_id, last_batch_id, row_hash, created_run_id)
            VALUES (s.order_id, s.line_no, s.order_date_key, s.customer_key, s.product_key, s.store_key, s.channel_key, s.payment_method_key,
                    s.promotion_key, s.qty, s.price, s.gross_amount, s.discount_amount, s.net_amount, s.unit_cost, s.cost_amount, s.margin_amount,
                    s.is_late, @batch_id, @batch_id, s.row_hash, @run_id)
        OUTPUT $action, inserted.order_date_key, inserted.is_late_arriving INTO #mo (act, order_date_key, is_late);

        SELECT @fact_ins = SUM(CASE WHEN act = 'INSERT' THEN 1 ELSE 0 END), @fact_upd = SUM(CASE WHEN act = 'UPDATE' THEN 1 ELSE 0 END) FROM #mo;
        -- touched months: new data / late-arriving facts / corrections
        INSERT etl.TouchedPeriod (run_id, batch_id, month_start, touch_reason, detail)
        SELECT @run_id, @batch_id, dd.month_start_date,
               CASE WHEN m.act = 'UPDATE' THEN 'FACT_CORRECTION' WHEN m.is_late = 1 THEN 'LATE_FACT' ELSE 'NEW_DATA' END,
               CONCAT(COUNT(*), N' fact rows')
          FROM #mo m JOIN dwh.dim_date dd ON dd.date_key = m.order_date_key
         GROUP BY dd.month_start_date, CASE WHEN m.act = 'UPDATE' THEN 'FACT_CORRECTION' WHEN m.is_late = 1 THEN 'LATE_FACT' ELSE 'NEW_DATA' END;
        COMMIT;
        SET @msg = CONCAT(N'inserted=', ISNULL(@fact_ins, 0), N'; corrected=', ISNULL(@fact_upd, 0));
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n, @msg;

        /* ---- 4. events -> accumulating snapshot ----------------------------- */
        EXEC etl.usp_StartStep @job, 'fact_order_fulfillment_acc: apply milestone events (role-playing dates, lags)', @step OUTPUT;
        SELECT order_id, event_type, TRY_CONVERT(DATETIME2(0), event_ts, 120) AS ts,
               ROW_NUMBER() OVER (PARTITION BY order_id, event_type ORDER BY TRY_CONVERT(DATETIME2(0), event_ts, 120) DESC, stg_row_id DESC) AS rn
          INTO #ev FROM stg.order_events WHERE batch_id = @batch_id AND dq_status = 'VALID';
        SELECT order_id,
               MAX(CASE WHEN event_type = 'PLACED' THEN ts END)    AS placed,   MAX(CASE WHEN event_type = 'PAID' THEN ts END)      AS paid,
               MAX(CASE WHEN event_type = 'SHIPPED' THEN ts END)   AS shipped,  MAX(CASE WHEN event_type = 'DELIVERED' THEN ts END) AS delivered,
               MAX(CASE WHEN event_type = 'RETURNED' THEN ts END)  AS returned, MAX(CASE WHEN event_type = 'CANCELLED' THEN ts END) AS cancelled
          INTO #evp FROM #ev WHERE rn = 1 GROUP BY order_id;
        BEGIN TRAN;
        UPDATE a SET placed_ts = ISNULL(e.placed, a.placed_ts), paid_ts = ISNULL(e.paid, a.paid_ts), shipped_ts = ISNULL(e.shipped, a.shipped_ts),
                     delivered_ts = ISNULL(e.delivered, a.delivered_ts), returned_ts = ISNULL(e.returned, a.returned_ts),
                     cancelled_ts = ISNULL(e.cancelled, a.cancelled_ts), last_event_batch_id = @batch_id,
                     updated_run_id = @run_id, updated_at = SYSUTCDATETIME()
          FROM dwh.fact_order_fulfillment_acc a JOIN #evp e ON e.order_id = a.order_id;
        SET @n = @@ROWCOUNT;
        UPDATE a SET
               payment_date_key  = ISNULL(CONVERT(INT, CONVERT(CHAR(8), a.paid_ts, 112)), 99991231),
               ship_date_key     = ISNULL(CONVERT(INT, CONVERT(CHAR(8), a.shipped_ts, 112)), 99991231),
               delivery_date_key = ISNULL(CONVERT(INT, CONVERT(CHAR(8), a.delivered_ts, 112)), 99991231),
               return_date_key   = ISNULL(CONVERT(INT, CONVERT(CHAR(8), a.returned_ts, 112)), 99991231),
               cancel_date_key   = ISNULL(CONVERT(INT, CONVERT(CHAR(8), a.cancelled_ts, 112)), 99991231),
               current_status    = CASE WHEN a.cancelled_ts IS NOT NULL THEN 'Cancelled' WHEN a.returned_ts IS NOT NULL THEN 'Returned'
                                        WHEN a.delivered_ts IS NOT NULL THEN 'Delivered' WHEN a.shipped_ts IS NOT NULL THEN 'Shipped'
                                        WHEN a.paid_ts IS NOT NULL THEN 'Paid' ELSE 'Placed' END,
               hours_order_to_payment  = CAST(DATEDIFF(MINUTE, a.placed_ts, a.paid_ts) / 60.0 AS DECIMAL(10,2)),
               hours_payment_to_ship   = CAST(DATEDIFF(MINUTE, a.paid_ts, a.shipped_ts) / 60.0 AS DECIMAL(10,2)),
               hours_ship_to_delivery  = CAST(DATEDIFF(MINUTE, a.shipped_ts, a.delivered_ts) / 60.0 AS DECIMAL(10,2)),
               hours_order_to_delivery = CAST(DATEDIFF(MINUTE, a.placed_ts, a.delivered_ts) / 60.0 AS DECIMAL(10,2))
          FROM dwh.fact_order_fulfillment_acc a JOIN #evp e ON e.order_id = a.order_id;
        COMMIT;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n;

        /* ---- 5. order totals on the accumulating snapshot -------------------- */
        EXEC etl.usp_StartStep @job, 'fact_order_fulfillment_acc: refresh line_count / order_net_amount', @step OUTPUT;
        BEGIN TRAN;
        UPDATE a SET line_count = x.c, order_net_amount = x.n, updated_run_id = @run_id, updated_at = SYSUTCDATETIME()
          FROM dwh.fact_order_fulfillment_acc a
          JOIN (SELECT f.order_id, COUNT(*) AS c, SUM(f.net_amount) AS n FROM dwh.fact_sales f
                 WHERE f.order_id IN (SELECT order_id FROM #src) GROUP BY f.order_id) x ON x.order_id = a.order_id
         WHERE a.line_count <> x.c OR a.order_net_amount <> x.n;
        SET @n = @@ROWCOUNT;
        COMMIT;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n;

        /* ---- 6. factless promotion coverage ---------------------------------- */
        EXEC etl.usp_StartStep @job, 'fact_promotion_coverage (factless): rebuild coverage of delivered promotions', @step OUTPUT;
        SELECT promotion_id, product_id, store_id, TRY_CONVERT(DATE, coverage_start, 23) AS cs, TRY_CONVERT(DATE, coverage_end, 23) AS ce,
               ROW_NUMBER() OVER (PARTITION BY promotion_id, product_id, store_id ORDER BY stg_row_id DESC) AS rn
          INTO #cov FROM stg.promotion_coverage WHERE batch_id = @batch_id AND dq_status = 'VALID';
        DELETE #cov WHERE rn > 1;
        BEGIN TRAN;
        DELETE f FROM dwh.fact_promotion_coverage f
          JOIN dwh.dim_product p ON p.product_key = f.product_key
          JOIN dwh.dim_store s ON s.store_key = f.store_key
          JOIN dwh.dim_promotion pr ON pr.promotion_key = f.promotion_key
          JOIN #cov c ON c.product_id = p.product_bk AND c.store_id = s.store_id AND c.promotion_id = pr.promotion_id;
        INSERT dwh.fact_promotion_coverage (date_key, product_key, store_key, promotion_key, created_run_id)
        SELECT dd.date_key, p.product_key, s.store_key, pr.promotion_key, @run_id
          FROM #cov c
          JOIN dwh.dim_date dd ON dd.full_date BETWEEN c.cs AND c.ce AND dd.is_placeholder = 0
          JOIN dwh.dim_store s ON s.store_id = c.store_id
          JOIN dwh.dim_promotion pr ON pr.promotion_id = c.promotion_id
          JOIN dwh.dim_product p ON p.product_bk = c.product_id AND dd.full_date >= p.valid_from AND dd.full_date < p.valid_to;
        SET @n = @@ROWCOUNT;
        COMMIT;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n;

        UPDATE etl.PipelineRunLog SET fact_rows_inserted = ISNULL(@fact_ins, 0), fact_rows_updated = ISNULL(@fact_upd, 0) WHERE run_id = @run_id;
        SELECT @n = COUNT(*) FROM #src;
        EXEC etl.usp_EndJob @job, 'SUCCEEDED', @rows_in = @n, @rows_out = @fact_ins;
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
