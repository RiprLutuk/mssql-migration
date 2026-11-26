-- =============================================================================
-- Script: scripts/optimize_target.sql
-- Purpose: Dynamic post-migration optimization for Target SQL Server & databases
-- =============================================================================
SET NOCOUNT ON;

DECLARE @target_db sysname = N'$(DatabaseName)';
IF @target_db IS NULL OR @target_db = N'' SET @target_db = N'ALL';

PRINT '=== Starting Target SQL Server Optimization (Scope: ' + @target_db + ') ===';

-- -----------------------------------------------------------------------------
-- 1. Dynamic Instance-Level Server Configuration
-- -----------------------------------------------------------------------------
PRINT 'Configuring instance-level server settings...';
EXEC sp_configure 'show advanced options', 1;
RECONFIGURE WITH OVERRIDE;

DECLARE @cpu_count INT, @total_ram_mb INT, @max_mem_mb INT, @maxdop INT;
SELECT @cpu_count = cpu_count,
       @total_ram_mb = CAST(physical_memory_kb / 1024 AS INT)
FROM sys.dm_os_sys_info;

-- Reserve 2048 MB for OS on <= 8 GB hosts, or 20% (min 4096 MB) on larger hosts
IF @total_ram_mb <= 8192
    SET @max_mem_mb = @total_ram_mb - 2048;
ELSE
    SET @max_mem_mb = @total_ram_mb - CASE WHEN CAST(@total_ram_mb * 0.20 AS INT) < 4096 THEN 4096 ELSE CAST(@total_ram_mb * 0.20 AS INT) END;

IF @max_mem_mb < 2048 SET @max_mem_mb = 2048;
SET @maxdop = CASE WHEN @cpu_count > 8 THEN 8 ELSE @cpu_count END;

EXEC sp_configure 'max server memory (MB)', @max_mem_mb;
EXEC sp_configure 'min server memory (MB)', 1024;
EXEC sp_configure 'cost threshold for parallelism', 50;
EXEC sp_configure 'max degree of parallelism', @maxdop;
EXEC sp_configure 'optimize for ad hoc workloads', 1;
EXEC sp_configure 'backup compression default', 1;
EXEC sp_configure 'remote admin connections', 1;

RECONFIGURE WITH OVERRIDE;
PRINT 'Instance configuration applied (MaxMemory=' + CAST(@max_mem_mb AS VARCHAR(10)) + 'MB, MAXDOP=' + CAST(@maxdop AS VARCHAR(10)) + ').';

-- -----------------------------------------------------------------------------
-- 2. Dynamic TempDB Sizing & Growth
-- -----------------------------------------------------------------------------
PRINT 'Tuning TempDB file sizes and growth...';
DECLARE @tfile sysname, @tsize_mb INT, @tsql NVARCHAR(MAX);
DECLARE tcur CURSOR LOCAL FAST_FORWARD FOR
    SELECT name, CAST(size * 8 / 1024 AS INT)
    FROM sys.master_files
    WHERE database_id = 2;

OPEN tcur;
FETCH NEXT FROM tcur INTO @tfile, @tsize_mb;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF @tsize_mb < 256
        SET @tsql = N'ALTER DATABASE tempdb MODIFY FILE (NAME = N''' + @tfile + N''', SIZE = 256MB, FILEGROWTH = 64MB);';
    ELSE
        SET @tsql = N'ALTER DATABASE tempdb MODIFY FILE (NAME = N''' + @tfile + N''', FILEGROWTH = 64MB);';
    EXEC sp_executesql @tsql;
    FETCH NEXT FROM tcur INTO @tfile, @tsize_mb;
END;
CLOSE tcur;
DEALLOCATE tcur;

-- -----------------------------------------------------------------------------
-- 3. Database Engine & Feature Optimization per User Database
-- -----------------------------------------------------------------------------
DECLARE @native_compat TINYINT;
SELECT @native_compat = compatibility_level FROM sys.databases WHERE name = N'model';

DECLARE @db sysname, @sql NVARCHAR(MAX);
DECLARE db_cur CURSOR LOCAL FAST_FORWARD FOR
    SELECT name
    FROM sys.databases
    WHERE database_id > 4
      AND state = 0
      AND (@target_db = N'ALL' OR name = @target_db)
    ORDER BY name;

OPEN db_cur;
FETCH NEXT FROM db_cur INTO @db;

WHILE @@FETCH_STATUS = 0
BEGIN
    PRINT '--- Optimizing database: [' + @db + '] ---';

    -- A. Native Engine Compatibility Level
    SET @sql = N'ALTER DATABASE ' + QUOTENAME(@db) + N' SET COMPATIBILITY_LEVEL = ' + CAST(@native_compat AS NVARCHAR(10)) + N';';
    EXEC sp_executesql @sql;

    -- B. Indirect Checkpoint (60 seconds) & Page Verify CHECKSUM
    SET @sql = N'ALTER DATABASE ' + QUOTENAME(@db) + N' SET TARGET_RECOVERY_TIME = 60 SECONDS, PAGE_VERIFY CHECKSUM, AUTO_CLOSE OFF, AUTO_SHRINK OFF;';
    EXEC sp_executesql @sql;

    -- C. Database Owner [sa]
    SET @sql = N'ALTER AUTHORIZATION ON DATABASE::' + QUOTENAME(@db) + N' TO [sa];';
    EXEC sp_executesql @sql;

    -- D. Query Store (AUTO capture mode, 30-day retention)
    SET @sql = N'ALTER DATABASE ' + QUOTENAME(@db) + N' SET QUERY_STORE = ON (
        OPERATION_MODE = READ_WRITE,
        CLEANUP_POLICY = (STALE_QUERY_THRESHOLD_DAYS = 30),
        DATA_FLUSH_INTERVAL_SECONDS = 900,
        MAX_STORAGE_SIZE_MB = 1024,
        QUERY_CAPTURE_MODE = AUTO
    );';
    BEGIN TRY
        EXEC sp_executesql @sql;
    END TRY
    BEGIN CATCH
        PRINT '  Query Store notice: ' + ERROR_MESSAGE();
    END CATCH;

    -- E. Fixed-MB Autogrowth sizing based on current file size
    DECLARE @file_name sysname, @is_log BIT, @fsize_mb INT, @fgrowth NVARCHAR(16);
    DECLARE file_cur CURSOR LOCAL FAST_FORWARD FOR
        SELECT name, type, CAST(size * 8 / 1024 AS INT)
        FROM sys.master_files
        WHERE database_id = DB_ID(@db);

    OPEN file_cur;
    FETCH NEXT FROM file_cur INTO @file_name, @is_log, @fsize_mb;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        IF @is_log = 1
            SET @fgrowth = CASE WHEN @fsize_mb >= 10000 THEN N'256MB' WHEN @fsize_mb >= 100 THEN N'128MB' ELSE N'64MB' END;
        ELSE
            SET @fgrowth = CASE WHEN @fsize_mb >= 10000 THEN N'512MB' WHEN @fsize_mb >= 500 THEN N'256MB' WHEN @fsize_mb >= 100 THEN N'128MB' ELSE N'64MB' END;

        SET @sql = N'ALTER DATABASE ' + QUOTENAME(@db) + N' MODIFY FILE (NAME = N''' + @file_name + N''', FILEGROWTH = ' + @fgrowth + N');';
        EXEC sp_executesql @sql;
        FETCH NEXT FROM file_cur INTO @file_name, @is_log, @fsize_mb;
    END;
    CLOSE file_cur;
    DEALLOCATE file_cur;

    -- F. Space usage counters & Optimizer statistics refresh
    DBCC UPDATEUSAGE(@db) WITH NO_INFOMSGS;
    SET @sql = N'USE ' + QUOTENAME(@db) + N'; EXEC sp_updatestats;';
    EXEC sp_executesql @sql;

    FETCH NEXT FROM db_cur INTO @db;
END;

CLOSE db_cur;
DEALLOCATE db_cur;

PRINT '=== Optimization Completed Successfully ===';
