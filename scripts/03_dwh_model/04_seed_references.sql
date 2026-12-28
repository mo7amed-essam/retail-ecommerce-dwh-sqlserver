/* =====================================================================
   03_dwh_model / 04_seed_reference.sql
   Seeds: dim_date (2023-2026 + 2 placeholder rows), static dimensions and
   the special members every dimension needs:
       key -1  = Unknown   (bad / unmappable reference)
       key -2  = Walk-in customer (anonymous in-store sale)
       key  0  = No promotion
   Idempotent: safe to run more than once.
   ===================================================================== */
USE RetailDWH;
GO

/* ---------------- dim_date ---------------- */
IF NOT EXISTS (SELECT 1 FROM dwh.dim_date)
BEGIN
    ;WITH d AS (
        SELECT CAST('20230101' AS DATE) AS dt
        UNION ALL
        SELECT DATEADD(DAY, 1, dt) FROM d WHERE dt < '20261231'
    )
    INSERT dwh.dim_date (date_key, full_date, day_of_month, day_name, day_of_week, is_weekend, iso_week,
                         month_number, month_name, month_start_date, month_end_date, month_start_key,
                         year_month, quarter_number, year_quarter, year_number, is_month_end, is_placeholder)
    SELECT YEAR(dt) * 10000 + MONTH(dt) * 100 + DAY(dt),
           dt,
           DAY(dt),
           CHOOSE((DATEDIFF(DAY, '19000101', dt) % 7) + 1, 'Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday'),
           (DATEDIFF(DAY, '19000101', dt) % 7) + 1,
           CASE WHEN (DATEDIFF(DAY, '19000101', dt) % 7) + 1 >= 6 THEN 1 ELSE 0 END,
           DATEPART(ISO_WEEK, dt),
           MONTH(dt),
           CHOOSE(MONTH(dt), 'January','February','March','April','May','June','July','August','September','October','November','December'),
           DATEFROMPARTS(YEAR(dt), MONTH(dt), 1),
           EOMONTH(dt),
           YEAR(dt) * 10000 + MONTH(dt) * 100 + 1,
           CONVERT(CHAR(7), dt, 126),
           DATEPART(QUARTER, dt),
           CONCAT(YEAR(dt), 'Q', DATEPART(QUARTER, dt)),
           YEAR(dt),
           CASE WHEN dt = EOMONTH(dt) THEN 1 ELSE 0 END,
           0
    FROM d
    OPTION (MAXRECURSION 2000);

    INSERT dwh.dim_date (date_key, full_date, day_of_month, day_name, day_of_week, is_weekend, iso_week, month_number,
                         month_name, month_start_date, month_end_date, month_start_key, year_month, quarter_number,
                         year_quarter, year_number, is_month_end, is_placeholder)
    VALUES (19000101, '19000101', 1, 'Unknown', 1, 0, 1, 1, 'Unknown', '19000101', '19000131', 19000101, '1900-01', 1, '1900Q1', 1900, 0, 1),
           (99991231, '99991231', 31, 'Not yet',  1, 0, 1, 12, 'Not yet', '99991201', '99991231', 99991201, '9999-12', 4, '9999Q4', 9999, 1, 1);
END
GO

/* ---------------- static dimensions ---------------- */
IF NOT EXISTS (SELECT 1 FROM dwh.dim_channel)
    INSERT dwh.dim_channel (channel_key, channel_code, channel_name, is_digital)
    VALUES (-1, 'UNKNOWN', 'Unknown', 0), (1, 'In-Store', 'In-Store', 0), (2, 'Web', 'Web', 1),
           (3, 'Mobile App', 'Mobile App', 1), (4, 'Marketplace', 'Marketplace', 1);

IF NOT EXISTS (SELECT 1 FROM dwh.dim_payment_method)
    INSERT dwh.dim_payment_method (payment_method_key, payment_code, payment_group)
    VALUES (-1, 'UNKNOWN', 'Unknown'), (1, 'Credit Card', 'Card'), (2, 'Debit Card', 'Card'), (3, 'PayPal', 'Digital Wallet'),
           (4, 'Cash', 'Cash'), (5, 'Gift Card', 'Voucher'), (6, 'Bank Transfer', 'Transfer');
GO

/* ---------------- special members ---------------- */
IF NOT EXISTS (SELECT 1 FROM dwh.dim_customer WHERE customer_key IN (-1, -2))
BEGIN
    SET IDENTITY_INSERT dwh.dim_customer ON;
    INSERT dwh.dim_customer (customer_key, customer_bk, first_name, last_name, email, phone, gender, birth_date, signup_date,
                             city, country, segment, loyalty_tier, valid_from, valid_to, is_current, src_effective_date, scd2_hash)
    VALUES (-1, 'UNKNOWN', 'Unknown', 'Customer', NULL, NULL, NULL, NULL, NULL, 'Unknown', 'Unknown', 'Unknown', 'Unknown', '19000101', '99991231', 1, NULL, 0x00),
           (-2, 'WALKIN',  'Walk-in', 'Customer', NULL, NULL, NULL, NULL, NULL, 'Not captured', 'Not captured', 'Walk-in', 'None', '19000101', '99991231', 1, NULL, 0x00);
    SET IDENTITY_INSERT dwh.dim_customer OFF;
END

IF NOT EXISTS (SELECT 1 FROM dwh.dim_product WHERE product_key = -1)
BEGIN
    SET IDENTITY_INSERT dwh.dim_product ON;
    INSERT dwh.dim_product (product_key, product_bk, sku, product_name, unit_cost, list_price, status, category, subcategory, brand,
                            valid_from, valid_to, is_current, src_effective_date, scd2_hash)
    VALUES (-1, 'UNKNOWN', 'N/A', 'Unknown product', NULL, NULL, 'Unknown', 'Unknown', 'Unknown', 'Unknown', '19000101', '99991231', 1, NULL, 0x00);
    SET IDENTITY_INSERT dwh.dim_product OFF;
END

IF NOT EXISTS (SELECT 1 FROM dwh.dim_store WHERE store_key = -1)
BEGIN
    SET IDENTITY_INSERT dwh.dim_store ON;
    INSERT dwh.dim_store (store_key, store_id, store_name, store_type, city, country, region, open_date, manager)
    VALUES (-1, 'UNKNOWN', 'Unknown store', 'Unknown', 'Unknown', 'Unknown', 'Unknown', NULL, NULL);
    SET IDENTITY_INSERT dwh.dim_store OFF;
END

IF NOT EXISTS (SELECT 1 FROM dwh.dim_promotion WHERE promotion_key IN (-1, 0))
BEGIN
    SET IDENTITY_INSERT dwh.dim_promotion ON;
    INSERT dwh.dim_promotion (promotion_key, promotion_id, promotion_name, promo_type, discount_pct, start_date, end_date)
    VALUES (-1, 'UNKNOWN', 'Unknown promotion', 'Unknown', 0, '19000101', '99991231'),
           (0,  'NONE',    'No promotion',      'None',    0, '19000101', '99991231');
    SET IDENTITY_INSERT dwh.dim_promotion OFF;
END
GO
