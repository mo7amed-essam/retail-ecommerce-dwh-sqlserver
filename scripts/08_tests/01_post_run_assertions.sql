/* =====================================================================
   08_tests / 01_post_run_assertions.sql
   Self-checking tests. Every row returned with passed = 0 is a defect.
   Run after etl.usp_run_all_batches.
   ===================================================================== */
USE RetailDWH;
GO
SELECT * FROM (
    SELECT 'all 12 batches LOADED' AS test_name, CASE WHEN (SELECT COUNT(*) FROM etl.BatchControl WHERE batch_status = 'LOADED') = 12 THEN 1 ELSE 0 END AS passed
    UNION ALL SELECT 'no batch is left FAILED or RUNNING', CASE WHEN NOT EXISTS (SELECT 1 FROM etl.BatchControl WHERE batch_status IN ('FAILED','RUNNING')) THEN 1 ELSE 0 END
    UNION ALL SELECT 'every run has all 8 jobs', CASE WHEN NOT EXISTS (SELECT 1 FROM etl.PipelineRunLog r WHERE r.run_status LIKE 'SUCCEEDED%' AND (SELECT COUNT(*) FROM etl.JobRunLog j WHERE j.run_id = r.run_id) <> 8) THEN 1 ELSE 0 END
    UNION ALL SELECT 'every job has at least one step', CASE WHEN NOT EXISTS (SELECT 1 FROM etl.JobRunLog j WHERE NOT EXISTS (SELECT 1 FROM etl.StepRunLog s WHERE s.job_run_id = j.job_run_id)) THEN 1 ELSE 0 END
    UNION ALL SELECT 'no blocking reconciliation failure in a successful run', CASE WHEN NOT EXISTS (SELECT 1 FROM dq.ReconciliationResult x JOIN etl.PipelineRunLog r ON r.run_id = x.run_id WHERE r.run_status LIKE 'SUCCEEDED%' AND x.recon_status = 'FAIL' AND x.is_blocking = 1) THEN 1 ELSE 0 END
    UNION ALL SELECT 'fact_sales has no duplicate order line', CASE WHEN NOT EXISTS (SELECT order_id, line_no FROM dwh.fact_sales GROUP BY order_id, line_no HAVING COUNT(*) > 1) THEN 1 ELSE 0 END
    UNION ALL SELECT 'fact_sales net = gross - discount', CASE WHEN NOT EXISTS (SELECT 1 FROM dwh.fact_sales WHERE net_amount <> gross_amount - discount_amount) THEN 1 ELSE 0 END
    UNION ALL SELECT 'no fact with quantity <= 0 or price <= 0 (bad data never reached the DWH)', CASE WHEN NOT EXISTS (SELECT 1 FROM dwh.fact_sales WHERE quantity <= 0 OR unit_price <= 0 OR discount_amount < 0) THEN 1 ELSE 0 END
    UNION ALL SELECT 'every customer has exactly one current version', CASE WHEN NOT EXISTS (SELECT customer_bk FROM dwh.dim_customer WHERE customer_key > 0 GROUP BY customer_bk HAVING SUM(CAST(is_current AS INT)) <> 1) THEN 1 ELSE 0 END
    UNION ALL SELECT 'no overlapping SCD2 customer versions', CASE WHEN NOT EXISTS (SELECT 1 FROM dwh.dim_customer a JOIN dwh.dim_customer b ON a.customer_bk = b.customer_bk AND a.customer_key < b.customer_key AND a.valid_from < b.valid_to AND b.valid_from < a.valid_to WHERE a.customer_key > 0) THEN 1 ELSE 0 END
    UNION ALL SELECT 'accumulating snapshot: delivered orders have a delivery date key', CASE WHEN NOT EXISTS (SELECT 1 FROM dwh.fact_order_fulfillment_acc WHERE delivered_ts IS NOT NULL AND delivery_date_key = 99991231) THEN 1 ELSE 0 END
    UNION ALL SELECT 'aggregate = detail (net amount)', CASE WHEN (SELECT SUM(net_amount) FROM dwh.fact_sales) = (SELECT SUM(net_amount) FROM dwh.fact_sales_monthly_agg) THEN 1 ELSE 0 END
    UNION ALL SELECT 'snapshot net = detail net for known customers', CASE WHEN (SELECT SUM(net_amount) FROM dwh.fact_sales WHERE customer_key > 0) = (SELECT SUM(net_sales_in_month) FROM dwh.fact_customer_monthly_snapshot) THEN 1 ELSE 0 END
    UNION ALL SELECT 'snapshot lifetime_orders of the last month = orders of known customers', CASE WHEN (SELECT SUM(lifetime_orders) FROM dwh.fact_customer_monthly_snapshot WHERE snapshot_month_key = 20251201) = (SELECT COUNT(DISTINCT f.order_id) FROM dwh.fact_sales f WHERE f.customer_key > 0) THEN 1 ELSE 0 END
    UNION ALL SELECT 'no quarantine row left in a transient state (OPEN rows must be explainable)', CASE WHEN NOT EXISTS (SELECT 1 FROM dq.Quarantine WHERE status = 'OPEN' AND error_class = 'DEPENDENCY' AND retry_attempts >= max_attempts) THEN 1 ELSE 0 END
    UNION ALL SELECT 'quarantine payload is valid JSON', CASE WHEN NOT EXISTS (SELECT 1 FROM dq.Quarantine WHERE ISJSON(payload) = 0) THEN 1 ELSE 0 END
    UNION ALL SELECT 'late-arriving facts were flagged', CASE WHEN EXISTS (SELECT 1 FROM dwh.fact_sales WHERE is_late_arriving = 1) THEN 1 ELSE 0 END
    UNION ALL SELECT 'SCD1 restatement was registered for the region change', CASE WHEN EXISTS (SELECT 1 FROM etl.TouchedPeriod WHERE touch_reason = 'SCD1_RESTATEMENT') THEN 1 ELSE 0 END
) t ORDER BY passed, test_name;
GO
