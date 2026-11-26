-- =============================================================================
-- Script: scripts/backup_verify.sql
-- Purpose: Verify backup file accessibility by SQL Server service account & integrity
-- =============================================================================
SET NOCOUNT ON;

DECLARE @backup_file NVARCHAR(512) = N'$(BackupFile)';
DECLARE @fe TABLE (file_exists INT, is_dir INT, parent_exists INT);

INSERT INTO @fe EXEC master.dbo.xp_fileexist @backup_file;

IF NOT EXISTS (SELECT 1 FROM @fe WHERE file_exists = 1 AND is_dir = 0)
BEGIN
    RAISERROR('Backup file [%s] does not exist or is not accessible by the SQL Server service account.', 16, 1, @backup_file);
    RETURN;
END;

PRINT 'Verifying backup file integrity: ' + @backup_file;
RESTORE VERIFYONLY FROM DISK = @backup_file;
PRINT 'Backup verification successful.';
