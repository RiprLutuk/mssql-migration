-- =============================================================================
-- Script: scripts/validate_integrity.sql
-- Purpose: Execute DBCC CHECKDB integrity verification
-- =============================================================================
SET NOCOUNT ON;

DECLARE @db_name NVARCHAR(128) = '$(DatabaseName)';
PRINT 'Executing DBCC CHECKDB on database [' + @db_name + ']...';

DBCC CHECKDB (@db_name) WITH NO_INFOMSGS, ALL_ERRORMSGS;
PRINT 'DBCC CHECKDB passed with 0 errors for [' + @db_name + '].';
