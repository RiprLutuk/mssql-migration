#!/usr/bin/env bash
# ==============================================================================
# Script: install_dependencies.sh
# Purpose: Installs Microsoft ODBC Driver 18, sqlcmd, and prerequisites on WSL/Linux
# ==============================================================================

set -Eeuo pipefail

log() {
    printf "[%s] %s\n" "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

error() {
    printf "[%s] ERROR: %s\n" "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >&2
}

if [[ $(id -u) -ne 0 ]]; then
    SUDO="sudo"
else
    SUDO=""
fi

log "Checking system architecture and distribution..."
ARCH="$(uname -m)"
if [[ "$ARCH" != "x86_64" && "$ARCH" != "aarch64" && "$ARCH" != "arm64" ]]; then
    error "Unsupported architecture: $ARCH"
    exit 1
fi

if [[ -f /etc/os-release ]]; then
    . /etc/os-release
    DISTRO_ID="${ID:-ubuntu}"
    VERSION_ID="${VERSION_ID:-}"
else
    error "Cannot determine Linux distribution from /etc/os-release"
    exit 1
fi

log "Detected OS: $DISTRO_ID $VERSION_ID ($ARCH)"

# Install baseline utilities
if command -v apt-get >/dev/null 2>&1; then
    log "Updating apt repositories and installing prerequisites..."
    $SUDO apt-get update -y
    $SUDO apt-get install -y curl gnupg lsb-release bc ca-certificates

    # Microsoft Repo
    log "Configuring Microsoft package repository..."
    CURL_VER=""
    case "$VERSION_ID" in
        20.04) CURL_VER="20.04" ;;
        22.04) CURL_VER="22.04" ;;
        24.04|26.04|*) CURL_VER="24.04" ;; # Default to newest supported repo
    esac

    curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | $SUDO gpg --dearmor -o /usr/share/keyrings/microsoft-prod.gpg --yes 2>/dev/null || true
    echo "deb [arch=amd64,arm64 signed-by=/usr/share/keyrings/microsoft-prod.gpg] https://packages.microsoft.com/ubuntu/${CURL_VER}/prod $(lsb_release -cs 2>/dev/null || echo 'noble') main" | $SUDO tee /etc/apt/sources.list.d/mssql-release.list >/dev/null

    log "Updating package cache..."
    $SUDO apt-get update -y || true

    log "Installing msodbcsql18 and mssql-tools18..."
    ACCEPT_EULA=Y $SUDO apt-get install -y msodbcsql18 mssql-tools18 unixodbc-dev || {
        log "Apt install failed or package not available for this distro version. Attempting standalone sqlcmd installation..."
        curl -fsSL https://github.com/microsoft/go-sqlcmd/releases/latest/download/sqlcmd-linux-amd64.tar.bz2 -o /tmp/sqlcmd.tar.bz2 2>/dev/null || true
        if [[ -f /tmp/sqlcmd.tar.bz2 ]]; then
            $SUDO tar -xjf /tmp/sqlcmd.tar.bz2 -C /usr/local/bin/
            rm -f /tmp/sqlcmd.tar.bz2
        fi
    }

    # Add to PATH
    if [[ -d /opt/mssql-tools18/bin ]]; then
        export PATH="$PATH:/opt/mssql-tools18/bin"
        if ! grep -q '/opt/mssql-tools18/bin' "$HOME/.bashrc" 2>/dev/null; then
            echo 'export PATH="$PATH:/opt/mssql-tools18/bin"' >> "$HOME/.bashrc"
        fi
    fi
elif command -v dnf >/dev/null 2>&1; then
    log "Configuring Microsoft repository for RHEL/CentOS/Fedora..."
    $SUDO curl -fsSL -o /etc/yum.repos.d/mssql-release.repo https://packages.microsoft.com/config/rhel/9/prod.repo
    ACCEPT_EULA=Y $SUDO dnf install -y msodbcsql18 mssql-tools18 unixODBC-devel bc curl
    export PATH="$PATH:/opt/mssql-tools18/bin"
else
    error "Unsupported package manager. Please install sqlcmd and msodbcsql18 manually."
    exit 1
fi

log "Verifying sqlcmd installation..."
if command -v sqlcmd >/dev/null 2>&1; then
    log "sqlcmd successfully installed: $(command -v sqlcmd)"
    sqlcmd -? | head -n 3 || true
elif [[ -x /opt/mssql-tools18/bin/sqlcmd ]]; then
    log "sqlcmd found at /opt/mssql-tools18/bin/sqlcmd"
else
    log "WARNING: sqlcmd binary not in PATH. You may need to run: export PATH=\"\$PATH:/opt/mssql-tools18/bin\""
fi

log "Dependencies installation complete."
