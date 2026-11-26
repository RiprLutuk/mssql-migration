-- =============================================================================
-- Script: scripts/baseline_objects.sql
-- Purpose: Extract database object baseline for schema & structural validation
-- =============================================================================
SET NOCOUNT ON;

DECLARE @db_name NVARCHAR(128) = '$(DatabaseName)';
DECLARE @sql NVARCHAR(MAX);

SET @sql = N'USE ' + QUOTENAME(@db_name) + N';
SELECT s.name AS [Schema],
       o.name AS ObjectName,
       o.type_desc AS ObjectType,
       CAST(o.create_date AS VARCHAR(19)) AS Details
FROM sys.objects o
JOIN sys.schemas s ON o.schema_id = s.schema_id
WHERE o.is_ms_shipped = 0
  AND o.type IN (''U'', ''V'', ''P'', ''FN'', ''IF'', ''TF'', ''TR'', ''PK'', ''F'', ''UQ'', ''D'', ''C'')
UNION ALL
SELECT s.name AS [Schema],
       i.name AS ObjectName,
       ''INDEX'' AS ObjectType,
       i.type_desc + CASE WHEN i.is_unique = 1 THEN '' (UNIQUE)'' ELSE '''' END AS Details
FROM sys.indexes i
JOIN sys.tables t ON i.object_id = t.object_id
JOIN sys.schemas s ON t.schema_id = s.schema_id
WHERE t.is_ms_shipped = 0 AND i.name IS NOT NULL
ORDER BY [Schema], ObjectType, ObjectName;';

EXEC sp_executesql @sql;
