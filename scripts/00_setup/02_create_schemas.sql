/* =====================================================================
   00_setup / 02_create_schemas.sql
   stg = raw landing (all text)      etl = audit, logging, control
   dq  = rules, results, quarantine  dwh = dimensional model
   ===================================================================== */
USE RetailDWH;
GO
IF SCHEMA_ID(N'stg') IS NULL EXEC(N'CREATE SCHEMA stg');
IF SCHEMA_ID(N'etl') IS NULL EXEC(N'CREATE SCHEMA etl');
IF SCHEMA_ID(N'dq')  IS NULL EXEC(N'CREATE SCHEMA dq');
IF SCHEMA_ID(N'dwh') IS NULL EXEC(N'CREATE SCHEMA dwh');
GO
