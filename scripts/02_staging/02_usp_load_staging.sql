/* =====================================================================
   02_staging / 02_usp_load_staging.sql
   JOB 2 - LOAD_STAGING
     step: truncate staging
     step: BULK INSERT each CSV (3 attempts, back-off 2s / 5s)  -> per file row counts
     step: load _manifest.csv into etl.FileManifest (what the source claims it sent)
     step: standardise (trim, ''->NULL), stamp business key + row hash + file position
   Staging is TRANSIENT per batch run: re-running a batch simply reloads it.
   ===================================================================== */
USE RetailDWH;
GO

CREATE OR ALTER PROCEDURE stg.usp_job_load_staging
    @run_id BIGINT, @batch_id INT
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    DECLARE @job BIGINT, @step BIGINT, @n BIGINT, @total BIGINT = 0;
    DECLARE @folder NVARCHAR(500), @sep NCHAR(1), @e SYSNAME, @path NVARCHAR(700), @sql NVARCHAR(MAX);
    DECLARE @fname NVARCHAR(200), @attempt INT, @max_attempts INT = 3, @delay VARCHAR(8), @ok BIT, @msg NVARCHAR(1000);
    DECLARE @entities TABLE (seq INT PRIMARY KEY, entity SYSNAME);
    INSERT @entities VALUES (1,N'stores'),(2,N'products'),(3,N'customers'),(4,N'promotions'),
                            (5,N'promotion_coverage'),(6,N'orders'),(7,N'order_lines'),(8,N'order_events');

    EXEC etl.usp_StartJob @run_id, 'LOAD_STAGING', @job OUTPUT;
    BEGIN TRY
        SELECT @folder = folder_path FROM etl.BatchControl WHERE batch_id = @batch_id;
        IF @folder IS NULL THROW 50001, 'Batch folder not configured in etl.BatchControl', 1;
        SET @sep = CASE WHEN @folder LIKE N'%\%' THEN N'\' ELSE N'/' END;

        /* ---- 1. truncate ------------------------------------------------ */
        EXEC etl.usp_StartStep @job, 'Truncate staging tables', @step OUTPUT;
        TRUNCATE TABLE stg.stores;             TRUNCATE TABLE stg.products;
        TRUNCATE TABLE stg.customers;          TRUNCATE TABLE stg.promotions;
        TRUNCATE TABLE stg.promotion_coverage; TRUNCATE TABLE stg.orders;
        TRUNCATE TABLE stg.order_lines;        TRUNCATE TABLE stg.order_events;
        TRUNCATE TABLE stg.manifest_raw;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED';

        /* ---- 2. bulk load every CSV with retry -------------------------- */
        DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT entity FROM @entities ORDER BY seq;
        OPEN c; FETCH NEXT FROM c INTO @e;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @msg = N'BULK INSERT ' + @e + N'.csv';
            EXEC etl.usp_StartStep @job, @msg, @step OUTPUT;
            SET @path = @folder + @sep + @e + N'.csv';
            SET @sql = N'BULK INSERT stg.' + QUOTENAME(N'vw_' + @e + N'_csv') + N' FROM N''' + REPLACE(@path, N'''', N'''''')
                     + N''' WITH (FORMAT = ''CSV'', FIRSTROW = 2, FIELDQUOTE = ''"'', FIELDTERMINATOR = '','', '
                     + N'ROWTERMINATOR = ''0x0a'', CODEPAGE = ''65001'', TABLOCK);';
            SET @attempt = 1; SET @ok = 0;
            WHILE @attempt <= @max_attempts AND @ok = 0
            BEGIN
                BEGIN TRY
                    SET @n = 0;
                    EXEC (N'DELETE FROM stg.' + @e + N' WHERE batch_id IS NULL;');   -- clean a partial earlier attempt
                    EXEC sp_executesql @sql;
                    SET @ok = 1;
                END TRY
                BEGIN CATCH
                    EXEC etl.usp_LogError @run_id, @job, NULL;                         -- log every failed attempt
                    IF @attempt = @max_attempts
                    BEGIN
                        EXEC etl.usp_EndStep @step, 'FAILED', NULL, N'All load attempts failed';
                        THROW;
                    END
                    SET @delay = CASE @attempt WHEN 1 THEN '00:00:02' ELSE '00:00:05' END;
                    WAITFOR DELAY @delay;                                              -- exponential-ish back-off
                    SET @attempt += 1;
                END CATCH
            END
            SET @sql = N'UPDATE stg.' + @e + N' SET batch_id = @b, source_file = @f WHERE batch_id IS NULL; SET @n = @@ROWCOUNT;';
            SET @fname = @e + N'.csv';
            EXEC sp_executesql @sql, N'@b INT, @f NVARCHAR(200), @n BIGINT OUTPUT', @batch_id, @fname, @n OUTPUT;
            SET @total += @n;
            SET @msg = N'attempts=' + CAST(@attempt AS NVARCHAR(5));
            EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n, @msg;
            FETCH NEXT FROM c INTO @e;
        END
        CLOSE c; DEALLOCATE c;

        /* ---- 3. manifest ------------------------------------------------ */
        EXEC etl.usp_StartStep @job, 'Load _manifest.csv', @step OUTPUT;
        SET @path = @folder + @sep + N'_manifest.csv';
        SET @sql = N'BULK INSERT stg.manifest_raw FROM N''' + REPLACE(@path, N'''', N'''''')
                 + N''' WITH (FORMAT = ''CSV'', FIRSTROW = 2, FIELDQUOTE = ''"'', FIELDTERMINATOR = '','', ROWTERMINATOR = ''0x0a'', CODEPAGE = ''65001'', TABLOCK);';
        EXEC sp_executesql @sql;
        DELETE etl.FileManifest WHERE batch_id = @batch_id;
        INSERT etl.FileManifest (batch_id, file_name, expected_rows, expected_control_total, loaded_run_id)
        SELECT @batch_id, file_name, TRY_CAST(expected_rows AS INT), TRY_CAST(expected_control_total AS DECIMAL(18,2)), @run_id
        FROM stg.manifest_raw;
        SET @n = @@ROWCOUNT;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n;

        /* ---- 4. standardise + stamp ------------------------------------- */
        EXEC etl.usp_StartStep @job, 'Standardise text (trim, empty to NULL)', @step OUTPUT;
        UPDATE stg.customers SET
                   customer_id = NULLIF(LTRIM(RTRIM(customer_id)), N''),
                   first_name = NULLIF(LTRIM(RTRIM(first_name)), N''),
                   last_name = NULLIF(LTRIM(RTRIM(last_name)), N''),
                   email = NULLIF(LTRIM(RTRIM(email)), N''),
                   phone = NULLIF(LTRIM(RTRIM(phone)), N''),
                   gender = NULLIF(LTRIM(RTRIM(gender)), N''),
                   birth_date = NULLIF(LTRIM(RTRIM(birth_date)), N''),
                   signup_date = NULLIF(LTRIM(RTRIM(signup_date)), N''),
                   city = NULLIF(LTRIM(RTRIM(city)), N''),
                   country = NULLIF(LTRIM(RTRIM(country)), N''),
                   segment = NULLIF(LTRIM(RTRIM(segment)), N''),
                   loyalty_tier = NULLIF(LTRIM(RTRIM(loyalty_tier)), N''),
                   effective_date = NULLIF(LTRIM(RTRIM(effective_date)), N''),
                   src_rec_id = NULLIF(LTRIM(RTRIM(src_rec_id)), N'')
         WHERE batch_id = @batch_id AND is_retry = 0;

        UPDATE stg.products SET
                   product_id = NULLIF(LTRIM(RTRIM(product_id)), N''),
                   sku = NULLIF(LTRIM(RTRIM(sku)), N''),
                   product_name = NULLIF(LTRIM(RTRIM(product_name)), N''),
                   category = NULLIF(LTRIM(RTRIM(category)), N''),
                   subcategory = NULLIF(LTRIM(RTRIM(subcategory)), N''),
                   brand = NULLIF(LTRIM(RTRIM(brand)), N''),
                   unit_cost = NULLIF(LTRIM(RTRIM(unit_cost)), N''),
                   list_price = NULLIF(LTRIM(RTRIM(list_price)), N''),
                   status = NULLIF(LTRIM(RTRIM(status)), N''),
                   effective_date = NULLIF(LTRIM(RTRIM(effective_date)), N''),
                   src_rec_id = NULLIF(LTRIM(RTRIM(src_rec_id)), N'')
         WHERE batch_id = @batch_id AND is_retry = 0;

        UPDATE stg.stores SET
                   store_id = NULLIF(LTRIM(RTRIM(store_id)), N''),
                   store_name = NULLIF(LTRIM(RTRIM(store_name)), N''),
                   store_type = NULLIF(LTRIM(RTRIM(store_type)), N''),
                   city = NULLIF(LTRIM(RTRIM(city)), N''),
                   country = NULLIF(LTRIM(RTRIM(country)), N''),
                   region = NULLIF(LTRIM(RTRIM(region)), N''),
                   open_date = NULLIF(LTRIM(RTRIM(open_date)), N''),
                   manager = NULLIF(LTRIM(RTRIM(manager)), N''),
                   src_rec_id = NULLIF(LTRIM(RTRIM(src_rec_id)), N'')
         WHERE batch_id = @batch_id AND is_retry = 0;

        UPDATE stg.promotions SET
                   promotion_id = NULLIF(LTRIM(RTRIM(promotion_id)), N''),
                   promotion_name = NULLIF(LTRIM(RTRIM(promotion_name)), N''),
                   promo_type = NULLIF(LTRIM(RTRIM(promo_type)), N''),
                   discount_pct = NULLIF(LTRIM(RTRIM(discount_pct)), N''),
                   start_date = NULLIF(LTRIM(RTRIM(start_date)), N''),
                   end_date = NULLIF(LTRIM(RTRIM(end_date)), N''),
                   src_rec_id = NULLIF(LTRIM(RTRIM(src_rec_id)), N'')
         WHERE batch_id = @batch_id AND is_retry = 0;

        UPDATE stg.promotion_coverage SET
                   promotion_id = NULLIF(LTRIM(RTRIM(promotion_id)), N''),
                   product_id = NULLIF(LTRIM(RTRIM(product_id)), N''),
                   store_id = NULLIF(LTRIM(RTRIM(store_id)), N''),
                   coverage_start = NULLIF(LTRIM(RTRIM(coverage_start)), N''),
                   coverage_end = NULLIF(LTRIM(RTRIM(coverage_end)), N''),
                   src_rec_id = NULLIF(LTRIM(RTRIM(src_rec_id)), N'')
         WHERE batch_id = @batch_id AND is_retry = 0;

        UPDATE stg.orders SET
                   order_id = NULLIF(LTRIM(RTRIM(order_id)), N''),
                   customer_id = NULLIF(LTRIM(RTRIM(customer_id)), N''),
                   store_id = NULLIF(LTRIM(RTRIM(store_id)), N''),
                   channel = NULLIF(LTRIM(RTRIM(channel)), N''),
                   payment_method = NULLIF(LTRIM(RTRIM(payment_method)), N''),
                   promotion_id = NULLIF(LTRIM(RTRIM(promotion_id)), N''),
                   order_date = NULLIF(LTRIM(RTRIM(order_date)), N''),
                   src_rec_id = NULLIF(LTRIM(RTRIM(src_rec_id)), N'')
         WHERE batch_id = @batch_id AND is_retry = 0;

        UPDATE stg.order_lines SET
                   order_id = NULLIF(LTRIM(RTRIM(order_id)), N''),
                   line_no = NULLIF(LTRIM(RTRIM(line_no)), N''),
                   product_id = NULLIF(LTRIM(RTRIM(product_id)), N''),
                   quantity = NULLIF(LTRIM(RTRIM(quantity)), N''),
                   unit_price = NULLIF(LTRIM(RTRIM(unit_price)), N''),
                   discount_amount = NULLIF(LTRIM(RTRIM(discount_amount)), N''),
                   src_rec_id = NULLIF(LTRIM(RTRIM(src_rec_id)), N'')
         WHERE batch_id = @batch_id AND is_retry = 0;

        UPDATE stg.order_events SET
                   order_id = NULLIF(LTRIM(RTRIM(order_id)), N''),
                   event_type = NULLIF(LTRIM(RTRIM(event_type)), N''),
                   event_ts = NULLIF(LTRIM(RTRIM(event_ts)), N''),
                   src_rec_id = NULLIF(LTRIM(RTRIM(src_rec_id)), N'')
         WHERE batch_id = @batch_id AND is_retry = 0;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED';

        EXEC etl.usp_StartStep @job, 'Stamp business key, row hash and file position', @step OUTPUT;
        UPDATE stg.customers
           SET business_key = src_rec_id,
               row_hash     = HASHBYTES('SHA2_256', CONCAT_WS(N'|', customer_id, first_name, last_name, email, phone, gender, birth_date, signup_date, city, country, segment, loyalty_tier, effective_date))
         WHERE batch_id = @batch_id AND is_retry = 0;
        ;WITH n AS (SELECT file_row_seq, ROW_NUMBER() OVER (ORDER BY stg_row_id) AS rn
                      FROM stg.customers WHERE batch_id = @batch_id AND is_retry = 0)
        UPDATE n SET file_row_seq = rn;

        UPDATE stg.products
           SET business_key = src_rec_id,
               row_hash     = HASHBYTES('SHA2_256', CONCAT_WS(N'|', product_id, sku, product_name, category, subcategory, brand, unit_cost, list_price, status, effective_date))
         WHERE batch_id = @batch_id AND is_retry = 0;
        ;WITH n AS (SELECT file_row_seq, ROW_NUMBER() OVER (ORDER BY stg_row_id) AS rn
                      FROM stg.products WHERE batch_id = @batch_id AND is_retry = 0)
        UPDATE n SET file_row_seq = rn;

        UPDATE stg.stores
           SET business_key = src_rec_id,
               row_hash     = HASHBYTES('SHA2_256', CONCAT_WS(N'|', store_id, store_name, store_type, city, country, region, open_date, manager))
         WHERE batch_id = @batch_id AND is_retry = 0;
        ;WITH n AS (SELECT file_row_seq, ROW_NUMBER() OVER (ORDER BY stg_row_id) AS rn
                      FROM stg.stores WHERE batch_id = @batch_id AND is_retry = 0)
        UPDATE n SET file_row_seq = rn;

        UPDATE stg.promotions
           SET business_key = src_rec_id,
               row_hash     = HASHBYTES('SHA2_256', CONCAT_WS(N'|', promotion_id, promotion_name, promo_type, discount_pct, start_date, end_date))
         WHERE batch_id = @batch_id AND is_retry = 0;
        ;WITH n AS (SELECT file_row_seq, ROW_NUMBER() OVER (ORDER BY stg_row_id) AS rn
                      FROM stg.promotions WHERE batch_id = @batch_id AND is_retry = 0)
        UPDATE n SET file_row_seq = rn;

        UPDATE stg.promotion_coverage
           SET business_key = src_rec_id,
               row_hash     = HASHBYTES('SHA2_256', CONCAT_WS(N'|', promotion_id, product_id, store_id, coverage_start, coverage_end))
         WHERE batch_id = @batch_id AND is_retry = 0;
        ;WITH n AS (SELECT file_row_seq, ROW_NUMBER() OVER (ORDER BY stg_row_id) AS rn
                      FROM stg.promotion_coverage WHERE batch_id = @batch_id AND is_retry = 0)
        UPDATE n SET file_row_seq = rn;

        UPDATE stg.orders
           SET business_key = src_rec_id,
               row_hash     = HASHBYTES('SHA2_256', CONCAT_WS(N'|', order_id, customer_id, store_id, channel, payment_method, promotion_id, order_date))
         WHERE batch_id = @batch_id AND is_retry = 0;
        ;WITH n AS (SELECT file_row_seq, ROW_NUMBER() OVER (ORDER BY stg_row_id) AS rn
                      FROM stg.orders WHERE batch_id = @batch_id AND is_retry = 0)
        UPDATE n SET file_row_seq = rn;

        UPDATE stg.order_lines
           SET business_key = src_rec_id,
               row_hash     = HASHBYTES('SHA2_256', CONCAT_WS(N'|', order_id, line_no, product_id, quantity, unit_price, discount_amount))
         WHERE batch_id = @batch_id AND is_retry = 0;
        ;WITH n AS (SELECT file_row_seq, ROW_NUMBER() OVER (ORDER BY stg_row_id) AS rn
                      FROM stg.order_lines WHERE batch_id = @batch_id AND is_retry = 0)
        UPDATE n SET file_row_seq = rn;

        UPDATE stg.order_events
           SET business_key = src_rec_id,
               row_hash     = HASHBYTES('SHA2_256', CONCAT_WS(N'|', order_id, event_type, event_ts))
         WHERE batch_id = @batch_id AND is_retry = 0;
        ;WITH n AS (SELECT file_row_seq, ROW_NUMBER() OVER (ORDER BY stg_row_id) AS rn
                      FROM stg.order_events WHERE batch_id = @batch_id AND is_retry = 0)
        UPDATE n SET file_row_seq = rn;
        EXEC etl.usp_EndStep @step, 'SUCCEEDED';

        EXEC etl.usp_EndJob @job, 'SUCCEEDED', @rows_in = @total, @rows_out = @total;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 ROLLBACK;
        IF CURSOR_STATUS('local', 'c') >= 0 BEGIN CLOSE c; DEALLOCATE c; END
        DECLARE @err NVARCHAR(MAX) = ERROR_MESSAGE();
        EXEC etl.usp_LogError @run_id, @job, @step;
        EXEC etl.usp_EndJob @job, 'FAILED', @error_message = @err;
        THROW;
    END CATCH
END
GO
