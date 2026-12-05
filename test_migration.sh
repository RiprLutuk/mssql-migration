#!/usr/bin/env bash
# ==============================================================================
# Script: test_migration.sh
# Purpose: Assert-based static and mock self-check test suite (no frameworks)
# Note: Performs static analysis and mock unit testing; does not claim live SQL
#       Server integration testing.
# ==============================================================================

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

source "${SCRIPT_DIR}/lib/logging.sh"
source "${SCRIPT_DIR}/lib/common.sh"
source "${SCRIPT_DIR}/lib/connection.sh"
source "${SCRIPT_DIR}/lib/validation.sh"

TEST_COUNT=0
PASS_COUNT=0

assert() {
    local condition="$1"
    local desc="$2"
    TEST_COUNT=$((TEST_COUNT + 1))
    if eval "$condition"; then
        printf "[PASS] %s\n" "$desc"
        PASS_COUNT=$((PASS_COUNT + 1))
    else
        printf "[FAIL] %s\n" "$desc" >&2
        exit 1
    fi
}

echo "=== Running SQL Server Migration Framework Test Suite (Static & Mock) ==="

# 1. Static Syntax Check (bash -n)
assert "bash -n sqlserver_migration.sh install_dependencies.sh lib/*.sh" "Static bash -n syntax validation across all scripts"

# 2. CLI Help Command & discover subcommand presence
out=$(./sqlserver_migration.sh help 2>&1)
assert "[[ \"$out\" =~ 'SQL Server Migration Framework' ]]" "CLI help output displays usage"
assert "[[ \"$out\" =~ 'discover' ]]" "CLI help lists 'discover' command"

# 3. Invalid Database Identifier Prevention (SQL Injection Protection)
assert "! validate_dbname 'bad_db; DROP TABLE users;--' 2>/dev/null" "SQL injection identifier rejected"
assert "! validate_dbname 'master' 2>/dev/null" "System database rejected from migration scope"
assert "validate_dbname 'BillingDB_2026' 2>/dev/null" "Valid alphanumeric/underscore DB name accepted"

# 4. Config Validation & AUTO defaults
TEST_CONFIG="/tmp/test_invalid_config.env"
cat << 'CFG' > "$TEST_CONFIG"
SOURCE_HOST=""
SOURCE_PORT="99999"
TARGET_HOST="192.168.1.200"
TARGET_PORT="1433"
SOURCE_USER="sa"
TARGET_USER="sa"
CFG
assert "! (load_config '$TEST_CONFIG' 2>/dev/null)" "Invalid port and missing host correctly flagged"
rm -f "$TEST_CONFIG"

# 5. Windows and Linux Path Separator Handling
win_p1=$(combine_remote_path 'C:\SQLBackups' 'BillingDB.bak' '\')
win_p2=$(combine_remote_path 'D:\SQLData\' 'BillingDB.mdf')
lnx_p1=$(combine_remote_path '/var/opt/mssql/data' 'BillingDB.mdf' '/')
lnx_p2=$(combine_remote_path '/var/opt/mssql/backup/' 'BillingDB.bak')
assert "[[ '$win_p1' == 'C:\SQLBackups\BillingDB.bak' ]]" "Windows path combination without trailing backslash"
assert "[[ '$win_p2' == 'D:\SQLData\BillingDB.mdf' ]]" "Windows path combination normalizes trailing backslash"
assert "[[ '$lnx_p1' == '/var/opt/mssql/data/BillingDB.mdf' ]]" "Linux path combination without trailing slash"
assert "[[ '$lnx_p2' == '/var/opt/mssql/backup/BillingDB.bak' ]]" "Linux path combination normalizes trailing slash"

# 6. Password & Hash Redaction
raw_log="Connecting with Password=SuperSecret123; and CREATE LOGIN usr WITH PASSWORD = 0x0200ABCD1234 HASHED, SID = 0x01;"
redacted=$(redact_sensitive "$raw_log")
assert "[[ ! \"$redacted\" =~ 'SuperSecret123' ]]" "Password string successfully redacted"
assert "[[ ! \"$redacted\" =~ '0x0200ABCD1234' ]]" "Password hash successfully redacted"

# 7. Mock Discovery Parsing: AUTO Resolution (Windows Source -> Linux Target) & Volume Limitation
mock_win_stream="META|MachineName|WIN-SRC01
META|ServerName|WIN-SRC01\\INST1
META|InstanceName|INST1
META|Edition|Enterprise Edition (64-bit)
META|ProductVersion|15.0.4312.2
META|ProductLevel|CU20
META|Collation|SQL_Latin1_General_CP1_CI_AS
META|ProcessID|4412
META|HostOS|Windows (Windows Server 2019)
META|PathSep|\\
META|DefaultDataPath|E:\\SQLData
META|DefaultLogPath|F:\\SQLLog
META|DefaultBackupPath|G:\\SQLBackup
META|EffectiveDataPath|E:\\SQLData
META|EffectiveLogPath|F:\\SQLLog
META|EffectiveBackupPath|G:\\SQLBackup
META|DataPathStatus|VALID
META|LogPathStatus|VALID
META|BackupPathStatus|VALID
META|BackupVolumeCoverage|NOT_IN_MASTER_FILES
VOLUME|E:\\|120.00 GB free / 500.00 GB total (24.0% free)
MASTER_FILE|master:master (ROWS)|C:\\MSSQL\\DATA\\master.mdf [8.00 MB]"

mock_lnx_stream="META|MachineName|LNX-TGT01
META|ServerName|LNX-TGT01
META|InstanceName|MSSQLSERVER
META|Edition|Standard Edition (64-bit)
META|ProductVersion|16.0.4135.4
META|ProductLevel|CU14
META|Collation|SQL_Latin1_General_CP1_CI_AS
META|ProcessID|9102
META|HostOS|Linux (Ubuntu 22.04 LTS)
META|PathSep|/
META|DefaultDataPath|/var/opt/mssql/data
META|DefaultLogPath|/var/opt/mssql/log
META|DefaultBackupPath|/var/opt/mssql/backup
META|EffectiveDataPath|/custom/mssql/data
META|EffectiveLogPath|/var/opt/mssql/log
META|EffectiveBackupPath|/var/opt/mssql/backup
META|DataPathStatus|VALID
META|LogPathStatus|VALID
META|BackupPathStatus|VALID
META|BackupVolumeCoverage|REPRESENTED
VOLUME|/var/opt/mssql|350.00 GB free / 1000.00 GB total (35.0% free)
MASTER_FILE|master:master (ROWS)|/var/opt/mssql/data/master.mdf [8.00 MB]"

_parse_discovery_stream "SOURCE" "$mock_win_stream"
_parse_discovery_stream "TARGET" "$mock_lnx_stream"

SOURCE_HOST="10.0.0.1"
TARGET_HOST="10.0.0.2"
validate_source_discovery 2>/dev/null
validate_target_discovery 2>/dev/null

assert "[[ '$SOURCE_BACKUP_PATH' == 'G:\SQLBackup' ]]" "AUTO SOURCE_BACKUP_PATH resolved to discovered default"
assert "[[ '$TARGET_DATA_PATH' == '/custom/mssql/data' ]]" "Custom TARGET_DATA_PATH override preserved over default"
assert "[[ '$TARGET_LOG_PATH' == '/var/opt/mssql/log' ]]" "AUTO TARGET_LOG_PATH resolved to discovered Linux path"
assert "[[ '$TARGET_BACKUP_PATH' == '/var/opt/mssql/backup' ]]" "AUTO TARGET_BACKUP_PATH resolved to discovered Linux path"
assert "[[ '${SRC_META[BackupVolumeCoverage]}' == 'NOT_IN_MASTER_FILES' ]]" "Unrepresented backup volume limitation identified"

# 8. Discovery Failure Safeguard (No Guessing When Unresolved & Directory Validation)
SRC_META[EffectiveBackupPath]=""
assert "! (validate_source_discovery 2>/dev/null)" "Fails when AUTO discovery returns empty path instead of guessing"

TGT_META[EffectiveDataPath]="/missing/dir"
TGT_META[DataPathStatus]="MISSING"
assert "! (validate_target_discovery 2>/dev/null)" "Fails when target restore directory does not exist on host"

# 9. Comparison Logic with Mock CSV Data
TMP_SRC="/tmp/test_src_rc.csv"
TMP_TGT="/tmp/test_tgt_rc.csv"
TMP_OUT="/tmp/test_cmp_rc.csv"

cat << 'CSV' > "$TMP_SRC"
Schema,Table,RowCount
dbo,Orders,1000
dbo,Users,50
CSV

cat << 'CSV' > "$TMP_TGT"
Schema,Table,RowCount
dbo,Orders,1000
dbo,Users,49
CSV

compare_rowcounts "$TMP_SRC" "$TMP_TGT" "$TMP_OUT"
orders_status=$(grep "dbo,Orders," "$TMP_OUT" | cut -d',' -f6)
users_status=$(grep "dbo,Users," "$TMP_OUT" | cut -d',' -f6)
users_diff=$(grep "dbo,Users," "$TMP_OUT" | cut -d',' -f5)

assert "[[ '$orders_status' == 'PASS' ]]" "Rowcount match resolves to PASS"
assert "[[ '$users_status' == 'FAIL' ]]" "Rowcount discrepancy resolves to FAIL"
assert "[[ '$users_diff' == '-1' ]]" "Difference correctly calculated as -1"
rm -f "$TMP_SRC" "$TMP_TGT" "$TMP_OUT"

# 10. End-to-End Dry-Run CLI Execution (discover & migrate) using isolated temp config
DRY_DIR="/tmp/sqlmig_test_$$"
mkdir -p "$DRY_DIR"/{backup,security,evidence,logs}
DRY_CFG="${DRY_DIR}/test_dry.env"
sed -e "s|./backup|${DRY_DIR}/backup|g" \
    -e "s|./security|${DRY_DIR}/security|g" \
    -e "s|./evidence|${DRY_DIR}/evidence|g" \
    -e "s|./logs|${DRY_DIR}/logs|g" config.env.example > "$DRY_CFG"

disc_out=$(./sqlserver_migration.sh discover --config "$DRY_CFG" --dry-run --non-interactive 2>&1)
assert "[[ \"$disc_out\" =~ 'SIDE-BY-SIDE' && \"$disc_out\" =~ 'Effective Backup Path' ]]" "CLI 'discover --dry-run' renders side-by-side table"

mig_out=$(./sqlserver_migration.sh migrate BillingDB --config "$DRY_CFG" --dry-run --non-interactive 2>&1)
assert "[[ \"$mig_out\" =~ 'Relocating [BillingDB]' && \"$mig_out\" =~ 'OVERALL_STATUS' || \"$mig_out\" =~ 'Overall Status      : SUCCESS' ]]" "CLI 'migrate --dry-run' integrates discovery and file MOVE relocation"
rm -rf "$DRY_DIR"

echo "========================================================="
printf "All %d assertions (Static & Mock Tests) passed!\n" "$PASS_COUNT"
echo "Note: Live SQL Server integration tests require active instances."
echo "========================================================="

# 11. Mock RESTORE FILELISTONLY -> Multi-File MOVE Generation (mdf, ndf, ldf) on Linux Target
MOCK_CFG="/tmp/test_mock_cfg.env"
cat << 'MCFG' > "$MOCK_CFG"
SOURCE_HOST="10.10.1.1"
SOURCE_PORT="1433"
SOURCE_USER="sa"
SOURCE_PASSWORD="mock_src_pwd"
TARGET_HOST="10.10.1.2"
TARGET_PORT="1433"
TARGET_USER="sa"
TARGET_PASSWORD="mock_tgt_pwd"
SOURCE_BACKUP_PATH="AUTO"
TARGET_BACKUP_PATH="AUTO"
TARGET_DATA_PATH="AUTO"
TARGET_LOG_PATH="AUTO"
MCFG

MOCK_SCRIPT="/tmp/mock_sqlcmd_handler.sh"
cat << 'MSH' > "$MOCK_SCRIPT"
#!/usr/bin/env bash
args="$*"
if [[ "$args" == *"discover.sql"* ]]; then
    cat << 'OUT'
META|MachineName|LNX-TGT01
META|ServerName|LNX-TGT01
META|InstanceName|MSSQLSERVER
META|Edition|Standard Edition
META|ProductVersion|16.0.4135.4
META|ProductLevel|CU14
META|Collation|SQL_Latin1_General_CP1_CI_AS
META|ProcessID|9102
META|HostOS|Linux (Ubuntu 22.04)
META|PathSep|/
META|DefaultDataPath|/var/opt/mssql/data
META|DefaultLogPath|/var/opt/mssql/log
META|DefaultBackupPath|/var/opt/mssql/backup
META|EffectiveDataPath|/var/opt/mssql/data
META|EffectiveLogPath|/var/opt/mssql/log
META|EffectiveBackupPath|/var/opt/mssql/backup
META|DataPathStatus|VALID
META|LogPathStatus|VALID
META|BackupPathStatus|VALID
META|BackupVolumeCoverage|REPRESENTED
VOLUME|/var/opt/mssql|200.00 GB free / 500.00 GB total (40.0% free)
OUT
elif [[ "$args" == *"restore_filelist.sql"* ]]; then
    printf "PrimaryData|D:\\Data\\Sales.mdf|D|PRIMARY\nSecondaryData|D:\\Data\\Sales_2.ndf|D|FG2\nLogFile|L:\\Log\\Sales_log.ldf|L|NULL\n"
elif [[ "$args" == *"SELECT database_id"* ]]; then
    printf ""
elif [[ "$args" == *"restore.sql"* ]]; then
    printf "EXECUTED_MOVE: %s\n" "$args"
elif [[ "$args" == *"optimize_target.sql"* ]]; then
    echo "MOCK_OPTIMIZE_ERR: Msg 5069"
    exit 1
fi
MSH
chmod +x "$MOCK_SCRIPT"

mock_restore_out=$(MOCK_SQLCMD=1 MOCK_HANDLER="$MOCK_SCRIPT" ./sqlserver_migration.sh restore SalesDB --config "$MOCK_CFG" --non-interactive 2>&1)
assert "[[ \"$mock_restore_out\" =~ \"MOVE N''PrimaryData'' TO N''/var/opt/mssql/data/SalesDB_PrimaryData.mdf''\" ]]" "Mock restore relocates primary .mdf with Linux path separator"
assert "[[ \"$mock_restore_out\" =~ \"MOVE N''SecondaryData'' TO N''/var/opt/mssql/data/SalesDB_SecondaryData.ndf''\" ]]" "Mock restore relocates secondary .ndf file"
assert "[[ \"$mock_restore_out\" =~ \"MOVE N''LogFile'' TO N''/var/opt/mssql/log/SalesDB_LogFile.ldf''\" ]]" "Mock restore relocates .ldf log file to discovered log path"

MOCK_DIR=$(mktemp -d)
cp -r sqlserver_migration.sh lib scripts "$MOCK_DIR"/
cp "$MOCK_CFG" "$MOCK_DIR/mock.env"
printf '# empty\n' > "$MOCK_DIR/databases.txt"
empty_out=$(cd "$MOCK_DIR" && MOCK_SQLCMD=1 ./sqlserver_migration.sh migrate-all --config mock.env --dry-run 2>&1 || true)
assert "[[ \"$empty_out\" == *'No databases in scope.'* && \"$empty_out\" != *'completed successfully'* ]]" "Empty databases.txt fails fast in migrate-all"
opt_out=$(cd "$MOCK_DIR" && MOCK_SQLCMD=1 MOCK_HANDLER="$MOCK_SCRIPT" ./sqlserver_migration.sh optimize --config mock.env 2>&1 || true)
assert "[[ \"$opt_out\" == *'MOCK_OPTIMIZE_ERR'* && -f \"$MOCK_DIR/evidence/optimize_ALL.txt\" ]]" "Optimize captures SQL error to evidence and log"
rm -rf "$MOCK_DIR"

rm -f "$MOCK_CFG" "$MOCK_SCRIPT"
printf "Mock restore assertions passed! Total assertions passed: %d\n" "$PASS_COUNT"
