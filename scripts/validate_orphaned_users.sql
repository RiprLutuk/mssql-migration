-- =============================================================================
-- Script: scripts/validate_orphaned_users.sql
-- Purpose: Detect orphaned database users (users without matching server login SID)
-- =============================================================================
SET NOCOUNT ON;

DECLARE @db_name NVARCHAR(128) = '$(DatabaseName)';
DECLARE @sql NVARCHAR(MAX);

SET @sql = N'USE ' + QUOTENAME(@db_name) + N';
SELECT dp.name AS UserName,
       dp.type_desc AS UserType,
       master.sys.fn_varbintohexstr(dp.sid) AS UserSID
FROM sys.database_principals dp
LEFT JOIN sys.server_principals sp ON dp.sid = sp.sid
WHERE dp.type IN (''S'', ''U'', ''G'')
  AND dp.sid IS NOT NULL
  AND dp.sid NOT IN (0x00, 0x01)
  AND dp.name NOT IN (''dbo'', ''guest'', ''INFORMATION_SCHEMA'', ''sys'')
  AND sp.sid IS NULL
ORDER BY dp.name;';

EXEC sp_executesql @sql;
