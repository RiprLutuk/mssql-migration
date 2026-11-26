-- =============================================================================
-- Script: scripts/validate_logins.sql
-- Purpose: Extract server logins for source/target comparison
-- =============================================================================
SET NOCOUNT ON;

SELECT p.name AS LoginName,
       p.type_desc AS [Type],
       p.is_disabled AS IsDisabled,
       ISNULL(p.default_database_name, 'master') AS DefaultDB
FROM sys.server_principals p
WHERE p.type IN ('S', 'U', 'G')
  AND p.sid <> 0x01
  AND p.name NOT LIKE '##%'
  AND p.name NOT LIKE 'NT SERVICE\%'
  AND p.name NOT LIKE 'NT AUTHORITY\%'
  AND p.name NOT LIKE 'BUILTIN\%'
  AND p.name NOT LIKE CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128)) + '\%'
  AND p.name NOT LIKE @@SERVERNAME + '\%'
  AND p.name <> 'distributor_admin'
ORDER BY p.name;
