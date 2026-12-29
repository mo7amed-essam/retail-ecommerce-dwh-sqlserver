/* =====================================================================
   05_dwh_load / 02_usp_load_dim_scd2.sql
   SCD2 + SCD1 + SCD0 + late-arriving dimension handling for
   dim_customer and dim_product (same algorithm, generated from one template).

   BEST LATE-ARRIVING PATTERN (decision, see docs/04_late_arriving_data.md)
     * Late-arriving DIMENSION member  -> INFERRED MEMBER: a placeholder row is created
       when the first fact needs it; the facts load immediately and never need re-keying
       when the real row arrives (the placeholder is updated IN PLACE, same surrogate key).
     * Late-arriving DIMENSION VERSION (SCD2 change with an old effective date) ->
       timeline rebuild: version splitting + point-in-time re-keying of the facts.
     * Late-arriving FACT -> normal load with point-in-time dimension lookups, flagged
       is_late_arriving, and the touched month is registered so aggregates / snapshots
       are rebuilt.
     * Reject + retry (quarantine) is kept for what an inferred member cannot cover
       (missing store, order header, malformed keys).
   ===================================================================== */
USE RetailDWH;
GO

CREATE OR ALTER PROCEDURE dwh.usp_load_dim_customer @run_id BIGINT, @batch_id INT, @job BIGINT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @step BIGINT, @n BIGINT, @msg NVARCHAR(500), @period_start DATE, @resolved BIGINT = 0, @newv BIGINT = 0, @corr BIGINT = 0, @rk BIGINT = 0;
    SELECT @period_start = period_start FROM etl.BatchControl WHERE batch_id = @batch_id;

    /* ---- 1. collect VALID incoming versions ---------------------------- */
    EXEC etl.usp_StartStep @job, 'dim_customer: collect valid incoming versions', @step OUTPUT;
    SELECT customer_id AS bk, TRY_CONVERT(DATE, effective_date, 23) AS eff_date, first_name, last_name, email, phone, gender, TRY_CONVERT(DATE, birth_date, 23) AS birth_date, TRY_CONVERT(DATE, signup_date, 23) AS signup_date, city, country, segment, loyalty_tier, stg_row_id,
           CAST(NULL AS VARBINARY(32)) AS scd2_hash,
           ROW_NUMBER() OVER (PARTITION BY customer_id, effective_date ORDER BY stg_row_id DESC) AS rn
      INTO #in_all FROM stg.customers WHERE batch_id = @batch_id AND dq_status = 'VALID';
    DELETE #in_all WHERE rn > 1;
    UPDATE #in_all SET scd2_hash = HASHBYTES('SHA2_256', CONCAT(city, '|', country, '|', segment, '|', loyalty_tier));
    SELECT * INTO #in FROM #in_all;
    SELECT DISTINCT bk INTO #aff FROM #in_all;
    SELECT @n = COUNT(*) FROM #in_all;
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n;

    /* ---- 2. late-arriving dimension: resolve INFERRED members ------------
          the inferred row keeps its surrogate key (facts already point to it)
          and becomes the version of the EARLIEST incoming record              */
    EXEC etl.usp_StartStep @job, 'dim_customer: resolve inferred members (late-arriving dimension)', @step OUTPUT;
    SELECT * INTO #e FROM (
        SELECT i.*, ROW_NUMBER() OVER (PARTITION BY i.bk ORDER BY i.eff_date, i.stg_row_id) AS rk FROM #in i) q
     WHERE q.rk = 1 AND EXISTS (SELECT 1 FROM dwh.dim_customer d WHERE d.customer_bk = q.bk AND d.is_inferred = 1);
    CREATE TABLE #resolved (customer_key INT, stg_row_id BIGINT);
    BEGIN TRAN;
    UPDATE d SET d.city = e.city, d.country = e.country, d.segment = e.segment, d.loyalty_tier = e.loyalty_tier, d.gender = e.gender, d.birth_date = e.birth_date, d.signup_date = e.signup_date,
                 d.first_name = e.first_name, d.last_name = e.last_name, d.email = e.email, d.phone = e.phone, d.scd1_as_of_date = e.eff_date, d.scd2_hash = e.scd2_hash, d.src_effective_date = e.eff_date, d.is_inferred = 0,
                 d.updated_run_id = @run_id, d.updated_at = SYSUTCDATETIME()
    OUTPUT inserted.customer_key, e.stg_row_id INTO #resolved
      FROM dwh.dim_customer d JOIN #e e ON e.bk = d.customer_bk WHERE d.is_inferred = 1;
    SET @resolved = @@ROWCOUNT;
    DELETE i FROM #in i JOIN #resolved r ON r.stg_row_id = i.stg_row_id;

    COMMIT;
    SET @msg = CONCAT(N'inferred members resolved=', @resolved);
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @resolved, @msg;

    /* ---- 3. in-place correction of an existing version ------------------ */
    EXEC etl.usp_StartStep @job, 'dim_customer: corrections of existing versions (same effective date)', @step OUTPUT;
    BEGIN TRAN;
    UPDATE d SET d.city = i.city, d.country = i.country, d.segment = i.segment, d.loyalty_tier = i.loyalty_tier, d.scd2_hash = i.scd2_hash, d.updated_run_id = @run_id, d.updated_at = SYSUTCDATETIME()
      FROM dwh.dim_customer d JOIN #in i ON i.bk = d.customer_bk AND i.eff_date = d.src_effective_date WHERE d.scd2_hash <> i.scd2_hash;
    SET @corr = @@ROWCOUNT;
    DELETE i FROM #in i JOIN dwh.dim_customer d ON d.customer_bk = i.bk AND d.src_effective_date = i.eff_date;
    COMMIT;
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @corr;

    /* ---- 4. SCD2 TIMELINE REBUILD for the affected keys -------------------
          handles in-order, out-of-order and late-arriving versions with ONE algorithm:
          existing versions + new incoming versions -> ordered timeline ->
          first version starts 1900-01-01, each next starts at its effective date,
          valid_to = start of the next version                                   */
    EXEC etl.usp_StartStep @job, 'dim_customer: SCD2 timeline rebuild (new + late-arriving versions)', @step OUTPUT;
    SELECT d.customer_bk AS bk, d.src_effective_date AS eff_date, d.scd2_hash, 0 AS is_inc, d.customer_key AS dim_key, CAST(NULL AS BIGINT) AS stg_row_id
      INTO #comb
      FROM dwh.dim_customer d WHERE d.customer_key > 0 AND d.src_effective_date IS NOT NULL AND d.customer_bk IN (SELECT bk FROM #in);
    INSERT #comb SELECT bk, eff_date, scd2_hash, 1, NULL, stg_row_id FROM #in;

    -- keep an incoming version only when it differs from the version that precedes it in time
    SELECT c.* INTO #newv FROM (
        SELECT c0.*, LAG(c0.scd2_hash) OVER (PARTITION BY c0.bk ORDER BY c0.eff_date, c0.is_inc) AS prev_hash FROM #comb c0) c
     WHERE c.is_inc = 1 AND (c.prev_hash IS NULL OR c.prev_hash <> c.scd2_hash);

    -- final timeline (existing rows + new rows) with validity ranges
    SELECT t.bk, t.eff_date, t.dim_key, t.stg_row_id,
           CASE WHEN ROW_NUMBER() OVER (PARTITION BY t.bk ORDER BY t.eff_date) = 1 THEN CAST('19000101' AS DATE) ELSE t.eff_date END AS new_valid_from,
           ISNULL(LEAD(t.eff_date) OVER (PARTITION BY t.bk ORDER BY t.eff_date), CAST('99991231' AS DATE)) AS new_valid_to
      INTO #tl
      FROM (SELECT bk, eff_date, dim_key, stg_row_id FROM #comb WHERE is_inc = 0
            UNION ALL SELECT bk, eff_date, dim_key, stg_row_id FROM #newv) t;

    BEGIN TRAN;
    -- existing versions: move their validity range (key stays stable, facts keep pointing to it)
    UPDATE d SET d.valid_from = t.new_valid_from, d.valid_to = t.new_valid_to,
                 d.is_current = CASE WHEN t.new_valid_to = '99991231' THEN 1 ELSE 0 END,
                 d.updated_run_id = @run_id, d.updated_at = SYSUTCDATETIME()
      FROM dwh.dim_customer d JOIN #tl t ON t.dim_key = d.customer_key
     WHERE d.valid_from <> t.new_valid_from OR d.valid_to <> t.new_valid_to;
    -- new versions
    INSERT dwh.dim_customer (customer_bk, first_name, last_name, email, phone, gender, birth_date, signup_date, city, country, segment, loyalty_tier, valid_from, valid_to, is_current, src_effective_date, scd2_hash, scd1_as_of_date, is_inferred, created_run_id)
    SELECT n.bk, n.first_name, n.last_name, n.email, n.phone, COALESCE(ex.gender, n.gender), COALESCE(ex.birth_date, n.birth_date), COALESCE(ex.signup_date, n.signup_date), n.city, n.country, n.segment, n.loyalty_tier, t.new_valid_from, t.new_valid_to, CASE WHEN t.new_valid_to = '99991231' THEN 1 ELSE 0 END, n.eff_date, n.scd2_hash, n.eff_date, 0, @run_id
      FROM #tl t
      JOIN #in n ON n.stg_row_id = t.stg_row_id
      OUTER APPLY (SELECT TOP (1) x.* FROM dwh.dim_customer x WHERE x.customer_bk = n.bk AND x.customer_key > 0 ORDER BY x.valid_from) ex
     WHERE t.dim_key IS NULL;
    SET @newv = @@ROWCOUNT;
    COMMIT;
    -- late versions (effective date before this batch's period) => the snapshot must be rebuilt from there
    INSERT etl.TouchedPeriod (run_id, batch_id, month_start, touch_reason, detail)
    SELECT @run_id, @batch_id, DATEFROMPARTS(YEAR(MIN(n.eff_date)), MONTH(MIN(n.eff_date)), 1), 'SCD2_LATE_VERSION',
           CONCAT(COUNT(*), N' late customer version(s)')
      FROM #newv n WHERE n.eff_date < @period_start
       AND EXISTS (SELECT 1 FROM dwh.dim_customer d WHERE d.customer_bk = n.bk AND d.src_effective_date <> n.eff_date)
    HAVING COUNT(*) > 0;
    SET @msg = CONCAT(N'new versions=', @newv, N'; in-place corrections=', @corr);
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @newv, @msg;

    /* ---- 5. SCD1 attributes: newest value wins, older data can never overwrite newer ---- */
    EXEC etl.usp_StartStep @job, 'dim_customer: SCD1 overwrite + propagate to all versions', @step OUTPUT;
    BEGIN TRAN;
    ;WITH latest AS (SELECT a.*, ROW_NUMBER() OVER (PARTITION BY a.bk ORDER BY a.eff_date DESC, a.stg_row_id DESC) AS rk FROM #in_all a)
    UPDATE d SET d.first_name = l.first_name, d.last_name = l.last_name, d.email = l.email, d.phone = l.phone, d.scd1_as_of_date = l.eff_date, d.updated_run_id = @run_id, d.updated_at = SYSUTCDATETIME()
      FROM dwh.dim_customer d JOIN latest l ON l.bk = d.customer_bk AND l.rk = 1
     WHERE l.eff_date >= (SELECT MAX(x.scd1_as_of_date) FROM dwh.dim_customer x WHERE x.customer_bk = d.customer_bk)
       AND (d.first_name <> l.first_name OR d.last_name <> l.last_name OR ISNULL(d.email, N'') <> ISNULL(l.email, N'') OR ISNULL(d.phone, N'') <> ISNULL(l.phone, N''));
    SET @n = @@ROWCOUNT;
    ;WITH best AS (SELECT x.*, ROW_NUMBER() OVER (PARTITION BY x.customer_bk ORDER BY x.scd1_as_of_date DESC, x.customer_key DESC) AS rk
                     FROM dwh.dim_customer x WHERE x.customer_key > 0 AND x.customer_bk IN (SELECT bk FROM #aff))
    UPDATE d SET d.first_name = b.first_name, d.last_name = b.last_name, d.email = b.email, d.phone = b.phone, d.scd1_as_of_date = b.scd1_as_of_date, d.updated_run_id = @run_id, d.updated_at = SYSUTCDATETIME()
      FROM dwh.dim_customer d JOIN best b ON b.customer_bk = d.customer_bk AND b.rk = 1
     WHERE d.customer_key <> b.customer_key AND (d.first_name <> b.first_name OR d.last_name <> b.last_name OR ISNULL(d.email, N'') <> ISNULL(b.email, N'') OR ISNULL(d.phone, N'') <> ISNULL(b.phone, N''));
    SET @n += @@ROWCOUNT;
    COMMIT;
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n;

    /* ---- 6. RE-KEY facts to the version valid on the order date (point-in-time correctness) ---- */
    EXEC etl.usp_StartStep @job, 'dim_customer: re-point facts after late-arriving versions', @step OUTPUT;
    CREATE TABLE #rk (date_key INT NOT NULL);
    BEGIN TRAN;
    UPDATE f SET f.customer_key = nd.customer_key, f.updated_run_id = @run_id, f.updated_at = SYSUTCDATETIME()
    OUTPUT inserted.order_date_key INTO #rk
      FROM dwh.fact_sales f
      JOIN dwh.dim_customer od ON od.customer_key = f.customer_key
      JOIN #aff a ON a.bk = od.customer_bk
      JOIN dwh.dim_date dt ON dt.date_key = f.order_date_key
      JOIN dwh.dim_customer nd ON nd.customer_bk = od.customer_bk AND dt.full_date >= nd.valid_from AND dt.full_date < nd.valid_to
     WHERE nd.customer_key <> f.customer_key;
    SET @rk = @@ROWCOUNT;
    UPDATE f SET f.customer_key = nd.customer_key, f.updated_run_id = @run_id, f.updated_at = SYSUTCDATETIME()
      FROM dwh.fact_order_fulfillment_acc f
      JOIN dwh.dim_customer od ON od.customer_key = f.customer_key
      JOIN #aff a ON a.bk = od.customer_bk
      JOIN dwh.dim_date dt ON dt.date_key = f.order_date_key
      JOIN dwh.dim_customer nd ON nd.customer_bk = od.customer_bk AND dt.full_date >= nd.valid_from AND dt.full_date < nd.valid_to
     WHERE nd.customer_key <> f.customer_key;
    INSERT etl.TouchedPeriod (run_id, batch_id, month_start, touch_reason, detail)
    SELECT @run_id, @batch_id, dd.month_start_date, 'SCD2_REKEY', CONCAT(COUNT(*), N' fact rows re-pointed to another customer version')
      FROM #rk r JOIN dwh.dim_date dd ON dd.date_key = r.date_key GROUP BY dd.month_start_date;
    COMMIT;
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @rk;

END
GO

CREATE OR ALTER PROCEDURE dwh.usp_load_dim_product @run_id BIGINT, @batch_id INT, @job BIGINT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @step BIGINT, @n BIGINT, @msg NVARCHAR(500), @period_start DATE, @resolved BIGINT = 0, @newv BIGINT = 0, @corr BIGINT = 0, @rk BIGINT = 0;
    SELECT @period_start = period_start FROM etl.BatchControl WHERE batch_id = @batch_id;

    /* ---- 1. collect VALID incoming versions ---------------------------- */
    EXEC etl.usp_StartStep @job, 'dim_product: collect valid incoming versions', @step OUTPUT;
    SELECT product_id AS bk, TRY_CONVERT(DATE, effective_date, 23) AS eff_date, sku, product_name, TRY_CAST(unit_cost AS DECIMAL(12,2)) AS unit_cost, TRY_CAST(list_price AS DECIMAL(12,2)) AS list_price, status, category, subcategory, brand, stg_row_id,
           CAST(NULL AS VARBINARY(32)) AS scd2_hash,
           ROW_NUMBER() OVER (PARTITION BY product_id, effective_date ORDER BY stg_row_id DESC) AS rn
      INTO #in_all FROM stg.products WHERE batch_id = @batch_id AND dq_status = 'VALID';
    DELETE #in_all WHERE rn > 1;
    UPDATE #in_all SET scd2_hash = HASHBYTES('SHA2_256', CONCAT(category, '|', subcategory, '|', brand));
    SELECT * INTO #in FROM #in_all;
    SELECT DISTINCT bk INTO #aff FROM #in_all;
    SELECT @n = COUNT(*) FROM #in_all;
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n;

    /* ---- 2. late-arriving dimension: resolve INFERRED members ------------
          the inferred row keeps its surrogate key (facts already point to it)
          and becomes the version of the EARLIEST incoming record              */
    EXEC etl.usp_StartStep @job, 'dim_product: resolve inferred members (late-arriving dimension)', @step OUTPUT;
    SELECT * INTO #e FROM (
        SELECT i.*, ROW_NUMBER() OVER (PARTITION BY i.bk ORDER BY i.eff_date, i.stg_row_id) AS rk FROM #in i) q
     WHERE q.rk = 1 AND EXISTS (SELECT 1 FROM dwh.dim_product d WHERE d.product_bk = q.bk AND d.is_inferred = 1);
    CREATE TABLE #resolved (product_key INT, stg_row_id BIGINT);
    BEGIN TRAN;
    UPDATE d SET d.category = e.category, d.subcategory = e.subcategory, d.brand = e.brand, d.sku = e.sku,
                 d.product_name = e.product_name, d.unit_cost = e.unit_cost, d.list_price = e.list_price, d.status = e.status, d.scd1_as_of_date = e.eff_date, d.scd2_hash = e.scd2_hash, d.src_effective_date = e.eff_date, d.is_inferred = 0,
                 d.updated_run_id = @run_id, d.updated_at = SYSUTCDATETIME()
    OUTPUT inserted.product_key, e.stg_row_id INTO #resolved
      FROM dwh.dim_product d JOIN #e e ON e.bk = d.product_bk WHERE d.is_inferred = 1;
    SET @resolved = @@ROWCOUNT;
    DELETE i FROM #in i JOIN #resolved r ON r.stg_row_id = i.stg_row_id;
    -- facts that were loaded against the inferred product get their real cost; their months are rebuilt
    UPDATE f SET f.unit_cost = ISNULL(p.unit_cost, 0), f.cost_amount = f.quantity * ISNULL(p.unit_cost, 0),
                 f.margin_amount = f.net_amount - f.quantity * ISNULL(p.unit_cost, 0), f.updated_run_id = @run_id, f.updated_at = SYSUTCDATETIME()
      FROM dwh.fact_sales f JOIN #resolved r ON r.product_key = f.product_key JOIN #e e ON e.stg_row_id = r.stg_row_id
      JOIN dwh.dim_product p ON p.product_key = f.product_key;
    INSERT etl.TouchedPeriod (run_id, batch_id, month_start, touch_reason, detail)
    SELECT @run_id, @batch_id, dd.month_start_date, 'INFERRED_RESOLVED', CONCAT(COUNT(*), N' fact rows re-attributed after the product arrived')
      FROM dwh.fact_sales f JOIN #resolved r ON r.product_key = f.product_key JOIN dwh.dim_date dd ON dd.date_key = f.order_date_key
     GROUP BY dd.month_start_date;
    COMMIT;
    SET @msg = CONCAT(N'inferred members resolved=', @resolved);
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @resolved, @msg;

    /* ---- 3. in-place correction of an existing version ------------------ */
    EXEC etl.usp_StartStep @job, 'dim_product: corrections of existing versions (same effective date)', @step OUTPUT;
    BEGIN TRAN;
    UPDATE d SET d.category = i.category, d.subcategory = i.subcategory, d.brand = i.brand, d.scd2_hash = i.scd2_hash, d.updated_run_id = @run_id, d.updated_at = SYSUTCDATETIME()
      FROM dwh.dim_product d JOIN #in i ON i.bk = d.product_bk AND i.eff_date = d.src_effective_date WHERE d.scd2_hash <> i.scd2_hash;
    SET @corr = @@ROWCOUNT;
    DELETE i FROM #in i JOIN dwh.dim_product d ON d.product_bk = i.bk AND d.src_effective_date = i.eff_date;
    COMMIT;
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @corr;

    /* ---- 4. SCD2 TIMELINE REBUILD for the affected keys -------------------
          handles in-order, out-of-order and late-arriving versions with ONE algorithm:
          existing versions + new incoming versions -> ordered timeline ->
          first version starts 1900-01-01, each next starts at its effective date,
          valid_to = start of the next version                                   */
    EXEC etl.usp_StartStep @job, 'dim_product: SCD2 timeline rebuild (new + late-arriving versions)', @step OUTPUT;
    SELECT d.product_bk AS bk, d.src_effective_date AS eff_date, d.scd2_hash, 0 AS is_inc, d.product_key AS dim_key, CAST(NULL AS BIGINT) AS stg_row_id
      INTO #comb
      FROM dwh.dim_product d WHERE d.product_key > 0 AND d.src_effective_date IS NOT NULL AND d.product_bk IN (SELECT bk FROM #in);
    INSERT #comb SELECT bk, eff_date, scd2_hash, 1, NULL, stg_row_id FROM #in;

    -- keep an incoming version only when it differs from the version that precedes it in time
    SELECT c.* INTO #newv FROM (
        SELECT c0.*, LAG(c0.scd2_hash) OVER (PARTITION BY c0.bk ORDER BY c0.eff_date, c0.is_inc) AS prev_hash FROM #comb c0) c
     WHERE c.is_inc = 1 AND (c.prev_hash IS NULL OR c.prev_hash <> c.scd2_hash);

    -- final timeline (existing rows + new rows) with validity ranges
    SELECT t.bk, t.eff_date, t.dim_key, t.stg_row_id,
           CASE WHEN ROW_NUMBER() OVER (PARTITION BY t.bk ORDER BY t.eff_date) = 1 THEN CAST('19000101' AS DATE) ELSE t.eff_date END AS new_valid_from,
           ISNULL(LEAD(t.eff_date) OVER (PARTITION BY t.bk ORDER BY t.eff_date), CAST('99991231' AS DATE)) AS new_valid_to
      INTO #tl
      FROM (SELECT bk, eff_date, dim_key, stg_row_id FROM #comb WHERE is_inc = 0
            UNION ALL SELECT bk, eff_date, dim_key, stg_row_id FROM #newv) t;

    BEGIN TRAN;
    -- existing versions: move their validity range (key stays stable, facts keep pointing to it)
    UPDATE d SET d.valid_from = t.new_valid_from, d.valid_to = t.new_valid_to,
                 d.is_current = CASE WHEN t.new_valid_to = '99991231' THEN 1 ELSE 0 END,
                 d.updated_run_id = @run_id, d.updated_at = SYSUTCDATETIME()
      FROM dwh.dim_product d JOIN #tl t ON t.dim_key = d.product_key
     WHERE d.valid_from <> t.new_valid_from OR d.valid_to <> t.new_valid_to;
    -- new versions
    INSERT dwh.dim_product (product_bk, sku, product_name, unit_cost, list_price, status, category, subcategory, brand, valid_from, valid_to, is_current, src_effective_date, scd2_hash, scd1_as_of_date, is_inferred, created_run_id)
    SELECT n.bk, COALESCE(ex.sku, n.sku), n.product_name, n.unit_cost, n.list_price, n.status, n.category, n.subcategory, n.brand, t.new_valid_from, t.new_valid_to, CASE WHEN t.new_valid_to = '99991231' THEN 1 ELSE 0 END, n.eff_date, n.scd2_hash, n.eff_date, 0, @run_id
      FROM #tl t
      JOIN #in n ON n.stg_row_id = t.stg_row_id
      OUTER APPLY (SELECT TOP (1) x.* FROM dwh.dim_product x WHERE x.product_bk = n.bk AND x.product_key > 0 ORDER BY x.valid_from) ex
     WHERE t.dim_key IS NULL;
    SET @newv = @@ROWCOUNT;
    COMMIT;
    -- late versions (effective date before this batch's period) => the snapshot must be rebuilt from there
    INSERT etl.TouchedPeriod (run_id, batch_id, month_start, touch_reason, detail)
    SELECT @run_id, @batch_id, DATEFROMPARTS(YEAR(MIN(n.eff_date)), MONTH(MIN(n.eff_date)), 1), 'SCD2_LATE_VERSION',
           CONCAT(COUNT(*), N' late product version(s)')
      FROM #newv n WHERE n.eff_date < @period_start
       AND EXISTS (SELECT 1 FROM dwh.dim_product d WHERE d.product_bk = n.bk AND d.src_effective_date <> n.eff_date)
    HAVING COUNT(*) > 0;
    SET @msg = CONCAT(N'new versions=', @newv, N'; in-place corrections=', @corr);
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @newv, @msg;

    /* ---- 5. SCD1 attributes: newest value wins, older data can never overwrite newer ---- */
    EXEC etl.usp_StartStep @job, 'dim_product: SCD1 overwrite + propagate to all versions', @step OUTPUT;
    BEGIN TRAN;
    ;WITH latest AS (SELECT a.*, ROW_NUMBER() OVER (PARTITION BY a.bk ORDER BY a.eff_date DESC, a.stg_row_id DESC) AS rk FROM #in_all a)
    UPDATE d SET d.product_name = l.product_name, d.unit_cost = l.unit_cost, d.list_price = l.list_price, d.status = l.status, d.scd1_as_of_date = l.eff_date, d.updated_run_id = @run_id, d.updated_at = SYSUTCDATETIME()
      FROM dwh.dim_product d JOIN latest l ON l.bk = d.product_bk AND l.rk = 1
     WHERE l.eff_date >= (SELECT MAX(x.scd1_as_of_date) FROM dwh.dim_product x WHERE x.product_bk = d.product_bk)
       AND (d.product_name <> l.product_name OR ISNULL(d.unit_cost, N'') <> ISNULL(l.unit_cost, N'') OR ISNULL(d.list_price, N'') <> ISNULL(l.list_price, N'') OR d.status <> l.status);
    SET @n = @@ROWCOUNT;
    ;WITH best AS (SELECT x.*, ROW_NUMBER() OVER (PARTITION BY x.product_bk ORDER BY x.scd1_as_of_date DESC, x.product_key DESC) AS rk
                     FROM dwh.dim_product x WHERE x.product_key > 0 AND x.product_bk IN (SELECT bk FROM #aff))
    UPDATE d SET d.product_name = b.product_name, d.unit_cost = b.unit_cost, d.list_price = b.list_price, d.status = b.status, d.scd1_as_of_date = b.scd1_as_of_date, d.updated_run_id = @run_id, d.updated_at = SYSUTCDATETIME()
      FROM dwh.dim_product d JOIN best b ON b.product_bk = d.product_bk AND b.rk = 1
     WHERE d.product_key <> b.product_key AND (d.product_name <> b.product_name OR ISNULL(d.unit_cost, N'') <> ISNULL(b.unit_cost, N'') OR ISNULL(d.list_price, N'') <> ISNULL(b.list_price, N'') OR d.status <> b.status);
    SET @n += @@ROWCOUNT;
    COMMIT;
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @n;

    /* ---- 6. RE-KEY facts to the version valid on the order date ------------- */
    EXEC etl.usp_StartStep @job, 'dim_product: re-point facts after late-arriving versions', @step OUTPUT;
    CREATE TABLE #rk (date_key INT NOT NULL);
    BEGIN TRAN;
    UPDATE f SET f.product_key = nd.product_key, f.updated_run_id = @run_id, f.updated_at = SYSUTCDATETIME()
    OUTPUT inserted.order_date_key INTO #rk
      FROM dwh.fact_sales f
      JOIN dwh.dim_product od ON od.product_key = f.product_key
      JOIN #aff a ON a.bk = od.product_bk
      JOIN dwh.dim_date dt ON dt.date_key = f.order_date_key
      JOIN dwh.dim_product nd ON nd.product_bk = od.product_bk AND dt.full_date >= nd.valid_from AND dt.full_date < nd.valid_to
     WHERE nd.product_key <> f.product_key;
    SET @rk = @@ROWCOUNT;
    UPDATE f SET f.product_key = nd.product_key
      FROM dwh.fact_promotion_coverage f
      JOIN dwh.dim_product od ON od.product_key = f.product_key
      JOIN #aff a ON a.bk = od.product_bk
      JOIN dwh.dim_date dt ON dt.date_key = f.date_key
      JOIN dwh.dim_product nd ON nd.product_bk = od.product_bk AND dt.full_date >= nd.valid_from AND dt.full_date < nd.valid_to
     WHERE nd.product_key <> f.product_key;
    INSERT etl.TouchedPeriod (run_id, batch_id, month_start, touch_reason, detail)
    SELECT @run_id, @batch_id, dd.month_start_date, 'SCD2_REKEY', CONCAT(COUNT(*), N' fact rows re-pointed to another product version')
      FROM #rk r JOIN dwh.dim_date dd ON dd.date_key = r.date_key GROUP BY dd.month_start_date;
    COMMIT;
    EXEC etl.usp_EndStep @step, 'SUCCEEDED', @rk;

END
GO
