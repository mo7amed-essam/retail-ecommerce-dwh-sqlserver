/* =====================================================================
   03_dwh_model / 02_fact_tables.sql
   1. fact_sales                     TRANSACTIONAL   grain: one order line
   2. fact_customer_monthly_snapshot PERIODIC SNAPSHOT grain: customer x month (dense after first order)
   3. fact_order_fulfillment_acc     ACCUMULATING SNAPSHOT grain: one order (5 role-playing dates)
   4. fact_promotion_coverage        FACTLESS        grain: date x product x store x promotion
   5. fact_sales_monthly_agg         AGGREGATE       grain: month x category x region x channel
   ===================================================================== */
USE RetailDWH;
GO

CREATE TABLE dwh.fact_sales
(
    sales_key           BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_fact_sales PRIMARY KEY,
    order_id            VARCHAR(20)   NOT NULL,                 -- degenerate dimension
    line_no             INT           NOT NULL,                 -- degenerate dimension
    order_date_key      INT           NOT NULL CONSTRAINT FK_fs_date  REFERENCES dwh.dim_date(date_key),
    customer_key        INT           NOT NULL CONSTRAINT FK_fs_cust  REFERENCES dwh.dim_customer(customer_key),
    product_key         INT           NOT NULL CONSTRAINT FK_fs_prod  REFERENCES dwh.dim_product(product_key),
    store_key           INT           NOT NULL CONSTRAINT FK_fs_store REFERENCES dwh.dim_store(store_key),
    channel_key         INT           NOT NULL CONSTRAINT FK_fs_chan  REFERENCES dwh.dim_channel(channel_key),
    payment_method_key  INT           NOT NULL CONSTRAINT FK_fs_pay   REFERENCES dwh.dim_payment_method(payment_method_key),
    promotion_key       INT           NOT NULL CONSTRAINT FK_fs_promo REFERENCES dwh.dim_promotion(promotion_key),
    quantity            INT           NOT NULL,
    unit_price          DECIMAL(12,2) NOT NULL,
    gross_amount        DECIMAL(14,2) NOT NULL,
    discount_amount     DECIMAL(14,2) NOT NULL,
    net_amount          DECIMAL(14,2) NOT NULL,
    unit_cost           DECIMAL(12,2) NOT NULL,
    cost_amount         DECIMAL(14,2) NOT NULL,
    margin_amount       DECIMAL(14,2) NOT NULL,
    is_late_arriving    BIT           NOT NULL CONSTRAINT DF_fs_late DEFAULT 0,   -- order_date earlier than the batch period it arrived in
    arrival_batch_id    INT           NOT NULL,
    last_batch_id       INT           NOT NULL,
    row_hash            VARBINARY(32) NOT NULL,
    created_run_id      BIGINT        NOT NULL,
    updated_run_id      BIGINT        NULL,
    created_at          DATETIME2(3)  NOT NULL CONSTRAINT DF_fs_c DEFAULT SYSUTCDATETIME(),
    updated_at          DATETIME2(3)  NOT NULL CONSTRAINT DF_fs_u DEFAULT SYSUTCDATETIME(),
    CONSTRAINT UQ_fact_sales_nk UNIQUE (order_id, line_no)
);
CREATE INDEX IX_fs_date ON dwh.fact_sales(order_date_key) INCLUDE (customer_key, product_key, store_key, channel_key, net_amount);
CREATE INDEX IX_fs_cust ON dwh.fact_sales(customer_key);
CREATE INDEX IX_fs_prod ON dwh.fact_sales(product_key);
CREATE INDEX IX_fs_store ON dwh.fact_sales(store_key);
GO

CREATE TABLE dwh.fact_order_fulfillment_acc
(
    order_fulfillment_key  BIGINT IDENTITY(1,1) NOT NULL CONSTRAINT PK_fact_acc PRIMARY KEY,
    order_id               VARCHAR(20)  NOT NULL CONSTRAINT UQ_fact_acc_order UNIQUE,
    customer_key           INT NOT NULL CONSTRAINT FK_acc_cust  REFERENCES dwh.dim_customer(customer_key),
    store_key              INT NOT NULL CONSTRAINT FK_acc_store REFERENCES dwh.dim_store(store_key),
    channel_key            INT NOT NULL CONSTRAINT FK_acc_chan  REFERENCES dwh.dim_channel(channel_key),
    payment_method_key     INT NOT NULL CONSTRAINT FK_acc_pay   REFERENCES dwh.dim_payment_method(payment_method_key),
    promotion_key          INT NOT NULL CONSTRAINT FK_acc_promo REFERENCES dwh.dim_promotion(promotion_key),
    -- ROLE-PLAYING date keys (one dim_date, six roles). 99991231 = milestone not reached yet
    order_date_key         INT NOT NULL CONSTRAINT FK_acc_d_order    REFERENCES dwh.dim_date(date_key),
    payment_date_key       INT NOT NULL CONSTRAINT FK_acc_d_pay      REFERENCES dwh.dim_date(date_key) CONSTRAINT DF_acc_dpay DEFAULT 99991231,
    ship_date_key          INT NOT NULL CONSTRAINT FK_acc_d_ship     REFERENCES dwh.dim_date(date_key) CONSTRAINT DF_acc_dship DEFAULT 99991231,
    delivery_date_key      INT NOT NULL CONSTRAINT FK_acc_d_deliv    REFERENCES dwh.dim_date(date_key) CONSTRAINT DF_acc_ddel DEFAULT 99991231,
    return_date_key        INT NOT NULL CONSTRAINT FK_acc_d_return   REFERENCES dwh.dim_date(date_key) CONSTRAINT DF_acc_dret DEFAULT 99991231,
    cancel_date_key        INT NOT NULL CONSTRAINT FK_acc_d_cancel   REFERENCES dwh.dim_date(date_key) CONSTRAINT DF_acc_dcan DEFAULT 99991231,
    placed_ts              DATETIME2(0) NOT NULL,
    paid_ts                DATETIME2(0) NULL,
    shipped_ts             DATETIME2(0) NULL,
    delivered_ts           DATETIME2(0) NULL,
    returned_ts            DATETIME2(0) NULL,
    cancelled_ts           DATETIME2(0) NULL,
    current_status         VARCHAR(20)  NOT NULL CONSTRAINT DF_acc_status DEFAULT 'Placed',
    line_count             INT          NOT NULL CONSTRAINT DF_acc_lines DEFAULT 0,
    order_net_amount       DECIMAL(14,2) NOT NULL CONSTRAINT DF_acc_net DEFAULT 0,
    hours_order_to_payment DECIMAL(10,2) NULL,
    hours_payment_to_ship  DECIMAL(10,2) NULL,
    hours_ship_to_delivery DECIMAL(10,2) NULL,
    hours_order_to_delivery DECIMAL(10,2) NULL,
    is_late_arriving       BIT          NOT NULL CONSTRAINT DF_acc_late DEFAULT 0,
    arrival_batch_id       INT          NOT NULL,
    last_event_batch_id    INT          NULL,
    created_run_id         BIGINT       NOT NULL,
    updated_run_id         BIGINT       NULL,
    created_at             DATETIME2(3) NOT NULL CONSTRAINT DF_acc_c DEFAULT SYSUTCDATETIME(),
    updated_at             DATETIME2(3) NOT NULL CONSTRAINT DF_acc_u DEFAULT SYSUTCDATETIME(),
    CONSTRAINT CK_acc_status CHECK (current_status IN ('Placed','Paid','Shipped','Delivered','Returned','Cancelled'))
);
CREATE INDEX IX_acc_cust ON dwh.fact_order_fulfillment_acc(customer_key);
CREATE INDEX IX_acc_orderdate ON dwh.fact_order_fulfillment_acc(order_date_key);
GO

CREATE TABLE dwh.fact_customer_monthly_snapshot
(
    snapshot_month_key      INT NOT NULL CONSTRAINT FK_snap_month REFERENCES dwh.dim_date(date_key),   -- first day of month
    customer_key            INT NOT NULL CONSTRAINT FK_snap_cust  REFERENCES dwh.dim_customer(customer_key), -- version valid at month end
    orders_in_month         INT           NOT NULL,       -- additive
    units_in_month          INT           NOT NULL,       -- additive
    net_sales_in_month      DECIMAL(14,2) NOT NULL,       -- additive
    margin_in_month         DECIMAL(14,2) NOT NULL,       -- additive
    lifetime_orders         INT           NOT NULL,       -- semi-additive (balance): never sum across months
    lifetime_net_sales      DECIMAL(16,2) NOT NULL,       -- semi-additive
    months_since_last_order INT           NOT NULL,       -- non-additive
    is_active_in_month      BIT           NOT NULL,
    lifecycle_status        VARCHAR(10)   NOT NULL,       -- New | Active | At Risk | Lapsed
    built_run_id            BIGINT        NOT NULL,
    built_at                DATETIME2(3)  NOT NULL CONSTRAINT DF_snap_at DEFAULT SYSUTCDATETIME(),
    CONSTRAINT PK_fact_snapshot PRIMARY KEY (snapshot_month_key, customer_key)
);
CREATE INDEX IX_snap_cust ON dwh.fact_customer_monthly_snapshot(customer_key);
GO

CREATE TABLE dwh.fact_promotion_coverage                    -- FACTLESS: the row itself is the fact
(
    date_key        INT NOT NULL CONSTRAINT FK_pc_date  REFERENCES dwh.dim_date(date_key),
    product_key     INT NOT NULL CONSTRAINT FK_pc_prod  REFERENCES dwh.dim_product(product_key),
    store_key       INT NOT NULL CONSTRAINT FK_pc_store REFERENCES dwh.dim_store(store_key),
    promotion_key   INT NOT NULL CONSTRAINT FK_pc_promo REFERENCES dwh.dim_promotion(promotion_key),
    created_run_id  BIGINT NOT NULL,
    CONSTRAINT PK_fact_promo_cov PRIMARY KEY (date_key, product_key, store_key, promotion_key)
);
CREATE INDEX IX_pc_prod ON dwh.fact_promotion_coverage(product_key, store_key, date_key);
GO

CREATE TABLE dwh.fact_sales_monthly_agg                      -- AGGREGATE rolled up from fact_sales
(
    month_start_date_key INT          NOT NULL CONSTRAINT FK_agg_month REFERENCES dwh.dim_date(date_key),
    category             NVARCHAR(100) NOT NULL,              -- from dim_product (SCD2 version at sale time)
    region               NVARCHAR(50)  NOT NULL,              -- from dim_store (SCD1: restatement => rebuild)
    channel_key          INT          NOT NULL CONSTRAINT FK_agg_chan REFERENCES dwh.dim_channel(channel_key),
    order_lines          INT           NOT NULL,
    units                INT           NOT NULL,
    gross_amount         DECIMAL(16,2) NOT NULL,
    discount_amount      DECIMAL(16,2) NOT NULL,
    net_amount           DECIMAL(16,2) NOT NULL,
    cost_amount          DECIMAL(16,2) NOT NULL,
    margin_amount        DECIMAL(16,2) NOT NULL,
    refreshed_run_id     BIGINT        NOT NULL,
    refreshed_at         DATETIME2(3)  NOT NULL CONSTRAINT DF_agg_at DEFAULT SYSUTCDATETIME(),
    CONSTRAINT PK_fact_agg PRIMARY KEY (month_start_date_key, category, region, channel_key)
);
GO
