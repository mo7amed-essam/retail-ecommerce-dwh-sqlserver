/* =====================================================================
   04_data_quality / 04_usp_dq_retry_intake.sql
   JOB 3 - DQ_RETRY_INTAKE   (the RETRY mechanism)

   Decision (see docs/05_quarantine_and_retry.md):
     * The quarantine payload is IMMUTABLE evidence - we never "fix data in place".
     * DEPENDENCY rejects (parent not there yet: orphan line, unknown store...)
       are retried AUTOMATICALLY by replaying the ORIGINAL payload through the
       same DQ gate in every later run, up to max_retry_attempts batches.
       No re-send from the source is needed: the row was fine, the world was late.
     * SOURCE_DEFECT rejects are NEVER retried: re-running the same bad value
       can only fail again. They wait for a corrected row in a later CSV
       (matched by src_rec_id -> RESOLVED_BY_RESEND) or a manual DISCARD.
   Retry rows enter staging with is_retry = 1 and quarantine_id set; they are
   judged by exactly the same rules as fresh rows.
   ===================================================================== */
USE RetailDWH;
GO
CREATE OR ALTER PROCEDURE dq.usp_job_retry_intake
    @run_id BIGINT, @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @job BIGINT, @step BIGINT, @n BIGINT = 0, @total BIGINT = 0, @msg NVARCHAR(1000);
    EXEC etl.usp_StartJob @run_id, 'DQ_RETRY_INTAKE', @job OUTPUT;
    BEGIN TRY
        /* housekeeping for a re-run of this batch: evidence written by an earlier FAILED run is void */
        EXEC etl.usp_StartStep @job, 'Void quarantine rows of earlier failed runs of this batch', @step OUTPUT;
        UPDATE dq.Quarantine
           SET status = 'VOIDED_BY_RERUN', closed_at = SYSUTCDATETIME(), closed_by_run_id = @run_id, closed_by = 'SYSTEM',
               resolution_note = N'Batch was re-run; rows will be re-evaluated from the CSV files'
         WHERE source_batch_id = @batch_id AND status = 'OPEN' AND first_run_id <> @run_id;
        SET @n = @@ROWCOUNT;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n;

        EXEC etl.usp_StartStep @job, 'Replay open DEPENDENCY quarantine rows into staging', @step OUTPUT;
        BEGIN TRAN;
        INSERT stg.stores (store_id, store_name, store_type, city, country, region, open_date, manager, src_rec_id, batch_id, source_file, file_row_seq, business_key, row_hash, is_retry, quarantine_id)
        SELECT j.store_id, j.store_name, j.store_type, j.city, j.country, j.region, j.open_date, j.manager, j.src_rec_id, @batch_id, N'QUARANTINE_RETRY', NULL, q.business_key, q.row_hash, 1, q.quarantine_id
          FROM dq.Quarantine q
          CROSS APPLY OPENJSON(q.payload) WITH (
                  store_id NVARCHAR(400) '$.store_id',
                  store_name NVARCHAR(400) '$.store_name',
                  store_type NVARCHAR(400) '$.store_type',
                  city NVARCHAR(400) '$.city',
                  country NVARCHAR(400) '$.country',
                  region NVARCHAR(400) '$.region',
                  open_date NVARCHAR(400) '$.open_date',
                  manager NVARCHAR(400) '$.manager',
                  src_rec_id NVARCHAR(400) '$.src_rec_id') j
         WHERE q.entity = 'stores' AND q.status = 'OPEN' AND q.error_class = 'DEPENDENCY'
           AND q.retry_attempts < q.max_attempts AND q.source_batch_id < @batch_id;
        SET @n = @@ROWCOUNT; SET @total += @n;
        SET @msg = N'stores: ' + CAST(@n AS NVARCHAR(20)) + N' rows re-injected';

        INSERT stg.products (product_id, sku, product_name, category, subcategory, brand, unit_cost, list_price, status, effective_date, src_rec_id, batch_id, source_file, file_row_seq, business_key, row_hash, is_retry, quarantine_id)
        SELECT j.product_id, j.sku, j.product_name, j.category, j.subcategory, j.brand, j.unit_cost, j.list_price, j.status, j.effective_date, j.src_rec_id, @batch_id, N'QUARANTINE_RETRY', NULL, q.business_key, q.row_hash, 1, q.quarantine_id
          FROM dq.Quarantine q
          CROSS APPLY OPENJSON(q.payload) WITH (
                  product_id NVARCHAR(400) '$.product_id',
                  sku NVARCHAR(400) '$.sku',
                  product_name NVARCHAR(400) '$.product_name',
                  category NVARCHAR(400) '$.category',
                  subcategory NVARCHAR(400) '$.subcategory',
                  brand NVARCHAR(400) '$.brand',
                  unit_cost NVARCHAR(400) '$.unit_cost',
                  list_price NVARCHAR(400) '$.list_price',
                  status NVARCHAR(400) '$.status',
                  effective_date NVARCHAR(400) '$.effective_date',
                  src_rec_id NVARCHAR(400) '$.src_rec_id') j
         WHERE q.entity = 'products' AND q.status = 'OPEN' AND q.error_class = 'DEPENDENCY'
           AND q.retry_attempts < q.max_attempts AND q.source_batch_id < @batch_id;
        SET @n = @@ROWCOUNT; SET @total += @n;
        SET @msg = N'products: ' + CAST(@n AS NVARCHAR(20)) + N' rows re-injected';

        INSERT stg.customers (customer_id, first_name, last_name, email, phone, gender, birth_date, signup_date, city, country, segment, loyalty_tier, effective_date, src_rec_id, batch_id, source_file, file_row_seq, business_key, row_hash, is_retry, quarantine_id)
        SELECT j.customer_id, j.first_name, j.last_name, j.email, j.phone, j.gender, j.birth_date, j.signup_date, j.city, j.country, j.segment, j.loyalty_tier, j.effective_date, j.src_rec_id, @batch_id, N'QUARANTINE_RETRY', NULL, q.business_key, q.row_hash, 1, q.quarantine_id
          FROM dq.Quarantine q
          CROSS APPLY OPENJSON(q.payload) WITH (
                  customer_id NVARCHAR(400) '$.customer_id',
                  first_name NVARCHAR(400) '$.first_name',
                  last_name NVARCHAR(400) '$.last_name',
                  email NVARCHAR(400) '$.email',
                  phone NVARCHAR(400) '$.phone',
                  gender NVARCHAR(400) '$.gender',
                  birth_date NVARCHAR(400) '$.birth_date',
                  signup_date NVARCHAR(400) '$.signup_date',
                  city NVARCHAR(400) '$.city',
                  country NVARCHAR(400) '$.country',
                  segment NVARCHAR(400) '$.segment',
                  loyalty_tier NVARCHAR(400) '$.loyalty_tier',
                  effective_date NVARCHAR(400) '$.effective_date',
                  src_rec_id NVARCHAR(400) '$.src_rec_id') j
         WHERE q.entity = 'customers' AND q.status = 'OPEN' AND q.error_class = 'DEPENDENCY'
           AND q.retry_attempts < q.max_attempts AND q.source_batch_id < @batch_id;
        SET @n = @@ROWCOUNT; SET @total += @n;
        SET @msg = N'customers: ' + CAST(@n AS NVARCHAR(20)) + N' rows re-injected';

        INSERT stg.promotions (promotion_id, promotion_name, promo_type, discount_pct, start_date, end_date, src_rec_id, batch_id, source_file, file_row_seq, business_key, row_hash, is_retry, quarantine_id)
        SELECT j.promotion_id, j.promotion_name, j.promo_type, j.discount_pct, j.start_date, j.end_date, j.src_rec_id, @batch_id, N'QUARANTINE_RETRY', NULL, q.business_key, q.row_hash, 1, q.quarantine_id
          FROM dq.Quarantine q
          CROSS APPLY OPENJSON(q.payload) WITH (
                  promotion_id NVARCHAR(400) '$.promotion_id',
                  promotion_name NVARCHAR(400) '$.promotion_name',
                  promo_type NVARCHAR(400) '$.promo_type',
                  discount_pct NVARCHAR(400) '$.discount_pct',
                  start_date NVARCHAR(400) '$.start_date',
                  end_date NVARCHAR(400) '$.end_date',
                  src_rec_id NVARCHAR(400) '$.src_rec_id') j
         WHERE q.entity = 'promotions' AND q.status = 'OPEN' AND q.error_class = 'DEPENDENCY'
           AND q.retry_attempts < q.max_attempts AND q.source_batch_id < @batch_id;
        SET @n = @@ROWCOUNT; SET @total += @n;
        SET @msg = N'promotions: ' + CAST(@n AS NVARCHAR(20)) + N' rows re-injected';

        INSERT stg.promotion_coverage (promotion_id, product_id, store_id, coverage_start, coverage_end, src_rec_id, batch_id, source_file, file_row_seq, business_key, row_hash, is_retry, quarantine_id)
        SELECT j.promotion_id, j.product_id, j.store_id, j.coverage_start, j.coverage_end, j.src_rec_id, @batch_id, N'QUARANTINE_RETRY', NULL, q.business_key, q.row_hash, 1, q.quarantine_id
          FROM dq.Quarantine q
          CROSS APPLY OPENJSON(q.payload) WITH (
                  promotion_id NVARCHAR(400) '$.promotion_id',
                  product_id NVARCHAR(400) '$.product_id',
                  store_id NVARCHAR(400) '$.store_id',
                  coverage_start NVARCHAR(400) '$.coverage_start',
                  coverage_end NVARCHAR(400) '$.coverage_end',
                  src_rec_id NVARCHAR(400) '$.src_rec_id') j
         WHERE q.entity = 'promotion_coverage' AND q.status = 'OPEN' AND q.error_class = 'DEPENDENCY'
           AND q.retry_attempts < q.max_attempts AND q.source_batch_id < @batch_id;
        SET @n = @@ROWCOUNT; SET @total += @n;
        SET @msg = N'promotion_coverage: ' + CAST(@n AS NVARCHAR(20)) + N' rows re-injected';

        INSERT stg.orders (order_id, customer_id, store_id, channel, payment_method, promotion_id, order_date, src_rec_id, batch_id, source_file, file_row_seq, business_key, row_hash, is_retry, quarantine_id)
        SELECT j.order_id, j.customer_id, j.store_id, j.channel, j.payment_method, j.promotion_id, j.order_date, j.src_rec_id, @batch_id, N'QUARANTINE_RETRY', NULL, q.business_key, q.row_hash, 1, q.quarantine_id
          FROM dq.Quarantine q
          CROSS APPLY OPENJSON(q.payload) WITH (
                  order_id NVARCHAR(400) '$.order_id',
                  customer_id NVARCHAR(400) '$.customer_id',
                  store_id NVARCHAR(400) '$.store_id',
                  channel NVARCHAR(400) '$.channel',
                  payment_method NVARCHAR(400) '$.payment_method',
                  promotion_id NVARCHAR(400) '$.promotion_id',
                  order_date NVARCHAR(400) '$.order_date',
                  src_rec_id NVARCHAR(400) '$.src_rec_id') j
         WHERE q.entity = 'orders' AND q.status = 'OPEN' AND q.error_class = 'DEPENDENCY'
           AND q.retry_attempts < q.max_attempts AND q.source_batch_id < @batch_id;
        SET @n = @@ROWCOUNT; SET @total += @n;
        SET @msg = N'orders: ' + CAST(@n AS NVARCHAR(20)) + N' rows re-injected';

        INSERT stg.order_lines (order_id, line_no, product_id, quantity, unit_price, discount_amount, src_rec_id, batch_id, source_file, file_row_seq, business_key, row_hash, is_retry, quarantine_id)
        SELECT j.order_id, j.line_no, j.product_id, j.quantity, j.unit_price, j.discount_amount, j.src_rec_id, @batch_id, N'QUARANTINE_RETRY', NULL, q.business_key, q.row_hash, 1, q.quarantine_id
          FROM dq.Quarantine q
          CROSS APPLY OPENJSON(q.payload) WITH (
                  order_id NVARCHAR(400) '$.order_id',
                  line_no NVARCHAR(400) '$.line_no',
                  product_id NVARCHAR(400) '$.product_id',
                  quantity NVARCHAR(400) '$.quantity',
                  unit_price NVARCHAR(400) '$.unit_price',
                  discount_amount NVARCHAR(400) '$.discount_amount',
                  src_rec_id NVARCHAR(400) '$.src_rec_id') j
         WHERE q.entity = 'order_lines' AND q.status = 'OPEN' AND q.error_class = 'DEPENDENCY'
           AND q.retry_attempts < q.max_attempts AND q.source_batch_id < @batch_id;
        SET @n = @@ROWCOUNT; SET @total += @n;
        SET @msg = N'order_lines: ' + CAST(@n AS NVARCHAR(20)) + N' rows re-injected';

        INSERT stg.order_events (order_id, event_type, event_ts, src_rec_id, batch_id, source_file, file_row_seq, business_key, row_hash, is_retry, quarantine_id)
        SELECT j.order_id, j.event_type, j.event_ts, j.src_rec_id, @batch_id, N'QUARANTINE_RETRY', NULL, q.business_key, q.row_hash, 1, q.quarantine_id
          FROM dq.Quarantine q
          CROSS APPLY OPENJSON(q.payload) WITH (
                  order_id NVARCHAR(400) '$.order_id',
                  event_type NVARCHAR(400) '$.event_type',
                  event_ts NVARCHAR(400) '$.event_ts',
                  src_rec_id NVARCHAR(400) '$.src_rec_id') j
         WHERE q.entity = 'order_events' AND q.status = 'OPEN' AND q.error_class = 'DEPENDENCY'
           AND q.retry_attempts < q.max_attempts AND q.source_batch_id < @batch_id;
        SET @n = @@ROWCOUNT; SET @total += @n;
        SET @msg = N'order_events: ' + CAST(@n AS NVARCHAR(20)) + N' rows re-injected';

        COMMIT;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @total;
        EXEC etl.usp_EndJob @job, 'SUCCEEDED', @rows_in = @total, @rows_out = @total;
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
