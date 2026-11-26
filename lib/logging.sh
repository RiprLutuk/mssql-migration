#!/usr/bin/env bash
# ==============================================================================
# Module: lib/logging.sh
# Purpose: Centralized logging, timestamps, colors, redaction, and execution timers
# ==============================================================================

# Ensure secure file creation
umask 077

LOG_FILE=""
_TIMER_START=0

# Color definitions if running in terminal
if [[ -t 1 ]]; then
    COLOR_RESET="\033[0m"
    COLOR_RED="\033[0;31m"
    COLOR_GREEN="\033[0;32m"
    COLOR_YELLOW="\033[0;33m"
    COLOR_BLUE="\033[0;34m"
    COLOR_CYAN="\033[0;36m"
    COLOR_GRAY="\033[0;90m"
    COLOR_BOLD="\033[1m"
else
    COLOR_RESET=""
    COLOR_RED=""
    COLOR_GREEN=""
    COLOR_YELLOW=""
    COLOR_BLUE=""
    COLOR_CYAN=""
    COLOR_GRAY=""
    COLOR_BOLD=""
fi

init_logger() {
    local log_dir="${1:-./logs}"
    mkdir -p "$log_dir"
    chmod 700 "$log_dir" 2>/dev/null || true
    if [[ -z "$LOG_FILE" ]]; then
        local timestamp
        timestamp="$(date '+%Y%m%d_%H%M%S')"
        LOG_FILE="${log_dir}/migration_${timestamp}.log"
        touch "$LOG_FILE"
        chmod 600 "$LOG_FILE"
    fi
}

redact_sensitive() {
    local input="$1"
    # Redact passwords, hashes, tokens
    sed -E \
        -e 's/Password=[^;"]+/Password=***REDACTED***/gI' \
        -e 's/-P[[:space:]]+[^[:space:]]+/-P ***REDACTED***/g' \
        -e 's/PASSWORD[[:space:]]*=[[:space:]]*0x[0-9a-fA-F]+/PASSWORD = 0x***HASH_REDACTED***/gI' \
        -e 's/HASHED[[:space:]]*,[[:space:]]*SID[[:space:]]*=[[:space:]]*0x[0-9a-fA-F]+/HASHED, SID = 0x***REDACTED***/gI' \
        <<< "$input"
}

_write_log() {
    local level="$1"
    local color="$2"
    shift 2
    local message="$*"
    local timestamp
    timestamp="$(date '+%Y-%m-%d %H:%M:%S')"
    local clean_msg
    clean_msg="$(redact_sensitive "$message")"

    # Terminal output
    printf "${color}[%s] [%-5s] %s${COLOR_RESET}\n" "$timestamp" "$level" "$clean_msg" >&2

    # File output (strip ANSI colors)
    if [[ -n "$LOG_FILE" && -f "$LOG_FILE" ]]; then
        printf "[%s] [%-5s] %s\n" "$timestamp" "$level" "$clean_msg" >> "$LOG_FILE"
    fi
}

log_info() {
    _write_log "INFO" "$COLOR_BLUE" "$*"
}

log_success() {
    _write_log "PASS" "$COLOR_GREEN" "$*"
}

log_warn() {
    _write_log "WARN" "$COLOR_YELLOW" "$*"
}

log_error() {
    _write_log "ERROR" "$COLOR_RED" "$*" >&2
}

log_audit() {
    _write_log "AUDIT" "$COLOR_CYAN" "$*"
}

log_debug() {
    if [[ "${DEBUG_MODE:-NO}" == "YES" ]]; then
        _write_log "DEBUG" "$COLOR_GRAY" "$*"
    fi
}

timer_start() {
    _TIMER_START=$(date +%s)
}

timer_stop() {
    local end_time
    end_time=$(date +%s)
    local duration=$((end_time - _TIMER_START))
    local hours=$((duration / 3600))
    local mins=$(((duration % 3600) / 60))
    local secs=$((duration % 60))
    printf "%02dh:%02dm:%02ds" "$hours" "$mins" "$secs"
}
