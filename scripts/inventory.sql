-- =============================================================================
-- Script: scripts/inventory.sql
-- Purpose: Instance-level inventory and discovery of dependencies
-- =============================================================================
SET NOCOUNT ON;

-- 1. Database Summary
SELECT 'DATABASE_SUMMARY' AS Component,
       d.name AS DatabaseName,
       d.state_desc AS StateDesc,
       d.recovery_model_desc AS RecoveryModel,
       d.compatibility_level AS CompatibilityLevel,
       d.collation_name AS CollationName,
       CAST(ROUND(SUM(mf.size) * 8.0 / 1024, 2) AS NUMERIC(12,2)) AS TotalSizeMB
FROM sys.databases d
JOIN sys.master_files mf ON d.database_id = mf.database_id
GROUP BY d.name, d.state_desc, d.recovery_model_desc, d.compatibility_level, d.collation_name
ORDER BY d.name;

-- 2. SQL Agent Jobs
IF EXISTS (SELECT 1 FROM sys.databases WHERE name = 'msdb')
BEGIN
    SELECT 'AGENT_JOB' AS Component,
           j.name AS JobName,
           CASE j.enabled WHEN 1 THEN 'ENABLED' ELSE 'DISABLED' END AS Status,
           s.name AS Owner,
           ISNULL(sched.name, 'NO_SCHEDULE') AS ScheduleName
    FROM msdb.dbo.sysjobs j
    LEFT JOIN sys.server_principals s ON j.owner_sid = s.sid
    LEFT JOIN msdb.dbo.sysjobschedules js ON j.job_id = js.job_id
    LEFT JOIN msdb.dbo.sysschedules sched ON js.schedule_id = sched.schedule_id;
END;

-- 3. Linked Servers
SELECT 'LINKED_SERVER' AS Component,
       s.name AS ServerName,
       s.product AS Product,
       s.provider AS Provider,
       s.data_source AS DataSource,
       CASE s.is_remote_login_enabled WHEN 1 THEN 'YES' ELSE 'NO' END AS RemoteLogin
FROM sys.servers s
WHERE s.is_linked = 1;

-- 4. Server Triggers
SELECT 'SERVER_TRIGGER' AS Component,
       t.name AS TriggerName,
       CASE t.is_disabled WHEN 1 THEN 'DISABLED' ELSE 'ENABLED' END AS Status,
       t.create_date AS CreateDate
FROM sys.server_triggers t;

-- 5. Certificates & Asymmetric Keys
SELECT 'SECURITY_CRYPTO' AS Component,
       'CERTIFICATE' AS CryptoType,
       c.name AS Name,
       c.expiry_date AS ExpiryDate
FROM sys.certificates c
UNION ALL
SELECT 'SECURITY_CRYPTO' AS Component,
       'ASYMMETRIC_KEY' AS CryptoType,
       k.name AS Name,
       NULL AS ExpiryDate
FROM sys.asymmetric_keys k;

-- 6. Credentials
SELECT 'CREDENTIAL' AS Component,
       c.name AS CredentialName,
       c.credential_identity AS IdentityName
FROM sys.credentials c;

-- 7. High Availability & Feature Detection (AG, CDC, Broker)
IF OBJECT_ID('sys.availability_groups') IS NOT NULL
BEGIN
    EXEC sp_executesql N'
    SELECT ''FEATURE_DEPENDENCY'' AS Component,
           d.name AS DatabaseName,
           CASE WHEN d.is_cdc_enabled = 1 THEN ''CDC_ENABLED'' ELSE ''CDC_DISABLED'' END AS CDC,
           CASE WHEN d.is_broker_enabled = 1 THEN ''BROKER_ENABLED'' ELSE ''BROKER_DISABLED'' END AS Broker,
           ISNULL(ag.name, ''STANDALONE'') AS AvailabilityGroup
    FROM sys.databases d
    LEFT JOIN sys.dm_hadr_availability_replica_states ars ON d.replica_id = ars.replica_id
    LEFT JOIN sys.availability_groups ag ON ars.group_id = ag.group_id;';
END
ELSE
BEGIN
    SELECT 'FEATURE_DEPENDENCY' AS Component,
           d.name AS DatabaseName,
           CASE WHEN d.is_cdc_enabled = 1 THEN 'CDC_ENABLED' ELSE 'CDC_DISABLED' END AS CDC,
           CASE WHEN d.is_broker_enabled = 1 THEN 'BROKER_ENABLED' ELSE 'BROKER_DISABLED' END AS Broker,
           'STANDALONE' AS AvailabilityGroup
    FROM sys.databases d;
END;

-- 8. Database Mail Profiles
IF EXISTS (SELECT 1 FROM sys.databases WHERE name = 'msdb') AND OBJECT_ID('msdb.dbo.sysmail_profile') IS NOT NULL
BEGIN
    SELECT 'DB_MAIL_PROFILE' AS Component,
           p.name AS ProfileName,
           p.description AS Description
    FROM msdb.dbo.sysmail_profile p;
END;
