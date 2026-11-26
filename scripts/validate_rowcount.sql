-- =============================================================================
-- Script: scripts/baseline_rowcount.sql
-- Purpose: Table row count extraction (FAST metadata or EXACT count_big)
-- =============================================================================
SET NOCOUNT ON;

DECLARE @db_name NVARCHAR(128) = '$(DatabaseName)';
DECLARE @mode NVARCHAR(10) = UPPER('$(RowCountMode)');
DECLARE @sql NVARCHAR(MAX);

IF @mode = 'EXACT'
BEGIN
    -- Exact COUNT_BIG(*) on all user tables (slower, scans data pages)
    SET @sql = N'USE ' + QUOTENAME(@db_name) + N';
    CREATE TABLE #counts (SchemaName sysname, TableName sysname, RowCnt BIGINT);
    DECLARE @s sysname, @t sysname, @cnt_sql NVARCHAR(MAX);
    DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
        SELECT s.name, t.name
        FROM sys.tables t
        JOIN sys.schemas s ON t.schema_id = s.schema_id
        WHERE t.is_ms_shipped = 0;
    OPEN cur;
    FETCH NEXT FROM cur INTO @s, @t;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        SET @cnt_sql = N''INSERT INTO #counts SELECT '''''' + @s + '''''', '''''' + @t + '''''', COUNT_BIG(*) FROM '' + QUOTENAME(@s) + ''.'' + QUOTENAME(@t) + '';'';
        EXEC sp_executesql @cnt_sql;
        FETCH NEXT FROM cur INTO @s, @t;
    END;
    CLOSE cur;
    DEALLOCATE cur;
    SELECT SchemaName AS [Schema], TableName AS [Table], RowCnt AS [RowCount] FROM #counts ORDER BY SchemaName, TableName;
    DROP TABLE #counts;';
END
ELSE
BEGIN
    -- Fast metadata count from sys.partitions (instant, reads allocation pages)
    SET @sql = N'USE ' + QUOTENAME(@db_name) + N';
    SELECT s.name AS [Schema],
           t.name AS [Table],
           ISNULL(SUM(p.rows), 0) AS [RowCount]
    FROM sys.tables t
    JOIN sys.schemas s ON t.schema_id = s.schema_id
    JOIN sys.partitions p ON t.object_id = p.object_id
    WHERE p.index_id IN (0, 1) AND t.is_ms_shipped = 0
    GROUP BY s.name, t.name
    ORDER BY s.name, t.name;';
END;

EXEC sp_executesql @sql;
