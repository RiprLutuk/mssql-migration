-- =============================================================================
-- Script: scripts/validate_permissions.sql
-- Purpose: Extract server role memberships and server permissions
-- =============================================================================
SET NOCOUNT ON;

-- 1. Server Role Memberships
SELECT 'ROLE_MEMBER' AS Category,
       CAST(m.name COLLATE DATABASE_DEFAULT AS NVARCHAR(128)) AS PrincipalName,
       CAST(r.name COLLATE DATABASE_DEFAULT AS NVARCHAR(128)) AS RoleOrPermission,
       'MEMBER' AS StateDesc
FROM sys.server_role_members rm
JOIN sys.server_principals r ON rm.role_principal_id = r.principal_id
JOIN sys.server_principals m ON rm.member_principal_id = m.principal_id
WHERE m.sid <> 0x01
  AND m.name NOT LIKE '##%'
  AND m.name NOT LIKE 'NT SERVICE\%'
  AND m.name NOT LIKE 'NT AUTHORITY\%'
  AND m.name NOT LIKE 'BUILTIN\%'
  AND m.name NOT LIKE CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128)) + '\%'

UNION ALL

-- 2. Explicit Server Permissions
SELECT 'SERVER_PERMISSION' AS Category,
       CAST(pr.name COLLATE DATABASE_DEFAULT AS NVARCHAR(128)) AS PrincipalName,
       CAST(p.permission_name COLLATE DATABASE_DEFAULT AS NVARCHAR(128)) AS RoleOrPermission,
       CAST(p.state_desc COLLATE DATABASE_DEFAULT AS VARCHAR(60)) AS StateDesc
FROM sys.server_permissions p
JOIN sys.server_principals pr ON p.grantee_principal_id = pr.principal_id
WHERE pr.sid <> 0x01
  AND pr.name NOT LIKE '##%'
  AND pr.name NOT LIKE 'NT SERVICE\%'
  AND pr.name NOT LIKE 'NT AUTHORITY\%'
  AND pr.name NOT LIKE 'BUILTIN\%'
  AND pr.name NOT LIKE CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128)) + '\%'
  AND p.permission_name <> 'CONNECT SQL'
ORDER BY PrincipalName, RoleOrPermission;
