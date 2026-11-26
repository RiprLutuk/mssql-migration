-- =============================================================================
-- Script: scripts/export_logins.sql
-- Purpose: Generates T-SQL script to migrate server logins, roles, and permissions
-- Compatible with SQL Server 2008 R2 through SQL Server 2025
-- =============================================================================
SET NOCOUNT ON;

DECLARE @fallback_db sysname = '$(DefaultDBFallback)';
IF @fallback_db IS NULL OR @fallback_db = '' SET @fallback_db = 'master';

PRINT '-- =====================================================================';
PRINT '-- Generated Login and Security Migration Script';
PRINT '-- Execution Time: ' + CONVERT(VARCHAR(23), GETDATE(), 121);
PRINT '-- Source Server  : ' + @@SERVERNAME;
PRINT '-- =====================================================================';
PRINT 'SET NOCOUNT ON;';
PRINT 'GO';
PRINT '';

-- 1. Custom Server Roles (SQL Server 2012+)
PRINT '-- ---------------------------------------------------------------------';
PRINT '-- 1. Custom Server Roles';
PRINT '-- ---------------------------------------------------------------------';
IF COL_LENGTH('sys.server_principals', 'is_fixed_role') IS NOT NULL
BEGIN
    EXEC sp_executesql N'
    DECLARE @role_name sysname, @owner_name sysname;
    DECLARE role_cur CURSOR LOCAL FAST_FORWARD FOR
        SELECT r.name, o.name
        FROM sys.server_principals r
        JOIN sys.server_principals o ON r.owning_principal_id = o.principal_id
        WHERE r.type = ''R'' AND r.is_fixed_role = 0 AND r.name NOT LIKE ''##%'';

    OPEN role_cur;
    FETCH NEXT FROM role_cur INTO @role_name, @owner_name;
    WHILE @@FETCH_STATUS = 0
    BEGIN
        PRINT ''IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = '' + QUOTENAME(@role_name, '''''''') + '' AND type = ''''R'''')'';
        PRINT ''BEGIN'';
        PRINT ''    CREATE SERVER ROLE '' + QUOTENAME(@role_name) + '' AUTHORIZATION '' + QUOTENAME(@owner_name) + '';'';
        PRINT ''END;'';
        PRINT ''GO'';
        FETCH NEXT FROM role_cur INTO @role_name, @owner_name;
    END;
    CLOSE role_cur;
    DEALLOCATE role_cur;';
END;
PRINT '';

-- 2. Export SQL Logins & Windows Logins
PRINT '-- ---------------------------------------------------------------------';
PRINT '-- 2. Server Logins (SQL Authentication & Windows)';
PRINT '-- ---------------------------------------------------------------------';
DECLARE @login_name sysname, @type CHAR(1), @is_disabled BIT;
DECLARE @default_db sysname, @default_lang sysname;
DECLARE @sid VARBINARY(85), @pwd_hash VARBINARY(256);
DECLARE @is_policy BIT, @is_expiration BIT;
DECLARE @sid_hex VARCHAR(514), @hash_hex VARCHAR(514);

DECLARE login_cur CURSOR LOCAL FAST_FORWARD FOR
    SELECT p.name, p.type, p.is_disabled, ISNULL(p.default_database_name, 'master'), p.default_language_name,
           p.sid, l.password_hash, l.is_policy_checked, l.is_expiration_checked
    FROM sys.server_principals p
    LEFT JOIN sys.sql_logins l ON p.principal_id = l.principal_id
    WHERE p.type IN ('S', 'U', 'G')
      AND p.sid <> 0x01
      AND p.name NOT LIKE '##%'
      AND p.name NOT LIKE 'NT SERVICE\%'
      AND p.name NOT LIKE 'NT AUTHORITY\%'
      AND p.name NOT LIKE 'BUILTIN\%'
      AND p.name NOT LIKE CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128)) + '\%'
      AND p.name <> 'distributor_admin'
    ORDER BY p.name;

OPEN login_cur;
FETCH NEXT FROM login_cur INTO @login_name, @type, @is_disabled, @default_db, @default_lang, @sid, @pwd_hash, @is_policy, @is_expiration;

WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sid_hex = master.sys.fn_varbintohexstr(@sid);
    PRINT 'BEGIN -- Login: ' + @login_name;
    PRINT '    DECLARE @target_sid VARBINARY(85), @target_hash VARBINARY(256), @target_type CHAR(1);';
    PRINT '    SELECT @target_sid = p.sid, @target_hash = l.password_hash, @target_type = p.type';
    PRINT '    FROM sys.server_principals p';
    PRINT '    LEFT JOIN sys.sql_logins l ON p.principal_id = l.principal_id';
    PRINT '    WHERE p.name = N' + QUOTENAME(@login_name, '''') + ';';
    PRINT '';
    PRINT '    IF @target_sid IS NOT NULL';
    PRINT '    BEGIN';
    PRINT '        IF @target_type = ''S'' AND @target_sid <> ' + @sid_hex;
    PRINT '        BEGIN';
    PRINT '            RAISERROR(''MISMATCH: Login [%s] already exists on target with conflicting SID!'', 16, 1, N' + QUOTENAME(@login_name, '''') + ');';
    PRINT '        END;';
    IF @type = 'S'
    BEGIN
        SET @hash_hex = master.sys.fn_varbintohexstr(@pwd_hash);
        PRINT '        IF @target_type = ''S'' AND @target_hash <> ' + @hash_hex;
        PRINT '        BEGIN';
        PRINT '            PRINT ''WARNING: Login [' + @login_name + '] password hash differs on target.'';';
        PRINT '        END;';
    END;
    PRINT '        PRINT ''Login [' + @login_name + '] already exists with matching SID. Skipping CREATE LOGIN.'';';
    PRINT '    END';
    PRINT '    ELSE';
    PRINT '    BEGIN';
    PRINT '        BEGIN TRY';
    PRINT '            PRINT ''Creating login [' + @login_name + ']...'';';

    IF @type = 'S'
    BEGIN
        SET @hash_hex = master.sys.fn_varbintohexstr(@pwd_hash);
        PRINT '            CREATE LOGIN ' + QUOTENAME(@login_name) + ' WITH ';
        PRINT '                PASSWORD = ' + @hash_hex + ' HASHED,';
        PRINT '                SID = ' + @sid_hex + ',';
        PRINT '                DEFAULT_DATABASE = [master],';
        PRINT '                DEFAULT_LANGUAGE = ' + QUOTENAME(ISNULL(@default_lang, 'us_english')) + ',';
        PRINT '                CHECK_POLICY = OFF,';
        PRINT '                CHECK_EXPIRATION = OFF;';
        IF @is_policy = 1 OR @is_expiration = 1
        BEGIN
            PRINT '            ALTER LOGIN ' + QUOTENAME(@login_name) + ' WITH CHECK_POLICY = ' + CASE @is_policy WHEN 1 THEN 'ON' ELSE 'OFF' END + ', CHECK_EXPIRATION = ' + CASE @is_expiration WHEN 1 THEN 'ON' ELSE 'OFF' END + ';';
        END;
    END
    ELSE
    BEGIN
        PRINT '            CREATE LOGIN ' + QUOTENAME(@login_name) + ' FROM WINDOWS WITH ';
        PRINT '                DEFAULT_DATABASE = [master],';
        PRINT '                DEFAULT_LANGUAGE = ' + QUOTENAME(ISNULL(@default_lang, 'us_english')) + ';';
    END;

    IF @default_db <> 'master'
    BEGIN
        PRINT '            IF DB_ID(N' + QUOTENAME(@default_db, '''') + ') IS NOT NULL';
        PRINT '                ALTER LOGIN ' + QUOTENAME(@login_name) + ' WITH DEFAULT_DATABASE = ' + QUOTENAME(@default_db) + ';';
        IF UPPER(@fallback_db) = 'FAIL'
        BEGIN
            PRINT '            ELSE';
            PRINT '                RAISERROR(''Default database [%s] does not exist on target for login [%s].'', 16, 1, N' + QUOTENAME(@default_db, '''') + ', N' + QUOTENAME(@login_name, '''') + ');';
        END
        ELSE
        BEGIN
            PRINT '            ELSE';
            PRINT '                PRINT ''WARNING: Default database [' + @default_db + '] not on target for [' + @login_name + ']; keeping [master].'';';
        END;
    END;

    IF @is_disabled = 1
    BEGIN
        PRINT '            ALTER LOGIN ' + QUOTENAME(@login_name) + ' DISABLE;';
    END;

    PRINT '        END TRY';
    PRINT '        BEGIN CATCH';
    PRINT '            IF ERROR_NUMBER() IN (15401, 15007)';
    PRINT '                PRINT ''WARNING: Windows AD principal [' + @login_name + '] no longer exists in Active Directory (Msg '' + CAST(ERROR_NUMBER() AS VARCHAR(10)) + '') - skipped.'';';
    PRINT '            ELSE';
    PRINT '            BEGIN';
    PRINT '                DECLARE @err_msg NVARCHAR(4000) = ERROR_MESSAGE();';
    PRINT '                RAISERROR(@err_msg, 16, 1);';
    PRINT '            END;';
    PRINT '        END CATCH;';
    PRINT '    END;';
    PRINT 'END;';
    PRINT 'GO';
    PRINT '';

    FETCH NEXT FROM login_cur INTO @login_name, @type, @is_disabled, @default_db, @default_lang, @sid, @pwd_hash, @is_policy, @is_expiration;
END;
CLOSE login_cur;
DEALLOCATE login_cur;

-- 3. Server Role Memberships
PRINT '-- ---------------------------------------------------------------------';
PRINT '-- 3. Server Role Memberships';
PRINT '-- ---------------------------------------------------------------------';
DECLARE @role_name sysname, @member_name sysname;
DECLARE role_mem_cur CURSOR LOCAL FAST_FORWARD FOR
    SELECT r.name AS role_name, m.name AS member_name
    FROM sys.server_role_members rm
    JOIN sys.server_principals r ON rm.role_principal_id = r.principal_id
    JOIN sys.server_principals m ON rm.member_principal_id = m.principal_id
    WHERE m.sid <> 0x01
      AND m.name NOT LIKE '##%'
      AND m.name NOT LIKE 'NT SERVICE\%'
      AND m.name NOT LIKE 'NT AUTHORITY\%'
      AND m.name NOT LIKE 'BUILTIN\%'
      AND m.name NOT LIKE CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128)) + '\%'
    ORDER BY r.name, m.name;

OPEN role_mem_cur;
FETCH NEXT FROM role_mem_cur INTO @role_name, @member_name;
WHILE @@FETCH_STATUS = 0
BEGIN
    PRINT 'IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N' + QUOTENAME(@member_name, '''') + ')';
    PRINT 'BEGIN';
    PRINT '    IF IS_SRVROLEMEMBER(' + QUOTENAME(@role_name, '''') + ', N' + QUOTENAME(@member_name, '''') + ') = 0';
    PRINT '    BEGIN';
    PRINT '        ALTER SERVER ROLE ' + QUOTENAME(@role_name) + ' ADD MEMBER ' + QUOTENAME(@member_name) + ';';
    PRINT '    END;';
    PRINT 'END;';
    PRINT 'GO';
    FETCH NEXT FROM role_mem_cur INTO @role_name, @member_name;
END;
CLOSE role_mem_cur;
DEALLOCATE role_mem_cur;
PRINT '';

-- 4. Server-Level Permissions & Endpoints
PRINT '-- ---------------------------------------------------------------------';
PRINT '-- 4. Server & Endpoint Permissions';
PRINT '-- ---------------------------------------------------------------------';
DECLARE @perm_state VARCHAR(60), @perm_name NVARCHAR(128), @class_desc VARCHAR(60), @major_id INT;
DECLARE perm_cur CURSOR LOCAL FAST_FORWARD FOR
    SELECT p.state_desc, p.permission_name, p.class_desc, p.major_id, pr.name
    FROM sys.server_permissions p
    JOIN sys.server_principals pr ON p.grantee_principal_id = pr.principal_id
    WHERE pr.sid <> 0x01
      AND pr.name NOT LIKE '##%'
      AND pr.name NOT LIKE 'NT SERVICE\%'
      AND pr.name NOT LIKE 'NT AUTHORITY\%'
      AND pr.name NOT LIKE 'BUILTIN\%'
      AND pr.name NOT LIKE CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128)) + '\%'
      AND p.permission_name <> 'CONNECT SQL'
    ORDER BY pr.name, p.permission_name;

OPEN perm_cur;
FETCH NEXT FROM perm_cur INTO @perm_state, @perm_name, @class_desc, @major_id, @member_name;
WHILE @@FETCH_STATUS = 0
BEGIN
    PRINT 'IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N' + QUOTENAME(@member_name, '''') + ')';
    PRINT 'BEGIN';
    IF @class_desc = 'SERVER'
    BEGIN
        PRINT '    ' + @perm_state + ' ' + @perm_name + ' TO ' + QUOTENAME(@member_name) + ';';
    END
    ELSE IF @class_desc = 'ENDPOINT'
    BEGIN
        DECLARE @ep_name sysname = (SELECT name FROM sys.endpoints WHERE endpoint_id = @major_id);
        IF @ep_name IS NOT NULL
        BEGIN
            PRINT '    IF EXISTS (SELECT 1 FROM sys.endpoints WHERE name = N' + QUOTENAME(@ep_name, '''') + ')';
            PRINT '    BEGIN';
            PRINT '        ' + @perm_state + ' ' + @perm_name + ' ON ENDPOINT::' + QUOTENAME(@ep_name) + ' TO ' + QUOTENAME(@member_name) + ';';
            PRINT '    END;';
        END;
    END;
    PRINT 'END;';
    PRINT 'GO';
    FETCH NEXT FROM perm_cur INTO @perm_state, @perm_name, @class_desc, @major_id, @member_name;
END;
CLOSE perm_cur;
DEALLOCATE perm_cur;
PRINT '-- Done.';
