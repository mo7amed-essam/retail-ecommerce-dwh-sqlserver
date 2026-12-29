/* =====================================================================
   deploy_all.sql  -  builds the whole project in the right order.
   Run with sqlcmd from the repository root:

     sqlcmd -S localhost -E -b -i deploy/deploy_all.sql
     (use -U/-P instead of -E for SQL authentication; -C to trust the server certificate)

   Then register + run (edit the folder):
     sqlcmd -S localhost -E -d RetailDWH -Q "EXEC etl.usp_register_batches N'C:\retail-ecommerce-dwh\source_data'"
     sqlcmd -S localhost -E -d RetailDWH -Q "EXEC etl.usp_run_all_batches"
   ===================================================================== */
:on error exit
:r sql/00_setup/01_create_database.sql
:r sql/00_setup/02_create_schemas.sql
:r sql/01_etl_framework/01_etl_tables.sql
:r sql/01_etl_framework/02_logging_procs.sql
:r sql/02_staging/01_stg_tables.sql
:r sql/02_staging/02_usp_load_staging.sql
:r sql/03_dwh_model/01_dim_tables.sql
:r sql/03_dwh_model/02_fact_tables.sql
:r sql/03_dwh_model/03_role_playing_views.sql
:r sql/03_dwh_model/04_seed_reference.sql
:r sql/04_data_quality/01_dq_tables.sql
:r sql/04_data_quality/02_dq_views.sql
:r sql/04_data_quality/03_seed_dq_config.sql
:r sql/04_data_quality/04_usp_dq_retry_intake.sql
:r sql/04_data_quality/05_usp_dq_engine.sql
:r sql/04_data_quality/06_usp_dq_finalize.sql
:r sql/04_data_quality/07_usp_dq_reconcile.sql
:r sql/05_dwh_load/01_usp_load_dim_simple.sql
:r sql/05_dwh_load/02_usp_load_dim_scd2.sql
:r sql/05_dwh_load/03_usp_job_load_dimensions.sql
:r sql/05_dwh_load/04_usp_job_load_facts.sql
:r sql/05_dwh_load/05_usp_job_refresh_derived.sql
:r sql/06_orchestration/01_usp_register_batches.sql
:r sql/06_orchestration/02_usp_run_pipeline.sql
:r sql/06_orchestration/03_usp_run_all_batches.sql
:r sql/07_monitoring_and_analytics/01_monitoring_views.sql
PRINT 'RetailDWH deployed.';
