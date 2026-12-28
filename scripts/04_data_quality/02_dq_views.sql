/* =====================================================================
   04_data_quality / 02_dq_views.sql
   "Known reference" views used by referential rules. A parent is KNOWN when
   it is already in the warehouse OR it is VALID in the current staging batch.
   (Inferred members do NOT count as known customers/products: they are
   placeholders waiting for the real record.)
   ===================================================================== */
USE RetailDWH;
GO
CREATE OR ALTER VIEW dq.vw_known_store AS
    SELECT CAST(store_id AS NVARCHAR(50)) AS store_id, CAST(store_type AS NVARCHAR(50)) AS store_type
      FROM stg.stores WHERE dq_status = 'VALID'
    UNION
    SELECT CAST(store_id AS NVARCHAR(50)), CAST(store_type AS NVARCHAR(50)) FROM dwh.dim_store WHERE store_key > 0;
GO
CREATE OR ALTER VIEW dq.vw_known_product AS
    SELECT CAST(product_id AS NVARCHAR(50)) AS product_id, TRY_CAST(list_price AS DECIMAL(12,2)) AS list_price
      FROM stg.products WHERE dq_status = 'VALID'
    UNION
    SELECT CAST(product_bk AS NVARCHAR(50)), list_price FROM dwh.dim_product WHERE product_key > 0 AND is_inferred = 0 AND is_current = 1;
GO
CREATE OR ALTER VIEW dq.vw_known_customer AS
    SELECT CAST(customer_id AS NVARCHAR(50)) AS customer_id FROM stg.customers WHERE dq_status = 'VALID'
    UNION
    SELECT CAST(customer_bk AS NVARCHAR(50)) FROM dwh.dim_customer WHERE customer_key > 0 AND is_inferred = 0;
GO
CREATE OR ALTER VIEW dq.vw_known_promotion AS
    SELECT CAST(promotion_id AS NVARCHAR(50)) AS promotion_id,
           TRY_CONVERT(DATE, start_date, 23) AS start_date, TRY_CONVERT(DATE, end_date, 23) AS end_date
      FROM stg.promotions WHERE dq_status = 'VALID'
    UNION
    SELECT CAST(promotion_id AS NVARCHAR(50)), start_date, end_date FROM dwh.dim_promotion WHERE promotion_key > 0;
GO
CREATE OR ALTER VIEW dq.vw_known_order AS
    SELECT CAST(order_id AS NVARCHAR(50)) AS order_id, TRY_CONVERT(DATE, order_date, 23) AS order_date
      FROM stg.orders WHERE dq_status = 'VALID'
    UNION
    SELECT CAST(a.order_id AS NVARCHAR(50)), d.full_date
      FROM dwh.fact_order_fulfillment_acc a JOIN dwh.dim_date d ON d.date_key = a.order_date_key;
GO
