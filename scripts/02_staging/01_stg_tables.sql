/* =====================================================================
   02_staging / 01_stg_tables.sql
   Raw landing tables. Every CSV column is NVARCHAR (we never let the load
   fail on a bad value - bad values are caught by the DQ engine instead).
   stg_tables:
     stg.customers  -> Customers.csv


   Per table:
     stg_row_id      identity, = file order of a fresh file load
     batch_id        which quarterly batch the row belongs to
     source_file     CSV file name
     file_row_seq    1-based position of the row inside its file
     business_key    = src_rec_id (source system record id, survives corruption/re-send)
     row_hash        SHA2-256 over all CSV columns (exact-duplicate detection / safe-Null comparison)
     is_retry        1 = row re-injected from dq.Quarantine (dependency retry)
     quarantine_id   origin quarantine row of a retry row
     dq_status       PENDING -> VALID | REJECTED   (set by the DQ engine)

   BULK INSERT targets a VIEW (stg.vw_<entity>_csv) that exposes exactly the
   CSV columns, so the metadata columns get their defaults.
   ===================================================================== */
   USE RetailDWH;
GO

CREATE TABLE stg.customers
(
    stg_row_id         BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_stg_customers PRIMARY KEY,
    customer_id        NVARCHAR(400) NULL,
    first_name         NVARCHAR(400) NULL,
    last_name          NVARCHAR(400) NULL,
    email              NVARCHAR(400) NULL,
    phone              NVARCHAR(400) NULL,
    gender             NVARCHAR(400) NULL,
    birth_date         NVARCHAR(400) NULL,
    signup_date        NVARCHAR(400) NULL,
    city               NVARCHAR(400) NULL,
    country            NVARCHAR(400) NULL,
    segment            NVARCHAR(400) NULL,
    loyalty_tier       NVARCHAR(400) NULL,
    effective_date     NVARCHAR(400) NULL,
    src_rec_id         NVARCHAR(400) NULL,
    --METADATA COLUMN FOR LINEAGE AND AUDITING
    batch_id           INT           NULL,
    source_file        NVARCHAR(200) NULL,
    file_row_seq       INT           NULL,
    business_key       NVARCHAR(200) NULL,
    row_hash           VARBINARY(32) NULL,
    is_retry           BIT           NOT NULL CONSTRAINT DF_stg_customers_retry DEFAULT 0,
    quarantine_id      BIGINT        NULL,
    dq_status          VARCHAR(10)   NOT NULL CONSTRAINT DF_stg_customers_dq DEFAULT 'PENDING',
    loaded_at          DATETIME2(3)  NOT NULL CONSTRAINT DF_stg_customers_at DEFAULT SYSUTCDATETIME()
);
GO
CREATE VIEW stg.vw_customers_csv AS
SELECT customer_id, first_name, last_name, email, phone, gender, birth_date, signup_date, city, country, segment, loyalty_tier, effective_date, src_rec_id
FROM stg.customers;
GO

CREATE TABLE stg.products
(
    stg_row_id         BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_stg_products PRIMARY KEY,
    product_id         NVARCHAR(400) NULL,
    sku                NVARCHAR(400) NULL,
    product_name       NVARCHAR(400) NULL,
    category           NVARCHAR(400) NULL,
    subcategory        NVARCHAR(400) NULL,
    brand              NVARCHAR(400) NULL,
    unit_cost          NVARCHAR(400) NULL,
    list_price         NVARCHAR(400) NULL,
    status             NVARCHAR(400) NULL,
    effective_date     NVARCHAR(400) NULL,
    src_rec_id         NVARCHAR(400) NULL,
    batch_id           INT           NULL,
    source_file        NVARCHAR(200) NULL,
    file_row_seq       INT           NULL,
    business_key       NVARCHAR(200) NULL,
    row_hash           VARBINARY(32) NULL,
    is_retry           BIT           NOT NULL CONSTRAINT DF_stg_products_retry DEFAULT 0,
    quarantine_id      BIGINT        NULL,
    dq_status          VARCHAR(10)   NOT NULL CONSTRAINT DF_stg_products_dq DEFAULT 'PENDING',
    loaded_at          DATETIME2(3)  NOT NULL CONSTRAINT DF_stg_products_at DEFAULT SYSUTCDATETIME()
);
GO
CREATE VIEW stg.vw_products_csv AS
SELECT product_id, sku, product_name, category, subcategory, brand, unit_cost, list_price, status, effective_date, src_rec_id
FROM stg.products;
GO

CREATE TABLE stg.stores
(
    stg_row_id         BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_stg_stores PRIMARY KEY,
    store_id           NVARCHAR(400) NULL,
    store_name         NVARCHAR(400) NULL,
    store_type         NVARCHAR(400) NULL,
    city               NVARCHAR(400) NULL,
    country            NVARCHAR(400) NULL,
    region             NVARCHAR(400) NULL,
    open_date          NVARCHAR(400) NULL,
    manager            NVARCHAR(400) NULL,
    src_rec_id         NVARCHAR(400) NULL,
    batch_id           INT           NULL,
    source_file        NVARCHAR(200) NULL,
    file_row_seq       INT           NULL,
    business_key       NVARCHAR(200) NULL,
    row_hash           VARBINARY(32) NULL,
    is_retry           BIT           NOT NULL CONSTRAINT DF_stg_stores_retry DEFAULT 0,
    quarantine_id      BIGINT        NULL,
    dq_status          VARCHAR(10)   NOT NULL CONSTRAINT DF_stg_stores_dq DEFAULT 'PENDING',
    loaded_at          DATETIME2(3)  NOT NULL CONSTRAINT DF_stg_stores_at DEFAULT SYSUTCDATETIME()
);
GO
CREATE VIEW stg.vw_stores_csv AS
SELECT store_id, store_name, store_type, city, country, region, open_date, manager, src_rec_id
FROM stg.stores;
GO

CREATE TABLE stg.promotions
(
    stg_row_id         BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_stg_promotions PRIMARY KEY,
    promotion_id       NVARCHAR(400) NULL,
    promotion_name     NVARCHAR(400) NULL,
    promo_type         NVARCHAR(400) NULL,
    discount_pct       NVARCHAR(400) NULL,
    start_date         NVARCHAR(400) NULL,
    end_date           NVARCHAR(400) NULL,
    src_rec_id         NVARCHAR(400) NULL,
    batch_id           INT           NULL,
    source_file        NVARCHAR(200) NULL,
    file_row_seq       INT           NULL,
    business_key       NVARCHAR(200) NULL,
    row_hash           VARBINARY(32) NULL,
    is_retry           BIT           NOT NULL CONSTRAINT DF_stg_promotions_retry DEFAULT 0,
    quarantine_id      BIGINT        NULL,
    dq_status          VARCHAR(10)   NOT NULL CONSTRAINT DF_stg_promotions_dq DEFAULT 'PENDING',
    loaded_at          DATETIME2(3)  NOT NULL CONSTRAINT DF_stg_promotions_at DEFAULT SYSUTCDATETIME()
);
GO
CREATE VIEW stg.vw_promotions_csv AS
SELECT promotion_id, promotion_name, promo_type, discount_pct, start_date, end_date, src_rec_id
FROM stg.promotions;
GO

CREATE TABLE stg.promotion_coverage
(
    stg_row_id         BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_stg_promotion_coverage PRIMARY KEY,
    promotion_id       NVARCHAR(400) NULL,
    product_id         NVARCHAR(400) NULL,
    store_id           NVARCHAR(400) NULL,
    coverage_start     NVARCHAR(400) NULL,
    coverage_end       NVARCHAR(400) NULL,
    src_rec_id         NVARCHAR(400) NULL,
    batch_id           INT           NULL,
    source_file        NVARCHAR(200) NULL,
    file_row_seq       INT           NULL,
    business_key       NVARCHAR(200) NULL,
    row_hash           VARBINARY(32) NULL,
    is_retry           BIT           NOT NULL CONSTRAINT DF_stg_promotion_coverage_retry DEFAULT 0,
    quarantine_id      BIGINT        NULL,
    dq_status          VARCHAR(10)   NOT NULL CONSTRAINT DF_stg_promotion_coverage_dq DEFAULT 'PENDING',
    loaded_at          DATETIME2(3)  NOT NULL CONSTRAINT DF_stg_promotion_coverage_at DEFAULT SYSUTCDATETIME()
);
GO
CREATE VIEW stg.vw_promotion_coverage_csv AS
SELECT promotion_id, product_id, store_id, coverage_start, coverage_end, src_rec_id
FROM stg.promotion_coverage;
GO

CREATE TABLE stg.orders
(
    stg_row_id         BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_stg_orders PRIMARY KEY,
    order_id           NVARCHAR(400) NULL,
    customer_id        NVARCHAR(400) NULL,
    store_id           NVARCHAR(400) NULL,
    channel            NVARCHAR(400) NULL,
    payment_method     NVARCHAR(400) NULL,
    promotion_id       NVARCHAR(400) NULL,
    order_date         NVARCHAR(400) NULL,
    src_rec_id         NVARCHAR(400) NULL,
    batch_id           INT           NULL,
    source_file        NVARCHAR(200) NULL,
    file_row_seq       INT           NULL,
    business_key       NVARCHAR(200) NULL,
    row_hash           VARBINARY(32) NULL,
    is_retry           BIT           NOT NULL CONSTRAINT DF_stg_orders_retry DEFAULT 0,
    quarantine_id      BIGINT        NULL,
    dq_status          VARCHAR(10)   NOT NULL CONSTRAINT DF_stg_orders_dq DEFAULT 'PENDING',
    loaded_at          DATETIME2(3)  NOT NULL CONSTRAINT DF_stg_orders_at DEFAULT SYSUTCDATETIME()
);
GO
CREATE VIEW stg.vw_orders_csv AS
SELECT order_id, customer_id, store_id, channel, payment_method, promotion_id, order_date, src_rec_id
FROM stg.orders;
GO

CREATE TABLE stg.order_lines
(
    stg_row_id         BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_stg_order_lines PRIMARY KEY,
    order_id           NVARCHAR(400) NULL,
    line_no            NVARCHAR(400) NULL,
    product_id         NVARCHAR(400) NULL,
    quantity           NVARCHAR(400) NULL,
    unit_price         NVARCHAR(400) NULL,
    discount_amount    NVARCHAR(400) NULL,
    src_rec_id         NVARCHAR(400) NULL,
    batch_id           INT           NULL,
    source_file        NVARCHAR(200) NULL,
    file_row_seq       INT           NULL,
    business_key       NVARCHAR(200) NULL,
    row_hash           VARBINARY(32) NULL,
    is_retry           BIT           NOT NULL CONSTRAINT DF_stg_order_lines_retry DEFAULT 0,
    quarantine_id      BIGINT        NULL,
    dq_status          VARCHAR(10)   NOT NULL CONSTRAINT DF_stg_order_lines_dq DEFAULT 'PENDING',
    loaded_at          DATETIME2(3)  NOT NULL CONSTRAINT DF_stg_order_lines_at DEFAULT SYSUTCDATETIME()
);
GO
CREATE VIEW stg.vw_order_lines_csv AS
SELECT order_id, line_no, product_id, quantity, unit_price, discount_amount, src_rec_id
FROM stg.order_lines;
GO

CREATE TABLE stg.order_events
(
    stg_row_id         BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_stg_order_events PRIMARY KEY,
    order_id           NVARCHAR(400) NULL,
    event_type         NVARCHAR(400) NULL,
    event_ts           NVARCHAR(400) NULL,
    src_rec_id         NVARCHAR(400) NULL,
    batch_id           INT           NULL,
    source_file        NVARCHAR(200) NULL,
    file_row_seq       INT           NULL,
    business_key       NVARCHAR(200) NULL,
    row_hash           VARBINARY(32) NULL,
    is_retry           BIT           NOT NULL CONSTRAINT DF_stg_order_events_retry DEFAULT 0,
    quarantine_id      BIGINT        NULL,
    dq_status          VARCHAR(10)   NOT NULL CONSTRAINT DF_stg_order_events_dq DEFAULT 'PENDING',
    loaded_at          DATETIME2(3)  NOT NULL CONSTRAINT DF_stg_order_events_at DEFAULT SYSUTCDATETIME()
);
GO
CREATE VIEW stg.vw_order_events_csv AS
SELECT order_id, event_type, event_ts, src_rec_id
FROM stg.order_events;
GO

CREATE TABLE stg.manifest_raw
(
    file_name              NVARCHAR(200) NULL,
    expected_rows          NVARCHAR(50)  NULL,
    expected_control_total NVARCHAR(50)  NULL
);
GO
