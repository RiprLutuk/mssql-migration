-- =============================================================================
-- Script: scripts/backup.sql
-- Purpose: Native SQL Server database backup with COPY_ONLY, CHECKSUM, COMPRESSION
-- =============================================================================
SET NOCOUNT ON;

DECLARE @db_name NVARCHAR(128) = '$(DatabaseName)';
DECLARE @backup_file NVARCHAR(512) = '$(BackupFile)';
DECLARE @compression_req NVARCHAR(10) = '$(Compression)';
DECLARE @checksum_req NVARCHAR(10) = '$(Checksum)';

PRINT 'Initiating backup of database [' + @db_name + '] to ' + @backup_file;
DECLARE @sql NVARCHAR(MAX);
SET @sql = N'BACKUP DATABASE ' + QUOTENAME(@db_name) + N' TO DISK = @path WITH COPY_ONLY, STATS = 10';

IF UPPER(@compression_req) = 'YES'
BEGIN
    SET @sql = @sql + N', COMPRESSION';
END;

IF UPPER(@checksum_req) = 'YES'
BEGIN
    SET @sql = @sql + N', CHECKSUM';
END;

DECLARE @start_time DATETIME = GETDATE();
EXEC sp_executesql @sql, N'@path NVARCHAR(512)', @path = @backup_file;
DECLARE @end_time DATETIME = GETDATE();

PRINT 'Backup completed in ' + CAST(DATEDIFF(SECOND, @start_time, @end_time) AS VARCHAR(10)) + ' seconds.';
