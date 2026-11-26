-- =============================================================================
-- Script: scripts/restore.sql
-- Purpose: Execute RESTORE DATABASE with MOVE clauses and safeguards
-- =============================================================================
SET NOCOUNT ON;

DECLARE @db_name NVARCHAR(128) = '$(DatabaseName)';
DECLARE @backup_file NVARCHAR(512) = '$(BackupFile)';
DECLARE @replace_flag NVARCHAR(10) = '$(ReplaceOption)';
DECLARE @move_clauses NVARCHAR(MAX) = N'$(MoveClauses)';

PRINT 'Initiating RESTORE of database [' + @db_name + '] from: ' + @backup_file;

DECLARE @sql NVARCHAR(MAX);
SET @sql = N'RESTORE DATABASE ' + QUOTENAME(@db_name) + N' FROM DISK = @path WITH STATS = 10, CHECKSUM';

IF UPPER(@replace_flag) = 'YES'
BEGIN
    PRINT 'Target overwrite requested: adding WITH REPLACE';
    SET @sql = @sql + N', REPLACE';
END;

IF LEN(@move_clauses) > 0
BEGIN
    SET @sql = @sql + N', ' + @move_clauses;
END;

DECLARE @start_time DATETIME = GETDATE();
EXEC sp_executesql @sql, N'@path NVARCHAR(512)', @path = @backup_file;
DECLARE @end_time DATETIME = GETDATE();

PRINT 'Restore of [' + @db_name + '] completed successfully in ' + CAST(DATEDIFF(SECOND, @start_time, @end_time) AS VARCHAR(10)) + ' seconds.';
