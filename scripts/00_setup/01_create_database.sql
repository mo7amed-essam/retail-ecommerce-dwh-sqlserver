/* =====================================================================
   00_setup / 01_create_database.sql
   Creates the RetailDWH database (SQL Server 2017+ required for
   BULK INSERT ... FORMAT='CSV' and STRING_AGG).
   ===================================================================== */
use master;

IF DB_ID(N'RetailDWH') IS NOT NULL
BEGIN
    ALTER DATABASE RetailDWH SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE RetailDWH;
END;
GO

CREATE DATABASE RetailDWH;
GO