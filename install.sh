
#!/usr/bin/env bash

set -Eeuo pipefail

# ============================================================
# HostMetrics Unified Installer
# Version: 1.0.0
# Repository: fa6ian-godless/HostMetrics
# Branch: python-implementation
# ============================================================

VERSION="1.0.0"
REPO="fa6ian-godless/HostMetrics"
BRANCH="python-implementation"

ARCHIVE_URL="https://github.com/${REPO}/archive/refs/heads/${BRANCH}.tar.gz"

APP_DIR="/opt/hostmetrics"
SRC_DIR="$APP_DIR/src"
COLLECTOR_DIR="$SRC_DIR/collector"
WEB_DIR="$SRC_DIR/web-panel"
VENV_DIR="$APP_DIR/.venv"

CONFIG_DIR="/etc/hostmetrics"
SERVICE_USER="hostmetrics"

WEB_PORT=8000

TMP_DIR=""
SOURCE_DIR=""
INSTALL_MODE=""
PYTHON_BIN=""

# ---------------- COLORS ----------------

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

info() {
    echo -e "${CYAN}[*]${RESET} $*"
}

success() {
    echo -e "${GREEN}[+]${RESET} $*"
}

warn() {
    echo -e "${YELLOW}[!]${RESET} $*"
}

die() {
    echo -e "${RED}[-]${RESET} $*" >&2
    exit 1
}

# ---------------- CLEANUP ----------------

cleanup() {
    if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
        rm -rf "$TMP_DIR"
    fi
}

trap cleanup EXIT

# ---------------- BANNER ----------------

banner() {
    clear 2>/dev/null || true

    echo -e "${CYAN}${BOLD}"

    cat <<'EOF'
 _   _           _   __  __      _       _
| | | | ___  ___| |_|  \/  | ___| |_ _ __(_) ___ ___
| |_| |/ _ \/ __| __| |\/| |/ _ \ __| '__| |/ __/ __|
|  _  | (_) \__ \ |_| |  | |  __/ |_| |  | | (__\__ \
|_| |_|\___/|___/\__|_|  |_|\___|\__|_|  |_|\___|___/

EOF

    echo -e "${RESET}"
    echo -e "${BOLD}HostMetrics Installer v${VERSION}${RESET}"
    echo "=================================================="
    echo
}

# ---------------- ROOT ----------------


require_root() {
    if [[ "$EUID" -eq 0 ]]; then
        return 0
    fi

    if ! command -v sudo >/dev/null 2>&1; then
        die "Please run this installer as root."
    fi

    local self_copy
    self_copy="$(mktemp /tmp/hostmetrics.XXXXXX.sh)"

    info "Requesting root privileges..."

    if ! curl -fsSL \
        "https://raw.githubusercontent.com/fa6ian-godless/HostMetrics/python-implementation/install.sh" \
        -o "$self_copy"; then
        rm -f "$self_copy"
        die "Failed to download installer."
    fi

    chmod 700 "$self_copy"

    local result=0

    sudo -v || result=$?

    if [[ "$result" -eq 0 ]]; then
        sudo bash "$self_copy" "$@" || result=$?
    fi

    rm -f "$self_copy"

    exit "$result"
}


# ---------------- MENU ----------------

show_menu() {
    banner

    echo -e "${BOLD}Select installation mode:${RESET}"
    echo

    echo -e "${GREEN}1)${RESET} Install Collector"
    echo -e "${GREEN}2)${RESET} Install Web Panel"
    echo -e "${GREEN}3)${RESET} Install Everything"
    echo
    echo -e "${RED}0)${RESET} Exit"
    echo

    read -r -p "Select option [0-3]: " INSTALL_MODE

    case "$INSTALL_MODE" in
        1|2|3) ;;
        0) exit 0 ;;
        *) die "Invalid option." ;;
    esac
}

# ---------------- DEPENDENCIES ----------------

install_dependencies() {
    info "Installing system dependencies..."

    if command -v pacman >/dev/null 2>&1; then

        pacman -Sy --needed --noconfirm \
            python python-pip curl tar ca-certificates

    elif command -v apt-get >/dev/null 2>&1; then

        apt-get update

        DEBIAN_FRONTEND=noninteractive apt-get install -y \
            python3 python3-venv python3-pip \
            curl tar ca-certificates

    elif command -v dnf >/dev/null 2>&1; then

        dnf install -y python3 python3-pip curl tar ca-certificates

    elif command -v zypper >/dev/null 2>&1; then

        zypper --non-interactive install \
            python3 python3-pip curl tar ca-certificates

    else
        die "Unsupported Linux distribution."
    fi

    PYTHON_BIN="$(command -v python3 || command -v python || true)"

    [[ -n "$PYTHON_BIN" ]] ||
        die "Python 3 not found."

    "$PYTHON_BIN" -m venv --help >/dev/null 2>&1 ||
        die "Python venv module is missing."

    "$PYTHON_BIN" - <<'PY'
import sys

if sys.version_info < (3, 12):
    raise SystemExit("HostMetrics requires Python 3.12 or newer.")
PY

    success "System dependencies installed."
}

# ---------------- DOWNLOAD ----------------

download_sources() {
    info "Downloading HostMetrics from GitHub..."

    TMP_DIR="$(mktemp -d /tmp/hostmetrics.XXXXXX)"

    local archive="$TMP_DIR/source.tar.gz"
    local unpack="$TMP_DIR/source"

    curl -fL --retry 3 \
        --connect-timeout 15 \
        "$ARCHIVE_URL" \
        -o "$archive" ||
        die "Failed to download repository."

    mkdir -p "$unpack"

    tar -xzf "$archive" \
        --strip-components=1 \
        -C "$unpack" ||
        die "Failed to extract repository."

    local required_files=(
        "src/collector/collector.py"
        "src/collector-requirements"
        "src/full-requirements"
        "src/web-panel/main.py"
        "src/web-panel/database.py"
        "src/web-panel/static/index.html"
        "src/web-requirements"
    )

    local file

    for file in "${required_files[@]}"; do
        [[ -e "$unpack/$file" ]] ||
            die "Missing repository file: $file"
    done

    SOURCE_DIR="$unpack"

    success "Repository downloaded successfully."
}

# ---------------- SERVICE USER ----------------

create_service_user() {
    if ! id "$SERVICE_USER" >/dev/null 2>&1; then

        local nologin_bin
        nologin_bin="$(command -v nologin || echo /usr/sbin/nologin)"

        useradd \
            --system \
            --user-group \
            --home-dir "$APP_DIR" \
            --shell "$nologin_bin" \
            "$SERVICE_USER"
    fi

    install -d -m 0755 \
        "$APP_DIR" \
        "$SRC_DIR" \
        "$CONFIG_DIR"
}

# ---------------- COPY FILES ----------------

copy_project_files() {
    info "Copying project files..."

    # Сохраняем существующие данные, включая metrics.db.
    install -d -m 0755 "$APP_DIR" "$SRC_DIR"

    # Копируем исходный код проекта.
    cp -a "$SOURCE_DIR/src/." "$SRC_DIR/"

    success "Project files copied."
}


# ---------------- VIRTUAL ENVIRONMENT ----------------

prepare_venv() {
    if [[ ! -x "$VENV_DIR/bin/python" ]]; then
        "$PYTHON_BIN" -m venv "$VENV_DIR"
    fi

    "$VENV_DIR/bin/python" -m pip install --upgrade pip
}

install_requirements() {
    local requirements="$SRC_DIR/$1"

    [[ -f "$requirements" ]] ||
        die "Requirements file not found: $requirements"

    info "Installing $1..."

    "$VENV_DIR/bin/python" -m pip install \
        -r "$requirements"

    success "Dependencies installed."
}

# ---------------- COLLECTOR CONFIG ----------------

configure_collector() {
    local server_name
    local panel_host
    local panel_port

    install -d -m 0755 "$COLLECTOR_DIR"

    if [[ -f "$CONFIG_DIR/collector.json" ]]; then

        info "Existing collector configuration preserved."

    else

        banner

        echo -e "${BOLD}Collector configuration${RESET}"
        echo

        read -r -p "Server name [$(hostname)]: " server_name
        server_name="${server_name:-$(hostname)}"

        if [[ "$INSTALL_MODE" == "3" ]]; then

            panel_host="127.0.0.1"
            panel_port="$WEB_PORT"

        else

            read -r -p "Web Panel IP/hostname: " panel_host

            [[ -n "$panel_host" ]] ||
                die "Web Panel address cannot be empty."

            read -r -p "Web Panel port [$WEB_PORT]: " panel_port
            panel_port="${panel_port:-$WEB_PORT}"

        fi

        [[ "$panel_port" =~ ^[0-9]+$ ]] &&
            (( panel_port >= 1 && panel_port <= 65535 )) ||
            die "Invalid Web Panel port."

        "$PYTHON_BIN" - \
            "$CONFIG_DIR/collector.json" \
            "$server_name" \
            "$panel_host" \
            "$panel_port" <<'PY'

import json
import sys

path, name, host, port = sys.argv[1:]

config = {
    "server_name": name,
    "webpanel_ip": host,
    "webpanel_port": int(port)
}

with open(path, "w", encoding="utf-8") as file:
    json.dump(config, file, indent=4)

PY

    fi

    # collector.py читает config.json из WorkingDirectory.

    install -m 0600 \
        -o "$SERVICE_USER" \
        -g "$SERVICE_USER" \
        "$CONFIG_DIR/collector.json" \
        "$COLLECTOR_DIR/config.json"
}

# ---------------- SYSTEMD ----------------

create_collector_service() {
    cat > /etc/systemd/system/hostmetrics-collector.service <<EOF
[Unit]
Description=HostMetrics Collector
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
User=$SERVICE_USER
Group=$SERVICE_USER
WorkingDirectory=$COLLECTOR_DIR
ExecStart=$VENV_DIR/bin/python $COLLECTOR_DIR/collector.py
Restart=always
RestartSec=5
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF
}

create_web_service() {
    cat > /etc/systemd/system/hostmetrics-web.service <<EOF
[Unit]
Description=HostMetrics Web Panel
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
User=$SERVICE_USER
Group=$SERVICE_USER
WorkingDirectory=$WEB_DIR
ExecStart=$VENV_DIR/bin/python $WEB_DIR/main.py
Restart=always
RestartSec=5
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF
}

# ---------------- INSTALL COMPONENTS ----------------

install_collector() {
    install_requirements "collector-requirements"

    configure_collector

    create_collector_service
}

install_web_panel() {
    install_requirements "web-requirements"

    create_web_service
}

install_everything() {
    install_requirements "full-requirements"

    configure_collector

    create_web_service
    create_collector_service
}

# ---------------- PERMISSIONS ----------------

set_permissions() {
    chown -R root:"$SERVICE_USER" "$APP_DIR"

    chmod -R u=rwX,g=rX,o= "$APP_DIR"

    chown -R "$SERVICE_USER:$SERVICE_USER" \
        "$COLLECTOR_DIR" \
        "$WEB_DIR"

    chmod 0600 "$COLLECTOR_DIR/config.json" 2>/dev/null || true

    install -d -o "$SERVICE_USER" -g "$SERVICE_USER" -m 0750 \
        /var/lib/hostmetrics
}

# ---------------- START SERVICES ----------------

start_services() {
    systemctl daemon-reload

    if [[ "$INSTALL_MODE" == "2" || "$INSTALL_MODE" == "3" ]]; then
        systemctl enable --now hostmetrics-web.service
    fi

    if [[ "$INSTALL_MODE" == "1" || "$INSTALL_MODE" == "3" ]]; then
        systemctl enable --now hostmetrics-collector.service
    fi
}

# ---------------- RESULT ----------------

show_result() {
    echo
    echo "=================================================="

    success "HostMetrics installation completed!"

    echo "=================================================="
    echo

    if [[ "$INSTALL_MODE" == "2" || "$INSTALL_MODE" == "3" ]]; then
        echo "Web Panel: http://SERVER_IP:$WEB_PORT"
        echo "Service: systemctl status hostmetrics-web"
        echo "Logs: journalctl -u hostmetrics-web -f"
        echo
    fi

    if [[ "$INSTALL_MODE" == "1" || "$INSTALL_MODE" == "3" ]]; then
        echo "Collector: systemctl status hostmetrics-collector"
        echo "Logs: journalctl -u hostmetrics-collector -f"
        echo
    fi

    warn "The current API does not authenticate incoming collectors."
    warn "Restrict access to trusted networks."
}

# ---------------- MAIN ----------------

main() {
    require_root "$@"

    banner

    show_menu

    install_dependencies

    download_sources

    create_service_user

    copy_project_files

    prepare_venv

    case "$INSTALL_MODE" in

        1)
            install_collector
            ;;

        2)
            install_web_panel
            ;;

        3)
            install_everything
            ;;

    esac

    set_permissions

    start_services

    show_result
}

main "$@"
