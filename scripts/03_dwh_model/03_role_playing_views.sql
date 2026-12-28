/* =====================================================================
   03_dwh_model / 03_role_playing_views.sql
   ROLE-PLAYING DIMENSION: one physical dwh.dim_date, many logical roles.
   The accumulating snapshot carries 6 date keys (order, payment, ship,
   delivery, return, cancel) and the periodic snapshot a month key. Each
   role gets a view with role-prefixed column names so BI tools / queries
   can join the same table several times without alias confusion.
   ===================================================================== */
USE RetailDWH;
GO

CREATE VIEW dwh.vw_dim_order_date AS
SELECT
    date_key AS order_date_key,
    full_date AS order_date,
    day_name AS order_day_name,
    day_of_week AS order_day_of_week,
    is_weekend AS order_is_weekend,
    iso_week AS order_iso_week,
    month_number AS order_month_number,
    month_name AS order_month_name,
    year_month AS order_year_month,
    quarter_number AS order_quarter_number,
    year_quarter AS order_year_quarter,
    year_number AS order_year,
    is_placeholder AS order_is_placeholder
FROM dwh.dim_date;
GO

CREATE VIEW dwh.vw_dim_payment_date AS
SELECT
    date_key AS payment_date_key,
    full_date AS payment_date,
    day_name AS payment_day_name,
    day_of_week AS payment_day_of_week,
    is_weekend AS payment_is_weekend,
    iso_week AS payment_iso_week,
    month_number AS payment_month_number,
    month_name AS payment_month_name,
    year_month AS payment_year_month,
    quarter_number AS payment_quarter_number,
    year_quarter AS payment_year_quarter,
    year_number AS payment_year,
    is_placeholder AS payment_is_placeholder
FROM dwh.dim_date;
GO

CREATE VIEW dwh.vw_dim_ship_date AS
SELECT
    date_key AS ship_date_key,
    full_date AS ship_date,
    day_name AS ship_day_name,
    day_of_week AS ship_day_of_week,
    is_weekend AS ship_is_weekend,
    iso_week AS ship_iso_week,
    month_number AS ship_month_number,
    month_name AS ship_month_name,
    year_month AS ship_year_month,
    quarter_number AS ship_quarter_number,
    year_quarter AS ship_year_quarter,
    year_number AS ship_year,
    is_placeholder AS ship_is_placeholder
FROM dwh.dim_date;
GO

CREATE VIEW dwh.vw_dim_delivery_date AS
SELECT
    date_key AS delivery_date_key,
    full_date AS delivery_date,
    day_name AS delivery_day_name,
    day_of_week AS delivery_day_of_week,
    is_weekend AS delivery_is_weekend,
    iso_week AS delivery_iso_week,
    month_number AS delivery_month_number,
    month_name AS delivery_month_name,
    year_month AS delivery_year_month,
    quarter_number AS delivery_quarter_number,
    year_quarter AS delivery_year_quarter,
    year_number AS delivery_year,
    is_placeholder AS delivery_is_placeholder
FROM dwh.dim_date;
GO

CREATE VIEW dwh.vw_dim_return_date AS
SELECT
    date_key AS return_date_key,
    full_date AS return_date,
    day_name AS return_day_name,
    day_of_week AS return_day_of_week,
    is_weekend AS return_is_weekend,
    iso_week AS return_iso_week,
    month_number AS return_month_number,
    month_name AS return_month_name,
    year_month AS return_year_month,
    quarter_number AS return_quarter_number,
    year_quarter AS return_year_quarter,
    year_number AS return_year,
    is_placeholder AS return_is_placeholder
FROM dwh.dim_date;
GO

CREATE VIEW dwh.vw_dim_cancel_date AS
SELECT
    date_key AS cancel_date_key,
    full_date AS cancel_date,
    day_name AS cancel_day_name,
    day_of_week AS cancel_day_of_week,
    is_weekend AS cancel_is_weekend,
    iso_week AS cancel_iso_week,
    month_number AS cancel_month_number,
    month_name AS cancel_month_name,
    year_month AS cancel_year_month,
    quarter_number AS cancel_quarter_number,
    year_quarter AS cancel_year_quarter,
    year_number AS cancel_year,
    is_placeholder AS cancel_is_placeholder
FROM dwh.dim_date;
GO

CREATE VIEW dwh.vw_dim_snapshot_month_date AS
SELECT
    date_key AS snapshot_month_date_key,
    full_date AS snapshot_month_date,
    day_name AS snapshot_month_day_name,
    day_of_week AS snapshot_month_day_of_week,
    is_weekend AS snapshot_month_is_weekend,
    iso_week AS snapshot_month_iso_week,
    month_number AS snapshot_month_month_number,
    month_name AS snapshot_month_month_name,
    year_month AS snapshot_month_year_month,
    quarter_number AS snapshot_month_quarter_number,
    year_quarter AS snapshot_month_year_quarter,
    year_number AS snapshot_month_year,
    is_placeholder AS snapshot_month_is_placeholder
FROM dwh.dim_date;
GO
