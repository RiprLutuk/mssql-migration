#!/usr/bin/env bash
# ==============================================================================
# Script: sqlserver_migration.sh
# Purpose: Production-grade SQL Server Migration Automation Framework (WSL Controller)
#
# Usage:
#   ./sqlserver_migration.sh [COMMAND] [DATABASE_NAME] [OPTIONS]
#
# Commands:
#   help                         Show this help documentation
#   discover                     Discover & display Source/Target OS, versions, paths & space
#   precheck                     Run pre-flight connectivity, discovery, version & disk checks
#   inventory                    Discover instance inventory & manual action items
#   export-logins                Export SQL/Windows logins, roles, and permissions
#   import-logins                Import logins, roles, and permissions into target
#   baseline <DB>                Capture schema objects & rowcount baseline from source
#   backup <DB>                  Execute COPY_ONLY backup on source SQL Server
#   verify-backup <DB>           Verify backup integrity via RESTORE VERIFYONLY
#   restore <DB> [--replace]     Restore database to target with automatic file relocation
#   validate <DB>                Validate restored DB against source baseline
#   validate-logins              Compare source and target server logins & roles
#   validate-all                 Validate all databases from databases.txt and logins
#   optimize [DB]                Apply target instance & database performance tuning
#   migrate <DB> [OPTIONS]       Execute end-to-end migration for single database
#   migrate-all [OPTIONS]        Execute end-to-end migration for all databases
#
# Options:
#   --config <path>              Path to custom configuration file (default: config.env)
#   --dry-run                    Simulate operations without altering databases
#   --replace                    Allow restoring with overwrite (requires approval)
#   --non-interactive            Bypass interactive prompts (affirmative answers)
# ==============================================================================

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

# Source library modules
# shellcheck source=lib/logging.sh
source "${SCRIPT_DIR}/lib/logging.sh"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
# shellcheck source=lib/connection.sh
source "${SCRIPT_DIR}/lib/connection.sh"
# shellcheck source=lib/validation.sh
source "${SCRIPT_DIR}/lib/validation.sh"

# Default runtime flags
CONFIG_FILE="${SCRIPT_DIR}/config.env"
DRY_RUN="NO"
FORCE_REPLACE="NO"
NON_INTERACTIVE="NO"
COMMAND=""
TARGET_DB=""

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            help|--help|-h)
                show_help
                exit 0
                ;;
            discover|precheck|inventory|export-logins|import-logins|validate-logins|validate-all|migrate-all)
                COMMAND="$1"
                shift
                ;;
            baseline|backup|verify-backup|restore|validate|migrate|optimize)
                COMMAND="$1"
                shift
                if [[ $# -gt 0 && ! "$1" =~ ^-- ]]; then
                    TARGET_DB="$1"
                    shift
                fi
                ;;
            --config)
                shift
                [[ $# -gt 0 ]] || { log_error "Option --config requires a path argument."; exit 1; }
                CONFIG_FILE="$1"
                shift
                ;;
            --dry-run)
                DRY_RUN="YES"
                shift
                ;;
            --replace)
                FORCE_REPLACE="YES"
                shift
                ;;
            --non-interactive)
                NON_INTERACTIVE="YES"
                shift
                ;;
            *)
                log_error "Unknown option or argument: '$1'"
                show_help
                exit 1
                ;;
        esac
    done

    if [[ -z "$COMMAND" ]]; then
        show_help
        exit 1
    fi
}

show_help() {
    cat << 'HLP'
SQL Server Migration Framework - WSL Controller
Usage: ./sqlserver_migration.sh [COMMAND] [DATABASE] [OPTIONS]

Commands:
  help                         Display this help message
  discover                     Discover & display Source and Target environment, paths, and capacity
  precheck                     Verify connectivity, automatic path discovery, and volume capacity
  inventory                    Collect instance inventory and generate manual action report
  export-logins                Export logins, roles, and permissions to security/migration_logins.sql
  import-logins                Apply exported logins and roles to target instance
  baseline <DB>                Capture baseline objects and row counts from source DB
  backup <DB>                  Perform COPY_ONLY backup on source SQL Server
  verify-backup <DB>           Verify backup set using RESTORE VERIFYONLY
  restore <DB> [--replace]     Restore database to target instance with automatic file MOVE
  validate <DB>                Validate restored database against source baseline
  validate-logins              Validate login parity between source and target
  validate-all                 Run full validation on all databases and logins
  optimize [DB]                Apply target instance & database performance tuning
  migrate <DB> [OPTIONS]       Execute complete end-to-end migration for single DB
  migrate-all [OPTIONS]        Execute complete end-to-end migration for all DBs in databases.txt

Options:
  --config <path>              Specify alternative config file (default: config.env)
  --dry-run                    Simulate execution without modifying state
  --replace                    Allow database overwrite on target (guarded confirmation)
  --non-interactive            Proceed without interactive confirmation prompts

Config Modes (config.env):
  ALLOW_REPLACE="YES"          Allow overwrite when paired with --replace
  RENAME_EXISTING="YES"        Rename existing target DB to <DB>_old_<timestamp> before restore
HLP
}

# ------------------------------------------------------------------------------
# Core Workflow Implementations
# ------------------------------------------------------------------------------

cmd_discover() {
    log_info "Running environment and filesystem path discovery..."
    timer_start

    test_connection_source
    test_connection_target

    discover_source
    discover_target
    render_discovery_report

    verify_instances_differ
    validate_source_discovery
    validate_target_discovery

    if [[ -n "$SOURCE_BACKUP_PATH" && "$SOURCE_BACKUP_PATH" == "$TARGET_BACKUP_PATH" && "$SHARED_STORAGE_WARNED" == "NO" ]]; then
        log_warn "NOTE: Source and Target effective backup paths match ('${SOURCE_BACKUP_PATH}'). Identical local path strings on distinct servers do NOT imply shared storage."
        SHARED_STORAGE_WARNED="YES"
    fi

    log_success "Environment discovery completed in $(timer_stop). Report saved to ${EVIDENCE_DIR}/discovery_comparison.txt."
}

cmd_precheck() {
    log_info "Starting pre-flight checks..."
    timer_start

    test_connection_source
    test_connection_target
    ensure_discovery "BOTH"
    verify_instances_differ
    render_discovery_report >/dev/null

    log_info "Capturing source instance properties and drive capacity..."
    run_sql_source -i "${SCRIPT_DIR}/scripts/precheck.sql" > "${EVIDENCE_DIR}/source_precheck.txt"

    log_info "Capturing target instance properties and drive capacity..."
    run_sql_target -i "${SCRIPT_DIR}/scripts/precheck.sql" > "${EVIDENCE_DIR}/target_precheck.txt"

    log_info "Effective Source Backup Path : $SOURCE_BACKUP_PATH"
    log_info "Effective Target Backup Path : $TARGET_BACKUP_PATH"
    log_info "Effective Target Data Path   : $TARGET_DATA_PATH"
    log_info "Effective Target Log Path    : $TARGET_LOG_PATH"

    log_success "Precheck completed in $(timer_stop). Evidence saved to ${EVIDENCE_DIR}/."
}

cmd_inventory() {
    log_info "Collecting instance-level inventory..."
    timer_start

    run_sql_source -s "," -W -i "${SCRIPT_DIR}/scripts/inventory.sql" > "${EVIDENCE_DIR}/source_inventory.csv"
    run_sql_target -s "," -W -i "${SCRIPT_DIR}/scripts/inventory.sql" > "${EVIDENCE_DIR}/target_inventory.csv"

    local manual_actions_file="${EVIDENCE_DIR}/manual_actions.txt"
    {
        echo "================================================================================"
        echo "MANUAL ACTIONS & DEPENDENCY REVIEW REPORT"
        echo "Generated: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "================================================================================"
        echo ""
        echo "[1] SQL Server Agent Jobs:"
        grep "AGENT_JOB" "${EVIDENCE_DIR}/source_inventory.csv" 2>/dev/null || echo "None detected."
        echo ""
        echo "[2] Linked Servers:"
        grep "LINKED_SERVER" "${EVIDENCE_DIR}/source_inventory.csv" 2>/dev/null || echo "None detected."
        echo ""
        echo "[3] Cryptographic Objects (Certificates / Keys / Credentials):"
        grep -E "SECURITY_CRYPTO|CREDENTIAL" "${EVIDENCE_DIR}/source_inventory.csv" 2>/dev/null || echo "None detected."
        echo ""
        echo "[4] Feature Dependencies (CDC, Service Broker, Availability Groups):"
        grep "FEATURE_DEPENDENCY" "${EVIDENCE_DIR}/source_inventory.csv" 2>/dev/null || echo "None detected."
        echo ""
        echo "[5] Database Mail Profiles:"
        grep "DB_MAIL_PROFILE" "${EVIDENCE_DIR}/source_inventory.csv" 2>/dev/null || echo "None detected."
        echo "================================================================================"
    } > "$manual_actions_file"

    log_success "Inventory complete in $(timer_stop). Review ${manual_actions_file}."
}

cmd_export_logins() {
    log_info "Exporting logins, server roles, and permissions from source..."
    timer_start

    local export_file="${SECURITY_DIR}/migration_logins.sql"
    touch "$export_file"
    chmod 600 "$export_file"

    run_sql_source -s "," -W -h -1 -i "${SCRIPT_DIR}/scripts/validate_logins.sql" > "${EVIDENCE_DIR}/source_logins.csv" || true

    if [[ "$DRY_RUN" == "YES" ]]; then
        log_info "[DRY-RUN] Simulating login export..."
        echo "-- DRY RUN LOGIN SCRIPT" > "$export_file"
    else
        run_sql_source -h -1 -W -y 0 -v DefaultDBFallback="$DEFAULT_DB_FALLBACK" -i "${SCRIPT_DIR}/scripts/export_logins.sql" > "$export_file"
    fi

    if ! grep -q "CREATE LOGIN" "$export_file" && ! grep -q "DRY RUN" "$export_file"; then
        log_warn "No custom SQL/Windows logins exported (or only system logins exist)."
    else
        log_success "Login migration script generated: $export_file ($(wc -l < "$export_file") lines)."
    fi

    log_success "Export logins finished in $(timer_stop)."
}

cmd_import_logins() {
    log_info "Applying logins, server roles, and permissions to target..."
    timer_start

    local import_file="${SECURITY_DIR}/migration_logins.sql"
    if [[ ! -f "$import_file" || ! -s "$import_file" ]]; then
        log_error "Exported login file not found or empty: $import_file. Run 'export-logins' first."
        return 1
    fi

    run_sql_target -s "," -W -h -1 -i "${SCRIPT_DIR}/scripts/validate_logins.sql" > "${EVIDENCE_DIR}/target_logins_before.csv" || true

    log_info "Executing $import_file against target instance..."
    run_sql_target -i "$import_file"

    run_sql_target -s "," -W -h -1 -i "${SCRIPT_DIR}/scripts/validate_logins.sql" > "${EVIDENCE_DIR}/target_logins.csv" || true

    compare_logins "${EVIDENCE_DIR}/source_logins.csv" "${EVIDENCE_DIR}/target_logins.csv" "${EVIDENCE_DIR}/login_comparison.csv"
    render_diff_summary "${EVIDENCE_DIR}/login_comparison.csv" "LOGIN COMPARISON SUMMARY" "${EVIDENCE_DIR}/validation_diff.txt"

    log_success "Import logins finished in $(timer_stop)."
}

cmd_baseline() {
    local db="$1"
    validate_dbname "$db" || return 1
    log_info "Capturing source baseline for database: [$db]..."
    timer_start

    local tmp_o="/tmp/sqlmig_src_obj_${db}_$$.csv" tmp_r="/tmp/sqlmig_src_rc_${db}_$$.csv"
    register_temp_file "$tmp_o"; register_temp_file "$tmp_r"
    run_sql_source -s "," -W -h -1 -v DatabaseName="$db" -i "${SCRIPT_DIR}/scripts/baseline_objects.sql" > "$tmp_o"
    cp "$tmp_o" "${EVIDENCE_DIR}/source_objects_${db}.csv"
    run_sql_source -s "," -W -h -1 -v DatabaseName="$db" -v RowCountMode="$ROWCOUNT_MODE" -i "${SCRIPT_DIR}/scripts/baseline_rowcount.sql" > "$tmp_r"
    cp "$tmp_r" "${EVIDENCE_DIR}/source_rowcount_${db}.csv"

    log_success "Source baseline captured for [$db] in $(timer_stop)."
}

cmd_backup() {
    local db="$1"
    validate_dbname "$db" || return 1
    ensure_discovery "SOURCE"

    log_info "Starting native SQL Server backup for [$db]..."
    timer_start

    local timestamp
    timestamp="$(date '+%Y%m%d_%H%M%S')"
    local backup_filename="${db}_${timestamp}.bak"
    local remote_backup_file
    if [[ "${TRANSFER_MODE,,}" == "smb" ]]; then
        if [[ -z "${SMB_SHARE_PATH:-}" ]]; then
            log_error "TRANSFER_MODE=smb requires SMB_SHARE_PATH."
            return 1
        fi
        remote_backup_file="$(combine_remote_path "$SMB_SHARE_PATH" "$backup_filename" "\\")"
        log_info "SMB backup destination: $remote_backup_file"
    else
        remote_backup_file="$(combine_remote_path "$SOURCE_BACKUP_PATH" "$backup_filename" "$SRC_PATH_SEP")"
    fi

    log_info "Remote backup destination: $remote_backup_file"
    run_sql_source -v DatabaseName="$db" \
                   -v BackupFile="$remote_backup_file" \
                   -v Compression="$BACKUP_COMPRESSION" \
                   -v Checksum="$BACKUP_CHECKSUM" \
                   -i "${SCRIPT_DIR}/scripts/backup.sql"

    log_info "Verifying backup on source server..."
    run_sql_source -v BackupFile="$remote_backup_file" -i "${SCRIPT_DIR}/scripts/backup_verify.sql"

    echo "$backup_filename" > "${BACKUP_DIR}/${db}_last_backup.txt"
    echo "$remote_backup_file" >> "${BACKUP_DIR}/${db}_last_backup.txt"

    log_success "Backup of [$db] completed and verified in $(timer_stop)."
}

cmd_verify_backup() {
    local db="$1"
    validate_dbname "$db" || return 1
    local meta_file="${BACKUP_DIR}/${db}_last_backup.txt"
    if [[ ! -f "$meta_file" ]]; then
        log_error "No previous backup record found for [$db] in $BACKUP_DIR. Run backup first."
        return 1
    fi
    local remote_backup_file
    remote_backup_file="$(sed -n '2p' "$meta_file")"

    log_info "Verifying backup for [$db] at $remote_backup_file..."
    run_sql_source -v BackupFile="$remote_backup_file" -i "${SCRIPT_DIR}/scripts/backup_verify.sql"
    log_success "Backup verified."
}

transfer_backup_file() {
    local db="$1"
    local backup_filename="$2"
    local source_full_path="$3"
    ensure_discovery "TARGET"

    local target_full_path
    target_full_path="$(combine_remote_path "$TARGET_BACKUP_PATH" "$backup_filename" "$TGT_PATH_SEP")"

    log_info "Handling backup transfer (mode: $TRANSFER_MODE)..."
    case "$TRANSFER_MODE" in
        local)
            log_info "Local / shared storage mode explicitly configured: expecting file at $target_full_path"
            ;;
        smb)
            log_info "SMB share transfer mode: checking access at $target_full_path"
            ;;
        scp)
            if [[ -z "${SCP_TARGET_HOST:-}" || -z "${SCP_TARGET_USER:-}" ]]; then
                log_error "SCP transfer mode selected but SCP_TARGET_HOST or SCP_TARGET_USER is missing in config."
                return 1
            fi
            log_info "Initiating SCP copy to ${SCP_TARGET_USER}@${SCP_TARGET_HOST}:${SCP_TARGET_PATH:-$TARGET_BACKUP_PATH}..."
            scp "$source_full_path" "${SCP_TARGET_USER}@${SCP_TARGET_HOST}:${target_full_path}"
            ;;
        manual|*)
            log_warn "================================================================================"
            log_warn "MANUAL BACKUP FILE TRANSFER REQUIRED"
            log_warn "Source and Target backup directories are independent remote filesystems."
            log_warn "Please transfer the backup file from Source to Target SQL Server:"
            log_warn "  Source (${SOURCE_HOST}): $source_full_path"
            log_warn "  Target (${TARGET_HOST}): $target_full_path"
            log_warn "================================================================================"
            if [[ "$NON_INTERACTIVE" == "YES" || "$DRY_RUN" == "YES" ]]; then
                log_info "[NON-INTERACTIVE / DRY-RUN] Assuming manual transfer completed."
            else
                confirm_action "Have you finished transferring the backup file to the target path?" "N" || {
                    log_warn "Transfer not yet complete. Workflow paused."
                    log_warn "Once transferred, resume with: $0 restore $db $([[ "$FORCE_REPLACE" == "YES" ]] && echo "--replace")"
                    exit 0
                }
            fi
            ;;
    esac

    log_info "Verifying backup file accessibility and integrity via Target SQL Server service account..."
    if ! run_sql_target -v BackupFile="$target_full_path" -i "${SCRIPT_DIR}/scripts/backup_verify.sql"; then
        log_error "Backup file verification on TARGET failed! File is missing, unreadable by SQL Server service account, or corrupted."
        log_error "Target path checked: $target_full_path"
        log_error "Workflow halted. Resume with: $0 restore $db $([[ "$FORCE_REPLACE" == "YES" ]] && echo "--replace")"
        return 1
    fi
    log_success "Target backup file accessibility and checksum verified successfully."
    return 0
}

cmd_restore() {
    local db="$1"
    validate_dbname "$db" || return 1
    ensure_discovery "TARGET"
    timer_start

    local meta_file="${BACKUP_DIR}/${db}_last_backup.txt"
    local backup_filename=""
    if [[ -f "$meta_file" ]]; then
        backup_filename="$(sed -n '1p' "$meta_file")"
    else
        backup_filename="${db}.bak"
    fi
    local target_backup_file
    target_backup_file="$(combine_remote_path "$TARGET_BACKUP_PATH" "$backup_filename" "$TGT_PATH_SEP")"

    log_info "Preparing to restore database [$db] on TARGET ($TARGET_HOST)..."
    log_info "Target Backup File : $target_backup_file"
    log_info "Target Data Path   : $TARGET_DATA_PATH"
    log_info "Target Log Path    : $TARGET_LOG_PATH"

    log_info "Verifying backup accessibility from Target SQL Server service account..."
    if ! run_sql_target -v BackupFile="$target_backup_file" -i "${SCRIPT_DIR}/scripts/backup_verify.sql"; then
        log_error "Cannot access or verify backup file '$target_backup_file' from Target SQL Server service account."
        return 1
    fi

    # Check if target database already exists
    local check_db_query="SET NOCOUNT ON; SELECT database_id FROM sys.databases WHERE name = N'${db}';"
    local existing_id=""
    if [[ "$DRY_RUN" != "YES" ]]; then
        existing_id=$(run_sql_target -h -1 -W -Q "$check_db_query" 2>/dev/null | tr -d '\r\n[:space:]')
    fi

    local replace_clause="NO"
    if [[ -n "$existing_id" ]]; then
        log_warn "Database [$db] already exists on TARGET SQL Server (database_id: $existing_id)."
        if [[ "${RENAME_EXISTING^^}" == "YES" ]]; then
            local old_db_name="${db}_old_$(date '+%Y%m%d_%H%M%S')"
            local old_name_exists=""
            old_name_exists=$(run_sql_target -h -1 -W -Q "SET NOCOUNT ON; SELECT database_id FROM sys.databases WHERE name = N'${old_db_name}';" 2>/dev/null | tr -d '\r\n[:space:]')
            if [[ -n "$old_name_exists" ]]; then
                log_error "Cannot safely rename [$db]: generated archive name [$old_db_name] already exists."
                return 1
            fi

            log_warn "Renaming existing target database [$db] to [$old_db_name] (no overwrite)..."
            if ! run_sql_target -Q "ALTER DATABASE [${db}] SET SINGLE_USER WITH ROLLBACK IMMEDIATE; ALTER DATABASE [${db}] MODIFY NAME = [${old_db_name}]; ALTER DATABASE [${old_db_name}] SET MULTI_USER;"; then
                log_error "Could not rename existing target database [$db]; restore aborted."
                return 1
            fi
            log_success "Existing target database preserved as [$old_db_name]."
        else
            if [[ "$FORCE_REPLACE" != "YES" ]]; then
                log_error "Overwrite not permitted. Re-run with --replace and ensure ALLOW_REPLACE='YES' in config."
                return 1
            fi
            if [[ "${ALLOW_REPLACE^^}" != "YES" ]]; then
                log_error "ALLOW_REPLACE is set to '$ALLOW_REPLACE' in config.env. Cannot overwrite existing database."
                return 1
            fi

            log_warn "ATTENTION: You are about to OVERWRITE existing target database [$db] on $TARGET_HOST!"
            if [[ "$NON_INTERACTIVE" != "YES" ]]; then
                printf "${COLOR_RED}Type the database name '%s' to confirm destruction: ${COLOR_RESET}" "$db"
                local conf_name
                read -r conf_name
                if [[ "$conf_name" != "$db" ]]; then
                    log_error "Confirmation mismatch. Aborting restore."
                    return 1
                fi
            fi

            log_warn "Setting target database [$db] to SINGLE_USER WITH ROLLBACK IMMEDIATE..."
            run_sql_target -Q "ALTER DATABASE [${db}] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;" || true
            replace_clause="YES"
        fi
    fi

    # Discover all logical database files via RESTORE FILELISTONLY
    log_info "Discovering logical database files via RESTORE FILELISTONLY..."
    local filelist_out=""
    if [[ "$DRY_RUN" == "YES" && -z "${MOCK_SQLCMD:-}" ]]; then
        run_sql_target -s "|" -W -h -1 -v BackupFile="$target_backup_file" -i "${SCRIPT_DIR}/scripts/restore_filelist.sql"
        filelist_out="${db}|C:\\MSSQL\\DATA\\${db}.mdf|D"$'\n'"${db}_log|C:\\MSSQL\\DATA\\${db}_log.ldf|L"
    else
        if ! filelist_out=$(run_sql_target -s "|" -W -h -1 -v BackupFile="$target_backup_file" -i "${SCRIPT_DIR}/scripts/restore_filelist.sql"); then
            log_error "RESTORE FILELISTONLY failed for '$target_backup_file'."
            [[ "$replace_clause" == "YES" ]] && run_sql_target -Q "ALTER DATABASE [${db}] SET MULTI_USER;" 2>/dev/null || true
            return 1
        fi
    fi

    local move_clauses=""
    local data_idx=0
    local total_files=0
    declare -A used_filenames=()

    while IFS='|' read -r logical_name physical_name file_type rest || [[ -n "$logical_name" ]]; do
        logical_name="${logical_name//$'\r'/}"
        file_type="${file_type//$'\r'/}"
        logical_name="$(echo "$logical_name" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
        file_type="$(echo "$file_type" | tr -d '[:space:]')"
        [[ -z "$logical_name" || -z "$file_type" ]] && continue
        # Ignore separator lines if sqlcmd emitted any
        [[ "$logical_name" =~ ^-+ ]] && continue

        local target_dir=""
        local target_ext=""
        case "$file_type" in
            D)
                target_dir="$TARGET_DATA_PATH"
                if [[ $data_idx -eq 0 ]]; then
                    target_ext=".mdf"
                else
                    target_ext=".ndf"
                fi
                data_idx=$((data_idx + 1))
                ;;
            L)
                target_dir="$TARGET_LOG_PATH"
                target_ext=".ldf"
                ;;
            S|F|*)
                log_error "Unsupported database file type '$file_type' for logical file '$logical_name' (e.g., FILESTREAM / Memory-Optimized / Full-Text)."
                echo "[RESTORE BLOCKER] Database [$db] contains unsupported file type '$file_type' (LogicalName: $logical_name, SourcePhysical: $physical_name). Manual restore required." >> "${EVIDENCE_DIR}/manual_actions.txt"
                [[ "$replace_clause" == "YES" ]] && run_sql_target -Q "ALTER DATABASE [${db}] SET MULTI_USER;" 2>/dev/null || true
                return 1
                ;;
        esac

        local safe_base
        safe_base="$(echo "$logical_name" | sed -E 's/[^a-zA-Z0-9_.-]/_/g')"
        if [[ ! "${safe_base,,}" =~ ^"${db,,}" ]]; then
            safe_base="${db}_${safe_base}"
        fi
        local candidate="${safe_base}${target_ext}"
        if [[ -n "${used_filenames[$candidate]:-}" ]]; then
            candidate="${safe_base}_$((total_files + 1))${target_ext}"
        fi
        used_filenames["$candidate"]=1

        local new_phys
        new_phys="$(combine_remote_path "$target_dir" "$candidate" "$TGT_PATH_SEP")"

        local esc_logical="${logical_name//\'/\'\'\'\'}"
        local esc_phys="${new_phys//\'/\'\'\'\'}"
        local move_part="MOVE N''${esc_logical}'' TO N''${esc_phys}''"

        log_info "  Relocating [${logical_name}] (${file_type}) -> ${new_phys}"

        if [[ -z "$move_clauses" ]]; then
            move_clauses="$move_part"
        else
            move_clauses="${move_clauses}, ${move_part}"
        fi
        total_files=$((total_files + 1))
    done <<< "$filelist_out"

    if [[ $total_files -eq 0 || -z "$move_clauses" ]]; then
        log_error "No logical database files discovered from RESTORE FILELISTONLY for '$target_backup_file'."
        [[ "$replace_clause" == "YES" ]] && run_sql_target -Q "ALTER DATABASE [${db}] SET MULTI_USER;" 2>/dev/null || true
        return 1
    fi

    log_info "Executing RESTORE DATABASE on target ($total_files file(s) relocated)..."
    # ponytail: synchronous restore wait ceiling; upgrade path is async session polling via sys.dm_exec_requests
    if ! run_sql_target -v DatabaseName="$db" \
                        -v BackupFile="$target_backup_file" \
                        -v ReplaceOption="$replace_clause" \
                        -v MoveClauses="$move_clauses" \
                        -i "${SCRIPT_DIR}/scripts/restore.sql"; then
        log_error "Restore of database [$db] failed."
        if [[ "$replace_clause" == "YES" ]]; then
            log_warn "Resetting database [$db] to MULTI_USER..."
            run_sql_target -Q "ALTER DATABASE [${db}] SET MULTI_USER;" 2>/dev/null || true
        fi
        return 1
    fi

    if [[ "$replace_clause" == "YES" ]]; then
        run_sql_target -Q "ALTER DATABASE [${db}] SET MULTI_USER;" 2>/dev/null || true
    fi

    log_success "Database [$db] successfully restored in $(timer_stop)."
}

cmd_validate() {
    local db="$1"
    validate_dbname "$db" || return 1
    log_info "Validating migrated database [$db]..."
    timer_start

    if [[ ! -f "${EVIDENCE_DIR}/source_objects_${db}.csv" || ! -f "${EVIDENCE_DIR}/source_rowcount_${db}.csv" ]]; then
        log_warn "Source baseline files for [$db] missing. Capturing now..."
        cmd_baseline "$db"
    fi

    log_info "Capturing target objects and rowcount for [$db]..."
    local tmp_o="/tmp/sqlmig_tgt_obj_${db}_$$.csv" tmp_r="/tmp/sqlmig_tgt_rc_${db}_$$.csv"
    register_temp_file "$tmp_o"; register_temp_file "$tmp_r"
    run_sql_target -s "," -W -h -1 -v DatabaseName="$db" -i "${SCRIPT_DIR}/scripts/validate_objects.sql" > "$tmp_o"
    cp "$tmp_o" "${EVIDENCE_DIR}/target_objects_${db}.csv"
    run_sql_target -s "," -W -h -1 -v DatabaseName="$db" -v RowCountMode="$ROWCOUNT_MODE" -i "${SCRIPT_DIR}/scripts/validate_rowcount.sql" > "$tmp_r"
    cp "$tmp_r" "${EVIDENCE_DIR}/target_rowcount_${db}.csv"

    log_info "Running side-by-side object comparison..."
    compare_objects "${EVIDENCE_DIR}/source_objects_${db}.csv" \
                    "${EVIDENCE_DIR}/target_objects_${db}.csv" \
                    "${EVIDENCE_DIR}/object_comparison_${db}.csv"
    render_diff_summary "${EVIDENCE_DIR}/object_comparison_${db}.csv" "OBJECT COMPARISON [$db]" "${EVIDENCE_DIR}/validation_diff.txt"

    log_info "Running side-by-side row count comparison..."
    compare_rowcounts "${EVIDENCE_DIR}/source_rowcount_${db}.csv" \
                      "${EVIDENCE_DIR}/target_rowcount_${db}.csv" \
                      "${EVIDENCE_DIR}/rowcount_comparison_${db}.csv"
    render_diff_summary "${EVIDENCE_DIR}/rowcount_comparison_${db}.csv" "ROW COUNT COMPARISON [$db]" "${EVIDENCE_DIR}/validation_diff.txt"

    log_info "Checking for orphaned database users..."
    run_sql_target -s "," -W -h -1 -v DatabaseName="$db" -i "${SCRIPT_DIR}/scripts/validate_orphaned_users.sql" > "${EVIDENCE_DIR}/orphaned_users_${db}.csv"
    if grep -q '[^[:space:]]' "${EVIDENCE_DIR}/orphaned_users_${db}.csv" 2>/dev/null; then
        log_warn "Orphaned users detected in [$db]! Review ${EVIDENCE_DIR}/orphaned_users_${db}.csv"
    else
        log_success "No orphaned users in [$db]."
    fi

    if [[ "${RUN_DBCC_CHECKDB^^}" == "YES" ]]; then
        log_info "Running DBCC CHECKDB on target [$db]..."
        run_sql_target -v DatabaseName="$db" -i "${SCRIPT_DIR}/scripts/validate_integrity.sql" > "${EVIDENCE_DIR}/integrity_check_${db}.txt"
        log_success "DBCC CHECKDB completed."
    fi

    log_success "Validation for [$db] completed in $(timer_stop)."
}

cmd_validate_logins() {
    log_info "Comparing server logins and permissions across source and target..."
    timer_start

    run_sql_source -s "," -W -h -1 -i "${SCRIPT_DIR}/scripts/validate_logins.sql" > "${EVIDENCE_DIR}/source_logins.csv"
    run_sql_target -s "," -W -h -1 -i "${SCRIPT_DIR}/scripts/validate_logins.sql" > "${EVIDENCE_DIR}/target_logins.csv"

    compare_logins "${EVIDENCE_DIR}/source_logins.csv" "${EVIDENCE_DIR}/target_logins.csv" "${EVIDENCE_DIR}/login_comparison.csv"
    render_diff_summary "${EVIDENCE_DIR}/login_comparison.csv" "SERVER LOGINS COMPARISON" "${EVIDENCE_DIR}/validation_diff.txt"

    log_success "Login validation completed in $(timer_stop)."
}

cmd_validate_all() {
    timer_start
    cmd_validate_logins
    local dbs=()
    mapfile -t dbs < <(read_databases_file)
    [[ ${#dbs[@]} -gt 0 ]] || { log_error "No databases in scope."; exit 1; }
    for db in "${dbs[@]}"; do
        cmd_validate "$db"
    done
    generate_migration_summary "ALL_DATABASES" "$(timer_stop)" "VALIDATION_COMPLETE"
}

cmd_migrate_single() {
    local db="$1"
    validate_dbname "$db" || return 1
    log_audit "STARTING MIGRATION PIPELINE FOR DATABASE: [$db]"
    timer_start

    cmd_precheck
    cmd_baseline "$db"
    cmd_export_logins
    cmd_backup "$db"

    local meta_file="${BACKUP_DIR}/${db}_last_backup.txt"
    local b_name b_src_path
    b_name="$(sed -n '1p' "$meta_file")"
    b_src_path="$(sed -n '2p' "$meta_file")"
    transfer_backup_file "$db" "$b_name" "$b_src_path"

    cmd_restore "$db"
    cmd_import_logins
    cmd_validate "$db"

    local total_time
    total_time="$(timer_stop)"
    log_audit "MIGRATION COMPLETED SUCCESSFULLY FOR [$db] IN $total_time"
    generate_migration_summary "$db" "$total_time" "SUCCESS"
}

cmd_migrate_all() {
    log_audit "STARTING FULL BATCH MIGRATION PIPELINE"
    timer_start

    local dbs=()
    mapfile -t dbs < <(read_databases_file)
    [[ ${#dbs[@]} -gt 0 ]] || { log_error "No databases in scope."; exit 1; }
    log_info "Databases in scope (${#dbs[@]}): ${dbs[*]}"

    cmd_precheck
    cmd_inventory

    for db in "${dbs[@]}"; do
        cmd_baseline "$db"
    done

    cmd_export_logins

    for db in "${dbs[@]}"; do
        cmd_backup "$db"
    done

    for db in "${dbs[@]}"; do
        local meta_file="${BACKUP_DIR}/${db}_last_backup.txt"
        local b_name b_src_path
        b_name="$(sed -n '1p' "$meta_file")"
        b_src_path="$(sed -n '2p' "$meta_file")"
        transfer_backup_file "$db" "$b_name" "$b_src_path"
        cmd_restore "$db"
    done

    log_info "Applying server logins and permissions after all databases restored..."
    cmd_import_logins

    for db in "${dbs[@]}"; do
        cmd_validate "$db"
    done

    cmd_validate_logins

    local total_time
    total_time="$(timer_stop)"
    log_audit "FULL BATCH MIGRATION FINISHED IN $total_time"
    generate_migration_summary "ALL (${#dbs[@]} databases)" "$total_time" "SUCCESS"
}

cmd_optimize() {
    local db="${1:-ALL}"
    [[ "$db" == "ALL" ]] || validate_dbname "$db" || return 1
    log_info "Executing post-migration target optimization (Scope: $db)..."
    timer_start
    ensure_discovery "TARGET"
    if ! run_sql_target -v DatabaseName="$db" -i "${SCRIPT_DIR}/scripts/optimize_target.sql" \
        2>&1 | tee "${EVIDENCE_DIR}/optimize_${db}.txt" ${LOG_FILE:+-a "$LOG_FILE"}; then
        log_error "Target optimization failed (see ${EVIDENCE_DIR}/optimize_${db}.txt)."
        return 1
    fi
    log_success "Target optimization completed in $(timer_stop)."
}

# ------------------------------------------------------------------------------
# Main Dispatcher
# ------------------------------------------------------------------------------

main() {
    parse_args "$@"

    acquire_lock
    init_logger "${LOG_DIR:-./logs}"

    log_info "================================================================================"
    log_info "SQL SERVER MIGRATION AUTOMATION FRAMEWORK"
    log_info "Command: $COMMAND ${TARGET_DB:-} | Config: $CONFIG_FILE | Dry-Run: $DRY_RUN"
    log_info "================================================================================"

    load_config "$CONFIG_FILE"
    prompt_passwords

    case "$COMMAND" in
        discover)
            cmd_discover
            ;;
        precheck)
            cmd_precheck
            ;;
        inventory)
            cmd_inventory
            ;;
        export-logins)
            cmd_export_logins
            ;;
        import-logins)
            cmd_import_logins
            ;;
        baseline)
            [[ -n "$TARGET_DB" ]] || { log_error "Database name required for baseline."; exit 1; }
            cmd_baseline "$TARGET_DB"
            ;;
        backup)
            [[ -n "$TARGET_DB" ]] || { log_error "Database name required for backup."; exit 1; }
            cmd_backup "$TARGET_DB"
            ;;
        verify-backup)
            [[ -n "$TARGET_DB" ]] || { log_error "Database name required for verify-backup."; exit 1; }
            cmd_verify_backup "$TARGET_DB"
            ;;
        restore)
            [[ -n "$TARGET_DB" ]] || { log_error "Database name required for restore."; exit 1; }
            cmd_restore "$TARGET_DB"
            ;;
        validate)
            [[ -n "$TARGET_DB" ]] || { log_error "Database name required for validate."; exit 1; }
            cmd_validate "$TARGET_DB"
            ;;
        validate-logins)
            cmd_validate_logins
            ;;
        validate-all)
            cmd_validate_all
            ;;
        optimize)
            cmd_optimize "${TARGET_DB:-ALL}"
            ;;
        migrate)
            [[ -n "$TARGET_DB" ]] || { log_error "Database name required for migrate."; exit 1; }
            cmd_migrate_single "$TARGET_DB"
            ;;
        migrate-all)
            cmd_migrate_all
            ;;
        *)
            log_error "Unrecognized command: $COMMAND"
            show_help
            exit 1
            ;;
    esac

    log_success "Command '$COMMAND' completed successfully."
}

main "$@"
