#!/usr/bin/env bash
# ==============================================================================
# Module: lib/connection.sh
# Purpose: Remote sqlcmd connectivity, credentials isolation, instance & path discovery
# ==============================================================================

SQLCMD_BIN=""

declare -gA SRC_META=()
declare -gA TGT_META=()
declare -ga SRC_VOLUMES=()
declare -ga TGT_VOLUMES=()
declare -ga SRC_MASTER_FILES=()
declare -ga TGT_MASTER_FILES=()

SRC_DISCOVERED="NO"
TGT_DISCOVERED="NO"
SRC_PATH_SEP="\\"
TGT_PATH_SEP="\\"
SHARED_STORAGE_WARNED="NO"

find_sqlcmd() {
    if [[ -n "${MOCK_SQLCMD:-}" ]]; then
        SQLCMD_BIN="mock_sqlcmd"
        return 0
    fi

    if command -v sqlcmd >/dev/null 2>&1; then
        SQLCMD_BIN="$(command -v sqlcmd)"
    elif [[ -x /opt/mssql-tools18/bin/sqlcmd ]]; then
        SQLCMD_BIN="/opt/mssql-tools18/bin/sqlcmd"
    elif [[ -x /opt/mssql-tools/bin/sqlcmd ]]; then
        SQLCMD_BIN="/opt/mssql-tools/bin/sqlcmd"
    elif [[ -x "$HOME/.local/bin/sqlcmd" ]]; then
        SQLCMD_BIN="$HOME/.local/bin/sqlcmd"
    elif [[ -x /usr/local/bin/sqlcmd ]]; then
        SQLCMD_BIN="/usr/local/bin/sqlcmd"
    else
        log_error "sqlcmd utility not found in PATH or standard installation directories."
        log_error "Please run './install_dependencies.sh' to install Microsoft tools."
        return 1
    fi
    log_debug "Using sqlcmd binary: $SQLCMD_BIN"
    return 0
}

prompt_passwords() {
    if [[ "${DRY_RUN:-NO}" == "YES" || -n "${MOCK_SQLCMD:-}" ]]; then
        SOURCE_PASSWORD="${SOURCE_PASSWORD:-placeholder_pwd}"
        TARGET_PASSWORD="${TARGET_PASSWORD:-placeholder_pwd}"
        return 0
    fi

    if [[ -z "${SOURCE_PASSWORD:-}" ]]; then
        if [[ -t 0 ]]; then
            printf "Enter password for Source SQL Server (%s@%s:%s): " "$SOURCE_USER" "$SOURCE_HOST" "$SOURCE_PORT"
            read -rs SOURCE_PASSWORD
            echo ""
        else
            log_error "SOURCE_PASSWORD is missing and terminal is non-interactive."
            exit 1
        fi
    fi

    if [[ -z "${TARGET_PASSWORD:-}" ]]; then
        if [[ -t 0 ]]; then
            printf "Enter password for Target SQL Server (%s@%s:%s): " "$TARGET_USER" "$TARGET_HOST" "$TARGET_PORT"
            read -rs TARGET_PASSWORD
            echo ""
        else
            log_error "TARGET_PASSWORD is missing and terminal is non-interactive."
            exit 1
        fi
    fi
}

# ponytail: mock_sqlcmd ceiling for unit tests; upgrade path is live container test harness
mock_sqlcmd() {
    if [[ -n "${MOCK_HANDLER:-}" ]]; then
        "$MOCK_HANDLER" "$@"
        return $?
    fi
    echo "MOCK SQLCMD SUCCESS"
    return 0
}

_build_sqlcmd_args() {
    local host="$1"
    local port="$2"
    local user="$3"
    local args=("-S" "${host},${port}" "-U" "$user" "-b")

    if [[ "${TRUST_SERVER_CERTIFICATE^^}" == "YES" ]]; then
        args+=("-C")
    fi

    if [[ "${ENCRYPT_CONNECTION^^}" == "YES" ]]; then
        args+=("-N" "Mandatory")
    else
        args+=("-N" "disable")
    fi

    printf "%s\n" "${args[@]}"
}

run_sql_source() {
    if [[ "${DRY_RUN:-NO}" == "YES" ]]; then
        log_info "[DRY-RUN] SOURCE SQL simulated: $*"
        return 0
    fi
    find_sqlcmd || return 1

    local mapfile_args=()
    while IFS= read -r arg; do
        mapfile_args+=("$arg")
    done < <(_build_sqlcmd_args "$SOURCE_HOST" "$SOURCE_PORT" "$SOURCE_USER")

    SQLCMDPASSWORD="$SOURCE_PASSWORD" "$SQLCMD_BIN" "${mapfile_args[@]}" "$@"
}

run_sql_target() {
    if [[ "${DRY_RUN:-NO}" == "YES" ]]; then
        log_info "[DRY-RUN] TARGET SQL simulated: $*"
        return 0
    fi
    find_sqlcmd || return 1

    local mapfile_args=()
    while IFS= read -r arg; do
        mapfile_args+=("$arg")
    done < <(_build_sqlcmd_args "$TARGET_HOST" "$TARGET_PORT" "$TARGET_USER")

    SQLCMDPASSWORD="$TARGET_PASSWORD" "$SQLCMD_BIN" "${mapfile_args[@]}" "$@"
}

test_connection_source() {
    log_info "Testing connection to Source SQL Server ($SOURCE_HOST:$SOURCE_PORT)..."
    if [[ "${DRY_RUN:-NO}" == "YES" ]]; then
        log_info "[DRY-RUN] Connection test to Source simulated."
        return 0
    fi

    local query="SET NOCOUNT ON; SELECT @@SERVERNAME + '|' + CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128)) + '|' + CAST(SERVERPROPERTY('ProductVersion') AS NVARCHAR(128));"
    local out
    if ! out=$(run_sql_source -h -1 -W -Q "$query" 2>&1); then
        log_error "Failed to connect to Source SQL Server ($SOURCE_HOST:$SOURCE_PORT)."
        log_error "Details: $out"
        return 1
    fi
    log_success "Source connection successful: $(echo "$out" | head -n 1)"
    return 0
}

test_connection_target() {
    log_info "Testing connection to Target SQL Server ($TARGET_HOST:$TARGET_PORT)..."
    if [[ "${DRY_RUN:-NO}" == "YES" ]]; then
        log_info "[DRY-RUN] Connection test to Target simulated."
        return 0
    fi

    local query="SET NOCOUNT ON; SELECT @@SERVERNAME + '|' + CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(128)) + '|' + CAST(SERVERPROPERTY('ProductVersion') AS NVARCHAR(128));"
    local out
    if ! out=$(run_sql_target -h -1 -W -Q "$query" 2>&1); then
        log_error "Failed to connect to Target SQL Server ($TARGET_HOST:$TARGET_PORT)."
        log_error "Details: $out"
        return 1
    fi
    log_success "Target connection successful: $(echo "$out" | head -n 1)"
    return 0
}

verify_instances_differ() {
    if [[ "${DRY_RUN:-NO}" == "YES" ]]; then
        log_info "[DRY-RUN] Instance distinct check simulated."
        return 0
    fi

    if [[ "${SOURCE_HOST,,}" == "${TARGET_HOST,,}" && "$SOURCE_PORT" == "$TARGET_PORT" ]]; then
        log_error "FATAL: SOURCE_HOST and TARGET_HOST point to the identical address and port (${SOURCE_HOST}:${SOURCE_PORT})!"
        log_error "Migration cannot proceed to avoid self-overwrite."
        return 1
    fi

    local src_id tgt_id
    if [[ "$SRC_DISCOVERED" == "YES" && "$TGT_DISCOVERED" == "YES" ]]; then
        src_id="${SRC_META[MachineName]:-}|${SRC_META[ServerName]:-}|${SRC_META[ProcessID]:-}"
        tgt_id="${TGT_META[MachineName]:-}|${TGT_META[ServerName]:-}|${TGT_META[ProcessID]:-}"
    else
        local query="SET NOCOUNT ON; SELECT CAST(SERVERPROPERTY('MachineName') AS NVARCHAR(64)) + '|' + CAST(SERVERPROPERTY('ServerName') AS NVARCHAR(64)) + '|' + CAST(SERVERPROPERTY('ProcessID') AS NVARCHAR(64));"
        src_id=$(run_sql_source -h -1 -W -Q "$query" 2>/dev/null | tr -d '\r\n')
        tgt_id=$(run_sql_target -h -1 -W -Q "$query" 2>/dev/null | tr -d '\r\n')
    fi

    if [[ -n "$src_id" && "$src_id" != "||" && "$src_id" == "$tgt_id" ]]; then
        log_error "FATAL: Source and Target instances resolved to the exact same SQL Server machine, instance, and PID: $src_id"
        log_error "Refusing to proceed to prevent destructive data loss."
        return 1
    fi
    log_debug "Instance identity verification passed: Source ($src_id) != Target ($tgt_id)"
    return 0
}

_simulate_discovery_stream() {
    local side="$1"
    local cfg_data="$2"
    local cfg_log="$3"
    local cfg_backup="$4"

    if [[ "$side" == "SOURCE" ]]; then
        local def_d="C:\\SQLData"
        local def_l="C:\\SQLLogs"
        local def_b="C:\\SQLBackups"
        local eff_d="$def_d"
        local eff_l="$def_l"
        local eff_b="$def_b"
        [[ "${cfg_backup^^}" != "AUTO" && -n "$cfg_backup" ]] && eff_b="$cfg_backup"
        cat << SIM
META|MachineName|DRYRUN-SRC
META|ServerName|DRYRUN-SRC
META|InstanceName|MSSQLSERVER
META|Edition|Enterprise Edition (Simulated)
META|ProductVersion|16.0.1000.6
META|ProductLevel|RTM
META|Collation|SQL_Latin1_General_CP1_CI_AS
META|ProcessID|1001
META|HostOS|Windows (Simulated Dry-Run)
META|PathSep|\\
META|DefaultDataPath|${def_d}
META|DefaultLogPath|${def_l}
META|DefaultBackupPath|${def_b}
META|EffectiveDataPath|${eff_d}
META|EffectiveLogPath|${eff_l}
META|EffectiveBackupPath|${eff_b}
META|DataPathStatus|VALID
META|LogPathStatus|VALID
META|BackupPathStatus|VALID
META|BackupVolumeCoverage|REPRESENTED
VOLUME|C:\\|100.00 GB free / 200.00 GB total (50.0% free)
MASTER_FILE|master:master (ROWS)|C:\\SQLData\\master.mdf [8.00 MB]
SIM
    else
        # Target resides on disk D:\
        local def_d="D:\\sql.data"
        local def_l="D:\\sql.log"
        local def_b="D:\\sql.backup"
        local eff_d="$def_d"
        local eff_l="$def_l"
        local eff_b="$def_b"
        [[ "${cfg_data^^}" != "AUTO" && -n "$cfg_data" ]] && eff_d="$cfg_data"
        [[ "${cfg_log^^}" != "AUTO" && -n "$cfg_log" ]] && eff_l="$cfg_log"
        [[ "${cfg_backup^^}" != "AUTO" && -n "$cfg_backup" ]] && eff_b="$cfg_backup"
        local sep="\\"
        [[ "$eff_d" == /* ]] && sep="/"
        cat << SIM
META|MachineName|DRYRUN-TGT
META|ServerName|DRYRUN-TGT
META|InstanceName|MSSQLSERVER
META|Edition|Enterprise Edition (Simulated)
META|ProductVersion|16.0.1000.6
META|ProductLevel|RTM
META|Collation|SQL_Latin1_General_CP1_CI_AS
META|ProcessID|2002
META|HostOS|Windows (Simulated Dry-Run)
META|PathSep|${sep}
META|DefaultDataPath|${def_d}
META|DefaultLogPath|${def_l}
META|DefaultBackupPath|${def_b}
META|EffectiveDataPath|${eff_d}
META|EffectiveLogPath|${eff_l}
META|EffectiveBackupPath|${eff_b}
META|DataPathStatus|VALID
META|LogPathStatus|VALID
META|BackupPathStatus|VALID
META|BackupVolumeCoverage|REPRESENTED
VOLUME|D:\\|250.00 GB free / 500.00 GB total (50.0% free)
MASTER_FILE|master:master (ROWS)|D:\\sql.data\\master.mdf [8.00 MB]
SIM
    fi
}

_parse_discovery_stream() {
    local side="$1"
    local stream="$2"

    if [[ "$side" == "SOURCE" ]]; then
        SRC_META=()
        SRC_VOLUMES=()
        SRC_MASTER_FILES=()
    else
        TGT_META=()
        TGT_VOLUMES=()
        TGT_MASTER_FILES=()
    fi

    while IFS='|' read -r section key val || [[ -n "$section" ]]; do
        section="${section//$'\r'/}"
        key="${key//$'\r'/}"
        val="${val//$'\r'/}"
        [[ -z "$section" || -z "$key" ]] && continue

        case "$section" in
            META)
                if [[ "$side" == "SOURCE" ]]; then
                    SRC_META["$key"]="$val"
                else
                    TGT_META["$key"]="$val"
                fi
                ;;
            VOLUME)
                if [[ "$side" == "SOURCE" ]]; then
                    SRC_VOLUMES+=("${key} -> ${val}")
                else
                    TGT_VOLUMES+=("${key} -> ${val}")
                fi
                ;;
            MASTER_FILE)
                if [[ "$side" == "SOURCE" ]]; then
                    SRC_MASTER_FILES+=("${key} -> ${val}")
                else
                    TGT_MASTER_FILES+=("${key} -> ${val}")
                fi
                ;;
        esac
    done <<< "$stream"
}

discover_source() {
    [[ "$SRC_DISCOVERED" == "YES" ]] && return 0
    log_info "Discovering environment and filesystem paths on Source ($SOURCE_HOST:$SOURCE_PORT)..."

    local out=""
    local discover_sql="${SCRIPT_DIR}/scripts/discover.sql"
    if [[ "${DRY_RUN:-NO}" == "YES" && -z "${MOCK_SQLCMD:-}" ]]; then
        run_sql_source -i "$discover_sql"
        out="$(_simulate_discovery_stream "SOURCE" "AUTO" "AUTO" "${CFG_SOURCE_BACKUP_PATH:-AUTO}")"
    else
        if ! out=$(run_sql_source -h -1 -W \
            -v CfgDataPath="AUTO" \
            -v CfgLogPath="AUTO" \
            -v CfgBackupPath="${CFG_SOURCE_BACKUP_PATH:-AUTO}" \
            -i "$discover_sql"); then
            log_error "Environment discovery query failed on Source ($SOURCE_HOST:$SOURCE_PORT)."
            return 1
        fi
    fi

    printf "%s\n" "$out" > "${EVIDENCE_DIR}/source_discovery.txt"
    _parse_discovery_stream "SOURCE" "$out"
    SRC_PATH_SEP="${SRC_META[PathSep]:-\\}"
    SRC_DISCOVERED="YES"
    return 0
}

discover_target() {
    [[ "$TGT_DISCOVERED" == "YES" ]] && return 0
    log_info "Discovering environment and filesystem paths on Target ($TARGET_HOST:$TARGET_PORT)..."

    local out=""
    local discover_sql="${SCRIPT_DIR}/scripts/discover.sql"
    if [[ "${DRY_RUN:-NO}" == "YES" && -z "${MOCK_SQLCMD:-}" ]]; then
        run_sql_target -i "$discover_sql"
        out="$(_simulate_discovery_stream "TARGET" "${CFG_TARGET_DATA_PATH:-AUTO}" "${CFG_TARGET_LOG_PATH:-AUTO}" "${CFG_TARGET_BACKUP_PATH:-AUTO}")"
    else
        if ! out=$(run_sql_target -h -1 -W \
            -v CfgDataPath="${CFG_TARGET_DATA_PATH:-AUTO}" \
            -v CfgLogPath="${CFG_TARGET_LOG_PATH:-AUTO}" \
            -v CfgBackupPath="${CFG_TARGET_BACKUP_PATH:-AUTO}" \
            -i "$discover_sql"); then
            log_error "Environment discovery query failed on Target ($TARGET_HOST:$TARGET_PORT)."
            return 1
        fi
    fi

    printf "%s\n" "$out" > "${EVIDENCE_DIR}/target_discovery.txt"
    _parse_discovery_stream "TARGET" "$out"
    TGT_PATH_SEP="${TGT_META[PathSep]:-\\}"
    TGT_DISCOVERED="YES"
    return 0
}

validate_source_discovery() {
    local eff_bkp="${SRC_META[EffectiveBackupPath]:-}"
    local bkp_status="${SRC_META[BackupPathStatus]:-UNRESOLVED}"
    local vol_cov="${SRC_META[BackupVolumeCoverage]:-UNRESOLVED}"

    if [[ -z "$eff_bkp" ]]; then
        log_error "Automatic discovery failed or is unsupported for SOURCE_BACKUP_PATH on ${SOURCE_HOST}."
        log_error "Please configure SOURCE_BACKUP_PATH explicitly in config.env instead of AUTO."
        return 1
    fi

    if [[ "$bkp_status" == "MISSING" ]]; then
        log_error "Source backup directory '${eff_bkp}' does not exist or is inaccessible to SQL Server on ${SOURCE_HOST}."
        return 1
    fi

    if [[ "$vol_cov" == "NOT_IN_MASTER_FILES" ]]; then
        log_warn "LIMITATION: Source backup volume for '${eff_bkp}' has no files in sys.master_files; free space on this volume cannot be queried via sys.dm_os_volume_stats without xp_cmdshell."
    fi

    SOURCE_BACKUP_PATH="$eff_bkp"
    return 0
}

validate_target_discovery() {
    local eff_bkp="${TGT_META[EffectiveBackupPath]:-}"
    local eff_data="${TGT_META[EffectiveDataPath]:-}"
    local eff_log="${TGT_META[EffectiveLogPath]:-}"
    local bkp_status="${TGT_META[BackupPathStatus]:-UNRESOLVED}"
    local data_status="${TGT_META[DataPathStatus]:-UNRESOLVED}"
    local log_status="${TGT_META[LogPathStatus]:-UNRESOLVED}"
    local vol_cov="${TGT_META[BackupVolumeCoverage]:-UNRESOLVED}"
    local errs=0

    if [[ -z "$eff_bkp" ]]; then
        log_error "Automatic discovery failed or is unsupported for TARGET_BACKUP_PATH on ${TARGET_HOST}. Set an explicit path in config.env."
        errs=$((errs + 1))
    elif [[ "$bkp_status" == "MISSING" ]]; then
        log_error "Target backup directory '${eff_bkp}' does not exist or is inaccessible to SQL Server on ${TARGET_HOST}."
        errs=$((errs + 1))
    fi

    if [[ -z "$eff_data" ]]; then
        log_error "Automatic discovery failed or is unsupported for TARGET_DATA_PATH on ${TARGET_HOST}. Set an explicit path in config.env."
        errs=$((errs + 1))
    elif [[ "$data_status" == "MISSING" ]]; then
        log_error "Target data directory '${eff_data}' does not exist or is inaccessible to SQL Server on ${TARGET_HOST}."
        errs=$((errs + 1))
    fi

    if [[ -z "$eff_log" ]]; then
        log_error "Automatic discovery failed or is unsupported for TARGET_LOG_PATH on ${TARGET_HOST}. Set an explicit path in config.env."
        errs=$((errs + 1))
    elif [[ "$log_status" == "MISSING" ]]; then
        log_error "Target log directory '${eff_log}' does not exist or is inaccessible to SQL Server on ${TARGET_HOST}."
        errs=$((errs + 1))
    fi

    [[ $errs -gt 0 ]] && return 1

    if [[ "$vol_cov" == "NOT_IN_MASTER_FILES" ]]; then
        log_warn "LIMITATION: Target backup volume for '${eff_bkp}' has no files in sys.master_files; free space on this volume cannot be queried via sys.dm_os_volume_stats without xp_cmdshell."
    fi

    TARGET_BACKUP_PATH="$eff_bkp"
    TARGET_DATA_PATH="$eff_data"
    TARGET_LOG_PATH="$eff_log"
    return 0
}

ensure_discovery() {
    local scope="${1:-BOTH}"

    if [[ "$scope" == "SOURCE" || "$scope" == "BOTH" ]]; then
        discover_source || return 1
        validate_source_discovery || return 1
    fi

    if [[ "$scope" == "TARGET" || "$scope" == "BOTH" ]]; then
        discover_target || return 1
        validate_target_discovery || return 1
    fi

    if [[ "$scope" == "BOTH" && "$SHARED_STORAGE_WARNED" == "NO" ]]; then
        if [[ -n "$SOURCE_BACKUP_PATH" && "$SOURCE_BACKUP_PATH" == "$TARGET_BACKUP_PATH" ]]; then
            log_warn "NOTE: Source and Target effective backup paths match ('${SOURCE_BACKUP_PATH}'). Identical local path strings on distinct servers do NOT imply shared storage."
            SHARED_STORAGE_WARNED="YES"
        fi
    fi

    return 0
}

render_discovery_report() {
    local report_file="${EVIDENCE_DIR}/discovery_comparison.txt"

    local rows=(
        "Configured Endpoint|${SOURCE_HOST},${SOURCE_PORT}|${TARGET_HOST},${TARGET_PORT}"
        "Machine Name|${SRC_META[MachineName]:-N/A}|${TGT_META[MachineName]:-N/A}"
        "Server / Instance|${SRC_META[ServerName]:-N/A} (${SRC_META[InstanceName]:-N/A})|${TGT_META[ServerName]:-N/A} (${TGT_META[InstanceName]:-N/A})"
        "SQL Server Version|${SRC_META[ProductVersion]:-N/A} (${SRC_META[ProductLevel]:-N/A})|${TGT_META[ProductVersion]:-N/A} (${TGT_META[ProductLevel]:-N/A})"
        "Edition|${SRC_META[Edition]:-N/A}|${TGT_META[Edition]:-N/A}"
        "Operating System|${SRC_META[HostOS]:-N/A}|${TGT_META[HostOS]:-N/A}"
        "Collation|${SRC_META[Collation]:-N/A}|${TGT_META[Collation]:-N/A}"
        "Path Separator|${SRC_META[PathSep]:-N/A}|${TGT_META[PathSep]:-N/A}"
        "SEP||"
        "Default Data Path|${SRC_META[DefaultDataPath]:-[UNRESOLVED]}|${TGT_META[DefaultDataPath]:-[UNRESOLVED]}"
        "Default Log Path|${SRC_META[DefaultLogPath]:-[UNRESOLVED]}|${TGT_META[DefaultLogPath]:-[UNRESOLVED]}"
        "Default Backup Path|${SRC_META[DefaultBackupPath]:-[UNRESOLVED]}|${TGT_META[DefaultBackupPath]:-[UNRESOLVED]}"
        "SEP||"
        "Configured Data Path|(N/A - Source Read-Only)|${CFG_TARGET_DATA_PATH:-AUTO}"
        "Configured Log Path|(N/A - Source Read-Only)|${CFG_TARGET_LOG_PATH:-AUTO}"
        "Configured Backup Path|${CFG_SOURCE_BACKUP_PATH:-AUTO}|${CFG_TARGET_BACKUP_PATH:-AUTO}"
        "SEP||"
        "Effective Data Path|${SRC_META[EffectiveDataPath]:-[UNRESOLVED]} [${SRC_META[DataPathStatus]:-N/A}]|${TGT_META[EffectiveDataPath]:-[UNRESOLVED]} [${TGT_META[DataPathStatus]:-N/A}]"
        "Effective Log Path|${SRC_META[EffectiveLogPath]:-[UNRESOLVED]} [${SRC_META[LogPathStatus]:-N/A}]|${TGT_META[EffectiveLogPath]:-[UNRESOLVED]} [${TGT_META[LogPathStatus]:-N/A}]"
        "Effective Backup Path|${SRC_META[EffectiveBackupPath]:-[UNRESOLVED]} [${SRC_META[BackupPathStatus]:-N/A}]|${TGT_META[EffectiveBackupPath]:-[UNRESOLVED]} [${TGT_META[BackupPathStatus]:-N/A}]"
        "Backup Volume Coverage|${SRC_META[BackupVolumeCoverage]:-N/A}|${TGT_META[BackupVolumeCoverage]:-N/A}"
        "Master Files Discovered|${#SRC_MASTER_FILES[@]} file(s) in sys.master_files|${#TGT_MASTER_FILES[@]} file(s) in sys.master_files"
    )

    local max_vols=${#SRC_VOLUMES[@]}
    [[ ${#TGT_VOLUMES[@]} -gt $max_vols ]] && max_vols=${#TGT_VOLUMES[@]}
    rows+=("SEP||")
    if [[ $max_vols -eq 0 ]]; then
        rows+=("Available Disk Capacity|(No volumes reported)|(No volumes reported)")
    else
        local i
        for ((i = 0; i < max_vols; i++)); do
            local label="Available Disk Capacity"
            [[ $i -gt 0 ]] && label=""
            local sv="${SRC_VOLUMES[$i]:-}"
            local tv="${TGT_VOLUMES[$i]:-}"
            rows+=("${label}|${sv}|${tv}")
        done
    fi

    local max_src=36
    local r lbl s_col t_col
    for r in "${rows[@]}"; do
        IFS='|' read -r lbl s_col t_col <<< "$r"
        [[ "$lbl" == "SEP" ]] && continue
        [[ ${#s_col} -gt $max_src ]] && max_src=${#s_col}
    done

    local sep_line
    sep_line="$(printf '%*s' $((26 + 3 + max_src + 3 + 40)) '' | tr ' ' '-')"

    {
        echo "===================================================================================================="
        echo "SQL SERVER ENVIRONMENT & FILESYSTEM DISCOVERY (SIDE-BY-SIDE)"
        echo "===================================================================================================="
        printf "%-26s | %-${max_src}s | %s\n" "PROPERTY" "SOURCE INSTANCE" "TARGET INSTANCE"
        echo "$sep_line"
        for r in "${rows[@]}"; do
            IFS='|' read -r lbl s_col t_col <<< "$r"
            if [[ "$lbl" == "SEP" ]]; then
                echo "$sep_line"
            else
                printf "%-26s | %-${max_src}s | %s\n" "$lbl" "$s_col" "$t_col"
            fi
        done
        echo "===================================================================================================="
        if [[ "${SRC_META[BackupVolumeCoverage]:-}" == "NOT_IN_MASTER_FILES" || "${TGT_META[BackupVolumeCoverage]:-}" == "NOT_IN_MASTER_FILES" ]]; then
            echo "NOTE ON VOLUME CAPACITY LIMITATION:"
            echo "  sys.dm_os_volume_stats only inspects volumes hosting database files in sys.master_files."
            echo "  Volumes marked NOT_IN_MASTER_FILES cannot be queried for free capacity without enabling"
            echo "  xp_cmdshell (intentionally disabled by design). Verify dedicated backup drive space manually."
            echo "===================================================================================================="
        fi
    } | tee "$report_file"
}
