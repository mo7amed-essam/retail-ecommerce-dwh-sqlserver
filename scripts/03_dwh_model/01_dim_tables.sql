/* =====================================================================
   03_dwh_model / 01_dim_tables.sql
   Conformed dimensions. SCD strategy per attribute is documented inline.

   dim_date            conformed, ROLE-PLAYING (see 03_role_playing_views.sql)
   dim_customer        SCD2 (city,country,segment,loyalty_tier) + SCD1 (name,email,phone)
                       + SCD0 (gender,birth_date,signup_date) + inferred members
   dim_product         SCD2 (category,subcategory,brand) + SCD1 (name,cost,price,status)
                       + SCD0 (sku) + inferred members
   dim_store           SCD1 (region reassignment restates history -> touched months)
   dim_channel / dim_payment_method   small static reference dimensions
   dim_promotion       SCD1
   Validity convention: valid_from <= date < valid_to   (valid_to exclusive, 9999-12-31 = open)
   The FIRST version of a business key starts at 1900-01-01 so any early or late-arriving
   fact always finds a version (best available attributes).
   ===================================================================== */
   USE RetailDWH;
GO

CREATE TABLE dwh.dim_date
(
    date_key          INT          NOT NULL CONSTRAINT PK_dim_date PRIMARY KEY,   -- yyyymmdd
    full_date         DATE         NOT NULL,
    day_of_month      TINYINT      NOT NULL,
    day_name          VARCHAR(10)  NOT NULL,
    day_of_week       TINYINT      NOT NULL,          -- ISO: Monday = 1
    is_weekend        BIT          NOT NULL,
    iso_week          TINYINT      NOT NULL,
    month_number      TINYINT      NOT NULL,
    month_name        VARCHAR(10)  NOT NULL,
    month_start_date  DATE         NOT NULL,
    month_end_date    DATE         NOT NULL,
    month_start_key   INT          NOT NULL,          -- date_key of the first day of the month
    year_month        CHAR(7)      NOT NULL,          -- 2024-03
    quarter_number    TINYINT      NOT NULL,
    year_quarter      CHAR(6)      NOT NULL,          -- 2024Q1
    year_number       SMALLINT     NOT NULL,
    is_month_end      BIT          NOT NULL,
    is_placeholder    BIT          NOT NULL CONSTRAINT DF_dim_date_ph DEFAULT 0   -- 19000101 = Unknown, 99991231 = Not yet occurred
);
GO

CREATE TABLE dwh.dim_customer
(
    customer_key       INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_dim_customer PRIMARY KEY,
    customer_bk        VARCHAR(20)   NOT NULL,                 -- business key (customer_id)
    -- SCD1: overwritten on every version of the key
    first_name         NVARCHAR(100) NOT NULL,
    last_name          NVARCHAR(100) NOT NULL,
    email              NVARCHAR(200) NULL,
    phone              NVARCHAR(50)  NULL,
    -- SCD0: never changes once loaded
    gender             CHAR(1)       NULL,
    birth_date         DATE          NULL,
    signup_date        DATE          NULL,
    -- SCD2: a change creates a new version
    city               NVARCHAR(100) NOT NULL,
    country            NVARCHAR(100) NOT NULL,
    segment            NVARCHAR(50)  NOT NULL,
    loyalty_tier       NVARCHAR(50)  NOT NULL,
    -- versioning
    valid_from         DATE          NOT NULL,
    valid_to           DATE          NOT NULL,
    is_current         BIT           NOT NULL,
    src_effective_date DATE          NULL,                      -- effective date of the source record behind this version
    scd2_hash          VARBINARY(32) NOT NULL,
    scd1_as_of_date    DATE          NOT NULL CONSTRAINT DF_dim_cust_scd1 DEFAULT '19000101',  -- guards against old data overwriting newer SCD1 values
    -- late-arriving dimension support
    is_inferred        BIT           NOT NULL CONSTRAINT DF_dim_cust_inf DEFAULT 0,
    inferred_batch_id  INT           NULL,
    created_run_id     BIGINT        NULL,
    updated_run_id     BIGINT        NULL,
    created_at         DATETIME2(3)  NOT NULL CONSTRAINT DF_dim_cust_c DEFAULT SYSUTCDATETIME(),
    updated_at         DATETIME2(3)  NOT NULL CONSTRAINT DF_dim_cust_u DEFAULT SYSUTCDATETIME()
);
CREATE UNIQUE INDEX UX_dim_customer_current ON dwh.dim_customer(customer_bk) WHERE is_current = 1;
CREATE INDEX IX_dim_customer_bk ON dwh.dim_customer(customer_bk, valid_from);
GO
CREATE TABLE dwh.dim_product
(
    product_key        INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_dim_product PRIMARY KEY,
    product_bk         VARCHAR(20)   NOT NULL,
    sku                VARCHAR(30)   NOT NULL,                 -- SCD0
    -- SCD1: overwritten on every version of the key
    product_name       NVARCHAR(200) NOT NULL,                 -- SCD1
    unit_cost          DECIMAL(12,2) NULL,                     -- SCD1
    list_price         DECIMAL(12,2) NULL,                     -- SCD1
    status             VARCHAR(20)   NOT NULL,                 -- SCD1
    -- SCD2: a change creates a new version
    category           NVARCHAR(100) NOT NULL,                 -- SCD2
    subcategory        NVARCHAR(100) NOT NULL,                 -- SCD2
    brand              NVARCHAR(100) NOT NULL,                 -- SCD2
    -- versioning
    valid_from         DATE          NOT NULL,
    valid_to           DATE          NOT NULL,
    is_current         BIT           NOT NULL,
    src_effective_date DATE          NULL,
    scd2_hash          VARBINARY(32) NOT NULL,
    scd1_as_of_date    DATE          NOT NULL CONSTRAINT DF_dim_prod_scd1 DEFAULT '19000101',
    -- late-arriving dimension support
    is_inferred        BIT           NOT NULL CONSTRAINT DF_dim_prod_inf DEFAULT 0,
    inferred_batch_id  INT           NULL,
    created_run_id     BIGINT        NULL,
    updated_run_id     BIGINT        NULL,
    created_at         DATETIME2(3)  NOT NULL CONSTRAINT DF_dim_prod_c DEFAULT SYSUTCDATETIME(),
    updated_at         DATETIME2(3)  NOT NULL CONSTRAINT DF_dim_prod_u DEFAULT SYSUTCDATETIME()
);
CREATE UNIQUE INDEX UX_dim_product_current ON dwh.dim_product(product_bk) WHERE is_current = 1;
CREATE INDEX IX_dim_product_bk ON dwh.dim_product(product_bk, valid_from);
GO

CREATE TABLE dwh.dim_store
(
    store_key      INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_dim_store PRIMARY KEY,
    store_id       VARCHAR(10)   NOT NULL CONSTRAINT UQ_dim_store_id UNIQUE,
    store_name     NVARCHAR(100) NOT NULL,
    store_type     VARCHAR(20)   NOT NULL,
    city           NVARCHAR(100) NOT NULL,
    country        NVARCHAR(100) NOT NULL,
    region         NVARCHAR(50)  NOT NULL,                     -- SCD1: re-assignment restates history
    open_date      DATE          NULL,
    manager        NVARCHAR(100) NULL,
    created_run_id BIGINT        NULL,
    updated_run_id BIGINT        NULL,
    created_at     DATETIME2(3)  NOT NULL CONSTRAINT DF_dim_store_c DEFAULT SYSUTCDATETIME(),
    updated_at     DATETIME2(3)  NOT NULL CONSTRAINT DF_dim_store_u DEFAULT SYSUTCDATETIME()
);
GO


CREATE TABLE dwh.dim_channel
(
    channel_key   INT         NOT NULL CONSTRAINT PK_dim_channel PRIMARY KEY,
    channel_code  VARCHAR(20) NOT NULL CONSTRAINT UQ_dim_channel_code UNIQUE,
    channel_name  VARCHAR(50) NOT NULL,
    is_digital    BIT         NOT NULL
);
GO

CREATE TABLE dwh.dim_payment_method
(
    payment_method_key  INT         NOT NULL CONSTRAINT PK_dim_payment PRIMARY KEY,
    payment_code        VARCHAR(30) NOT NULL CONSTRAINT UQ_dim_payment_code UNIQUE,
    payment_group       VARCHAR(30) NOT NULL
);
GO

CREATE TABLE dwh.dim_promotion
(
    promotion_key   INT IDENTITY(1,1) NOT NULL CONSTRAINT PK_dim_promotion PRIMARY KEY,
    promotion_id    VARCHAR(10)   NOT NULL CONSTRAINT UQ_dim_promotion_id UNIQUE,
    promotion_name  NVARCHAR(200) NOT NULL,
    promo_type      VARCHAR(30)   NOT NULL,
    discount_pct    DECIMAL(5,2)  NOT NULL,
    start_date      DATE          NOT NULL,
    end_date        DATE          NOT NULL,
    created_run_id  BIGINT        NULL,
    updated_run_id  BIGINT        NULL,
    created_at      DATETIME2(3)  NOT NULL CONSTRAINT DF_dim_promo_c DEFAULT SYSUTCDATETIME(),
    updated_at      DATETIME2(3)  NOT NULL CONSTRAINT DF_dim_promo_u DEFAULT SYSUTCDATETIME()
);
GO
