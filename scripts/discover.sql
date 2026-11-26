-- =============================================================================
-- Script: scripts/discover.sql
-- Purpose: Automatic environment, OS, default path, file, and volume discovery
-- Note: Does NOT use or enable xp_cmdshell.
-- =============================================================================
SET NOCOUNT ON;
SET ANSI_WARNINGS ON;

DECLARE @cfg_data NVARCHAR(512) = N'$(CfgDataPath)';
DECLARE @cfg_log NVARCHAR(512) = N'$(CfgLogPath)';
DECLARE @cfg_backup NVARCHAR(512) = N'$(CfgBackupPath)';

CREATE TABLE #discover (
    ord INT IDENTITY(1,1) PRIMARY KEY,
    Section NVARCHAR(32),
    [Key] NVARCHAR(256),
    [Value] NVARCHAR(512)
);

-- 1. Instance Identity & Version
DECLARE @machine_name NVARCHAR(128) = CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128));
DECLARE @server_name NVARCHAR(128) = CAST(SERVERPROPERTY('ServerName') AS NVARCHAR(128));
DECLARE @instance_name NVARCHAR(128) = ISNULL(CAST(SERVERPROPERTY('InstanceName') AS NVARCHAR(128)), N'MSSQLSERVER');
DECLARE @edition NVARCHAR(128) = CAST(SERVERPROPERTY('Edition') AS NVARCHAR(128));
DECLARE @product_version NVARCHAR(128) = CAST(SERVERPROPERTY('ProductVersion') AS NVARCHAR(128));
DECLARE @product_level NVARCHAR(128) = CAST(SERVERPROPERTY('ProductLevel') AS NVARCHAR(128));
DECLARE @collation NVARCHAR(128) = CAST(SERVERPROPERTY('Collation') AS NVARCHAR(128));
DECLARE @process_id NVARCHAR(64) = CAST(SERVERPROPERTY('ProcessID') AS NVARCHAR(64));

-- 2. Host Operating System & Path Separator
DECLARE @host_os NVARCHAR(256) = N'Windows';
DECLARE @path_sep NVARCHAR(4) = N'\';

IF OBJECT_ID('sys.dm_os_host_info') IS NOT NULL
BEGIN
    DECLARE @os_sql NVARCHAR(MAX) = N'
        SELECT @os_out = ISNULL(host_platform, '''') +
                         CASE WHEN host_distribution IS NOT NULL AND host_distribution <> ''''
                              THEN '' ('' + host_distribution + '' '' + ISNULL(host_release, '''') + '')''
                              ELSE '''' END,
               @sep_out = CASE WHEN LOWER(host_platform) = ''linux'' THEN ''/'' ELSE ''\'' END
        FROM sys.dm_os_host_info;';
    EXEC sp_executesql @os_sql,
        N'@os_out NVARCHAR(256) OUTPUT, @sep_out NVARCHAR(4) OUTPUT',
        @os_out = @host_os OUTPUT,
        @sep_out = @path_sep OUTPUT;
END
ELSE
BEGIN
    DECLARE @ver_line NVARCHAR(512) = REPLACE(REPLACE(REPLACE(@@VERSION, CHAR(13), ' '), CHAR(10), ' '), CHAR(9), ' ');
    IF CHARINDEX(' on ', @ver_line) > 0
        SET @host_os = LTRIM(RTRIM(SUBSTRING(@ver_line, CHARINDEX(' on ', @ver_line) + 4, 120)));
    ELSE
        SET @host_os = N'Windows (Legacy)';
END;

-- 3. Default Paths via SERVERPROPERTY
DECLARE @def_data NVARCHAR(512) = CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS NVARCHAR(512));
DECLARE @def_log NVARCHAR(512) = CAST(SERVERPROPERTY('InstanceDefaultLogPath') AS NVARCHAR(512));
DECLARE @def_backup NVARCHAR(512) = CAST(SERVERPROPERTY('InstanceDefaultBackupPath') AS NVARCHAR(512));

-- 4. Version-aware fallback via xp_instance_regread for older Windows SQL Server versions
IF (@def_data IS NULL OR @def_log IS NULL OR @def_backup IS NULL) AND @path_sep = N'\'
BEGIN
    BEGIN TRY
        IF @def_data IS NULL
            EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer', N'DefaultData', @def_data OUTPUT, 'no_output';
        IF @def_log IS NULL
            EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer', N'DefaultLog', @def_log OUTPUT, 'no_output';
        IF @def_backup IS NULL
            EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\MSSQLServer', N'BackupDirectory', @def_backup OUTPUT, 'no_output';

        IF @def_data IS NULL OR @def_log IS NULL
        BEGIN
            DECLARE @sql_data_root NVARCHAR(512);
            EXEC master.dbo.xp_instance_regread N'HKEY_LOCAL_MACHINE', N'Software\Microsoft\MSSQLServer\Setup', N'SQLDataRoot', @sql_data_root OUTPUT, 'no_output';
            IF @sql_data_root IS NOT NULL
            BEGIN
                IF LEN(@sql_data_root) > 3 AND RIGHT(@sql_data_root, 1) = N'\'
                    SET @sql_data_root = LEFT(@sql_data_root, LEN(@sql_data_root) - 1);
                IF @def_data IS NULL SET @def_data = @sql_data_root + N'\Data';
                IF @def_log IS NULL SET @def_log = @sql_data_root + N'\Data';
            END;
        END;
    END TRY
    BEGIN CATCH
    END CATCH;
END;

-- Normalize trailing path separators
IF LEN(@def_data) > 3 AND RIGHT(@def_data, 1) IN (N'\', N'/') SET @def_data = LEFT(@def_data, LEN(@def_data) - 1);
IF LEN(@def_log) > 3 AND RIGHT(@def_log, 1) IN (N'\', N'/') SET @def_log = LEFT(@def_log, LEN(@def_log) - 1);
IF LEN(@def_backup) > 3 AND RIGHT(@def_backup, 1) IN (N'\', N'/') SET @def_backup = LEFT(@def_backup, LEN(@def_backup) - 1);

-- 5. Resolve Effective Paths (AUTO uses discovered default; custom overrides)
DECLARE @eff_data NVARCHAR(512) = CASE WHEN UPPER(@cfg_data) = N'AUTO' OR @cfg_data = N'' THEN @def_data ELSE @cfg_data END;
DECLARE @eff_log NVARCHAR(512) = CASE WHEN UPPER(@cfg_log) = N'AUTO' OR @cfg_log = N'' THEN @def_log ELSE @cfg_log END;
DECLARE @eff_backup NVARCHAR(512) = CASE WHEN UPPER(@cfg_backup) = N'AUTO' OR @cfg_backup = N'' THEN @def_backup ELSE @cfg_backup END;

IF LEN(@eff_data) > 3 AND RIGHT(@eff_data, 1) IN (N'\', N'/') SET @eff_data = LEFT(@eff_data, LEN(@eff_data) - 1);
IF LEN(@eff_log) > 3 AND RIGHT(@eff_log, 1) IN (N'\', N'/') SET @eff_log = LEFT(@eff_log, LEN(@eff_log) - 1);
IF LEN(@eff_backup) > 3 AND RIGHT(@eff_backup, 1) IN (N'\', N'/') SET @eff_backup = LEFT(@eff_backup, LEN(@eff_backup) - 1);

-- 6. Validate Directories on SQL Server Host via xp_fileexist (no xp_cmdshell)
DECLARE @fe TABLE (file_exists INT, is_dir INT, parent_exists INT);
DECLARE @data_status NVARCHAR(32) = N'UNRESOLVED';
DECLARE @log_status NVARCHAR(32) = N'UNRESOLVED';
DECLARE @backup_status NVARCHAR(32) = N'UNRESOLVED';

IF @eff_data IS NOT NULL AND @eff_data <> N''
BEGIN
    DELETE FROM @fe;
    BEGIN TRY
        INSERT INTO @fe EXEC master.dbo.xp_fileexist @eff_data;
        SELECT @data_status = CASE WHEN is_dir = 1 THEN N'VALID' ELSE N'MISSING' END FROM @fe;
    END TRY
    BEGIN CATCH
        SET @data_status = N'UNVERIFIED';
    END CATCH;
END;

IF @eff_log IS NOT NULL AND @eff_log <> N''
BEGIN
    DELETE FROM @fe;
    BEGIN TRY
        INSERT INTO @fe EXEC master.dbo.xp_fileexist @eff_log;
        SELECT @log_status = CASE WHEN is_dir = 1 THEN N'VALID' ELSE N'MISSING' END FROM @fe;
    END TRY
    BEGIN CATCH
        SET @log_status = N'UNVERIFIED';
    END CATCH;
END;

IF @eff_backup IS NOT NULL AND @eff_backup <> N''
BEGIN
    DELETE FROM @fe;
    BEGIN TRY
        DECLARE @bkp_chk NVARCHAR(512) = CASE WHEN LEFT(@eff_backup, 2) = N'\\' AND RIGHT(@eff_backup, 1) <> N'\' THEN @eff_backup + N'\' ELSE @eff_backup END;
        INSERT INTO @fe EXEC master.dbo.xp_fileexist @bkp_chk;
        SELECT @backup_status = CASE WHEN is_dir = 1 THEN N'VALID' ELSE N'MISSING' END FROM @fe;
    END TRY
    BEGIN CATCH
        SET @backup_status = N'UNVERIFIED';
    END CATCH;
END;

-- 7. Check if Effective Backup Volume is represented in sys.master_files / dm_os_volume_stats
DECLARE @backup_vol_coverage NVARCHAR(128) = N'UNRESOLVED';
IF @eff_backup IS NOT NULL AND @eff_backup <> N''
BEGIN
    IF EXISTS (
        SELECT 1
        FROM sys.master_files mf
        CROSS APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) dovs
        WHERE UPPER(@eff_backup + @path_sep) LIKE UPPER(dovs.volume_mount_point) + N'%'
    )
        SET @backup_vol_coverage = N'REPRESENTED';
    ELSE
        SET @backup_vol_coverage = N'NOT_IN_MASTER_FILES';
END;

-- Populate #discover
INSERT INTO #discover (Section, [Key], [Value]) VALUES
(N'META', N'MachineName', ISNULL(@machine_name, N'UNKNOWN')),
(N'META', N'ServerName', ISNULL(@server_name, N'UNKNOWN')),
(N'META', N'InstanceName', ISNULL(@instance_name, N'MSSQLSERVER')),
(N'META', N'Edition', ISNULL(@edition, N'UNKNOWN')),
(N'META', N'ProductVersion', ISNULL(@product_version, N'UNKNOWN')),
(N'META', N'ProductLevel', ISNULL(@product_level, N'UNKNOWN')),
(N'META', N'Collation', ISNULL(@collation, N'UNKNOWN')),
(N'META', N'ProcessID', ISNULL(@process_id, N'UNKNOWN')),
(N'META', N'HostOS', ISNULL(@host_os, N'UNKNOWN')),
(N'META', N'PathSep', ISNULL(@path_sep, N'\')),
(N'META', N'DefaultDataPath', ISNULL(@def_data, N'')),
(N'META', N'DefaultLogPath', ISNULL(@def_log, N'')),
(N'META', N'DefaultBackupPath', ISNULL(@def_backup, N'')),
(N'META', N'EffectiveDataPath', ISNULL(@eff_data, N'')),
(N'META', N'EffectiveLogPath', ISNULL(@eff_log, N'')),
(N'META', N'EffectiveBackupPath', ISNULL(@eff_backup, N'')),
(N'META', N'DataPathStatus', @data_status),
(N'META', N'LogPathStatus', @log_status),
(N'META', N'BackupPathStatus', @backup_status),
(N'META', N'BackupVolumeCoverage', @backup_vol_coverage);

-- 8. Available Disk Capacity via sys.dm_os_volume_stats
INSERT INTO #discover (Section, [Key], [Value])
SELECT N'VOLUME',
       dovs.volume_mount_point,
       CAST(CAST(ROUND(dovs.available_bytes / 1073741824.0, 2) AS NUMERIC(10,2)) AS NVARCHAR(32)) + N' GB free / ' +
       CAST(CAST(ROUND(dovs.total_bytes / 1073741824.0, 2) AS NUMERIC(10,2)) AS NVARCHAR(32)) + N' GB total (' +
       CAST(CAST(ROUND((dovs.available_bytes * 100.0) / NULLIF(dovs.total_bytes, 0), 1) AS NUMERIC(5,1)) AS NVARCHAR(32)) + N'% free)'
FROM sys.master_files mf
CROSS APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) dovs
GROUP BY dovs.volume_mount_point, dovs.total_bytes, dovs.available_bytes
ORDER BY dovs.volume_mount_point;

-- 9. Existing Database Physical Files via sys.master_files
INSERT INTO #discover (Section, [Key], [Value])
SELECT N'MASTER_FILE',
       DB_NAME(database_id) + N':' + name + N' (' + type_desc + N')',
       physical_name + N' [' + CAST(CAST(ROUND(size * 8.0 / 1024, 2) AS NUMERIC(12,2)) AS NVARCHAR(32)) + N' MB]'
FROM sys.master_files
ORDER BY database_id, file_id;

SELECT Section + N'|' + [Key] + N'|' + ISNULL([Value], N'') FROM #discover ORDER BY ord;
DROP TABLE #discover;
