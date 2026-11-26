-- =============================================================================
-- Script: scripts/restore_filelist.sql
-- Purpose: Extract logical files and file types from backup set
-- =============================================================================
SET NOCOUNT ON;

DECLARE @backup_file NVARCHAR(512) = '$(BackupFile)';
RESTORE FILELISTONLY FROM DISK = @backup_file;
