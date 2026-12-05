#!/usr/bin/env bash
# ==============================================================================
# Module: lib/common.sh
# Purpose: Shared utility functions, lock management, configuration parsing, safe traps
# ==============================================================================

set -Eeuo pipefail

LOCK_FILE="/tmp/sqlserver_migration.lock"
TEMP_FILES=()

acquire_lock() {
    if ! mkdir "${LOCK_FILE}.d" 2>/dev/null; then
        local pid
        pid=$(cat "$LOCK_FILE" 2>/dev/null || echo "unknown")
        log_error "Another instance of sqlserver_migration is currently running (PID: $pid)."
        log_error "If this is stale, remove ${LOCK_FILE}.d and $LOCK_FILE."
        exit 1
    fi
    echo "$$" > "$LOCK_FILE"
}

release_lock() {
    rm -f "$LOCK_FILE" 2>/dev/null || true
    rmdir "${LOCK_FILE}.d" 2>/dev/null || true
}

register_temp_file() {
    TEMP_FILES+=("$1")
}

cleanup() {
    local exit_code=$?
    trap - EXIT ERR INT TERM
    log_debug "Running cleanup handler (exit code: $exit_code)..."
    for tmp in "${TEMP_FILES[@]}"; do
        if [[ -f "$tmp" || -d "$tmp" ]]; then
            rm -rf "$tmp" 2>/dev/null || true
        fi
    done
    release_lock
    if [[ $exit_code -ne 0 ]]; then
        log_error "Process terminated abnormally with exit code $exit_code."
    fi
    exit $exit_code
}

trap cleanup EXIT ERR INT TERM

load_config() {
    local config_path="${1:-config.env}"
    if [[ ! -f "$config_path" ]]; then
        log_error "Configuration file not found: $config_path"
        log_error "Copy config.env.example to $config_path and set your connection parameters."
        exit 1
    fi

    if [[ "$config_path" != /mnt/* ]]; then
        local perms
        perms=$(stat -c "%a" "$config_path" 2>/dev/null || stat -f "%Lp" "$config_path" 2>/dev/null || echo "")
        if [[ "$perms" != "600" && "$perms" != "400" && -n "$perms" ]]; then
            log_warn "Permissions on $config_path are $perms (securing to 600)..."
            chmod 600 "$config_path" 2>/dev/null || true
        fi
    fi

    while IFS='=' read -r key val || [[ -n "$key" ]]; do
        key=$(echo "$key" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        [[ -z "$key" || "$key" =~ ^# ]] && continue

        if [[ "$val" =~ ^[[:space:]]*\"([^\"]*)\" ]]; then
            val="${BASH_REMATCH[1]}"
        elif [[ "$val" =~ ^[[:space:]]*\'([^\']*)\' ]]; then
            val="${BASH_REMATCH[1]}"
        else
            val=$(echo "$val" | sed -e 's/[[:space:]]*#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        fi

        case "$key" in
            SOURCE_HOST|SOURCE_PORT|SOURCE_USER|SOURCE_PASSWORD|\
            TARGET_HOST|TARGET_PORT|TARGET_USER|TARGET_PASSWORD|\
            SOURCE_BACKUP_PATH|TARGET_BACKUP_PATH|TARGET_DATA_PATH|TARGET_LOG_PATH|\
            BACKUP_DIR|SECURITY_DIR|EVIDENCE_DIR|LOG_DIR|\
            BACKUP_COMPRESSION|BACKUP_CHECKSUM|ALLOW_REPLACE|TRANSFER_MODE|\
            RENAME_EXISTING|\
            TRUST_SERVER_CERTIFICATE|ENCRYPT_CONNECTION|ROWCOUNT_MODE|RUN_DBCC_CHECKDB|\
            DEFAULT_DB_FALLBACK|SCP_TARGET_USER|SCP_TARGET_HOST|SCP_TARGET_PATH|SMB_SHARE_PATH|\
            DEBUG_MODE)
                printf -v "$key" "%s" "$val"
                ;;
            *)
                log_debug "Ignoring unrecognized configuration key: $key"
                ;;
        esac
    done < "$config_path"

    validate_config
}

validate_config() {
    local errors=0

    if [[ -z "${SOURCE_HOST:-}" ]]; then
        log_error "SOURCE_HOST is not configured."
        errors=$((errors + 1))
    fi
    if [[ -z "${TARGET_HOST:-}" ]]; then
        log_error "TARGET_HOST is not configured."
        errors=$((errors + 1))
    fi
    if [[ -z "${SOURCE_USER:-}" ]]; then
        log_error "SOURCE_USER is not configured."
        errors=$((errors + 1))
    fi
    if [[ -z "${TARGET_USER:-}" ]]; then
        log_error "TARGET_USER is not configured."
        errors=$((errors + 1))
    fi

    SOURCE_PORT="${SOURCE_PORT:-1433}"
    TARGET_PORT="${TARGET_PORT:-1433}"
    SOURCE_BACKUP_PATH="${SOURCE_BACKUP_PATH:-AUTO}"
    TARGET_BACKUP_PATH="${TARGET_BACKUP_PATH:-AUTO}"
    TARGET_DATA_PATH="${TARGET_DATA_PATH:-AUTO}"
    TARGET_LOG_PATH="${TARGET_LOG_PATH:-AUTO}"

    # Preserve raw configured path preferences (AUTO vs explicit override)
    CFG_SOURCE_BACKUP_PATH="$SOURCE_BACKUP_PATH"
    CFG_TARGET_BACKUP_PATH="$TARGET_BACKUP_PATH"
    CFG_TARGET_DATA_PATH="$TARGET_DATA_PATH"
    CFG_TARGET_LOG_PATH="$TARGET_LOG_PATH"

    BACKUP_DIR="${BACKUP_DIR:-./backup}"
    SECURITY_DIR="${SECURITY_DIR:-./security}"
    EVIDENCE_DIR="${EVIDENCE_DIR:-./evidence}"
    LOG_DIR="${LOG_DIR:-./logs}"
    BACKUP_COMPRESSION="${BACKUP_COMPRESSION:-YES}"
    BACKUP_CHECKSUM="${BACKUP_CHECKSUM:-YES}"
    ALLOW_REPLACE="${ALLOW_REPLACE:-NO}"
    RENAME_EXISTING="${RENAME_EXISTING:-NO}"
    TRANSFER_MODE="${TRANSFER_MODE:-manual}"
    TRUST_SERVER_CERTIFICATE="${TRUST_SERVER_CERTIFICATE:-NO}"
    ENCRYPT_CONNECTION="${ENCRYPT_CONNECTION:-YES}"
    ROWCOUNT_MODE="${ROWCOUNT_MODE:-METADATA}"
    RUN_DBCC_CHECKDB="${RUN_DBCC_CHECKDB:-NO}"
    DEFAULT_DB_FALLBACK="${DEFAULT_DB_FALLBACK:-master}"

    if [[ "${TRANSFER_MODE,,}" == "smb" && -z "${SMB_SHARE_PATH:-}" ]]; then
        log_error "SMB_SHARE_PATH is required when TRANSFER_MODE is smb."
        errors=$((errors + 1))
    fi

    if ! [[ "$SOURCE_PORT" =~ ^[0-9]+$ ]] || [ "$SOURCE_PORT" -lt 1 ] || [ "$SOURCE_PORT" -gt 65535 ]; then
        log_error "Invalid SOURCE_PORT: $SOURCE_PORT (must be 1-65535)"
        errors=$((errors + 1))
    fi
    if ! [[ "$TARGET_PORT" =~ ^[0-9]+$ ]] || [ "$TARGET_PORT" -lt 1 ] || [ "$TARGET_PORT" -gt 65535 ]; then
        log_error "Invalid TARGET_PORT: $TARGET_PORT (must be 1-65535)"
        errors=$((errors + 1))
    fi

    if [[ $errors -gt 0 ]]; then
        log_error "Configuration validation failed with $errors error(s)."
        exit 1
    fi

    mkdir -p "$BACKUP_DIR" "$SECURITY_DIR" "$EVIDENCE_DIR" "$LOG_DIR"
    chmod 700 "$BACKUP_DIR" "$SECURITY_DIR" "$EVIDENCE_DIR" "$LOG_DIR" 2>/dev/null || true
}

combine_remote_path() {
    local dir="$1"
    local file="$2"
    local sep="${3:-}"

    if [[ -z "$sep" ]]; then
        if [[ "$dir" =~ \\ ]] || [[ "$dir" =~ ^[A-Za-z]: ]]; then
            sep="\\"
        else
            sep="/"
        fi
    fi

    if [[ "$sep" == "\\" ]]; then
        dir="${dir%\\}"
        dir="${dir%/}"
        printf "%s\\%s" "$dir" "$file"
    else
        if [[ "$dir" == "/" ]]; then
            printf "/%s" "$file"
        else
            dir="${dir%/}"
            printf "%s/%s" "$dir" "$file"
        fi
    fi
}

validate_dbname() {
    local db="$1"
    if [[ -z "$db" ]]; then
        log_error "Database name cannot be empty."
        return 1
    fi
    if [[ "$db" =~ [^a-zA-Z0-9_\$#@-] ]]; then
        log_error "Invalid database identifier: '$db'. Disallowed special characters."
        return 1
    fi
    case "${db,,}" in
        master|model|msdb|tempdb)
            log_error "Cannot run migration operations directly on system database '$db'."
            return 1
            ;;
    esac
    return 0
}

read_databases_file() {
    local file="${1:-databases.txt}"
    local dbs=()
    if [[ ! -f "$file" ]]; then
        log_error "Databases list file not found: $file"
        exit 1
    fi
    while IFS= read -r line || [[ -n "$line" ]]; do
        line=$(echo "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        [[ -z "$line" || "$line" =~ ^# ]] && continue
        if validate_dbname "$line"; then
            dbs+=("$line")
        else
            log_error "Invalid database entry in $file: '$line'"
            exit 1
        fi
    done < "$file"

    if [[ ${#dbs[@]} -eq 0 ]]; then
        log_error "No valid databases found in $file."
        exit 1
    fi
    printf "%s\n" "${dbs[@]}"
}

confirm_action() {
    local prompt_msg="$1"
    local default_ans="${2:-N}"
    local ans

    if [[ "${NON_INTERACTIVE:-NO}" == "YES" ]]; then
        log_warn "Non-interactive mode: proceeding with affirmative."
        return 0
    fi

    printf "${COLOR_YELLOW}%s [y/N]: ${COLOR_RESET}" "$prompt_msg"
    read -r ans
    ans="${ans:-$default_ans}"
    if [[ "$ans" =~ ^[Yy]$ ]]; then
        return 0
    fi
    return 1
}
