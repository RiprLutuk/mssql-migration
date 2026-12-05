# SQL Server Migration Automation Framework

![Shell](https://img.shields.io/badge/Bash-5.x-4EAA25?logo=gnu-bash&logoColor=white)
![SQL Server](https://img.shields.io/badge/SQL%20Server-2012--2025-CC2927?logo=microsoftsqlserver&logoColor=white)
![Platform](https://img.shields.io/badge/Controller-WSL%20%7C%20Linux-0078D4?logo=linux&logoColor=white)
![Security](https://img.shields.io/badge/xp__cmdshell-Disabled-success)

A production-grade, modular **SQL Server Instance-to-Instance Migration Framework** orchestrated from a Linux/WSL controller using Bash, Microsoft `sqlcmd`, and pure T-SQL.

Built for DBAs and DevOps engineers to execute repeatable, auditable migrations with **automatic environment discovery**, **SID-preserving login migration**, **dynamic multi-file `RESTORE WITH MOVE`**, **side-by-side parity validation**, and **post-migration engine optimization**—without ever enabling `xp_cmdshell`.

---

## Table of Contents

1. [System Architecture](#1-system-architecture)
2. [End-to-End Migration Pipeline](#2-end-to-end-migration-pipeline)
3. [Automatic Environment & Path Discovery Flow](#3-automatic-environment--path-discovery-flow)
4. [Backup Transfer Topologies](#4-backup-transfer-topologies)
5. [Post-Migration Target Optimization Flow](#5-post-migration-target-optimization-flow)
6. [Directory Structure](#6-directory-structure)
7. [Configuration Guide](#7-configuration-guide)
8. [CLI Command Reference](#8-cli-command-reference)
9. [Operational Runbooks](#9-operational-runbooks)
10. [Testing & Verification Suite](#10-testing--verification-suite)
11. [Rollback Procedure](#11-rollback-procedure)

---

## 1. System Architecture

The WSL/Linux host acts strictly as a **stateless control plane**. All database operations execute remotely over encrypted TDS connections (`sqlcmd`), while heavy `.bak` payloads move directly between database hosts or via SMB/SCP.

### High-Level Architecture (Mermaid)

```mermaid
flowchart TB
    subgraph Controller["WSL / Linux Migration Controller"]
        direction TB
        CLI["sqlserver_migration.sh<br/>(Main CLI Orchestrator)"]
        CFG["config.env & databases.txt<br/>(Configuration & Scope)"]
        LIB["lib/*.sh<br/>(common, connection, logging, validation)"]
        SQL["scripts/*.sql<br/>(17 Modular T-SQL Scripts)"]
        ART["Local Audit & Security Artifacts<br/>security/ (0600) | evidence/ | logs/"]

        CLI --> CFG
        CLI --> LIB
        LIB --> SQL
        LIB --> ART
    end

    subgraph Source["Source SQL Server Instance (Windows / Linux)"]
        direction TB
        S_DISC["Environment & Path Discovery<br/>SERVERPROPERTY / xp_instance_regread"]
        S_SEC["Logins, SIDs, Password Hashes<br/>Server Roles & Permissions"]
        S_BASE["Object & Rowcount Baselines<br/>sys.objects / sys.partitions"]
        S_BAK["COPY_ONLY Full Backup<br/>WITH CHECKSUM, COMPRESSION"]
    end

    subgraph Transfer["Backup Transport Layer"]
        direction LR
        T_MODE["SMB Share (\\Host\Share)<br/>or SCP / Shared SAN / Manual"]
    end

    subgraph Target["Target SQL Server Instance (Windows / Linux)"]
        direction TB
        T_DISC["Target Discovery & Capacity Check<br/>sys.dm_os_volume_stats / xp_fileexist"]
        T_RES["Dynamic RESTORE WITH MOVE<br/>Auto-relocate .mdf / .ndf / .ldf"]
        T_SEC["Idempotent Login & Role Import<br/>Zero Orphaned Users"]
        T_VAL["Post-Restore Validation<br/>Rowcounts, Objects, DBCC CHECKDB"]
        T_OPT["Post-Migration Tuning<br/>RAM, MAXDOP, TempDB, Query Store, Compat"]
    end

    LIB == "Encrypted TDS (sqlcmd -N -C)" ==> Source
    LIB == "Encrypted TDS (sqlcmd -N -C)" ==> Target
    S_BAK == "Backup Stream (.bak)" ==> Transfer
    Transfer == "Verified by Target Service Account" ==> T_RES
    S_SEC -. "security/migration_logins.sql" .-> T_SEC
    S_BASE -. "CSV Parity Diff Engine" .-> T_VAL
```

### Terminal ASCII Architecture Overview

```text
+-----------------------------------------------------------------------------------+
|                            WSL / Linux Migration Host                             |
|                               (Control Plane Only)                                |
|                                                                                   |
|  +------------------------+     +--------------------+     +-------------------+  |
|  | sqlserver_migration.sh | --> | lib/connection.sh  | --> | Microsoft sqlcmd  |  |
|  |   (CLI Orchestrator)   |     | lib/validation.sh  |     |  (Encrypted TDS)  |  |
|  +-----------+------------+     +---------+----------+     +---------+---------+  |
|              |                            |                          |            |
|              v                            v                          |            |
|  +------------------------+     +--------------------+               |            |
|  |   scripts/*.sql (17)   |     | evidence/ & logs/  |               |            |
|  |   config.env (0600)    |     | security/ (0600)   |               |            |
|  +------------------------+     +--------------------+               |            |
+----------------------------------------------------------------------|------------+
                                                                       |
                       +-----------------------------------------------+
                       |
         +-------------v--------------+                 +--------------v-------------+
         |    SOURCE SQL INSTANCE     |                 |    TARGET SQL INSTANCE     |
         |    (Windows or Linux)      |                 |    (Windows or Linux)      |
         +----------------------------+                 +----------------------------+
         | 1. Auto-Discover Paths     |                 | 1. Auto-Discover Paths     |
         | 2. Inventory & Precheck    |                 | 2. Verify Disk Free Space  |
         | 3. Export Logins (SID+Hash)| --- Logins ---> | 3. Verify .bak Access      |
         | 4. Capture Object Baseline |                 | 4. RESTORE FILELISTONLY    |
         | 5. BACKUP (COPY_ONLY)      | === .bak =====> | 5. Dynamic RESTORE MOVE    |
         | 6. RESTORE VERIFYONLY      |  (SMB/SCP/SAN)  | 6. Import Logins & Roles   |
         +----------------------------+                 | 7. Validate Parity & Tune  |
                                                        +----------------------------+
```

---

## 2. End-to-End Migration Pipeline

When running `./sqlserver_migration.sh migrate <DB>` or `./sqlserver_migration.sh migrate-all`, the framework executes a deterministic, fail-fast pipeline:

```mermaid
sequenceDiagram
    autonumber
    actor Operator as DBA / Operator
    participant WSL as WSL Controller
    participant Src as Source SQL Server
    participant Share as Backup Storage (SMB/SCP)
    participant Tgt as Target SQL Server

    Operator->>WSL: ./sqlserver_migration.sh migrate-all
    
    rect rgb(30, 60, 90)
        Note over WSL,Tgt: Phase 1: Discovery & Pre-Flight Guardrails
        WSL->>Src: Execute discover.sql & precheck.sql
        WSL->>Tgt: Execute discover.sql & precheck.sql
        WSL->>WSL: Verify Source != Target & Validate Paths/Capacity
        WSL->>Src: Collect instance inventory (Jobs, Linked Servers, TDE)
    end

    rect rgb(45, 70, 50)
        Note over WSL,Src: Phase 2: Source Baseline & Login Export
        WSL->>Src: Export Logins (SID, Password Hash, Server Roles, Grants)
        Src-->>WSL: Save security/migration_logins.sql (chmod 600)
        loop For each Database in Scope
            WSL->>Src: Capture object counts & partition rowcounts
            Src-->>WSL: Save evidence/source_objects_<DB>.csv & source_rowcount_<DB>.csv
        end
    end

    rect rgb(80, 55, 35)
        Note over WSL,Tgt: Phase 3: Backup, Transfer & Dynamic Restore
        loop For each Database in Scope
            WSL->>Src: BACKUP DATABASE [DB] WITH COPY_ONLY, CHECKSUM
            Src->>Share: Write <DB>_<timestamp>.bak
            WSL->>Src: RESTORE VERIFYONLY FROM DISK
            WSL->>Tgt: Check .bak accessibility (xp_fileexist)
            WSL->>Tgt: RESTORE FILELISTONLY (Discover all .mdf, .ndf, .ldf)
            WSL->>Tgt: RESTORE DATABASE [DB] WITH MOVE (Auto-mapped to Target Data/Log paths)
        end
    end

    rect rgb(65, 40, 80)
        Note over WSL,Tgt: Phase 4: Security Import, Audit Validation & Optimization
        WSL->>Tgt: Apply security/migration_logins.sql (Idempotent SID matching)
        WSL->>Tgt: Compare Logins, Object Counts, Row Counts & Orphaned Users
        Tgt-->>WSL: Generate CSV Diffs & evidence/migration_summary.txt
        Operator->>WSL: ./sqlserver_migration.sh optimize
        WSL->>Tgt: Tune Memory, MAXDOP, TempDB, Compat Level, Query Store & Autogrowth
    end
```

---

## 3. Automatic Environment & Path Discovery Flow

Configuring `SOURCE_BACKUP_PATH="AUTO"`, `TARGET_BACKUP_PATH="AUTO"`, `TARGET_DATA_PATH="AUTO"`, and `TARGET_LOG_PATH="AUTO"` triggers dynamic multi-tier resolution without `xp_cmdshell`:

```mermaid
flowchart TD
    Start(["Path Config Value in config.env"]) --> CheckAuto{"Is Value == 'AUTO'?"}

    CheckAuto -- "No (Custom Override)" --> Custom["Use Explicit Path from config.env"]
    CheckAuto -- "Yes (AUTO)" --> TrySP["Query SERVERPROPERTY<br/>('InstanceDefaultDataPath' / Log / Backup)"]

    TrySP --> SPResult{"Returned Non-Empty?"}
    SPResult -- "Yes" --> Normalize["Normalize OS Path Separator<br/>('\' on Windows, '/' on Linux)"]
    SPResult -- "No (Legacy Windows SQL)" --> TryReg["Fallback: master.dbo.xp_instance_regread<br/>(DefaultData / DefaultLog / BackupDirectory)"]

    TryReg --> RegResult{"Returned Non-Empty?"}
    RegResult -- "Yes" --> Normalize
    RegResult -- "No / Unsupported" --> FailFast["ABORT: Never Guess Paths!<br/>Require Explicit Path in config.env"]

    Custom --> Normalize
    Normalize --> ValidateDir["Validate Directory via master.dbo.xp_fileexist<br/>(Under SQL Server Service Account Context)"]

    ValidateDir --> DirResult{"is_directory == 1?"}
    DirResult -- "No" --> FailDir["ABORT: Directory Missing or Inaccessible<br/>by SQL Server Service Account"]
    DirResult -- "Yes" --> VolCheck["Check Volume Capacity via<br/>sys.master_files + sys.dm_os_volume_stats"]

    VolCheck --> Ready(["Path Verified & Ready for Migration"])
```

### Key Discovery Guarantees
- **OS-Aware Separators**: Detects Windows (`\`) vs Linux (`/`) via `sys.dm_os_host_info` (with `@@VERSION` fallback).
- **Zero `xp_cmdshell`**: All directory and file accessibility checks run natively via `master.dbo.xp_fileexist`.
- **Dynamic Multi-File Relocation**: Queries `RESTORE FILELISTONLY` and maps every logical file (`Type = 'D'` -> `.mdf`/`.ndf` to `TARGET_DATA_PATH`, `Type = 'L'` -> `.ldf` to `TARGET_LOG_PATH`, `Type = 'S'` -> Filestream container).
- **Unrepresented Volume Advisory**: Because `sys.dm_os_volume_stats` only inspects volumes hosting files registered in `sys.master_files`, dedicated backup drives without database files are explicitly flagged as `NOT_IN_MASTER_FILES`.

---

## 4. Backup Transfer Topologies

The framework supports four `TRANSFER_MODE` architectures depending on network and storage layout:

```text
  [1] TRANSFER_MODE="smb" (Direct Network Share - Recommended for Windows)
  +------------------+          Writes .bak directly          +------------------------+
  | Source SQL Host  | =====================================> | \\<TargetIP>\sql.backup|
  +------------------+                                        |  (Target SMB Share)    |
                                                              +-----------+------------+
                                                                          |
                                                              Reads local/UNC path
                                                                          v
                                                              +------------------------+
                                                              |    Target SQL Host     |
                                                              +------------------------+

  [2] TRANSFER_MODE="scp" (Linux / SSH Host-to-Host)
  +------------------+       scp / rsync over SSH       +------------------+
  | Source SQL Host  | ===============================> | Target SQL Host  |
  +------------------+                                  +------------------+

  [3] TRANSFER_MODE="local" (Same Host / Pre-Mounted Shared SAN)
  +------------------+      Shared Cluster Volume       +------------------+
  | Source Instance  | <==============================> | Target Instance  |
  +------------------+                                  +------------------+

  [4] TRANSFER_MODE="manual" (Controlled Staging / Air-Gapped Transfer)
  Source Backup -> Operator copies .bak to Target -> Target Service Account Verifies & Restores
```

---

## 5. Post-Migration Target Optimization Flow

Newly restored databases often carry legacy compatibility levels, percentage-based autogrowth (`10%` or `1MB`), outdated statistics, and untuned instance defaults. Running `./sqlserver_migration.sh optimize [DB]` applies best-practice production tuning dynamically:

```mermaid
flowchart LR
    subgraph Instance["1. Instance-Level Tuning"]
        I1["Auto-Calculate Max Server Memory<br/>(Reserve OS RAM via sys.dm_os_sys_info)"]
        I2["Set MAXDOP (<= 8) &<br/>Cost Threshold for Parallelism (50)"]
        I3["Enable Backup Compression,<br/>Ad-Hoc Workloads & DAC"]
    end

    subgraph TempDB["2. TempDB Sizing"]
        T1["Pre-size All TempDB Data/Log Files<br/>to min 256 MB"]
        T2["Set Uniform 64 MB Fixed Autogrowth"]
    end

    subgraph Databases["3. User Database Modernization"]
        D1["Upgrade COMPATIBILITY_LEVEL<br/>to Native Target Engine (e.g. 150 / 160)"]
        D2["Enable QUERY_STORE (AUTO, 30d)<br/>PAGE_VERIFY CHECKSUM & Indirect Checkpoint (60s)"]
        D3["Replace Legacy 1MB / 10% Growth<br/>with Fixed 64MB-512MB Autogrowth"]
        D4["Set Owner to [sa], Run DBCC UPDATEUSAGE<br/>& EXEC sp_updatestats"]
    end

    Instance --> TempDB --> Databases
```

---

## 6. Directory Structure

```text
sqlserver_migration/
├── sqlserver_migration.sh          # Main CLI entrypoint & workflow orchestrator
├── config.env.example              # Sanitized configuration template (AUTO path discovery)
├── databases.txt                   # Target database list template
├── install_dependencies.sh         # Automated Microsoft ODBC 18 & sqlcmd installer
├── test_migration.sh               # 28-assertion static & mock self-test suite
├── README.md                       # Architecture & operational documentation
├── .gitignore                      # Strict exclusion of credentials, backups & prod evidence
├── lib/
│   ├── common.sh                   # File locking, config validator, SQL identifier guards
│   ├── connection.sh               # Credential isolation, sqlcmd wrapper, path discovery engine
│   ├── logging.sh                  # Timestamped structured logging & secret redaction
│   └── validation.sh               # CSV comparison engine & audit report generator
├── scripts/
│   ├── discover.sql                # Host OS, default paths, xp_fileexist & volume capacity discovery
│   ├── precheck.sql                # Instance readiness & environmental checks
│   ├── inventory.sql               # Linked servers, Agent jobs, TDE, CDC & certificates audit
│   ├── export_logins.sql           # SID + password hash login & server role generator
│   ├── backup.sql                  # COPY_ONLY full database backup with CHECKSUM
│   ├── backup_verify.sql           # Remote file check & RESTORE VERIFYONLY
│   ├── restore_filelist.sql        # RESTORE FILELISTONLY parser for multi-file databases
│   ├── restore.sql                 # Dynamic RESTORE DATABASE ... WITH MOVE execution
│   ├── optimize_target.sql         # Post-migration instance, TempDB & database optimizer
│   ├── baseline_objects.sql        # Source schema object inventory
│   ├── baseline_rowcount.sql       # Source table row counts (METADATA or EXACT)
│   ├── validate_logins.sql         # Target login parity extractor
│   ├── validate_permissions.sql    # Server role & permission comparison query
│   ├── validate_objects.sql        # Target schema object inventory
│   ├── validate_rowcount.sql       # Target table row counts
│   ├── validate_orphaned_users.sql # Orphaned database user SID detector
│   └── validate_integrity.sql      # Post-restore DBCC CHECKDB verification
├── backup/                         # Local backup metadata pointers (.gitkeep)
├── security/                       # Exported login scripts - chmod 600 (.gitkeep)
├── evidence/                       # Side-by-side CSV comparisons & summary reports (.gitkeep)
└── logs/                           # Timestamped execution logs (.gitkeep)
```

---

## 7. Configuration Guide

1. Copy the template to `config.env` and restrict file permissions:
   ```bash
   cp config.env.example config.env
   chmod 600 config.env
   ```
2. Edit `config.env` with your environment endpoints:
   ```bash
   # Source & Target Endpoints
   SOURCE_HOST="192.168.1.100"
   SOURCE_PORT="1433"
   SOURCE_USER="sa"
   SOURCE_PASSWORD=""              # Leave empty for interactive prompt or set with chmod 600

   TARGET_HOST="192.168.1.200"
   TARGET_PORT="1433"
   TARGET_USER="sa"
   TARGET_PASSWORD=""

   # Automatic Path Discovery ("AUTO" discovers from SQL Server; or specify explicit path)
   SOURCE_BACKUP_PATH="AUTO"
   TARGET_BACKUP_PATH="AUTO"
   TARGET_DATA_PATH="AUTO"
   TARGET_LOG_PATH="AUTO"

   # Backup Transfer Mechanism (manual | smb | scp | local)
   TRANSFER_MODE="smb"
   SMB_SHARE_PATH="\\\\192.168.1.200\\sql.backup"

   # Safety & Validation Controls
   BACKUP_COMPRESSION="YES"
   BACKUP_CHECKSUM="YES"
   ALLOW_REPLACE="NO"              # Prevents accidental database overwrite unless confirmed
   RENAME_EXISTING="NO"            # Set YES to preserve existing DB as <DB>_old_<timestamp>
   TRUST_SERVER_CERTIFICATE="YES"
   ENCRYPT_CONNECTION="YES"
   ROWCOUNT_MODE="METADATA"        # METADATA (fast sys.partitions) | EXACT (COUNT_BIG(*))
   RUN_DBCC_CHECKDB="NO"
   ```
3. List databases to migrate in `databases.txt` (one database per line).

---

## 8. CLI Command Reference

| Command | Description |
| :--- | :--- |
| `./sqlserver_migration.sh help` | Display full CLI usage and options |
| `./sqlserver_migration.sh discover` | Discover & display Source and Target OS, versions, paths, and disk capacity side by side |
| `./sqlserver_migration.sh precheck` | Verify connectivity, path validity, identity separation, and disk space |
| `./sqlserver_migration.sh inventory` | Audit server objects (Agent Jobs, Linked Servers, TDE, Triggers) and flag manual actions |
| `./sqlserver_migration.sh export-logins` | Export SQL & Windows logins (preserving SIDs & password hashes) and server roles |
| `./sqlserver_migration.sh import-logins` | Apply exported logins and roles idempotently to the Target instance |
| `./sqlserver_migration.sh baseline <DB>` | Capture source object counts and table row counts before backup |
| `./sqlserver_migration.sh backup <DB>` | Execute `BACKUP DATABASE ... WITH COPY_ONLY, CHECKSUM` on Source |
| `./sqlserver_migration.sh verify-backup <DB>` | Verify backup readability and run `RESTORE VERIFYONLY` |
| `./sqlserver_migration.sh restore <DB> [--replace]` | Dynamically generate `MOVE` clauses for all files and restore on Target |
| `./sqlserver_migration.sh validate <DB>` | Compare Target objects, row counts, and orphaned users against Source baseline |
| `./sqlserver_migration.sh validate-logins` | Verify login presence, SID parity, and status between Source and Target |
| `./sqlserver_migration.sh validate-all` | Run validation across all logins and all databases in `databases.txt` |
| `./sqlserver_migration.sh optimize [DB]` | Tune Target server memory/MAXDOP, TempDB, compatibility level, Query Store & autogrowth |
| `./sqlserver_migration.sh migrate <DB>` | Run full end-to-end migration pipeline for a single database |
| `./sqlserver_migration.sh migrate-all` | Run full end-to-end batch migration for all databases in `databases.txt` |

### Global Flags
- `--config <path>`: Use an alternate configuration file (default: `config.env`).
- `--dry-run`: Simulate full discovery, path relocation, and workflow without modifying Source or Target.
- `--replace`: Permit restoring over an existing database on Target (requires `ALLOW_REPLACE="YES"` and confirmation).
- `--non-interactive`: Run in unattended CI/automation mode without prompts.

### Existing Target Database Cutover

The default is safe: an existing target database is not overwritten. Set one mode explicitly in `config.env`:

```bash
# Option A: Preserve existing target DB as <DB>_old_<YYYYMMDD_HHMMSS>, then restore
# In config.env: RENAME_EXISTING="YES"
./sqlserver_migration.sh migrate-all --non-interactive

# Option B: Overwrite existing target DB (fast cutover)
# In config.env: ALLOW_REPLACE="YES"
./sqlserver_migration.sh migrate-all --replace --non-interactive
```

`RENAME_EXISTING="YES"` renames each existing database to `<DB>_old_<YYYYMMDD_HHMMSS>` before restore. An empty `databases.txt` stops `migrate-all` and `validate-all` instead of reporting a false success. `optimize` logs SQL output to `evidence/optimize_<DB>.txt` and the run log for troubleshooting.

---

## 9. Operational Runbooks

### Runbook A: Environment Discovery & Pre-Flight Audit
```bash
# 1. Inspect Source and Target environments side-by-side
./sqlserver_migration.sh discover

# 2. Run prechecks and generate instance dependency inventory
./sqlserver_migration.sh precheck
./sqlserver_migration.sh inventory
cat evidence/manual_actions.txt
```

### Runbook B: Dry-Run Simulation
```bash
# Simulate a single-database or full-batch migration safely
./sqlserver_migration.sh migrate BillingDB --dry-run
./sqlserver_migration.sh migrate-all --dry-run
```

### Runbook C: Production Batch Migration & Target Optimization
```bash
# 1. Execute full batch migration (Logins + All Databases in databases.txt + Validation)
./sqlserver_migration.sh migrate-all

# 2. Apply post-migration engine & database performance optimizations on Target
./sqlserver_migration.sh optimize

# 3. Review final audit summary
cat evidence/migration_summary.txt
```

---

## 10. Testing & Verification Suite

Run the built-in self-test suite (28 assertions covering syntax, SQL injection guards, credential/hash redaction, Windows/Linux path normalization, discovery stream parsing, CSV parity diffing, dry-run execution, and mocked multi-file `RESTORE WITH MOVE`):

```bash
./test_migration.sh
```

---

## 11. Rollback Procedure

Because all backups use `COPY_ONLY` and source databases remain online and unmodified:
1. **Zero Source Impact**: The source SQL Server instance remains completely untouched throughout the migration.
2. **Instant Application Fallback**: If post-migration validation fails during a cutover window, keep application connection strings pointed at the Source instance.
3. **Target Cleanup**: To remove a restored database from the Target instance:
   ```sql
   ALTER DATABASE [YourDatabase] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
   DROP DATABASE [YourDatabase];
   ```
