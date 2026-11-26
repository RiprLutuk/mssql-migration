-- =============================================================================
-- Script: scripts/precheck.sql
-- Purpose: Instance precheck, OS/edition verification, default paths, and volume free space
-- =============================================================================
SET NOCOUNT ON;
SET ANSI_WARNINGS ON;

DECLARE @host_os NVARCHAR(256) = N'Windows';
IF OBJECT_ID('sys.dm_os_host_info') IS NOT NULL
BEGIN
    EXEC sp_executesql N'SELECT @os = ISNULL(host_platform, '''') + CASE WHEN host_distribution IS NOT NULL AND host_distribution <> '''' THEN '' ('' + host_distribution + '' '' + ISNULL(host_release, '''') + '')'' ELSE '''' END FROM sys.dm_os_host_info;',
        N'@os NVARCHAR(256) OUTPUT', @os = @host_os OUTPUT;
END;

DECLARE @def_data NVARCHAR(512) = CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS NVARCHAR(512));
DECLARE @def_log NVARCHAR(512) = CAST(SERVERPROPERTY('InstanceDefaultLogPath') AS NVARCHAR(512));
DECLARE @def_backup NVARCHAR(512) = CAST(SERVERPROPERTY('InstanceDefaultBackupPath') AS NVARCHAR(512));

IF @def_data IS NULL OR @def_log IS NULL OR @def_backup IS NULL
BEGIN
    BEGIN TRY
        IF @def_data IS NULL
            EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer', N'DefaultData', @def_data OUTPUT;
        IF @def_log IS NULL
            EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer', N'DefaultLog', @def_log OUTPUT;
        IF @def_backup IS NULL
            EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer', N'BackupDirectory', @def_backup OUTPUT;
    END TRY
    BEGIN CATCH
    END CATCH;
END;

SELECT 'INSTANCE_PROPERTY' AS Category,
       CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128)) AS MachineName,
       CAST(SERVERPROPERTY('ServerName') AS NVARCHAR(128)) AS ServerName,
       ISNULL(CAST(SERVERPROPERTY('InstanceName') AS NVARCHAR(128)), 'MSSQLSERVER') AS InstanceName,
       @host_os AS HostOS,
       CAST(SERVERPROPERTY('Edition') AS NVARCHAR(128)) AS Edition,
       CAST(SERVERPROPERTY('ProductVersion') AS NVARCHAR(128)) AS ProductVersion,
       CAST(SERVERPROPERTY('ProductLevel') AS NVARCHAR(128)) AS ProductLevel,
       CAST(SERVERPROPERTY('Collation') AS NVARCHAR(128)) AS ServerCollation,
       ISNULL(@def_data, 'UNRESOLVED') AS DefaultDataPath,
       ISNULL(@def_log, 'UNRESOLVED') AS DefaultLogPath,
       ISNULL(@def_backup, 'UNRESOLVED') AS DefaultBackupPath,
       CAST(SERVERPROPERTY('ProcessID') AS NVARCHAR(64)) AS ProcessID;

-- Volume space check for data/log drives
SELECT 'DRIVE_SPACE' AS Category,
       dovs.volume_mount_point AS MountPoint,
       dovs.file_system_type AS FileSystem,
       CAST(ROUND(dovs.total_bytes / 1073741824.0, 2) AS NUMERIC(10,2)) AS TotalGB,
       CAST(ROUND(dovs.available_bytes / 1073741824.0, 2) AS NUMERIC(10,2)) AS AvailableGB,
       CAST(ROUND((dovs.available_bytes * 100.0) / NULLIF(dovs.total_bytes, 0), 1) AS NUMERIC(5,1)) AS PctFree
FROM sys.master_files mf
CROSS APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) dovs
GROUP BY dovs.volume_mount_point, dovs.file_system_type, dovs.total_bytes, dovs.available_bytes;
