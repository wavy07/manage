#!/bin/bash
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"
# East Africa Time (EAT = UTC+3, no daylight saving) for EVERYTHING this script shows, logs, saves or sends:
# menus, backups, Telegram captions, log files and the background services it installs.
export TZ="EAT-3"
# The server clock itself is set to EAT too (cron, ls, journalctl, every other program). Runs once, only as root.
vt_force_eat_system() {
    [[ $EUID -eq 0 ]] || return 0
    local cur z="Africa/Dar_es_Salaam"
    cur=$(timedatectl show -p Timezone --value 2>/dev/null); [[ -n "$cur" ]] || cur=$(cat /etc/timezone 2>/dev/null)
    [[ "$cur" == "$z" ]] && return 0
    [[ -f "/usr/share/zoneinfo/$z" ]] || DEBIAN_FRONTEND=noninteractive apt-get install -y tzdata >/dev/null 2>&1
    [[ -f "/usr/share/zoneinfo/$z" ]] || return 0
    if ! { command -v timedatectl >/dev/null 2>&1 && timedatectl set-timezone "$z" >/dev/null 2>&1; }; then
        ln -sf "/usr/share/zoneinfo/$z" /etc/localtime; echo "$z" > /etc/timezone
    fi
    systemctl restart cron >/dev/null 2>&1 || systemctl restart crond >/dev/null 2>&1 || true   # cron reads the zone only when it starts
}

C_RESET=$'\033[0m'
C_BOLD=$'\033[1m'
C_DIM=$'\033[2m'
C_UL=$'\033[4m'

# Premium Color Palette
C_RED=$'\033[38;5;196m'      # Bright Red
C_GREEN=$'\033[38;5;46m'     # Neon Green
C_YELLOW=$'\033[38;5;226m'   # Bright Yellow
C_BLUE=$'\033[38;5;39m'      # Deep Sky Blue
C_PURPLE=$'\033[38;5;135m'   # Light Purple
C_CYAN=$'\033[38;5;51m'      # Cyan
C_WHITE=$'\033[38;5;255m'    # Bright White
C_GRAY=$'\033[38;5;245m'     # Gray
C_ORANGE=$'\033[38;5;208m'   # Orange

# Semantic Aliases
C_TITLE=$C_PURPLE
C_CHOICE=$C_CYAN
C_PROMPT=$C_BLUE
C_WARN=$C_YELLOW
C_DANGER=$C_RED
C_STATUS_A=$C_GREEN
C_STATUS_I=$C_GRAY
C_ACCENT=$C_ORANGE

SCRIPT_VERSION="2026-12-02.4"
DB_DIR="/etc/visibleTech"
DB_FILE="$DB_DIR/users.db"
INSTALL_FLAG_FILE="$DB_DIR/.install"
BADVPN_SERVICE_FILE="/etc/systemd/system/badvpn.service"
BADVPN_BUILD_DIR="/root/badvpn-build"
SSL_CERT_DIR="/etc/visibleTech/ssl"
SSL_CERT_CHAIN_FILE="$SSL_CERT_DIR/visibleTech.crt"
SSL_CERT_KEY_FILE="$SSL_CERT_DIR/visibleTech.key"

# --- WebSocket Proxy & Stunnel Variables ---
WS_SCRIPT="/usr/local/bin/visibleTech-ws.py"
WS_SERVICE_NAME="visibleTech-ws"
WS_SERVICE_FILE="/etc/systemd/system/visibleTech-ws.service"
WS_CONFIG_FILE="$DB_DIR/websocket_config.conf"
STUNNEL_DIR="$DB_DIR/stunnel"
STUNNEL_CONF="$STUNNEL_DIR/stunnel.conf"
STUNNEL_SERVICE_NAME="visibleTech-stunnel"
STUNNEL_SERVICE_FILE="/etc/systemd/system/visibleTech-stunnel.service"
STUNNEL_INFO_FILE="$DB_DIR/stunnel_info.conf"
STUNNEL_RENEW_HOOK="/etc/letsencrypt/renewal-hooks/deploy/visibleTech-stunnel.sh"

# --- Port Multiplexer (HAProxy: SSH / WebSocket / Stunnel / V2Ray on shared ports) ---
MUX_DIR="$DB_DIR/mux"
MUX_CFG="$MUX_DIR/haproxy.cfg"
MUX_CONF="$MUX_DIR/mux.conf"
MUX_PEM="$SSL_CERT_DIR/mux.pem"
MUX_SERVICE_NAME="visibleTech-mux"
MUX_SERVICE_FILE="/etc/systemd/system/visibleTech-mux.service"
MUX_RENEW_HOOK="/etc/letsencrypt/renewal-hooks/deploy/zz-visibleTech-mux.sh"
MUX_WS_PORT=10080      # WebSocket proxy, loopback only while the multiplexer is on
MUX_V2_PORT=10079      # internal V2Ray WS stage (loopback)
MUX_V2G_PORT=10078     # internal V2Ray gRPC stage (loopback)
MUX_DECOY_PORT=10077   # nginx serving the fake website on loopback while the multiplexer is on
# Imperva (Incapsula) edge ranges. Their servers open the plain port and may stay silent for a few seconds;
# without this the multiplexer treats a silent client as SSH and answers with the SSH banner -> Imperva shows 503.
MUX_CDN_RANGES="199.83.128.0/21 198.143.32.0/19 149.126.72.0/21 103.28.248.0/22 45.64.64.0/22 185.11.124.0/22 192.230.64.0/18 107.154.0.0/16 45.60.0.0/16 45.223.0.0/16 131.125.128.0/17"
DNSTT_SERVICE_FILE="/etc/systemd/system/dnstt.service"
DNSTT_BINARY="/usr/local/bin/dnstt-server"
DNSTT_KEYS_DIR="/etc/visibleTech/dnstt"
DNSTT_CONFIG_FILE="$DB_DIR/dnstt_info.conf"
# FastDns Moded (DNSTT + EDNS proxy)
FASTDNS_MODED_DIR="/usr/local/lib/visibleTech-fastdns"
FASTDNS_MODED_SCRIPT="$FASTDNS_MODED_DIR/moded.sh"
FASTDNS_DIR="/etc/fastdns"
FASTDNS_SERVICE_FILE="/etc/systemd/system/server-sldns.service"
FASTDNS_EDNS_SERVICE_FILE="/etc/systemd/system/edns-proxy.service"
FASTDNS_TUNNELS_FILE="$FASTDNS_DIR/tunnels.conf"
FASTDNS_KEYS_PUB="$FASTDNS_DIR/server.pub"
# Bandwidth (GB) values: up to 4 decimals, same rule as the web panel (0.0001 GB steps)
BW_INPUT_RE='^([0-9]+(\.[0-9]{0,4})?|\.[0-9]{1,4})$'
# _bw_norm 17.3510 -> 17.351 | 5. -> 5 | .5 -> 0.5 | 0 -> 0   (round to 4 decimals, trim zeros)
_bw_norm() {
    awk -v v="${1:-0}" 'BEGIN{s=sprintf("%.4f", v+0); sub(/0+$/,"",s); sub(/\.$/,"",s); print (s==""?"0":s)}'
}

# V2Ray (Xray): VMess / VLESS / Trojan / Shadowsocks over WS + gRPC
V2_DIR="$DB_DIR/v2ray"
V2_LIB_DIR="/usr/local/lib/visibleTech-v2ray"
V2_MANAGER="$V2_LIB_DIR/ffv2ray.py"
V2_XRAY_BIN="$V2_LIB_DIR/xray"
V2_REPO_BASE="https://raw.githubusercontent.com/wavy07/manage/main/V2RAY%20MODED"
V2_XRAY_SERVICE="ff-xray"
V2_NGINX_SERVICE="ff-v2ray-nginx"
V2_LIMITER_SERVICE="ff-v2ray-limiter"
V2_XRAY_SERVICE_FILE="/etc/systemd/system/ff-xray.service"
V2_NGINX_SERVICE_FILE="/etc/systemd/system/ff-v2ray-nginx.service"
V2_LIMITER_SERVICE_FILE="/etc/systemd/system/ff-v2ray-limiter.service"
DNS_INFO_FILE="$DB_DIR/dns_info.conf"
UDP_CUSTOM_DIR="/root/udp"
UDP_CUSTOM_SERVICE_FILE="/etc/systemd/system/udp-custom.service"
UDPGW_BINARY="/usr/local/bin/udpgw"
UDPGW_SERVICE_FILE="/etc/systemd/system/udpgw.service"
SSH_BANNER_FILE="/etc/bannerssh"
LIMITER_SCRIPT="/usr/local/bin/visibleTech-limiter.sh"
LIMITER_SERVICE="/etc/systemd/system/visibleTech-limiter.service"
BANDWIDTH_DIR="$DB_DIR/bandwidth"
BANDWIDTH_SCRIPT="/usr/local/bin/visibleTech-bandwidth.sh"
BANDWIDTH_SERVICE="/etc/systemd/system/visibleTech-bandwidth.service"
LEGACY_BANDWIDTH_DIR="/usr/local/bin/visibleTech-bandwidth"
TRIAL_CLEANUP_SCRIPT="/usr/local/bin/visibleTech-trial-cleanup.sh"
LOGIN_INFO_SCRIPT="/usr/local/bin/visibleTech-login-info.sh"
ADMIN_MSG_DIR="$DB_DIR/admin_messages"
ADMIN_MSG_GLOBAL="$DB_DIR/admin_message_global.txt"
SSHD_FF_CONFIG="/etc/ssh/sshd_config.d/visibleTech.conf"

# --- Web Panel Variables ---
PANEL_SCRIPT="/usr/local/bin/visibleTech-panel.py"
PANEL_HTML_DIR="$DB_DIR/panel"
PANEL_HTML_FILE="$DB_DIR/panel/index.html"
PANEL_CONF="$DB_DIR/panel.conf"
PANEL_SERVICE_FILE="/etc/systemd/system/visibleTech-panel.service"
PANEL_PORT=44380
# Default web panel admin login for a fresh install (change later from Web Panel > [4] or the panel Settings page)
PANEL_DEFAULT_USER="visible"
PANEL_DEFAULT_PASS="zombie"
PANEL_DEFAULT_SECRET="panel_vy4au6zu"
PANEL_REPO_BASE="https://github.com/wavy07/manage/raw/main/panel"
# VPS reinstall (menu option 23): downloads reinstall.sh from this repo
REINSTALL_URL="https://raw.githubusercontent.com/wavy07/manage/main/reinstall.sh"
# Script self-update (menu option 24 / menu --update): the menu.sh in the root of the repo, branch main
MENU_REPO_URL="https://raw.githubusercontent.com/wavy07/manage/main/menu.sh"
REINSTALL_FILE="/root/reinstall.sh"

# --- ZiVPN Variables ---
ZIVPN_DIR="/etc/zivpn"
ZIVPN_BIN="/usr/local/bin/zivpn"
ZIVPN_SERVICE_FILE="/etc/systemd/system/zivpn.service"
ZIVPN_CONFIG_FILE="$ZIVPN_DIR/config.json"
ZIVPN_CERT_FILE="$ZIVPN_DIR/zivpn.crt"
ZIVPN_KEY_FILE="$ZIVPN_DIR/zivpn.key"

DESEC_TOKEN="V55cFY8zTictLCPfviiuX5DHjs15"
DESEC_DOMAIN="manager.visibleTech.qzz.io"

SELECTED_USER=""
UNINSTALL_MODE="interactive"
BANNER_CACHE_TTL=15
BANNER_CACHE_TS=0
BANNER_CACHE_OS_NAME=""
BANNER_CACHE_UP_TIME=""
BANNER_CACHE_RAM_USAGE=""
BANNER_CACHE_CPU_LOAD=""
BANNER_CACHE_ONLINE_USERS=0
BANNER_CACHE_TOTAL_USERS=0
SSH_SESSION_CACHE_TTL=10
SSH_SESSION_CACHE_TS=0
SSH_SESSION_CACHE_DB_MTIME=0
SSH_SESSION_TOTAL=0
APT_CACHE_READY=0
FF_USERS_GROUP="ffusers"
declare -A SSH_SESSION_COUNTS=()
declare -A SSH_SESSION_PIDS=()

# --- Package Manager Abstraction ---
FF_PKG_MGR=""
_detect_pkg_manager() {
    if command -v apt-get &>/dev/null; then
        FF_PKG_MGR="apt"
    elif command -v dnf &>/dev/null; then
        FF_PKG_MGR="dnf"
    elif command -v yum &>/dev/null; then
        FF_PKG_MGR="yum"
    elif command -v zypper &>/dev/null; then
        FF_PKG_MGR="zypper"
    elif command -v pacman &>/dev/null; then
        FF_PKG_MGR="pacman"
    else
        echo -e "${C_RED}❌ No supported package manager found (apt/dnf/yum/zypper/pacman).${C_RESET}"
        exit 1
    fi
}
_detect_pkg_manager

_map_pkg_names() {
    local -a result=()
    local pkg
    for pkg in "$@"; do
        case "$FF_PKG_MGR" in
            dnf|yum)
                case "$pkg" in
                    build-essential) result+=(gcc gcc-c++ make) ;;
                    libssl-dev) result+=(openssl-devel) ;;
                    libnspr4-dev) result+=(nspr-devel) ;;
                    libnss3-dev) result+=(nss-devel) ;;
                    stunnel4) result+=(stunnel) ;;
                    pkg-config) result+=(pkgconf) ;;
                    *) result+=("$pkg") ;;
                esac ;;
            zypper)
                case "$pkg" in
                    build-essential) result+=(gcc gcc-c++ make) ;;
                    libssl-dev) result+=(libopenssl-devel) ;;
                    libnspr4-dev) result+=(mozilla-nspr-devel) ;;
                    libnss3-dev) result+=(mozilla-nss-devel) ;;
                    stunnel4) result+=(stunnel) ;;
                    *) result+=("$pkg") ;;
                esac ;;
            pacman)
                case "$pkg" in
                    build-essential) result+=(base-devel) ;;
                    libssl-dev) result+=(openssl) ;;
                    libnspr4-dev) result+=(nspr) ;;
                    libnss3-dev) result+=(nss) ;;
                    stunnel4) result+=(stunnel) ;;
                    bc) result+=(bc) ;;
                    *) result+=("$pkg") ;;
                esac ;;
            *) result+=("$pkg") ;;
        esac
    done
    printf '%s\n' "${result[@]}"
}

if [[ $EUID -ne 0 ]]; then
   echo -e "${C_RED}❌ Error: This script requires root privileges to run.${C_RESET}"
   exit 1
fi

get_ubuntu_codename() {
    local codename=""

    if [[ -r /etc/os-release ]]; then
        codename=$(awk -F= '/^(VERSION_CODENAME|UBUNTU_CODENAME)=/{gsub(/"/, "", $2); if ($2 != "") { print $2; exit }}' /etc/os-release 2>/dev/null)
    fi

    if [[ -z "$codename" ]] && command -v lsb_release &>/dev/null; then
        codename=$(lsb_release -sc 2>/dev/null)
    fi

    echo "$codename"
}

is_known_eol_ubuntu_codename() {
    case "$1" in
        yakkety|zesty|artful|cosmic|disco|eoan|groovy|hirsute|impish|kinetic|lunar|mantic|oracular|plucky)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

rewrite_ubuntu_apt_sources() {
    local mode="$1"
    local os_id=""
    local changed=false
    local file backup_file
    local from_archive to_archive from_security to_security from_ports to_ports
    local -a source_files=("/etc/apt/sources.list" /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources)

    if [[ -r /etc/os-release ]]; then
        os_id=$(awk -F= '/^ID=/{gsub(/"/, "", $2); print $2; exit}' /etc/os-release 2>/dev/null)
    fi
    [[ "$os_id" == "ubuntu" ]] || return 1

    case "$mode" in
        primary)
            from_archive='https?://([A-Za-z0-9-]+\.)?archive\.ubuntu\.com/ubuntu'
            to_archive='http://archive.ubuntu.com/ubuntu'
            from_security='https?://security\.ubuntu\.com/ubuntu'
            to_security='http://security.ubuntu.com/ubuntu'
            from_ports='https?://ports\.ubuntu\.com/ubuntu-ports'
            to_ports='http://ports.ubuntu.com/ubuntu-ports'
            ;;
        old-releases)
            from_archive='https?://([A-Za-z0-9-]+\.)?archive\.ubuntu\.com/ubuntu'
            to_archive='http://old-releases.ubuntu.com/ubuntu'
            from_security='https?://security\.ubuntu\.com/ubuntu'
            to_security='http://old-releases.ubuntu.com/ubuntu'
            from_ports='https?://ports\.ubuntu\.com/ubuntu-ports'
            to_ports='http://old-releases.ubuntu.com/ubuntu'
            ;;
        *)
            return 1
            ;;
    esac

    for file in "${source_files[@]}"; do
        [[ -f "$file" ]] || continue
        if grep -Eq "$from_archive|$from_security|$from_ports" "$file" 2>/dev/null; then
            backup_file="${file}.bak.visibleTech"
            [[ -f "$backup_file" ]] || cp "$file" "$backup_file" 2>/dev/null || true
            sed -i -E \
                -e "s|$from_archive|$to_archive|g" \
                -e "s|$from_security|$to_security|g" \
                -e "s|$from_ports|$to_ports|g" \
                "$file" 2>/dev/null
            changed=true
        fi
    done

    $changed
}

repair_ubuntu_apt_mirrors() {
    rewrite_ubuntu_apt_sources "primary"
}

switch_ubuntu_to_old_releases() {
    local codename
    codename=$(get_ubuntu_codename)
    [[ -n "$codename" ]] || return 1
    is_known_eol_ubuntu_codename "$codename" || return 1
    rewrite_ubuntu_apt_sources "old-releases"
}

ff_apt_update() {
    local -a apt_opts=(
        -o Acquire::Retries=3
        -o Acquire::ForceIPv4=true
        -o Acquire::http::Timeout=20
        -o Acquire::https::Timeout=20
        -o Acquire::http::Pipeline-Depth=0
    )

    if (( APT_CACHE_READY == 1 )); then
        return 0
    fi

    if DEBIAN_FRONTEND=noninteractive apt-get "${apt_opts[@]}" update; then
        APT_CACHE_READY=1
        return 0
    fi

    if repair_ubuntu_apt_mirrors; then
        echo -e "${C_YELLOW}⚠️ APT mirror timed out. Switching Ubuntu sources to archive.ubuntu.com and retrying...${C_RESET}"
        apt-get clean >/dev/null 2>&1 || true
        if DEBIAN_FRONTEND=noninteractive apt-get "${apt_opts[@]}" update; then
            APT_CACHE_READY=1
            return 0
        fi
    fi

    if switch_ubuntu_to_old_releases; then
        echo -e "${C_YELLOW}⚠️ Detected an end-of-life Ubuntu release. Switching APT sources to old-releases.ubuntu.com and retrying...${C_RESET}"
        apt-get clean >/dev/null 2>&1 || true
        if DEBIAN_FRONTEND=noninteractive apt-get "${apt_opts[@]}" update; then
            APT_CACHE_READY=1
            return 0
        fi
    fi

    echo -e "${C_RED}❌ Failed to refresh package lists. Please check VPS network, DNS, or blocked Ubuntu mirrors.${C_RESET}"
    return 1
}

ff_apt_install() {
    local -a packages=("$@")
    (( ${#packages[@]} > 0 )) || return 0

    ff_apt_update || return 1
    DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Use-Pty=0 install "${packages[@]}"
}

ff_apt_purge() {
    local -a packages=("$@")
    (( ${#packages[@]} > 0 )) || return 0
    DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Use-Pty=0 purge "${packages[@]}"
}

ff_pkg_install() {
    local -a packages=("$@")
    (( ${#packages[@]} > 0 )) || return 0
    local -a mapped=()
    mapfile -t mapped < <(_map_pkg_names "${packages[@]}")
    case "$FF_PKG_MGR" in
        apt) ff_apt_install "${mapped[@]}" ;;
        dnf) dnf install -y -q "${mapped[@]}" ;;
        yum) yum install -y -q "${mapped[@]}" ;;
        zypper) zypper install -y -q "${mapped[@]}" ;;
        pacman) pacman -S --noconfirm --needed "${mapped[@]}" ;;
        *) echo -e "${C_RED}❌ Unsupported package manager.${C_RESET}"; return 1 ;;
    esac
}

ff_pkg_purge() {
    local -a packages=("$@")
    (( ${#packages[@]} > 0 )) || return 0
    local -a mapped=()
    mapfile -t mapped < <(_map_pkg_names "${packages[@]}")
    case "$FF_PKG_MGR" in
        apt) ff_apt_purge "${mapped[@]}" ;;
        dnf) dnf remove -y -q "${mapped[@]}" ;;
        yum) yum remove -y -q "${mapped[@]}" ;;
        zypper) zypper remove -y "${mapped[@]}" ;;
        pacman) pacman -Rns --noconfirm "${mapped[@]}" 2>/dev/null ;;
        *) echo -e "${C_RED}❌ Unsupported package manager.${C_RESET}"; return 1 ;;
    esac
}

ff_pkg_autoremove() {
    case "$FF_PKG_MGR" in
        apt) apt-get autoremove -y >/dev/null 2>&1 ;;
        dnf) dnf autoremove -y -q >/dev/null 2>&1 ;;
        yum) yum autoremove -y -q >/dev/null 2>&1 ;;
        zypper) zypper packages --unneeded 2>/dev/null | awk -F'|' 'NR>3{print $3}' | xargs -r zypper remove -y >/dev/null 2>&1 ;;
        pacman) pacman -Qdtq 2>/dev/null | xargs -r pacman -Rns --noconfirm >/dev/null 2>&1 ;;
    esac
    return 0
}

ff_pkg_is_installed() {
    local pkg="$1"
    case "$FF_PKG_MGR" in
        apt) dpkg -s "$pkg" &>/dev/null ;;
        dnf|yum) rpm -q "$pkg" &>/dev/null ;;
        zypper) rpm -q "$pkg" &>/dev/null ;;
        pacman) pacman -Q "$pkg" &>/dev/null ;;
    esac
}

# Mandatory Dependency Check (Added jq and curl)
check_environment() {
    local missing_packages=()
    local cmd

    for cmd in bc jq curl wget; do
        if ! command -v "$cmd" &> /dev/null; then
            missing_packages+=("$cmd")
        fi
    done

    if (( ${#missing_packages[@]} > 0 )); then
        echo -e "${C_YELLOW}⚠️ Installing missing dependencies: ${missing_packages[*]}${C_RESET}"
        ff_pkg_install "${missing_packages[@]}" >/dev/null 2>&1 || {
            echo -e "${C_RED}❌ Error: Failed to install required dependencies: ${missing_packages[*]}.${C_RESET}"
            exit 1
        }
    fi
}

ensure_visibleTech_dirs() {
    mkdir -p "$DB_DIR" "$SSL_CERT_DIR" "$BANDWIDTH_DIR" /etc/ssh/sshd_config.d
    touch "$DB_FILE"
}

ensure_visibleTech_system_group() {
    getent group "$FF_USERS_GROUP" >/dev/null 2>&1 || groupadd "$FF_USERS_GROUP" >/dev/null 2>&1 || true
}

db_has_user() {
    [[ -f "$DB_FILE" ]] || return 1
    awk -F: -v target="$1" '$1 == target { found=1; exit } END { exit(found ? 0 : 1) }' "$DB_FILE"
}

is_visibleTech_orphan_user() {
    local username="$1"
    local passwd_line system_user _ uid _ home shell

    passwd_line=$(getent passwd "$username" 2>/dev/null) || return 1
    IFS=: read -r system_user _ uid _ _ home shell <<< "$passwd_line"
    [[ "$uid" =~ ^[0-9]+$ ]] || return 1
    db_has_user "$username" && return 1

    if id -nG "$username" 2>/dev/null | tr ' ' '\n' | grep -Fxq "$FF_USERS_GROUP"; then
        return 0
    fi

    (( uid >= 1000 )) || return 1
    [[ "$home" == "/home/$username" || "$home" == /home/* ]] || return 1

    case "$shell" in
        /usr/sbin/nologin|/usr/bin/false|/bin/false) return 0 ;;
    esac

    return 1
}

get_visibleTech_orphan_users() {
    local username
    while IFS=: read -r username _rest; do
        [[ -n "$username" ]] || continue
        if is_visibleTech_orphan_user "$username"; then
            echo "$username"
        fi
    done < /etc/passwd
}

get_visibleTech_known_users() {
    local username
    local -A seen_users=()

    if [[ -f "$DB_FILE" ]]; then
        while IFS=: read -r username _rest; do
            [[ -n "$username" && "$username" != \#* ]] || continue
            seen_users["$username"]=1
        done < "$DB_FILE"
    fi

    while IFS= read -r username; do
        [[ -n "$username" ]] && seen_users["$username"]=1
    done < <(get_visibleTech_orphan_users)

    (( ${#seen_users[@]} > 0 )) || return 0
    printf "%s\n" "${!seen_users[@]}" | sort
}

delete_visibleTech_user_accounts() {
    local -a users_to_delete=("$@")
    local username

    [[ ${#users_to_delete[@]} -gt 0 ]] || return 0

    for username in "${users_to_delete[@]}"; do
        [[ -n "$username" ]] || continue
        killall -u "$username" -9 &>/dev/null
        pkill -9 -u "$username" &>/dev/null
        sleep 0.5
        if id "$username" &>/dev/null; then
            if userdel -rf "$username" &>/dev/null; then
                echo -e " ✅ System user '${C_YELLOW}$username${C_RESET}' deleted."
            else
                # Retry after harder kill
                pkill -9 -u "$username" &>/dev/null
                sleep 1
                if userdel -rf "$username" &>/dev/null; then
                    echo -e " ✅ System user '${C_YELLOW}$username${C_RESET}' deleted (retry)."
                else
                    echo -e " ❌ Failed to delete system user '${C_YELLOW}$username${C_RESET}'."
                fi
            fi
        else
            echo -e " ℹ️ System user '${C_YELLOW}$username${C_RESET}' was already missing. Removing manager data only."
        fi
        rm -f "$BANDWIDTH_DIR/${username}.usage"
        rm -f "$BANDWIDTH_DIR/${username}.daily_usage"
        rm -f "$BANDWIDTH_DIR/${username}.conn_locked"
        rm -f "$BANDWIDTH_DIR/${username}.daily_locked"
        exact_del "$username"
        rm -rf "$BANDWIDTH_DIR/pidtrack/${username}"
        rm -f "$ADMIN_MSG_DIR/${username}.txt" "/etc/visibleTech/banners/${username}.txt" 2>/dev/null
    done

    if [[ -f "$DB_FILE" ]]; then
        local db_tmp
        db_tmp=$(mktemp)
        awk -F: 'NR==FNR { drop[$1]=1; next } !($1 in drop)' <(printf "%s\n" "${users_to_delete[@]}") "$DB_FILE" > "$db_tmp" && mv "$db_tmp" "$DB_FILE"
        rm -f "$db_tmp" 2>/dev/null
    fi

    invalidate_banner_cache
    refresh_dynamic_banner_routing_if_enabled
}

require_interactive_terminal() {
    if [[ ! -t 0 || ! -t 1 ]]; then
        echo -e "${C_RED}❌ Error: The visibleTech menu must be run from an interactive terminal.${C_RESET}"
        exit 1
    fi
}

initial_setup() {
    echo -e "${C_BLUE}⚙️ Initializing visibleTech Manager setup...${C_RESET}"
    check_environment
    
    ensure_visibleTech_dirs
    ensure_visibleTech_system_group
    
    echo -e "${C_BLUE}🔹 Configuring user limiter service...${C_RESET}"
    setup_limiter_service
    
    echo -e "${C_BLUE}🔹 Configuring bandwidth monitoring service...${C_RESET}"
    setup_bandwidth_service
    
    echo -e "${C_BLUE}🔹 Installing trial account cleanup script...${C_RESET}"
    setup_trial_cleanup_script
    
    echo -e "${C_BLUE}🔹 Cleaning legacy dynamic SSH banner hooks...${C_RESET}"
    disable_dynamic_ssh_banner_system
    systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null || true
    
    if [ ! -f "$INSTALL_FLAG_FILE" ]; then
        touch "$INSTALL_FLAG_FILE"
    fi
    echo -e "${C_GREEN}✅ Setup finished.${C_RESET}"
}

_is_valid_ipv4() {
    local ip=$1
    if [[ $ip =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
        return 0
    else
        return 1
    fi
}

check_and_open_firewall_port() {
    local port="$1"
    local protocol="${2:-tcp}"
    local firewall_detected=false

    if command -v ufw &> /dev/null && ufw status | grep -q "Status: active"; then
        firewall_detected=true
        if ! ufw status | grep -qw "$port/$protocol"; then
            echo -e "${C_YELLOW}🔥 UFW firewall is active and port ${port}/${protocol} is closed.${C_RESET}"
            read -p "👉 Do you want to open this port now? (y/n): " confirm
            if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
                ufw allow "$port/$protocol"
                echo -e "${C_GREEN}✅ Port ${port}/${protocol} has been opened in UFW.${C_RESET}"
            else
                echo -e "${C_RED}❌ Warning: Port ${port}/${protocol} was not opened. The service may not work correctly.${C_RESET}"
                return 1
            fi
        else
             echo -e "${C_GREEN}✅ Port ${port}/${protocol} is already open in UFW.${C_RESET}"
        fi
    fi

    if command -v firewall-cmd &> /dev/null && systemctl is-active --quiet firewalld; then
        firewall_detected=true
        if ! firewall-cmd --list-ports --permanent | grep -qw "$port/$protocol"; then
            echo -e "${C_YELLOW}🔥 firewalld is active and port ${port}/${protocol} is not open.${C_RESET}"
            read -p "👉 Do you want to open this port now? (y/n): " confirm
            if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
                firewall-cmd --add-port="$port/$protocol" --permanent
                firewall-cmd --reload
                echo -e "${C_GREEN}✅ Port ${port}/${protocol} has been opened in firewalld.${C_RESET}"
            else
                echo -e "${C_RED}❌ Warning: Port ${port}/${protocol} was not opened. The service may not work correctly.${C_RESET}"
                return 1
            fi
        else
            echo -e "${C_GREEN}✅ Port ${port}/${protocol} is already open in firewalld.${C_RESET}"
        fi
    fi

    if ! $firewall_detected; then
        echo -e "${C_BLUE}ℹ️ No active firewall (UFW or firewalld) detected. Assuming ports are open.${C_RESET}"
    fi
    return 0
}

check_and_open_firewall_port_range() {
    local port_range="$1"
    local protocol="${2:-tcp}"
    local firewall_detected=false

    if command -v ufw &> /dev/null && ufw status | grep -q "Status: active"; then
        firewall_detected=true
        if ! ufw status | grep -Fq "$port_range/$protocol"; then
            echo -e "${C_YELLOW}🔥 UFW firewall is active and range ${port_range}/${protocol} is closed.${C_RESET}"
            read -p "👉 Do you want to open this port range now? (y/n): " confirm
            if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
                ufw allow "$port_range/$protocol"
                echo -e "${C_GREEN}✅ Range ${port_range}/${protocol} has been opened in UFW.${C_RESET}"
            else
                echo -e "${C_RED}❌ Warning: Range ${port_range}/${protocol} was not opened. The service may not work correctly.${C_RESET}"
                return 1
            fi
        else
            echo -e "${C_GREEN}✅ Range ${port_range}/${protocol} is already open in UFW.${C_RESET}"
        fi
    fi

    if command -v firewall-cmd &> /dev/null && systemctl is-active --quiet firewalld; then
        firewall_detected=true
        if ! firewall-cmd --quiet --query-port="$port_range/$protocol"; then
            echo -e "${C_YELLOW}🔥 firewalld is active and range ${port_range}/${protocol} is not open.${C_RESET}"
            read -p "👉 Do you want to open this port range now? (y/n): " confirm
            if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
                firewall-cmd --add-port="$port_range/$protocol" --permanent
                firewall-cmd --reload
                echo -e "${C_GREEN}✅ Range ${port_range}/${protocol} has been opened in firewalld.${C_RESET}"
            else
                echo -e "${C_RED}❌ Warning: Range ${port_range}/${protocol} was not opened. The service may not work correctly.${C_RESET}"
                return 1
            fi
        else
            echo -e "${C_GREEN}✅ Range ${port_range}/${protocol} is already open in firewalld.${C_RESET}"
        fi
    fi

    if ! $firewall_detected; then
        echo -e "${C_BLUE}ℹ️ No active firewall (UFW or firewalld) detected. Assuming range ${port_range}/${protocol} is open.${C_RESET}"
    fi
    return 0
}

check_and_free_ports() {
    local ports_to_check=("$@")
    for port in "${ports_to_check[@]}"; do
        echo -e "\n${C_BLUE}🔎 Checking if port $port is available...${C_RESET}"
        local conflicting_process_info
        conflicting_process_info=$(
            ss -H -lntp "( sport = :$port )" 2>/dev/null
            ss -H -lunp "( sport = :$port )" 2>/dev/null
        )
        
        if [[ -n "$conflicting_process_info" ]]; then
            local conflicting_pid
            conflicting_pid=$(echo "$conflicting_process_info" | grep -oP 'pid=\K[0-9]+' | head -n 1)
            local conflicting_name
            conflicting_name=$(echo "$conflicting_process_info" | grep -oP 'users:\(\("(\K[^"]+)' | head -n 1)
            
            echo -e "${C_YELLOW}⚠️ Warning: Port $port is in use by process '${conflicting_name:-unknown}' (PID: ${conflicting_pid:-N/A}).${C_RESET}"
            read -p "👉 Do you want to attempt to stop this process? (y/n): " kill_confirm
            if [[ "$kill_confirm" == "y" || "$kill_confirm" == "Y" ]]; then
                if [[ -z "$conflicting_pid" ]]; then
                    echo -e "${C_RED}❌ Could not determine which PID owns port $port. Please free it manually.${C_RESET}"
                    return 1
                fi
                echo -e "${C_GREEN}🛑 Stopping process PID $conflicting_pid...${C_RESET}"
                systemctl stop "$(ps -p "$conflicting_pid" -o comm=)" &>/dev/null || kill -9 "$conflicting_pid"
                sleep 2
                
                if ss -H -lntp "( sport = :$port )" 2>/dev/null | grep -q . || ss -H -lunp "( sport = :$port )" 2>/dev/null | grep -q .; then
                     echo -e "${C_RED}❌ Failed to free port $port. Please handle it manually. Aborting.${C_RESET}"
                     return 1
                else
                     echo -e "${C_GREEN}✅ Port $port has been successfully freed.${C_RESET}"
                fi
            else
                echo -e "${C_RED}❌ Cannot proceed without freeing port $port. Aborting.${C_RESET}"
                return 1
            fi
        else
            echo -e "${C_GREEN}✅ Port $port is free to use.${C_RESET}"
        fi
    done
    return 0
}

setup_limiter_service() {
    # Combined limiter + bandwidth monitoring
    cat > "$LIMITER_SCRIPT" << 'EOF'
#!/bin/bash
# visibleTech limiter version 2026-12-02.1
export TZ="EAT-3"   # East Africa Time (UTC+3)
DB_FILE="/etc/visibleTech/users.db"
BW_DIR="/etc/visibleTech/bandwidth"
PID_DIR="$BW_DIR/pidtrack"
BANNER_DIR="/etc/visibleTech/banners"
SCAN_INTERVAL=10
CONN_LOCK_DURATION=60
EXACT_FILE="/etc/visibleTech/expiry_exact.db"   # user:epoch:date  (exact expiry moment, EAT based)

mkdir -p "$BW_DIR" "$PID_DIR"
shopt -s nullglob

write_banner_if_changed() {
    local user="$1"
    local content="$2"
    local banner_file="$BANNER_DIR/${user}.txt"
    local tmp_file="${banner_file}.tmp"

    printf "%s" "$content" > "$tmp_file"
    if ! cmp -s "$tmp_file" "$banner_file" 2>/dev/null; then
        mv "$tmp_file" "$banner_file"
    else
        rm -f "$tmp_file"
    fi
}

# ---- Dynamic banner design (centered + coloured). Static pieces are built once. ----
# Only HTML that Android's Html.fromHtml understands is used: hex <font color>, <b>, <big>, <br>,
# and <div style="text-align:center;"> for real centering (plain <center> is ignored by the app).
BN_OPEN='<center><div align="center" style="text-align:center;">'
BN_CLOSE='</div></center>'
# 12-colour gradient palette; bn_grad colours each glyph in turn (glyphs are passed as separate
# arguments, "_" = space, so it works even when the locale is not UTF-8)
# ---- ONLY THREE COLOURS (gold, teal, violet) - no rainbow. Change them here if you want. ----
BN_C1='#ffd23f'; BN_C2='#2ee6d6'; BN_C3='#a56bff'
BN_PAL=("$BN_C1" "$BN_C2" "$BN_C3")
# Every separator line in the banner is exactly the same length: 8 x "▬▬" = 16 identical glyphs.
BN_LINE=''
for ((_i=0; _i<8; _i++)); do BN_LINE+="<font color=\"${BN_PAL[$(( _i % 3 ))]}\">▬▬</font>"; done
BN_LINE_DIM=''
for ((_i=0; _i<8; _i++)); do BN_LINE_DIM+='<font color="#4a4a68">▬▬</font>'; done
BN_RAINBOW="$BN_LINE"; BN_BAR="$BN_LINE"; BN_BARR="$BN_LINE"; BN_ORN="$BN_LINE_DIM"
bn_grad() {
    local i=${BN_G_OFF:-0} ch
    BN_G_OUT=''
    for ch in "$@"; do
        if [[ "$ch" == "_" ]]; then BN_G_OUT+=' '; else
            BN_G_OUT+="<font color=\"${BN_PAL[$(( i % ${#BN_PAL[@]} ))]}\"><b>$ch</b></font>"; i=$((i+1))
        fi
    done
}
BN_SPARK='<font color="#ffd23f">✦</font> <font color="#a56bff">❖</font> <font color="#2ee6d6">✧</font>'
BN_SPARK_R='<font color="#2ee6d6">✧</font> <font color="#a56bff">❖</font> <font color="#ffd23f">✦</font>'
BN_G_OFF=0; bn_grad 𝕍 𝕀 𝕊 𝕀 𝔹 𝕃 𝔼 _ 𝕋 𝔼 ℂ ℍ; BN_TITLE="$BN_G_OUT"
BN_G_OFF=3; bn_grad 𝕍 ℙ 𝕊 _ ℂ 𝕃 𝕀 𝔼 ℕ 𝕋 𝕊 _ 𝕄 𝔸 ℕ 𝔸 𝔾 𝔼 ℝ; BN_SUB="$BN_G_OUT"
BN_G_OFF=7; bn_grad 𝐓 𝐇 𝐄 _ 𝐆 𝐑 𝐄 𝐀 𝐓 _ 𝐏 𝐑 𝐎 𝐅 𝐅 𝐄 𝐒 𝐒 𝐎 𝐑 _ . 𝐈 𝐧 𝐜; BN_PROF="$BN_G_OUT"
BN_G_OFF=1; bn_grad 𝐓 𝐀 𝐀 𝐑 𝐈 𝐅 𝐀 _ 𝐙 𝐀 _ 𝐀 𝐂 𝐂 𝐎 𝐔 𝐍 𝐓; BN_TARIFF="$BN_G_OUT"
BN_G_OFF=0
BN_HEAD="$BN_BAR<br>"
BN_HEAD+="$BN_SPARK <big>$BN_TITLE</big> $BN_SPARK_R<br>"
BN_HEAD+="$BN_BARR<br>"
BN_HEAD+="<font color=\"#a56bff\">❮</font> $BN_SUB <font color=\"#2ee6d6\">⚙️ ❯</font><br>"
BN_HEAD+="<font color=\"#ffd23f\">✩</font> $BN_PROF <font color=\"#a56bff\">🦜 ✩</font><br>"
BN_HEAD+="$BN_RAINBOW<br>"
BN_HEAD+="<font color=\"#ffd23f\">✨</font> $BN_TARIFF <font color=\"#ffd23f\">✨</font><br>"
BN_HEAD+="$BN_BAR<br><br>"
BN_L_USER='<font color="#ffa94d"><b>👤 𝐉𝐈𝐍𝐀 𝐋𝐀 𝐀𝐂𝐂𝐎𝐔𝐍𝐓</b></font><br>'
BN_L_EXP='<font color="#7bed9f"><b>📅 𝐒𝐈𝐊𝐔 𝐘𝐀 𝐊𝐔𝐄𝐗𝐏𝐈𝐑𝐄</b></font><br>'
BN_L_TOTAL='<font color="#4de1ff"><b>📊 𝐌𝐀𝐓𝐔𝐌𝐈𝐙𝐈 𝐉𝐔𝐌𝐋𝐀</b></font><br>'
BN_L_DAILY='<font color="#a56bff"><b>📈 𝐌𝐀𝐓𝐔𝐌𝐈𝐙𝐈 𝐘𝐀 𝐒𝐈𝐊𝐔</b></font><br>'
BN_L_CONN='<font color="#ffd23f"><b>🖲️ 𝐅𝐀𝐈𝐋𝐈 𝐙𝐈𝐋𝐈𝐙𝐎 𝐂𝐎𝐍𝐍𝐄𝐂𝐓</b></font><br>'
BN_L_ADMIN='<font color="#ff6bd6"><b>📢 𝐀𝐃𝐌𝐈𝐍 𝐌𝐄𝐒𝐒𝐀𝐆𝐄</b></font><br>'

# bn_bar USED_BYTES QUOTA_BYTES WIDTH -> sets bn_bar_out (coloured ▰▱ bar + percent)
bn_bar() {
    local used=$1 quota=$2 w=${3:-14} pct filled col f="" e="" k
    if (( quota <= 0 )); then bn_bar_out=""; return; fi
    pct=$(( used * 100 / quota )); (( pct > 100 )) && pct=100
    filled=$(( (pct * w + 50) / 100 ))
    if (( pct >= 90 )); then col="#ff4d4d"; elif (( pct >= 65 )); then col="#ffa94d"; else col="#2ee6a6"; fi
    for (( k=0; k<filled; k++ )); do f+="▰"; done
    for (( k=filled; k<w; k++ )); do e+="▱"; done
    bn_bar_out="<font color=\"$col\">$f</font><font color=\"#5c5c7a\">$e</font> <font color=\"$col\"><b>${pct}%</b></font>"
}

# Excess sessions are killed immediately every scan cycle. No account locking.

while true; do
    if [[ ! -s "$DB_FILE" ]]; then
        sleep "$SCAN_INTERVAL"
        continue
    fi
    
    # Daily reset logic
    today=$(date -u -d "+3 hours" +%Y-%m-%d)   # the day changes at 00:00 EAT (UTC+3)
    if [[ ! -f "$BW_DIR/current_date" ]]; then
        echo "$today" > "$BW_DIR/current_date"
    fi
    saved_date=$(cat "$BW_DIR/current_date" 2>/dev/null || echo "$today")
    if [[ "$today" != "$saved_date" ]]; then
        # New day! Reset daily usage and unlock users locked due to daily limit
        rm -f "$BW_DIR/"*.daily_usage 2>/dev/null
        for locked_file in "$BW_DIR/"*.daily_locked; do
            [[ -f "$locked_file" ]] || continue
            locked_user=$(basename "$locked_file" .daily_locked)
            usermod -U "$locked_user" &>/dev/null
            rm -f "$locked_file"
        done
        echo "$today" > "$BW_DIR/current_date"
    fi

    # Connection limit auto-unlock: check marker files and unlock after CONN_LOCK_DURATION seconds
    for conn_lock_file in "$BW_DIR/"*.conn_locked; do
        [[ -f "$conn_lock_file" ]] || continue
        lock_ts=0
        read -r lock_ts < "$conn_lock_file" 2>/dev/null || lock_ts=0
        [[ "$lock_ts" =~ ^[0-9]+$ ]] || lock_ts=0
        printf -v now_ts '%(%s)T' -1
        if (( now_ts - lock_ts >= CONN_LOCK_DURATION )); then
            conn_locked_user=$(basename "$conn_lock_file" .conn_locked)
            usermod -U "$conn_locked_user" &>/dev/null
            rm -f "$conn_lock_file"
        fi
    done

    printf -v current_ts '%(%s)T' -1
    dynamic_banners_enabled=false

    # Reset associative arrays each cycle (unset first to avoid stale data)
    unset session_pids locked_users uid_to_user loginuid_pids
    declare -A session_pids=()
    declare -A locked_users=()
    declare -A uid_to_user=()
    declare -A loginuid_pids=()

    while IFS=: read -r username _ uid _rest; do
        [[ -n "$username" && "$uid" =~ ^[0-9]+$ ]] && uid_to_user["$uid"]="$username"
    done < /etc/passwd

    # Method 1: process owner from ps (primary source for connection counting)
    # sshd-session is the user-owned process on Ubuntu 24.04+ (OpenSSH 9.8+)
    # On Ubuntu 22, the per-session sshd is user-owned instead.
    # Either way, exactly 1 user-owned process exists per SSH session.
    while read -r ssh_pid ssh_owner; do
        [[ "$ssh_pid" =~ ^[0-9]+$ ]] || continue
        if [[ -n "$ssh_owner" && "$ssh_owner" != "root" && "$ssh_owner" != "sshd" ]]; then
            session_pids["$ssh_owner"]+="$ssh_pid "
        fi
    done < <(ps -C sshd,sshd-session -o pid=,user= 2>/dev/null)

    # Method 2: kernel loginuid (reliable even when sshd runs as root)
    for p in /proc/[0-9]*/loginuid; do
        [[ -f "$p" ]] || continue
        login_uid=""
        read -r login_uid < "$p" || login_uid=""
        [[ "$login_uid" =~ ^[0-9]+$ && "$login_uid" != "4294967295" ]] || continue

        session_user="${uid_to_user[$login_uid]}"
        [[ -n "$session_user" ]] || continue

        pid_dir=$(dirname "$p")
        pid_num=$(basename "$pid_dir")
        comm=""
        read -r comm < "$pid_dir/comm" || comm=""
        [[ "$comm" == "sshd" ]] || continue

        ppid_val=""
        while read -r key value; do
            if [[ "$key" == "PPid:" ]]; then
                ppid_val="${value:-}"
                break
            fi
        done < "$pid_dir/status"
        [[ "$ppid_val" == "1" ]] && continue

        loginuid_pids["$session_user"]+="$pid_num "
    done

    # Detect locked users via /etc/shadow (cheaper than passwd -Sa)
    if [[ -r /etc/shadow ]]; then
        while IFS=: read -r shadow_user shadow_hash _rest; do
            [[ -n "$shadow_user" && "${shadow_hash:0:1}" == "!" ]] && locked_users["$shadow_user"]=1
        done < /etc/shadow
    else
        while read -r passwd_user _ passwd_status _rest; do
            [[ "$passwd_status" == "L" ]] && locked_users["$passwd_user"]=1
        done < <(passwd -Sa 2>/dev/null)
    fi

    if [[ -f "/etc/visibleTech/banners_enabled" ]]; then
        mkdir -p "$BANNER_DIR"
        dynamic_banners_enabled=true
    fi

    declare -A EXACT_TS=() EXACT_DT=()

    if [[ -r "$EXACT_FILE" ]]; then

        while IFS=: read -r _eu _ee _ed; do

            [[ -n "$_eu" ]] && { EXACT_TS[$_eu]="$_ee"; EXACT_DT[$_eu]="$_ed"; }

        done < "$EXACT_FILE"

    fi

    while IFS=: read -r user pass expiry limit bandwidth_gb daily_bandwidth_gb _extra; do
        [[ -z "$user" || "$user" == \#* ]] && continue
        
        [[ ! "$daily_bandwidth_gb" =~ ^[0-9]+\.?[0-9]*$ ]] && daily_bandwidth_gb=0

        # CRITICAL: unset before declare to reset per-user (bash declare is function-scoped)
        unset unique_pids
        declare -A unique_pids=()

        # Use ONLY ps-based session_pids for connection counting.
        # loginuid_pids can double-count (root-owned sshd has user's loginuid on Ubuntu 24)
        for pid in ${session_pids[$user]}; do
            [[ "$pid" =~ ^[0-9]+$ ]] && unique_pids["$pid"]=1
        done

        online_count=${#unique_pids[@]}
        user_locked=false
        if [[ -n "${locked_users[$user]+x}" ]]; then
            user_locked=true
        fi

        expiry_ts=0
        if [[ "$expiry" != "Never" && -n "$expiry" && "$expiry" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
            if [[ -n "${EXACT_TS[$user]:-}" && "${EXACT_DT[$user]:-}" == "$expiry" ]]; then
                expiry_ts=${EXACT_TS[$user]}
            else
                expiry_ts=$(date -d "$expiry" +%s 2>/dev/null || echo 0)
            fi
            if [[ "$expiry_ts" =~ ^[0-9]+$ ]] && (( expiry_ts > 0 && expiry_ts < current_ts )); then
                if ! $user_locked; then
                    usermod -L "$user" &>/dev/null
                    killall -u "$user" -9 &>/dev/null
                    locked_users["$user"]=1
                fi
                continue
            fi
        fi

        [[ "$limit" =~ ^[0-9]+$ ]] || limit=1
        if (( online_count > limit )); then
            # Kill only the EXCESS sessions, keep the oldest ones alive
            sorted_pids=()
            for pid in "${!unique_pids[@]}"; do
                sorted_pids+=("$pid")
            done
            IFS=$'\n' sorted_pids=($(sort -n <<<"${sorted_pids[*]}")); unset IFS

            # keep the NEWEST sessions: after a DNS flap the old session is a dead zombie,
            # and killing the new reconnect would make the tunnel "disconnect itself"
            _kill_n=$(( ${#sorted_pids[@]} - limit ))
            for (( i=0; i<_kill_n; i++ )); do
                kill -9 "${sorted_pids[$i]}" &>/dev/null
            done

            # Remove killed PIDs from unique_pids so bandwidth tracking is correct
            for (( i=0; i<_kill_n; i++ )); do
                unset unique_pids["${sorted_pids[$i]}"]
            done
            online_count=${#unique_pids[@]}
        fi

        if $dynamic_banners_enabled; then
            days_left="N/A"
            exp_col="#2ee6a6"
            if [[ "$expiry" != "Never" && -n "$expiry" && "$expiry_ts" =~ ^[0-9]+$ && $expiry_ts -gt 0 ]]; then
                diff_secs=$((expiry_ts - current_ts))
                if (( diff_secs <= 0 )); then
                    days_left="EXPIRED"
                    exp_col="#ff4d4d"
                else
                    d_l=$(( diff_secs / 86400 ))
                    h_l=$(( (diff_secs % 86400) / 3600 ))
                    if (( d_l == 0 )); then
                        days_left="${h_l}h left"
                    else
                        days_left="${d_l}d ${h_l}h"
                    fi
                    if (( diff_secs < 259200 )); then exp_col="#ff4d4d"; elif (( diff_secs < 604800 )); then exp_col="#ffa94d"; fi
                fi
            fi
            exp_pretty="$expiry"
            if [[ "$expiry_ts" =~ ^[0-9]+$ ]] && (( expiry_ts > 0 )); then
                exp_pretty=$(date -u -d "@$(( expiry_ts + 10800 ))" "+%d %b %Y %H:%M EAT")
            fi
            exp_txt="$exp_pretty · $days_left"
            [[ "$days_left" == "N/A" ]] && exp_txt="${expiry:-Never}"
            [[ "$expiry" == "Never" || -z "$expiry" ]] && exp_txt="∞ Never"

            bw_bar=""; bw_line=""; bw_left=""
            daily_line=""; daily_left=""
            if [[ "$bandwidth_gb" != "0" && -n "$bandwidth_gb" ]]; then
                usagefile="$BW_DIR/${user}.usage"
                accum_disp=0
                if [[ -f "$usagefile" ]]; then
                    read -r accum_disp < "$usagefile"
                    [[ "$accum_disp" =~ ^[0-9]+$ ]] || accum_disp=0
                fi
                used_gb_int=$((accum_disp / 1073741824))
                used_gb_frac=$(( (accum_disp % 1073741824) * 100 / 1073741824 ))
                printf -v used_gb "%d.%02d" "$used_gb_int" "$used_gb_frac"
                quota_b=$(awk "BEGIN{printf \"%.0f\", ${bandwidth_gb:-0} * 1073741824}")
                remain_b=$(( quota_b - accum_disp ))
                (( remain_b < 0 )) && remain_b=0
                remain_gb_int=$((remain_b / 1073741824))
                remain_gb_frac=$(( (remain_b % 1073741824) * 100 / 1073741824 ))
                printf -v remain_gb "%d.%02d" "$remain_gb_int" "$remain_gb_frac"
                bw_info="${used_gb}/${bandwidth_gb} GB used | ${remain_gb} GB left"
                bw_line="${used_gb} / ${bandwidth_gb} GB"
                bw_left="${remain_gb} GB left"
                bn_bar "$accum_disp" "$quota_b" 14; bw_bar="$bn_bar_out"
            fi

            conn_col="#2ee6a6"
            conn_dots=""
            if [[ "$limit" =~ ^[0-9]+$ ]]; then
                (( limit > 0 && online_count >= limit )) && conn_col="#ff6b6b"
                if (( limit > 0 && limit <= 10 )); then
                    for (( bi=0; bi<limit; bi++ )); do
                        if (( bi < online_count )); then conn_dots+="<font color=\"$conn_col\">●</font>"
                        else conn_dots+="<font color=\"#5c5c7a\">○</font>"; fi
                    done
                    conn_dots+="  "
                fi
            fi

            banner_content="$BN_OPEN$BN_HEAD"
            banner_content+="$BN_L_USER<font color=\"#4de1ff\"><big><b>« $user »</b></big></font><br>$BN_ORN<br><br>"
            banner_content+="$BN_L_EXP<font color=\"$exp_col\"><b>$exp_txt</b></font><br>$BN_ORN<br><br>"

            if [[ "$bandwidth_gb" != "0" && -n "$bandwidth_gb" ]]; then
                banner_content+="$BN_L_TOTAL$bw_bar<br><font color=\"#ffffff\">$bw_line</font> <font color=\"#6b6b8d\">•</font> <font color=\"#7bed9f\">$bw_left</font><br>$BN_ORN<br><br>"
            fi

            if [[ "$daily_bandwidth_gb" != "0" ]]; then
                daily_usagefile="$BW_DIR/${user}.daily_usage"
                accum_disp=0
                if [[ -f "$daily_usagefile" ]]; then
                    read -r accum_disp < "$daily_usagefile"
                    [[ "$accum_disp" =~ ^[0-9]+$ ]] || accum_disp=0
                fi
                used_gb_int=$((accum_disp / 1073741824))
                used_gb_frac=$(( (accum_disp % 1073741824) * 100 / 1073741824 ))
                printf -v used_gb "%d.%02d" "$used_gb_int" "$used_gb_frac"
                quota_b=$(awk "BEGIN{printf \"%.0f\", ${daily_bandwidth_gb:-0} * 1073741824}")
                remain_b=$(( quota_b - accum_disp ))
                (( remain_b < 0 )) && remain_b=0
                remain_gb_int=$((remain_b / 1073741824))
                remain_gb_frac=$(( (remain_b % 1073741824) * 100 / 1073741824 ))
                printf -v remain_gb "%d.%02d" "$remain_gb_int" "$remain_gb_frac"
                daily_bw_info="${used_gb}/${daily_bandwidth_gb} GB used | ${remain_gb} GB left"
                daily_line="${used_gb} / ${daily_bandwidth_gb} GB"; daily_left="${remain_gb} GB left"
                bn_bar "$accum_disp" "$quota_b" 14
                banner_content+="$BN_L_DAILY$bn_bar_out<br><font color=\"#ffffff\">${used_gb} / ${daily_bandwidth_gb} GB</font> <font color=\"#6b6b8d\">•</font> <font color=\"#7bed9f\">${remain_gb} GB left</font><br>$BN_ORN<br><br>"
            fi

            banner_content+="$BN_L_CONN$conn_dots<font color=\"$conn_col\"><big><b>$online_count/$limit</b></big></font><br>"
            banner_content+="$BN_RAINBOW<br>"

            # Admin message: per-user message wins, otherwise the global message (if any)
            admin_msg=""
            if [[ -s "/etc/visibleTech/admin_messages/${user}.txt" ]]; then
                admin_msg=$(head -c 600 "/etc/visibleTech/admin_messages/${user}.txt" 2>/dev/null | tr -d '\r\n')
            elif [[ -s "/etc/visibleTech/admin_message_global.txt" ]]; then
                admin_msg=$(head -c 600 "/etc/visibleTech/admin_message_global.txt" 2>/dev/null | tr -d '\r\n')
            fi
            if [[ -n "$admin_msg" ]]; then
                admin_msg=$(printf '%s' "$admin_msg" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')
                banner_content+="<br>$BN_L_ADMIN"
                banner_content+="<span style=\"background-color:#ffd23f\"><font color=\"#1b1b2f\"><b>&nbsp;${admin_msg}&nbsp;</b></font></span><br>"
                banner_content+="$BN_RAINBOW<br>"
            fi
            banner_content+="<br>$BN_CLOSE"

            # Per-reseller dynamic banner format (set in the web panel): replaces the default design for
            # the accounts that belong to that reseller. Placeholders are filled with this user's live values.
            tpl_owner="${_extra#*:}"; tpl_owner="${tpl_owner%%:*}"
            if [[ -n "$tpl_owner" && "$tpl_owner" != "admin" && "$tpl_owner" =~ ^[A-Za-z0-9_.-]+$ && -s "/etc/visibleTech/banner_tpl/${tpl_owner}.html" ]]; then
                tpl_txt=$(< "/etc/visibleTech/banner_tpl/${tpl_owner}.html")
                tpl_txt=${tpl_txt//\{USER\}/"$user"}
                tpl_txt=${tpl_txt//\{EXPIRY\}/"$exp_txt"}
                tpl_txt=${tpl_txt//\{EXPIRY_DATE\}/"$exp_pretty"}
                tpl_txt=${tpl_txt//\{DAYS_LEFT\}/"$days_left"}
                tpl_txt=${tpl_txt//\{TOTAL\}/"$bw_line"}
                tpl_txt=${tpl_txt//\{TOTAL_LEFT\}/"$bw_left"}
                tpl_txt=${tpl_txt//\{DAILY\}/"$daily_line"}
                tpl_txt=${tpl_txt//\{DAILY_LEFT\}/"$daily_left"}
                tpl_txt=${tpl_txt//\{ONLINE\}/"$online_count"}
                tpl_txt=${tpl_txt//\{LIMIT\}/"$limit"}
                tpl_txt=${tpl_txt//\{ADMIN\}/"$admin_msg"}
                banner_content="$tpl_txt"
            fi

            write_banner_if_changed "$user" "$banner_content"
        fi
        [[ ( -z "$bandwidth_gb" || "$bandwidth_gb" == "0" ) && ( -z "$daily_bandwidth_gb" || "$daily_bandwidth_gb" == "0" ) ]] && continue

        usagefile="$BW_DIR/${user}.usage"
        accumulated=0
        if [[ -f "$usagefile" ]]; then
            read -r accumulated < "$usagefile"
            [[ "$accumulated" =~ ^[0-9]+$ ]] || accumulated=0
        fi

        if (( ${#unique_pids[@]} == 0 )); then
            rm -f "$PID_DIR/${user}__"*.last 2>/dev/null
            continue
        fi

        delta_total=0
        for pid in "${!unique_pids[@]}"; do
            io_file="/proc/$pid/io"
            cur=0
            if [[ -r "$io_file" ]]; then
                rchar=0
                wchar=0
                while read -r key value; do
                    case "$key" in
                        rchar:) rchar=${value:-0} ;;
                        wchar:) wchar=${value:-0} ;;
                    esac
                done < "$io_file"
                cur=$((rchar + wchar))
            fi

            pidfile="$PID_DIR/${user}__${pid}.last"
            if [[ -f "$pidfile" ]]; then
                read -r prev < "$pidfile"
                [[ "$prev" =~ ^[0-9]+$ ]] || prev=0
                if (( cur >= prev )); then
                    d=$((cur - prev))
                else
                    d=$cur
                fi
                delta_total=$((delta_total + d))
            fi
            printf "%s\n" "$cur" > "$pidfile"
        done

        for f in "$PID_DIR/${user}__"*.last; do
            [[ -f "$f" ]] || continue
            fpid=${f##*__}
            fpid=${fpid%.last}
            [[ -d "/proc/$fpid" ]] || rm -f "$f"
        done

        new_total=$((accumulated + delta_total))
        printf "%s\n" "$new_total" > "$usagefile"

        if awk "BEGIN{exit(!($bandwidth_gb > 0))}" 2>/dev/null; then
            quota_bytes=$(awk "BEGIN{printf \"%.0f\", $bandwidth_gb * 1073741824}")
            if [[ "$quota_bytes" =~ ^[0-9]+$ ]] && (( quota_bytes > 0 && new_total >= quota_bytes )); then
                if ! $user_locked; then
                    usermod -L "$user" &>/dev/null
                    locked_users["$user"]=1
                    user_locked=true
                fi
            fi
        fi
        
        daily_usagefile="$BW_DIR/${user}.daily_usage"
        daily_accumulated=0
        if [[ -f "$daily_usagefile" ]]; then
            read -r daily_accumulated < "$daily_usagefile"
            [[ "$daily_accumulated" =~ ^[0-9]+$ ]] || daily_accumulated=0
        fi
        new_daily_total=$((daily_accumulated + delta_total))
        printf "%s\n" "$new_daily_total" > "$daily_usagefile"
        
        if awk "BEGIN{exit(!($daily_bandwidth_gb > 0))}" 2>/dev/null; then
            d_quota_bytes=$(awk "BEGIN{printf \"%.0f\", $daily_bandwidth_gb * 1073741824}")
            if [[ "$d_quota_bytes" =~ ^[0-9]+$ ]] && (( d_quota_bytes > 0 && new_daily_total >= d_quota_bytes )); then
                if ! $user_locked; then
                    usermod -L "$user" &>/dev/null
                    locked_users["$user"]=1
                    user_locked=true
                    touch "$BW_DIR/${user}.daily_locked"
                fi
            fi
        fi
    done < "$DB_FILE"

    sleep "$SCAN_INTERVAL"
done
EOF
    chmod +x "$LIMITER_SCRIPT"
    # Strip DOS line endings in case menu.sh was uploaded from Windows
    sed -i 's/\r$//' "$LIMITER_SCRIPT" 2>/dev/null

    cat > "$LIMITER_SERVICE" << EOF
[Unit]
Description=visibleTech Active User Limiter
After=network.target

[Service]
Type=simple
ExecStart=$LIMITER_SCRIPT
Restart=always
RestartSec=10
Nice=10
IOSchedulingClass=best-effort
IOSchedulingPriority=7
MemoryHigh=48M
MemoryMax=64M

[Install]
WantedBy=multi-user.target
EOF
    sed -i 's/\r$//' "$LIMITER_SERVICE" 2>/dev/null

    pkill -f "visibleTech-limiter" 2>/dev/null

    if ! systemctl is-active --quiet visibleTech-limiter; then
        systemctl daemon-reload
        systemctl enable visibleTech-limiter &>/dev/null
        systemctl start visibleTech-limiter --no-block &>/dev/null
        
    else
        systemctl restart visibleTech-limiter --no-block &>/dev/null
        
    fi
}

sync_v2ray_manager_if_needed() {   # after a script update: refresh the built-in V2Ray manager (accounts / usage are not touched)
    v2ray_installed || return 0
    [[ "${FFV2_USE_REPO_MANAGER:-no}" == "yes" ]] && return 0
    local tmp; tmp=$(mktemp) || return 0
    ( V2_MANAGER="$tmp"; write_v2ray_manager ) >/dev/null 2>&1
    if [[ -s "$tmp" ]] && ! cmp -s "$tmp" "$V2_MANAGER"; then
        install -m 755 "$tmp" "$V2_MANAGER"
        # the background limiter keeps the old code in memory until it is restarted (its data lives on disk)
        if systemctl is-active --quiet "$V2_LIMITER_SERVICE"; then
            systemctl restart "$V2_LIMITER_SERVICE" >/dev/null 2>&1
        fi
    fi
    rm -f "$tmp"
}

sync_runtime_components_if_needed() {
    local limiter_marker="# visibleTech limiter version 2026-12-02.1"
    cleanup_legacy_bandwidth_runtime
    setup_trial_cleanup_script >/dev/null 2>&1
    sync_v2ray_manager_if_needed
    if [[ -f "$VT_TG_CRON" ]] && ! grep -q '^TG_SCHED_MODE=' "$VT_TG_CONF" 2>/dev/null && ! grep -q '^\*/2 ' "$VT_TG_CRON" 2>/dev/null; then _vt_tg_cron_on >/dev/null 2>&1; fi   # Telegram backup: old 30-minute timer -> 2 minutes (skipped once a custom backup time is saved)
    if mux_enabled && v2ray_installed && { [[ "$(v2 get decoy_port 2>/dev/null)" != "$MUX_DECOY_PORT" ]] \
        || ! grep -q 'acl from_cdn' "$MUX_CFG" 2>/dev/null \
        || ! grep -q 'acl is_v2custom' "$MUX_CFG" 2>/dev/null; }; then
        mux_apply >/dev/null 2>&1      # route browsers to the fake website / let Imperva through on the plain port
    fi
    if [[ ! -f "$LIMITER_SCRIPT" ]] || ! grep -Fqx "$limiter_marker" "$LIMITER_SCRIPT" 2>/dev/null; then
        setup_limiter_service >/dev/null 2>&1
    fi
    if [[ -f "$BADVPN_SERVICE_FILE" ]]; then
        ensure_badvpn_service_is_quiet
    fi
    if [[ -f "/etc/visibleTech/banners_enabled" ]]; then
        update_ssh_banners_config
    elif [[ -f "$SSHD_FF_CONFIG" ]]; then
        disable_dynamic_ssh_banner_system
        systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null || true
    fi
}

setup_bandwidth_service() {
    mkdir -p "$BANDWIDTH_DIR"
    # Bandwidth monitoring is now integrated into the limiter service above.
    cleanup_legacy_bandwidth_runtime
}

cleanup_legacy_bandwidth_runtime() {
    local needs_reload=false

    systemctl stop visibleTech-bandwidth &>/dev/null || true
    systemctl disable visibleTech-bandwidth &>/dev/null || true
    pkill -f "visibleTech-bandwidth" &>/dev/null || true

    if [[ -e "$BANDWIDTH_SERVICE" || -e "$BANDWIDTH_SCRIPT" || -e "$LEGACY_BANDWIDTH_DIR" ]]; then
        rm -f "$BANDWIDTH_SERVICE" "$BANDWIDTH_SCRIPT" 2>/dev/null
        rm -rf "$LEGACY_BANDWIDTH_DIR" 2>/dev/null
        needs_reload=true
    fi

    if $needs_reload; then
        systemctl daemon-reload &>/dev/null || true
    fi
}

setup_trial_cleanup_script() {
    cat > "$TRIAL_CLEANUP_SCRIPT" << 'TREOF'
#!/bin/bash
export TZ="EAT-3"   # East Africa Time (UTC+3)
# visibleTech Trial Account Auto-Cleanup
# Usage: visibleTech-trial-cleanup.sh <username>
DB_FILE="/etc/visibleTech/users.db"
BW_DIR="/etc/visibleTech/bandwidth"

username="$1"
if [[ -z "$username" ]]; then exit 1; fi

db_line=$(grep "^${username}:" "$DB_FILE" 2>/dev/null | head -n 1)
if [[ -z "$db_line" ]]; then exit 0; fi

IFS=: read -r _ _ _ _ _ trial_marker _rest <<< "$db_line"
if [[ "$trial_marker" != "trial" ]]; then
    exit 0
fi

# Kill active sessions
killall -u "$username" -9 &>/dev/null
pkill -9 -u "$username" &>/dev/null
sleep 1

# Delete system user
userdel -rf "$username" &>/dev/null

# Remove from DB
sed -i "/^${username}:/d" "$DB_FILE"

# Remove bandwidth tracking
rm -f "$BW_DIR/${username}.usage"
rm -rf "$BW_DIR/pidtrack/${username}"
TREOF
    chmod +x "$TRIAL_CLEANUP_SCRIPT"
}

disable_dynamic_ssh_banner_system() {
    rm -f "/etc/visibleTech/banners_enabled" "$SSHD_FF_CONFIG" /usr/local/bin/visibleTech-login-info.sh 2>/dev/null
    rm -rf "/etc/visibleTech/banners" 2>/dev/null
    invalidate_banner_cache
}

disable_static_ssh_banner_in_sshd_config() {
    sed -i.bak -E "s|^[[:space:]]*Banner[[:space:]]+$SSH_BANNER_FILE[[:space:]]*$|# Banner $SSH_BANNER_FILE|" /etc/ssh/sshd_config 2>/dev/null
}

is_static_ssh_banner_enabled() {
    grep -q -E "^[[:space:]]*Banner[[:space:]]+$SSH_BANNER_FILE[[:space:]]*$" /etc/ssh/sshd_config 2>/dev/null && [ -f "$SSH_BANNER_FILE" ]
}

is_dynamic_ssh_banner_enabled() {
    [[ -f "/etc/visibleTech/banners_enabled" && -f "$SSHD_FF_CONFIG" ]]
}

get_ssh_banner_mode() {
    if is_dynamic_ssh_banner_enabled; then
        echo "dynamic"
    elif is_static_ssh_banner_enabled; then
        echo "static"
    else
        echo "disabled"
    fi
}

refresh_dynamic_banner_routing_if_enabled() {
    if is_dynamic_ssh_banner_enabled; then
        update_ssh_banners_config
    fi
}

update_ssh_banners_config() {
    local tmp_conf

    if [[ ! -f "/etc/visibleTech/banners_enabled" ]]; then
        if [[ -f "$SSHD_FF_CONFIG" ]]; then
            rm -f "$SSHD_FF_CONFIG" 2>/dev/null
            systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null
        fi
        return
    fi

    ensure_visibleTech_dirs
    tmp_conf="/tmp/ff_banners_new.conf"
    echo "# visibleTech - Dynamic per-user SSH banners" > "$tmp_conf"

    if [[ -f "$DB_FILE" ]]; then
        while IFS=: read -r u _rest; do
            [[ -z "$u" || "$u" == \#* ]] && continue
            echo "Match User $u" >> "$tmp_conf"
            echo "    Banner /etc/visibleTech/banners/${u}.txt" >> "$tmp_conf"
        done < "$DB_FILE"
    fi

    if ! cmp -s "$tmp_conf" "$SSHD_FF_CONFIG" 2>/dev/null; then
        mv "$tmp_conf" "$SSHD_FF_CONFIG"
        if ! grep -q "^Include /etc/ssh/sshd_config.d/" /etc/ssh/sshd_config 2>/dev/null; then
            echo "Include /etc/ssh/sshd_config.d/*.conf" >> /etc/ssh/sshd_config
        fi
        systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null
    else
        rm -f "$tmp_conf"
    fi
}

setup_ssh_login_info() {
    ensure_visibleTech_dirs || return 1
    if ! touch "/etc/visibleTech/banners_enabled"; then
        echo -e "${C_RED}❌ Failed to enable dynamic SSH banners.${C_RESET}"
        return 1
    fi
    disable_static_ssh_banner_in_sshd_config
    update_ssh_banners_config
    return 0
}


generate_dns_record() {
    echo -e "\n${C_BLUE}⚙️ Generating a random domain...${C_RESET}"
    if ! command -v jq &> /dev/null; then
        echo -e "${C_YELLOW}⚠️ jq not found, attempting to install...${C_RESET}"
        ff_pkg_install jq >/dev/null 2>&1 || {
            echo -e "${C_RED}❌ Failed to install jq. Cannot manage DNS records.${C_RESET}"
            return 1
        }
    fi
    local SERVER_IPV4
    SERVER_IPV4=$(curl -s -4 icanhazip.com)
    if ! _is_valid_ipv4 "$SERVER_IPV4"; then
        echo -e "\n${C_RED}❌ Error: Could not retrieve a valid public IPv4 address from icanhazip.com.${C_RESET}"
        echo -e "${C_YELLOW}ℹ️ Please check your server's network connection and DNS resolver settings.${C_RESET}"
        echo -e "   Output received: '$SERVER_IPV4'"
        return 1
    fi

    local SERVER_IPV6
    SERVER_IPV6=$(curl -s -6 icanhazip.com --max-time 5)

    local RANDOM_SUBDOMAIN="vps-$(tr -dc a-z0-9 < /dev/urandom | head -c 8)"
    local FULL_DOMAIN="$RANDOM_SUBDOMAIN.$DESEC_DOMAIN"
    local HAS_IPV6="false"

    local API_DATA
    API_DATA=$(printf '[{"subname": "%s", "type": "A", "ttl": 3600, "records": ["%s"]}]' "$RANDOM_SUBDOMAIN" "$SERVER_IPV4")

    if [[ -n "$SERVER_IPV6" ]]; then
        local aaaa_record
        aaaa_record=$(printf ',{"subname": "%s", "type": "AAAA", "ttl": 3600, "records": ["%s"]}' "$RANDOM_SUBDOMAIN" "$SERVER_IPV6")
        API_DATA="${API_DATA%?}${aaaa_record}]"
        HAS_IPV6="true"
    fi

    local CREATE_RESPONSE
    CREATE_RESPONSE=$(curl -s -w "%{http_code}" -X POST "https://desec.io/api/v1/domains/$DESEC_DOMAIN/rrsets/" \
        -H "Authorization: Token $DESEC_TOKEN" -H "Content-Type: application/json" \
        --data "$API_DATA")
    
    local HTTP_CODE=${CREATE_RESPONSE: -3}
    local RESPONSE_BODY=${CREATE_RESPONSE:0:${#CREATE_RESPONSE}-3}

    if [[ "$HTTP_CODE" -ne 201 ]]; then
        echo -e "${C_RED}❌ Failed to create DNS records. API returned HTTP $HTTP_CODE.${C_RESET}"
        if ! echo "$RESPONSE_BODY" | jq . > /dev/null 2>&1; then
            echo "Raw Response: $RESPONSE_BODY"
        else
            echo "Response: $RESPONSE_BODY" | jq
        fi
        return 1
    fi
    
    cat > "$DNS_INFO_FILE" <<-EOF
SUBDOMAIN="$RANDOM_SUBDOMAIN"
FULL_DOMAIN="$FULL_DOMAIN"
HAS_IPV6="$HAS_IPV6"
EOF
    echo -e "\n${C_GREEN}✅ Successfully created domain: ${C_YELLOW}$FULL_DOMAIN${C_RESET}"
}

delete_dns_record() {
    if [ ! -f "$DNS_INFO_FILE" ]; then
        echo -e "\n${C_YELLOW}ℹ️ No domain to delete.${C_RESET}"
        return
    fi
    echo -e "\n${C_BLUE}🗑️ Deleting DNS records...${C_RESET}"
    source "$DNS_INFO_FILE"
    if [[ -z "$SUBDOMAIN" ]]; then
        echo -e "${C_RED}❌ Could not read record details from config file. Skipping deletion.${C_RESET}"
        return
    fi

    curl -s -X DELETE "https://desec.io/api/v1/domains/$DESEC_DOMAIN/rrsets/$SUBDOMAIN/A/" \
         -H "Authorization: Token $DESEC_TOKEN" > /dev/null

    if [[ "$HAS_IPV6" == "true" ]]; then
        curl -s -X DELETE "https://desec.io/api/v1/domains/$DESEC_DOMAIN/rrsets/$SUBDOMAIN/AAAA/" \
             -H "Authorization: Token $DESEC_TOKEN" > /dev/null
    fi

    echo -e "\n${C_GREEN}✅ Deleted domain: ${C_YELLOW}$FULL_DOMAIN${C_RESET}"
    rm -f "$DNS_INFO_FILE"
}

dns_menu() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🌐 DNS Domain Management ---${C_RESET}"
    if [ -f "$DNS_INFO_FILE" ]; then
        source "$DNS_INFO_FILE"
        echo -e "\nℹ️ A domain already exists for this server:"
        echo -e "  - ${C_CYAN}Domain:${C_RESET} ${C_YELLOW}$FULL_DOMAIN${C_RESET}"
        echo
        read -p "👉 Do you want to DELETE this domain? (y/n): " choice
        if [[ "$choice" == "y" || "$choice" == "Y" ]]; then
            delete_dns_record
        else
            echo -e "\n${C_YELLOW}❌ Action cancelled.${C_RESET}"
        fi
    else
        echo -e "\nℹ️ No domain has been generated for this server yet."
        echo
        read -p "👉 Do you want to generate a new random domain now? (y/n): " choice
        if [[ "$choice" == "y" || "$choice" == "Y" ]]; then
            generate_dns_record
        else
            echo -e "\n${C_YELLOW}❌ Action cancelled.${C_RESET}"
        fi
    fi
}

_select_user_interface() {
    local title="$1"
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}${title}${C_RESET}\n"
    if [[ ! -s $DB_FILE ]]; then
        echo -e "${C_YELLOW}ℹ️ No users found in the database.${C_RESET}"
        SELECTED_USER="NO_USERS"; return
    fi
    
    mapfile -t all_users < <(cut -d: -f1 "$DB_FILE" | sort)
    local -A all_user_lookup=()
    local username
    for username in "${all_users[@]}"; do
        all_user_lookup["$username"]=1
    done
    
    if [ ${#all_users[@]} -ge 15 ]; then
        read -p "👉 Enter a search term (or press Enter to list all): " search_term
        if [[ -n "$search_term" ]]; then
            mapfile -t users < <(printf "%s\n" "${all_users[@]}" | grep -i "$search_term")
        else
            users=("${all_users[@]}")
        fi
    else
        users=("${all_users[@]}")
    fi

    if [ ${#users[@]} -eq 0 ]; then
        echo -e "\n${C_YELLOW}ℹ️ No users found matching your criteria.${C_RESET}"
        SELECTED_USER="NO_USERS"; return
    fi
    echo -e "\nPlease select a user:\n"
    for i in "${!users[@]}"; do
        printf "  ${C_GREEN}[%2d]${C_RESET} %s\n" "$((i+1))" "${users[$i]}"
    done
    echo -e "\n  ${C_RED} [ 0]${C_RESET} ↩️ Cancel"
    echo -e "${C_CYAN}💡 Tip: you can also type the exact username directly.${C_RESET}"
    echo
    local choice
    while true; do
        if ! read -r -p "👉 Enter the number or exact username: " choice; then
            echo
            SELECTED_USER=""
            return
        fi
        if [[ "$choice" =~ ^[0-9]+$ ]] && [ "$choice" -ge 0 ] && [ "$choice" -le "${#users[@]}" ]; then
            if [ "$choice" -eq 0 ]; then
                SELECTED_USER=""; return
            else
                SELECTED_USER="${users[$((choice-1))]}"; return
            fi
        elif [[ -n "${all_user_lookup[$choice]+x}" ]]; then
            SELECTED_USER="$choice"; return
        else
            echo -e "${C_RED}❌ Invalid selection. Please try again.${C_RESET}"
        fi
    done
}

_select_multi_user_interface() {
    local title="$1"
    local include_orphan_users="${2:-false}"
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}${title}${C_RESET}\n"
    SELECTED_USERS=()
    local -a all_users=()
    local -a orphan_users=()
    local -A all_user_lookup=()
    local -A orphan_user_lookup=()
    local username

    if [[ -s $DB_FILE ]]; then
        mapfile -t all_users < <(cut -d: -f1 "$DB_FILE" | sort)
    fi

    if [[ "$include_orphan_users" == "true" ]]; then
        mapfile -t orphan_users < <(get_visibleTech_orphan_users)
        for username in "${orphan_users[@]}"; do
            orphan_user_lookup["$username"]=1
            if ! printf "%s\n" "${all_users[@]}" | grep -Fxq "$username"; then
                all_users+=("$username")
            fi
        done
        if [[ ${#all_users[@]} -gt 0 ]]; then
            mapfile -t all_users < <(printf "%s\n" "${all_users[@]}" | sort)
        fi
    fi

    if [[ ${#all_users[@]} -eq 0 ]]; then
        echo -e "${C_YELLOW}ℹ️ No users found in the manager database.${C_RESET}"
        if [[ "$include_orphan_users" == "true" ]]; then
            echo -e "${C_DIM}No orphan visibleTech system users were found either.${C_RESET}"
        fi
        SELECTED_USERS=("NO_USERS"); return
    fi

    for username in "${all_users[@]}"; do
        all_user_lookup["$username"]=1
    done
    
    if [ ${#all_users[@]} -ge 15 ]; then
        read -p "👉 Enter a search term (or press Enter to list all): " search_term
        if [[ -n "$search_term" ]]; then
            mapfile -t users < <(printf "%s\n" "${all_users[@]}" | grep -i "$search_term")
        else
            users=("${all_users[@]}")
        fi
    else
        users=("${all_users[@]}")
    fi

    if [ ${#users[@]} -eq 0 ]; then
        echo -e "\n${C_YELLOW}ℹ️ No users found matching your criteria.${C_RESET}"
        SELECTED_USERS=("NO_USERS"); return
    fi
    echo -e "\nPlease select users:\n"
    for i in "${!users[@]}"; do
        local display_user="${users[$i]}"
        if [[ "$include_orphan_users" == "true" && -n "${orphan_user_lookup[${users[$i]}]+x}" ]]; then
            display_user="${display_user} ${C_DIM}(system-only)${C_RESET}"
        fi
        printf "  ${C_GREEN}[%2d]${C_RESET} %s\n" "$((i+1))" "$display_user"
    done
    echo -e "\n  ${C_GREEN}[all]${C_RESET} Select ALL listed users"
    echo -e "  ${C_RED}  [0]${C_RESET} ↩️ Cancel and return to main menu"
    echo -e "\n${C_CYAN}💡 You can select multiple by number, range, or exact username.${C_RESET}"
    echo -e "${C_CYAN}   Examples: '1 3 5' or '1,3' or '1-4' or 'alice bob'${C_RESET}"
    if [[ "$include_orphan_users" == "true" ]]; then
        echo -e "${C_CYAN}   Users marked '(system-only)' are old accounts still on the VPS but missing from users.db${C_RESET}"
    fi
    echo
    local choice
    while true; do
        if ! read -r -p "👉 Enter user numbers or usernames: " choice; then
            echo
            SELECTED_USERS=()
            return
        fi
        choice=${choice//,/ } # Replace commas with spaces
        
        if [[ -z "$choice" ]]; then
            echo -e "${C_RED}❌ Invalid selection. Please try again.${C_RESET}"
            continue
        fi

        if [[ "$choice" == "0" ]]; then
            SELECTED_USERS=(); return
        fi
        
        if [[ "${choice,,}" == "all" ]]; then
            SELECTED_USERS=("${users[@]}")
            return
        fi
        
        local valid=true
        local selected_indices=()
        local selected_names=()
        for token in $choice; do
            if [[ "$token" =~ ^[0-9]+-[0-9]+$ ]]; then
                local start=${token%-*}
                local end=${token#*-}
                if [ "$start" -le "$end" ]; then
                    for (( idx=start; idx<=end; idx++ )); do
                        if [ "$idx" -ge 1 ] && [ "$idx" -le "${#users[@]}" ]; then
                            selected_indices+=($idx)
                        else
                            valid=false; break
                        fi
                    done
                else
                    valid=false; break
                fi
            elif [[ "$token" =~ ^[0-9]+$ ]]; then
                if [ "$token" -ge 1 ] && [ "$token" -le "${#users[@]}" ]; then
                    selected_indices+=($token)
                elif [[ -n "${all_user_lookup[$token]+x}" ]]; then
                    selected_names+=("$token")
                else
                    valid=false; break
                fi
            elif [[ -n "${all_user_lookup[$token]+x}" ]]; then
                selected_names+=("$token")
            else
                valid=false; break
            fi
        done
        
        if [[ "$valid" == true && ( ${#selected_indices[@]} -gt 0 || ${#selected_names[@]} -gt 0 ) ]]; then
            mapfile -t unique_indices < <(printf "%s\n" "${selected_indices[@]}" | sort -u -n)
            for idx in "${unique_indices[@]}"; do
                SELECTED_USERS+=("${users[$((idx-1))]}")
            done
            if (( ${#selected_names[@]} > 0 )); then
                mapfile -t unique_names < <(printf "%s\n" "${selected_names[@]}" | sort -u)
                for username in "${unique_names[@]}"; do
                    if [[ -n "$username" ]] && ! printf "%s\n" "${SELECTED_USERS[@]}" | grep -Fxq "$username"; then
                        SELECTED_USERS+=("$username")
                    fi
                done
            fi
            return
        else
            echo -e "${C_RED}❌ Invalid selection. Please check your numbers or usernames.${C_RESET}"
            SELECTED_USERS=()
            selected_indices=()
            selected_names=()
        fi
    done
}

# ---------------------------------------------------------------------------
# Expiry in East Africa Time (EAT = UTC+3, no daylight saving)
#   EXP_MODE=now : the account ends exactly N days from this moment (same clock time, EAT)
#   EXP_MODE=day : valid through the chosen date, ends at 00:00 EAT the next day
# The exact end moment is kept in $EXACT_FILE as  user:epoch:YYYY-MM-DD
# (the date is the one stored in users.db; if they differ the entry is ignored).
# ---------------------------------------------------------------------------
EAT_OFFSET=10800
EXACT_FILE="$DB_DIR/expiry_exact.db"
declare -A EXACT_TS=() EXACT_DT=()
eat_date_of() { date -u -d "@$(( $1 + EAT_OFFSET ))" +%Y-%m-%d; }
eat_fmt()     { date -u -d "@$(( $1 + EAT_OFFSET ))" "+%d %b %Y %H:%M EAT"; }
exact_load() {
    EXACT_TS=(); EXACT_DT=()
    local _u _e _d
    if [[ -r "$EXACT_FILE" ]]; then
        while IFS=: read -r _u _e _d; do
            [[ -n "$_u" ]] && { EXACT_TS[$_u]="$_e"; EXACT_DT[$_u]="$_d"; }
        done < "$EXACT_FILE"
    fi
}
exact_set() {   # user epoch date
    local tmp; tmp=$(mktemp)
    [[ -f "$EXACT_FILE" ]] && awk -F: -v u="$1" '$1!=u' "$EXACT_FILE" > "$tmp"
    echo "$1:$2:$3" >> "$tmp"
    mkdir -p "$DB_DIR"; cat "$tmp" > "$EXACT_FILE"; rm -f "$tmp"
    exact_load
}
exact_del() {   # user
    [[ -f "$EXACT_FILE" ]] || return 0
    local tmp; tmp=$(mktemp)
    awk -F: -v u="$1" '$1!=u' "$EXACT_FILE" > "$tmp"; cat "$tmp" > "$EXACT_FILE"; rm -f "$tmp"
    exact_load
}
ssh_expiry_ts() {   # user date-in-users.db -> epoch of the end moment (0 = never)
    local u=$1 d=$2
    if [[ -z "$d" || "$d" == "Never" ]]; then echo 0; return; fi
    if [[ -n "${EXACT_TS[$u]:-}" && "${EXACT_DT[$u]:-}" == "$d" ]]; then echo "${EXACT_TS[$u]}"; return; fi
    date -d "$d" +%s 2>/dev/null || echo 0
}
exact_load
ask_expiry_type() {   # sets EXP_MODE
    echo -e "\n  ${C_CYAN}Expiry type (East Africa Time):${C_RESET}"
    echo -e "   ${C_CYAN}[1]${C_RESET} From now     - ends exactly N days from this moment, at the same clock time"
    echo -e "   ${C_CYAN}[2]${C_RESET} Start of day - valid through the chosen day, ends at 00:00 EAT the next day"
    local _et; read -p "Choose [1]: " _et
    if [[ "$_et" == "2" ]]; then EXP_MODE=day; else EXP_MODE=now; fi
}
exp_resolve() {   # days -> EXP_TS EXP_DATE EXP_CHAGE   (uses EXP_MODE)
    local days=$1 now d
    now=$(date +%s)
    if [[ "${EXP_MODE:-now}" == "day" ]]; then
        d=$(date -u -d "@$(( now + EAT_OFFSET + days * 86400 ))" +%Y-%m-%d)
        EXP_TS=$(( $(date -u -d "$d 00:00:00" +%s) + 86400 - EAT_OFFSET ))
    else
        EXP_TS=$(( now + days * 86400 ))
    fi
    EXP_DATE=$(eat_date_of "$EXP_TS")
    EXP_CHAGE=$(date -u -d "@$(( EXP_TS - 1 ))" +%Y-%m-%d)
}
db_set_expiry() {   # user date : only field 3 of the user's line changes
    local tmp; tmp=$(mktemp)
    awk -F: -v OFS=: -v u="$1" -v d="$2" '$1==u{$3=d} {print}' "$DB_FILE" > "$tmp" && cat "$tmp" > "$DB_FILE"
    rm -f "$tmp"
}
exp_apply_user() {   # user previous_expiry_ts : apply EXP_TS/EXP_DATE/EXP_CHAGE to an existing account
    local u=$1 prev=${2:-0} now; now=$(date +%s)
    chage -E "$EXP_CHAGE" "$u"
    db_set_expiry "$u" "$EXP_DATE"
    exact_set "$u" "$EXP_TS" "$EXP_DATE"
    # an account that the limiter locked because it expired comes back when it gets a new future expiry
    if (( prev > 0 && prev < now && EXP_TS > now )); then usermod -U "$u" &>/dev/null; fi
}

get_user_status() {
    local username="$1"
    if ! id "$username" &>/dev/null; then echo -e "${C_RED}Not Found${C_RESET}"; return; fi
    local expiry_date=$(grep "^$username:" "$DB_FILE" | cut -d: -f3)
    if passwd -S "$username" 2>/dev/null | grep -q " L "; then echo -e "${C_YELLOW}🔒 Locked${C_RESET}"; return; fi
    local expiry_ts=$(ssh_expiry_ts "$username" "$expiry_date")
    local current_ts=$(date +%s)
    if (( expiry_ts > 0 && expiry_ts < current_ts )); then echo -e "${C_RED}🗓️ Expired${C_RESET}"; return; fi
    echo -e "${C_GREEN}🟢 Active${C_RESET}"
}

create_user() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- ✨ Create New SSH User ---${C_RESET}"
    read -p "👉 Enter username (or '0' to cancel): " username
    local adopt_existing=false
    if [[ "$username" == "0" ]]; then
        echo -e "\n${C_YELLOW}❌ User creation cancelled.${C_RESET}"
        return
    fi
    if [[ -z "$username" ]]; then
        echo -e "\n${C_RED}❌ Error: Username cannot be empty.${C_RESET}"
        return
    fi
    if db_has_user "$username"; then
        echo -e "\n${C_RED}❌ Error: User '$username' already exists in visibleTech.${C_RESET}"
        return
    fi
    if id "$username" &>/dev/null; then
        if is_visibleTech_orphan_user "$username"; then
            echo -e "\n${C_YELLOW}⚠️ User '$username' already exists on the system but is missing from users.db.${C_RESET}"
            echo -e "${C_DIM}This usually happens after uninstalling the script without deleting the SSH users.${C_RESET}"
            read -p "👉 Do you want to take control of this existing user and manage it with visibleTech? (y/n): " adopt_confirm
            if [[ "$adopt_confirm" == "y" || "$adopt_confirm" == "Y" ]]; then
                adopt_existing=true
            else
                echo -e "\n${C_YELLOW}❌ User creation cancelled.${C_RESET}"
                return
            fi
        else
            echo -e "\n${C_RED}❌ Error: System user '$username' already exists and does not look like a visibleTech SSH account.${C_RESET}"
            return
        fi
    fi
    local password=""
    while true; do
        read -p "🔑 Enter password (or press Enter for auto-generated): " password
        if [[ -z "$password" ]]; then
            password=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 8)
            echo -e "${C_GREEN}🔑 Auto-generated password: ${C_YELLOW}$password${C_RESET}"
            break
        else
            break
        fi
    done
    read -p "🗓️ Enter account duration (in days) [30]: " days
    days=${days:-30}
    if ! [[ "$days" =~ ^[0-9]+$ ]]; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    read -p "📶 Enter simultaneous connection limit [1]: " limit
    limit=${limit:-1}
    if ! [[ "$limit" =~ ^[0-9]+$ ]]; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    read -p "📦 Enter bandwidth limit in GB (0 = unlimited) [0]: " bandwidth_gb
    bandwidth_gb=${bandwidth_gb:-0}
    if ! [[ "$bandwidth_gb" =~ $BW_INPUT_RE ]]; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    bandwidth_gb=$(_bw_norm "$bandwidth_gb")
    read -p "📦 Enter DAILY bandwidth limit in GB (0 = unlimited) [0]: " daily_bandwidth_gb
    daily_bandwidth_gb=${daily_bandwidth_gb:-0}
    if ! [[ "$daily_bandwidth_gb" =~ $BW_INPUT_RE ]]; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    daily_bandwidth_gb=$(_bw_norm "$daily_bandwidth_gb")
    local expire_date
    ask_expiry_type; exp_resolve "$days"; expire_date=$EXP_DATE
    ensure_visibleTech_system_group
    if [[ "$adopt_existing" == "true" ]]; then
        usermod -s /usr/sbin/nologin "$username" &>/dev/null
    else
        useradd -m -s /usr/sbin/nologin "$username"
    fi
    usermod -aG "$FF_USERS_GROUP" "$username" 2>/dev/null
    echo "$username:$password" | chpasswd; chage -E "$EXP_CHAGE" "$username"
    echo "$username:$password:$expire_date:$limit:$bandwidth_gb:$daily_bandwidth_gb:trial" >> "$DB_FILE"
    exact_set "$username" "$EXP_TS" "$expire_date"
    
    local bw_display="Unlimited"
    if [[ "$bandwidth_gb" != "0" ]]; then bw_display="${bandwidth_gb} GB"; fi
    local daily_bw_display="Unlimited"
    if [[ "$daily_bandwidth_gb" != "0" ]]; then daily_bw_display="${daily_bandwidth_gb} GB/day"; fi
    
    clear; show_banner
    if [[ "$adopt_existing" == "true" ]]; then
        echo -e "${C_GREEN}✅ Existing system user '$username' has been imported into visibleTech!${C_RESET}\n"
    else
        echo -e "${C_GREEN}✅ User '$username' created successfully!${C_RESET}\n"
    fi
    echo -e "  - 👤 Username:          ${C_YELLOW}$username${C_RESET}"
    echo -e "  - 🔑 Password:          ${C_YELLOW}$password${C_RESET}"
    echo -e "  - 🗓️ Expires on:        ${C_YELLOW}$expire_date${C_RESET}"
    echo -e "  - 📶 Connection Limit:  ${C_YELLOW}$limit${C_RESET}"
    echo -e "  - 📦 Total Bandwidth:   ${C_YELLOW}$bw_display${C_RESET}"
    echo -e "  - 📦 Daily Bandwidth:   ${C_YELLOW}$daily_bw_display${C_RESET}"
    echo -e "    ${C_DIM}(Active monitoring service will enforce these limits)${C_RESET}"

    # Auto-ask for config generation
    echo
    read -p "👉 Do you want to generate a client connection config for this user? (y/n): " gen_conf
    if [[ "$gen_conf" == "y" || "$gen_conf" == "Y" ]]; then
        generate_client_config "$username" "$password"
    fi
    
    invalidate_banner_cache
    refresh_dynamic_banner_routing_if_enabled
}

delete_user() {
    _select_multi_user_interface "--- 🗑️ Delete visibleTech Users ---" "true"
    if [[ ${#SELECTED_USERS[@]} -eq 0 || "${SELECTED_USERS[0]}" == "NO_USERS" ]]; then return; fi
    
    echo -e "\n${C_RED}⚠️ You selected ${#SELECTED_USERS[@]} user(s) to delete: ${C_YELLOW}${SELECTED_USERS[*]}${C_RESET}"
    read -p "👉 Are you sure you want to PERMANENTLY delete them? (y/n): " confirm
    if [[ "$confirm" != "y" ]]; then echo -e "\n${C_YELLOW}❌ Deletion cancelled.${C_RESET}"; return; fi
    
    echo -e "\n${C_BLUE}🗑️ Deleting selected users...${C_RESET}"
    delete_visibleTech_user_accounts "${SELECTED_USERS[@]}"
}

edit_user() {
    _select_user_interface "--- ✏️ Edit a User ---"
    local username=$SELECTED_USER
    if [[ "$username" == "NO_USERS" ]] || [[ -z "$username" ]]; then return; fi
    while true; do
        exact_load
        clear; show_banner; echo -e "${C_BOLD}${C_PURPLE}--- Editing User: ${C_YELLOW}$username${C_PURPLE} ---${C_RESET}"
        
        # Show current user details
        local current_line; current_line=$(grep "^$username:" "$DB_FILE")
        local cur_pass cur_expiry cur_limit cur_bw cur_daily_bw
        IFS=: read -r _ cur_pass cur_expiry cur_limit cur_bw cur_daily_bw _ <<< "$current_line"
        [[ -z "$cur_bw" ]] && cur_bw="0"
        [[ ! "$cur_daily_bw" =~ ^[0-9]+\.?[0-9]*$ ]] && cur_daily_bw="0"
        local cur_exp_show="$cur_expiry" _cts
        _cts=$(ssh_expiry_ts "$username" "$cur_expiry"); (( _cts > 0 )) && cur_exp_show=$(eat_fmt "$_cts")
        
        local cur_bw_display="Unlimited"; [[ "$cur_bw" != "0" ]] && cur_bw_display="${cur_bw} GB"
        local cur_daily_bw_display="Unlimited"; [[ "$cur_daily_bw" != "0" ]] && cur_daily_bw_display="${cur_daily_bw} GB/day"
        
        # Show bandwidth usage
        local bw_used_display="N/A"
        if [[ -f "$BANDWIDTH_DIR/${username}.usage" ]]; then
            local used_bytes=0; read -r used_bytes < "$BANDWIDTH_DIR/${username}.usage" 2>/dev/null || used_bytes=0
            if [[ -n "$used_bytes" && "$used_bytes" != "0" ]]; then
                bw_used_display=$(awk "BEGIN {printf \"%.2f GB\", $used_bytes / 1073741824}")
            else
                bw_used_display="0.00 GB"
            fi
        fi
        
        local daily_bw_used_display="N/A"
        if [[ -f "$BANDWIDTH_DIR/${username}.daily_usage" ]]; then
            local d_used_bytes=0; read -r d_used_bytes < "$BANDWIDTH_DIR/${username}.daily_usage" 2>/dev/null || d_used_bytes=0
            if [[ -n "$d_used_bytes" && "$d_used_bytes" != "0" ]]; then
                daily_bw_used_display=$(awk "BEGIN {printf \"%.2f GB\", $d_used_bytes / 1073741824}")
            else
                daily_bw_used_display="0.00 GB"
            fi
        fi
        
        echo -e "\n  ${C_DIM}Current: Pass=${C_YELLOW}$cur_pass${C_RESET}${C_DIM} Exp=${C_YELLOW}$cur_exp_show${C_RESET}${C_DIM} Conn=${C_YELLOW}$cur_limit${C_RESET}${C_DIM} BW=${C_YELLOW}$cur_bw_display${C_RESET}${C_DIM} Used=${C_CYAN}$bw_used_display${C_RESET}${C_DIM} Daily BW=${C_YELLOW}$cur_daily_bw_display${C_RESET}${C_DIM} Daily Used=${C_CYAN}$daily_bw_used_display${C_RESET}"
        echo -e "\nSelect a detail to edit:\n"
        printf "  ${C_GREEN}[ 1]${C_RESET} %-35s\n" "🔑 Change Password"
        printf "  ${C_GREEN}[ 2]${C_RESET} %-35s\n" "🗓️ Change Expiration Date"
        printf "  ${C_GREEN}[ 3]${C_RESET} %-35s\n" "📶 Change Connection Limit"
        printf "  ${C_GREEN}[ 4]${C_RESET} %-35s\n" "📦 Change Total Bandwidth Limit"
        printf "  ${C_GREEN}[ 5]${C_RESET} %-35s\n" "📦 Change Daily Bandwidth Limit"
        printf "  ${C_GREEN}[ 6]${C_RESET} %-35s\n" "🔄 Reset Bandwidth Counters"
        printf "  ${C_GREEN}[ 7]${C_RESET} %-35s\n" "🧹 Delete All Expired Users (Clean)"
        echo -e "\n  ${C_RED}[ 0]${C_RESET} ✅ Finish Editing"
        echo
        if ! read -r -p "👉 Enter your choice: " edit_choice; then
            echo
            return
        fi
        case $edit_choice in
            1)
               local new_pass=""
               read -p "Enter new password (or press Enter for auto-generated): " new_pass
               if [[ -z "$new_pass" ]]; then
                   new_pass=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 8)
                   echo -e "${C_GREEN}🔑 Auto-generated: ${C_YELLOW}$new_pass${C_RESET}"
               fi
               echo "$username:$new_pass" | chpasswd
               sed -i "s/^$username:.*/$username:$new_pass:$cur_expiry:$cur_limit:$cur_bw:$cur_daily_bw/" "$DB_FILE"
               echo -e "\n${C_GREEN}✅ Password for '$username' changed to: ${C_YELLOW}$new_pass${C_RESET}"
               ;;
            2) read -p "Enter new duration (in days from today): " days
               if [[ "$days" =~ ^[0-9]+$ ]]; then
                   ask_expiry_type; exp_resolve "$days"
                   local _prev_ts; _prev_ts=$(ssh_expiry_ts "$username" "$cur_expiry")
                   exp_apply_user "$username" "$_prev_ts"
                   echo -e "\n${C_GREEN}Expiration for '$username' set to ${C_YELLOW}$(eat_fmt "$EXP_TS")${C_RESET}."
               else echo -e "\n${C_RED}Invalid number of days.${C_RESET}"; fi ;;
            3) read -p "Enter new simultaneous connection limit: " new_limit
               if [[ "$new_limit" =~ ^[0-9]+$ ]]; then
                   sed -i "s/^$username:.*/$username:$cur_pass:$cur_expiry:$new_limit:$cur_bw:$cur_daily_bw/" "$DB_FILE"
                   echo -e "\n${C_GREEN}✅ Connection limit for '$username' set to ${C_YELLOW}$new_limit${C_RESET}."
               else echo -e "\n${C_RED}❌ Invalid limit.${C_RESET}"; fi ;;
            4) read -p "Enter new TOTAL bandwidth limit in GB (0 = unlimited): " new_bw
               if [[ "$new_bw" =~ $BW_INPUT_RE ]]; then
                   new_bw=$(_bw_norm "$new_bw")
                   sed -i "s/^$username:.*/$username:$cur_pass:$cur_expiry:$cur_limit:$new_bw:$cur_daily_bw/" "$DB_FILE"
                   local bw_msg="Unlimited"; [[ "$new_bw" != "0" ]] && bw_msg="${new_bw} GB"
                   echo -e "\n${C_GREEN}✅ Total bandwidth limit for '$username' set to ${C_YELLOW}$bw_msg${C_RESET}."
                   # Unlock user if they were locked due to bandwidth
                   if [[ "$new_bw" == "0" ]] || [[ -f "$BANDWIDTH_DIR/${username}.usage" ]]; then
                       local used_bytes; used_bytes=$(cat "$BANDWIDTH_DIR/${username}.usage" 2>/dev/null || echo 0)
                       local new_quota_bytes; new_quota_bytes=$(awk "BEGIN {printf \"%.0f\", $new_bw * 1073741824}")
                       if [[ "$new_bw" == "0" ]] || [[ "$used_bytes" -lt "$new_quota_bytes" ]]; then
                           usermod -U "$username" &>/dev/null
                       fi
                   fi
               else echo -e "\n${C_RED}❌ Invalid bandwidth value.${C_RESET}"; fi ;;
            5) read -p "Enter new DAILY bandwidth limit in GB (0 = unlimited): " new_daily_bw
               if [[ "$new_daily_bw" =~ $BW_INPUT_RE ]]; then
                   new_daily_bw=$(_bw_norm "$new_daily_bw")
                   sed -i "s/^$username:.*/$username:$cur_pass:$cur_expiry:$cur_limit:$cur_bw:$new_daily_bw/" "$DB_FILE"
                   local daily_bw_msg="Unlimited"; [[ "$new_daily_bw" != "0" ]] && daily_bw_msg="${new_daily_bw} GB/day"
                   echo -e "\n${C_GREEN}✅ Daily bandwidth limit for '$username' set to ${C_YELLOW}$daily_bw_msg${C_RESET}."
                   # Unlock user if they were locked due to daily bandwidth
                   if [[ "$new_daily_bw" == "0" ]] || [[ -f "$BANDWIDTH_DIR/${username}.daily_usage" ]]; then
                       local d_used_bytes; d_used_bytes=$(cat "$BANDWIDTH_DIR/${username}.daily_usage" 2>/dev/null || echo 0)
                       local new_d_quota_bytes; new_d_quota_bytes=$(awk "BEGIN {printf \"%.0f\", $new_daily_bw * 1073741824}")
                       if [[ "$new_daily_bw" == "0" ]] || [[ "$d_used_bytes" -lt "$new_d_quota_bytes" ]]; then
                           usermod -U "$username" &>/dev/null
                           rm -f "$BANDWIDTH_DIR/${username}.daily_locked"
                       fi
                   fi
               else echo -e "\n${C_RED}❌ Invalid bandwidth value.${C_RESET}"; fi ;;
            6)
               echo "0" > "$BANDWIDTH_DIR/${username}.usage"
               echo "0" > "$BANDWIDTH_DIR/${username}.daily_usage"
               rm -f "$BANDWIDTH_DIR/${username}.daily_locked"
               # Unlock user if they were locked due to bandwidth
               usermod -U "$username" &>/dev/null
               echo -e "\n${C_GREEN}✅ All bandwidth counters for '$username' have been reset to 0.${C_RESET}"
               ;;
            7)
               cleanup_expired
               if ! grep -q "^${username}:" "$DB_FILE" 2>/dev/null; then
                   echo -e "\n${C_YELLOW}ℹ️ '$username' no longer exists. Leaving the editor.${C_RESET}"
                   return
               fi ;;
            0) return ;;
            *) echo -e "\n${C_RED}❌ Invalid option.${C_RESET}" ;;
        esac
        echo -e "\nPress ${C_YELLOW}[Enter]${C_RESET} to continue editing..." && read -r || return
    done
}

lock_user() {
    _select_multi_user_interface "--- 🔒 Lock Users (from DB) ---"
    if [[ ${#SELECTED_USERS[@]} -eq 0 || "${SELECTED_USERS[0]}" == "NO_USERS" ]]; then return; fi
    
    echo -e "\n${C_BLUE}🔒 Locking selected users...${C_RESET}"
    for u in "${SELECTED_USERS[@]}"; do
        if ! id "$u" &>/dev/null; then
             echo -e " ❌ User '${C_YELLOW}$u${C_RESET}' does not exist on this system."
             continue
        fi
        
        usermod -L "$u"
        if [ $? -eq 0 ]; then
            killall -u "$u" -9 &>/dev/null
            echo -e " ✅ ${C_YELLOW}$u${C_RESET} locked and active sessions killed."
        else
            echo -e " ❌ Failed to lock ${C_YELLOW}$u${C_RESET}."
        fi
    done
}

unlock_user() {
    _select_multi_user_interface "--- 🔓 Unlock Users (from DB) ---"
    if [[ ${#SELECTED_USERS[@]} -eq 0 || "${SELECTED_USERS[0]}" == "NO_USERS" ]]; then return; fi
    
    echo -e "\n${C_BLUE}🔓 Unlocking selected users...${C_RESET}"
    for u in "${SELECTED_USERS[@]}"; do
        if ! id "$u" &>/dev/null; then
             echo -e " ❌ User '${C_YELLOW}$u${C_RESET}' does not exist on this system."
             continue
        fi
        
        usermod -U "$u"
        if [ $? -eq 0 ]; then
            echo -e " ✅ ${C_YELLOW}$u${C_RESET} unlocked."
        else
            echo -e " ❌ Failed to unlock ${C_YELLOW}$u${C_RESET}."
        fi
    done
}

# ===== visibleTech shared helpers: gauge + human sizes =====
_vt_fmt_bytes() {   # bytes -> "1.25 GB" / "340.0 MB" / "12 KB"
    awk -v b="${1:-0}" 'BEGIN{ if (b>=1073741824) printf "%.2f GB", b/1073741824; else if (b>=1048576) printf "%.1f MB", b/1048576; else if (b>=1024) printf "%.0f KB", b/1024; else printf "%d B", b }'
}

# _vt_gauge USED QUOTA WIDTH -> prints a coloured usage gauge with percent (green < 65% < orange < 90% < red)
_vt_gauge() {
    local used=${1:-0} quota=${2:-0} w=${3:-20} pct filled col f="" e="" k
    (( quota > 0 )) || return 0
    pct=$(( used * 100 / quota )); (( pct > 100 )) && pct=100
    filled=$(( (pct * w + 50) / 100 ))
    if (( pct >= 90 )); then col="$C_RED"; elif (( pct >= 65 )); then col="$C_ORANGE"; else col="$C_GREEN"; fi
    for (( k=0; k<filled; k++ )); do f+="▰"; done
    for (( k=filled; k<w; k++ )); do e+="▱"; done
    printf '%s%s%s%s%s %s%s%3d%%%s' "$col" "$f" "$C_GRAY" "$e" "$C_RESET" "$col" "$C_BOLD" "$pct" "$C_RESET"
}

list_users() {
    clear; show_banner
    if [[ ! -s "$DB_FILE" ]]; then
        echo -e "\n${C_YELLOW}ℹ️ No users are currently being managed.${C_RESET}"
        return
    fi
    echo -e "${C_BOLD}${C_PURPLE}--- 📋 Managed Users ---${C_RESET}\n"

    local current_ts
    printf -v current_ts '%(%s)T' -1
    local -A system_user_lookup=()
    local -A locked_user_lookup=()

    while IFS=: read -r system_user _rest; do
        [[ -n "$system_user" ]] && system_user_lookup["$system_user"]=1
    done < /etc/passwd

    if [[ -r /etc/shadow ]]; then
        while IFS=: read -r shadow_user shadow_hash _rest; do
            [[ -n "$shadow_user" && "${shadow_hash:0:1}" == "!" ]] && locked_user_lookup["$shadow_user"]=1
        done < /etc/shadow
    else
        while read -r passwd_user _ passwd_status _rest; do
            [[ -z "$passwd_user" ]] && continue
            [[ "$passwd_status" == "L" ]] && locked_user_lookup["$passwd_user"]=1
        done < <(passwd -Sa 2>/dev/null)
    fi
    refresh_ssh_session_cache

    local total_users=0 active_users=0 problem_users=0 total_online=0 total_used_all=0
    local rule="${C_GRAY}│${C_RESET}"
    local BADGE_ADMIN=$'\033[1;38;5;16;48;5;46m' BADGE_RES=$'\033[1;38;5;16;48;5;208m' BADGE_GONE=$'\033[1;38;5;255;48;5;240m' BADGE_STORE=$'\033[1;38;5;16;48;5;51m'
    local total_res_accts=0 total_admin_accts=0 total_store_accts=0

    # reseller accounts known to the panel (used for the creator badge)
    local -A reseller_lookup=()
    if [[ -r "$DB_DIR/resellers.db" ]]; then
        local _rl _rn
        while IFS= read -r _rl; do
            [[ -z "${_rl//[[:space:]]/}" || "${_rl:0:1}" == "#" ]] && continue
            _rn="${_rl%%:*}"; [[ -n "$_rn" ]] && reseller_lookup["$_rn"]=1
        done < "$DB_DIR/resellers.db"
    fi

    exact_load
    while IFS=: read -r user pass expiry limit bandwidth_gb daily_bandwidth_gb _acct_type owner _extra; do
        [[ -n "$user" ]] || continue
        (( total_users++ ))
        [[ -z "$owner" ]] && owner="admin"
        local creator_txt
        if [[ "$owner" == "admin" ]]; then
            creator_txt="${BADGE_ADMIN} 👑 ADMIN ${C_RESET}"
            (( total_admin_accts++ ))
        elif [[ "$owner" == "store-panel" ]]; then
            creator_txt="${BADGE_STORE} 🏪 STORE PANEL ${C_RESET}"
            (( total_store_accts++ ))
        elif [[ -n "${reseller_lookup[$owner]+x}" ]]; then
            creator_txt="${BADGE_RES} 🏷️ RESELLER ${C_RESET} ${C_BOLD}${C_ORANGE}${owner}${C_RESET}"
            (( total_res_accts++ ))
        else
            creator_txt="${BADGE_GONE} 🏷️ RESELLER ${C_RESET} ${C_BOLD}${C_GRAY}${owner}${C_RESET} ${C_DIM}(removed)${C_RESET}"
            (( total_res_accts++ ))
        fi
        local online_count="${SSH_SESSION_COUNTS[$user]:-0}"
        [[ "$online_count" =~ ^[0-9]+$ ]] || online_count=0
        (( total_online += online_count ))
        local plain_status="Active"
        local status="${C_GREEN}🟢 Active${C_RESET}"
        local quota_exceeded=false

        [[ "$bandwidth_gb" =~ ^[0-9]+\.?[0-9]*$ ]] || bandwidth_gb="0"
        [[ "$daily_bandwidth_gb" =~ ^[0-9]+\.?[0-9]*$ ]] || daily_bandwidth_gb="0"

        # ---- usage counters ----
        local used_bytes=0 d_used_bytes=0 quota_bytes=0 d_quota_bytes=0
        if [[ -f "$BANDWIDTH_DIR/${user}.usage" ]]; then
            read -r used_bytes < "$BANDWIDTH_DIR/${user}.usage" 2>/dev/null || true
            [[ "$used_bytes" =~ ^[0-9]+$ ]] || used_bytes=0
        fi
        if [[ -f "$BANDWIDTH_DIR/${user}.daily_usage" ]]; then
            read -r d_used_bytes < "$BANDWIDTH_DIR/${user}.daily_usage" 2>/dev/null || true
            [[ "$d_used_bytes" =~ ^[0-9]+$ ]] || d_used_bytes=0
        fi
        (( total_used_all += used_bytes ))
        if awk "BEGIN{exit !($bandwidth_gb > 0)}"; then
            quota_bytes=$(awk "BEGIN {printf \"%.0f\", $bandwidth_gb * 1073741824}")
            (( quota_bytes > 0 && used_bytes >= quota_bytes )) && quota_exceeded=true
        fi
        if awk "BEGIN{exit !($daily_bandwidth_gb > 0)}"; then
            d_quota_bytes=$(awk "BEGIN {printf \"%.0f\", $daily_bandwidth_gb * 1073741824}")
            (( d_quota_bytes > 0 && d_used_bytes >= d_quota_bytes )) && quota_exceeded=true
        fi

        # ---- status ----
        local days_txt="" days_col="$C_GREEN" exp_show=""
        if [[ -z "${system_user_lookup[$user]+x}" ]]; then
            plain_status="Not Found"
            status="${C_RED}❌ Not Found${C_RESET}"
        elif [[ -n "$expiry" && "$expiry" != "Never" ]]; then
            local expiry_ts
            expiry_ts=$(ssh_expiry_ts "$user" "$expiry")
            if [[ "$expiry_ts" =~ ^[0-9]+$ ]] && (( expiry_ts > 0 )); then
                exp_show=$(eat_fmt "$expiry_ts")
                if (( expiry_ts < current_ts )); then
                    plain_status="Expired"
                    status="${C_RED}🗓️ Expired${C_RESET}"
                    days_txt="expired"; days_col="$C_RED"
                else
                    local dl=$(( (expiry_ts - current_ts + 86399) / 86400 ))
                    days_txt="${dl} day(s) left"
                    if (( dl <= 3 )); then days_col="$C_RED"; elif (( dl <= 7 )); then days_col="$C_ORANGE"; fi
                fi
            fi
        else
            days_txt="never expires"
        fi

        if [[ "$plain_status" == "Active" && "$quota_exceeded" == true ]]; then
            if [[ -n "${locked_user_lookup[$user]+x}" ]]; then
                plain_status="BW Locked";      status="${C_RED}🔒 BW Locked${C_RESET}"
            else
                plain_status="Quota Exceeded"; status="${C_RED}📦 Quota Exceeded${C_RESET}"
            fi
        elif [[ "$plain_status" == "Active" && -n "${locked_user_lookup[$user]+x}" ]]; then
            plain_status="Locked"; status="${C_YELLOW}🔒 Locked${C_RESET}"
        fi
        if [[ "$plain_status" == "Active" ]]; then (( active_users++ )); else (( problem_users++ )); fi

        local name_col="$C_WHITE"
        case "$plain_status" in
            Active) name_col="$C_GREEN" ;;
            Locked) name_col="$C_YELLOW" ;;
            "Not Found") name_col="$C_GRAY" ;;
            *) name_col="$C_RED" ;;
        esac

        # ---- sessions dots ----
        local conn_col="$C_GREEN" conn_dots="" bi
        if [[ "$limit" =~ ^[0-9]+$ ]]; then
            (( limit > 0 && online_count >= limit )) && conn_col="$C_RED"
            if (( limit > 0 && limit <= 10 )); then
                for (( bi=0; bi<limit; bi++ )); do
                    if (( bi < online_count )); then conn_dots+="${conn_col}●${C_RESET}"
                    else conn_dots+="${C_GRAY}○${C_RESET}"; fi
                done
                conn_dots+="  "
            fi
        else
            limit="?"
        fi

        # ---- card ----
        echo -e "${C_GRAY}╭─${C_RESET} 👤 ${C_BOLD}${name_col}${user}${C_RESET}  ${status}"
        echo -e "${rule}  🧑‍💼 ${C_GRAY}Created by${C_RESET} ${creator_txt}"
        echo -e "${rule}  📅 ${C_GRAY}Expires ${C_RESET} ${C_YELLOW}${exp_show:-${expiry:-Never}}${C_RESET}  ${days_col}${days_txt:+(${days_txt})}${C_RESET}"
        echo -e "${rule}  🔌 ${C_GRAY}Sessions${C_RESET} ${conn_dots}${conn_col}${C_BOLD}${online_count} / ${limit}${C_RESET}"

        if (( quota_bytes > 0 )); then
            local left=$(( quota_bytes - used_bytes )); (( left < 0 )) && left=0
            echo -e "${rule}  📦 ${C_GRAY}Total   ${C_RESET} $(_vt_gauge "$used_bytes" "$quota_bytes" 18)"
            echo -e "${rule}     ${C_WHITE}$(_vt_fmt_bytes "$used_bytes") / ${bandwidth_gb} GB${C_RESET} ${C_GRAY}•${C_RESET} ${C_GREEN}$(_vt_fmt_bytes "$left") left${C_RESET}"
        else
            echo -e "${rule}  📦 ${C_GRAY}Total   ${C_RESET} ${C_CYAN}∞ Unlimited${C_RESET} ${C_GRAY}•${C_RESET} ${C_WHITE}used $(_vt_fmt_bytes "$used_bytes")${C_RESET}"
        fi
        if (( d_quota_bytes > 0 )); then
            local d_left=$(( d_quota_bytes - d_used_bytes )); (( d_left < 0 )) && d_left=0
            echo -e "${rule}  📆 ${C_GRAY}Today   ${C_RESET} $(_vt_gauge "$d_used_bytes" "$d_quota_bytes" 18)"
            echo -e "${rule}     ${C_WHITE}$(_vt_fmt_bytes "$d_used_bytes") / ${daily_bandwidth_gb} GB${C_RESET} ${C_GRAY}•${C_RESET} ${C_GREEN}$(_vt_fmt_bytes "$d_left") left${C_RESET}"
        fi
        echo -e "${C_GRAY}╰──────────────────────────────────────────${C_RESET}\n"
    done < <(sort "$DB_FILE")

    echo -e "${C_CYAN}══════════════════════════════════════════${C_RESET}"
    echo -e " 👥 ${C_WHITE}${total_users}${C_RESET} users  ${C_GRAY}•${C_RESET} ${C_GREEN}${active_users} active${C_RESET}  ${C_GRAY}•${C_RESET} ${C_RED}${problem_users} need attention${C_RESET}"
    echo -e " 🧑‍💼 ${C_WHITE}${total_admin_accts}${C_RESET} by admin  ${C_GRAY}•${C_RESET} ${C_CYAN}${total_store_accts} by store panel${C_RESET}  ${C_GRAY}•${C_RESET} ${C_ORANGE}${total_res_accts} by resellers${C_RESET}"
    echo -e " 🔌 ${C_WHITE}${total_online}${C_RESET} online sessions  ${C_GRAY}•${C_RESET} 📦 $(_vt_fmt_bytes "$total_used_all") used in total"
    echo -e "${C_CYAN}══════════════════════════════════════════${C_RESET}\n"
}

renew_user() {
    _select_multi_user_interface "--- Set expiry (renew) ---"
    if [[ ${#SELECTED_USERS[@]} -eq 0 || "${SELECTED_USERS[0]}" == "NO_USERS" ]]; then return; fi
    read -p "Number of days from today (new expiry = today + days): " days; if ! [[ "$days" =~ ^[0-9]+$ ]]; then echo -e "\n${C_RED}Invalid number.${C_RESET}"; return; fi
    ask_expiry_type; exp_resolve "$days"
    exact_load
    echo -e "\n${C_BLUE}Setting expiry of the selected users to ${C_YELLOW}$(eat_fmt "$EXP_TS")${C_BLUE} ...${C_RESET}"
    for u in "${SELECTED_USERS[@]}"; do
        local line _p _exp
        line=$(grep "^$u:" "$DB_FILE")
        IFS=: read -r _ _p _exp _ <<< "$line"
        exp_apply_user "$u" "$(ssh_expiry_ts "$u" "$_exp")"
        echo -e " ${C_YELLOW}$u${C_RESET} now expires ${C_GREEN}$(eat_fmt "$EXP_TS")${C_RESET}."
    done
}

cleanup_expired() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🧹 Cleanup Expired Users ---${C_RESET}"
    
    local expired_users=()
    local current_ts
    current_ts=$(date +%s)

    if [[ ! -s "$DB_FILE" ]]; then
        echo -e "\n${C_GREEN}✅ User database is empty. No expired users found.${C_RESET}"
        return
    fi
    
    exact_load
    while IFS=: read -r user pass expiry limit bandwidth_gb _extra; do
        local expiry_ts
        expiry_ts=$(ssh_expiry_ts "$user" "$expiry")
        
        if [[ $expiry_ts -lt $current_ts && $expiry_ts -ne 0 ]]; then
            expired_users+=("$user")
        fi
    done < "$DB_FILE"

    if [ ${#expired_users[@]} -eq 0 ]; then
        echo -e "\n${C_GREEN}✅ No expired users found.${C_RESET}"
        return
    fi

    echo -e "\nThe following users have expired: ${C_RED}${expired_users[*]}${C_RESET}"
    read -p "👉 Do you want to delete all of them? (y/n): " confirm

    if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
        echo -e "\n${C_BLUE}🗑️ Deleting expired users...${C_RESET}"
        delete_visibleTech_user_accounts "${expired_users[@]}"
        echo -e "\n${C_GREEN}✅ Expired users have been cleaned up.${C_RESET}"
    else
        echo -e "\n${C_YELLOW}❌ Cleanup cancelled.${C_RESET}"
    fi
}


_v2_user_count() {   # number of accounts in a V2Ray users.json (0 when missing / unreadable)
    local n
    [[ -s "$1" ]] || { echo 0; return; }
    n=$(python3 -c 'import json,sys
try:
    print(len(json.load(open(sys.argv[1]))))
except Exception:
    print(0)' "$1" 2>/dev/null)
    echo "${n:-0}"
}

# ===== Unified backup / restore (identical in all 4 menus) =====
# Archive layout (same everywhere): <BACKUP_ROOT>/users.db, bandwidth/, ssl/, dns_info.conf, admin messages, v2ray/ ...
# Restore auto-detects the top folder name, so backups made by ANY menu (old or new) can be read by ALL menus.
_vt_backup_root_name() { echo "visibleTech"; }

backup_user_data() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 💾 Backup User Data ---${C_RESET}"
    read -p "👉 Enter path for backup file [/root/visibleTech_users.tar.gz]: " backup_path
    backup_path=${backup_path:-/root/visibleTech_users.tar.gz}

    local v2dir="${V2_DIR:-$DB_DIR/v2ray}"
    local ssh_n=0 v2_n=0 res_n=0
    [[ -s "$DB_FILE" ]] && ssh_n=$(grep -c . "$DB_FILE")
    [[ -s "$DB_DIR/resellers.db" ]] && res_n=$(grep -cvE '^[[:space:]]*(#|$)' "$DB_DIR/resellers.db")
    [[ "$res_n" =~ ^[0-9]+$ ]] || res_n=0
    if declare -F _v2_user_count >/dev/null 2>&1; then v2_n=$(_v2_user_count "$v2dir/users.json"); fi
    [[ "$v2_n" =~ ^[0-9]+$ ]] || v2_n=0
    if [ ! -d "$DB_DIR" ] || { (( ssh_n == 0 )) && (( v2_n == 0 )) && (( res_n == 0 )); }; then
        echo -e "\n${C_YELLOW}ℹ️ No user data found to back up.${C_RESET}"
        return
    fi

    # write the newest V2Ray traffic counters to disk first (only on menus that have V2Ray)
    if (( v2_n > 0 )) && declare -F v2ray_installed >/dev/null 2>&1 && v2ray_installed && [[ -n "${V2_MANAGER:-}" ]]; then
        echo -e "\n${C_BLUE}⚙️ Saving the latest V2Ray traffic counters...${C_RESET}"
        timeout 20 env FFV2_DIR="$v2dir" python3 "$V2_MANAGER" daemon --once >/dev/null 2>&1
    fi

    echo -e "\n${C_BLUE}⚙️ Backing up users, bandwidth usage and settings to ${C_YELLOW}$backup_path${C_RESET}..."
    local root stage rc
    root=$(_vt_backup_root_name)
    stage=$(mktemp -d) || { echo -e "\n${C_RED}❌ ERROR: cannot create temporary folder.${C_RESET}"; return; }
    mkdir -p "$stage/$root"
    # pidtrack only holds live connection state of the running server, it is not part of the backup
    tar -C "$DB_DIR" --exclude='./bandwidth/pidtrack' --exclude='bandwidth/pidtrack' --exclude='*.tmp' -cf - . 2>/dev/null \
        | tar -C "$stage/$root" -xf - 2>/dev/null
    printf 'format=2\nsource=%s\ncreated=%s\nhost=%s\n' "$(basename "$0")" "$(date '+%F %T') EAT" "$(hostname)" > "$stage/$root/backup_meta"
    tar -czf "$backup_path" -C "$stage" "$root"
    rc=$?
    rm -rf "$stage"
    # exit code 1 only means a file changed while it was read; the archive must still be readable
    if (( rc <= 1 )) && tar -tzf "$backup_path" >/dev/null 2>&1; then
        chmod 600 "$backup_path" 2>/dev/null
        local bw_files v2_usage="no"
        bw_files=$(tar -tzf "$backup_path" | grep -c 'bandwidth/[^/]*\.usage$')
        tar -tzf "$backup_path" | grep -q 'v2ray/usage\.json$' && v2_usage="yes"
        echo -e "\n${C_GREEN}✅ SUCCESS: User data backup created at ${C_YELLOW}$backup_path${C_RESET}"
        echo -e "   • SSH users:     ${C_YELLOW}$ssh_n${C_RESET}  (bandwidth counters saved: ${C_YELLOW}$bw_files${C_RESET})"
        (( res_n > 0 )) && echo -e "   • Resellers:     ${C_YELLOW}$res_n${C_RESET}  (accounts, limits, types and protocols saved)"
        (( v2_n > 0 )) && echo -e "   • V2Ray users:   ${C_YELLOW}$v2_n${C_RESET}  (used / remaining bandwidth saved: ${C_YELLOW}$v2_usage${C_RESET})"
        echo -e "   • Format:        ${C_YELLOW}universal${C_RESET} (readable by all 4 menus)"
    else
        echo -e "\n${C_RED}❌ ERROR: Backup failed.${C_RESET}"
        rm -f "$backup_path"
    fi
}

restore_user_data() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 📥 Restore User Data ---${C_RESET}"
    read -p "👉 Enter the full path to the user data backup file [/root/visibleTech_users.tar.gz]: " backup_path
    backup_path=${backup_path:-/root/visibleTech_users.tar.gz}
    if [ ! -f "$backup_path" ]; then
        echo -e "\n${C_RED}❌ ERROR: Backup file not found at '$backup_path'.${C_RESET}"
        return
    fi
    echo -e "\n${C_RED}${C_BOLD}⚠️ WARNING:${C_RESET} This will overwrite all current users and settings."
    echo -e "It restores accounts, passwords, limits, expiration dates and the bandwidth"
    echo -e "already used (so the remaining bandwidth stays exactly as it was in the backup)."
    read -p "👉 Are you absolutely sure you want to proceed? (y/n): " confirm
    if [[ "$confirm" != "y" ]]; then echo -e "\n${C_YELLOW}❌ Restore cancelled.${C_RESET}"; return; fi
    local temp_dir
    temp_dir=$(mktemp -d)
    echo -e "\n${C_BLUE}⚙️ Extracting backup file to a temporary location...${C_RESET}"
    tar -xzf "$backup_path" -C "$temp_dir"
    if [ $? -ne 0 ]; then
        echo -e "\n${C_RED}❌ ERROR: Failed to extract backup file. Aborting.${C_RESET}"
        rm -rf "$temp_dir"
        return
    fi

    # Find the data folder whatever the menu that made the backup called it (visibleTech / VisibleTech / ...)
    local src="" d
    if [[ -f "$temp_dir/users.db" || -d "$temp_dir/v2ray" || -d "$temp_dir/bandwidth" ]]; then
        src="$temp_dir"
    else
        for d in "$temp_dir"/*/ "$temp_dir"/.[!.]*/; do
            [[ -d "$d" ]] || continue
            if [[ -f "${d}users.db" || -d "${d}v2ray" || -d "${d}bandwidth" ]]; then src="${d%/}"; break; fi
        done
    fi
    if [[ -z "$src" ]]; then
        echo -e "\n${C_RED}❌ ERROR: This does not look like a user data backup (no users.db / bandwidth / v2ray folder).${C_RESET}"
        rm -rf "$temp_dir"
        return
    fi
    local restored_db_file="$src/users.db"
    local v2dir="${V2_DIR:-$DB_DIR/v2ray}"
    local has_ssh=false has_v2=false has_res=false
    [ -f "$restored_db_file" ] && has_ssh=true
    [ -f "$src/resellers.db" ] && has_res=true
    [ -f "$src/v2ray/users.json" ] && has_v2=true
    if ! $has_ssh && ! $has_v2 && ! $has_res; then
        echo -e "\n${C_RED}❌ ERROR: No users.db, V2Ray users or resellers were found in the backup. Nothing to restore.${C_RESET}"
        rm -rf "$temp_dir"
        return
    fi

    # The limiter services keep counters on disk: stop them while the files are replaced, otherwise
    # they could write old numbers back (or drop the usage of accounts they do not know yet).
    local ssh_lim_svc v2_lim_svc ssh_lim_was=false v2_lim_was=false
    ssh_lim_svc=$(basename "${LIMITER_SERVICE:-/etc/systemd/system/visibleTech-limiter.service}" .service)
    v2_lim_svc="${V2_LIMITER_SERVICE:-}"
    if systemctl is-active --quiet "$ssh_lim_svc"; then ssh_lim_was=true; systemctl stop "$ssh_lim_svc" >/dev/null 2>&1; fi
    if [[ -n "$v2_lim_svc" ]] && systemctl is-active --quiet "$v2_lim_svc"; then v2_lim_was=true; systemctl stop "$v2_lim_svc" >/dev/null 2>&1; fi

    mkdir -p "$DB_DIR"
    if $has_ssh; then
        echo -e "${C_BLUE}⚙️ Overwriting current user database...${C_RESET}"
        cp "$restored_db_file" "$DB_FILE"
        if [ -d "$src/bandwidth" ]; then
            echo -e "${C_BLUE}⚙️ Restoring SSH bandwidth usage...${C_RESET}"
            mkdir -p "$BANDWIDTH_DIR"
            find "$BANDWIDTH_DIR" -maxdepth 1 -type f -delete
            find "$src/bandwidth" -maxdepth 1 -type f -exec cp -p {} "$BANDWIDTH_DIR/" \;
            mkdir -p "$BANDWIDTH_DIR/pidtrack"
        fi
    fi
    if $has_res; then
        echo -e "${C_BLUE}⚙️ Restoring reseller accounts...${C_RESET}"
        cp "$src/resellers.db" "$DB_DIR/resellers.db"
        chmod 600 "$DB_DIR/resellers.db" 2>/dev/null
        echo -e " - Resellers restored: ${C_YELLOW}$(grep -cvE '^[[:space:]]*(#|$)' "$DB_DIR/resellers.db")${C_RESET} (the web panel reads them live, no restart needed)"
    fi
    # panel login / secret path / name: only filled in when this server has none yet (never overwrites the current panel login)
    if [ -f "$src/panel.conf" ] && [ ! -s "$DB_DIR/panel.conf" ]; then
        cp "$src/panel.conf" "$DB_DIR/panel.conf"; chmod 600 "$DB_DIR/panel.conf" 2>/dev/null
        echo -e " - Panel settings restored (this server had none)."
    fi
    [ -d "$src/ssl" ] && cp -r "$src/ssl" "$DB_DIR/"
    [ -f "$src/dns_info.conf" ] && cp "$src/dns_info.conf" "$DB_DIR/"
    if [ -d "$src/admin_messages" ]; then
        mkdir -p "$DB_DIR/admin_messages"
        cp -a "$src/admin_messages/." "$DB_DIR/admin_messages/" 2>/dev/null
    fi
    [ -f "$src/admin_message_global.txt" ] && cp "$src/admin_message_global.txt" "$DB_DIR/"
    if $has_v2; then
        echo -e "${C_BLUE}⚙️ Restoring V2Ray users and their bandwidth usage...${C_RESET}"
        mkdir -p "$v2dir"
        cp -a "$src/v2ray/." "$v2dir/"
        if declare -F v2ray_installed >/dev/null 2>&1 && v2ray_installed; then
            v2 render --restart >/dev/null 2>&1
        else
            echo -e "${C_YELLOW}ℹ️ V2Ray is not available here. The accounts and usage were kept in $v2dir and will work again in the menu that has V2Ray.${C_RESET}"
        fi
    fi

    if $has_ssh; then
        echo -e "${C_BLUE}⚙️ Re-synchronizing system accounts with the restored database...${C_RESET}"
        ensure_visibleTech_system_group

        local user pass expiry limit bw_gb daily_gb _extra used q today bk_date

        [ -f "$src/expiry_exact.db" ] && cp "$src/expiry_exact.db" "$EXACT_FILE" 2>/dev/null; exact_load
        today=$(date -u -d "+3 hours" +%Y-%m-%d)   # days change at 00:00 EAT
        bk_date=$(cat "$BANDWIDTH_DIR/current_date" 2>/dev/null || echo "$today")
        while IFS=: read -r user pass expiry limit bw_gb daily_gb _extra; do
            [[ -n "$user" ]] || continue
            echo -e "Processing user: ${C_YELLOW}$user${C_RESET}"
            if ! id "$user" &>/dev/null; then
                echo " - User does not exist in system. Creating..."
                useradd -m -s /usr/sbin/nologin "$user"
            fi
            usermod -aG "$FF_USERS_GROUP" "$user" 2>/dev/null
            echo " - Setting password..."
            echo "$user:$pass" | chpasswd
            echo " - Setting expiration to $expiry..."
            if [[ "$expiry" == "Never" || -z "$expiry" ]]; then
                chage -E -1 "$user"
            else
                _rts=$(ssh_expiry_ts "$user" "$expiry")
                if (( _rts > 0 )); then chage -E "$(date -u -d "@$(( _rts - 1 ))" +%Y-%m-%d)" "$user"; else chage -E "$expiry" "$user"; fi
            fi
            echo " - Connection limit is $limit (enforced by PAM)"
            # setting the password above unlocked the account: keep it locked when its restored usage is already over a quota
            if [[ "$bw_gb" =~ ^[0-9]+\.?[0-9]*$ ]] && awk "BEGIN{exit(!($bw_gb > 0))}"; then
                used=0
                [[ -f "$BANDWIDTH_DIR/${user}.usage" ]] && read -r used < "$BANDWIDTH_DIR/${user}.usage"
                [[ "$used" =~ ^[0-9]+$ ]] || used=0
                q=$(awk "BEGIN{printf \"%.0f\", $bw_gb * 1073741824}")
                if (( q > 0 && used >= q )); then
                    usermod -L "$user" &>/dev/null
                    echo " - Total bandwidth is already used up: account stays locked"
                fi
            fi
            if [[ "$daily_gb" =~ ^[0-9]+\.?[0-9]*$ ]] && awk "BEGIN{exit(!($daily_gb > 0))}" && [[ "$bk_date" == "$today" ]]; then
                used=0
                [[ -f "$BANDWIDTH_DIR/${user}.daily_usage" ]] && read -r used < "$BANDWIDTH_DIR/${user}.daily_usage"
                [[ "$used" =~ ^[0-9]+$ ]] || used=0
                q=$(awk "BEGIN{printf \"%.0f\", $daily_gb * 1073741824}")
                if (( q > 0 && used >= q )); then
                    usermod -L "$user" &>/dev/null
                    touch "$BANDWIDTH_DIR/${user}.daily_locked"
                    echo " - Today's bandwidth is already used up: account stays locked until the daily reset"
                fi
            fi
        done < "$DB_FILE"
    fi
    rm -rf "$temp_dir"

    if $ssh_lim_was; then systemctl start "$ssh_lim_svc" >/dev/null 2>&1; fi
    if $v2_lim_was; then systemctl start "$v2_lim_svc" >/dev/null 2>&1; fi
    echo -e "\n${C_GREEN}✅ SUCCESS: User data restore completed.${C_RESET}"

    invalidate_banner_cache
    refresh_dynamic_banner_routing_if_enabled
}

_enable_banner_in_sshd_config() {
    echo -e "\n${C_BLUE}⚙️ Configuring sshd_config...${C_RESET}"
    disable_dynamic_ssh_banner_system
    sed -i.bak -E 's/^( *Banner *).*/#\1/' /etc/ssh/sshd_config
    if ! grep -q -E "^Banner $SSH_BANNER_FILE" /etc/ssh/sshd_config; then
        echo -e "\n# visibleTech SSH Banner\nBanner $SSH_BANNER_FILE" >> /etc/ssh/sshd_config
    fi
    echo -e "${C_GREEN}✅ sshd_config updated.${C_RESET}"
}

_restart_ssh() {
    echo -e "\n${C_BLUE}🔄 Restarting SSH service to apply changes...${C_RESET}"
    local ssh_service_name=""
    if [ -f /lib/systemd/system/sshd.service ]; then
        ssh_service_name="sshd.service"
    elif [ -f /lib/systemd/system/ssh.service ]; then
        ssh_service_name="ssh.service"
    else
        echo -e "${C_RED}❌ Could not find sshd.service or ssh.service. Cannot restart SSH.${C_RESET}"
        return 1
    fi

    systemctl restart "${ssh_service_name}"
    if [ $? -eq 0 ]; then
        echo -e "${C_GREEN}✅ SSH service ('${ssh_service_name}') restarted successfully.${C_RESET}"
    else
        echo -e "${C_RED}❌ Failed to restart SSH service ('${ssh_service_name}'). Please check 'journalctl -u ${ssh_service_name}' for errors.${C_RESET}"
    fi
}

set_ssh_banner_paste() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 📋 Paste Static SSH Banner ---${C_RESET}"
    echo -e "Paste your custom banner below. Press ${C_YELLOW}[Ctrl+D]${C_RESET} when you are finished."
    echo -e "${C_DIM}This will be shown to all SSH users through 'Banner $SSH_BANNER_FILE'.${C_RESET}"
    echo -e "${C_DIM}The current banner (if any) will be overwritten.${C_RESET}"
    echo -e "--------------------------------------------------"
    cat > "$SSH_BANNER_FILE"
    chmod 644 "$SSH_BANNER_FILE"
    echo -e "\n--------------------------------------------------"
    echo -e "\n${C_GREEN}✅ Static banner content saved.${C_RESET}"
    _enable_banner_in_sshd_config
    _restart_ssh
    echo -e "\nPress ${C_YELLOW}[Enter]${C_RESET} to return..." && read -r
}

view_ssh_banner() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 👁️ Current SSH Banner ---${C_RESET}"
    if [ -f "$SSH_BANNER_FILE" ]; then
        echo -e "\n${C_CYAN}--- BEGIN BANNER ---${C_RESET}"
        cat "$SSH_BANNER_FILE"
        echo -e "${C_CYAN}---- END BANNER ----${C_RESET}"
    else
        echo -e "\n${C_YELLOW}ℹ️ No banner file found at $SSH_BANNER_FILE.${C_RESET}"
    fi
    echo -e "\nPress ${C_YELLOW}[Enter]${C_RESET} to return..." && read -r
}

remove_ssh_banner() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🗑️ Disable SSH Banners ---${C_RESET}"
    read -p "👉 Are you sure you want to disable all SSH banners? (y/n): " confirm
    if [[ "$confirm" != "y" ]]; then
        echo -e "\n${C_YELLOW}❌ Action cancelled.${C_RESET}"
        echo -e "\nPress ${C_YELLOW}[Enter]${C_RESET} to return..." && read -r
        return
    fi
    if [ -f "$SSH_BANNER_FILE" ]; then
        rm -f "$SSH_BANNER_FILE"
        echo -e "\n${C_GREEN}✅ Removed banner file: $SSH_BANNER_FILE${C_RESET}"
    else
        echo -e "\n${C_YELLOW}ℹ️ No banner file to remove.${C_RESET}"
    fi
    disable_dynamic_ssh_banner_system
    echo -e "\n${C_BLUE}⚙️ Disabling banner in sshd_config...${C_RESET}"
    disable_static_ssh_banner_in_sshd_config
    echo -e "${C_GREEN}✅ Banner disabled in configuration.${C_RESET}"
    _restart_ssh
    echo -e "\nPress ${C_YELLOW}[Enter]${C_RESET} to return..." && read -r
}

preview_dynamic_ssh_banner() {
    if ! is_dynamic_ssh_banner_enabled; then
        echo -e "\n${C_RED}❌ Dynamic banners are not enabled right now.${C_RESET}"
        press_enter
        return
    fi

    echo -e "${C_DIM}Refreshing dynamic banner worker...${C_RESET}"
    setup_limiter_service >/dev/null 2>&1
    _select_user_interface "--- 📝 Preview Dynamic Banner ---"
    local u=$SELECTED_USER
    if [[ -z "$u" || "$u" == "NO_USERS" ]]; then
        return
    fi

    echo -e "\n${C_CYAN}--- Dynamic Banner Preview for user '$u' ---${C_RESET}\n"
    if [[ -f "/etc/visibleTech/banners/${u}.txt" ]]; then
        cat "/etc/visibleTech/banners/${u}.txt"
    else
        echo -e "${C_RED}Banner file not generated yet. Waiting up to 10s for the worker...${C_RESET}"
        sleep 5
        if ! cat "/etc/visibleTech/banners/${u}.txt" 2>/dev/null; then
            echo -e "\n${C_RED}Still not generated. Here are the last limiter logs:${C_RESET}"
            echo -e "----------------------------------------------------------------------"
            journalctl -u visibleTech-limiter -n 15 --no-pager
            echo -e "----------------------------------------------------------------------"
        fi
    fi
    press_enter
}

# NOTE: The full ssh_banner_menu() with dynamic/static support is defined later in the file.

install_udp_custom() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🚀 Installing udp-custom ---${C_RESET}"
    if [ -f "$UDP_CUSTOM_SERVICE_FILE" ] || [ -f "$UDPGW_SERVICE_FILE" ]; then
        echo -e "\n${C_YELLOW}ℹ️ udp-custom is already installed.${C_RESET}"
        return
    fi

    check_and_free_ports 36712 7800 || return
    check_and_open_firewall_port 36712 udp || return

    echo -e "\n${C_GREEN}⚙️ Creating directory for udp-custom...${C_RESET}"
    rm -rf "$UDP_CUSTOM_DIR"
    mkdir -p "$UDP_CUSTOM_DIR"

    echo -e "\n${C_GREEN}⚙️ Detecting system architecture...${C_RESET}"
    local arch
    arch=$(uname -m)
    local binary_url=""
    if [[ "$arch" == "x86_64" ]]; then
        binary_url="https://github.com/wavy07/manage/raw/main/udp/udp-custom-linux-amd64"
        echo -e "${C_BLUE}ℹ️ Detected x86_64 (amd64) architecture.${C_RESET}"
    elif [[ "$arch" == "aarch64" || "$arch" == "arm64" ]]; then
        binary_url="https://github.com/wavy07/manage/raw/main/udp/udp-custom-linux-arm"
        echo -e "${C_BLUE}ℹ️ Detected ARM64 architecture.${C_RESET}"
    else
        echo -e "\n${C_RED}❌ Unsupported architecture: $arch. Cannot install udp-custom.${C_RESET}"
        rm -rf "$UDP_CUSTOM_DIR"
        return
    fi

    echo -e "\n${C_GREEN}📥 Downloading udp-custom binary...${C_RESET}"
    wget -q --show-progress -O "$UDP_CUSTOM_DIR/udp-custom" "$binary_url"
    if [ $? -ne 0 ]; then
        echo -e "\n${C_RED}❌ Failed to download the udp-custom binary.${C_RESET}"
        rm -rf "$UDP_CUSTOM_DIR"
        return
    fi
    chmod +x "$UDP_CUSTOM_DIR/udp-custom"

    echo -e "\n${C_GREEN}📦 Setting up udpgw helper...${C_RESET}"
    if [[ "$arch" == "x86_64" ]]; then
        wget -q --show-progress -O "$UDPGW_BINARY" "https://raw.githubusercontent.com/http-custom/udp-custom/main/module/udpgw"
        if [ $? -ne 0 ]; then
            echo -e "\n${C_RED}❌ Failed to download the udpgw helper binary.${C_RESET}"
            rm -rf "$UDP_CUSTOM_DIR"
            return
        fi
        chmod +x "$UDPGW_BINARY"
    else
        echo -e "${C_YELLOW}ℹ️ Architecture is $arch. Compiling udpgw from source (this may take a minute)...${C_RESET}"
        ff_pkg_install cmake g++ make git >/dev/null 2>&1
        local temp_build="/tmp/badvpn_build"
        rm -rf "$temp_build"
        git clone -q https://github.com/ambrop72/badvpn.git "$temp_build"
        (cd "$temp_build" && cmake . >/dev/null 2>&1 && make >/dev/null 2>&1)
        local compiled_bin=$(find "$temp_build" -name "badvpn-udpgw" -type f | head -n 1)
        if [[ -n "$compiled_bin" && -f "$compiled_bin" ]]; then
            cp "$compiled_bin" "$UDPGW_BINARY"
            chmod +x "$UDPGW_BINARY"
        else
            echo -e "\n${C_RED}❌ Failed to compile udpgw helper for $arch.${C_RESET}"
            rm -rf "$UDP_CUSTOM_DIR" "$temp_build"
            return
        fi
        rm -rf "$temp_build"
    fi

    echo -e "\n${C_GREEN}📝 Creating default config.json...${C_RESET}"
    cat > "$UDP_CUSTOM_DIR/config.json" <<EOF
{
  "listen": ":36712",
  "stream_buffer": 33554432,
  "receive_buffer": 83886080,
  "auth": {
    "mode": "passwords"
  }
}
EOF
    chmod 644 "$UDP_CUSTOM_DIR/config.json"

    echo -e "\n${C_GREEN}📝 Creating udpgw systemd service file...${C_RESET}"
    cat > "$UDPGW_SERVICE_FILE" <<EOF
[Unit]
Description=visibleTech UDPGW Backend
After=network.target

[Service]
User=root
Type=simple
ExecStart=$UDPGW_BINARY --listen-addr 127.0.0.1:7800 --max-clients 1000 --max-connections-for-client 100
Restart=always
RestartSec=2s

[Install]
WantedBy=multi-user.target
EOF

    echo -e "\n${C_GREEN}📝 Creating systemd service file...${C_RESET}"
    cat > "$UDP_CUSTOM_SERVICE_FILE" <<EOF
[Unit]
Description=UDP Custom by visibleTech
After=network.target

[Service]
User=root
Type=simple
ExecStart=$UDP_CUSTOM_DIR/udp-custom server
WorkingDirectory=$UDP_CUSTOM_DIR/
Restart=always
RestartSec=2s

[Install]
WantedBy=multi-user.target
EOF

    echo -e "\n${C_GREEN}▶️ Enabling and starting udp-custom service...${C_RESET}"
    systemctl daemon-reload
    systemctl enable udpgw.service
    systemctl start udpgw.service
    systemctl enable udp-custom.service
    systemctl start udp-custom.service
    sleep 2
    if systemctl is-active --quiet udpgw && systemctl is-active --quiet udp-custom; then
        echo -e "\n${C_GREEN}✅ SUCCESS: udp-custom is installed and active.${C_RESET}"
    else
        echo -e "\n${C_RED}❌ ERROR: udp-custom service failed to start.${C_RESET}"
        echo -e "${C_YELLOW}ℹ️ Displaying last 15 lines of the udp-custom and udpgw logs for diagnostics:${C_RESET}"
        journalctl -u udp-custom.service -n 15 --no-pager
        journalctl -u udpgw.service -n 15 --no-pager
    fi
}

uninstall_udp_custom() {
    echo -e "\n${C_BOLD}${C_PURPLE}--- 🗑️ Uninstalling udp-custom ---${C_RESET}"
    if [ ! -f "$UDP_CUSTOM_SERVICE_FILE" ] && [ ! -f "$UDPGW_SERVICE_FILE" ]; then
        echo -e "${C_YELLOW}ℹ️ udp-custom is not installed, skipping.${C_RESET}"
        return
    fi
    echo -e "${C_GREEN}🛑 Stopping and disabling udpgw service...${C_RESET}"
    systemctl stop udpgw.service >/dev/null 2>&1
    systemctl disable udpgw.service >/dev/null 2>&1
    echo -e "${C_GREEN}🛑 Stopping and disabling udp-custom service...${C_RESET}"
    systemctl stop udp-custom.service >/dev/null 2>&1
    systemctl disable udp-custom.service >/dev/null 2>&1
    echo -e "${C_GREEN}🗑️ Removing systemd service file...${C_RESET}"
    rm -f "$UDP_CUSTOM_SERVICE_FILE"
    rm -f "$UDPGW_SERVICE_FILE"
    systemctl daemon-reload
    echo -e "${C_GREEN}🗑️ Removing udp-custom directory and files...${C_RESET}"
    rm -rf "$UDP_CUSTOM_DIR"
    rm -f "$UDPGW_BINARY"
    echo -e "${C_GREEN}✅ udp-custom has been uninstalled successfully.${C_RESET}"
}


ensure_badvpn_service_is_quiet() {
    if [[ ! -f "$BADVPN_SERVICE_FILE" ]] || grep -q "^StandardOutput=null$" "$BADVPN_SERVICE_FILE" 2>/dev/null; then
        return
    fi

    local tmp_service
    tmp_service=$(mktemp)
    awk '
        /^\[Service\]$/ {
            print
            print "StandardOutput=null"
            print "StandardError=null"
            next
        }
        { print }
    ' "$BADVPN_SERVICE_FILE" > "$tmp_service" && mv "$tmp_service" "$BADVPN_SERVICE_FILE"
    rm -f "$tmp_service" 2>/dev/null
    systemctl daemon-reload
    systemctl restart badvpn.service >/dev/null 2>&1 || true
}

install_badvpn() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🚀 Installing badvpn (udpgw) ---${C_RESET}"
    if [ -f "$BADVPN_SERVICE_FILE" ]; then
        echo -e "\n${C_YELLOW}ℹ️ badvpn is already installed.${C_RESET}"
        return
    fi
    check_and_open_firewall_port 7300 udp || return
    echo -e "\n${C_GREEN}🔄 Updating package lists...${C_RESET}"
    ff_apt_update || return
    echo -e "\n${C_GREEN}📦 Installing all required packages...${C_RESET}"
    ff_pkg_install cmake g++ make screen git build-essential libssl-dev libnspr4-dev libnss3-dev pkg-config || {
        echo -e "${C_RED}❌ Failed to install badvpn build dependencies.${C_RESET}"
        return
    }
    echo -e "\n${C_GREEN}📥 Cloning badvpn from github...${C_RESET}"
    git clone https://github.com/ambrop72/badvpn.git "$BADVPN_BUILD_DIR"
    cd "$BADVPN_BUILD_DIR" || { echo -e "${C_RED}❌ Failed to change directory to build folder.${C_RESET}"; return; }
    echo -e "\n${C_GREEN}⚙️ Running CMake...${C_RESET}"
    cmake . || { echo -e "${C_RED}❌ CMake configuration failed.${C_RESET}"; rm -rf "$BADVPN_BUILD_DIR"; return; }
    echo -e "\n${C_GREEN}🛠️ Compiling source...${C_RESET}"
    make || { echo -e "${C_RED}❌ Compilation (make) failed.${C_RESET}"; rm -rf "$BADVPN_BUILD_DIR"; return; }
    local badvpn_binary
    badvpn_binary=$(find "$BADVPN_BUILD_DIR" -name "badvpn-udpgw" -type f | head -n 1)
    if [[ -z "$badvpn_binary" || ! -f "$badvpn_binary" ]]; then
        echo -e "${C_RED}❌ ERROR: Could not find the compiled 'badvpn-udpgw' binary after compilation.${C_RESET}"
        rm -rf "$BADVPN_BUILD_DIR"
        return
    fi
    echo -e "${C_GREEN}ℹ️ Found binary at: $badvpn_binary${C_RESET}"
    chmod +x "$badvpn_binary"
    echo -e "\n${C_GREEN}📝 Creating systemd service file...${C_RESET}"
    cat > "$BADVPN_SERVICE_FILE" <<-EOF
[Unit]
Description=BadVPN UDP Gateway
After=network.target
[Service]
ExecStart=$badvpn_binary --listen-addr 0.0.0.0:7300 --max-clients 1000 --max-connections-for-client 8
User=root
Restart=always
RestartSec=3
StandardOutput=null
StandardError=null
[Install]
WantedBy=multi-user.target
EOF
    echo -e "\n${C_GREEN}▶️ Enabling and starting badvpn service...${C_RESET}"
    systemctl daemon-reload
    systemctl enable badvpn.service
    systemctl start badvpn.service
    sleep 2
    if systemctl is-active --quiet badvpn; then
        echo -e "\n${C_GREEN}✅ SUCCESS: badvpn (udpgw) is installed and active on port 7300.${C_RESET}"
    else
        echo -e "\n${C_RED}❌ ERROR: badvpn service failed to start.${C_RESET}"
        echo -e "${C_YELLOW}ℹ️ Displaying last 15 lines of the service log for diagnostics:${C_RESET}"
        journalctl -u badvpn.service -n 15 --no-pager
    fi
}

uninstall_badvpn() {
    echo -e "\n${C_BOLD}${C_PURPLE}--- 🗑️ Uninstalling badvpn (udpgw) ---${C_RESET}"
    if [ ! -f "$BADVPN_SERVICE_FILE" ]; then
        echo -e "${C_YELLOW}ℹ️ badvpn is not installed, skipping.${C_RESET}"
        return
    fi
    echo -e "${C_GREEN}🛑 Stopping and disabling badvpn service...${C_RESET}"
    systemctl stop badvpn.service >/dev/null 2>&1
    systemctl disable badvpn.service >/dev/null 2>&1
    echo -e "${C_GREEN}🗑️ Removing systemd service file...${C_RESET}"
    rm -f "$BADVPN_SERVICE_FILE"
    systemctl daemon-reload
    echo -e "${C_GREEN}🗑️ Removing badvpn build directory...${C_RESET}"
    rm -rf "$BADVPN_BUILD_DIR"
    echo -e "${C_GREEN}✅ badvpn has been uninstalled successfully.${C_RESET}"
}

# ====================================================================
# --- WebSocket Proxy & Stunnel (SSL/TLS) ---
# Works on Ubuntu 18.04 -> 26.04 and all Debian releases.
# ====================================================================

_cfg_get() {
    # usage: _cfg_get <file> <KEY>   (reads KEY="value" lines without sourcing)
    [[ -f "$1" ]] || return 0
    grep -m1 "^$2=" "$1" 2>/dev/null | cut -d'"' -f2
}

# --- Shared server domain helpers (SSH WS / Stunnel / V2Ray / Web Panel) ---
_valid_domain_name() {
    local d="$1"
    [[ -n "$d" && "$d" == *.* && ${#d} -le 253 ]] || return 1
    [[ "$d" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || return 1
    _is_valid_ipv4 "$d" && return 1
    return 0
}

# domain saved in the V2Ray settings (empty when V2Ray is not installed)
v2ray_saved_domain() {
    local f="$V2_DIR/settings.json" d=""
    [[ -f "$f" ]] || return 0
    d=$(sed -nE 's/.*"domain"[[:space:]]*:[[:space:]]*"([^"]*)".*/\1/p' "$f" 2>/dev/null | head -n 1)
    if _valid_domain_name "$d"; then echo "$d"; fi
    return 0
}

# domain used by the SSH WebSocket / Stunnel endpoints (certificate domain, or the generated DNS domain)
ssh_saved_domain() {
    local d=""
    d=$(_cfg_get "$STUNNEL_INFO_FILE" ST_CERT_DOMAIN)
    if ! _valid_domain_name "$d" && [[ -f "$DNS_INFO_FILE" ]]; then
        d=$(grep 'FULL_DOMAIN' "$DNS_INFO_FILE" | cut -d'"' -f2)
    fi
    if _valid_domain_name "$d"; then echo "$d"; fi
    return 0
}

detect_preferred_host() {
    local host_domain=""
    host_domain=$(_cfg_get "$STUNNEL_INFO_FILE" ST_CERT_DOMAIN)
    if [[ -z "$host_domain" && -f "$DNS_INFO_FILE" ]]; then
        host_domain=$(grep 'FULL_DOMAIN' "$DNS_INFO_FILE" | cut -d'"' -f2)
    fi
    # no SSL/DNS domain yet: reuse the V2Ray domain, then the domain set in Web Panel > Panel Domain
    if [[ -z "$host_domain" ]]; then
        host_domain=$(v2ray_saved_domain)
    fi
    if [[ -z "$host_domain" ]] && declare -F panel_conf_get >/dev/null 2>&1; then
        host_domain=$(panel_conf_get PANEL_DOMAIN)
    fi
    if [[ -z "$host_domain" ]]; then
        host_domain=$(curl -s -4 icanhazip.com)
    fi
    echo "$host_domain"
}

detect_ssh_port() {
    local p
    p=$(grep -hiE '^[[:space:]]*Port[[:space:]]+[0-9]+' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | awk '{print $2}' | head -n 1)
    echo "${p:-22}"
}

_valid_port() {
    [[ "$1" =~ ^[0-9]+$ ]] && (( $1 >= 1 && $1 <= 65535 ))
}

_install_certbot() {
    if command -v certbot &> /dev/null; then
        echo -e "${C_GREEN}✅ Certbot is already installed.${C_RESET}"
        return 0
    fi
    echo -e "${C_BLUE}📦 Installing Certbot...${C_RESET}"
    ff_pkg_install certbot || {
        echo -e "${C_RED}❌ Failed to install Certbot.${C_RESET}"
        return 1
    }
    echo -e "${C_GREEN}✅ Certbot installed successfully.${C_RESET}"
    return 0
}

# --- WebSocket proxy -------------------------------------------------

write_websocket_script() {
    cat > "$WS_SCRIPT" <<'PYEOF'
#!/usr/bin/env python3
# -*- coding: utf-8 -*-
# visibleTech WebSocket -> SSH proxy
# Pure standard library, works on Python 3.5 up to 3.14 (Ubuntu 18.04 - 26.04, all Debian).
#
# Behaviour:
#   * HTTP "Upgrade: websocket" style payloads (GET/POST/PATCH/CONNECT/... any method)
#     are answered with "101 Switching Protocols" (or "200 Connection established"
#     for CONNECT) and the connection is then relayed to the local SSH server.
#   * Split payloads (several HTTP header blocks in a row) are handled.
#   * Clients that send nothing (plain SSH, waits for the banner) or start with
#     "SSH-" are relayed straight to SSH.
#   * The destination is always the configured target - X-Real-Host is ignored.
import argparse
import base64
import hashlib
import os
import re
import select
import socket
import sys
import threading
import time

POLLIN = select.POLLIN | select.POLLPRI
POLLBAD = select.POLLERR | select.POLLHUP | select.POLLNVAL

BUFLEN = 131072
FIRST_WAIT = 2.0
MAX_HEADER = 16384
WS_GUID = b'258EAFA5-E914-47DA-95CA-C5AB0DC85B11'
WS_RESP_FILE = '/etc/visibleTech/ws_response.conf'
_resp_cache = {'mtime': None, 'data': {}}


def load_resp():
    '''Custom text for the 101 / 200 status line (written by the web panel). Re-read only when the file changes.'''
    try:
        mt = os.stat(WS_RESP_FILE).st_mtime
    except OSError:
        _resp_cache['mtime'] = None
        _resp_cache['data'] = {}
        return _resp_cache['data']
    if mt != _resp_cache['mtime']:
        data = {}
        try:
            with open(WS_RESP_FILE, 'rb') as f:
                for line in f.read().decode('utf-8', 'replace').splitlines():
                    k, _, v = line.partition('=')
                    k = k.strip()
                    if k in ('R101', 'R200'):
                        data[k] = v.replace('\r', ' ').replace('\n', ' ').strip()[:400]
        except Exception:
            data = {}
        _resp_cache['mtime'] = mt
        _resp_cache['data'] = data
    return _resp_cache['data']

HTTP_REQ = re.compile(br'^[A-Za-z][A-Za-z\-]{1,20} \S+ HTTP/\d\.\d\r?\n')


def split_http(buf):
    """Return (header_block, rest) or None when the header block is incomplete."""
    best = None
    for sep in (b'\r\n\r\n', b'\n\n'):
        i = buf.find(sep)
        if i != -1 and (best is None or i < best[0]):
            best = (i, len(sep))
    if best is None:
        return None
    end = best[0] + best[1]
    return buf[:end], buf[end:]


def build_response(head):
    first = head.split(b'\n', 1)[0].strip()
    custom = load_resp()
    if first.upper().startswith(b'CONNECT '):
        reason = custom.get('R200') or 'Connection established'
        return b'HTTP/1.1 200 ' + reason.encode('utf-8') + b'\r\n\r\n'
    key = None
    for line in head.split(b'\n')[1:]:
        name, _, value = line.partition(b':')
        if name.strip().lower() == b'sec-websocket-key':
            key = value.strip()
    reason = custom.get('R101') or 'Switching Protocols'
    resp = (b'HTTP/1.1 101 ' + reason.encode('utf-8') + b'\r\n'
            b'Upgrade: websocket\r\n'
            b'Connection: Upgrade\r\n')
    if key:
        accept = base64.b64encode(hashlib.sha1(key + WS_GUID).digest())
        resp += b'Sec-WebSocket-Accept: ' + accept + b'\r\n'
    return resp + b'\r\n'


def scrub(client, state, data):
    """Drop stray HTTP header blocks that arrive before the SSH stream starts."""
    if not state['pre']:
        return data
    data = state['hold'] + data
    state['hold'] = b''
    while data:
        if data.startswith(b'SSH-'):
            state['pre'] = False
            return data
        if HTTP_REQ.match(data):
            parts = split_http(data)
            if parts is None:
                if len(data) > MAX_HEADER:
                    state['pre'] = False
                    return data
                state['hold'] = data
                return b''
            head, data = parts
            client.sendall(build_response(head))
            continue
        state['pre'] = False
        return data
    return b''


def relay(client, remote, first):
    state = {'pre': True, 'hold': b''}
    if first:
        data = scrub(client, state, first)
        if data:
            remote.sendall(data)
    cfd, rfd = client.fileno(), remote.fileno()
    poller = select.poll()
    poller.register(cfd, POLLIN | POLLBAD)
    poller.register(rfd, POLLIN | POLLBAD)
    while True:
        events = poller.poll(300000)
        for fd, ev in events:
            if fd == cfd:
                src_s, dst_s = client, remote
            else:
                src_s, dst_s = remote, client
            if ev & POLLIN:
                data = src_s.recv(BUFLEN)
                if not data:
                    return
                if src_s is client and state['pre']:
                    data = scrub(client, state, data)
                if data:
                    dst_s.sendall(data)
            elif ev & POLLBAD:
                return


def wait_readable(sock, timeout):
    p = select.poll()
    p.register(sock.fileno(), POLLIN | POLLBAD)
    return bool(p.poll(int(timeout * 1000)))


def handle(client, target):
    remote = None
    try:
        client.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        client.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
        buf = b''
        if wait_readable(client, FIRST_WAIT):
            buf = client.recv(BUFLEN)
            if not buf:
                return
        pending = buf
        if buf and HTTP_REQ.match(buf):
            while True:
                parts = split_http(buf)
                if parts is not None:
                    break
                if len(buf) > MAX_HEADER:
                    return
                if not wait_readable(client, 5):
                    return
                more = client.recv(BUFLEN)
                if not more:
                    return
                buf += more
            head, pending = parts
            client.sendall(build_response(head))
        remote = socket.create_connection(target, 10)
        remote.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        remote.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
        relay(client, remote, pending)
    except Exception:
        pass
    finally:
        for s in (client, remote):
            if s is not None:
                try:
                    s.close()
                except Exception:
                    pass


def open_listener(port, bind=None):
    candidates = [(socket.AF_INET, bind)] if bind else [(socket.AF_INET6, '::'), (socket.AF_INET, '0.0.0.0')]
    last_err = None
    for family, addr in candidates:
        s = None
        try:
            s = socket.socket(family, socket.SOCK_STREAM)
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            if family == socket.AF_INET6:
                s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
            s.bind((addr, port))
            s.listen(1024)
            return s
        except Exception as exc:
            last_err = exc
            if s is not None:
                s.close()
    raise last_err


def accept_loop(listener, target):
    while True:
        try:
            client, _ = listener.accept()
        except Exception:
            time.sleep(0.2)
            continue
        t = threading.Thread(target=handle, args=(client, target))
        t.daemon = True
        t.start()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--ports', required=True, help='comma separated listen ports')
    parser.add_argument('--target', default='127.0.0.1:22', help='host:port of the SSH server')
    parser.add_argument('--bind', default='', help='listen address (default: all interfaces)')
    args = parser.parse_args()

    try:
        threading.stack_size(256 * 1024)     # thousands of relay threads stay small
    except Exception:
        pass
    try:
        sys.setswitchinterval(0.001)         # quicker hand-over between relay threads
    except Exception:
        pass

    host, _, port = args.target.rpartition(':')
    target = (host or '127.0.0.1', int(port))
    ports = [int(p) for p in args.ports.replace(' ', ',').split(',') if p]

    listeners = []
    for p in ports:
        listeners.append(open_listener(p, args.bind or None))
    for lst in listeners:
        t = threading.Thread(target=accept_loop, args=(lst, target))
        t.daemon = True
        t.start()
    while True:
        time.sleep(3600)


if __name__ == '__main__':
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
PYEOF
    chmod 755 "$WS_SCRIPT"
}

install_websocket() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🌐 Installing WebSocket Proxy (HTTP Upgrade -> SSH) ---${C_RESET}"

    if mux_enabled; then
        mux_load_conf
        echo -e "\n${C_YELLOW}ℹ️ The port multiplexer is active: the WebSocket proxy is part of it and already works on${C_RESET}"
        echo -e "${C_YELLOW}   plain port(s) $MUX_PLAIN_PORTS and TLS port(s) $MUX_TLS_PORTS. Use the Port Multiplexer menu to change it.${C_RESET}"
        return
    fi

    if [ -f "$WS_SERVICE_FILE" ]; then
        echo -e "\n${C_YELLOW}ℹ️ WebSocket proxy is already installed.${C_RESET}"
        echo -e "   Port(s): ${C_YELLOW}$(_cfg_get "$WS_CONFIG_FILE" WS_PORTS)${C_RESET}  ->  SSH port ${C_YELLOW}$(_cfg_get "$WS_CONFIG_FILE" WS_TARGET_PORT)${C_RESET}"
        read -p "👉 Do you want to reinstall/reconfigure? (y/n): " confirm_reinstall
        if [[ "$confirm_reinstall" != "y" && "$confirm_reinstall" != "Y" ]]; then return; fi
    fi

    if ! command -v python3 &>/dev/null; then
        echo -e "\n${C_BLUE}📦 Installing python3...${C_RESET}"
        ff_pkg_install python3 || { echo -e "${C_RED}❌ Failed to install python3.${C_RESET}"; return; }
    fi
    if ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 5) else 1)' 2>/dev/null; then
        echo -e "${C_RED}❌ Python 3.5 or newer is required.${C_RESET}"
        return
    fi
    local py_bin
    py_bin=$(command -v python3)

    local ports ssh_port default_ssh
    default_ssh=$(detect_ssh_port)
    read -p "👉 Enter WebSocket port(s) (e.g. 80 or 80 8080) [80]: " ports
    ports=${ports:-80}
    read -p "👉 SSH port to forward to [$default_ssh]: " ssh_port
    ssh_port=${ssh_port:-$default_ssh}

    _valid_port "$ssh_port" || { echo -e "\n${C_RED}❌ Invalid SSH port: $ssh_port${C_RESET}"; return; }
    local -a port_array=()
    local port
    for port in $ports; do
        if ! _valid_port "$port"; then
            echo -e "\n${C_RED}❌ Invalid port number: $port. Aborting.${C_RESET}"
            return
        fi
        port_array+=("$port")
    done
    (( ${#port_array[@]} > 0 )) || { echo -e "\n${C_RED}❌ No port given.${C_RESET}"; return; }

    # Free our own ports first when reinstalling
    systemctl stop "$WS_SERVICE_NAME" >/dev/null 2>&1

    for port in "${port_array[@]}"; do
        check_and_free_ports "$port" || return
        check_and_open_firewall_port "$port" tcp || return
    done

    echo -e "\n${C_GREEN}📝 Installing WebSocket proxy script...${C_RESET}"
    write_websocket_script

    local port_csv
    port_csv=$(IFS=,; echo "${port_array[*]}")

    echo -e "${C_GREEN}📝 Creating systemd service...${C_RESET}"
    cat > "$WS_SERVICE_FILE" <<EOF
[Unit]
Description=visibleTech WebSocket Proxy
After=network.target

[Service]
Type=simple
User=root
ExecStart=$py_bin $WS_SCRIPT --ports $port_csv --target 127.0.0.1:$ssh_port
Restart=always
RestartSec=2
LimitNOFILE=1048576
TasksMax=infinity
Nice=-5

[Install]
WantedBy=multi-user.target
EOF

    mkdir -p "$DB_DIR"
    cat > "$WS_CONFIG_FILE" <<EOF
WS_PORTS="${port_array[*]}"
WS_TARGET_PORT="$ssh_port"
EOF

    systemctl daemon-reload
    systemctl enable "$WS_SERVICE_NAME" >/dev/null 2>&1
    systemctl restart "$WS_SERVICE_NAME"
    sleep 2

    if systemctl is-active --quiet "$WS_SERVICE_NAME"; then
        echo -e "\n${C_GREEN}✅ SUCCESS: WebSocket proxy is active.${C_RESET}"
        echo -e "   • Listening on port(s): ${C_YELLOW}${port_array[*]}${C_RESET}"
        echo -e "   • Forwarding to SSH:    ${C_YELLOW}127.0.0.1:$ssh_port${C_RESET}"
        echo -e "   • Payload example:      ${C_WHITE}GET / HTTP/1.1[crlf]Host: [host][crlf]Upgrade: websocket[crlf][crlf]${C_RESET}"
    else
        echo -e "\n${C_RED}❌ ERROR: WebSocket proxy failed to start.${C_RESET}"
        echo -e "${C_YELLOW}ℹ️ Last 15 lines of the service log:${C_RESET}"
        journalctl -u "$WS_SERVICE_NAME" -n 15 --no-pager
    fi
}

uninstall_websocket() {
    echo -e "\n${C_BOLD}${C_PURPLE}--- 🗑️ Uninstalling WebSocket Proxy ---${C_RESET}"
    if mux_enabled; then
        echo -e "${C_YELLOW}ℹ️ The WebSocket proxy is used by the port multiplexer. Disable the multiplexer first.${C_RESET}"
        return
    fi
    if [ ! -f "$WS_SERVICE_FILE" ] && [ ! -f "$WS_SCRIPT" ]; then
        echo -e "${C_YELLOW}ℹ️ WebSocket proxy is not installed, skipping.${C_RESET}"
        return
    fi
    if [[ "$(_cfg_get "$STUNNEL_INFO_FILE" ST_TARGET)" == WebSocket* ]]; then
        echo -e "${C_YELLOW}⚠️ Stunnel is forwarding to the WebSocket proxy. Reinstall Stunnel (option 9) and pick SSH as the target afterwards.${C_RESET}"
    fi
    echo -e "${C_GREEN}🛑 Stopping and disabling WebSocket proxy...${C_RESET}"
    systemctl stop "$WS_SERVICE_NAME" >/dev/null 2>&1
    systemctl disable "$WS_SERVICE_NAME" >/dev/null 2>&1
    rm -f "$WS_SERVICE_FILE" "$WS_SCRIPT" "$WS_CONFIG_FILE"
    systemctl daemon-reload
    echo -e "${C_GREEN}✅ WebSocket proxy has been uninstalled.${C_RESET}"
}

# --- Stunnel (SSL/TLS) -------------------------------------------------

generate_self_signed_cert() {
    local common_name="$1"
    mkdir -p "$SSL_CERT_DIR"
    echo -e "\n${C_GREEN}🔐 Generating a self-signed certificate...${C_RESET}"
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
        -keyout "$SSL_CERT_KEY_FILE" \
        -out "$SSL_CERT_CHAIN_FILE" \
        -subj "/CN=$common_name" \
        >/dev/null 2>&1 || {
            echo -e "${C_RED}❌ Failed to generate the self-signed certificate.${C_RESET}"
            return 1
        }
    chmod 644 "$SSL_CERT_CHAIN_FILE"
    chmod 600 "$SSL_CERT_KEY_FILE"
    ST_CERT_MODE="self-signed"; ST_CERT_DOMAIN="$common_name"; ST_CERT_EMAIL=""
    echo -e "${C_GREEN}✅ Certificate created for ${C_YELLOW}$common_name${C_RESET}"
    return 0
}

obtain_certbot_cert() {   # pauses the port multiplexer (it owns port 80) while Certbot validates
    local mux_was_active=0 rc
    if mux_enabled && systemctl is-active --quiet "$MUX_SERVICE_NAME"; then
        mux_was_active=1
        echo -e "\n${C_BLUE}🛑 Pausing the port multiplexer for Certbot validation...${C_RESET}"
        systemctl stop "$MUX_SERVICE_NAME" >/dev/null 2>&1
        sleep 1
    fi
    _obtain_certbot_cert_inner "$@"; rc=$?
    if mux_enabled; then
        mux_build_pem >/dev/null 2>&1
        [[ "$mux_was_active" -eq 1 ]] && systemctl start "$MUX_SERVICE_NAME" >/dev/null 2>&1
    fi
    return $rc
}

_obtain_certbot_cert_inner() {
    local domain_name="$1"
    local email="$2"
    local ws_was_active=0

    mkdir -p "$SSL_CERT_DIR"
    _install_certbot || return 1

    if systemctl is-active --quiet "$WS_SERVICE_NAME"; then
        ws_was_active=1
        echo -e "\n${C_BLUE}🛑 Pausing WebSocket proxy for Certbot validation...${C_RESET}"
        systemctl stop "$WS_SERVICE_NAME" >/dev/null 2>&1
        sleep 1
    fi

    check_and_free_ports 80 || {
        [[ "$ws_was_active" -eq 1 ]] && systemctl start "$WS_SERVICE_NAME" >/dev/null 2>&1
        return 1
    }
    check_and_open_firewall_port 80 tcp

    echo -e "\n${C_BLUE}🚀 Requesting a Certbot certificate for ${C_YELLOW}$domain_name${C_RESET}"
    certbot certonly --standalone -d "$domain_name" --non-interactive --agree-tos -m "$email"
    local rc=$?
    [[ "$ws_was_active" -eq 1 ]] && systemctl start "$WS_SERVICE_NAME" >/dev/null 2>&1
    if [ $rc -ne 0 ]; then
        echo -e "\n${C_RED}❌ Certbot failed to obtain a certificate.${C_RESET}"
        echo -e "${C_YELLOW}ℹ️ Make sure the domain points to this server and port 80 is reachable.${C_RESET}"
        return 1
    fi

    local certbot_chain="/etc/letsencrypt/live/$domain_name/fullchain.pem"
    local certbot_key="/etc/letsencrypt/live/$domain_name/privkey.pem"
    if [ ! -f "$certbot_chain" ] || [ ! -f "$certbot_key" ]; then
        echo -e "\n${C_RED}❌ Certbot completed, but the certificate files were not found.${C_RESET}"
        return 1
    fi

    cp "$certbot_chain" "$SSL_CERT_CHAIN_FILE"
    cp "$certbot_key" "$SSL_CERT_KEY_FILE"
    chmod 644 "$SSL_CERT_CHAIN_FILE"
    chmod 600 "$SSL_CERT_KEY_FILE"

    # Keep the copied certificate fresh when Certbot renews it
    mkdir -p "$(dirname "$STUNNEL_RENEW_HOOK")"
    cat > "$STUNNEL_RENEW_HOOK" <<EOF
#!/bin/bash
if [ "\$RENEWED_LINEAGE" = "/etc/letsencrypt/live/$domain_name" ]; then
    cp "\$RENEWED_LINEAGE/fullchain.pem" "$SSL_CERT_CHAIN_FILE"
    cp "\$RENEWED_LINEAGE/privkey.pem" "$SSL_CERT_KEY_FILE"
    chmod 644 "$SSL_CERT_CHAIN_FILE"
    chmod 600 "$SSL_CERT_KEY_FILE"
    systemctl restart $STUNNEL_SERVICE_NAME 2>/dev/null
fi
EOF
    chmod 755 "$STUNNEL_RENEW_HOOK"

    ST_CERT_MODE="certbot"; ST_CERT_DOMAIN="$domain_name"; ST_CERT_EMAIL="$email"
    echo -e "${C_GREEN}✅ Certbot certificate copied into ${C_YELLOW}$SSL_CERT_DIR${C_RESET}"
    return 0
}

select_stunnel_certificate() {
    local preferred_host cert_choice
    local has_existing_cert=false

    preferred_host=$(detect_preferred_host)
    [[ -z "$preferred_host" ]] && preferred_host="visibleTech.local"

    if [ -s "$SSL_CERT_CHAIN_FILE" ] && [ -s "$SSL_CERT_KEY_FILE" ]; then
        has_existing_cert=true
    fi

    echo -e "\n${C_BOLD}${C_PURPLE}--- 🔐 TLS Certificate ---${C_RESET}"
    if $has_existing_cert; then
        ST_CERT_MODE=$(_cfg_get "$STUNNEL_INFO_FILE" ST_CERT_MODE)
        ST_CERT_DOMAIN=$(_cfg_get "$STUNNEL_INFO_FILE" ST_CERT_DOMAIN)
        ST_CERT_EMAIL=$(_cfg_get "$STUNNEL_INFO_FILE" ST_CERT_EMAIL)
        [[ -z "$ST_CERT_MODE" ]] && ST_CERT_MODE="existing"
        printf "  ${C_CHOICE}[ 1]${C_RESET} %s\n" "Reuse existing certificate (${ST_CERT_MODE}${ST_CERT_DOMAIN:+ - $ST_CERT_DOMAIN})"
        printf "  ${C_CHOICE}[ 2]${C_RESET} %s\n" "Replace with a new self-signed certificate"
        printf "  ${C_CHOICE}[ 3]${C_RESET} %s\n" "Replace with a Let's Encrypt (Certbot) certificate"
    else
        printf "  ${C_CHOICE}[ 1]${C_RESET} %s\n" "Generate a self-signed certificate"
        printf "  ${C_CHOICE}[ 2]${C_RESET} %s\n" "Use a Let's Encrypt (Certbot) certificate"
    fi
    echo
    read -p "👉 Enter choice [1]: " cert_choice
    cert_choice=${cert_choice:-1}

    local want=""
    if $has_existing_cert; then
        case "$cert_choice" in
            1) echo -e "${C_GREEN}✅ Reusing the existing certificate.${C_RESET}"; return 0 ;;
            2) want="self" ;;
            3) want="certbot" ;;
            *) echo -e "${C_RED}❌ Invalid option.${C_RESET}"; return 1 ;;
        esac
    else
        case "$cert_choice" in
            1) want="self" ;;
            2) want="certbot" ;;
            *) echo -e "${C_RED}❌ Invalid option.${C_RESET}"; return 1 ;;
        esac
    fi

    if [[ "$want" == "self" ]]; then
        local common_name
        read -p "👉 Enter the certificate Common Name / SNI label [$preferred_host]: " common_name
        common_name=${common_name:-$preferred_host}
        generate_self_signed_cert "$common_name"
        return $?
    fi

    local default_domain="" domain_name email
    if ! _is_valid_ipv4 "$preferred_host"; then default_domain="$preferred_host"; fi
    if [[ -n "$default_domain" ]]; then
        read -p "👉 Enter your domain name [$default_domain]: " domain_name
        domain_name=${domain_name:-$default_domain}
    else
        read -p "👉 Enter your domain name (e.g. vpn.example.com): " domain_name
    fi
    if [[ -z "$domain_name" ]]; then
        echo -e "${C_RED}❌ Domain name cannot be empty.${C_RESET}"; return 1
    fi
    if _is_valid_ipv4 "$domain_name"; then
        echo -e "${C_RED}❌ Certbot requires a real domain name, not a raw IP address.${C_RESET}"; return 1
    fi
    read -p "👉 Enter your email for Let's Encrypt [${ST_CERT_EMAIL}]: " email
    email=${email:-$ST_CERT_EMAIL}
    if [[ -z "$email" ]]; then
        echo -e "${C_RED}❌ Email cannot be empty.${C_RESET}"; return 1
    fi
    obtain_certbot_cert "$domain_name" "$email"
}

install_stunnel() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🔒 Installing Stunnel (SSL/TLS Tunnel) ---${C_RESET}"

    local mux_on=false
    if mux_enabled; then
        mux_on=true
        mux_load_conf
        echo -e "\n${C_YELLOW}ℹ️ The port multiplexer is active (plain: $MUX_PLAIN_PORTS | TLS: $MUX_TLS_PORTS).${C_RESET}"
        echo -e "${C_YELLOW}   Stunnel will be installed as an extra listener on a DIFFERENT port; the multiplexer keeps its ports.${C_RESET}"
    fi

    if [ -f "$STUNNEL_SERVICE_FILE" ]; then
        echo -e "\n${C_YELLOW}ℹ️ Stunnel is already installed.${C_RESET}"
        echo -e "   TLS port: ${C_YELLOW}$(_cfg_get "$STUNNEL_INFO_FILE" ST_PORT)${C_RESET}  ->  ${C_YELLOW}$(_cfg_get "$STUNNEL_INFO_FILE" ST_TARGET)${C_RESET}"
        read -p "👉 Do you want to reinstall/reconfigure? (y/n): " confirm_reinstall
        if [[ "$confirm_reinstall" != "y" && "$confirm_reinstall" != "Y" ]]; then return; fi
    fi

    echo -e "\n${C_BLUE}📦 Installing stunnel4 and openssl...${C_RESET}"
    ff_pkg_install stunnel4 openssl || {
        echo -e "${C_RED}❌ Failed to install stunnel4.${C_RESET}"
        return
    }
    local stunnel_bin
    stunnel_bin=$(command -v stunnel4 || command -v stunnel)
    if [[ -z "$stunnel_bin" ]]; then
        echo -e "${C_RED}❌ stunnel binary not found after installation.${C_RESET}"
        return
    fi

    local st_port st_default=443 mp
    $mux_on && st_default=8443
    read -p "👉 Enter the TLS port for Stunnel [$st_default]: " st_port
    st_port=${st_port:-$st_default}
    _valid_port "$st_port" || { echo -e "\n${C_RED}❌ Invalid port: $st_port${C_RESET}"; return; }
    if $mux_on; then
        for mp in $MUX_PLAIN_PORTS $MUX_TLS_PORTS $MUX_WS_PORT $MUX_V2_PORT $MUX_V2G_PORT $MUX_SSH_PORT; do
            if [[ "$st_port" == "$mp" ]]; then
                echo -e "\n${C_RED}❌ Port $st_port is used by the multiplexer / SSH. Pick another port for Stunnel.${C_RESET}"
                return
            fi
        done
    fi

    local ssh_port ws_first_port target_mode target_label target_port
    ssh_port=$(detect_ssh_port)
    ws_first_port=$(_cfg_get "$WS_CONFIG_FILE" WS_PORTS | awk '{print $1}')
    # with the multiplexer on, the WebSocket proxy lives on loopback only
    $mux_on && ws_first_port="$MUX_WS_PORT"

    echo -e "\n${C_CYAN}Where should Stunnel forward decrypted traffic?${C_RESET}"
    printf "  ${C_CHOICE}[ 1]${C_RESET} %s\n" "SSH directly (127.0.0.1:${ssh_port})  - SSL/TLS + SNI"
    if [[ -n "$ws_first_port" ]] && systemctl is-active --quiet "$WS_SERVICE_NAME"; then
        printf "  ${C_CHOICE}[ 2]${C_RESET} %s\n" "WebSocket proxy (127.0.0.1:${ws_first_port}) - SSL + WebSocket payload"
    else
        printf "  ${C_CHOICE}[ 2]${C_RESET} %s\n" "WebSocket proxy ${C_DIM}(install the WebSocket proxy first)${C_RESET}"
    fi
    read -p "👉 Enter choice [1]: " target_mode
    target_mode=${target_mode:-1}
    case "$target_mode" in
        1) target_port="$ssh_port"; target_label="SSH" ;;
        2)
            if [[ -z "$ws_first_port" ]] || ! systemctl is-active --quiet "$WS_SERVICE_NAME"; then
                echo -e "\n${C_RED}❌ The WebSocket proxy is not running. Install it first (Protocol Manager option 5).${C_RESET}"
                return
            fi
            target_port="$ws_first_port"; target_label="WebSocket"
            ;;
        *) echo -e "\n${C_RED}❌ Invalid option.${C_RESET}"; return ;;
    esac

    # Free our own port first when reinstalling
    systemctl stop "$STUNNEL_SERVICE_NAME" >/dev/null 2>&1
    check_and_free_ports "$st_port" || return
    check_and_open_firewall_port "$st_port" tcp || return

    ST_CERT_MODE=""; ST_CERT_DOMAIN=""; ST_CERT_EMAIL=""
    mkdir -p "$DB_DIR" "$SSL_CERT_DIR" "$STUNNEL_DIR"
    select_stunnel_certificate || return

    echo -e "\n${C_GREEN}📝 Writing Stunnel configuration...${C_RESET}"
    cat > "$STUNNEL_CONF" <<EOF
; visibleTech Stunnel configuration
foreground = yes
pid =
cert = $SSL_CERT_CHAIN_FILE
key = $SSL_CERT_KEY_FILE
socket = l:TCP_NODELAY=1
socket = r:TCP_NODELAY=1
TIMEOUTidle = 86400

[ssh-tls]
accept = $st_port
connect = 127.0.0.1:$target_port
EOF
    chmod 600 "$STUNNEL_CONF"

    echo -e "${C_GREEN}📝 Creating systemd service...${C_RESET}"
    cat > "$STUNNEL_SERVICE_FILE" <<EOF
[Unit]
Description=visibleTech Stunnel (SSL/TLS tunnel)
After=network.target

[Service]
Type=simple
User=root
ExecStart=$stunnel_bin $STUNNEL_CONF
Restart=always
RestartSec=2
LimitNOFILE=65535

[Install]
WantedBy=multi-user.target
EOF

    cat > "$STUNNEL_INFO_FILE" <<EOF
ST_PORT="$st_port"
ST_TARGET="$target_label 127.0.0.1:$target_port"
ST_CERT_MODE="$ST_CERT_MODE"
ST_CERT_DOMAIN="$ST_CERT_DOMAIN"
ST_CERT_EMAIL="$ST_CERT_EMAIL"
ST_EXTRA="$($mux_on && echo yes || echo no)"
EOF

    # Older Debian/Ubuntu init scripts only start stunnel when ENABLED=1
    [ -f /etc/default/stunnel4 ] && sed -i 's/^ENABLED=.*/ENABLED=1/' /etc/default/stunnel4 2>/dev/null

    # on a multiplexer host this stunnel is an extra listener: it must not be paused by the multiplexer
    local st_dropin; st_dropin=$(_mux_dropin_file "$STUNNEL_SERVICE_NAME")
    if [[ -f "$st_dropin" ]]; then rm -f "$st_dropin"; rmdir "$(dirname "$st_dropin")" 2>/dev/null; fi

    systemctl daemon-reload
    systemctl enable "$STUNNEL_SERVICE_NAME" >/dev/null 2>&1
    systemctl restart "$STUNNEL_SERVICE_NAME"
    sleep 2

    if systemctl is-active --quiet "$STUNNEL_SERVICE_NAME"; then
        echo -e "\n${C_GREEN}✅ SUCCESS: Stunnel is active.${C_RESET}"
        echo -e "   • TLS port:     ${C_YELLOW}$st_port${C_RESET}"
        echo -e "   • Forwards to:  ${C_YELLOW}$target_label (127.0.0.1:$target_port)${C_RESET}"
        echo -e "   • Certificate:  ${C_YELLOW}${ST_CERT_MODE}${ST_CERT_DOMAIN:+ - $ST_CERT_DOMAIN}${C_RESET}"
    else
        echo -e "\n${C_RED}❌ ERROR: Stunnel failed to start.${C_RESET}"
        echo -e "${C_YELLOW}ℹ️ Last 15 lines of the service log:${C_RESET}"
        journalctl -u "$STUNNEL_SERVICE_NAME" -n 15 --no-pager
    fi
}

uninstall_stunnel() {
    echo -e "\n${C_BOLD}${C_PURPLE}--- 🗑️ Uninstalling Stunnel ---${C_RESET}"
    if [ ! -f "$STUNNEL_SERVICE_FILE" ] && [ ! -f "$STUNNEL_CONF" ]; then
        echo -e "${C_YELLOW}ℹ️ Stunnel is not installed, skipping.${C_RESET}"
        return
    fi
    echo -e "${C_GREEN}🛑 Stopping and disabling Stunnel...${C_RESET}"
    systemctl stop "$STUNNEL_SERVICE_NAME" >/dev/null 2>&1
    systemctl disable "$STUNNEL_SERVICE_NAME" >/dev/null 2>&1
    rm -f "$STUNNEL_SERVICE_FILE" "$STUNNEL_RENEW_HOOK" "$(_mux_dropin_file "$STUNNEL_SERVICE_NAME")"
    rmdir "$(dirname "$(_mux_dropin_file "$STUNNEL_SERVICE_NAME")")" 2>/dev/null
    rm -rf "$STUNNEL_DIR"
    rm -f "$STUNNEL_INFO_FILE"
    systemctl daemon-reload

    local delete_cert="n" purge_pkg="n"
    if [[ "$UNINSTALL_MODE" == "silent" ]]; then
        delete_cert="y"; purge_pkg="y"
    else
        if [ -f "$SSL_CERT_CHAIN_FILE" ] || [ -f "$SSL_CERT_KEY_FILE" ]; then
            read -p "👉 Delete the TLS certificate too? (y/n): " delete_cert
        fi
        read -p "👉 Also remove the stunnel4 package? (y/n): " purge_pkg
    fi
    if [[ "$delete_cert" == "y" || "$delete_cert" == "Y" ]]; then
        rm -f "$SSL_CERT_CHAIN_FILE" "$SSL_CERT_KEY_FILE"
        echo -e "${C_GREEN}🗑️ Certificate files removed.${C_RESET}"
    fi
    if [[ "$purge_pkg" == "y" || "$purge_pkg" == "Y" ]]; then
        ff_pkg_purge stunnel4 >/dev/null 2>&1
        ff_pkg_autoremove
        echo -e "${C_GREEN}🗑️ stunnel4 package removed.${C_RESET}"
    fi
    echo -e "${C_GREEN}✅ Stunnel has been uninstalled.${C_RESET}"
}

# --- Shared info / management menu ---------------------------------------

print_tunnel_endpoints() {
    local host="$1"
    if mux_enabled; then
        mux_print_endpoints "$host"
        return
    fi
    if systemctl is-active --quiet "$WS_SERVICE_NAME"; then
        local ws_ports
        ws_ports=$(_cfg_get "$WS_CONFIG_FILE" WS_PORTS)
        echo -e "\n🔹 ${C_BOLD}WebSocket (HTTP Upgrade -> SSH)${C_RESET}:"
        echo -e "   • Host: $host"
        echo -e "   • Port(s): ${ws_ports:-80}"
        echo -e "   • Payload: GET / HTTP/1.1[crlf]Host: [host][crlf]Upgrade: websocket[crlf][crlf]"
    fi
    if systemctl is-active --quiet "$STUNNEL_SERVICE_NAME"; then
        local st_port st_target
        st_port=$(_cfg_get "$STUNNEL_INFO_FILE" ST_PORT)
        st_target=$(_cfg_get "$STUNNEL_INFO_FILE" ST_TARGET)
        echo -e "\n🔹 ${C_BOLD}SSL/TLS (Stunnel)${C_RESET}:"
        echo -e "   • Host: $host"
        echo -e "   • Port: ${st_port:-443}"
        echo -e "   • SNI (BugHost): $host (or your preferred SNI)"
        echo -e "   • Forwards to: ${st_target:-SSH}"
    fi
}

# ====================================================================
# --- Port Multiplexer: SSH + WebSocket + Stunnel (TLS) + V2Ray on shared ports ---
# ====================================================================
# HAProxy owns the public ports (normally 80 and 443). It reads the first bytes of every
# connection and hands the connection to the right backend:
#   "SSH-..."                     -> sshd                    (plain SSH, SSL tunnel / stunnel style)
#   HTTP request to a V2Ray path  -> Xray WS / gRPC          (VMess / VLESS / Trojan)
#   any other HTTP / payload      -> WebSocket proxy -> sshd (HTTP Upgrade payloads)
# TLS ports are decrypted by HAProxy first, so SSL tunnels, WebSocket payloads and
# V2Ray WS/gRPC can all use the same TLS port. The real client IP is passed on to
# Xray (X-Forwarded-For) so the V2Ray device limit keeps working.

mux_enabled() { [[ -f "$MUX_CONF" ]]; }

mux_load_conf() {
    MUX_PLAIN_PORTS=$(_cfg_get "$MUX_CONF" MUX_PLAIN_PORTS)
    MUX_TLS_PORTS=$(_cfg_get "$MUX_CONF" MUX_TLS_PORTS)
    MUX_DELAY=$(_cfg_get "$MUX_CONF" MUX_DELAY)
    MUX_SSH_PORT=$(_cfg_get "$MUX_CONF" MUX_SSH_PORT)
    MUX_PLAIN_PORTS=${MUX_PLAIN_PORTS:-80}
    MUX_TLS_PORTS=${MUX_TLS_PORTS:-443}
    MUX_DELAY=${MUX_DELAY:-1}
    MUX_SSH_PORT=${MUX_SSH_PORT:-$(detect_ssh_port)}
}

mux_haproxy_major() {
    local bin v
    bin=$(command -v haproxy) || { echo 0; return; }
    v=$("$bin" -v 2>/dev/null | head -n 1 | grep -oE '[0-9]+\.[0-9]+' | head -n 1)
    v=${v%%.*}
    echo "${v:-0}"
}

# proto  ws-path  grpc-service  ws-port  grpc-port   (read from the V2Ray manager, with fallback)
mux_v2_table() {
    local out=""
    if [[ -f "$V2_MANAGER" ]] && command -v python3 &>/dev/null; then
        out=$(FFV2_DIR="$V2_DIR" NO_COLOR=1 python3 - "$V2_MANAGER" 2>/dev/null <<'PYEOF'
import sys, importlib.util
spec = importlib.util.spec_from_file_location("ffv2m", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
for p in m.PROTO_ORDER:
    d = m.PROTOS[p]
    print(p, d['path'], d['grpc'], d['port'], d['gport'])
PYEOF
)
    fi
    if [[ -z "$out" ]]; then
        out=$'vmess /vmess vmess-grpc 10001 10011\nvless /vless vless-grpc 10002 10012\ntrojan /trojan-ws trojan-grpc 10003 10013\nshadowsocks /ss-ws ss-grpc 10004 10014'
    fi
    echo "$out"
}

mux_xhttp_table() {   # one line per protocol with an XHTTP door: proto service-path port (empty = XHTTP off / old manager)
    if [[ -f "$V2_MANAGER" ]] && command -v python3 &>/dev/null; then
        FFV2_DIR="$V2_DIR" NO_COLOR=1 python3 - "$V2_MANAGER" 2>/dev/null <<'PYEOF'
import sys, importlib.util
spec = importlib.util.spec_from_file_location("ffv2m", sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
if hasattr(m, 'xhttp_on') and m.xhttp_on(m.load_settings()):
    for p in m.PROTO_ORDER:
        d = m.PROTOS[p]
        if d.get('xhttp'):
            print(p, d['xhttp'], d['xport'])
PYEOF
    fi
}

mux_write_config() {   # $1 = file to write (uses the MUX_* variables)
    local out="$1" hp_major grpc_ok=false has_v2=false v6=false
    hp_major=$(mux_haproxy_major)
    (( hp_major >= 2 )) && grpc_ok=true
    v2ray_installed && has_v2=true
    [[ -e /proc/net/if_inet6 ]] && v6=true

    local pre="0.0.0.0" opt=""
    if $v6; then pre="::"; opt=" v4v6"; fi
    local alpn="http/1.1"
    $grpc_ok && alpn="h2,http/1.1"

    local -a rows=() xrows=()
    local alt="" row proto wpath gsvc wport gport p xrow xproto xsvc xport
    # custom WebSocket path lists, written by the V2Ray manager (placeholders when empty)
    mkdir -p "$V2_DIR"
    [[ -f "$V2_DIR/mux-ws-regex.txt" ]] || printf '^$\n' > "$V2_DIR/mux-ws-regex.txt"
    for p in vmess vless trojan shadowsocks; do
        [[ -f "$V2_DIR/mux-path-$p.txt" ]] || printf '/.ff-none\n' > "$V2_DIR/mux-path-$p.txt"
    done
    if $has_v2; then
        mapfile -t rows < <(mux_v2_table)
        for row in "${rows[@]}"; do
            read -r proto wpath gsvc wport gport <<< "$row"
            alt+="${alt:+|}${wpath#/}|${gsvc}"
        done
    fi

    $has_v2 && mapfile -t xrows < <(mux_xhttp_table)

    # performance tuning: threads for TLS work, short handshake timeouts, tunnels stay open for long
    local nt=1 cpus dly ct
    cpus=$(nproc 2>/dev/null || echo 1); [[ "$cpus" =~ ^[0-9]+$ ]] || cpus=1
    if (( hp_major >= 2 && cpus > 1 )); then nt=$(( cpus > 4 ? 4 : cpus )); fi
    dly=${MUX_DELAY%%.*}; [[ "$dly" =~ ^[0-9]+$ ]] || dly=3
    ct=$(( dly + 30 ))

    {
        echo "# generated by the visibleTech port multiplexer - do not edit, changes are overwritten"
        echo "global"
        echo "    maxconn 100000"
        (( nt > 1 )) && echo "    nbthread $nt"
        cat <<EOF
    tune.ssl.cachesize 100000
    tune.ssl.lifetime 3600

defaults
    mode tcp
    timeout connect 5s
    timeout client 1h
    timeout server 1h
    timeout tunnel 12h
    timeout client-fin 20s
    timeout server-fin 20s
    option clitcpka
    option srvtcpka

frontend ft_mux
    mode tcp
    timeout client ${ct}s
EOF
        for p in $MUX_PLAIN_PORTS; do echo "    bind ${pre}:${p}${opt}"; done
        for p in $MUX_TLS_PORTS; do echo "    bind ${pre}:${p}${opt} ssl crt $MUX_PEM alpn $alpn"; done
        cat <<EOF
    tcp-request inspect-delay ${MUX_DELAY}s
    acl is_ssh req.payload(0,4) -m bin 5353482d
    acl is_http req.payload(0,0) -i -m reg ^[a-z]+[[:space:]]+[^[:space:]]+[[:space:]]+http/
    acl has_data req.len gt 0
EOF
        if $has_v2; then
            echo "    acl is_v2ws req.payload(0,0) -i -m reg ^[a-z]+[[:space:]]+/($alt)"
            echo "    acl is_v2custom req.payload(0,0) -i -m reg -f $V2_DIR/mux-ws-regex.txt"
            echo "    acl is_upgrade req.payload(0,0) -i -m reg [[:cntrl:]][[:space:]]*(upgrade[[:space:]]*:|connection[[:space:]]*:[^[:cntrl:]]*upgrade)"
            echo "    acl is_browser req.payload(0,0) -i -m reg [[:cntrl:]]user-agent[[:space:]]*:[[:space:]]*mozilla"
            $grpc_ok && echo "    acl is_h2 req.payload(0,14) -m bin 505249202a20485454502f322e30"
            # Imperva connecting to a plain port: never wait / never fall back to SSH, hand it to the HTTP stage
            echo "    acl from_cdn src $MUX_CDN_RANGES"
            echo "    acl on_plain_port dst_port $MUX_PLAIN_PORTS"
            echo "    tcp-request content accept if from_cdn on_plain_port"
        fi
        cat <<EOF
    tcp-request content accept if is_ssh
    tcp-request content accept if is_http
    use_backend be_ssh if is_ssh
EOF
        if $has_v2; then
            $grpc_ok && echo "    use_backend be_v2_grpc if is_h2"
            echo "    use_backend be_v2_ws if from_cdn on_plain_port"
            echo "    use_backend be_v2_ws if is_v2ws"
            echo "    use_backend be_v2_ws if is_v2custom"
            echo "    use_backend be_v2_ws if is_http is_browser !is_upgrade"
        fi
        cat <<EOF
    use_backend be_ws_ssh if has_data
    default_backend be_ssh

backend be_ssh
    mode tcp
    server ssh 127.0.0.1:${MUX_SSH_PORT}

backend be_ws_ssh
    mode tcp
    server ws 127.0.0.1:${MUX_WS_PORT}
EOF
        if $has_v2; then
            cat <<EOF

# ---- V2Ray: second stage in HTTP mode so the real client IP reaches Xray (X-Forwarded-For)
backend be_v2_ws
    mode tcp
    server v2ws 127.0.0.1:${MUX_V2_PORT} send-proxy-v2

frontend ft_v2_ws
    mode http
    bind 127.0.0.1:${MUX_V2_PORT} accept-proxy
    timeout http-request 30s
    timeout http-keep-alive 5m
    option forwardfor
    http-request set-header X-Real-IP %[src]
EOF
            for row in "${rows[@]}"; do      # custom path -> the protocol's own path (same as nginx 'rewrite')
                read -r proto wpath gsvc wport gport <<< "$row"
                echo "    http-request set-path ${wpath} if { path -f $V2_DIR/mux-path-${proto}.txt }"
            done
            for xrow in "${xrows[@]}"; do     # XHTTP first: '/vless' is a prefix of '/vless-xhttp'
                [[ -n "$xrow" ]] || continue
                read -r xproto xsvc xport <<< "$xrow"
                echo "    use_backend be_xray_${xproto}_xhttp if { path_beg /${xsvc} }"
            done
            for row in "${rows[@]}"; do
                read -r proto wpath gsvc wport gport <<< "$row"
                echo "    use_backend be_xray_${proto}_ws if { path_beg ${wpath} }"
            done
            # Imperva (CDN) traffic on the plain port lands in this HTTP stage: SSH WebSocket payloads
            # (any "Upgrade:" request that is not a V2Ray path) must reach the SSH WebSocket proxy, not the decoy site
            echo "    use_backend be_ws_ssh_http if { hdr(upgrade) -m found }"
            echo "    default_backend be_decoy"
            if $grpc_ok; then
                cat <<EOF

backend be_v2_grpc
    mode tcp
    server v2grpc 127.0.0.1:${MUX_V2G_PORT} send-proxy-v2

frontend ft_v2_grpc
    mode http
    bind 127.0.0.1:${MUX_V2G_PORT} accept-proxy proto h2
    option forwardfor
    http-request set-header X-Real-IP %[src]
EOF
                for row in "${rows[@]}"; do
                    read -r proto wpath gsvc wport gport <<< "$row"
                    echo "    use_backend be_xray_${proto}_grpc if { path_beg /${gsvc}/ }"
                done
                for xrow in "${xrows[@]}"; do
                    [[ -n "$xrow" ]] || continue
                    read -r xproto xsvc xport <<< "$xrow"
                    echo "    use_backend be_xray_${xproto}_xhttp_h2 if { path_beg /${xsvc} }"
                done
                echo "    default_backend be_decoy"
            fi
            echo
            for row in "${rows[@]}"; do
                read -r proto wpath gsvc wport gport <<< "$row"
                printf 'backend be_xray_%s_ws\n    mode http\n    server xray 127.0.0.1:%s\n\n' "$proto" "$wport"
                if $grpc_ok; then
                    printf 'backend be_xray_%s_grpc\n    mode http\n    server xray 127.0.0.1:%s proto h2\n\n' "$proto" "$gport"
                fi
            done
            for xrow in "${xrows[@]}"; do
                [[ -n "$xrow" ]] || continue
                read -r xproto xsvc xport <<< "$xrow"
                printf 'backend be_xray_%s_xhttp\n    mode http\n    server xray 127.0.0.1:%s\n\n' "$xproto" "$xport"
                if $grpc_ok; then
                    printf 'backend be_xray_%s_xhttp_h2\n    mode http\n    server xray 127.0.0.1:%s proto h2\n\n' "$xproto" "$xport"
                fi
            done
            cat <<EOF
backend be_ws_ssh_http
    mode http
    server ws 127.0.0.1:${MUX_WS_PORT}

backend be_decoy
    mode http
    server decoy 127.0.0.1:${MUX_DECOY_PORT}

backend be_http_404
    mode http
    http-request deny deny_status 404
EOF
        fi
    } > "$out"
}

_mux_dropin_file() { echo "/etc/systemd/system/$1.service.d/zz-visibleTech-mux.conf"; }

mux_set_dummy() {   # the service becomes a harmless placeholder while the multiplexer owns the ports
    local f; f=$(_mux_dropin_file "$1")
    mkdir -p "$(dirname "$f")"
    cat > "$f" <<EOF
# managed by the visibleTech port multiplexer (removed when it is disabled)
[Service]
Type=simple
ExecStartPre=
ExecStart=
ExecStart=/bin/sleep 2147483647
ExecReload=
ExecStop=
EOF
}

mux_set_ws_loopback() {   # the WebSocket proxy moves to 127.0.0.1:$MUX_WS_PORT
    local f py; f=$(_mux_dropin_file "$WS_SERVICE_NAME")
    py=$(command -v python3)
    mkdir -p "$(dirname "$f")"
    cat > "$f" <<EOF
# managed by the visibleTech port multiplexer (removed when it is disabled)
[Service]
ExecStart=
ExecStart=$py $WS_SCRIPT --ports $MUX_WS_PORT --bind 127.0.0.1 --target 127.0.0.1:$MUX_SSH_PORT
LimitNOFILE=1048576
TasksMax=infinity
Nice=-5
EOF
}

mux_sync_dropins() {
    if [[ -f "$WS_SERVICE_FILE" ]]; then
        write_websocket_script          # make sure the script knows --bind
        mux_set_ws_loopback
    fi
    if [[ -f "$STUNNEL_SERVICE_FILE" && "$(_cfg_get "$STUNNEL_INFO_FILE" ST_EXTRA)" != "yes" ]]; then
        mux_set_dummy "$STUNNEL_SERVICE_NAME"
    fi
    if [[ -f "$V2_NGINX_SERVICE_FILE" ]]; then
        # nginx no longer sleeps: it only serves the fake website on 127.0.0.1 (HAProxy owns 80/443)
        local nf; nf=$(_mux_dropin_file "$V2_NGINX_SERVICE")
        if [[ -f "$nf" ]]; then rm -f "$nf"; rmdir "$(dirname "$nf")" 2>/dev/null; fi
        systemctl daemon-reload
        if v2ray_installed; then v2 init --decoy-port "$MUX_DECOY_PORT" >/dev/null 2>&1; fi
    fi
    systemctl daemon-reload
}

mux_bounce() {   # restart the services that were running so the drop-ins take effect
    local s
    for s in "$WS_SERVICE_NAME" "$STUNNEL_SERVICE_NAME" "$V2_NGINX_SERVICE"; do
        if systemctl is-active --quiet "$s"; then systemctl restart "$s" >/dev/null 2>&1; fi
    done
}

mux_restore_services() {   # give the ports back to WebSocket / Stunnel / nginx
    local s f
    for s in "$WS_SERVICE_NAME" "$STUNNEL_SERVICE_NAME" "$V2_NGINX_SERVICE"; do
        f=$(_mux_dropin_file "$s")
        if [[ -f "$f" ]]; then rm -f "$f"; rmdir "$(dirname "$f")" 2>/dev/null; fi
    done
    systemctl daemon-reload
    if v2ray_installed; then v2 init --decoy-port 0 >/dev/null 2>&1; fi   # nginx gets 80/443 back
    mux_bounce
}

mux_build_pem() {
    [[ -s "$SSL_CERT_CHAIN_FILE" && -s "$SSL_CERT_KEY_FILE" ]] || return 1
    mkdir -p "$SSL_CERT_DIR"
    ( umask 077; { cat "$SSL_CERT_CHAIN_FILE"; echo; cat "$SSL_CERT_KEY_FILE"; } > "$MUX_PEM.tmp" ) \
        && mv -f "$MUX_PEM.tmp" "$MUX_PEM" && chmod 600 "$MUX_PEM"
}

mux_ports_busy() {   # returns 0 (and says who) when one of the wanted ports is still taken
    local p info name busy=1
    for p in $MUX_PLAIN_PORTS $MUX_TLS_PORTS; do
        info=$(ss -H -lntp "( sport = :$p )" 2>/dev/null)
        if [[ -n "$info" ]]; then
            name=$(echo "$info" | grep -oP 'users:\(\("\K[^"]+' | head -n 1)
            echo -e "  ${C_RED}❌ Port $p is still in use by '${name:-unknown}'.${C_RESET}"
            busy=0
        fi
    done
    return $busy
}

mux_create_ws_service() {   # WebSocket proxy was not installed: the multiplexer brings its own
    local py first
    py=$(command -v python3) || return 1
    first=${MUX_PLAIN_PORTS%% *}
    write_websocket_script
    cat > "$WS_SERVICE_FILE" <<EOF
[Unit]
Description=visibleTech WebSocket Proxy
After=network.target

[Service]
Type=simple
User=root
ExecStart=$py $WS_SCRIPT --ports $first --target 127.0.0.1:$MUX_SSH_PORT
Restart=always
RestartSec=2
LimitNOFILE=1048576
TasksMax=infinity
Nice=-5

[Install]
WantedBy=multi-user.target
EOF
    mkdir -p "$DB_DIR"
    cat > "$WS_CONFIG_FILE" <<EOF
WS_PORTS="$first"
WS_TARGET_PORT="$MUX_SSH_PORT"
EOF
    systemctl daemon-reload
    systemctl enable "$WS_SERVICE_NAME" >/dev/null 2>&1
}

mux_tune_system() {   # kernel settings: dead peers are dropped fast, no port exhaustion on the loopback hops
    local f=/etc/sysctl.d/98-visibleTech-mux.conf cc=""
    modprobe tcp_bbr 2>/dev/null || true
    if grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
        cc="net.ipv4.tcp_congestion_control = bbr"
    fi
    mkdir -p /etc/sysctl.d
    cat > "$f" <<EOF
# visibleTech port multiplexer: stable long-lived tunnels, no ephemeral port exhaustion
net.ipv4.tcp_keepalive_time = 120
net.ipv4.tcp_keepalive_intvl = 30
net.ipv4.tcp_keepalive_probes = 4
net.ipv4.tcp_fin_timeout = 15
net.ipv4.tcp_tw_reuse = 1
net.ipv4.ip_local_port_range = 10240 65535
net.ipv4.tcp_max_syn_backlog = 8192
net.core.somaxconn = 8192
net.core.default_qdisc = fq
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
${cc}
EOF
    sysctl -q -p "$f" >/dev/null 2>&1 || true   # containers may reject some keys
    return 0
}

mux_retune() {   # apply the tuning to an already enabled multiplexer without asking anything
    if ! mux_enabled; then
        echo -e "\n${C_YELLOW}ℹ️ The multiplexer is not enabled.${C_RESET}"; return 1
    fi
    mux_load_conf
    echo -e "\n${C_BLUE}⚡ Applying the performance tuning...${C_RESET}"
    mux_tune_system
    echo -e "  ${C_GREEN}✔${C_RESET} kernel: keepalive 2 min, loopback port range, BBR when available"
    mux_write_unit
    systemctl daemon-reload
    mux_apply || { echo -e "${C_RED}❌ Could not rebuild the HAProxy configuration (see above).${C_RESET}"; return 1; }
    echo -e "  ${C_GREEN}✔${C_RESET} HAProxy: threads, handshake and idle timeouts, TLS session cache"
    if systemctl cat "$WS_SERVICE_NAME" >/dev/null 2>&1; then
        systemctl restart "$WS_SERVICE_NAME" >/dev/null 2>&1
        echo -e "  ${C_GREEN}✔${C_RESET} WebSocket proxy: poll() relay (no 1024 connection limit), small threads"
    fi
    if v2ray_installed; then
        v2 render >/dev/null 2>&1   # Xray is restarted only when its configuration changed
        echo -e "  ${C_GREEN}✔${C_RESET} Xray: idle/handshake policy, cached DNS, IPv4/IPv6 strategy"
    fi
    sleep 1
    if systemctl is-active --quiet "$MUX_SERVICE_NAME"; then
        echo -e "\n${C_GREEN}✅ Tuning applied.${C_RESET} Wait for a client that sends nothing first: ${C_YELLOW}${MUX_DELAY}s${C_RESET} (change it with option 1)."
        return 0
    fi
    echo -e "\n${C_RED}❌ The multiplexer is not running after the tuning:${C_RESET}"
    journalctl -u "$MUX_SERVICE_NAME" -n 15 --no-pager
    return 1
}

mux_write_unit() {
    local hp_bin; hp_bin=$(command -v haproxy)
    cat > "$MUX_SERVICE_FILE" <<EOF
[Unit]
Description=visibleTech Port Multiplexer (HAProxy: SSH / WebSocket / TLS / V2Ray on shared ports)
After=network.target ff-xray.service $WS_SERVICE_NAME.service

[Service]
Type=simple
User=root
ExecStartPre=$hp_bin -c -q -f $MUX_CFG
ExecStart=$hp_bin -f $MUX_CFG -db
Restart=always
RestartSec=2
LimitNOFILE=1048576
TasksMax=infinity
Nice=-5

[Install]
WantedBy=multi-user.target
EOF
}

mux_abort() {   # something failed after services were touched: undo everything
    systemctl disable --now "$MUX_SERVICE_NAME" >/dev/null 2>&1
    rm -f "$MUX_SERVICE_FILE" "$MUX_CONF" "$MUX_CFG" "$MUX_CFG.new"
    mux_restore_services
    echo -e "${C_YELLOW}↩️ Multiplexer disabled again, WebSocket / Stunnel / nginx got their ports back.${C_RESET}"
}

mux_apply() {   # rebuild certificate bundle + routes (after V2Ray / certificate changes)
    mux_enabled || return 1
    mux_load_conf
    mux_build_pem >/dev/null 2>&1
    mux_write_config "$MUX_CFG.new" || return 1
    local chk
    if ! chk=$(haproxy -c -f "$MUX_CFG.new" 2>&1); then
        echo -e "${C_RED}❌ The new multiplexer configuration is invalid, keeping the old one:${C_RESET}"
        echo "$chk" | tail -n 12
        rm -f "$MUX_CFG.new"
        return 1
    fi
    mv -f "$MUX_CFG.new" "$MUX_CFG"
    mux_sync_dropins
    systemctl restart "$MUX_SERVICE_NAME" >/dev/null 2>&1
    sleep 1
    systemctl is-active --quiet "$MUX_SERVICE_NAME"
}

mux_print_endpoints() {
    local host="$1" p tls1 plain1
    mux_load_conf
    tls1=${MUX_TLS_PORTS%% *}; plain1=${MUX_PLAIN_PORTS%% *}
    echo -e "\n🔀 ${C_BOLD}Port multiplexer${C_RESET}  (plain: ${C_YELLOW}$MUX_PLAIN_PORTS${C_RESET}   TLS: ${C_YELLOW}$MUX_TLS_PORTS${C_RESET})"
    echo -e "   • Host: $host"
    echo -e "\n🔹 ${C_BOLD}SSH over SSL/TLS (Stunnel style)${C_RESET}: TLS port $MUX_TLS_PORTS, any SNI / bug host"
    echo -e "🔹 ${C_BOLD}WebSocket (HTTP Upgrade -> SSH)${C_RESET}: plain port $MUX_PLAIN_PORTS or TLS port $MUX_TLS_PORTS"
    echo -e "   Payload: GET / HTTP/1.1[crlf]Host: [host][crlf]Upgrade: websocket[crlf][crlf]"
    echo -e "🔹 ${C_BOLD}Plain SSH${C_RESET}: also works on every port above"
    if [[ "$(_cfg_get "$STUNNEL_INFO_FILE" ST_EXTRA)" == "yes" ]] && systemctl is-active --quiet "$STUNNEL_SERVICE_NAME"; then
        echo -e "🔹 ${C_BOLD}Extra Stunnel (SSL/TLS)${C_RESET}: TLS port $(_cfg_get "$STUNNEL_INFO_FILE" ST_PORT) -> $(_cfg_get "$STUNNEL_INFO_FILE" ST_TARGET)"
    fi
    if v2ray_installed; then
        local row proto wpath gsvc wport gport
        echo -e "🔹 ${C_BOLD}V2Ray (Xray)${C_RESET}: TLS $MUX_TLS_PORTS (WS + gRPC), none-TLS $MUX_PLAIN_PORTS (WS)"
        while read -r row; do
            read -r proto wpath gsvc wport gport <<< "$row"
            echo -e "   • $proto: WS path $wpath   gRPC service $gsvc"
        done < <(mux_v2_table)
    fi
}

install_mux() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🔀 Port Multiplexer: SSH + WebSocket + Stunnel + V2Ray on shared ports ---${C_RESET}"
    echo -e "\n${C_DIM}One HAProxy listener per port looks at the first bytes of every connection and sends it to"
    echo -e "SSH, the WebSocket proxy or V2Ray, so all of them can use ports 80 and 443 at the same time.${C_RESET}"

    if mux_enabled; then
        mux_load_conf
        echo -e "\n${C_YELLOW}ℹ️ The multiplexer is already enabled (plain: $MUX_PLAIN_PORTS | TLS: $MUX_TLS_PORTS).${C_RESET}"
        local again
        read -p "👉 Do you want to reconfigure it? (y/n): " again
        [[ "$again" == "y" || "$again" == "Y" ]] || return
    else
        MUX_PLAIN_PORTS=80; MUX_TLS_PORTS=443; MUX_DELAY=1; MUX_SSH_PORT=$(detect_ssh_port)
    fi

    local plain tls ssh delay p q
    read -p "👉 Plain (non-TLS) port(s), space separated [$MUX_PLAIN_PORTS]: " plain
    plain=${plain:-$MUX_PLAIN_PORTS}
    read -p "👉 TLS port(s), space separated [$MUX_TLS_PORTS]: " tls
    tls=${tls:-$MUX_TLS_PORTS}
    read -p "👉 SSH port to forward to [$MUX_SSH_PORT]: " ssh
    ssh=${ssh:-$MUX_SSH_PORT}
    read -p "👉 Seconds to wait for a client that sends nothing first [$MUX_DELAY]: " delay
    delay=${delay:-$MUX_DELAY}

    _valid_port "$ssh" || { echo -e "\n${C_RED}❌ Invalid SSH port: $ssh${C_RESET}"; return; }
    if ! [[ "$delay" =~ ^[0-9]+$ ]] || (( delay < 1 || delay > 30 )); then
        echo -e "\n${C_RED}❌ The wait time must be 1-30 seconds.${C_RESET}"; return
    fi
    [[ -n "${plain// /}" && -n "${tls// /}" ]] || { echo -e "\n${C_RED}❌ Give at least one plain and one TLS port.${C_RESET}"; return; }
    local extra_st_port=""
    [[ "$(_cfg_get "$STUNNEL_INFO_FILE" ST_EXTRA)" == "yes" ]] && extra_st_port=$(_cfg_get "$STUNNEL_INFO_FILE" ST_PORT)
    for p in $plain $tls; do
        _valid_port "$p" || { echo -e "\n${C_RED}❌ Invalid port: $p${C_RESET}"; return; }
        if [[ -n "$extra_st_port" && "$p" == "$extra_st_port" ]]; then
            echo -e "\n${C_RED}❌ Port $p is used by the extra Stunnel. Uninstall it or pick another port.${C_RESET}"; return
        fi
        if [[ "$p" == "$MUX_WS_PORT" || "$p" == "$MUX_V2_PORT" || "$p" == "$MUX_V2G_PORT" ]]; then
            echo -e "\n${C_RED}❌ Port $p is reserved for internal use of the multiplexer.${C_RESET}"; return
        fi
    done
    for p in $plain; do for q in $tls; do
        [[ "$p" == "$q" ]] && { echo -e "\n${C_RED}❌ Port $p cannot be both plain and TLS.${C_RESET}"; return; }
    done; done

    echo -e "\n${C_CYAN}What will happen:${C_RESET}"
    echo -e "  • HAProxy listens on plain port(s) ${C_YELLOW}$plain${C_RESET} and TLS port(s) ${C_YELLOW}$tls${C_RESET}"
    echo -e "  • The WebSocket proxy moves to ${C_YELLOW}127.0.0.1:$MUX_WS_PORT${C_RESET} (installed if missing)"
    echo -e "  • Stunnel (TLS -> SSH) is done by the multiplexer itself, the stunnel service is paused"
    echo -e "  • V2Ray's nginx front is paused, Xray is reached directly (accounts and limits are kept)"
    echo -e "  • Everything is undone when you disable the multiplexer"
    local go
    read -p "👉 Continue? (y/n): " go
    [[ "$go" == "y" || "$go" == "Y" ]] || { echo -e "\n${C_YELLOW}❌ Cancelled.${C_RESET}"; return; }

    local old_pre old_ws_created hp_pre=false ws_created="no"
    old_pre=$(_cfg_get "$MUX_CONF" MUX_HAPROXY_PRE)
    old_ws_created=$(_cfg_get "$MUX_CONF" MUX_WS_CREATED)
    command -v haproxy &>/dev/null && hp_pre=true
    [[ -n "$old_pre" ]] && hp_pre="$old_pre"
    [[ "$old_ws_created" == "yes" ]] && ws_created="yes"

    echo -e "\n${C_BLUE}📦 Installing HAProxy, python3 and openssl...${C_RESET}"
    ff_pkg_install haproxy python3 openssl || { echo -e "${C_RED}❌ Failed to install the required packages.${C_RESET}"; return; }
    command -v haproxy &>/dev/null || { echo -e "${C_RED}❌ haproxy binary not found after installation.${C_RESET}"; return; }
    # we run our own HAProxy instance; the packaged one must not run next to it
    if [[ "$hp_pre" != "true" ]]; then systemctl disable --now haproxy >/dev/null 2>&1; fi

    MUX_PLAIN_PORTS="$plain"; MUX_TLS_PORTS="$tls"; MUX_DELAY="$delay"; MUX_SSH_PORT="$ssh"
    mkdir -p "$DB_DIR" "$SSL_CERT_DIR" "$MUX_DIR"

    ST_CERT_MODE=""; ST_CERT_DOMAIN=""; ST_CERT_EMAIL=""
    select_stunnel_certificate || return
    mux_build_pem || { echo -e "${C_RED}❌ Could not build the certificate bundle.${C_RESET}"; return; }

    echo -e "\n${C_GREEN}📝 Writing and checking the HAProxy configuration...${C_RESET}"
    mux_write_config "$MUX_CFG.new" || { echo -e "${C_RED}❌ Could not write the configuration.${C_RESET}"; return; }
    local chk
    if ! chk=$(haproxy -c -f "$MUX_CFG.new" 2>&1); then
        echo -e "${C_RED}❌ HAProxy rejected the generated configuration (nothing was changed):${C_RESET}"
        echo "$chk" | tail -n 15
        rm -f "$MUX_CFG.new"
        return
    fi

    echo -e "${C_GREEN}🔄 Moving WebSocket / Stunnel / nginx out of the way...${C_RESET}"
    systemctl stop "$MUX_SERVICE_NAME" >/dev/null 2>&1
    if [[ ! -f "$WS_SERVICE_FILE" ]]; then
        mux_create_ws_service || { echo -e "${C_RED}❌ Could not set up the WebSocket proxy.${C_RESET}"; rm -f "$MUX_CFG.new"; return; }
        ws_created="yes"
    fi
    mux_sync_dropins
    systemctl restart "$WS_SERVICE_NAME" >/dev/null 2>&1
    mux_bounce
    sleep 1

    if mux_ports_busy; then
        echo -e "\n${C_RED}❌ Free those ports (or pick other ones) and run this again.${C_RESET}"
        rm -f "$MUX_CFG.new" "$MUX_CONF"
        mux_restore_services
        return
    fi

    # V2Ray links must show the shared ports
    if v2ray_installed; then
        local v2t v2h t1 p1
        v2t=$(v2 get tls_port); v2h=$(v2 get http_port)
        t1=${tls%% *}; p1=${plain%% *}
        if [[ "$v2t" != "$t1" || "$v2h" != "$p1" ]]; then
            v2 init --tls-port "$t1" --http-port "$p1" >/dev/null
            echo -e "${C_GREEN}✅ V2Ray links now use TLS $t1 / none-TLS $p1.${C_RESET}"
        fi
    fi

    mv -f "$MUX_CFG.new" "$MUX_CFG"
    mux_tune_system
    mux_write_unit
    systemctl daemon-reload
    systemctl enable "$MUX_SERVICE_NAME" >/dev/null 2>&1
    systemctl restart "$MUX_SERVICE_NAME"
    sleep 2
    if ! systemctl is-active --quiet "$MUX_SERVICE_NAME"; then
        echo -e "\n${C_RED}❌ The multiplexer failed to start:${C_RESET}"
        journalctl -u "$MUX_SERVICE_NAME" -n 15 --no-pager
        mux_abort
        return
    fi

    for p in $plain $tls; do check_and_open_firewall_port "$p" tcp; done

    cat > "$MUX_CONF" <<EOF
MUX_PLAIN_PORTS="$plain"
MUX_TLS_PORTS="$tls"
MUX_DELAY="$delay"
MUX_SSH_PORT="$ssh"
MUX_HAPROXY_PRE="$hp_pre"
MUX_WS_CREATED="$ws_created"
EOF

    if [[ -d /etc/letsencrypt ]] || [[ "$ST_CERT_MODE" == "certbot" ]]; then
        mkdir -p /etc/letsencrypt/renewal-hooks/deploy
        cat > "$MUX_RENEW_HOOK" <<EOF
#!/bin/bash
# runs after visibleTech-stunnel.sh (hooks run alphabetically) so the renewed certificate is already copied
{ cat "$SSL_CERT_CHAIN_FILE"; echo; cat "$SSL_CERT_KEY_FILE"; } > "$MUX_PEM.tmp" && chmod 600 "$MUX_PEM.tmp" && mv -f "$MUX_PEM.tmp" "$MUX_PEM"
systemctl restart $MUX_SERVICE_NAME 2>/dev/null
EOF
        chmod 755 "$MUX_RENEW_HOOK"
    fi

    echo -e "\n${C_GREEN}✅ SUCCESS: the port multiplexer is active.${C_RESET}"
    mux_print_endpoints "$(detect_preferred_host)"
    if [[ "$ST_CERT_MODE" == "self-signed" ]]; then
        echo -e "\n${C_YELLOW}⚠️ Self-signed certificate: V2Ray clients must enable 'allow insecure'.${C_RESET}"
    fi
    echo -e "\n${C_DIM}Note: a TLS/SSH client that sends nothing first is detected after ${delay}s, HTTP payloads and SSH banners are routed instantly.${C_RESET}"
}

uninstall_mux() {
    echo -e "\n${C_BOLD}${C_PURPLE}--- 🗑️ Disabling the Port Multiplexer ---${C_RESET}"
    if ! mux_enabled && [[ ! -f "$MUX_SERVICE_FILE" ]]; then
        echo -e "${C_YELLOW}ℹ️ The port multiplexer is not enabled, skipping.${C_RESET}"
        return
    fi
    local confirm="y" hp_pre ws_created purge="n"
    if [[ "$UNINSTALL_MODE" != "silent" ]]; then
        read -p "👉 Disable the multiplexer and give the ports back to WebSocket / Stunnel / nginx? (y/n): " confirm
        if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
            echo -e "\n${C_YELLOW}❌ Cancelled.${C_RESET}"; return
        fi
    fi
    hp_pre=$(_cfg_get "$MUX_CONF" MUX_HAPROXY_PRE)
    ws_created=$(_cfg_get "$MUX_CONF" MUX_WS_CREATED)

    echo -e "${C_BLUE}🛑 Stopping the multiplexer...${C_RESET}"
    systemctl disable --now "$MUX_SERVICE_NAME" >/dev/null 2>&1
    rm -f "$MUX_SERVICE_FILE" "$MUX_RENEW_HOOK" "$MUX_PEM" /etc/sysctl.d/98-visibleTech-mux.conf
    rm -rf "$MUX_DIR"
    systemctl daemon-reload

    if [[ "$ws_created" == "yes" ]]; then
        echo -e "${C_BLUE}🗑️ Removing the WebSocket proxy that the multiplexer installed...${C_RESET}"
        systemctl disable --now "$WS_SERVICE_NAME" >/dev/null 2>&1
        rm -f "$WS_SERVICE_FILE" "$WS_CONFIG_FILE" "$WS_SCRIPT"
    fi
    mux_restore_services

    if [[ "$hp_pre" == "false" ]]; then
        if [[ "$UNINSTALL_MODE" == "silent" ]]; then
            purge="y"
        else
            read -p "👉 Also remove the haproxy package (installed for the multiplexer)? (y/n): " purge
        fi
        if [[ "$purge" == "y" || "$purge" == "Y" ]]; then
            ff_pkg_purge haproxy >/dev/null 2>&1
            echo -e "${C_GREEN}🗑️ haproxy package removed.${C_RESET}"
        fi
    fi
    echo -e "${C_GREEN}✅ The port multiplexer is disabled. WebSocket, Stunnel and V2Ray use their own ports again.${C_RESET}"
}

mux_menu() {
    while true; do
        clear; show_banner
        echo -e "${C_BOLD}${C_PURPLE}--- 🔀 Port Multiplexer (SSH / WebSocket / Stunnel / V2Ray on shared ports) ---${C_RESET}"
        local st="${C_STATUS_I}Disabled${C_RESET}"
        if mux_enabled; then
            mux_load_conf
            if systemctl is-active --quiet "$MUX_SERVICE_NAME"; then
                st="${C_STATUS_A}Active${C_RESET}"
            else
                st="${C_STATUS_I}Enabled but not running${C_RESET}"
            fi
        fi
        echo -e "\n${C_WHITE}Status:${C_RESET} $st"
        if mux_enabled; then
            echo -e "${C_WHITE}Plain ports:${C_RESET} ${C_YELLOW}$MUX_PLAIN_PORTS${C_RESET}   ${C_WHITE}TLS ports:${C_RESET} ${C_YELLOW}$MUX_TLS_PORTS${C_RESET}   ${C_WHITE}SSH:${C_RESET} $MUX_SSH_PORT"
        fi
        echo -e "\n${C_BOLD}Select an action:${C_RESET}\n"
        printf "  ${C_CHOICE}[ 1]${C_RESET} %-45s\n" "🚀 Enable / reconfigure the multiplexer"
        printf "  ${C_CHOICE}[ 2]${C_RESET} %-45s\n" "🗑️ Disable (ports go back to the services)"
        printf "  ${C_CHOICE}[ 3]${C_RESET} %-45s\n" "🔄 Restart the multiplexer"
        printf "  ${C_CHOICE}[ 4]${C_RESET} %-45s\n" "♻️ Re-apply routes + certificate"
        printf "  ${C_CHOICE}[ 5]${C_RESET} %-45s\n" "📋 Show connection details"
        printf "  ${C_CHOICE}[ 6]${C_RESET} %-45s\n" "📜 Logs (last 30 lines)"
        printf "  ${C_CHOICE}[ 7]${C_RESET} %-45s\n" "⚡ Apply speed + stability tuning"
        echo -e "\n  ${C_WARN}[ 0]${C_RESET} ↩️ Return"
        echo
        if ! read -r -p "$(echo -e ${C_PROMPT}"👉 Select an option: "${C_RESET})" choice; then echo; return; fi
        case $choice in
            1) install_mux; press_enter ;;
            2) uninstall_mux; press_enter ;;
            3)
                if mux_enabled; then
                    systemctl restart "$MUX_SERVICE_NAME" && echo -e "\n${C_GREEN}✅ Multiplexer restarted.${C_RESET}" || echo -e "\n${C_RED}❌ Restart failed.${C_RESET}"
                else
                    echo -e "\n${C_YELLOW}ℹ️ The multiplexer is not enabled.${C_RESET}"
                fi
                press_enter ;;
            4)
                if mux_enabled; then
                    mux_apply && echo -e "\n${C_GREEN}✅ Routes and certificate re-applied.${C_RESET}" || echo -e "\n${C_RED}❌ Could not re-apply (see above).${C_RESET}"
                else
                    echo -e "\n${C_YELLOW}ℹ️ The multiplexer is not enabled.${C_RESET}"
                fi
                press_enter ;;
            5)
                if mux_enabled; then mux_print_endpoints "$(detect_preferred_host)"; else echo -e "\n${C_YELLOW}ℹ️ The multiplexer is not enabled.${C_RESET}"; fi
                press_enter ;;
            6) echo; journalctl -u "$MUX_SERVICE_NAME" -n 30 --no-pager; press_enter ;;
            7) mux_retune; press_enter ;;
            0) return ;;
            *) invalid_option ;;
        esac
    done
}

ws_stunnel_menu() {
    while true; do
        show_banner
        echo -e "${C_BOLD}${C_PURPLE}--- ⚙️ WebSocket & Stunnel Management ---${C_RESET}"
        local ws_s="${C_STATUS_I}Inactive${C_RESET}" st_s="${C_STATUS_I}Inactive${C_RESET}"
        systemctl is-active --quiet "$WS_SERVICE_NAME" && ws_s="${C_STATUS_A}Active${C_RESET}"
        systemctl is-active --quiet "$STUNNEL_SERVICE_NAME" && st_s="${C_STATUS_A}Active${C_RESET}"
        echo -e "\n${C_WHITE}WebSocket:${C_RESET} ${ws_s}"
        echo -e "${C_WHITE}Stunnel:${C_RESET}   ${st_s}"
        echo -e "\n${C_BOLD}Select an action:${C_RESET}\n"
        printf "  ${C_CHOICE}[ 1]${C_RESET} %-40s\n" "🔄 Restart WebSocket proxy"
        printf "  ${C_CHOICE}[ 2]${C_RESET} %-40s\n" "🔄 Restart Stunnel"
        printf "  ${C_CHOICE}[ 3]${C_RESET} %-40s\n" "📜 WebSocket logs (last 30 lines)"
        printf "  ${C_CHOICE}[ 4]${C_RESET} %-40s\n" "📜 Stunnel logs (last 30 lines)"
        printf "  ${C_CHOICE}[ 5]${C_RESET} %-40s\n" "📋 Show connection details"
        printf "  ${C_CHOICE}[ 6]${C_RESET} %-40s\n" "🔀 Port multiplexer (share 80/443)"
        echo -e "\n  ${C_WARN}[ 0]${C_RESET} ↩️ Return"
        echo
        if ! read -r -p "$(echo -e ${C_PROMPT}"👉 Select an option: "${C_RESET})" choice; then
            echo
            return
        fi
        case $choice in
            1)
                if [ -f "$WS_SERVICE_FILE" ]; then
                    systemctl restart "$WS_SERVICE_NAME" && echo -e "\n${C_GREEN}✅ WebSocket proxy restarted.${C_RESET}" || echo -e "\n${C_RED}❌ Restart failed.${C_RESET}"
                else
                    echo -e "\n${C_YELLOW}ℹ️ WebSocket proxy is not installed.${C_RESET}"
                fi
                press_enter ;;
            2)
                if [ -f "$STUNNEL_SERVICE_FILE" ]; then
                    systemctl restart "$STUNNEL_SERVICE_NAME" && echo -e "\n${C_GREEN}✅ Stunnel restarted.${C_RESET}" || echo -e "\n${C_RED}❌ Restart failed.${C_RESET}"
                else
                    echo -e "\n${C_YELLOW}ℹ️ Stunnel is not installed.${C_RESET}"
                fi
                press_enter ;;
            3) echo; journalctl -u "$WS_SERVICE_NAME" -n 30 --no-pager; press_enter ;;
            4) echo; journalctl -u "$STUNNEL_SERVICE_NAME" -n 30 --no-pager; press_enter ;;
            5)
                local h
                h=$(detect_preferred_host)
                if mux_enabled || systemctl is-active --quiet "$WS_SERVICE_NAME" || systemctl is-active --quiet "$STUNNEL_SERVICE_NAME"; then
                    print_tunnel_endpoints "$h"
                else
                    echo -e "\n${C_YELLOW}ℹ️ Neither WebSocket nor Stunnel is running.${C_RESET}"
                fi
                press_enter ;;
            6) mux_menu ;;
            0) return ;;
            *) invalid_option ;;
        esac
    done
}

# ====================================================================
# --- FastDns MODED (DNSTT + EDNS proxy + tuning) ---
# Installer, retune, extra tunnels and uninstall all come from the
# embedded moded.sh below. Binary and keys are fetched from the repo
# https://github.com/wavy07/manage ("DNSTT MODED" folder).
# ====================================================================

write_fastdns_moded_script() {
    mkdir -p "$FASTDNS_MODED_DIR"
    cat > "$FASTDNS_MODED_SCRIPT" <<'FF_FASTDNS_MODED_EOF'
#!/usr/bin/env bash
export TZ="EAT-3"   # East Africa Time (UTC+3)
# =============================================================================
#   FASTDNS MODED INSTALLER  -  DNSTT + EDNS proxy (C) + MTU 1800 + tuning
# =============================================================================
#   Supports : Ubuntu 20.04 - 26.04, Debian 10 - 13 (and apt-based derivatives
#              such as Mint, Kali, Raspberry Pi OS)
#   Repo     : https://github.com/wavy07/manage  ->  "DNSTT MODED" folder
#   Files    : dnstt-server and/or slowdns, server.key, server.pub, moded.sh
#
#   Run:
#     bash <(curl -fsSL "https://raw.githubusercontent.com/wavy07/manage/main/DNSTT%20MODED/moded.sh")
#   or non-interactive:
#     NS_DOMAIN=t.example.com bash moded.sh
#
#   Env options : NS_DOMAIN  SSHD_PORT(22)  FASTDNS_PORT(5300)  MTU(1800)
#                 EDNS_SIZE(1800)  WORKERS  FASTDNS_LISTEN(127.0.0.1)
#                 GITHUB_BASE  GITHUB_TOKEN(private repo)  NO_ANIM=1
#                 FASTDNS_BIN(dnstt|slowdns, else asked)  SLOWDNS_SRC(path to slowdns)
#   Retune      : bash moded.sh --retune <MTU> [EDNS]   e.g. 1232, 1400, 1452, 1800
#   Retune ONE  : bash moded.sh --retune-tunnel <domain> <MTU>   (only that tunnel restarts, e.g. the V2Ray one)
#   Tunnels     : bash moded.sh --add-tunnel t2.example.com [target] [dnstt|slowdns]
#                 bash moded.sh --tunnels | --remove-tunnel t2.example.com
#   Target      : bash moded.sh --set-target <ssh|vmess|vless|trojan|shadowsocks> [domain]
#                 forward the DNSTT tunnel to SSH (default) or to a V2Ray (Xray) inbound;
#                 no domain = main tunnel.  --add-tunnel t2.example.com vless  sets it on creation.
#   Watchdog    : bash moded.sh --watchdog-install | --watchdog-remove
#                 auto-restarts server-sldns + edns-proxy after 2 failed DNS checks in a row
#                 (about 2 min of a stalled tunnel); installed automatically on a fresh install.
#   Remove      : bash moded.sh --uninstall
# =============================================================================
set -uo pipefail
export LC_ALL=C.UTF-8 LANG=C.UTF-8

# ----------------------------------------------------------------- CONFIG
GITHUB_BASE="${GITHUB_BASE:-https://raw.githubusercontent.com/wavy07/manage/main/DNSTT%20MODED}"
GITHUB_TOKEN="${GITHUB_TOKEN:-}"
SSHD_PORT="${SSHD_PORT:-22}"
FASTDNS_PORT="${FASTDNS_PORT:-5300}"
FASTDNS_LISTEN="${FASTDNS_LISTEN:-127.0.0.1}"
# 1800 favors raw throughput on resolver paths that don't fragment/drop large UDP
# (confirmed good on this deployment's resolver). On a path that DOES fragment, a lost
# fragment drops the whole reply - if that ever shows up again as stalls/disconnects,
# dial it back with: bash moded.sh --retune 1232
MTU="${MTU:-1800}"
EDNS_SIZE="${EDNS_SIZE:-1800}"
CORES="$(nproc 2>/dev/null || echo 1)"
MEM_KB="$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null || echo 0)"
MEM_MB=$(( MEM_KB / 1024 ))
# On a 1 vCPU / ~1GB box, more edns-proxy worker processes just add context-switch
# overhead with nothing to parallelize onto - one lean worker is both the lightest
# and the fastest option there. Scale up only when there's real CPU+RAM to back it.
if (( MEM_MB > 0 && MEM_MB <= 1536 )); then
  WORKERS="${WORKERS:-1}"
else
  WORKERS="${WORKERS:-$(( CORES > 8 ? 8 : CORES ))}"
fi
NS_DOMAIN="${NS_DOMAIN:-}"
FASTDNS_BIN="${FASTDNS_BIN:-}"      # dnstt | slowdns  (asked at install when empty)
MAIN_BIN="dnstt-server"            # binary file used by the main tunnel
REPLY_BIN=""

FASTDNS_DIR="/etc/fastdns"
PROXY_BIN="/usr/local/bin/edns-proxy"
SVC_USER="fastdns"
LOG_FILE="/var/log/fastdns-install.log"
CONTACT_LINE="${CONTACT_LINE:-Need help? Contact .inc🦜- +255 689000656}"

TOTAL_STEPS=7
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)" || SCRIPT_DIR="/nonexistent"
TMPD=""
CUR_PCT=0
W=56
T0=$SECONDS

# ----------------------------------------------------------------- COLORS / ANIMATION FLAGS
COLOR=0; ANIM=0
if [[ -t 1 && -z "${NO_COLOR:-}" && "${TERM:-dumb}" != "dumb" ]]; then COLOR=1; fi
if (( COLOR )) && [[ "${NO_ANIM:-0}" != "1" ]]; then ANIM=1; fi

if (( COLOR )); then
  RED=$'\033[0;31m'; GREEN=$'\033[0;32m'; YELLOW=$'\033[1;33m'; BLUE=$'\033[0;34m'
  PURPLE=$'\033[0;35m'; CYAN=$'\033[0;36m'; WHITE=$'\033[1;37m'
  BOLD=$'\033[1m'; DIM=$'\033[2m'; NC=$'\033[0m'
else
  RED=''; GREEN=''; YELLOW=''; BLUE=''; PURPLE=''; CYAN=''; WHITE=''; BOLD=''; DIM=''; NC=''
fi
CR=''; EL=''
if (( ANIM )); then CR=$'\r'; EL=$'\033[K'; fi
SPIN_FRAMES=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)

hide_cursor() { if (( ANIM )); then printf '\033[?25l'; fi; return 0; }
show_cursor() { if (( COLOR )); then printf '\033[?25h'; fi; return 0; }
nap()         { if (( ANIM )); then sleep "${1:-0.04}"; fi; return 0; }

# ----------------------------------------------------------------- DRAWING HELPERS
rep() { local s; printf -v s '%*s' "$2" ''; printf '%s' "${s// /$1}"; }
strip_ansi() { printf '%s' "$1" | sed -E 's/\x1b\[[0-9;]*[A-Za-z]//g'; }

_edge() { printf '%s%s%s%s%s\n' "$1" "$2" "$(rep "$3" $((W-2)))" "$4" "$NC"; }
_line() {   # color vchar text
  local plain pad
  plain="$(strip_ansi "$3")"; pad=$(( W - 4 - ${#plain} )); (( pad < 0 )) && pad=0
  printf '%s%s%s %s%*s %s%s%s\n' "$1" "$2" "$NC" "$3" "$pad" "" "$1" "$2" "$NC"
}
_center() { # color vchar text
  local plain total left right
  plain="$(strip_ansi "$3")"; total=$(( W - 2 - ${#plain} )); (( total < 0 )) && total=0
  left=$(( total / 2 )); right=$(( total - left ))
  printf '%s%s%s%*s%s%*s%s%s%s\n' "$1" "$2" "$NC" "$left" "" "$3" "$right" "" "$1" "$2" "$NC"
}
bx_top() { _edge "$1" ┌ ─ ┐; }
bx_mid() { _edge "$1" ├ ─ ┤; }
bx_bot() { _edge "$1" └ ─ ┘; }
bx_row() { _line "$1" │ "$2"; }
dbx_top() { _edge "$1" ╔ ═ ╗; }
dbx_bot() { _edge "$1" ╚ ═ ╝; }
dbx_center() { _center "$1" ║ "$2"; }

log()  { printf '[%s EAT] %s\n' "$(date '+%F %T')" "$*" >>"$LOG_FILE" 2>/dev/null; return 0; }
ok()   { printf '  %s✓%s %s\n' "$GREEN" "$NC" "$*"; log "OK: $*"; }
bad()  { printf '  %s✗%s %s%s%s\n' "$RED" "$NC" "$RED" "$*" "$NC"; log "ERR: $*"; }
warn() { printf '  %s!%s %s%s%s\n' "$YELLOW" "$NC" "$YELLOW" "$*" "$NC"; log "WARN: $*"; }
info() { printf '  %sℹ%s %s%s%s\n' "$CYAN" "$NC" "$CYAN" "$*" "$NC"; }
die()  { show_cursor; echo; bad "$*"; printf '  %sLog: %s%s\n\n' "$DIM" "$LOG_FILE" "$NC"; exit 1; }

# animated progress bar (one line, redrawn in place)
draw_bar() {
  local pct=$1 w=24 f
  f=$(( pct * w / 100 ))
  printf '\r%s│%s  %s%s%s%s%s %3d%%\033[K' "$BLUE" "$NC" "$GREEN" "$(rep '█' "$f")" "$DIM" "$(rep '░' $((w - f)))" "$NC" "$pct"
}
animate_bar() {   # from to
  local p=$1 to=$2
  if (( ANIM )); then
    while (( p < to )); do p=$(( p + 2 )); (( p > to )) && p=$to; draw_bar "$p"; sleep 0.015; done
    draw_bar "$to"; echo
  else
    printf '|  progress %d%%\n' "$to"
  fi
}
step() {   # n title
  local n=$1 pct
  pct=$(( n * 100 / TOTAL_STEPS ))
  printf '\n%s┌─%s %s%sSTEP %s/%s%s  %s%s%s\n' "$BLUE" "$NC" "$CYAN" "$BOLD" "$n" "$TOTAL_STEPS" "$NC" "$WHITE" "$2" "$NC"
  log "STEP $n: $2"
  animate_bar "$CUR_PCT" "$pct"
  CUR_PCT=$pct
  echo "${BLUE}│${NC}"
}
step_end() { printf '%s└─%s %s✓%s Completed\n' "$BLUE" "$NC" "$GREEN" "$NC"; }

# run a command with a spinner; its output goes to the log file
spin_run() {   # label cmd...
  local label="$1"; shift
  local soft="${SPIN_SOFT:-0}" start=$SECONDS rc pid i=0 secs
  log "RUN: $label"
  if (( ANIM )); then
    ( "$@" ) >>"$LOG_FILE" 2>&1 &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
      printf '\r  %s%s%s %s %s(%ds)%s\033[K' "$CYAN" "${SPIN_FRAMES[i % 10]}" "$NC" "$label" "$DIM" $(( SECONDS - start )) "$NC"
      i=$(( i + 1 )); sleep 0.08
    done
    wait "$pid"; rc=$?
  else
    ( "$@" ) >>"$LOG_FILE" 2>&1; rc=$?
  fi
  secs=$(( SECONDS - start ))
  if (( rc == 0 )); then
    printf '%s  %s✓%s %s %s(%ds)%s%s\n' "$CR" "$GREEN" "$NC" "$label" "$DIM" "$secs" "$NC" "$EL"
  elif (( soft )); then
    printf '%s  %s!%s %s %s(skipped)%s%s\n' "$CR" "$YELLOW" "$NC" "$label" "$DIM" "$NC" "$EL"
  else
    printf '%s  %s✗%s %s%s%s%s\n' "$CR" "$RED" "$NC" "$RED" "$label" "$NC" "$EL"
    tail -n 8 "$LOG_FILE" 2>/dev/null | sed 's/^/      /'
  fi
  return "$rc"
}
spin_try() { SPIN_SOFT=1 spin_run "$@"; }

# poll a condition with a spinner
spin_wait() {   # label timeout cmd...
  local label="$1" t="$2"; shift 2
  local end=$(( SECONDS + t )) i=0
  while ! "$@" >/dev/null 2>&1; do
    if (( SECONDS >= end )); then
      printf '%s  %s✗%s %s%s%s%s\n' "$CR" "$RED" "$NC" "$RED" "$label" "$NC" "$EL"; return 1
    fi
    if (( ANIM )); then
      printf '\r  %s%s%s %s\033[K' "$CYAN" "${SPIN_FRAMES[i % 10]}" "$NC" "$label"
      i=$(( i + 1 )); sleep 0.1
    else
      sleep 0.4
    fi
  done
  printf '%s  %s✓%s %s%s\n' "$CR" "$GREEN" "$NC" "$label" "$EL"
}

banner() {
  if (( ANIM )); then clear; fi
  echo
  dbx_top "$BLUE";                                                        nap 0.05
  dbx_center "$BLUE" "${CYAN}${BOLD}FASTDNS  MODED  INSTALLER${NC}";       nap 0.05
  dbx_center "$BLUE" "${WHITE}DNSTT + EDNS Proxy (C) + MTU ${MTU}${NC}";   nap 0.05
  dbx_center "$BLUE" "${YELLOW}Ubuntu 20.04-26.04  |  Debian 10-13${NC}";  nap 0.05
  dbx_bot "$BLUE"
  echo
}

cleanup() { show_cursor; if [[ -n "$TMPD" && -d "$TMPD" ]]; then rm -rf "$TMPD"; fi; return 0; }
on_int()  { show_cursor; printf '\n'; bad "Interrupted"; kill $(jobs -p) 2>/dev/null; exit 130; }

# ----------------------------------------------------------------- SYSTEM HELPERS
OS_NAME=""; OS_ID=""; OS_VER=""

detect_os() {
  [[ -r /etc/os-release ]] || die "Cannot detect the operating system (/etc/os-release missing)."
  # shellcheck disable=SC1091
  . /etc/os-release
  OS_ID="${ID:-unknown}"; OS_VER="${VERSION_ID:-}"; OS_NAME="${PRETTY_NAME:-$OS_ID}"
  case " ${ID:-} ${ID_LIKE:-} " in
    *" ubuntu "*|*" debian "*) ;;
    *) die "Unsupported OS: $OS_NAME. This installer supports Ubuntu and Debian (apt based)." ;;
  esac
  command -v apt-get >/dev/null 2>&1 || die "apt-get not found."
  [[ -d /run/systemd/system ]] || die "systemd is required (not running here)."
  local major="${OS_VER%%.*}"
  if [[ "$major" =~ ^[0-9]+$ ]]; then
    if [[ "$OS_ID" == "ubuntu" && "$major" -lt 20 ]]; then warn "Ubuntu $OS_VER is old; continuing anyway."; fi
    if [[ "$OS_ID" == "debian" && "$major" -lt 10 ]]; then warn "Debian $OS_VER is old; continuing anyway."; fi
  fi
}

apt_update()   { DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 update -y; }
apt_install()  { DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 install -y --no-install-recommends "$@"; }
apt_optional() { apt_install bind9-dnsutils || apt_install dnsutils; }

ssh_unit() { if systemctl list-unit-files 2>/dev/null | grep -q '^ssh\.service'; then echo ssh; else echo sshd; fi; }
udp_listening() { ss -lunH "sport = :$1" 2>/dev/null | grep -q .; }
svc_active()    { systemctl is-active --quiet "$1"; }

get_public_ip() {
  curl -fsS -m 5 https://api.ipify.org 2>/dev/null \
  || curl -fsS -m 5 https://ifconfig.me 2>/dev/null \
  || hostname -I 2>/dev/null | awk '{print $1}'
}
detect_ip_to_file() { get_public_ip > "$TMPD/ip"; }

valid_domain() { [[ "$1" =~ ^([A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,63}$ ]]; }

ask_domain() {
  while ! valid_domain "$NS_DOMAIN"; do
    if [[ -n "$NS_DOMAIN" ]]; then bad "'$NS_DOMAIN' is not a valid domain name"; fi
    if [[ ! -r /dev/tty ]]; then
      die "No terminal available. Run:  NS_DOMAIN=t.example.com bash $0"
    fi
    echo "${WHITE}${BOLD}Enter your tunnel nameserver domain${NC}"
    bx_top "$CYAN"
    bx_row "$CYAN" "${YELLOW}Example:${NC} t.yourdomain.com"
    bx_row "$CYAN" "${DIM}(the NS record of this name points to this server)${NC}"
    bx_bot "$CYAN"
    printf '%s%sNameserver: %s' "$WHITE" "$BOLD" "$NC"
    read -r NS_DOMAIN </dev/tty || die "Input cancelled."
    NS_DOMAIN="${NS_DOMAIN//[[:space:]]/}"
  done
}

# ----------------------------------------------------------------- DOWNLOAD / VERIFY
dl() {   # url dest
  local url="$1" dest="$2"
  if [[ -n "$GITHUB_TOKEN" ]]; then
    curl -fsSL --retry 3 --connect-timeout 10 -H "Authorization: token $GITHUB_TOKEN" "$url" -o "$dest"
  else
    curl -fsSL --retry 3 --connect-timeout 10 "$url" -o "$dest" || wget -q -O "$dest" "$url"
  fi
}

fetch_asset() {   # name  -> $FASTDNS_DIR/name (atomic, only replaced on success)
  local name="$1" dest="$FASTDNS_DIR/$1"
  rm -f "$dest.new"
  if [[ -s "$SCRIPT_DIR/$name" && "$SCRIPT_DIR" != "$FASTDNS_DIR" ]]; then
    cp -f "$SCRIPT_DIR/$name" "$dest.new"
  else
    dl "$GITHUB_BASE/$name" "$dest.new" || { rm -f "$dest.new"; return 1; }
  fi
  [[ -s "$dest.new" ]] || { rm -f "$dest.new"; return 1; }
  mv -f "$dest.new" "$dest"
}

elf_ok() {   # file -> is an ELF binary that matches this CPU
  local f="$1" m want
  [[ "$(head -c4 "$f" 2>/dev/null | tail -c3)" == "ELF" ]] || return 1
  m="$(od -An -tx1 -j18 -N1 "$f" 2>/dev/null | tr -d ' \n')"
  case "$(uname -m)" in
    x86_64|amd64)  want="3e" ;;
    aarch64|arm64) want="b7" ;;
    armv7l|armv6l) want="28" ;;
    i?86)          want="03" ;;
    *)             return 0 ;;
  esac
  [[ "$m" == "$want" ]]
}

bin_name() {   # 1|dnstt|dnstt-server|2|slowdns -> binary file name
  case "${1,,}" in
    1|dnstt|dnstt-server) echo dnstt-server ;;
    2|slowdns)            echo slowdns ;;
    *) return 1 ;;
  esac
}

unit_bin() { sed -nE 's#^ExecStart=[^ ]*/(dnstt-server|slowdns) .*#\1#p' "$1" 2>/dev/null; }   # unit file -> binary name

ask_binary() {   # [default binary] -> sets REPLY_BIN
  local def="${1:-dnstt-server}" ans dn="" sn=""
  REPLY_BIN="$def"
  [[ -r /dev/tty ]] || return 0
  if [[ "$def" == slowdns ]]; then sn=" (default)"; else dn=" (default)"; fi
  echo "${WHITE}${BOLD}Choose the tunnel binary${NC}"
  bx_top "$CYAN"
  bx_row "$CYAN" "${YELLOW}1.${NC} dnstt-server${dn}  ${DIM}stock dnstt${NC}"
  bx_row "$CYAN" "${YELLOW}2.${NC} slowdns${sn}  ${DIM}SlowDNS (HC v8.1.5.942+)${NC}"
  bx_bot "$CYAN"
  printf '%s%sSelect [1-2]: %s' "$WHITE" "$BOLD" "$NC"
  read -r ans </dev/tty || return 0
  ans="${ans//[[:space:]]/}"
  [[ -z "$ans" ]] && return 0
  if ! REPLY_BIN="$(bin_name "$ans")"; then warn "Invalid choice, using $def"; REPLY_BIN="$def"; fi
}

ask_install_binary() {
  if [[ -n "$FASTDNS_BIN" ]]; then
    MAIN_BIN="$(bin_name "$FASTDNS_BIN")" || die "FASTDNS_BIN must be dnstt or slowdns (got '$FASTDNS_BIN')"
    return 0
  fi
  ask_binary dnstt-server
  MAIN_BIN="$REPLY_BIN"
}

find_local_bin() {   # name -> path of a copy that sits next to the script or in the usual upload folders
  local name="$1" d
  if [[ "$name" == slowdns && -n "${SLOWDNS_SRC:-}" && -s "$SLOWDNS_SRC" ]]; then printf '%s' "$SLOWDNS_SRC"; return 0; fi
  for d in "$SCRIPT_DIR" "$PWD" /root /root/slowdns; do
    if [[ -f "$d/$name" && -s "$d/$name" ]]; then printf '%s' "$d/$name"; return 0; fi
  done
  return 1
}

fetch_slowdns() {   # -> $FASTDNS_DIR/slowdns (local copy first, repo second; atomic)
  local dest="$FASTDNS_DIR/slowdns" src=""
  rm -f "$dest.new"
  src="$(find_local_bin slowdns)" || src=""
  if [[ -n "$src" ]]; then
    cp -f "$src" "$dest.new"
  else
    dl "$GITHUB_BASE/slowdns" "$dest.new" || { rm -f "$dest.new"; return 1; }
  fi
  [[ -s "$dest.new" ]] || { rm -f "$dest.new"; return 1; }
  mv -f "$dest.new" "$dest"
  if ! elf_ok "$dest"; then echo "slowdns is not a valid binary for $(uname -m)"; rm -f "$dest"; return 1; fi
  chmod 755 "$dest"
}

ensure_binary() {   # dnstt-server|slowdns -> make sure it is in $FASTDNS_DIR (used when adding tunnels)
  local b="$1"
  [[ -x "$FASTDNS_DIR/$b" ]] && return 0
  if [[ "$b" == slowdns ]]; then fetch_slowdns; else fetch_binary; fi
}

precopy_other_binary() {   # local copy only, no network: lets extra tunnels use the other binary later
  local other src
  if [[ "$MAIN_BIN" == slowdns ]]; then other=dnstt-server; else other=slowdns; fi
  [[ -x "$FASTDNS_DIR/$other" ]] && return 0
  src="$(find_local_bin "$other")" || return 0
  [[ "$src" == "$FASTDNS_DIR/$other" ]] && return 0
  elf_ok "$src" || return 0
  cp -f "$src" "$FASTDNS_DIR/$other" && chmod 755 "$FASTDNS_DIR/$other"
  return 0
}

fetch_binary() {
  fetch_asset dnstt-server || return 1
  if ! elf_ok "$FASTDNS_DIR/dnstt-server"; then
    echo "dnstt-server is not a valid binary for $(uname -m)"; rm -f "$FASTDNS_DIR/dnstt-server"; return 1
  fi
  chmod 755 "$FASTDNS_DIR/dnstt-server"
}

build_dnstt_from_source() {
  apt_install golang-go git ca-certificates
  GOBIN="$FASTDNS_DIR" GOPATH="$TMPD/gopath" HOME="$TMPD" \
    go install www.bamsoftware.com/git/dnstt.git/dnstt-server@latest
  chmod 755 "$FASTDNS_DIR/dnstt-server"
}

gen_keys() {
  rm -f "$FASTDNS_DIR/server.key" "$FASTDNS_DIR/server.pub"
  "$FASTDNS_DIR/$MAIN_BIN" -gen-key -privkey-file "$FASTDNS_DIR/server.key" -pubkey-file "$FASTDNS_DIR/server.pub"
}

fetch_keys() { fetch_asset server.key && fetch_asset server.pub; }

# ----------------------------------------------------------------- EDNS PROXY (C SOURCE)
write_proxy_source() {
cat > "$1" <<'CEOF'
/*
 * edns-proxy.c - UDP DNS proxy: EDNS0 size rewriting + per-domain routing.
 *
 *   resolver -> :53 [edns-proxy] -> -u host:port            (default / main domain)
 *                               \-> -r domain=host:port ... (extra tunnel domains)
 *
 * Queries : the OPT record's advertised payload size is raised to -s (1800),
 *           so dnstt-server may send larger responses.
 *           The query name picks the backend: names ending in a -r domain go
 *           to that backend, everything else goes to the -u backend.
 * Replies : the OPT payload size is restored to what the resolver sent.
 *
 * Multi-process (SO_REUSEPORT), epoll based, transaction-ID remapping.
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define BUF_SZ    4096
#define TABLE_SZ  65536
#define ENTRY_TTL 25
#define BATCH     256
#define MAXR      16

struct entry {
    struct sockaddr_storage addr;
    socklen_t alen;
    uint16_t orig_id;
    uint16_t orig_size;
    uint8_t  has_opt;
    uint8_t  used;
    time_t   ts;
};

struct route {
    char suffix[256];          /* lower-case domain, no trailing dot (route 0: unused) */
    int  slen;
    struct sockaddr_in up;
};

static struct route routes[MAXR];   /* routes[0] = default backend */
static int nroutes = 0;

static volatile sig_atomic_t g_stop = 0;
static void on_term(int s) { (void)s; g_stop = 1; }

static inline uint16_t rd16(const uint8_t *p) { return (uint16_t)((p[0] << 8) | p[1]); }
static inline void wr16(uint8_t *p, uint16_t v) { p[0] = v >> 8; p[1] = v & 0xff; }

/* Skip a (possibly compressed) DNS name. Returns offset after it, or -1. */
static int skip_name(const uint8_t *p, int len, int off)
{
    int steps = 0;
    while (off < len) {
        uint8_t c = p[off];
        if (c == 0) return off + 1;
        if ((c & 0xC0) == 0xC0) return (off + 2 <= len) ? off + 2 : -1;
        if (c & 0xC0) return -1;
        off += 1 + c;
        if (++steps > 128) return -1;
    }
    return -1;
}

/* Returns the offset of the OPT record's CLASS field (= UDP payload size), or -1. */
static int find_opt(const uint8_t *p, int len)
{
    if (len < 12) return -1;
    int qd = rd16(p + 4), an = rd16(p + 6), ns = rd16(p + 8), ar = rd16(p + 10);
    int off = 12;

    for (int i = 0; i < qd; i++) {
        off = skip_name(p, len, off);
        if (off < 0 || off + 4 > len) return -1;
        off += 4;
    }
    int total = an + ns + ar;
    for (int i = 0; i < total; i++) {
        int name_off = off;
        off = skip_name(p, len, off);
        if (off < 0 || off + 10 > len) return -1;
        uint16_t type  = rd16(p + off);
        uint16_t rdlen = rd16(p + off + 8);
        if (i >= an + ns && type == 41 && p[name_off] == 0)
            return off + 2;
        off += 10;
        if (off + rdlen > len) return -1;
        off += rdlen;
    }
    return -1;
}

/* First question name as a lower-case dotted string. Returns length or -1. */
static int get_qname(const uint8_t *p, int len, char *out, int outsz)
{
    int off = 12, o = 0;
    if (len < 13 || rd16(p + 4) < 1) return -1;
    while (off < len) {
        uint8_t c = p[off++];
        if (c == 0) { out[o] = 0; return o; }
        if (c & 0xC0) return -1;
        if (off + c > len || o + c + 2 > outsz) return -1;
        if (o) out[o++] = '.';
        for (int i = 0; i < c; i++) {
            uint8_t ch = p[off++];
            out[o++] = (ch >= 'A' && ch <= 'Z') ? (char)(ch + 32) : (char)ch;
        }
    }
    return -1;
}

static int suffix_match(const char *name, int nlen, const char *suf, int slen)
{
    if (slen <= 0 || nlen < slen) return 0;
    if (memcmp(name + nlen - slen, suf, (size_t)slen) != 0) return 0;
    return nlen == slen || name[nlen - slen - 1] == '.';
}

static int make_listener(int port)
{
    int one = 1, zero = 0, bs = 8 << 20;
    int fd = socket(AF_INET6, SOCK_DGRAM | SOCK_NONBLOCK, 0);
    if (fd >= 0) {
        struct sockaddr_in6 a;
        memset(&a, 0, sizeof a);
        a.sin6_family = AF_INET6;
        a.sin6_addr = in6addr_any;
        a.sin6_port = htons(port);
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &zero, sizeof zero);
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof one);
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &bs, sizeof bs);
        setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &bs, sizeof bs);
        if (bind(fd, (struct sockaddr *)&a, sizeof a) == 0) return fd;
        close(fd);
    }
    fd = socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK, 0);
    if (fd < 0) return -1;
    struct sockaddr_in a4;
    memset(&a4, 0, sizeof a4);
    a4.sin_family = AF_INET;
    a4.sin_addr.s_addr = htonl(INADDR_ANY);
    a4.sin_port = htons(port);
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &one, sizeof one);
    setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &bs, sizeof bs);
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &bs, sizeof bs);
    if (bind(fd, (struct sockaddr *)&a4, sizeof a4) < 0) { close(fd); return -1; }
    return fd;
}

static void worker(int port, int edns_size)
{
    signal(SIGTERM, SIG_DFL);
    signal(SIGINT, SIG_DFL);

    int lfd = make_listener(port);
    if (lfd < 0) { perror("listen"); _exit(1); }

    int ufd[MAXR];
    int bs = 8 << 20;
    for (int r = 0; r < nroutes; r++) {
        ufd[r] = socket(AF_INET, SOCK_DGRAM | SOCK_NONBLOCK, 0);
        if (ufd[r] < 0 || connect(ufd[r], (const struct sockaddr *)&routes[r].up, sizeof routes[r].up) < 0) {
            perror("upstream"); _exit(1);
        }
        setsockopt(ufd[r], SOL_SOCKET, SO_RCVBUF, &bs, sizeof bs);
        setsockopt(ufd[r], SOL_SOCKET, SO_SNDBUF, &bs, sizeof bs);
    }

    struct entry *table = calloc(TABLE_SZ, sizeof *table);
    if (!table) _exit(1);
    uint16_t next = (uint16_t)(getpid() * 40503u);

    int ep = epoll_create1(0);
    struct epoll_event ev;
    memset(&ev, 0, sizeof ev);
    ev.events = EPOLLIN;
    ev.data.u32 = 0;                 epoll_ctl(ep, EPOLL_CTL_ADD, lfd, &ev);
    for (int r = 0; r < nroutes; r++) {
        ev.data.u32 = (uint32_t)(r + 1);
        epoll_ctl(ep, EPOLL_CTL_ADD, ufd[r], &ev);
    }

    uint8_t buf[BUF_SZ];
    struct epoll_event evs[MAXR + 1];

    for (;;) {
        int k = epoll_wait(ep, evs, MAXR + 1, 1000);
        if (k < 0) { if (errno == EINTR) continue; break; }
        time_t now = time(NULL);

        for (int i = 0; i < k; i++) {
            uint32_t id = evs[i].data.u32;
            if (id == 0) {
                /* ---- resolver -> dnstt-server (pick backend by query name) ---- */
                for (int j = 0; j < BATCH; j++) {
                    struct sockaddr_storage ss;
                    socklen_t sl = sizeof ss;
                    ssize_t n = recvfrom(lfd, buf, BUF_SZ, 0, (struct sockaddr *)&ss, &sl);
                    if (n < 0) break;
                    if (n < 12 || (buf[2] & 0x80)) continue;   /* not a query */

                    int r = 0;
                    if (nroutes > 1) {
                        char qn[256];
                        int ql = get_qname(buf, (int)n, qn, sizeof qn);
                        if (ql > 0) {
                            for (int q = 1; q < nroutes; q++) {
                                if (suffix_match(qn, ql, routes[q].suffix, routes[q].slen)) { r = q; break; }
                            }
                        }
                    }

                    uint16_t slot = next++;
                    struct entry *e = &table[slot];
                    e->addr = ss; e->alen = sl;
                    e->orig_id = rd16(buf);
                    e->ts = now; e->used = 1;

                    int o = find_opt(buf, (int)n);
                    if (o >= 0) {
                        e->has_opt = 1;
                        e->orig_size = rd16(buf + o);
                        if (e->orig_size < edns_size) wr16(buf + o, (uint16_t)edns_size);
                    } else {
                        e->has_opt = 0;
                    }
                    wr16(buf, slot);
                    send(ufd[r], buf, (size_t)n, 0);
                }
            } else {
                /* ---- dnstt-server -> resolver ---- */
                int r = (int)id - 1;
                if (r < 0 || r >= nroutes) continue;
                for (int j = 0; j < BATCH; j++) {
                    ssize_t n = recv(ufd[r], buf, BUF_SZ, 0);
                    if (n < 0) break;
                    if (n < 12 || !(buf[2] & 0x80)) continue;   /* not a response */

                    struct entry *e = &table[rd16(buf)];
                    if (!e->used || now - e->ts > ENTRY_TTL) continue;

                    wr16(buf, e->orig_id);
                    if (e->has_opt) {
                        int o = find_opt(buf, (int)n);
                        if (o >= 0) wr16(buf + o, e->orig_size);
                    }
                    sendto(lfd, buf, (size_t)n, 0, (struct sockaddr *)&e->addr, e->alen);
                    e->used = 0;
                }
            }
        }
    }
    _exit(0);
}

static int parse_up(const char *s, struct sockaddr_in *up)
{
    char host[64];
    const char *colon = strrchr(s, ':');
    if (!colon || (size_t)(colon - s) >= sizeof host) return -1;
    memcpy(host, s, (size_t)(colon - s));
    host[colon - s] = 0;
    memset(up, 0, sizeof *up);
    up->sin_family = AF_INET;
    up->sin_port = htons((uint16_t)atoi(colon + 1));
    return inet_pton(AF_INET, host, &up->sin_addr) == 1 ? 0 : -1;
}

int main(int argc, char **argv)
{
    int port = 53, size = 1800, workers = 2, opt, nr = 0;
    const char *upstr = "127.0.0.1:5300";
    const char *rarg[MAXR];

    while ((opt = getopt(argc, argv, "l:u:s:w:r:")) != -1) {
        switch (opt) {
        case 'l': port = atoi(optarg); break;
        case 'u': upstr = optarg; break;
        case 's': size = atoi(optarg); break;
        case 'w': workers = atoi(optarg); break;
        case 'r':
            if (nr >= MAXR - 1) { fprintf(stderr, "too many -r routes\n"); return 2; }
            rarg[nr++] = optarg;
            break;
        default:
            fprintf(stderr, "usage: %s [-l port] [-u host:port] [-s edns_size] [-w workers] [-r domain=host:port]...\n", argv[0]);
            return 2;
        }
    }
    if (size < 512) size = 512;
    if (size > 4096) size = 4096;
    if (workers < 1) workers = 1;
    if (workers > 16) workers = 16;

    if (parse_up(upstr, &routes[0].up) < 0) { fprintf(stderr, "bad -u\n"); return 2; }
    nroutes = 1;
    for (int i = 0; i < nr; i++) {
        const char *eq = strchr(rarg[i], '=');
        if (!eq || eq == rarg[i]) { fprintf(stderr, "bad -r (want domain=host:port)\n"); return 2; }
        size_t dl = (size_t)(eq - rarg[i]);
        struct route *rt = &routes[nroutes];
        if (dl >= sizeof rt->suffix) { fprintf(stderr, "domain too long\n"); return 2; }
        for (size_t j = 0; j < dl; j++) {
            char ch = rarg[i][j];
            rt->suffix[j] = (ch >= 'A' && ch <= 'Z') ? (char)(ch + 32) : ch;
        }
        rt->suffix[dl] = 0;
        if (dl && rt->suffix[dl - 1] == '.') rt->suffix[--dl] = 0;
        rt->slen = (int)dl;
        if (parse_up(eq + 1, &rt->up) < 0) { fprintf(stderr, "bad -r backend\n"); return 2; }
        nroutes++;
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof sa);
    sa.sa_handler = on_term;           /* no SA_RESTART: wait() must be interruptible */
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    fprintf(stderr, "edns-proxy: :%d -> %s (+%d domain route(s)), edns=%d, workers=%d\n",
            port, upstr, nroutes - 1, size, workers);

    for (int i = 0; i < workers; i++) {
        pid_t p = fork();
        if (p == 0) worker(port, size);
        if (p < 0) { perror("fork"); return 1; }
    }
    while (!g_stop) {
        pid_t p = wait(NULL);
        if (g_stop) break;
        if (p > 0) {                   /* respawn a dead worker */
            sleep(1);
            if (fork() == 0) worker(port, size);
        } else if (errno != EINTR) {
            break;
        }
    }
    return 0;
}
CEOF
}

build_proxy() {
  write_proxy_source "$TMPD/edns-proxy.c"
  gcc -O2 -Wall -o "$PROXY_BIN.new" "$TMPD/edns-proxy.c" \
    && mv -f "$PROXY_BIN.new" "$PROXY_BIN" \
    && chmod 755 "$PROXY_BIN"
}

# ----------------------------------------------------------------- TUNING
write_sysctl() {
  modprobe tcp_bbr 2>/dev/null || true
  local cc=""
  if grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
    cc="net.ipv4.tcp_congestion_control = bbr"
  fi
  # conntrack keys only exist when the nf_conntrack module is loaded (absent in
  # many containers/minimal kernels) -> only write them if they are really there
  modprobe nf_conntrack 2>/dev/null || true
  local ct=""
  if [[ -e /proc/sys/net/netfilter/nf_conntrack_max ]]; then
    ct="net.netfilter.nf_conntrack_max = 262144"
    [[ -e /proc/sys/net/netfilter/nf_conntrack_udp_timeout ]] && ct+=$'\n'"net.netfilter.nf_conntrack_udp_timeout = 60"
    [[ -e /proc/sys/net/netfilter/nf_conntrack_udp_timeout_stream ]] && ct+=$'\n'"net.netfilter.nf_conntrack_udp_timeout_stream = 120"
  fi
  local rw_max=134217728 rw_def=8388608 backlog=100000 udpmem="524288 1048576 2097152" tcp_rw=33554432
  if (( MEM_MB > 0 && MEM_MB <= 1536 )); then   # ~1GB box: stay lite, don't set ceilings the box can't back
    rw_max=33554432; rw_def=4194304; backlog=20000; udpmem="32768 65536 131072"; tcp_rw=16777216
  fi
  cat > /etc/sysctl.d/99-fastdns.conf <<EOF
# --- FastDns performance tuning ---
net.core.rmem_max = ${rw_max}
net.core.wmem_max = ${rw_max}
net.core.rmem_default = ${rw_def}
net.core.wmem_default = ${rw_def}
net.core.netdev_max_backlog = ${backlog}
net.core.somaxconn = 8192
net.core.default_qdisc = fq
net.ipv4.udp_mem = ${udpmem}
net.ipv4.udp_rmem_min = 16384
net.ipv4.udp_wmem_min = 16384
net.ipv4.tcp_rmem = 4096 262144 ${tcp_rw}
net.ipv4.tcp_wmem = 4096 262144 ${tcp_rw}
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_fastopen = 3
# keep the SSH/TCP side of the tunnel alive and detect dead peers quickly
net.ipv4.tcp_keepalive_time = 30
net.ipv4.tcp_keepalive_intvl = 10
net.ipv4.tcp_keepalive_probes = 6
net.ipv4.tcp_retries2 = 8
net.ipv4.tcp_notsent_lowat = 16384
${ct}
# MTU ${MTU} means DNS replies fragment at IP level: give reassembly more room
net.ipv4.ipfrag_high_thresh = 8388608
net.ipv4.ipfrag_low_thresh = 6291456
net.ipv4.ipfrag_time = 15
${cc}
EOF
  sysctl -e -q -p /etc/sysctl.d/99-fastdns.conf >/dev/null 2>&1 || true   # -e: ignore unknown keys; containers may reject some
  return 0
}

tune_ssh() {
  # Safe drop-in only: does NOT touch your root-login / password settings.
  [[ -d /etc/ssh/sshd_config.d ]] || { echo "no sshd_config.d, skipping"; return 1; }
  grep -Eqi '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' /etc/ssh/sshd_config \
    || { echo "sshd_config has no Include line, skipping"; return 1; }
  cat > /etc/ssh/sshd_config.d/10-fastdns.conf <<'EOF'
# FastDns: keep tunnels alive and allow many sessions
TCPKeepAlive yes
# server pings every 25s through the tunnel (keeps DNSTT busy/not idle) and
# tolerates ~10 min of DNS packet loss before dropping the session
ClientAliveInterval 25
ClientAliveCountMax 24
Compression no
IPQoS none
AllowTcpForwarding yes
MaxSessions 100
MaxStartups 100:30:200
UseDNS no
EOF
  mkdir -p /run/sshd
  if sshd -t 2>/dev/null; then
    systemctl reload "$(ssh_unit)" 2>/dev/null || true
  else
    rm -f /etc/ssh/sshd_config.d/10-fastdns.conf
    echo "sshd config test failed; drop-in removed"
    return 1
  fi
}

# ----------------------------------------------------------------- SERVICES
write_units() {
  local mtu_opt="" tport="$SSHD_PORT" oldt
  oldt="$(unit_target "$UNIT_DIR/server-sldns.service" 2>/dev/null)"
  case "$oldt" in "$V2_PORT_VMESS"|"$V2_PORT_VLESS"|"$V2_PORT_TROJAN"|"$V2_PORT_SS") tport="$oldt" ;; esac   # a reinstall keeps a V2Ray target
  if "$FASTDNS_DIR/$MAIN_BIN" -h 2>&1 | grep -q -- '-mtu'; then
    mtu_opt="-mtu ${MTU}"
  else
    echo "${MAIN_BIN} has no -mtu flag; relying on the EDNS proxy only"
  fi

  cat > /etc/systemd/system/server-sldns.service <<EOF
[Unit]
Description=FastDns Server (dnstt)
StartLimitIntervalSec=0
After=network-online.target $(ssh_unit).service
Wants=network-online.target

[Service]
Type=simple
User=${SVC_USER}
Group=${SVC_USER}
WorkingDirectory=${FASTDNS_DIR}
ExecStart=${FASTDNS_DIR}/${MAIN_BIN} -udp ${FASTDNS_LISTEN}:${FASTDNS_PORT} ${mtu_opt} -privkey-file ${FASTDNS_DIR}/server.key ${NS_DOMAIN} 127.0.0.1:${tport}
Restart=always
RestartSec=1
LimitNOFILE=1048576
Nice=-10
CPUSchedulingPolicy=other
OOMScoreAdjust=-500
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF

  cat > /etc/systemd/system/edns-proxy.service <<EOF
[Unit]
Description=EDNS Proxy for FastDns (C)
StartLimitIntervalSec=0
After=server-sldns.service
Wants=server-sldns.service

[Service]
Type=simple
User=${SVC_USER}
Group=${SVC_USER}
ExecStart=${PROXY_BIN} -l 53 -u 127.0.0.1:${FASTDNS_PORT} -s ${EDNS_SIZE} -w ${WORKERS}$(proxy_route_args)
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
Restart=always
RestartSec=1
LimitNOFILE=1048576
Nice=-10
OOMScoreAdjust=-500
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes

[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
}

# ----------------------------------------------------------------- NETWORK
free_port_53() {
  if svc_active systemd-resolved; then
    mkdir -p /etc/systemd/resolved.conf.d
    printf '[Resolve]\nDNSStubListener=no\n' > /etc/systemd/resolved.conf.d/10-fastdns.conf
    if [[ -L /etc/resolv.conf ]] && readlink -f /etc/resolv.conf | grep -q 'stub-resolv.conf'; then
      ln -sf /run/systemd/resolve/resolv.conf /etc/resolv.conf
    fi
    systemctl restart systemd-resolved
    sleep 1
  fi
  if udp_listening 53; then
    local owner
    owner="$(ss -lunpH 'sport = :53' | grep -o 'users:(("[^"]*"' | head -1 | cut -d'"' -f2)"
    echo "UDP port 53 is already used by: ${owner:-unknown}"
    echo "Stop it first, e.g.:  systemctl disable --now ${owner:-<service>}"
    return 1
  fi
}

open_firewall() {
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
    ufw allow 53/udp
  fi
  if command -v firewall-cmd >/dev/null 2>&1 && firewall-cmd --state >/dev/null 2>&1; then
    firewall-cmd --permanent --add-port=53/udp && firewall-cmd --reload
  fi
  if command -v iptables >/dev/null 2>&1; then
    iptables -C INPUT -p udp --dport 53 -j ACCEPT 2>/dev/null || iptables -I INPUT -p udp --dport 53 -j ACCEPT || true
  fi
  if command -v ip6tables >/dev/null 2>&1; then
    ip6tables -C INPUT -p udp --dport 53 -j ACCEPT 2>/dev/null || ip6tables -I INPUT -p udp --dport 53 -j ACCEPT || true
  fi
  if command -v iptables >/dev/null 2>&1; then
    iptables -t raw -C PREROUTING -p udp --dport 53 -j NOTRACK 2>/dev/null || iptables -t raw -I PREROUTING -p udp --dport 53 -j NOTRACK 2>/dev/null || true
    iptables -t raw -C OUTPUT -p udp --sport 53 -j NOTRACK 2>/dev/null || iptables -t raw -I OUTPUT -p udp --sport 53 -j NOTRACK 2>/dev/null || true
  fi
  if command -v netfilter-persistent >/dev/null 2>&1; then netfilter-persistent save || true; fi
  return 0
}

dns_roundtrip()  { dig +time=2 +tries=1 @127.0.0.1 "probe.${NS_DOMAIN}" TXT 2>/dev/null | grep -q 'status:'; }
spin_wait_dns()  { local i; for i in 1 2 3 4 5; do dns_roundtrip && return 0; sleep 1; done; return 1; }

# ----------------------------------------------------------------- RETUNE (change MTU / EDNS without reinstalling)
UNIT_DIR="${UNIT_DIR:-/etc/systemd/system}"

rewrite_units() {   # mtu edns
  local mtu="$1" edns="$2"
  local f
  for f in "$UNIT_DIR"/server-sldns.service "$UNIT_DIR"/server-sldns-*.service; do
    [[ -f "$f" ]] && sed -i -E "s/ -mtu [0-9]+/ -mtu ${mtu}/" "$f"
  done
  sed -i -E "s/ -s [0-9]+/ -s ${edns}/" "$UNIT_DIR/edns-proxy.service"
}

do_retune() {   # mtu [edns]
  local mtu="${1:-}" edns="${2:-${1:-}}"
  (( EUID == 0 )) || die "Run as root."
  [[ "$mtu" =~ ^[0-9]+$ && "$edns" =~ ^[0-9]+$ ]] || die "Usage: bash moded.sh --retune <MTU> [EDNS]   (e.g. --retune 1232)"
  (( mtu >= 512 && mtu <= 4096 && edns >= 512 && edns <= 4096 )) || die "MTU/EDNS must be between 512 and 4096"
  [[ -f "$UNIT_DIR/server-sldns.service" && -f "$UNIT_DIR/edns-proxy.service" ]] || die "FastDns is not installed yet."
  grep -q -- ' -mtu ' "$UNIT_DIR/server-sldns.service" || warn "This dnstt-server build runs without -mtu; only EDNS will change."
  rewrite_units "$mtu" "$edns"
  MTU="$mtu" write_sysctl
  tune_ssh >/dev/null 2>&1 || true
  open_firewall >/dev/null 2>&1 || true
  systemctl daemon-reload
  # shellcheck disable=SC2046
  systemctl restart server-sldns $(extra_names) edns-proxy
  sleep 2
  if svc_active server-sldns && svc_active edns-proxy; then
    ok "Retuned: MTU ${mtu}, EDNS ${edns}. Both services are running."
    if (( mtu > 1452 )); then warn "Above 1452 bytes replies fragment; if speed drops, try: bash moded.sh --retune 1232"; fi
  else
    die "A service failed after retuning: journalctl -u server-sldns -u edns-proxy -n 20"
  fi
  exit 0
}

do_retune_tunnel() {   # domain mtu  -> change the MTU of ONE tunnel; the other tunnels (SSH too) are not touched
  local dom="${1:-}" mtu="${2:-}" unit p tf svc edns; tf="$(tunnels_file)"
  (( EUID == 0 )) || die "Run as root."
  [[ "$mtu" =~ ^[0-9]+$ ]] && (( mtu >= 512 && mtu <= 4096 )) || die "Usage: bash moded.sh --retune-tunnel <domain> <MTU 512-4096>   (domains: bash moded.sh --tunnels)"
  [[ -f "$UNIT_DIR/server-sldns.service" ]] || die "FastDns is not installed yet."
  dom="${dom,,}"
  if [[ -z "$dom" || "$dom" == "$(main_domain)" ]]; then
    unit="$UNIT_DIR/server-sldns.service"; dom="$(main_domain) (main)"
  else
    p="$(awk -v d="$dom" '$1==d{print $2}' "$tf" 2>/dev/null)"
    [[ -n "$p" ]] || die "$dom is not a tunnel. See: bash moded.sh --tunnels"
    unit="$UNIT_DIR/server-sldns-${p}.service"
  fi
  grep -q -- ' -mtu ' "$unit" || die "This tunnel's dnstt-server runs without -mtu, so there is nothing to retune."
  sed -i -E "s/ -mtu [0-9]+/ -mtu ${mtu}/" "$unit"
  edns="$(sed -nE 's/.* -s ([0-9]+).*/\1/p' "$UNIT_DIR/edns-proxy.service" 2>/dev/null | head -n1)"
  if [[ -n "$edns" ]] && (( mtu > edns )); then
    warn "The EDNS proxy is set to ${edns}, so replies above that are cut. Raise it for all tunnels with: bash moded.sh --retune ${mtu}"
  fi
  svc="$(basename "$unit" .service)"
  systemctl daemon-reload
  systemctl restart "$svc"
  sleep 2
  if svc_active "$svc"; then
    ok "Tunnel ${dom}: MTU ${mtu}. Only this tunnel was restarted; the other tunnels keep running."
    (( mtu > 1452 )) && warn "Above 1452 bytes replies fragment; if it stalls, try: bash moded.sh --retune-tunnel ${dom%% *} 1232"
  else
    die "Service failed to restart: journalctl -u ${svc} -n 20"
  fi
  exit 0
}

# ----------------------------------------------------------------- WATCHDOG (auto-heal a stalled tunnel)
WATCHDOG_SCRIPT="/usr/local/bin/fastdns-watchdog.sh"
WATCHDOG_STATE="/run/fastdns-watchdog.fails"
WATCHDOG_SERVICE_FILE="/etc/systemd/system/fastdns-watchdog.service"
WATCHDOG_TIMER_FILE="/etc/systemd/system/fastdns-watchdog.timer"

write_watchdog() {
  cat > "$WATCHDOG_SCRIPT" <<EOF
#!/bin/bash
# Checks the DNS round-trip through server-sldns + edns-proxy every run.
# Two consecutive failures (about 2 minutes) restart both services, so a
# stalled/stuck tunnel self-heals instead of staying down until someone notices.
command -v dig >/dev/null 2>&1 || exit 0   # no dig installed: nothing we can safely check, skip
state="${WATCHDOG_STATE}"
fails=0; [[ -f "\$state" ]] && fails=\$(cat "\$state" 2>/dev/null || echo 0)
if dig +time=2 +tries=1 @127.0.0.1 "probe.${NS_DOMAIN}" TXT >/dev/null 2>&1; then
  echo 0 > "\$state"
  exit 0
fi
fails=\$(( fails + 1 ))
echo "\$fails" > "\$state"
if (( fails >= 2 )); then
  logger -t fastdns-watchdog "DNS round-trip failed \${fails}x - restarting server-sldns + edns-proxy"
  systemctl restart server-sldns edns-proxy
  echo 0 > "\$state"
fi
EOF
  chmod 755 "$WATCHDOG_SCRIPT"

  cat > "$WATCHDOG_SERVICE_FILE" <<EOF
[Unit]
Description=FastDns watchdog (one-shot check)
After=server-sldns.service edns-proxy.service

[Service]
Type=oneshot
ExecStart=${WATCHDOG_SCRIPT}
EOF

  cat > "$WATCHDOG_TIMER_FILE" <<'EOF'
[Unit]
Description=Run the FastDns watchdog every minute

[Timer]
OnBootSec=2min
OnUnitActiveSec=1min
AccuracySec=10s

[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable --now fastdns-watchdog.timer >/dev/null 2>&1
}

remove_watchdog() {
  systemctl disable --now fastdns-watchdog.timer >/dev/null 2>&1
  rm -f "$WATCHDOG_SCRIPT" "$WATCHDOG_SERVICE_FILE" "$WATCHDOG_TIMER_FILE" "$WATCHDOG_STATE"
  systemctl daemon-reload
}

# ----------------------------------------------------------------- FORWARD TARGET (SSH or V2Ray)
# Every dnstt-server forwards its tunnel to ONE local TCP port: SSH, or one of the
# Xray WebSocket inbounds of the V2Ray manager (loopback only). Xray opens a protocol's
# port only while that protocol has at least one active account.
V2_PORT_VMESS=10021; V2_PORT_VLESS=10022; V2_PORT_TROJAN=10023; V2_PORT_SS=10024      # raw TCP "DNSTT doors" (fast mode)
V2_OLD_VMESS=10001;  V2_OLD_VLESS=10002;  V2_OLD_TROJAN=10003;  V2_OLD_SS=10004       # older WebSocket inbounds (still recognised)

target_port() {   # ssh|vmess|vless|trojan|shadowsocks -> local port
  case "${1,,}" in
    ssh)    echo "$SSHD_PORT" ;;
    vmess)  echo "$V2_PORT_VMESS" ;;
    vless)  echo "$V2_PORT_VLESS" ;;
    trojan) echo "$V2_PORT_TROJAN" ;;
    shadowsocks|ss) echo "$V2_PORT_SS" ;;
    *)      return 1 ;;
  esac
}

target_label() {   # port -> text
  local p="$1"
  if   [[ "$p" == "$V2_PORT_VMESS"  ]]; then echo "V2Ray VMess :$p (fast raw TCP)"
  elif [[ "$p" == "$V2_PORT_VLESS"  ]]; then echo "V2Ray VLESS :$p (fast raw TCP)"
  elif [[ "$p" == "$V2_PORT_TROJAN" ]]; then echo "V2Ray Trojan :$p (fast raw TCP)"
  elif [[ "$p" == "$V2_PORT_SS"     ]]; then echo "V2Ray Shadowsocks :$p (fast raw TCP)"
  elif [[ "$p" == "$V2_OLD_VMESS"   ]]; then echo "V2Ray VMess :$p (older WebSocket mode)"
  elif [[ "$p" == "$V2_OLD_VLESS"   ]]; then echo "V2Ray VLESS :$p (older WebSocket mode)"
  elif [[ "$p" == "$V2_OLD_TROJAN"  ]]; then echo "V2Ray Trojan :$p (older WebSocket mode)"
  elif [[ "$p" == "$V2_OLD_SS"      ]]; then echo "V2Ray Shadowsocks :$p (older WebSocket mode)"
  else echo "SSH :$p"; fi
}

unit_target() { sed -nE 's/^ExecStart=.* 127\.0\.0\.1:([0-9]+)$/\1/p' "$1" 2>/dev/null; }   # unit file -> forward port
set_unit_target() { sed -i -E "/^ExecStart=/ s# [^ ]+\$# 127.0.0.1:${2}#" "$1"; }            # unit file, port

check_target() {   # name port  -> 1 = V2Ray is not installed
  local name="$1" port="$2"
  [[ "$name" == ssh ]] && return 0
  if [[ ! -f /etc/systemd/system/ff-xray.service ]]; then
    warn "V2Ray is not installed. Install it from the main menu and create a ${name^^} account first."
    return 1
  fi
  if ! ss -ltnH "sport = :${port}" 2>/dev/null | grep -q .; then
    warn "Nothing listens on 127.0.0.1:${port} yet. Create at least one ${name^^} account in the V2Ray manager (Xray only opens the port then)."
  fi
  return 0
}

do_set_target() {   # target [domain]
  local tgt="${1:-}" dom="${2:-}" port unit p tf svc; tf="$(tunnels_file)"
  (( EUID == 0 )) || die "Run as root."
  port="$(target_port "$tgt")" || die "Usage: bash moded.sh --set-target <ssh|vmess|vless|trojan|shadowsocks> [domain]"
  [[ -f "$UNIT_DIR/server-sldns.service" ]] || die "Install FastDns first (run moded.sh without options)."
  dom="${dom,,}"
  if [[ -z "$dom" || "$dom" == "$(main_domain)" ]]; then
    unit="$UNIT_DIR/server-sldns.service"; dom="$(main_domain) (main)"
  else
    p="$(awk -v d="$dom" '$1==d{print $2}' "$tf" 2>/dev/null)"
    [[ -n "$p" ]] || die "$dom is not a tunnel. See: bash moded.sh --tunnels"
    unit="$UNIT_DIR/server-sldns-${p}.service"
  fi
  check_target "${tgt,,}" "$port" || exit 1
  svc="$(basename "$unit" .service)"
  set_unit_target "$unit" "$port"
  systemctl daemon-reload
  systemctl restart "$svc"
  sleep 2
  if svc_active "$svc"; then
    ok "Tunnel ${dom} now forwards to $(target_label "$port")"
    if [[ "${tgt,,}" != ssh ]]; then
      info "Client: run dnstt-client, then in the V2Ray app use 127.0.0.1 + the dnstt-client port, network tcp, security none, the account's UUID/password. No path, no TLS."
    fi
  else
    die "Service failed to restart: journalctl -u ${svc} -n 20"
  fi
  exit 0
}

# ----------------------------------------------------------------- EXTRA TUNNELS (more domains = more parallel tunnels)
TUNNELS_FILE_NAME="tunnels.conf"
tunnels_file()  { printf '%s/%s' "$FASTDNS_DIR" "$TUNNELS_FILE_NAME"; }
extra_units()   { ls "$UNIT_DIR"/server-sldns-*.service 2>/dev/null; }
extra_names()   { local f; for f in $(extra_units); do basename "$f" .service; done; }
start_extras()  { local n; for n in $(extra_names); do systemctl start "$n" 2>/dev/null; done; return 0; }
stop_extras()   { local n; for n in $(extra_names); do systemctl stop "$n" 2>/dev/null; done; return 0; }

proxy_route_args() {   # prints " -r domain=127.0.0.1:port ..." from tunnels.conf
  local d p out="" tf; tf="$(tunnels_file)"
  [[ -s "$tf" ]] || return 0
  while read -r d p; do
    if [[ -n "$d" && "$p" =~ ^[0-9]+$ ]]; then out+=" -r ${d}=127.0.0.1:${p}"; fi
  done < "$tf"
  printf '%s' "$out"
}

refresh_proxy_unit() {   # rebuild the proxy ExecStart line from tunnels.conf
  local f="$UNIT_DIR/edns-proxy.service" cur edns workers up line
  cur="$(grep '^ExecStart=' "$f")"
  edns="$(sed -nE 's/.* -s ([0-9]+).*/\1/p' <<<"$cur")"
  workers="$(sed -nE 's/.* -w ([0-9]+).*/\1/p' <<<"$cur")"
  up="$(sed -nE 's/.* -u ([^ ]+).*/\1/p' <<<"$cur")"
  line="ExecStart=${PROXY_BIN} -l 53 -u ${up} -s ${edns} -w ${workers}$(proxy_route_args)"
  sed -i "s#^ExecStart=.*#${line}#" "$f"
}

main_domain() { sed -nE 's/^ExecStart=.*-privkey-file [^ ]+ ([^ ]+) [^ ]+$/\1/p' "$UNIT_DIR/server-sldns.service"; }

next_tunnel_port() {
  local p=$(( FASTDNS_PORT + 1 )) tf; tf="$(tunnels_file)"
  while awk -v p="$p" '$2==p{f=1} END{exit !f}' "$tf" 2>/dev/null || udp_listening "$p"; do p=$(( p + 1 )); done
  echo "$p"
}

do_add_tunnel() {   # domain [ssh|vmess|vless|trojan|shadowsocks]
  local dom="${1:-}" tgt="${2:-ssh}" tport port unit tf; tf="$(tunnels_file)"
  (( EUID == 0 )) || die "Run as root."
  dom="${dom,,}"
  valid_domain "$dom" || die "Usage: bash moded.sh --add-tunnel t2.example.com [ssh|vmess|vless|trojan|shadowsocks]"
  tport="$(target_port "$tgt")" || die "Target must be ssh, vmess, vless, trojan or shadowsocks."
  check_target "${tgt,,}" "$tport" || exit 1
  [[ -f "$UNIT_DIR/server-sldns.service" ]] || die "Install FastDns first (run moded.sh without options)."
  [[ "$dom" != "$(main_domain)" ]] || die "$dom is already the main tunnel."
  if [[ -f "$tf" ]] && awk -v d="$dom" '$1==d{f=1} END{exit !f}' "$tf"; then die "$dom was already added."; fi
  mkdir -p "$FASTDNS_DIR"; mkdir -p "$(dirname "$LOG_FILE")"; touch "$LOG_FILE"
  TMPD="$(mktemp -d)"; trap cleanup EXIT

  local bsel="${3:-}" mainbin
  mainbin="$(unit_bin "$UNIT_DIR/server-sldns.service")"; mainbin="${mainbin:-dnstt-server}"
  if [[ -n "$bsel" ]]; then
    bsel="$(bin_name "$bsel")" || die "Binary must be dnstt or slowdns."
  else
    ask_binary "$mainbin"; bsel="$REPLY_BIN"
  fi
  ensure_binary "$bsel" || die "${bsel} is not installed and could not be found. Put it in /root (or /root/slowdns), or set SLOWDNS_SRC=/path/to/slowdns"

  port="$(next_tunnel_port)"
  unit="$UNIT_DIR/server-sldns-${port}.service"
  sed -E "s#-udp ([0-9.]+):[0-9]+#-udp \1:${port}#; s#(-privkey-file [^ ]+) [^ ]+ ([^ ]+)\$#\1 ${dom} \2#; s#^Description=.*#Description=FastDns Server (dnstt) ${dom}#" \
    "$UNIT_DIR/server-sldns.service" > "$unit"
  sed -i -E "/^ExecStart=/ s#${FASTDNS_DIR}/(dnstt-server|slowdns) #${FASTDNS_DIR}/${bsel} #" "$unit"
  set_unit_target "$unit" "$tport"
  echo "${dom} ${port}" >> "$tf"

  info "Rebuilding the EDNS proxy with domain routing..."
  build_proxy >>"$LOG_FILE" 2>&1 || die "Proxy compile failed (see $LOG_FILE)"
  refresh_proxy_unit
  systemctl daemon-reload
  systemctl enable --now "server-sldns-${port}" >/dev/null 2>&1
  systemctl restart edns-proxy
  sleep 2
  if svc_active "server-sldns-${port}" && svc_active edns-proxy; then
    ok "Tunnel added: ${dom}  (${bsel}, backend 127.0.0.1:${port}, forwards to $(target_label "$tport"))"
    echo
    info "Now add this DNS record at your DNS provider (same ns host as before):"
    echo "    ${YELLOW}NS${NC}  ${dom}  ->  ns1.yourdomain.com"
    info "Clients use the same server.pub with domain ${dom}."
    info "Use a different resolver for each tunnel, so they do not share one rate limit."
  else
    die "Tunnel failed to start: journalctl -u server-sldns-${port} -n 20"
  fi
  exit 0
}

do_remove_tunnel() {   # domain
  local dom="${1:-}" tf port; tf="$(tunnels_file)"
  (( EUID == 0 )) || die "Run as root."
  dom="${dom,,}"
  [[ -s "$tf" ]] || die "No extra tunnels are configured."
  port="$(awk -v d="$dom" '$1==d{print $2}' "$tf")"
  [[ -n "$port" ]] || die "$dom is not an extra tunnel. See: bash moded.sh --tunnels"
  systemctl disable --now "server-sldns-${port}" >/dev/null 2>&1
  rm -f "$UNIT_DIR/server-sldns-${port}.service"
  awk -v d="$dom" '$1!=d' "$tf" > "$tf.new" && mv -f "$tf.new" "$tf"
  refresh_proxy_unit
  systemctl daemon-reload
  systemctl restart edns-proxy
  ok "Tunnel removed: ${dom}"
  exit 0
}

do_list_tunnels() {
  local tf d p st; tf="$(tunnels_file)"
  [[ -f "$UNIT_DIR/server-sldns.service" ]] || die "FastDns is not installed."
  st="stopped"; svc_active server-sldns && st="running"
  printf '  %s%-34s%s %-6s %-9s %-13s %s\n' "$WHITE" "DOMAIN" "$NC" "PORT" "STATUS" "BINARY" "FORWARDS TO"
  printf '  %-34s %-6s %-9s %-13s %s\n' "$(main_domain) (main)" "$FASTDNS_PORT" "$st" "$(unit_bin "$UNIT_DIR/server-sldns.service")" "$(target_label "$(unit_target "$UNIT_DIR/server-sldns.service")")"
  if [[ -s "$tf" ]]; then
    while read -r d p; do
      st="stopped"; svc_active "server-sldns-${p}" && st="running"
      printf '  %-34s %-6s %-9s %-13s %s\n' "$d" "$p" "$st" "$(unit_bin "$UNIT_DIR/server-sldns-${p}.service")" "$(target_label "$(unit_target "$UNIT_DIR/server-sldns-${p}.service")")"
    done < "$tf"
  fi
  exit 0
}

# ----------------------------------------------------------------- UNINSTALL
do_uninstall() {
  (( EUID == 0 )) || die "Run as root."
  banner
  echo "${WHITE}${BOLD}Removing FastDns...${NC}"
  systemctl disable --now edns-proxy server-sldns 2>/dev/null
  remove_watchdog
  local n
  for n in $(extra_names); do systemctl disable --now "$n" 2>/dev/null; rm -f "$UNIT_DIR/$n.service"; done
  if [[ -s "$FASTDNS_DIR/server.key" ]]; then
    mkdir -p /root/fastdns-keys-backup && cp -f "$FASTDNS_DIR"/server.key "$FASTDNS_DIR"/server.pub /root/fastdns-keys-backup/ 2>/dev/null
    ok "Keys backed up to /root/fastdns-keys-backup"
  fi
  rm -f /etc/systemd/system/server-sldns.service /etc/systemd/system/edns-proxy.service "$PROXY_BIN" \
        /etc/sysctl.d/99-fastdns.conf /etc/ssh/sshd_config.d/10-fastdns.conf
  rm -rf "$FASTDNS_DIR"
  if [[ -f /etc/systemd/resolved.conf.d/10-fastdns.conf ]]; then
    rm -f /etc/systemd/resolved.conf.d/10-fastdns.conf
    if [[ "$(readlink /etc/resolv.conf)" == "/run/systemd/resolve/resolv.conf" ]]; then
      ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
    fi
    systemctl restart systemd-resolved 2>/dev/null
  fi
  systemctl daemon-reload; sysctl --system >/dev/null 2>&1
  systemctl reload "$(ssh_unit)" 2>/dev/null
  ok "FastDns removed"
  exit 0
}

# ----------------------------------------------------------------- SUMMARY + MENU
show_summary() {
  local ip="$1" elapsed=$(( SECONDS - T0 ))
  echo
  dbx_top "$GREEN"
  dbx_center "$GREEN" "${WHITE}${BOLD}INSTALLATION COMPLETE${NC}"
  dbx_center "$GREEN" "${WHITE}Finished in ${elapsed}s  |  FastDns + EDNS Proxy${NC}"
  dbx_bot "$GREEN"

  echo; bx_top "$CYAN"
  bx_row "$CYAN" "${WHITE}${BOLD}SERVER INFORMATION${NC}"; bx_mid "$CYAN"
  bx_row "$CYAN" "${YELLOW}●${NC} Server IP    : ${WHITE}${ip}${NC}"
  bx_row "$CYAN" "${YELLOW}●${NC} Nameserver   : ${WHITE}${NS_DOMAIN}${NC}"
  bx_row "$CYAN" "${YELLOW}●${NC} SSH port     : ${WHITE}${SSHD_PORT}${NC}"
  bx_row "$CYAN" "${YELLOW}●${NC} EDNS proxy   : ${WHITE}UDP 53  (EDNS ${EDNS_SIZE})${NC}"
  bx_row "$CYAN" "${YELLOW}●${NC} FastDns      : ${WHITE}${FASTDNS_LISTEN}:${FASTDNS_PORT}  (MTU ${MTU})${NC}"
  bx_row "$CYAN" "${YELLOW}●${NC} Binary       : ${WHITE}${MAIN_BIN}${NC}"
  bx_row "$CYAN" "${YELLOW}●${NC} OS           : ${WHITE}${OS_NAME}${NC}"
  bx_bot "$CYAN"

  echo; bx_top "$CYAN"
  bx_row "$CYAN" "${WHITE}${BOLD}DNS RECORDS TO CREATE${NC}"; bx_mid "$CYAN"
  bx_row "$CYAN" "${YELLOW}A  ${NC} ns1.yourdomain.com  ->  ${WHITE}${ip}${NC}"
  bx_row "$CYAN" "${YELLOW}NS ${NC} ${NS_DOMAIN}"
  bx_row "$CYAN" "      ->  ns1.yourdomain.com"
  bx_bot "$CYAN"

  echo; bx_top "$CYAN"
  bx_row "$CYAN" "${WHITE}${BOLD}CLIENT EXAMPLE${NC}"; bx_mid "$CYAN"
  bx_row "$CYAN" "${GREEN}./dnstt-client -udp 8.8.8.8:53 \\${NC}"
  bx_row "$CYAN" "${GREEN}  -pubkey-file server.pub \\${NC}"
  bx_row "$CYAN" "${GREEN}  ${NS_DOMAIN} 127.0.0.1:1080${NC}"
  bx_bot "$CYAN"

  echo; bx_top "$CYAN"
  bx_row "$CYAN" "${WHITE}${BOLD}MANAGE${NC}"; bx_mid "$CYAN"
  bx_row "$CYAN" "${GREEN}systemctl restart server-sldns edns-proxy${NC}"
  bx_row "$CYAN" "${GREEN}journalctl -u server-sldns -f${NC}"
  bx_row "$CYAN" "${GREEN}ss -ulpn | grep -E ':53 |:${FASTDNS_PORT} '${NC}"
  bx_bot "$CYAN"

  if [[ -s "$FASTDNS_DIR/server.pub" ]]; then
    echo; echo "${WHITE}${BOLD}PUBLIC KEY (give this to clients):${NC}"
    echo "${GREEN}$(head -1 "$FASTDNS_DIR/server.pub")${NC}"
  fi
  echo
  echo "${DIM}Tuning raises limits for speed, but real DNS-tunnel throughput depends on${NC}"
  echo "${DIM}the resolver and network path; 20 MB/s is not guaranteed.${NC}"
  if [[ -n "$CONTACT_LINE" ]]; then echo; echo "${YELLOW}${BOLD}${CONTACT_LINE}${NC}"; fi
}

post_menu() {
  [[ -r /dev/tty ]] || return 0
  local opt
  while true; do
    echo; bx_top "$CYAN"
    bx_row "$CYAN" "${WHITE}${BOLD}POST-INSTALLATION OPTIONS${NC}"; bx_mid "$CYAN"
    bx_row "$CYAN" "${YELLOW}1.${NC} View service status"
    bx_row "$CYAN" "${YELLOW}2.${NC} Check listening ports"
    bx_row "$CYAN" "${YELLOW}3.${NC} Restart all services"
    bx_row "$CYAN" "${YELLOW}4.${NC} View installation log"
    bx_row "$CYAN" "${YELLOW}5.${NC} Test DNS functionality"
    bx_row "$CYAN" "${YELLOW}6.${NC} Show public key"
    bx_row "$CYAN" "${YELLOW}7.${NC} Exit"
    bx_bot "$CYAN"
    printf '%s%sSelect option [1-7]: %s' "$WHITE" "$BOLD" "$NC"
    read -r opt </dev/tty || break
    echo
    case "$opt" in
      1) systemctl status server-sldns edns-proxy --no-pager -l ;;
      2) echo "${WHITE}UDP:${NC}"; ss -ulpn | grep -E ':53 |:'"$FASTDNS_PORT"' '
         echo "${WHITE}TCP (ssh):${NC}"; ss -tlnp | grep -E ":${SSHD_PORT} " ;;
      3) systemctl restart server-sldns edns-proxy; sleep 2
         if svc_active server-sldns && svc_active edns-proxy; then ok "Services restarted"; else warn "A service failed to restart"; fi ;;
      4) tail -n 40 "$LOG_FILE" ;;
      5) if command -v dig >/dev/null 2>&1; then
           if dns_roundtrip; then ok "Proxy answered a DNS query"; else warn "No DNS answer from 127.0.0.1:53"; fi
         else warn "dig is not installed (apt install bind9-dnsutils)"; fi ;;
      6) cat "$FASTDNS_DIR/server.pub" ;;
      7|q|Q|"") break ;;
      *) warn "Invalid option" ;;
    esac
  done
  echo; echo "${GREEN}${BOLD}Done. $(date)${NC}"
}

# ----------------------------------------------------------------- MAIN
main() {
  case "${1:-}" in
    --uninstall) do_uninstall ;;
    --retune)    do_retune "${2:-}" "${3:-}" ;;
    --retune-tunnel) do_retune_tunnel "${2:-}" "${3:-}" ;;
    --add-tunnel)    do_add_tunnel "${2:-}" "${3:-}" "${4:-}" ;;
    --set-target)    do_set_target "${2:-}" "${3:-}" ;;
    --remove-tunnel) do_remove_tunnel "${2:-}" ;;
    --tunnels)       do_list_tunnels ;;
    --watchdog-install)
      (( EUID == 0 )) || die "Run as root."
      [[ -f "$UNIT_DIR/server-sldns.service" ]] || die "FastDns is not installed yet."
      write_watchdog && ok "Watchdog installed: checks the tunnel every minute and auto-restarts it after 2 failed checks in a row."
      exit 0 ;;
    --watchdog-remove)
      (( EUID == 0 )) || die "Run as root."
      remove_watchdog && ok "Watchdog removed."
      exit 0 ;;
    -h|--help)   sed -n '2,20p' "${BASH_SOURCE[0]:-$0}" 2>/dev/null | sed 's/^# \{0,1\}//'; exit 0 ;;
    "")          ;;
    *)           NS_DOMAIN="${NS_DOMAIN:-$1}" ;;
  esac

  if (( EUID != 0 )); then bad "Please run this script as root (sudo -i  or  su -)."; exit 1; fi
  mkdir -p "$(dirname "$LOG_FILE")"; : > "$LOG_FILE"; chmod 600 "$LOG_FILE"
  TMPD="$(mktemp -d)"
  trap cleanup EXIT
  trap on_int INT TERM
  local v
  for v in SSHD_PORT FASTDNS_PORT MTU EDNS_SIZE WORKERS; do
    [[ "${!v}" =~ ^[0-9]+$ ]] || die "$v must be a number (got '${!v}')"
  done

  hide_cursor
  banner
  detect_os
  ok "Detected ${OS_NAME} (${OS_ID} ${OS_VER:-rolling}) on $(uname -m)"
  show_cursor
  ask_domain
  ask_install_binary
  hide_cursor
  spin_try "Detecting server IP address" detect_ip_to_file
  SERVER_IP="$(cat "$TMPD/ip" 2>/dev/null)"; SERVER_IP="${SERVER_IP:-unknown}"
  ok "Server IP: ${WHITE}${BOLD}${SERVER_IP}${NC}"

  # ---------------------------------------------------------------- STEP 1
  step 1 "System check & dependencies"
  spin_run "Updating package lists" apt_update || die "apt update failed"
  spin_run "Installing gcc, curl, iproute2, openssh-server" \
    apt_install gcc libc6-dev curl ca-certificates iproute2 procps psmisc openssh-server \
    || die "Package installation failed"
  spin_try "Installing DNS test tools (dig)" apt_optional
  id "$SVC_USER" >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin "$SVC_USER"
  systemctl enable --now "$(ssh_unit)" >/dev/null 2>&1
  ok "Service account '${SVC_USER}' and SSH ready"
  step_end

  # ---------------------------------------------------------------- STEP 2
  step 2 "Fetching FastDns binary & keys"
  systemctl stop edns-proxy server-sldns >/dev/null 2>&1
  stop_extras
  mkdir -p "$FASTDNS_DIR"
  info "Source: ${GITHUB_BASE}"
  info "Binary: ${MAIN_BIN}"
  if [[ "$MAIN_BIN" == slowdns ]]; then
    if ! spin_try "Installing slowdns" fetch_slowdns; then
      if [[ -x "$FASTDNS_DIR/slowdns" ]]; then
        warn "slowdns not found, keeping the existing binary"
      else
        die "slowdns binary not found. Put 'slowdns' in /root (or /root/slowdns) or run with SLOWDNS_SRC=/path/to/slowdns"
      fi
    fi
  else
    if ! spin_try "Downloading dnstt-server" fetch_binary; then
      if [[ -x "$FASTDNS_DIR/dnstt-server" ]]; then
        warn "Download failed, keeping the existing binary"
      else
        warn "Repo download failed (private repo? set GITHUB_TOKEN). Trying a source build..."
        spin_run "Building dnstt-server from source (Go)" build_dnstt_from_source \
          || die "No dnstt-server binary available."
      fi
    fi
  fi
  precopy_other_binary
  timeout 5 "$FASTDNS_DIR/$MAIN_BIN" -h >/dev/null 2>&1; rc=$?
  if (( rc == 126 || rc == 127 )); then die "${MAIN_BIN} cannot run on this machine ($(uname -m))."; fi
  if spin_try "Downloading server.key & server.pub" fetch_keys; then
    ok "Keys loaded from repo"
  elif [[ -s "$FASTDNS_DIR/server.key" && -s "$FASTDNS_DIR/server.pub" ]]; then
    warn "Repo keys unavailable, keeping the existing keypair"
  else
    spin_run "Generating a new keypair" gen_keys || die "Key generation failed"
    warn "New keys generated: give clients the new server.pub"
  fi
  chmod 600 "$FASTDNS_DIR/server.key"; chmod 644 "$FASTDNS_DIR/server.pub"
  step_end

  # ---------------------------------------------------------------- STEP 3
  step 3 "Compiling the EDNS proxy (C)"
  spin_run "Compiling edns-proxy (gcc -O2)" build_proxy || die "Compilation failed (see log)"
  ok "Installed ${PROXY_BIN}  (EDNS ${EDNS_SIZE}, ${WORKERS} worker(s))"
  step_end

  # ---------------------------------------------------------------- STEP 4
  step 4 "Performance tuning"
  spin_run "Applying kernel network tuning (BBR, buffers, frag)" write_sysctl
  spin_try "Optimising SSH for many tunnel sessions" tune_ssh
  step_end

  # ---------------------------------------------------------------- STEP 5
  step 5 "Creating system services"
  chown -R "$SVC_USER:$SVC_USER" "$FASTDNS_DIR"
  spin_run "Writing server-sldns & edns-proxy units" write_units || die "Could not write services"
  step_end

  # ---------------------------------------------------------------- STEP 6
  step 6 "Network & firewall"
  spin_run "Freeing UDP port 53" free_port_53 || die "UDP port 53 is busy (see the message above)"
  spin_run "Opening UDP 53 in the firewall" open_firewall
  step_end

  # ---------------------------------------------------------------- STEP 7
  step 7 "Starting & verifying"
  systemctl enable server-sldns edns-proxy >/dev/null 2>&1
  systemctl restart server-sldns
  spin_wait "FastDns listening on ${FASTDNS_LISTEN}:${FASTDNS_PORT}" 15 udp_listening "$FASTDNS_PORT" \
    || { journalctl -u server-sldns -n 15 --no-pager 2>/dev/null | sed 's/^/      /'; die "server-sldns failed to start"; }
  start_extras
  systemctl restart edns-proxy
  spin_wait "EDNS proxy listening on UDP 53" 15 udp_listening 53 \
    || { journalctl -u edns-proxy -n 15 --no-pager 2>/dev/null | sed 's/^/      /'; die "edns-proxy failed to start"; }
  if svc_active server-sldns && svc_active edns-proxy; then ok "Both services are active"; else warn "A service is not active"; fi
  if command -v dig >/dev/null 2>&1; then
    spin_try "DNS round-trip through the proxy" spin_wait_dns
    spin_try "Installing the auto-heal watchdog" write_watchdog
  else
    warn "dig not available: skipping the auto-heal watchdog (install 'dig' and rerun to enable it)"
  fi
  step_end

  show_cursor
  show_summary "$SERVER_IP"
  post_menu
}

if [[ -z "${FASTDNS_SOURCE_ONLY:-}" ]]; then
  main "$@"
fi
FF_FASTDNS_MODED_EOF
    chmod 755 "$FASTDNS_MODED_SCRIPT"
}

run_fastdns_moded() {
    write_fastdns_moded_script
    bash "$FASTDNS_MODED_SCRIPT" "$@"
}

fastdns_installed() {
    [ -f "$FASTDNS_SERVICE_FILE" ]
}

fastdns_main_domain() {
    sed -nE 's/^ExecStart=.*-privkey-file [^ ]+ ([^ ]+) [^ ]+$/\1/p' "$FASTDNS_SERVICE_FILE" 2>/dev/null
}

fastdns_extra_domains() {
    [ -s "$FASTDNS_TUNNELS_FILE" ] && awk '{print $1}' "$FASTDNS_TUNNELS_FILE"
}

fastdns_target_label() {   # forward port -> text
    case "$1" in
        10021) echo "V2Ray VMess (127.0.0.1:10021, fast raw TCP)" ;;
        10022) echo "V2Ray VLESS (127.0.0.1:10022, fast raw TCP)" ;;
        10023) echo "V2Ray Trojan (127.0.0.1:10023, fast raw TCP)" ;;
        10024) echo "V2Ray Shadowsocks (127.0.0.1:10024, fast raw TCP)" ;;
        10001) echo "V2Ray VMess (127.0.0.1:10001, older WS mode - re-apply the target to speed it up)" ;;
        10002) echo "V2Ray VLESS (127.0.0.1:10002, older WS mode - re-apply the target to speed it up)" ;;
        10003) echo "V2Ray Trojan (127.0.0.1:10003, older WS mode - re-apply the target to speed it up)" ;;
        10004) echo "V2Ray Shadowsocks (127.0.0.1:10004, older WS mode - re-apply the target to speed it up)" ;;
        *)     echo "SSH (127.0.0.1:$1)" ;;
    esac
}

fastdns_pubkey() {
    head -1 "$FASTDNS_KEYS_PUB" 2>/dev/null
}

remove_legacy_dnstt() {
    # Removes the old visibleTech dnstt.service install (replaced by FastDns Moded).
    echo -e "${C_BLUE}🛑 Removing the old DNSTT service...${C_RESET}"
    systemctl stop dnstt.service > /dev/null 2>&1
    systemctl disable dnstt.service > /dev/null 2>&1
    if [ -f "$DNSTT_CONFIG_FILE" ]; then
        source "$DNSTT_CONFIG_FILE"
        if [[ "$DNSTT_RECORDS_MANAGED" == "true" ]]; then
            echo -e "${C_BLUE}🗑️ Removing auto-generated DNS records...${C_RESET}"
            curl -s -X DELETE "https://desec.io/api/v1/domains/$DESEC_DOMAIN/rrsets/$TUNNEL_SUBDOMAIN/NS/" \
                 -H "Authorization: Token $DESEC_TOKEN" > /dev/null
            curl -s -X DELETE "https://desec.io/api/v1/domains/$DESEC_DOMAIN/rrsets/$NS_SUBDOMAIN/A/" \
                 -H "Authorization: Token $DESEC_TOKEN" > /dev/null
            if [[ "$HAS_IPV6" == "true" ]]; then
                curl -s -X DELETE "https://desec.io/api/v1/domains/$DESEC_DOMAIN/rrsets/$NS_SUBDOMAIN/AAAA/" \
                     -H "Authorization: Token $DESEC_TOKEN" > /dev/null
            fi
        fi
    fi
    rm -f "$DNSTT_SERVICE_FILE" "$DNSTT_BINARY" "$DNSTT_CONFIG_FILE"
    rm -rf "$DNSTT_KEYS_DIR"
    systemctl daemon-reload
    chattr -i /etc/resolv.conf &>/dev/null
    systemctl unmask systemd-resolved &>/dev/null
    systemctl enable systemd-resolved &>/dev/null
    systemctl start systemd-resolved &>/dev/null
    echo -e "${C_GREEN}✅ Old DNSTT removed.${C_RESET}"
}

show_dnstt_details() {
    if ! fastdns_installed; then
        echo -e "\n${C_YELLOW}ℹ️ FastDns (DNSTT) is not installed. Details are unavailable.${C_RESET}"
        return
    fi
    local main_dom pub mtu edns fwd extra d p ef
    main_dom=$(fastdns_main_domain)
    pub=$(fastdns_pubkey)
    mtu=$(sed -nE 's/^ExecStart=.* -mtu ([0-9]+) .*/\1/p' "$FASTDNS_SERVICE_FILE")
    fwd=$(sed -nE 's/^ExecStart=.* ([^ ]+)$/\1/p' "$FASTDNS_SERVICE_FILE")
    edns=$(sed -nE 's/^ExecStart=.* -s ([0-9]+) .*/\1/p' "$FASTDNS_EDNS_SERVICE_FILE" 2>/dev/null)

    echo -e "\n${C_GREEN}=====================================================${C_RESET}"
    echo -e "${C_GREEN}        📡 DNSTT (FastDns Moded) Connection Details    ${C_RESET}"
    echo -e "${C_GREEN}=====================================================${C_RESET}"
    echo -e "\n${C_WHITE}Your connection details:${C_RESET}"
    echo -e "  - ${C_CYAN}Tunnel Domain:${C_RESET} ${C_YELLOW}${main_dom:-unknown}${C_RESET}"
    if [ -s "$FASTDNS_TUNNELS_FILE" ]; then
        while read -r d p; do
            [[ -n "$d" ]] || continue
            ef=$(sed -nE 's/^ExecStart=.* ([^ ]+)$/\1/p' "/etc/systemd/system/server-sldns-${p}.service" 2>/dev/null)
            echo -e "  - ${C_CYAN}Extra Tunnel:${C_RESET}  ${C_YELLOW}$d${C_RESET} -> $(fastdns_target_label "${ef##*:}")"
        done < "$FASTDNS_TUNNELS_FILE"
    fi
    echo -e "  - ${C_CYAN}Public Key:${C_RESET}    ${C_YELLOW}${pub:-unknown}${C_RESET}"
    fwd=${fwd:-127.0.0.1:22}
    echo -e "  - ${C_CYAN}Forwarding To:${C_RESET} ${C_YELLOW}$(fastdns_target_label "${fwd##*:}")${C_RESET}"
    [[ -n "$mtu" ]] && echo -e "  - ${C_CYAN}MTU Value:${C_RESET}     ${C_YELLOW}$mtu${C_RESET}"
    [[ -n "$edns" ]] && echo -e "  - ${C_CYAN}EDNS Size:${C_RESET}     ${C_YELLOW}$edns${C_RESET}"
    echo -e "  - ${C_CYAN}Listening:${C_RESET}     ${C_YELLOW}UDP 53 (EDNS proxy)${C_RESET}"
    echo -e "\n${C_DIM}Client: ./dnstt-client -udp 8.8.8.8:53 -pubkey-file server.pub ${main_dom:-<domain>} 127.0.0.1:1080${C_RESET}"
    case "${fwd##*:}" in
        10021|10022|10023)
            echo -e "${C_DIM}V2Ray app: address 127.0.0.1, port 1080 (the dnstt-client port), network tcp, security none,${C_RESET}"
            echo -e "${C_DIM}UUID/password of the account. No path, no TLS. Device limits do not apply through DNSTT.${C_RESET}" ;;
        10001|10002|10003)
            echo -e "${C_YELLOW}This tunnel uses the older WebSocket mode (network ws, path /vless ...).${C_RESET}"
            echo -e "${C_DIM}Menu option 9 (Set forward target) again to switch it to the faster raw TCP mode.${C_RESET}" ;;
    esac
    echo -e "${C_DIM}Use these details in your client configuration.${C_RESET}"
}

fastdns_write_v2ray_config() {   # users.json  account  NS  resolver-ip  local-port  out-file
    python3 - "$@" <<'PYEOF'
import json, os, sys
users_file, name, ns, resolver, lport, out = sys.argv[1:7]
pubkey = sys.argv[7] if len(sys.argv) > 7 else ''
u = json.load(open(users_file))[name]
proto, ident, port = u['proto'], u['id'], int(lport)
if proto in ('vmess', 'vless'):
    import uuid as _uuid
    try:
        ident = str(_uuid.UUID(str(ident)))
    except ValueError:
        ident = str(_uuid.uuid5(_uuid.UUID(int=0), str(ident)))
method = u.get('method') or 'chacha20-ietf-poly1305'
if proto == 'vless':
    settings = {'vnext': [{'address': '127.0.0.1', 'port': port,
                           'users': [{'encryption': 'none', 'id': ident, 'level': 8}]}]}
elif proto == 'vmess':
    settings = {'vnext': [{'address': '127.0.0.1', 'port': port,
                           'users': [{'id': ident, 'alterId': 0, 'security': 'auto', 'level': 8}]}]}
elif proto == 'shadowsocks':
    settings = {'servers': [{'address': '127.0.0.1', 'port': port, 'method': method, 'password': ident, 'level': 8}]}
else:
    settings = {'servers': [{'address': '127.0.0.1', 'port': port, 'password': ident, 'level': 8}]}
cfg = {
    'inbounds': [],
    'outbounds': [{
        'mux': {'enabled': False},
        'protocol': proto,
        'settings': settings,
        'streamSettings': {'network': 'tcp'},
        'tag': proto.upper(),
    }],
    'policy': {'levels': {'8': {'connIdle': 300, 'downlinkOnly': 1, 'handshake': 4, 'uplinkOnly': 1}}},
    'version': '645',
    'slowdnsEnabled': 'true',
    'slowdnsServer': ns,
    'dnsResolver': resolver,
    'protections': {},
}
if pubkey:                                    # one file with everything: V2Ray account + DNSTT NS, resolver and key
    cfg['slowdnsPublicKey'] = pubkey
fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, 'w') as f:
    json.dump(cfg, f, indent=4)
    f.write('\n')
# the same account as one simple link (V2Ray part + DNSTT extras), like the TLS / none TLS / GRPC links
import base64, urllib.parse
qz = lambda v: urllib.parse.quote(str(v), safe='')
extra = '&slowdnsServer=' + qz(ns) + ('&slowdnsPublicKey=' + qz(pubkey) if pubkey else '') + '&dnsResolver=' + qz(resolver)
tag = qz(name)
if proto == 'vless':
    link = 'vless://%s@127.0.0.1:%d?type=tcp&security=none&encryption=none%s#%s' % (ident, port, extra, tag)
elif proto == 'shadowsocks':
    ui = base64.urlsafe_b64encode(('%s:%s' % (method, ident)).encode()).decode().rstrip('=')
    link = 'ss://%s@127.0.0.1:%d?type=tcp&security=none%s#%s' % (ui, port, extra, tag)
elif proto == 'trojan':
    link = 'trojan://%s@127.0.0.1:%d?type=tcp&security=none%s#%s' % (ident, port, extra, tag)
else:
    obj = {'v': '2', 'ps': name, 'add': '127.0.0.1', 'port': str(port), 'id': ident, 'aid': '0', 'scy': 'auto',
           'net': 'tcp', 'type': 'none', 'host': '', 'path': '', 'tls': '', 'slowdnsServer': ns, 'dnsResolver': resolver}
    if pubkey:
        obj['slowdnsPublicKey'] = pubkey
    link = 'vmess://' + base64.b64encode(json.dumps(obj, separators=(',', ':')).encode()).decode()
print('LINK ' + link)
PYEOF
}

fastdns_gen_v2ray_config() {
    if ! fastdns_installed; then
        echo -e "${C_YELLOW}ℹ️ FastDns is not installed yet.${C_RESET}"; return
    fi
    if ! v2ray_installed || [[ ! -s "$V2_DIR/users.json" ]]; then
        echo -e "${C_YELLOW}ℹ️ Install V2Ray and create an account first.${C_RESET}"; return
    fi
    _v2_pick_user "" "--- Select the V2Ray account for the config ---"
    [[ -z "$V2_SELECTED" || "$V2_SELECTED" == "NO_USERS" ]] && return
    local acct="$V2_SELECTED" proto want ns res rip lport out cur unit p yn
    proto=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]]["proto"])' "$V2_DIR/users.json" "$acct" 2>/dev/null)
    case "$proto" in
        vmess) want=10021 ;; vless) want=10022 ;; trojan) want=10023 ;; shadowsocks) want=10024 ;;
        *) echo -e "${C_RED}❌ Could not read the account.${C_RESET}"; return ;;
    esac
    echo; run_fastdns_moded --tunnels; echo
    read -p "👉 NS domain for the config (empty = $(fastdns_main_domain)): " ns
    ns=${ns:-$(fastdns_main_domain)}
    ns=${ns,,}
    if ! [[ "$ns" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]]; then
        echo -e "${C_RED}❌ Invalid domain.${C_RESET}"; return
    fi
    read -p "👉 DNS resolver (IP or hostname, e.g. dns1.halotel.co.tz): " res
    [[ -z "$res" ]] && { echo -e "${C_RED}❌ A resolver is required.${C_RESET}"; return; }
    if [[ "$res" =~ ^[0-9.]+$ ]]; then
        rip="$res"
    else
        rip=$(getent ahostsv4 "$res" 2>/dev/null | awk 'NR==1{print $1}')
        if [[ -z "$rip" ]]; then
            echo -e "${C_RED}❌ Could not resolve $res. Enter its IP address instead.${C_RESET}"; return
        fi
        echo -e "${C_DIM}   $res -> $rip${C_RESET}"
    fi
    read -p "👉 Local SlowDNS port used by the app (empty = 10109): " lport
    lport=${lport:-10109}
    if ! [[ "$lport" =~ ^[0-9]{2,5}$ ]] || (( lport > 65535 )); then
        echo -e "${C_RED}❌ Invalid port.${C_RESET}"; return
    fi

    # the tunnel for this NS must forward to this account's protocol port
    if [[ "$ns" == "$(fastdns_main_domain)" ]]; then
        unit="/etc/systemd/system/server-sldns.service"
    else
        p=$(awk -v d="$ns" '$1==d{print $2}' "$FASTDNS_TUNNELS_FILE" 2>/dev/null)
        [[ -n "$p" ]] && unit="/etc/systemd/system/server-sldns-${p}.service" || unit=""
    fi
    if [[ -z "$unit" ]]; then
        echo -e "${C_YELLOW}⚠️ $ns is not one of your tunnel domains. The config is still created.${C_RESET}"
    else
        cur=$(sed -nE 's/^ExecStart=.* ([^ ]+)$/\1/p' "$unit" 2>/dev/null); cur=${cur##*:}
        if [[ "$cur" != "$want" ]]; then
            echo -e "${C_YELLOW}⚠️ $ns currently forwards to: $(fastdns_target_label "$cur")${C_RESET}"
            echo -e "${C_YELLOW}   This ${proto^^} account needs it to forward to port $want.${C_RESET}"
            read -p "👉 Switch $ns to V2Ray ${proto^^} now? (y/N): " yn
            if [[ "$yn" =~ ^[Yy]$ ]]; then
                echo; run_fastdns_moded --set-target "$proto" "$ns"; echo
            fi
        fi
    fi

    out="/root/slowdns-v2ray-${acct}.json"
    local wout dlink
    wout=$(fastdns_write_v2ray_config "$V2_DIR/users.json" "$acct" "$ns" "$rip" "$lport" "$out" "$(fastdns_pubkey)") || {
        echo -e "${C_RED}❌ Failed to create the config.${C_RESET}"; return; }
    dlink=$(printf '%s\n' "$wout" | sed -n 's/^LINK //p' | head -n1)
    echo -e "\n${C_GREEN}✅ Config created:${C_RESET} ${C_YELLOW}$out${C_RESET}\n"
    cat "$out"
    echo
    [[ -n "$dlink" ]] && echo -e "${C_CYAN}Link DNSTT (one simple link):${C_RESET}\n${C_YELLOW}${dlink}${C_RESET}\n"
    echo -e "${C_CYAN}Public key (if the app asks for it):${C_RESET} ${C_YELLOW}$(fastdns_pubkey)${C_RESET}"
    echo -e "${C_DIM}Account: $acct (${proto^^}), raw TCP outbound. Device limits do not apply through SlowDNS.${C_RESET}"
}

fastdns_manage_menu() {
    while true; do
        clear; show_banner
        echo -e "${C_BOLD}${C_PURPLE}--- 📡 DNSTT (FastDns Moded) Management ---${C_RESET}"
        local st="${C_STATUS_I}Inactive${C_RESET}" px="${C_STATUS_I}Inactive${C_RESET}"
        systemctl is-active --quiet server-sldns && st="${C_STATUS_A}Active${C_RESET}"
        systemctl is-active --quiet edns-proxy && px="${C_STATUS_A}Active${C_RESET}"
        echo -e "\n${C_WHITE}DNSTT server:${C_RESET} ${st}"
        echo -e "${C_WHITE}EDNS proxy:${C_RESET}   ${px}"
        echo -e "\n${C_BOLD}Select an action:${C_RESET}\n"
        printf "  ${C_CHOICE}[ 1]${C_RESET} %-45s\n" "📋 Show connection details / public key"
        printf "  ${C_CHOICE}[ 2]${C_RESET} %-45s\n" "🎚️ Retune MTU / EDNS size"
        printf "  ${C_CHOICE}[ 3]${C_RESET} %-45s\n" "➕ Add extra tunnel domain (more speed)"
        printf "  ${C_CHOICE}[ 4]${C_RESET} %-45s\n" "➖ Remove extra tunnel domain"
        printf "  ${C_CHOICE}[ 5]${C_RESET} %-45s\n" "📃 List tunnels"
        printf "  ${C_CHOICE}[ 6]${C_RESET} %-45s\n" "🔄 Restart DNSTT + EDNS proxy"
        printf "  ${C_CHOICE}[ 7]${C_RESET} %-45s\n" "📜 View logs (last 30 lines)"
        printf "  ${C_CHOICE}[ 8]${C_RESET} %-45s\n" "♻️ Reinstall / update (binary, keys, proxy)"
        printf "  ${C_CHOICE}[ 9]${C_RESET} %-45s\n" "🔀 Set forwarding target (SSH / V2Ray)"
        printf "  ${C_CHOICE}[10]${C_RESET} %-45s\n" "🧩 Generate V2Ray SlowDNS config (NS + resolver)"
        printf "  ${C_CHOICE}[11]${C_RESET} %-45s\n" "🚀 Retune ONE tunnel (e.g. the V2Ray one only)"
        echo -e "\n  ${C_WARN}[ 0]${C_RESET} ↩️ Return"
        echo
        if ! read -r -p "$(echo -e ${C_PROMPT}"👉 Select an option: "${C_RESET})" choice; then
            echo
            return
        fi
        case $choice in
            1) show_dnstt_details; press_enter ;;
            2)
                local mtu edns
                read -p "👉 Enter MTU (e.g. 1232, 1400, 1452, 1800) [1800]: " mtu
                mtu=${mtu:-1800}
                read -p "👉 Enter EDNS size [$mtu]: " edns
                edns=${edns:-$mtu}
                echo
                run_fastdns_moded --retune "$mtu" "$edns"
                press_enter ;;
            3)
                local nd nt
                read -p "👉 Enter the new tunnel domain (e.g. t2.example.com): " nd
                if [[ -n "$nd" ]]; then
                    echo -e "\n  Forward this tunnel to:  ${C_CHOICE}[1]${C_RESET} SSH   ${C_CHOICE}[2]${C_RESET} V2Ray VMess   ${C_CHOICE}[3]${C_RESET} V2Ray VLESS   ${C_CHOICE}[4]${C_RESET} V2Ray Trojan   ${C_CHOICE}[5]${C_RESET} V2Ray Shadowsocks"
                    read -p "👉 Choose [1-5] (default 1): " nt
                    case ${nt:-1} in 2) nt=vmess ;; 3) nt=vless ;; 4) nt=trojan ;; 5) nt=shadowsocks ;; *) nt=ssh ;; esac
                    echo
                    run_fastdns_moded --add-tunnel "$nd" "$nt"
                fi
                press_enter ;;
            4)
                local rd
                echo; run_fastdns_moded --tunnels
                echo
                read -p "👉 Enter the tunnel domain to remove: " rd
                echo
                [[ -n "$rd" ]] && run_fastdns_moded --remove-tunnel "$rd"
                press_enter ;;
            5) echo; run_fastdns_moded --tunnels; press_enter ;;
            6)
                echo -e "\n${C_BLUE}🔄 Restarting FastDns services...${C_RESET}"
                local -a svcs=(server-sldns)
                local f
                for f in /etc/systemd/system/server-sldns-*.service; do
                    [ -f "$f" ] && svcs+=("$(basename "$f" .service)")
                done
                svcs+=(edns-proxy)
                systemctl restart "${svcs[@]}"
                sleep 2
                if systemctl is-active --quiet server-sldns && systemctl is-active --quiet edns-proxy; then
                    echo -e "${C_GREEN}✅ Services restarted.${C_RESET}"
                else
                    echo -e "${C_RED}❌ A service failed to restart.${C_RESET}"
                fi
                press_enter ;;
            7)
                echo; journalctl -u server-sldns -u edns-proxy -n 30 --no-pager
                press_enter ;;
            8)
                read -p "👉 Reinstall/update FastDns now? (y/n): " rc
                if [[ "$rc" == "y" || "$rc" == "Y" ]]; then
                    run_fastdns_moded
                fi
                press_enter ;;
            9)
                local tt td
                echo; run_fastdns_moded --tunnels
                echo -e "\n  Forward to:  ${C_CHOICE}[1]${C_RESET} SSH   ${C_CHOICE}[2]${C_RESET} V2Ray VMess   ${C_CHOICE}[3]${C_RESET} V2Ray VLESS   ${C_CHOICE}[4]${C_RESET} V2Ray Trojan   ${C_CHOICE}[5]${C_RESET} V2Ray Shadowsocks"
                read -p "👉 Choose [1-5]: " tt
                case $tt in 1) tt=ssh ;; 2) tt=vmess ;; 3) tt=vless ;; 4) tt=trojan ;; 5) tt=shadowsocks ;; *) tt="" ;; esac
                if [[ -z "$tt" ]]; then
                    invalid_option
                else
                    read -p "👉 Tunnel domain (empty = main tunnel): " td
                    echo
                    run_fastdns_moded --set-target "$tt" "$td"
                fi
                press_enter ;;
            10) fastdns_gen_v2ray_config; press_enter ;;
            11)
                local rtd rtm
                echo; run_fastdns_moded --tunnels
                echo -e "\n${C_DIM}Only the tunnel you pick is restarted, so the SSH tunnel keeps its speed.${C_RESET}"
                echo -e "${C_DIM}Try 1232 first, then 1452. Keep the highest value that stays stable.${C_RESET}"
                read -p "👉 Tunnel domain (empty = main tunnel): " rtd
                read -p "👉 MTU for it (e.g. 1232, 1452) [1232]: " rtm
                rtm=${rtm:-1232}
                echo
                run_fastdns_moded --retune-tunnel "$rtd" "$rtm"
                press_enter ;;
            0) return ;;
            *) invalid_option ;;
        esac
    done
}

install_dnstt() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 📡 DNSTT (FastDns Moded) ---${C_RESET}"

    if [ -f "$DNSTT_SERVICE_FILE" ]; then
        echo -e "\n${C_YELLOW}⚠️ An old visibleTech DNSTT install was found.${C_RESET}"
        echo -e "${C_DIM}It will be removed and replaced by FastDns Moded (DNSTT + EDNS proxy).${C_RESET}"
        read -p "👉 Continue? (y/n): " legacy_confirm
        if [[ "$legacy_confirm" != "y" && "$legacy_confirm" != "Y" ]]; then
            echo -e "\n${C_YELLOW}❌ Cancelled.${C_RESET}"
            return
        fi
        remove_legacy_dnstt
    fi

    if fastdns_installed; then
        fastdns_manage_menu
        return
    fi

    echo -e "\n${C_DIM}Ubuntu 20.04 - 26.04 and Debian 10 - 13 (apt based). Binary and keys come from the FastDns Moded repo.${C_RESET}\n"
    run_fastdns_moded
}

uninstall_dnstt() {
    echo -e "\n${C_BOLD}${C_PURPLE}--- 🗑️ Uninstalling DNSTT (FastDns Moded) ---${C_RESET}"
    local has_new=false has_old=false
    fastdns_installed && has_new=true
    [ -f "$DNSTT_SERVICE_FILE" ] && has_old=true
    if ! $has_new && ! $has_old && [ ! -d "$FASTDNS_DIR" ]; then
        rm -rf "$FASTDNS_MODED_DIR"
        echo -e "${C_YELLOW}ℹ️ DNSTT does not appear to be installed, skipping.${C_RESET}"
        return
    fi
    local confirm="y"
    if [[ "$UNINSTALL_MODE" != "silent" ]]; then
        read -p "👉 Are you sure you want to uninstall DNSTT? (y/n): " confirm
    fi
    if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
        echo -e "\n${C_YELLOW}❌ Uninstallation cancelled.${C_RESET}"
        return
    fi
    if $has_old; then
        remove_legacy_dnstt
    fi
    if $has_new || [ -d "$FASTDNS_DIR" ]; then
        run_fastdns_moded --uninstall
    fi
    rm -rf "$FASTDNS_MODED_DIR"
    echo -e "\n${C_GREEN}✅ DNSTT has been successfully uninstalled.${C_RESET}"
}

# ====================================================================
# --- V2Ray (Xray) Manager: VMess / VLESS / Trojan / Shadowsocks over WS + gRPC ---
# nginx fronts TLS/non-TLS ports, Xray does the protocols, the limiter
# service counts bandwidth per account and switches accounts off when a
# quota or the expiry is reached. Extra files come from the FastDns
# Moded repo folder "V2RAY MODED" (see V2_REPO_BASE) with built-in
# fallbacks, so the install also works when that folder is empty.
# ====================================================================

v2() {
    FFV2_DIR="$V2_DIR" python3 "$V2_MANAGER" "$@"
}

v2ray_installed() {
    [ -f "$V2_XRAY_SERVICE_FILE" ] && [ -f "$V2_MANAGER" ]
}

write_v2ray_manager() {
    mkdir -p "$V2_LIB_DIR"
    cat > "$V2_MANAGER" <<'FF_V2RAY_PY_EOF'
#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
visibleTech V2Ray (Xray) manager   -   VMess / VLESS / Trojan / Shadowsocks  (WS + gRPC)

  * keeps the accounts (users.json) and the live traffic counters (usage.json)
  * renders the Xray config and the nginx front config from those files
  * `daemon` polls the Xray stats API, counts bandwidth per user, and takes a
    user out of the config when the total/daily quota or the expiry is reached
  * works on Python 3.6+  (Ubuntu 18.04 - 26.04, all Debian)

Layout (all of it can be moved with the FFV2_DIR environment variable):
  /etc/visibleTech/v2ray/{settings.json,users.json,usage.json,config.json,nginx.conf}
"""
FFV2RAY_API = 3

import argparse
import base64
import contextlib
import fcntl
import ipaddress
import json
import math
import os
import pwd
import re
import shutil
import socket
import subprocess
import sys
import time
import urllib.parse
import uuid

os.environ['TZ'] = 'EAT-3'      # East Africa Time (UTC+3): every local time this program writes is EAT
if hasattr(time, 'tzset'):
    time.tzset()

V2_DIR = os.environ.get('FFV2_DIR', '/etc/visibleTech/v2ray')
SETTINGS_FILE = os.path.join(V2_DIR, 'settings.json')
USERS_FILE = os.path.join(V2_DIR, 'users.json')
USAGE_FILE = os.path.join(V2_DIR, 'usage.json')
XRAY_CONF = os.path.join(V2_DIR, 'config.json')
NGINX_CONF = os.path.join(V2_DIR, 'nginx.conf')
SITE_DIR = os.environ.get('FFV2_SITE_DIR', '/var/www/visibleTech-site')
ACCESS_LOG = os.environ.get('FFV2_ACCESS_LOG', '/var/log/xray/access.log')
XRAY_SERVICE = 'ff-xray'
NGINX_SERVICE = 'ff-v2ray-nginx'
GB = 1073741824
INTERVAL = 3          # seconds between two stats polls of the daemon
MAX_RATE = 1250000000.0   # 10 Gbit/s: a higher speed can only be a measuring mistake
LIMITS_FILE = os.path.join(V2_DIR, 'limits.json')
DEVICE_WINDOW = 120   # a device (source IP) counts as online if it connected in the last N seconds
BLOCK_SECONDS = 120   # an extra device over the account's limit is refused for this long
LOCAL_IPS = ('127.0.0.1', '::1', '')
# Phones on mobile data (carrier NAT / IPv6 privacy addresses) change their public IP all the time, so counting
# every IP as a device showed 40 devices for one phone. Addresses of the same network block now count as ONE
# device: IPv4 by /24, IPv6 by /64. Change with "device_v4_prefix" / "device_v6_prefix" in settings.json
# (v4 prefix 32 = every IP is a device again, 16 = very tolerant).
EAT_OFFSET = 3 * 3600      # East Africa Time (UTC+3): every day starts at 00:00 EAT
DEVICE_V4_PREFIX = 24
DEVICE_V6_PREFIX = 64

PROTO_ORDER = ['vmess', 'vless', 'trojan', 'shadowsocks']
SS_METHODS = ('chacha20-ietf-poly1305', 'aes-256-gcm', 'aes-128-gcm')
SS_DEFAULT_METHOD = 'chacha20-ietf-poly1305'
PATH_RE = re.compile(r'^/[A-Za-z0-9/_.~-]{1,63}$')
PROTOS = {
    'vmess':  {'label': 'Vmess',  'path': '/vmess',     'grpc': 'vmess-grpc',  'port': 10001, 'gport': 10011, 'dport': 10021, 'xhttp': 'vmess-xhttp', 'xpath': '/vmess-xhttp', 'xport': 10031},
    'vless':  {'label': 'Vless',  'path': '/vless',     'grpc': 'vless-grpc',  'port': 10002, 'gport': 10012, 'dport': 10022, 'xhttp': 'vless-xhttp', 'xpath': '/vless-xhttp', 'xport': 10032},
    'trojan': {'label': 'Trojan', 'path': '/trojan-ws', 'grpc': 'trojan-grpc', 'port': 10003, 'gport': 10013, 'dport': 10023, 'xhttp': 'trojan-xhttp', 'xpath': '/trojan-xhttp', 'xport': 10033},
    'shadowsocks': {'label': 'Shadowsocks', 'path': '/ss-ws', 'grpc': 'ss-grpc', 'port': 10004, 'gport': 10014, 'dport': 10024},
}

DEFAULTS = {
    'domain': '',
    'tls_port': 443,
    'http_port': 80,
    'cert': '/etc/visibleTech/ssl/visibleTech.crt',
    'key': '/etc/visibleTech/ssl/visibleTech.key',
    'xray_bin': '/usr/local/lib/visibleTech-v2ray/xray',
    'nginx_bin': '/usr/sbin/nginx',
    'api_port': 10085,
    # client config options ("bug host" technique): connect address, TLS SNI and WS Host header
    'cfg_address': '',
    'cfg_sni': '',
    'cfg_host': '',
    'fake_site': '',     # decoy website template served on '/' ('' = off)
    'decoy_port': 0,     # >0: the port multiplexer owns 80/443, nginx only serves the decoy on 127.0.0.1:<port>
    'ss_method': SS_DEFAULT_METHOD,   # cipher given to NEW Shadowsocks accounts (each account keeps its own)
    'ss_port': 8388,     # direct Shadowsocks port (TCP + UDP, no WebSocket / TLS): fastest, and the only mode that carries UDP
    'ss_host': '',       # host / IP clients use for that port (empty = the V2Ray domain). Must NOT be a CDN-proxied name.
    'ss_safe': '',       # '' = normal | 'nodirect' | 'off': set automatically when Shadowsocks made Xray fail to start
    'xhttp': 'on',       # XHTTP door (VMess / VLESS / Trojan) behind the same 443 / nginx / HAProxy as WS and gRPC
    'reality_port': 0,   # >0: VLESS + REALITY on this own public TCP port (0 = off). Never shares a port with the rest.
    'reality_dest': 'www.microsoft.com:443',   # real site REALITY borrows its TLS handshake from
    'reality_sni': 'www.microsoft.com',        # server name clients send (must be served by reality_dest)
    'reality_private': '',
    'reality_public': '',
    'reality_short_id': '',
    'link_id': 'uuid',   # 'uuid' = links carry the real UUID (works in every app) | 'raw' = links carry the custom id as typed (Xray-core apps only)
    'ext_safe': '',      # '' = normal | 'off': set automatically when XHTTP / REALITY made Xray fail (v2 transports --reset)
}

NAME_RE = re.compile(r'^[A-Za-z0-9_-]{2,24}$')
ID_RE = re.compile(r'^[A-Za-z0-9._-]{3,30}$')   # custom short id (Xray turns non-UUID ids into a UUID itself)
HOST_RE = re.compile(r'^[A-Za-z0-9.-]{1,253}$')
_NIL_UUID = uuid.UUID(int=0)


def v2_uuid(ident):
    """The real UUID of a VMess / VLESS id. Xray (server) turns a short custom id like 'john1' into a UUID
    (UUIDv5 of the text, nil namespace) by itself, but most client apps do NOT: they reject it or build a
    different UUID, so the account never connects. Links / JSON / cards must carry this UUID instead."""
    ident = str(ident)
    try:
        return str(uuid.UUID(ident))
    except ValueError:
        return str(uuid.uuid5(_NIL_UUID, ident))


def v2_ident(u):
    """What a client app must be given as 'id' / password for this account."""
    if u.get('proto') in ('vmess', 'vless'):
        raw = str(u.get('id', ''))
        if ID_RE.match(raw) and load_settings().get('link_id') == 'raw':
            return raw          # Xray turns this text into the same UUID by itself; most other apps cannot
        return v2_uuid(raw)
    return u['id']


# ------------------------------------------------------------------ colors
class C(object):
    on = sys.stdout.isatty() and not os.environ.get('NO_COLOR')

    @staticmethod
    def c(code, text):
        text = str(text)
        return '\033[%sm%s\033[0m' % (code, text) if C.on else text


def grn(s): return C.c('0;32', s)
def red(s): return C.c('0;31', s)
def yel(s): return C.c('1;33', s)
def cyn(s): return C.c('0;36', s)
def org(s): return C.c('0;33', s)
def wht(s): return C.c('1;37', s)
def dim(s): return C.c('2', s)


def die(msg, code=1):
    sys.stderr.write(red('Error: ' + msg) + '\n')
    sys.exit(code)


# ------------------------------------------------------------------ files / lock
_lock_fd = None
_lock_depth = 0


@contextlib.contextmanager
def locked():
    global _lock_fd, _lock_depth
    if _lock_depth == 0:
        os.makedirs(V2_DIR, exist_ok=True)
        _lock_fd = open(os.path.join(V2_DIR, '.lock'), 'a+')
        fcntl.flock(_lock_fd, fcntl.LOCK_EX)
    _lock_depth += 1
    try:
        yield
    finally:
        _lock_depth -= 1
        if _lock_depth == 0:
            fcntl.flock(_lock_fd, fcntl.LOCK_UN)
            _lock_fd.close()
            _lock_fd = None


def read_json(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (IOError, OSError, ValueError):
        return default


def write_text(path, text, mode=0o600):
    tmp = path + '.tmp'
    with open(tmp, 'w') as f:
        f.write(text)
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def write_json(path, data, mode=0o600):
    write_text(path, json.dumps(data, indent=1, sort_keys=True) + '\n', mode)


def read_text(path):
    try:
        with open(path) as f:
            return f.read()
    except (IOError, OSError):
        return None


def load_settings():
    s = dict(DEFAULTS)
    s.update(read_json(SETTINGS_FILE, {}))
    return s


def load_users():
    return read_json(USERS_FILE, {})


def save_users(users):
    write_json(USERS_FILE, users)


def load_usage():
    u = read_json(USAGE_FILE, {})
    if not isinstance(u, dict):
        u = {}
    u.setdefault('users', {})
    u.setdefault('ts', 0)
    return u


def save_usage(usage, users=None):
    if users is not None:
        for name in list(usage['users'].keys()):
            if name not in users:
                del usage['users'][name]
    write_json(USAGE_FILE, usage)


def load_limits():
    d = read_json(LIMITS_FILE, {})
    if not isinstance(d, dict):
        d = {}
    d.setdefault('devices', {})
    d.setdefault('blocks', {})
    return d


def save_limits(d):
    write_json(LIMITS_FILE, d)


def user_conn_limit(u):
    """Max devices for an account. 0 = unlimited (also for old accounts without the field)."""
    try:
        return max(0, int(u.get('conn_limit', 0)))
    except (TypeError, ValueError):
        return 0


def run(cmd, timeout=60):
    try:
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                           universal_newlines=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except Exception as exc:                       # missing binary, timeout ...
        return 127, '', str(exc)


# ------------------------------------------------------------------ formatting
def human(n):
    n = float(n)
    for unit in ('B', 'KB', 'MB', 'GB', 'TB'):
        if n < 1024 or unit == 'TB':
            return ('%d %s' % (n, unit)) if unit == 'B' else ('%.2f %s' % (n, unit))
        n /= 1024.0


def human_rate(n):
    return human(n) + '/s'


def gb_str(gb):
    gb = float(gb)
    return ('%d' % gb) if gb == int(gb) else ('%g' % gb)


def fmt_time(ts):
    return time.strftime('%Y-%m-%d %H:%M', time.gmtime(ts + EAT_OFFSET)) + ' EAT'


def today_str(now):
    return time.strftime('%Y-%m-%d', time.gmtime(now + EAT_OFFSET))      # daily usage restarts at 00:00 EAT


def eat_day_end(now, days):
    """00:00 EAT of the day after (today + days): the account is valid through that day."""
    day = int((now + EAT_OFFSET) // 86400) + int(days)
    return (day + 1) * 86400 - EAT_OFFSET


def quota_bytes(gb):
    try:
        return int(float(gb) * GB)
    except (TypeError, ValueError):
        return 0


def new_usage(now):
    return {'total': 0, 'daily': 0, 'day': today_str(now), 'up': 0, 'down': 0,
            'rate_up': 0, 'rate_down': 0, 'peak_up': 0, 'peak_down': 0, 'last': 0}


def user_status(u, usg, now):
    if u.get('locked'):
        return 'locked'
    if u.get('expiry') and now >= u['expiry']:
        return 'expired'
    tl = quota_bytes(u.get('total_gb', 0))
    if tl > 0 and usg.get('total', 0) >= tl:
        return 'quota'
    dl = quota_bytes(u.get('daily_gb', 0))
    if dl > 0 and usg.get('daily', 0) >= dl:
        return 'daily'
    return 'active'


STATUS_TEXT = {
    'active': ('Active', grn), 'locked': ('Locked', yel), 'expired': ('Expired', red),
    'quota': ('Quota Full', red), 'daily': ('Daily Full', red),
}


def status_label(status):
    text, color = STATUS_TEXT.get(status, (status, wht))
    return color(text)


def usage_text(u, usg):
    tl = u.get('total_gb', 0)
    dl = u.get('daily_gb', 0)
    parts = []
    parts.append('%s/%sG' % (('%.1f' % (usg.get('total', 0) / float(GB))), gb_str(tl)) if float(tl) > 0
                 else '%s/inf' % human(usg.get('total', 0)).replace(' ', ''))
    if float(dl) > 0:
        parts.append('%s/%sG/d' % (('%.1f' % (usg.get('daily', 0) / float(GB))), gb_str(dl)))
    return ' | '.join(parts)


# ------------------------------------------------------------------ xray / nginx rendering
def ss_method(st, u=None):
    """Shadowsocks cipher of an account (its own, else the server default)."""
    m = (u or {}).get('method') or (st or {}).get('ss_method') or SS_DEFAULT_METHOD
    return m if m in SS_METHODS else SS_DEFAULT_METHOD


def norm_path(p):
    """Tidy a typed WebSocket path: trim spaces, drop '?query' / '#frag' (the client adds ?ed=... itself),
    add the leading '/', squeeze '//'. '' and 'default' stay as they are (= the protocol's own path)."""
    p = (p or '').strip().strip('"\'')
    if p.lower() in ('', 'default'):
        return p.lower()
    p = re.split(r'[?#]', p, 1)[0].strip()
    if not p.startswith('/'):
        p = '/' + p
    return re.sub(r'/{2,}', '/', p)


def path_variants(p):
    """/x and /x/ are the same WebSocket path for the client apps that add a trailing slash."""
    flat = p.rstrip('/') or p
    return [flat, flat + '/']


def user_path(u):
    """WebSocket path of an account: its own, else the protocol default (/vmess, /vless ...)."""
    return (u or {}).get('path') or PROTOS[u['proto']]['path']


def check_path(st, users, proto, path, exclude=None):
    """'' when this WebSocket path can be used for `proto`, else the reason it cannot."""
    if not PATH_RE.match(path) or '//' in path:
        return 'Path must start with / and be 2-64 characters: letters, digits and / _ . ~ -'
    base = PROTOS[proto]['path']
    flat = path.rstrip('/')
    for p, d in PROTOS.items():
        if path.startswith('/' + d['grpc']):
            return 'That path is taken by the gRPC service of %s.' % d['label']
        if d.get('xhttp') and path.startswith('/' + d['xhttp']):
            return 'That path is taken by the XHTTP service of %s.' % d['label']
        if p != proto and flat == d['path']:
            return 'That path belongs to %s.' % d['label']
    for n, x in users.items():
        if n != exclude and x.get('proto') in PROTOS and x.get('proto') != proto \
                and user_path(x).rstrip('/') == flat:
            return 'That path is already used by a %s account.' % PROTOS[x['proto']]['label']
    return ''


def ss_direct_host(st):
    return (st.get('ss_host') or '').strip() or st['domain']


def xhttp_on(st):
    return st.get('xhttp', 'on') != 'off' and st.get('ext_safe') != 'off'


def xhttp_supported(st):
    return xhttp_on(st)


def reality_ready(st):
    return (int(st.get('reality_port') or 0) > 0 and bool(st.get('reality_private')) and bool(st.get('reality_public'))
            and st.get('ext_safe') != 'off')


def open_port_firewall(port, kinds=('tcp',)):
    """Open a TCP port in ufw when ufw is active (other firewalls: open it by hand)."""
    if int(port or 0) <= 0 or not shutil.which('ufw'):
        return
    code, out, _ = run(['ufw', 'status'])
    if code == 0 and 'Status: active' in out:
        for k in kinds:
            run(['ufw', 'allow', '%d/%s' % (int(port), k)])


def port_busy(port):
    """True when something already listens on this TCP or UDP port (checked by trying to bind it)."""
    import errno
    for kind in (socket.SOCK_STREAM, socket.SOCK_DGRAM):
        s = socket.socket(socket.AF_INET, kind)
        try:
            if kind == socket.SOCK_STREAM:
                s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            s.bind(('0.0.0.0', int(port)))
        except OSError as exc:
            if exc.errno == errno.EADDRINUSE:
                return True
        finally:
            s.close()
    return False


def open_ss_firewall(st):
    """Open the direct Shadowsocks port in ufw when ufw is active (other firewalls: open it by hand)."""
    port = int(st.get('ss_port') or 0)
    if port <= 0 or not shutil.which('ufw'):
        return
    code, out, _ = run(['ufw', 'status'])
    if code == 0 and 'Status: active' in out:
        for proto in ('tcp', 'udp'):
            run(['ufw', 'allow', '%d/%s' % (port, proto)])


def ss_userinfo(method, password):
    """SIP002 user info of an ss:// link: base64url(method:password) without padding."""
    return base64.urlsafe_b64encode(('%s:%s' % (method, password)).encode()).decode().rstrip('=')


def active_clients(users, usage, now, st=None):
    result = {p: [] for p in PROTO_ORDER}
    for name in sorted(users):
        u = users[name]
        usg = usage['users'].get(name, {})
        if user_status(u, usg, now) != 'active':
            continue
        p = u['proto']
        if p == 'trojan':
            result[p].append({'password': u['id'], 'email': name})
        elif p == 'shadowsocks':
            result[p].append({'password': u['id'], 'method': ss_method(st, u), 'email': name})
        else:
            result[p].append({'id': v2_uuid(u['id']), 'email': name})   # real UUID: works on every Xray build
    return result


def block_rules(users, now):
    """The config FILE never carries device rules: refused devices are added to / removed from the running
    Xray through its API (see sync_block_rules), so a device can never cause an Xray restart."""
    return []


def _has_ipv6():
    """True when the VPS owns a global IPv6 address (otherwise Xray must not try IPv6 first: it stalls)."""
    try:
        with open('/proc/net/if_inet6') as f:
            for line in f:
                parts = line.split()
                if len(parts) >= 4 and parts[3] == '00' and not parts[0].startswith('fe80'):
                    return True
    except OSError:
        pass
    return False


# Newer Xray builds only use the X-Forwarded-For sent by nginx / HAProxy when the request also carries one of the
# listed header names (names, not IPs). Both proxies add X-Real-IP, so the real client IP reaches Xray and the
# device counter / device limit can tell devices apart. Config only: no change to the data path, no speed cost.
XFF_TRUST = {'trustedXForwardedFor': ['X-Real-IP']}


def render_xray(st, users, usage, now):
    clients = active_clients(users, usage, now, st)
    ip_strategy = 'UseIP' if _has_ipv6() else 'UseIPv4'
    inbounds = [{
        'tag': 'api', 'listen': '127.0.0.1', 'port': int(st['api_port']),
        'protocol': 'dokodemo-door', 'settings': {'address': '127.0.0.1'},
    }]
    if st.get('ss_safe') == 'off':
        clients['shadowsocks'] = []
    for proto in PROTO_ORDER:
        if not clients[proto]:
            continue
        p = PROTOS[proto]
        settings = {'clients': clients[proto]}
        if proto == 'vless':
            settings['decryption'] = 'none'
        if proto == 'shadowsocks':
            settings['network'] = 'tcp'          # WS / gRPC / raw TCP doors only carry TCP
        inbounds.append({
            'tag': proto + '-ws', 'listen': '127.0.0.1', 'port': p['port'], 'protocol': proto,
            'settings': settings,
            'streamSettings': {'network': 'ws', 'security': 'none', 'wsSettings': {'path': p['path']},
                               'sockopt': dict(XFF_TRUST)},
        })
        inbounds.append({
            'tag': proto + '-grpc', 'listen': '127.0.0.1', 'port': p['gport'], 'protocol': proto,
            'settings': settings,
            'streamSettings': {'network': 'grpc', 'security': 'none',
                               'grpcSettings': {'serviceName': p['grpc']},
                               'sockopt': dict(XFF_TRUST)},
        })
        # DNSTT (SlowDNS) door: plain TCP on loopback, no WebSocket framing, no TLS (the DNS tunnel already
        # encrypts). Least overhead per byte and no extra round trips, which is what a slow DNS link needs.
        # It is an idle listening socket: nothing else (SSH tunnel, WS, gRPC) is touched by it.
        inbounds.append({
            'tag': proto + '-dnstt', 'listen': '127.0.0.1', 'port': p['dport'], 'protocol': proto,
            'settings': settings,
            'streamSettings': {'network': 'tcp', 'security': 'none', 'sockopt': {'tcpNoDelay': True}},
        })
        # XHTTP door (VMess / VLESS / Trojan): HTTP based transport on loopback behind the same TLS front as WS / gRPC.
        # Own port and own path: the WS, gRPC and DNSTT doors above are not touched by it.
        if p.get('xhttp') and xhttp_on(st):
            inbounds.append({
                'tag': proto + '-xhttp', 'listen': '127.0.0.1', 'port': p['xport'], 'protocol': proto,
                'settings': settings,
                'streamSettings': {'network': 'xhttp', 'security': 'none',
                                   'xhttpSettings': {'path': '/' + p['xhttp'], 'mode': 'auto'},
                                   'sockopt': dict(XFF_TRUST)},
            })
    # Shadowsocks DIRECT door: plain Shadowsocks on its own public port, TCP + UDP. This is the normal, fast way
    # to run Shadowsocks. WebSocket / gRPC / DNS tunnels only carry TCP, so apps cannot resolve names (UDP DNS)
    # through them - "connected but no internet".
    if clients['shadowsocks'] and int(st.get('ss_port') or 0) > 0 and st.get('ss_safe') != 'nodirect':
        inbounds.append({
            'tag': 'shadowsocks-direct', 'listen': '0.0.0.0', 'port': int(st['ss_port']), 'protocol': 'shadowsocks',
            'settings': {'clients': clients['shadowsocks'], 'network': 'tcp,udp'},
            'streamSettings': {'sockopt': {'tcpNoDelay': True}},
        })
    # REALITY door: VLESS on its own public TCP port. It borrows the TLS handshake of a real website, needs no
    # certificate and no nginx / HAProxy hop, so it cannot slow down or change any other protocol.
    if clients['vless'] and reality_ready(st):
        inbounds.append({
            'tag': 'vless-reality', 'listen': '0.0.0.0', 'port': int(st['reality_port']), 'protocol': 'vless',
            'settings': {'clients': [dict(c, flow='xtls-rprx-vision') for c in clients['vless']],
                         'decryption': 'none'},
            'streamSettings': {
                'network': 'tcp', 'security': 'reality',
                'realitySettings': {'show': False, 'dest': st['reality_dest'], 'xver': 0,
                                    'serverNames': [st['reality_sni']], 'privateKey': st['reality_private'],
                                    'shortIds': [st['reality_short_id']]},
                'sockopt': {'tcpNoDelay': True}},
        })
    return {
        'log': {'access': ACCESS_LOG, 'error': '/var/log/xray/error.log', 'loglevel': 'warning'},
        'api': {'tag': 'api', 'services': ['StatsService', 'HandlerService', 'RoutingService']},
        'stats': {},
        'policy': {'levels': {'0': {'statsUserUplink': True, 'statsUserDownlink': True,
                                    'handshake': 8, 'connIdle': 900,
                                    'uplinkOnly': 2, 'downlinkOnly': 4}}},
        'dns': {'servers': ['1.1.1.1', '8.8.8.8', 'localhost'], 'queryStrategy': ip_strategy},
        'inbounds': inbounds,
        'outbounds': [{'protocol': 'freedom', 'tag': 'direct', 'settings': {'domainStrategy': ip_strategy}},
                      {'protocol': 'blackhole', 'tag': 'blocked'}],
        'routing': {'rules': [
            {'type': 'field', 'inboundTag': ['api'], 'outboundTag': 'api'},
        ] + block_rules(users, now) + [
            {'type': 'field', 'outboundTag': 'blocked',
             'ip': ['127.0.0.0/8', '10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16',
                    '169.254.0.0/16', '::1/128', 'fc00::/7', 'fe80::/10']},
        ]},
    }


# ------------------------------------------------------------------ fake website (decoy for the domain)
SITE_TEMPLATES = ('business', 'cloud', 'blog')


def _site_brand(domain):
    parts = [x for x in (domain or '').split('.') if x]
    label = parts[-2] if len(parts) >= 2 else (parts[0] if parts else 'Example')
    label = re.sub(r'[^A-Za-z0-9]+', ' ', label).strip() or 'Example'
    return label.title()


def _site_page(tpl, brand, domain, title, body, active):
    import html as _h
    brand_e, domain_e = _h.escape(brand), _h.escape(domain)
    themes = {
        'business': ('#1d4ed8', '#f8fafc', '#0f172a', '#ffffff', 'system-ui,Segoe UI,Arial,sans-serif'),
        'cloud':    ('#0d9488', '#0b1220', '#e2e8f0', '#111a2e', 'system-ui,Segoe UI,Arial,sans-serif'),
        'blog':     ('#9a3412', '#fffbf5', '#292524', '#ffffff', 'Georgia,Times New Roman,serif'),
    }
    accent, bg, fg, card, font = themes[tpl]
    suffix = {'business': 'Digital Solutions', 'cloud': 'Cloud', 'blog': 'Journal'}[tpl]
    nav = ''.join('<a href="%s"%s>%s</a>' % (href, ' class="on"' if key == active else '', label)
                  for key, href, label in (('home', '/', 'Home'), ('about', '/about.html', 'About'),
                                           ('contact', '/contact.html', 'Contact')))
    css = ('*{box-sizing:border-box}body{margin:0;background:%(bg)s;color:%(fg)s;font-family:%(font)s;line-height:1.6}'
           'header{background:%(card)s;border-bottom:1px solid rgba(128,128,128,.25)}'
           '.w{max-width:960px;margin:0 auto;padding:0 20px}.bar{display:flex;justify-content:space-between;align-items:center;padding:16px 0}'
           '.logo{font-weight:700;font-size:1.15rem;color:%(accent)s}nav a{margin-left:18px;color:%(fg)s;text-decoration:none;opacity:.8}'
           'nav a.on,nav a:hover{color:%(accent)s;opacity:1}.hero{padding:70px 0 40px}.hero h1{font-size:2.2rem;margin:0 0 12px}'
           '.hero p{max-width:620px;opacity:.85}.btn{display:inline-block;margin-top:16px;padding:10px 20px;background:%(accent)s;color:#fff;'
           'text-decoration:none;border-radius:6px}.grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:18px;padding:20px 0 50px}'
           '.c{background:%(card)s;border:1px solid rgba(128,128,128,.25);border-radius:10px;padding:20px}.c h3{margin:0 0 8px;color:%(accent)s}'
           'main{padding:40px 0}footer{border-top:1px solid rgba(128,128,128,.25);padding:22px 0;font-size:.85rem;opacity:.7}'
           % {'bg': bg, 'fg': fg, 'font': font, 'card': card, 'accent': accent})
    return ('<!DOCTYPE html>\n<html lang="en"><head><meta charset="utf-8">'
            '<meta name="viewport" content="width=device-width,initial-scale=1">'
            '<title>%s - %s %s</title><style>%s</style></head><body>'
            '<header><div class="w bar"><span class="logo">%s %s</span><nav>%s</nav></div></header>'
            '%s<footer><div class="w">&copy; 2026 %s %s &middot; %s</div></footer></body></html>\n'
            % (_h.escape(title), brand_e, suffix, css, brand_e, suffix, nav, body, brand_e, suffix, domain_e))


def _site_files(tpl, domain):
    import html as _h
    brand = _site_brand(domain)
    be = _h.escape(brand)
    de = _h.escape(domain)
    if tpl == 'business':
        hero = ('<div class="hero"><h1>Reliable IT services for growing companies</h1>'
                '<p>%s helps small and medium businesses run smoothly with practical, well-documented technology support.</p>'
                '<a class="btn" href="/contact.html">Talk to us</a></div>' % be)
        cards = [('Managed IT support', 'Day-to-day help desk, device management and updates so your team can stay productive.'),
                 ('Cloud migration', 'Move email, files and line-of-business apps to the cloud with a clear plan and minimal downtime.'),
                 ('Network and security', 'Reviews of your network, backups and access controls with plain-language recommendations.')]
        about = ('About us', '%s is a small team of engineers and support specialists. We prefer simple setups, clear documentation and honest advice.' % be)
    elif tpl == 'cloud':
        hero = ('<div class="hero"><h1>Simple cloud hosting and storage</h1>'
                '<p>%s offers straightforward virtual servers and file storage for projects of any size. No surprises, no long contracts.</p>'
                '<a class="btn" href="/contact.html">Get in touch</a></div>' % be)
        cards = [('Virtual servers', 'Fast SSD-backed machines in several regions, ready in minutes.'),
                 ('Object storage', 'Store and share files with versioning and simple access rules.'),
                 ('Daily backups', 'Automatic snapshots so you can roll back when you need to.')]
        about = ('About the platform', '%s is run by a small infrastructure team focused on reliability and clear pricing.' % be)
    else:
        hero = ('<div class="hero"><h1>Notes on technology and travel</h1>'
                '<p>%s is a personal journal: short write-ups on gadgets, software I use, and places worth visiting.</p>'
                '<a class="btn" href="/about.html">About this journal</a></div>' % be)
        cards = [('Setting up a home network', 'What worked, what did not, and the cheap upgrades that made the biggest difference.'),
                 ('A week with a mechanical keyboard', 'First impressions, typing feel and whether the noise is worth it.'),
                 ('Weekend trip notes', 'Routes, small cafes and a few lessons learned about packing light.')]
        about = ('About this journal', '%s is written by one person in their spare time. New posts appear whenever there is something worth sharing.' % be)
    grid = '<div class="grid">%s</div>' % ''.join('<div class="c"><h3>%s</h3><p>%s</p></div>' % (_h.escape(t), _h.escape(d)) for t, d in cards)
    pages = {
        'index.html': _site_page(tpl, brand, domain, 'Home', '<div class="w">%s%s</div>' % (hero, grid), 'home'),
        'about.html': _site_page(tpl, brand, domain, 'About', '<main><div class="w"><h1>%s</h1><p>%s</p></div></main>' % (_h.escape(about[0]), _h.escape(about[1])), 'about'),
        'contact.html': _site_page(tpl, brand, domain, 'Contact', '<main><div class="w"><h1>Contact</h1><p>Questions are welcome. Send us an email at <b>info@%s</b> and we will reply as soon as we can.</p></div></main>' % de, 'contact'),
        '404.html': _site_page(tpl, brand, domain, 'Page not found', '<main><div class="w"><h1>404 - Page not found</h1><p>The page you are looking for does not exist. <a href="/">Back to the home page</a>.</p></div></main>', ''),
        'robots.txt': 'User-agent: *\nAllow: /\n',
    }
    return pages


def write_site(tpl, domain):
    shutil.rmtree(SITE_DIR, ignore_errors=True)
    os.makedirs(SITE_DIR, 0o755)
    os.chmod(SITE_DIR, 0o755)
    for name, content in _site_files(tpl, domain).items():
        path = os.path.join(SITE_DIR, name)
        with open(path, 'w') as f:
            f.write(content)
        os.chmod(path, 0o644)


def cmd_fakesite(a):
    """Install / remove / show the decoy website served by the V2Ray front nginx on '/'."""
    st = need_installed()
    with locked():
        st = load_settings()
        if a.off:
            st['fake_site'] = ''
            write_json(SETTINGS_FILE, st)
            apply_all()
            shutil.rmtree(SITE_DIR, ignore_errors=True)
        elif a.template:
            if a.template not in SITE_TEMPLATES:
                die('Unknown template. Choose: %s' % ', '.join(SITE_TEMPLATES))
            write_site(a.template, st['domain'])
            st['fake_site'] = a.template
            write_json(SETTINGS_FILE, st)
            apply_all()
    st = load_settings()
    print(json.dumps({'template': st.get('fake_site', ''), 'enabled': bool(st.get('fake_site')),
                      'templates': list(SITE_TEMPLATES), 'dir': SITE_DIR}))


def render_nginx(st, users=None):
    ipv6 = os.path.exists('/proc/net/if_inet6')
    try:
        pwd.getpwnam('www-data')
        user_line = 'user www-data;\n'
    except KeyError:
        user_line = ''

    def locations():
        out = []
        custom = {}
        for x in (users if users is not None else load_users()).values():
            if x.get('proto') in PROTOS and x.get('path') and x['path'] != PROTOS[x['proto']]['path']:
                custom[x['path']] = x['proto']
        for proto in PROTO_ORDER:
            p = PROTOS[proto]
            extra = sorted(set(v for c in custom if custom[c] == proto for v in path_variants(c)))
            for mod_, wpath in [('', p['path'])] + [('= ', c) for c in extra]:
              out.append(
                '    location %(mod)s%(path)s {\n'
                '%(rw)s'
                '        proxy_pass http://127.0.0.1:%(port)d;\n'
                '        proxy_http_version 1.1;\n'
                '        proxy_set_header Upgrade $http_upgrade;\n'
                '        proxy_set_header Connection $connection_upgrade;\n'
                '        proxy_set_header Host $host;\n'
                '        proxy_set_header X-Real-IP $remote_addr;\n'
                '        proxy_set_header X-Forwarded-For $remote_addr;\n'
                '        proxy_read_timeout 86400s;\n'
                '        proxy_send_timeout 86400s;\n'
                '        proxy_buffering off;\n'
                '    }\n' % {'mod': mod_, 'path': wpath, 'port': p['port'],
                         'rw': ('        rewrite ^ %s break;\n' % p['path']) if mod_ else ''})
        return ''.join(out)

    def grpc_locations():
        out = []
        for proto in PROTO_ORDER:
            p = PROTOS[proto]
            out.append(
                '    location /%(svc)s {\n'
                '        grpc_pass grpc://127.0.0.1:%(port)d;\n'
                '        grpc_read_timeout 1h;\n'
                '        grpc_send_timeout 1h;\n'
                '        client_body_timeout 1h;\n'
                '        client_max_body_size 0;\n'
                '        grpc_set_header Host $host;\n'
                '        grpc_set_header X-Real-IP $remote_addr;\n'
                '        grpc_set_header X-Forwarded-For $remote_addr;\n'
                '    }\n' % {'svc': p['grpc'], 'port': p['gport']})
        return ''.join(out)

    def xhttp_locations():
        out = []
        if not xhttp_on(st):
            return ''
        for proto in PROTO_ORDER:
            p = PROTOS[proto]
            if not p.get('xhttp'):
                continue
            out.append(
                '    location /%(svc)s {\n'
                '        grpc_pass grpc://127.0.0.1:%(port)d;\n'
                '        grpc_read_timeout 1h;\n'
                '        grpc_send_timeout 1h;\n'
                '        client_body_timeout 1h;\n'
                '        client_max_body_size 0;\n'
                '        grpc_set_header Host $host;\n'
                '        grpc_set_header X-Real-IP $remote_addr;\n'
                '        grpc_set_header X-Forwarded-For $remote_addr;\n'
                '    }\n' % {'svc': p['xhttp'], 'port': p['xport']})
        return ''.join(out)

    if st.get('fake_site') and os.path.isdir(SITE_DIR):
        fallback = ('    root %s;\n    index index.html;\n    error_page 404 /404.html;\n'
                    '    location / { try_files $uri $uri/ =404; }\n'
                    '    location = /404.html { internal; }\n' % SITE_DIR)
    else:
        fallback = '    location / { return 404; }\n'

    decoy_port = int(st.get('decoy_port') or 0)
    if decoy_port:
        # HAProxy (port multiplexer) owns 80/443 and sends browsers here: serve only the fake site, on loopback
        return ('# generated by ffv2ray.py - do not edit, changes are overwritten\n'
                + user_line +
                'worker_processes 1;\n'
                'pid /run/ff-v2ray-nginx.pid;\n'
                'error_log /var/log/xray/nginx-error.log warn;\n'
                'events { worker_connections 1024; }\n'
                'http {\n'
                '  access_log off;\n'
                '  server_tokens off;\n'
                '  server {\n'
                '    listen 127.0.0.1:%d default_server;\n'
                '    server_name _;\n'
                '%s'
                '  }\n'
                '}\n') % (decoy_port, fallback)

    http_listen = '    listen %d default_server;\n' % int(st['http_port'])
    tls_listen = '    listen %d ssl http2 default_server;\n' % int(st['tls_port'])
    if ipv6:
        http_listen += '    listen [::]:%d default_server;\n' % int(st['http_port'])
        tls_listen += '    listen [::]:%d ssl http2 default_server;\n' % int(st['tls_port'])

    return (
        '# generated by ffv2ray.py - do not edit, changes are overwritten\n'
        + user_line +
        'worker_processes auto;\n'
        'pid /run/ff-v2ray-nginx.pid;\n'
        'error_log /var/log/xray/nginx-error.log warn;\n'
        'worker_rlimit_nofile 65535;\n'
        'events { worker_connections 8192; }\n'
        'http {\n'
        '  access_log off;\n'
        '  server_tokens off;\n'
        '  map $http_upgrade $connection_upgrade { default upgrade; \'\' close; }\n'
        '  server {\n'
        + http_listen +
        '    server_name _;\n'
        + locations() + fallback +
        '  }\n'
        '  server {\n'
        + tls_listen +
        '    server_name _;\n'
        '    ssl_certificate %s;\n'
        '    ssl_certificate_key %s;\n'
        '    ssl_protocols TLSv1.2 TLSv1.3;\n'
        '    ssl_session_cache shared:ffv2ray:10m;\n'
        '    ssl_session_timeout 1d;\n'
        + locations() + grpc_locations() + xhttp_locations() + fallback +
        '  }\n'
        '}\n') % (st['cert'], st['key'])


ERROR_FILE = os.path.join(V2_DIR, 'last-error.txt')


def _note_error(msg):
    try:
        write_text(ERROR_FILE, '%s  %s\n' % (time.strftime('%Y-%m-%d %H:%M:%S') + ' EAT', msg))
    except OSError:
        pass
    sys.stderr.write('WARNING: ' + msg + '\n')


def xray_active(wait=0.0):
    """True when the Xray service is running (waits up to `wait` seconds for it to come up)."""
    end = time.time() + wait
    while True:
        if run(['systemctl', 'is-active', '--quiet', XRAY_SERVICE], timeout=8)[0] == 0:
            return True
        if time.time() >= end:
            return False
        time.sleep(0.4)


def xray_config_ok(st, text):
    """Ask Xray itself to parse the config (xray run -test). (True, '') also when this build cannot test."""
    path = os.path.join(V2_DIR, 'config-test.json')
    try:
        write_text(path, text)
        rc, out, err = run([st['xray_bin'], 'run', '-test', '-config', path], timeout=25)
    finally:
        try:
            os.remove(path)
        except OSError:
            pass
    if rc == 127:                                # binary missing / cannot run: do not block anything
        return True, ''
    text_out = ((err or '') + (out or '')).strip()
    low = text_out.lower()
    if rc != 0 and ('flag provided but not defined' in low or 'unknown flag' in low or 'unknown command' in low):
        return True, ''                          # this Xray build has no -test: cannot judge, do not block anything
    return rc == 0, text_out[-400:]


def nginx_config_ok(st, text):
    path = NGINX_CONF + '.test'
    try:
        write_text(path, text, 0o644)
        rc, out, err = run([st['nginx_bin'], '-t', '-c', path], timeout=20)
    finally:
        try:
            os.remove(path)
        except OSError:
            pass
    if rc == 127:
        return True, ''
    return rc == 0, ((err or '') + (out or '')).strip()[-400:]


def apply_all(force=False):
    """Re-render config files; restart Xray / nginx only when their config changed."""
    st = load_settings()
    users = load_users()
    usage = load_usage()
    now = int(time.time())
    try:
        os.makedirs('/var/log/xray', exist_ok=True)
    except OSError:
        pass

    cfg = render_xray(st, users, usage, now)
    cfg_text = json.dumps(cfg, indent=2, sort_keys=True) + '\n'
    has_ss = any(i.get('protocol') == 'shadowsocks' for i in cfg['inbounds'])

    def _has_ext(c):
        return any(str(i.get('tag', '')).endswith('-xhttp') or i.get('tag') == 'vless-reality' for i in c['inbounds'])

    def _ext_off(why_):
        cur = load_settings()
        cur['ext_safe'] = st['ext_safe'] = 'off'     # stays off (no retry loop) until: v2 transports --reset
        write_json(SETTINGS_FILE, cur)
        _note_error('Xray rejected the XHTTP / REALITY config, so they are switched off and WS / gRPC / DNSTT keep '
                    'working (fix, then: v2 transports --reset): ' + why_.replace('\n', ' '))

    if cfg_text != read_text(XRAY_CONF):
        ok, why = xray_config_ok(st, cfg_text)
        if not ok and _has_ext(cfg):
            trial = dict(st, ext_safe='off')
            cfg_try = render_xray(trial, users, usage, now)
            if xray_config_ok(st, json.dumps(cfg_try, indent=2, sort_keys=True) + '\n')[0]:
                _ext_off(why)
                cfg = cfg_try
                cfg_text = json.dumps(cfg, indent=2, sort_keys=True) + '\n'
                has_ss = any(i.get('protocol') == 'shadowsocks' for i in cfg['inbounds'])
                ok = True
        if not ok and has_ss:                       # Shadowsocks must never take VMess / VLESS / Trojan down
            cfg['inbounds'] = [i for i in cfg['inbounds'] if i.get('protocol') != 'shadowsocks']
            ok2, _ = xray_config_ok(st, json.dumps(cfg, indent=2, sort_keys=True) + '\n')
            if ok2:
                cur = load_settings()
                cur['ss_safe'] = st['ss_safe'] = 'off'      # stays off (no retry loop) until: v2 ssopts --reset
                write_json(SETTINGS_FILE, cur)
                _note_error('Xray rejected the Shadowsocks config, so Shadowsocks is switched off and the other '
                            'protocols keep working (fix, then: v2 ssopts --reset): ' + why.replace('\n', ' '))
                cfg_text = json.dumps(cfg, indent=2, sort_keys=True) + '\n'
                has_ss = False
        elif not ok:
            _note_error('Xray reports a problem with the new config (applied anyway): ' + why.replace('\n', ' '))
    xray_changed = cfg_text != read_text(XRAY_CONF)
    if xray_changed:
        write_text(XRAY_CONF, cfg_text)

    ngx_text = render_nginx(st, users)
    nginx_changed = ngx_text != read_text(NGINX_CONF)
    if nginx_changed:
        ok, why = nginx_config_ok(st, ngx_text)
        old_text = read_text(NGINX_CONF)
        if not ok and old_text and nginx_config_ok(st, old_text)[0]:
            # the old config is fine and the new one is not: keep the working one
            _note_error('nginx rejected the new config, keeping the old one: ' + why.replace('\n', ' '))
            nginx_changed = False
        else:
            write_text(NGINX_CONF, ngx_text, 0o644)

    if xray_changed or force:
        if has_ss:
            open_ss_firewall(st)
        if any(i.get('tag') == 'vless-reality' for i in cfg['inbounds']):
            open_port_firewall(int(st['reality_port']))
        run(['systemctl', 'restart', XRAY_SERVICE])
        if _has_ext(cfg) and not xray_active(wait=4.0):
            _ext_off('Xray did not start (see /var/log/xray/error.log)')
            cfg = render_xray(st, users, usage, now)
            write_text(XRAY_CONF, json.dumps(cfg, indent=2, sort_keys=True) + '\n')
            run(['systemctl', 'restart', XRAY_SERVICE])
        if has_ss and not xray_active(wait=4.0):
            # Xray did not come up with Shadowsocks in it (e.g. its direct port is taken): drop the direct port,
            # then Shadowsocks entirely, until the problem is fixed. Everyone else stays online.
            for level in ('nodirect', 'off'):
                st['ss_safe'] = level
                cfg = render_xray(st, users, usage, now)
                write_text(XRAY_CONF, json.dumps(cfg, indent=2, sort_keys=True) + '\n')
                run(['systemctl', 'restart', XRAY_SERVICE])
                if xray_active(wait=4.0):
                    cur = load_settings()
                    cur['ss_safe'] = level
                    write_json(SETTINGS_FILE, cur)
                    _note_error('Xray failed to start with Shadowsocks; Shadowsocks mode is now "%s" '
                                '(see /var/log/xray/error.log). Fix the cause, then run: v2 ssopts --reset' % level)
                    break
        _live['applied'].clear()                    # a restart drops the live routing rules: the next poll adds them again
    if nginx_changed:
        run(['systemctl', 'restart', NGINX_SERVICE])
    try:
        sync_mux_paths(users)
    except Exception as exc:                        # never let the multiplexer sync break an account change
        _note_error('could not sync custom WebSocket paths to the multiplexer: %s' % exc)
    return xray_changed, nginx_changed


def sync_mux_paths(users):
    """Custom WebSocket paths while the port multiplexer (HAProxy) is on.
    HAProxy reads these lists at start: mux-ws-regex.txt (first stage: 'this request is V2Ray, not SSH') and
    mux-path-<proto>.txt (second stage: rewrite the custom path to the protocol's own path, like nginx does).
    HAProxy is restarted only when the set of custom paths really changed (that drops open tunnels briefly)."""
    per = {p: [] for p in PROTO_ORDER}
    for x in users.values():
        pr = x.get('proto')
        if pr in PROTOS and x.get('path') and x['path'] != PROTOS[pr]['path'] and x['path'] not in per[pr]:
            per[pr].append(x['path'])
    files = {os.path.join(V2_DIR, 'mux-ws-regex.txt'):
             '^$\n' + ''.join('^[a-z]+[[:space:]]+%s/?[?[:space:]]\n' % pth.rstrip('/').replace('.', '\\.')
                              for pr in PROTO_ORDER for pth in sorted(per[pr]))}
    for pr in PROTO_ORDER:
        files[os.path.join(V2_DIR, 'mux-path-%s.txt' % pr)] = '/.ff-none\n' + ''.join(
            q + '\n' for q in sorted(set(v for pth in per[pr] for v in path_variants(pth))))
    old = {f: read_text(f) for f in files}
    if all(old[f] == files[f] for f in files):
        return
    for f, text in files.items():
        write_text(f, text, 0o644)
    mux_cfg = os.path.join(os.path.dirname(V2_DIR), 'mux', 'haproxy.cfg')
    if not os.path.exists(mux_cfg):
        return                                      # multiplexer not enabled: the lists are ready for when it is
    code, out, err = run(['haproxy', '-c', '-q', '-f', mux_cfg], timeout=20)
    if code != 0:                                   # bad list: put the old one back, keep the multiplexer untouched
        for f in files:
            if old[f]:
                write_text(f, old[f], 0o644)
        _note_error('HAProxy rejected the custom WebSocket path lists, kept the old ones: ' + (out + err).strip()[-300:])
        return
    run(['systemctl', 'restart', 'visibleTech-mux'], timeout=30)


# ------------------------------------------------------------------ stats
def query_stats(st):
    """Read (and reset) the per-user counters of Xray. None when Xray is not reachable."""
    cmd = [st['xray_bin'], 'api', 'statsquery', '--server=127.0.0.1:%d' % int(st['api_port']),
           '-pattern', 'user>>>', '-reset']
    rc, out, _ = run(cmd, timeout=10)
    if rc != 0:
        return None
    try:
        data = json.loads(out.strip() or '{}')
    except ValueError:
        return None
    result = {}
    for item in (data.get('stat') or []):
        parts = str(item.get('name', '')).split('>>>')
        if len(parts) != 4 or parts[0] != 'user' or parts[2] != 'traffic':
            continue
        try:
            val = int(item.get('value', 0) or 0)
        except (TypeError, ValueError):
            continue
        d = result.setdefault(parts[1], {'up': 0, 'down': 0})
        if parts[3] == 'uplink':
            d['up'] += val
        elif parts[3] == 'downlink':
            d['down'] += val
    return result


def accumulate(usage, deltas, now, dt=0):
    today = today_str(now)
    ulist = usage['users']
    for u in ulist.values():
        if u.get('day') != today:
            u['daily'] = 0
            u['day'] = today
        if deltas is not None and dt >= 2:
            u['rate_up'] = 0
            u['rate_down'] = 0
    for name, d in (deltas or {}).items():
        u = ulist.setdefault(name, new_usage(now))
        total = d['up'] + d['down']
        u['up'] += d['up']
        u['down'] += d['down']
        u['total'] += total
        u['daily'] += total
        if total > 0:
            u['last'] = now
        if dt >= 2:                                         # a 0-1 second window gives wild numbers: no speed from it
            u['rate_up'] = min(d['up'] / float(dt), MAX_RATE)
            u['rate_down'] = min(d['down'] / float(dt), MAX_RATE)
            if u['rate_up'] > u.get('peak_up', 0):          # highest speed ever seen on this account
                u['peak_up'] = u['rate_up']
            if u['rate_down'] > u.get('peak_down', 0):
                u['peak_down'] = u['rate_down']
        for k in ('peak_up', 'peak_down'):
            if u.get(k, 0) > MAX_RATE:                      # repair a record saved by an older version
                u[k] = 0
    usage['ts'] = now


def collect_now(st):
    """Fold the traffic counted since the last poll into usage.json."""
    users = load_users()
    usage = load_usage()
    deltas = query_stats(st)
    if deltas is not None:
        accumulate(usage, deltas, int(time.time()))
        save_usage(usage, users)
    return usage


# ------------------------------------------------------------------ account links / cards
def client_opts(st):
    """(address, sni, host, insecure) used in client configs. With nothing set it is the plain domain."""
    d = st['domain']
    addr = (st.get('cfg_address') or '').strip() or d
    sni = (st.get('cfg_sni') or '').strip() or addr
    # CloudFront picks the distribution from the Host header: it must be the dxxxx.cloudfront.net name
    # (or the alternate domain), NOT the origin server's domain, otherwise CloudFront answers 403 / 421.
    host = (st.get('cfg_host') or '').strip() or (addr if is_cloudfront(addr) else d)
    # a TLS name that is not the server's own domain cannot match the server certificate
    # (a CloudFront name has a valid public certificate, so nothing needs to be skipped there)
    insecure = (sni != d) and not is_cloudfront(sni)
    return addr, sni, host, insecure


def is_cloudfront(h):
    return (h or '').strip().lower().endswith('.cloudfront.net')


def build_client_json(st, name, u, kind):
    """Full client config (socks inbound + proxy outbound) for apps that import a JSON config.
    kind: 'tls' (WS+TLS), 'none' (WS, no TLS) or 'grpc' (gRPC+TLS)."""
    d, sni, host, insecure = client_opts(st)
    tls, http = int(st['tls_port']), int(st['http_port'])
    p = PROTOS[u['proto']]
    wp = user_path(u)
    ident = v2_ident(u)
    port = http if kind == 'none' else tls
    if kind == 'direct':
        d, port = ss_direct_host(st), int(st['ss_port'])
    if kind == 'reality':
        d, port = ss_direct_host(st), int(st['reality_port'])
    if u['proto'] == 'vless':
        vuser = {'id': ident, 'level': 8, 'encryption': 'none'}
        if kind == 'reality':
            vuser['flow'] = 'xtls-rprx-vision'
        settings = {'vnext': [{'address': d, 'port': port, 'users': [vuser]}]}
    elif u['proto'] == 'vmess':
        settings = {'vnext': [{'address': d, 'port': port,
                               'users': [{'id': ident, 'alterId': 0, 'security': 'auto', 'level': 8}]}]}
    elif u['proto'] == 'shadowsocks':
        settings = {'servers': [{'address': d, 'port': port, 'method': ss_method(st, u), 'password': ident, 'level': 8}]}
    else:
        settings = {'servers': [{'address': d, 'port': port, 'password': ident, 'level': 8}]}
    tls_settings = {'serverName': sni, 'fingerprint': 'chrome', 'show': False}
    if insecure:
        tls_settings['allowInsecure'] = True
    if kind == 'direct':
        stream = {'network': 'tcp', 'security': 'none'}
    elif kind == 'reality':
        stream = {'network': 'tcp', 'security': 'reality',
                  'realitySettings': {'serverName': st['reality_sni'], 'fingerprint': 'chrome',
                                      'publicKey': st['reality_public'], 'shortId': st['reality_short_id'],
                                      'spiderX': '', 'show': False}}
    elif kind == 'xhttp':
        stream = {'network': 'xhttp', 'security': 'tls',
                  'xhttpSettings': {'path': '/' + p['xhttp'], 'host': host, 'mode': 'auto'},
                  'tlsSettings': tls_settings}
    elif kind == 'grpc':
        stream = {'network': 'grpc', 'security': 'tls',
                  'grpcSettings': {'serviceName': p['grpc'], 'multiMode': False},
                  'tlsSettings': tls_settings}
    elif kind == 'none':
        stream = {'network': 'ws', 'security': 'none',
                  'wsSettings': {'path': wp, 'headers': {'Host': host}}}
    else:
        stream = {'network': 'ws', 'security': 'tls',
                  'wsSettings': {'path': wp, 'headers': {'Host': host}},
                  'tlsSettings': tls_settings}
    mux = {'enabled': False, 'concurrency': 8, 'xudpConcurrency': 8, 'xudpProxyUDP443': ''}
    # Shadowsocks has no UDP of its own inside WS / gRPC (its UDP is a separate raw UDP socket), which is what
    # made DNS / calls / games fail there while VMess / VLESS / Trojan worked. XUDP (Mux for UDP only, TCP stays
    # un-muxed with concurrency -1) carries UDP inside the same WS / gRPC stream, exactly like VLESS does.
    if u['proto'] == 'shadowsocks' and kind != 'direct':
        proxy_mux = {'enabled': True, 'concurrency': -1, 'xudpConcurrency': 8, 'xudpProxyUDP443': 'reject'}
    else:
        proxy_mux = {'enabled': False, 'concurrency': -1, 'xudpConcurrency': 8, 'xudpProxyUDP443': ''}
    cfg = {
        'remarks': name,
        'log': {'loglevel': 'warning'},
        'inbounds': [{'tag': 'socks', 'port': 10808, 'protocol': 'socks',
                      'settings': {'auth': 'noauth', 'udp': True, 'userLevel': 8},
                      'sniffing': {'enabled': True, 'destOverride': ['http', 'tls', 'quic'], 'routeOnly': False}}],
        'outbounds': [
            {'tag': 'proxy', 'protocol': u['proto'], 'settings': settings, 'streamSettings': stream,
             'mux': proxy_mux},
            {'tag': 'direct', 'protocol': 'freedom', 'settings': {'domainStrategy': 'UseIP'}, 'mux': dict(mux)},
            {'tag': 'block', 'protocol': 'blackhole', 'settings': {'response': {'type': 'http'}}, 'mux': dict(mux)},
        ],
        'dns': {
            'servers': ['tcp://1.1.1.1'] if (u['proto'] == 'shadowsocks' and kind != 'direct') else ['1.1.1.1'],
            'hosts': {
                'domain:googleapis.cn': 'googleapis.com',
                'dns.alidns.com': ['223.5.5.5', '223.6.6.6', '2400:3200::1', '2400:3200:baba::1'],
                'one.one.one.one': ['1.1.1.1', '1.0.0.1', '2606:4700:4700::1111', '2606:4700:4700::1001'],
                'dot.pub': ['1.12.12.12', '120.53.53.53'],
                'dns.google': ['8.8.8.8', '8.8.4.4', '2001:4860:4860::8888', '2001:4860:4860::8844'],
                'dns.quad9.net': ['9.9.9.9', '149.112.112.112', '2620:fe::fe', '2620:fe::9'],
                'common.dot.dns.yandex.net': ['77.88.8.8', '77.88.8.1', '2a02:6b8::feed:0ff', '2a02:6b8:0:1::feed:0ff'],
            },
            'queryStrategy': 'UseIPv4',
        },
        'routing': {'domainStrategy': 'AsIs', 'rules': [
            {'type': 'field', 'ip': ['1.1.1.1'], 'outboundTag': 'proxy', 'port': '53'},
            {'type': 'field', 'ip': ['223.5.5.5'], 'outboundTag': 'direct', 'port': '53'},
        ]},
    }
    return json.dumps(cfg, separators=(',', ':'), ensure_ascii=False)


def build_links(st, name, u):
    links = _build_share_links(st, name, u)
    kinds = [('Json TLS', 'tls'), ('Json none TLS', 'none'), ('Json GRPC', 'grpc')]
    if u['proto'] == 'shadowsocks':
        kinds.insert(0, ('Json direct TCP+UDP (best)', 'direct'))
    if u['proto'] in ('vmess', 'vless', 'trojan') and xhttp_on(st):
        kinds.append(('Json XHTTP', 'xhttp'))
    if u['proto'] == 'vless' and reality_ready(st):
        kinds.append(('Json REALITY', 'reality'))
    for label, kind in kinds:
        links.append((label, build_client_json(st, name, u, kind)))
    return links


def _build_share_links(st, name, u):
    links = _share_links_base(st, name, u)
    pr = u['proto']
    if pr not in ('vmess', 'vless', 'trojan'):
        return links
    d, sni, host, insecure = client_opts(st)
    tls = int(st['tls_port'])
    tag = urllib.parse.quote(name, safe='')
    ident = v2_ident(u)
    ins = '&allowInsecure=1' if insecure else ''
    if xhttp_on(st):
        xp = '/' + PROTOS[pr]['xhttp']
        qp = urllib.parse.quote(xp, safe='')
        if pr == 'vless':
            links.append(('Link XHTTP', 'vless://%s@%s:%d?mode=auto&path=%s&security=tls&encryption=none&type=xhttp&host=%s&sni=%s%s#%s'
                          % (ident, d, tls, qp, host, sni, ins, tag)))
        elif pr == 'vmess':
            obj = {'v': '2', 'ps': name, 'add': d, 'port': str(tls), 'id': ident, 'aid': '0', 'scy': 'auto',
                   'net': 'xhttp', 'type': 'auto', 'host': host, 'path': xp, 'tls': 'tls', 'sni': sni}
            if insecure:
                obj['allowInsecure'] = True
            links.append(('Link XHTTP', 'vmess://' + base64.b64encode(json.dumps(obj, separators=(',', ':')).encode()).decode()))
        else:
            links.append(('Link XHTTP', 'trojan://%s@%s:%d?mode=auto&path=%s&security=tls&host=%s&type=xhttp&sni=%s%s#%s'
                          % (ident, d, tls, qp, host, sni, ins, tag)))
    if pr == 'vless' and reality_ready(st):
        links.append(('Link REALITY', 'vless://%s@%s:%d?encryption=none&flow=xtls-rprx-vision&security=reality&sni=%s&fp=chrome&pbk=%s&sid=%s&type=tcp&headerType=none#%s'
                      % (ident, ss_direct_host(st), int(st['reality_port']), st['reality_sni'], st['reality_public'],
                         st['reality_short_id'], tag)))
    return links


def _share_links_base(st, name, u):
    d, sni, host, insecure = client_opts(st)
    custom = (d != st['domain']) or (sni != st['domain']) or (host != st['domain'])
    tls, http = int(st['tls_port']), int(st['http_port'])
    p = PROTOS[u['proto']]
    wp = user_path(u)
    tag = urllib.parse.quote(name, safe='')
    ident = v2_ident(u)
    extra_tls = ''
    extra_none = ''
    if custom:
        extra_tls = '&host=%s&sni=%s%s' % (host, sni, '&allowInsecure=1' if insecure else '')
        extra_none = '&host=%s' % host
    if u['proto'] == 'vless':
        return [
            ('Link TLS', 'vless://%s@%s:%d?path=%s&security=tls&encryption=none&type=ws%s#%s' % (ident, d, tls, wp, extra_tls, tag)),
            ('Link none TLS', 'vless://%s@%s:%d?path=%s&encryption=none&type=ws%s#%s' % (ident, d, http, wp, extra_none, tag)),
            ('Link GRPC', 'vless://%s@%s:%d?mode=gun&security=tls&encryption=none&type=grpc&serviceName=%s&sni=%s%s#%s' % (ident, d, tls, p['grpc'], sni, '&allowInsecure=1' if insecure else '', tag)),
        ]
    if u['proto'] == 'vmess':
        def vm(port, net, path, tls_on, typ):
            obj = {'v': '2', 'ps': name, 'add': d, 'port': str(port), 'id': ident, 'aid': '0',
                   'scy': 'auto', 'net': net, 'type': typ, 'host': host, 'path': path,
                   'tls': 'tls' if tls_on else '', 'sni': sni if tls_on else ''}
            if tls_on and insecure:
                obj['allowInsecure'] = True
            raw = json.dumps(obj, separators=(',', ':')).encode()
            return 'vmess://' + base64.b64encode(raw).decode()
        return [
            ('Link TLS', vm(tls, 'ws', wp, True, 'none')),
            ('Link none TLS', vm(http, 'ws', wp, False, 'none')),
            ('Link GRPC', vm(tls, 'grpc', p['grpc'], True, 'gun')),
        ]
    path = urllib.parse.quote(wp, safe='')
    ins = '&allowInsecure=1' if insecure else ''
    if u['proto'] == 'shadowsocks':
        ui = ss_userinfo(ss_method(st, u), ident)
        return [
            ('Link direct TCP+UDP (best)', 'ss://%s@%s:%d#%s' % (ui, ss_direct_host(st), int(st['ss_port']), tag)),
            ('Link TLS', 'ss://%s@%s:%d?type=ws&path=%s&security=tls&host=%s&sni=%s%s#%s' % (ui, d, tls, path, host, sni, ins, tag)),
            ('Link none TLS', 'ss://%s@%s:%d?type=ws&path=%s&security=none&host=%s#%s' % (ui, d, http, path, host, tag)),
            ('Link GRPC', 'ss://%s@%s:%d?type=grpc&mode=gun&serviceName=%s&security=tls&sni=%s%s#%s' % (ui, d, tls, p['grpc'], sni, ins, tag)),
        ]
    return [
        ('Link TLS', 'trojan://%s@%s:%d?path=%s&security=tls&host=%s&type=ws&sni=%s%s#%s' % (ident, d, tls, path, host, sni, ins, tag)),
        ('Link none TLS', 'trojan://%s@%s:%d?path=%s&security=none&host=%s&type=ws#%s' % (ident, d, http, path, host, tag)),
        ('Link GRPC', 'trojan://%s@%s:%d?mode=gun&security=tls&type=grpc&serviceName=%s&sni=%s%s#%s' % (ident, d, tls, p['grpc'], sni, ins, tag)),
    ]


def row(key, val):
    return '%s : %s' % (key.ljust(14), val)


def limit_text(u):
    tl, dl = float(u.get('total_gb', 0)), float(u.get('daily_gb', 0))
    if tl <= 0 and dl <= 0:
        return 'Unlimited'
    parts = []
    if tl > 0:
        parts.append('%s GB total' % gb_str(tl))
    if dl > 0:
        parts.append('%s GB/day' % gb_str(dl))
    return ' | '.join(parts)


def account_card(name, u, st):
    p = PROTOS[u['proto']]
    wp = user_path(u)
    bar = org('━' * 46)
    out = ['', bar, wht('  Xray/%s Account' % p['label']), bar]
    out.append(row('Remarks', name))
    out.append(row('Domain', st['domain']))
    out.append(row('port TLS', st['tls_port']))
    out.append(row('port none TLS', st['http_port']))
    out.append(row('Port  GRPC', st['tls_port']))
    if u['proto'] in ('trojan', 'shadowsocks'):
        out.append(row('Password', u['id']))
    else:
        out.append(row('id', v2_ident(u)))
        if str(u.get('id')) != v2_ident(u) and ID_RE.match(str(u.get('id', ''))):
            out.append(row('Custom id', u['id']))
    if u['proto'] == 'shadowsocks':
        out.append(row('Method', ss_method(st, u)))
        out.append(row('Direct (TCP+UDP)', '%s : %s   <- fastest, use this' % (ss_direct_host(st), st['ss_port'])))
    if u['proto'] == 'vless':
        out.append(row('Encryption', 'none'))
    elif u['proto'] == 'vmess':
        out.append(row('alterId', '0'))
        out.append(row('Security', 'auto'))
    out.append(row('Network', 'ws'))
    out.append(row('Path', wp))
    if is_cloudfront(client_opts(st)[0]):
        out.append(row('CloudFront', 'use Link TLS / none TLS (WebSocket). GRPC does not work through CloudFront.'))
        out.append(row('CF Host/SNI', client_opts(st)[2] + '  (must be the CloudFront domain)'))
    out.append(row('ServiceName', p['grpc']))
    out.append(bar)
    for label, link in build_links(st, name, u):
        out.append(row(label, cyn(link)))
        out.append(bar)
    out.append(row('Expired On', fmt_time(u['expiry']) if u.get('expiry') else 'Never'))
    out.append(row('Bandwidth', limit_text(u)))
    cl = user_conn_limit(u)
    out.append(row('Devices', str(cl) if cl > 0 else 'Unlimited'))
    out.append(bar)
    return '\n'.join(out)


def progress_bar(pct, width=30):
    pct = max(0.0, min(100.0, pct))
    filled = int(round(pct / 100.0 * width))
    color = grn if pct <= 50 else (yel if pct <= 80 else red)
    return color('[' + '█' * filled + '░' * (width - filled) + ']') + ' %.1f%%' % pct


def usage_card(name, u, usg, now):
    status = user_status(u, usg, now)
    tl, dl = quota_bytes(u.get('total_gb', 0)), quota_bytes(u.get('daily_gb', 0))
    out = ['', wht('--- Bandwidth Details: %s (%s) ---' % (name, u['proto'])), '']
    out.append(row('Status', status_label(status)))
    out.append(row('Data Used', '%s' % human(usg.get('total', 0))))
    if tl > 0:
        out.append(row('Total Limit', '%s GB' % gb_str(u['total_gb'])))
        out.append(row('Remaining', human(max(0, tl - usg.get('total', 0)))))
        out.append(row('Usage', progress_bar(usg.get('total', 0) * 100.0 / tl)))
    else:
        out.append(row('Total Limit', grn('Unlimited')))
    out.append(row('Used Today', human(usg.get('daily', 0))))
    if dl > 0:
        out.append(row('Daily Limit', '%s GB/day' % gb_str(u['daily_gb'])))
        out.append(row('Today', progress_bar(usg.get('daily', 0) * 100.0 / dl)))
    else:
        out.append(row('Daily Limit', grn('Unlimited')))
    out.append(row('Upload', human(usg.get('up', 0))))
    out.append(row('Download', human(usg.get('down', 0))))
    out.append(row('Speed now', 'down %s | up %s' % (human_rate(usg.get('rate_down', 0)), human_rate(usg.get('rate_up', 0)))))
    out.append(row('Max speed', 'down %s | up %s' % (human_rate(usg.get('peak_down', 0)), human_rate(usg.get('peak_up', 0)))))
    out.append(row('Expires', fmt_time(u['expiry']) if u.get('expiry') else 'Never'))
    if status == 'quota':
        out.append('\n' + red('  Total bandwidth finished - account is switched off'))
    elif status == 'daily':
        out.append('\n' + red('  Daily bandwidth finished - back after midnight'))
    return '\n'.join(out)


# ------------------------------------------------------------------ commands
def need_installed():
    st = load_settings()
    if not st.get('domain'):
        die('V2Ray is not set up yet (no settings found). Install it from the menu first.')
    return st


def cmd_api(a):
    print('FFV2RAY-API %d' % FFV2RAY_API)


def cmd_init(a):
    with locked():
        os.makedirs(V2_DIR, mode=0o700, exist_ok=True)
        st = load_settings()
        for key, attr in (('domain', 'domain'), ('tls_port', 'tls_port'), ('http_port', 'http_port'),
                          ('cert', 'cert'), ('key', 'key'), ('xray_bin', 'xray_bin'),
                          ('nginx_bin', 'nginx_bin'), ('decoy_port', 'decoy_port')):
            val = getattr(a, attr)
            if val is not None:
                st[key] = int(val) if key.endswith('_port') else val
        if st['tls_port'] == st['http_port']:
            die('TLS port and non-TLS port must be different.')
        write_json(SETTINGS_FILE, st)
        if not os.path.exists(USERS_FILE):
            save_users({})
        if not os.path.exists(USAGE_FILE):
            save_usage(load_usage())
        apply_all(force=False)
    print('OK')


def cmd_render(a):
    with locked():
        xc, nc = apply_all(force=a.restart)
    print('xray_changed=%s nginx_changed=%s' % (xc, nc))


def cmd_get(a):
    st = load_settings()
    print(st.get(a.key, ''))


def cmd_clientopts(a):
    """Show / set the client config options: connect address (bug host), SNI and WS Host header."""
    with locked():
        st = load_settings()
        changed = False
        if a.reset:
            for k in ('cfg_address', 'cfg_sni', 'cfg_host'):
                st[k] = ''
            changed = True
        for key, val in (('cfg_address', a.address), ('cfg_sni', a.sni), ('cfg_host', a.host)):
            if val is None:
                continue
            val = val.strip()
            if val and not HOST_RE.match(val):
                die('Invalid value for %s: use a domain name or IP (letters, digits, dot, dash).' % key[4:])
            st[key] = val
            changed = True
        if changed:
            write_json(SETTINGS_FILE, st)
    print(json.dumps({'address': st.get('cfg_address', ''), 'sni': st.get('cfg_sni', ''),
                      'host': st.get('cfg_host', ''), 'domain': st.get('domain', '')}))


def cmd_add(a):
    st = need_installed()
    name = a.name
    if a.proto not in PROTOS:
        die('Unknown protocol.')
    if not NAME_RE.match(name):
        die('Name must be 2-24 characters: letters, digits, _ or -')
    secs = int(a.days * 86400 + a.hours * 3600 + a.minutes * 60)
    if secs <= 0:
        die('Duration must be greater than zero.')
    custom_id = (a.id or '').strip()
    if custom_id and not ID_RE.match(custom_id):
        die('ID must be 3-30 characters: letters, digits, dot, _ or -')
    with locked():
        users = load_users()
        if name in users:
            die("Account '%s' already exists." % name)
        if custom_id and any(x.get('id') == custom_id for x in users.values()):
            die("ID '%s' is already used by another account." % custom_id)
        if a.proto == 'shadowsocks' and not any(x.get('proto') == 'shadowsocks' for x in users.values()) \
                and port_busy(st['ss_port']):
            die('Port %s is already used by another program. Pick a free one first: v2 ssopts --port 8443' % st['ss_port'])
        ws_path = norm_path(getattr(a, 'path', ''))
        if ws_path == 'default':
            ws_path = ''
        if ws_path and ws_path != PROTOS[a.proto]['path']:
            err = check_path(st, users, a.proto, ws_path)
            if err:
                die(err)
        else:
            ws_path = ''
        collect_now(st)
        now = int(time.time())
        users = load_users()
        users[name] = {
            'proto': a.proto, 'id': custom_id or str(uuid.uuid4()), 'created': now, 'expiry': now + secs,
            'total_gb': a.total, 'daily_gb': a.daily, 'locked': False, 'trial': bool(a.trial),
            'conn_limit': max(0, int(a.conn)), 'owner': a.owner or 'admin',
        }
        if a.proto == 'shadowsocks':
            users[name]['method'] = ss_method(st)
        if ws_path:
            users[name]['path'] = ws_path
        save_users(users)
        usage = load_usage()
        usage['users'][name] = new_usage(now)
        save_usage(usage, users)
        apply_all()
    print('OK')


def cmd_exists(a):
    sys.exit(0 if a.name in load_users() else 1)


def _need_user(users, name):
    if name not in users:
        die("Account '%s' was not found." % name)
    return users[name]


def cmd_del(a):
    st = need_installed()
    with locked():
        users = load_users()
        _need_user(users, a.name)
        collect_now(st)
        users = load_users()
        del users[a.name]
        save_users(users)
        usage = load_usage()
        save_usage(usage, users)
        apply_all()
    print('OK')


def cmd_renew(a):
    st = need_installed()
    with locked():
        users = load_users()
        u = _need_user(users, a.name)
        collect_now(st)
        users = load_users()
        u = users[a.name]
        now = int(time.time())
        base = max(now, u.get('expiry') or 0)
        u['expiry'] = base + int(a.days * 86400)
        save_users(users)
        if a.reset:
            usage = load_usage()
            usage['users'][a.name] = new_usage(now)
            save_usage(usage, users)
        apply_all()
    print('OK')


def cmd_setexpiry(a):
    """Set the expiry to N days from today (or never)."""
    st = need_installed()
    if not a.never and a.days is None:
        die('Give --days N (days from today) or --never.')
    with locked():
        users = load_users()
        _need_user(users, a.name)
        collect_now(st)
        users = load_users()
        u = users[a.name]
        now = int(time.time())
        if a.never:
            u['expiry'] = 0
        elif a.mode == 'day':
            u['expiry'] = eat_day_end(now, a.days)
        else:
            u['expiry'] = now + int(a.days * 86400)
        save_users(users)
        apply_all()
    print('OK')


def cmd_limit(a):
    st = need_installed()
    with locked():
        users = load_users()
        _need_user(users, a.name)
        collect_now(st)
        users = load_users()
        if a.total is not None:
            users[a.name]['total_gb'] = a.total
        if a.daily is not None:
            users[a.name]['daily_gb'] = a.daily
        if a.conn is not None:
            users[a.name]['conn_limit'] = max(0, int(a.conn))
            lim = load_limits()                      # new limit: forget old blocks of this account
            if lim['blocks'].pop(a.name, None) is not None:
                save_limits(lim)
        save_users(users)
        if a.reset:
            usage = load_usage()
            usage['users'][a.name] = new_usage(int(time.time()))
            save_usage(usage, users)
        apply_all()
    print('OK')


def _swap_runtime_email(st, proto, ident, old, new, method=None):
    """Rename one live Xray client without restarting Xray, so nobody is disconnected.
    True when it worked; False when the caller has to fall back to the normal (restarting) apply."""
    if not (xray_api_has(st, 'rmu') and xray_api_has(st, 'adu')):
        return False
    live = [str(i.get('tag', '')) for i in (read_json(XRAY_CONF, {}) or {}).get('inbounds', [])]
    if (proto + '-xhttp') in live or (proto == 'vless' and 'vless-reality' in live):
        return False                  # XHTTP / REALITY doors need the clients changed there too: use the normal apply
    tags = [proto + '-ws', proto + '-grpc', proto + '-dnstt']
    if proto == 'shadowsocks' and int(st.get('ss_port') or 0) > 0:
        tags.append('shadowsocks-direct')

    def add(email):
        if proto == 'shadowsocks':
            client = {'password': ident, 'method': method or SS_DEFAULT_METHOD, 'email': email}
        elif proto == 'trojan':
            client = {'password': ident, 'email': email}
        else:
            client = {'id': ident, 'email': email}
        path = os.path.join(V2_DIR, 'rename-user.json')
        try:
            write_text(path, json.dumps({'inbounds': [{'tag': t, 'protocol': proto, 'settings': {'clients': [client]}}
                                                      for t in tags]}))
            return xray_api(st, 'adu', [path])[0] == 0
        finally:
            try:
                os.remove(path)
            except OSError:
                pass

    for t in tags:
        if xray_api(st, 'rmu', ['-tag=' + t, old])[0] != 0:
            if t != tags[0]:                              # the first inbound was already changed: put it back
                add(old)
            return False
    if add(new):
        return True
    add(old)                                              # could not add the new name: give the old one back
    return False


def cmd_rename(a):
    """Change the account name. The id (UUID) stays the same, so every client config keeps working."""
    st = need_installed()
    old, new = a.name, a.new_name
    if not NAME_RE.match(new):
        die('Name must be 2-24 characters: letters, digits, _ or -')
    with locked():
        users = load_users()
        _need_user(users, old)
        if new == old:
            print('OK')
            return
        if any(n.lower() == new.lower() for n in users if n != old):   # Xray treats e-mails case-insensitively
            die("Account '%s' already exists." % new)
        collect_now(st)
        users = load_users()
        usage = load_usage()
        now = int(time.time())
        before = json.dumps(render_xray(st, users, usage, now), indent=2, sort_keys=True) + '\n'
        in_sync = (before == read_text(XRAY_CONF))
        u = users.pop(old)
        users[new] = u
        if old in usage['users']:
            usage['users'][new] = usage['users'].pop(old)
        lim = load_limits()                               # device memory / refusals belong to the old name
        lim['devices'].pop(old, None)
        lim['blocks'].pop(old, None)
        save_users(users)
        save_usage(usage, users)
        save_limits(lim)
        after = json.dumps(render_xray(st, users, usage, now), indent=2, sort_keys=True) + '\n'
        if after == before:                               # not in the running config (locked / expired): nothing to do
            apply_all()
        elif in_sync and u['proto'] in PROTOS and _swap_runtime_email(st, u['proto'], v2_ident(u), old, new, ss_method(st, u)):
            write_text(XRAY_CONF, after)                  # running Xray already has the new name: no restart
        else:
            apply_all()                                   # same as every other account change
    print('OK')


def cmd_doctor(a):
    """Health check of everything that serves VMess / VLESS / Trojan / Shadowsocks."""
    st = load_settings()
    users = load_users()
    usage = load_usage()
    ok_all = True

    def line(ok, text):
        nonlocal ok_all
        ok_all = ok_all and ok
        print('  %s %s' % ('[ OK ]' if ok else '[FAIL]', text))

    cfg = render_xray(st, users, usage, int(time.time()))
    good, why = xray_config_ok(st, json.dumps(cfg, indent=2, sort_keys=True) + '\n')
    line(good, 'Xray accepts the configuration' + ('' if good else ': ' + why))
    line(xray_active(), 'Xray service (%s) is running' % XRAY_SERVICE)
    if int(st.get('decoy_port') or 0) == 0:
        good, why = nginx_config_ok(st, render_nginx(st, users))
        line(good, 'nginx accepts the configuration' + ('' if good else ': ' + why))
        line(run(['systemctl', 'is-active', '--quiet', NGINX_SERVICE])[0] == 0, 'nginx service (%s) is running' % NGINX_SERVICE)
    line(os.path.exists(st['cert']) and os.path.exists(st['key']), 'TLS certificate files exist')
    ss_users = [n for n, x in users.items() if x.get('proto') == 'shadowsocks']
    if ss_users:
        line(not st.get('ss_safe'), 'Shadowsocks is on' + (' (SAFE MODE "%s": run v2 ssopts --reset)' % st['ss_safe'] if st.get('ss_safe') else ''))
    if st.get('ext_safe'):
        line(False, 'XHTTP / REALITY are OFF (safe mode): fix the cause, then run: v2 transports --reset')
    err = read_text(ERROR_FILE)
    if err:
        print('\n  Last problem the manager handled:\n    ' + err.strip())
    print('\n  ' + ('Everything looks fine.' if ok_all else 'Something is wrong - see the FAIL lines above.'))
    print('  Xray log: tail -n 30 /var/log/xray/error.log')


def _gen_reality_keys(st, keep_short=False):
    code, out, err = run([st['xray_bin'], 'x25519'], timeout=15)
    text = (out or '') + (err or '')
    pm = re.search(r'(?im)^\s*private\s*key\s*:\s*(\S+)', text)
    pu = re.search(r'(?im)^\s*(?:public\s*key|password(?:\s*\(\s*publickey\s*\))?)\s*:\s*(\S+)', text)
    if code != 0 or not pm or not pu:
        die('Could not create the REALITY keys with "xray x25519": ' + text.strip()[-200:])
    st['reality_private'], st['reality_public'] = pm.group(1), pu.group(1)
    if not (keep_short and st.get('reality_short_id')):
        st['reality_short_id'] = os.urandom(8).hex()


def cmd_transports(a):
    """Show / set XHTTP (on / off) and the VLESS REALITY port, camouflage site and keys."""
    with locked():
        st = load_settings()
        changed = False
        if a.reset and st.get('ext_safe'):
            st['ext_safe'] = ''
            changed = True
        if a.xhttp is not None:
            st['xhttp'] = a.xhttp
            if a.xhttp == 'on':
                st['ext_safe'] = ''
            changed = True
        if a.reality_dest is not None:
            host, _, prt = a.reality_dest.strip().partition(':')
            if not HOST_RE.match(host) or (prt and not prt.isdigit()):
                die('Invalid site: use a real HTTPS website such as www.microsoft.com or www.microsoft.com:443')
            st['reality_dest'] = '%s:%s' % (host, prt or '443')
            if a.reality_sni is None:
                st['reality_sni'] = host
            changed = True
        if a.reality_sni is not None:
            if not HOST_RE.match(a.reality_sni.strip()):
                die('Invalid server name.')
            st['reality_sni'] = a.reality_sni.strip()
            changed = True
        if a.reality_port is not None:
            port = a.reality_port
            if port != 0:
                reserved = {int(st['tls_port']), int(st['http_port']), int(st['api_port']), int(st.get('ss_port') or 0)}
                reserved.update(d[k] for d in PROTOS.values() for k in ('port', 'gport', 'dport', 'xport') if k in d)
                if not 1 <= port <= 65535 or port in reserved or port in (22, 53):
                    die('That port cannot be used (reserved or invalid). Try 8443, 2083, 2087 ...')
                if port != int(st.get('reality_port') or 0) and port_busy(port):
                    die('Port %d is already in use by another program.' % port)
                st['ext_safe'] = ''
            st['reality_port'] = port
            changed = True
        if a.link_id is not None:
            st['link_id'] = a.link_id
            changed = True
        if a.regen_keys:
            st['reality_private'] = ''
            changed = True
        if int(st.get('reality_port') or 0) > 0 and (not st.get('reality_private') or not st.get('reality_public')):
            _gen_reality_keys(st, keep_short=bool(st.get('reality_short_id')))
            changed = True
        if changed:
            write_json(SETTINGS_FILE, st)
            apply_all()
            st = load_settings()
    print(json.dumps({'xhttp': st.get('xhttp', 'on'), 'reality_port': int(st.get('reality_port') or 0),
                      'reality_dest': st.get('reality_dest'), 'reality_sni': st.get('reality_sni'),
                      'public_key': st.get('reality_public'), 'short_id': st.get('reality_short_id'),
                      'link_id': st.get('link_id', 'uuid'),
                      'safe_mode': st.get('ext_safe') or 'normal'}))


def cmd_ssopts(a):
    """Show / set the direct Shadowsocks port and the host clients use for it."""
    with locked():
        st = load_settings()
        changed = False
        if a.reset or a.port is not None:
            if st.get('ss_safe'):
                st['ss_safe'] = ''
                changed = True
        if a.port is not None:
            reserved = {int(st['tls_port']), int(st['http_port']), int(st['api_port'])}
            reserved.update(d[k] for d in PROTOS.values() for k in ('port', 'gport', 'dport', 'xport') if k in d)
            if not 1 <= a.port <= 65535 or a.port in reserved or a.port in (22, 53):
                die('That port cannot be used (reserved or invalid). Try 8388, 8443, 2053 ...')
            if a.port != int(st.get('ss_port') or 0) and port_busy(a.port):
                die('Port %d is already in use by another program.' % a.port)
            st['ss_port'] = a.port
            changed = True
        if a.host is not None:
            val = a.host.strip()
            if val and not HOST_RE.match(val):
                die('Invalid host: use a domain name or IP.')
            st['ss_host'] = val
            changed = True
        if changed:
            write_json(SETTINGS_FILE, st)
            apply_all()
    print(json.dumps({'port': int(st['ss_port']), 'host': ss_direct_host(st), 'safe_mode': st.get('ss_safe') or 'normal'}))


def cmd_setpath(a):
    """Change the WebSocket path of an account (empty / default = back to the protocol's own path)."""
    st = need_installed()
    ws_path = norm_path(a.path)
    with locked():
        users = load_users()
        _need_user(users, a.name)
        u = users[a.name]
        if ws_path.lower() in ('', 'default') or ws_path == PROTOS[u['proto']]['path']:
            u.pop('path', None)
        else:
            err = check_path(st, users, u['proto'], ws_path, exclude=a.name)
            if err:
                die(err)
            u['path'] = ws_path
        save_users(users)
        apply_all()
    print('OK')


def _set_lock(name, value):
    st = need_installed()
    with locked():
        users = load_users()
        _need_user(users, name)
        collect_now(st)
        users = load_users()
        users[name]['locked'] = value
        save_users(users)
        apply_all()
    print('OK')


def cmd_lock(a):
    _set_lock(a.name, True)


def cmd_unlock(a):
    _set_lock(a.name, False)


def cmd_cleanup(a):
    st = need_installed()
    with locked():
        collect_now(st)
        users = load_users()
        usage = load_usage()
        now = int(time.time())
        gone = [n for n, u in users.items()
                if u.get('expiry') and now >= u['expiry']]
        for n in gone:
            del users[n]
        save_users(users)
        save_usage(usage, users)
        apply_all()
    print('Removed %d expired account(s).' % len(gone))


def select_names(proto=None):
    users = load_users()
    names = sorted(users)
    if proto:
        names = [n for n in names if users[n]['proto'] == proto]
    return users, names


def cmd_names(a):
    users, names = select_names(a.proto)
    usage = load_usage()
    now = int(time.time())
    for n in names:
        u = users[n]
        usg = usage['users'].get(n, {})
        print('%s|%s|%s|%s|%s' % (n, u['proto'], user_status(u, usg, now),
                                  fmt_time(u['expiry']) if u.get('expiry') else 'Never',
                                  usage_text(u, usg)))


def cmd_counts(a):
    users = load_users()
    counts = {p: 0 for p in PROTO_ORDER}
    for u in users.values():
        counts[u['proto']] = counts.get(u['proto'], 0) + 1
    print(' '.join('%s=%d' % (p, counts[p]) for p in PROTO_ORDER))


def mag(s): return C.c('0;35', s)


SPINNER = '⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
SPEED_FLOOR = 1048576.0       # the speed bars are at least 1 MB/s wide, so tiny speeds do not look full


def term_size():
    try:
        sz = shutil.get_terminal_size((80, 24))
        return sz.columns, sz.lines
    except Exception:
        return 80, 24


def bar(frac, width, color):
    frac = max(0.0, min(1.0, frac))
    filled = int(round(frac * width))
    return color('█' * filled) + dim('░' * (width - filled))


def pct_color(frac):
    return grn if frac <= 0.5 else (yel if frac <= 0.8 else red)


def stat_row(label, frac, width, color, text):
    return '  %s %s %s' % (label.ljust(8), bar(frac, width, color), text)


def collect_view(proto):
    """Everything the dashboard needs, read once (the live view calls this about once a second)."""
    users, names = select_names(proto)
    usage = load_usage()
    now = int(time.time())
    devs = device_activity()
    return {'users': users, 'names': names, 'usage': usage, 'now': now, 'devs': devs}


STATUS_ICON = {'active': '🟢', 'locked': '🔒', 'expired': '🗓️', 'quota': '📦', 'daily': '📦'}


def badge(bg, text):
    return C.c('1;38;5;16;48;5;%d' % bg, ' %s ' % text)


def gauge(frac, width):
    """Usage gauge like the SSH list: green below 65%, orange below 90%, red above."""
    frac = max(0.0, min(1.0, frac))
    filled = int(round(frac * width))
    col = grn if frac < 0.65 else (yel if frac < 0.9 else red)
    return col('▰' * filled) + dim('▱' * (width - filled)) + ' ' + col('%3d%%' % int(frac * 100))


def reseller_names():
    """Reseller accounts known to the panel (resellers.db lives next to the v2ray folder)."""
    names = set()
    try:
        with open(os.path.join(os.path.dirname(V2_DIR.rstrip('/')), 'resellers.db')) as f:
            for line in f:
                line = line.strip()
                if line and not line.startswith('#'):
                    names.add(line.split(':', 1)[0])
    except OSError:
        pass
    return names


def head_lines(summary, cols, title='V2RAY USERS'):
    parts = summary.split('\n')
    out = [wht(title) + '  ' + dim(parts[0])]
    out += [dim(p) for p in parts[1:]]
    out.append(dim('─' * min(cols - 1, 60)))
    return out


def dashboard(view, disp, frame, cols, animate):
    """One block of lines per account: devices, today, total, download and upload speed as bars.
    `disp` keeps the speeds that are drawn so the speed bars glide to their new value."""
    users, names, usage, now, devs = view['users'], view['names'], view['usage'], view['now'], view['devs']
    today = today_str(now)
    fresh = (now - usage.get('ts', 0)) <= 20          # the limiter service must be updating the counters
    width = max(8, min(24, cols - 40))

    info = {}
    for n in names:
        usg = usage['users'].get(n, {})
        daily = usg.get('daily', 0) if usg.get('day') == today else 0
        r_dn = usg.get('rate_down', 0) if fresh else 0
        r_up = usg.get('rate_up', 0) if fresh else 0
        d = disp.setdefault(n, {'down': 0.0, 'up': 0.0})
        for key, target in (('down', r_dn), ('up', r_up)):
            if animate:
                d[key] += (target - d[key]) * 0.35
                if abs(target - d[key]) < 1:
                    d[key] = float(target)
            else:
                d[key] = float(target)
        info[n] = (usg, daily, d['down'], d['up'])

    max_daily = max([v[1] for v in info.values()] + [1])
    max_total = max([v[0].get('total', 0) for v in info.values()] + [1])
    scale = max([SPEED_FLOOR] + [v[2] for v in info.values()] + [v[3] for v in info.values()])
    live_n = 0
    blocks = []
    reseller_set = reseller_names()
    admin_n = res_n = store_n = tot_used = tot_today = 0
    for n in names:
        u = users[n]
        usg, daily, r_dn, r_up = info[n]
        status = user_status(u, usg, now)
        live = bool(usg.get('last', 0) and now - usg['last'] <= 30 and fresh)
        live_n += 1 if live else 0
        if live:
            dot = grn(SPINNER[frame % len(SPINNER)] if animate else '●')
        else:
            dot = dim('○')
        # ---- card (same look as the SSH "Managed Users" list) ----
        owner = u.get('owner') or 'admin'
        cl = user_conn_limit(u)
        dv = device_count(devs.get(n))
        icon = STATUS_ICON.get(status, '•')
        rule = dim('│')
        rows = ['%s 👤 %s %s %s %s%s' % (dim('╭─'), wht(n), dim('[%s]' % u['proto']), icon, status_label(status),
                                        ('  ' + dot + dim(' live')) if live else '')]
        if owner == 'admin':
            who = badge(46, '👑 ADMIN')
            admin_n += 1
        elif owner == 'store-panel':
            who = badge(51, '🏪 STORE PANEL')
            store_n += 1
        elif owner in reseller_set:
            who = badge(208, '🏷️ RESELLER') + ' ' + C.c('1;38;5;208', owner)
            res_n += 1
        else:
            who = badge(240, '🏷️ RESELLER') + ' ' + dim(owner + ' (removed)')
            res_n += 1
        rows.append('%s  🧑‍💼 %s %s' % (rule, dim('Created by'), who))
        if u.get('expiry'):
            left = int(math.ceil((u['expiry'] - now) / 86400.0))
            if left < 0:
                dtxt = red('(expired)')
            else:
                dcol = red if left <= 3 else (yel if left <= 7 else grn)
                dtxt = dcol('(%d day(s) left)' % left)
            rows.append('%s  📅 %s %s  %s' % (rule, dim('Expires '), yel(fmt_time(u['expiry']).split(' ')[0]), dtxt))
        else:
            rows.append('%s  📅 %s %s  %s' % (rule, dim('Expires '), yel('Never'), dim('(never expires)')))
        dcolr = red if (cl > 0 and dv >= cl) else grn
        dots = ''
        if 0 < cl <= 10:
            dots = ''.join((dcolr('●') if i < dv else dim('○')) for i in range(cl)) + '  '
        rows.append('%s  🔌 %s %s%s' % (rule, dim('Devices '), dots, dcolr('%d / %s' % (dv, cl if cl > 0 else '∞'))))

        # total + today usage
        dl, tl = quota_bytes(u.get('daily_gb', 0)), quota_bytes(u.get('total_gb', 0))
        total = usg.get('total', 0)
        tot_used += total
        tot_today += daily
        if tl > 0:
            frac = total / float(tl)
            rows.append('%s  📦 %s %s' % (rule, dim('Total   '), gauge(frac, 18)))
            rows.append('%s     %s %s %s' % (rule, wht('%s / %s GB' % (human(total), gb_str(u['total_gb']))), dim('•'),
                                            grn('%s left' % human(max(0, tl - total)))))
        else:
            rows.append('%s  📦 %s %s %s %s' % (rule, dim('Total   '), cyn('∞ Unlimited'), dim('•'), wht('used ' + human(total))))
        if dl > 0:
            frac = daily / float(dl)
            rows.append('%s  📆 %s %s' % (rule, dim('Today   '), gauge(frac, 18)))
            rows.append('%s     %s %s %s' % (rule, wht('%s / %s GB' % (human(daily), gb_str(u['daily_gb']))), dim('•'),
                                            grn('%s left' % human(max(0, dl - daily)))))
        else:
            rows.append('%s  📆 %s %s %s' % (rule, dim('Today   '), wht('used ' + human(daily)), dim('(no daily limit)')))

        # live speed
        rows.append('%s  ⚡ %s ↓ %s ↑ %s' % (rule, dim('Speed   '), cyn(human_rate(r_dn).ljust(10)), mag(human_rate(r_up))))
        rows.append(dim('╰' + '─' * 42))
        blocks.append(rows)

    tot_dn = sum(v[2] for v in info.values())
    tot_up = sum(v[3] for v in info.values())
    summary = '%d account%s · %d live · ↓ %s  ↑ %s\n%d by admin · %d by store panel · %d by resellers · used %s · today %s' % (
        len(names), '' if len(names) == 1 else 's', live_n, human_rate(tot_dn), human_rate(tot_up),
        admin_n, store_n, res_n, human(tot_used), human(tot_today))
    warn = None if fresh else red('! limiter service has not updated the counters - speeds show 0')
    return blocks, summary, warn


def render_static(view, proto):
    disp = {}
    cols = term_size()[0]
    blocks, summary, warn = dashboard(view, disp, 0, cols, False)
    out = head_lines(summary, cols)
    if warn:
        out.append(warn)
    for rows in blocks:
        out.extend(rows)
        out.append('')
    return out


def cmd_list(a):
    users, names = select_names(a.proto)
    if not names:
        print(yel('No accounts found.'))
        return
    interactive = sys.stdout.isatty() and sys.stdin.isatty() and not a.once
    if not interactive:
        print('\n'.join(render_static(collect_view(a.proto), a.proto)))
        return
    try:
        import select
        import termios
        import tty
    except ImportError:                                # no terminal control: fall back to one static view
        print('\n'.join(render_static(collect_view(a.proto), a.proto)))
        return
    fd = sys.stdin.fileno()
    old = termios.tcgetattr(fd)
    disp, page, frame, next_load, view = {}, 0, 0, 0.0, None
    sys.stdout.write('\033[?25l\033[2J')
    try:
        tty.setcbreak(fd)
        while True:
            t = time.time()
            if view is None or t >= next_load:
                view = collect_view(a.proto)
                next_load = t + 1.0
            cols, rows_avail = term_size()
            blocks, summary, warn = dashboard(view, disp, frame, cols, True)
            block_h = (len(blocks[0]) + 1) if blocks else 12           # a card + 1 blank line
            per_page = max(1, (rows_avail - 7) // block_h)
            pages = max(1, (len(blocks) + per_page - 1) // per_page)
            page = max(0, min(page, pages - 1))
            out = head_lines(summary, cols)
            if warn:
                out.append(warn)
            for rows in blocks[page * per_page:(page + 1) * per_page]:
                out.extend(rows)
                out.append('')
            keys = '[n]ext [p]rev ' if pages > 1 else ''
            out.append(dim('page %d/%d   %s[q] quit   live, refreshes every second' % (page + 1, pages, keys)))
            sys.stdout.write('\033[H' + '\033[K\n'.join(out) + '\033[K\n\033[J')
            sys.stdout.flush()
            frame += 1
            if select.select([fd], [], [], 0.2)[0]:
                key = os.read(fd, 8)
                if key in (b'q', b'Q'):
                    break
                if key in (b'n', b'N', b' ', b'\x1b[C', b'\x1b[B'):
                    page = (page + 1) % pages
                elif key in (b'p', b'P', b'\x1b[D', b'\x1b[A'):
                    page = (page - 1) % pages
                sys.stdout.write('\033[2J')
    except KeyboardInterrupt:
        pass
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, old)
        sys.stdout.write('\033[?25h\n')
        sys.stdout.flush()


def cmd_show(a):
    st = need_installed()
    users = load_users()
    u = _need_user(users, a.name)
    print(account_card(a.name, u, st))


def cmd_usage(a):
    users = load_users()
    u = _need_user(users, a.name)
    usage = load_usage()
    print(usage_card(a.name, u, usage['users'].get(a.name, new_usage(int(time.time()))), int(time.time())))


LOG_RE = re.compile(r'^(\d{4}/\d\d/\d\d \d\d:\d\d:\d\d)(?:\.\d+)? (?:from )?(\S+) accepted .*?email: (\S+)')


def recent_log_activity(window):
    """{email: {'ips': set, 'conns': n, 'last': ts}} from the Xray access log."""
    result = {}
    try:
        size = os.path.getsize(ACCESS_LOG)
        with open(ACCESS_LOG, 'rb') as f:
            f.seek(max(0, size - 4 * 1024 * 1024))
            data = f.read().decode('utf-8', 'replace')
    except (IOError, OSError):
        return result
    now = time.time()
    for line in data.splitlines():
        m = LOG_RE.match(line)
        if not m:
            continue
        try:
            ts = time.mktime(time.strptime(m.group(1), '%Y/%m/%d %H:%M:%S'))
        except ValueError:
            continue
        if now - ts > window:
            continue
        addr = m.group(2)
        ip = addr.rsplit(':', 1)[0].strip('[]') if ':' in addr else addr
        d = result.setdefault(m.group(3), {'ips': set(), 'conns': 0, 'last': 0})
        d['ips'].add(ip)
        d['conns'] += 1
        d['last'] = max(d['last'], ts)
    return result


def _log_ip(addr):
    """Client IP out of the address field of an Xray access-log line."""
    for pre in ('tcp:', 'udp:'):
        if addr.startswith(pre):
            addr = addr[len(pre):]
    if addr.startswith('['):
        return addr[1:addr.find(']')] if ']' in addr else addr.strip('[]')
    return addr.rsplit(':', 1)[0] if ':' in addr else addr


def device_prefixes():
    st = load_settings()
    out = []
    for key, default, lo, hi in (('device_v4_prefix', DEVICE_V4_PREFIX, 8, 32), ('device_v6_prefix', DEVICE_V6_PREFIX, 32, 128)):
        try:
            out.append(min(hi, max(lo, int(st.get(key, default)))))
        except (TypeError, ValueError):
            out.append(default)
    return out[0], out[1]


def device_key(ip, v4=DEVICE_V4_PREFIX, v6=DEVICE_V6_PREFIX):
    """One key per physical device: the network block (/24 or /64) the source IP lives in."""
    try:
        a = ipaddress.ip_address(ip)
    except ValueError:
        return ip
    if a.version == 6 and a.ipv4_mapped is not None:
        a = a.ipv4_mapped
    bits = v4 if a.version == 4 else v6
    full = 32 if a.version == 4 else 128
    if bits >= full:
        return str(a)
    return str(ipaddress.ip_network('%s/%d' % (a, bits), strict=False))


_dev_cache = {'t': 0.0, 'w': 0, 'v': {}}


def device_activity(window=DEVICE_WINDOW):
    """{email: {'ips': {device_key: first_ts}, 'last_ip': {device_key: ts}, 'conns': n, 'last': ts, 'proxy': bool}}
    Devices are told apart by the network block (/24, IPv6 /64) of their source IP. Connections that Xray sees as local (127.0.0.1)
    cannot be told apart, they only show that the account is active. A device that was refused
    because the account is over its limit is not counted while it is refused."""
    nowt = time.time()
    if _dev_cache['v'] and _dev_cache['w'] == window and nowt - _dev_cache['t'] < 2:
        return _dev_cache['v']
    blocks = load_limits().get('blocks', {})
    p4, p6 = device_prefixes()
    result = {}
    try:
        size = os.path.getsize(ACCESS_LOG)
        with open(ACCESS_LOG, 'rb') as f:
            f.seek(max(0, size - 4 * 1024 * 1024))
            data = f.read().decode('utf-8', 'replace')
    except (IOError, OSError):
        return result
    for line in data.splitlines():
        m = LOG_RE.match(line)
        if not m:
            continue
        try:
            ts = time.mktime(time.strptime(m.group(1), '%Y/%m/%d %H:%M:%S'))
        except ValueError:
            continue
        if nowt - ts > window:
            continue
        ip, name = _log_ip(m.group(2)), m.group(3)
        d = result.setdefault(name, {'ips': {}, 'last_ip': {}, 'conns': 0, 'last': 0, 'proxy': False})
        if ip in LOCAL_IPS:
            d['proxy'] = True
        else:
            ip = device_key(ip, p4, p6)               # same network block = same device
            if ts < blocks.get(name, {}).get(ip, 0):
                continue                              # refused device: ignore its attempts
            d['ips'].setdefault(ip, ts)
            d['last_ip'][ip] = max(d['last_ip'].get(ip, 0), ts)
        d['conns'] += 1
        d['last'] = max(d['last'], ts)
    _dev_cache.update(t=nowt, w=window, v=result)
    return result


def device_count(d):
    """Number of devices online for one account entry of device_activity()."""
    if not d:
        return 0
    return max(len(d['ips']), 1 if d['conns'] else 0)


def cmd_online(a):
    users, names = select_names(a.proto)
    if a.name:
        _need_user(users, a.name)
        names = [a.name]
    if not names:
        print(yel('No accounts found.'))
        return
    window = a.minutes * 60
    log = recent_log_activity(window)
    usage = load_usage()
    now = time.time()
    print(wht('Login check (live = traffic in last 30s, recent = connections in last %d min)' % a.minutes))
    print(dim('-' * 66))
    for n in names:
        usg = usage['users'].get(n, {})
        live = usg.get('last', 0) and now - usg['last'] <= 30
        d = log.get(n)
        dot = grn('●') if live else (yel('●') if d else dim('○'))
        state = grn('LIVE') if live else (yel('recent') if d else dim('offline'))
        extra = ''
        if d:
            ips = sorted(i for i in d['ips'] if i not in ('127.0.0.1', '::1'))
            extra = '  conns:%d  ips:%s  last:%ds ago' % (
                d['conns'], (','.join(ips[:3]) if ips else 'via proxy'), int(now - d['last']))
        cl = user_conn_limit(users[n])
        dv = device_count(device_activity().get(n))
        extra += '  devices:%d/%s' % (dv, cl if cl > 0 else 'inf')
        print('%s %-14s %-6s %s%s' % (dot, n[:14], users[n]['proto'], state, extra))


def build_monitor():
    st = load_settings()
    users = load_users()
    usage = load_usage()
    now = int(time.time())
    lines = [wht('XRAY LIVE BANDWIDTH MONITOR') + dim('   (Ctrl+C to exit)'), dim('─' * 50)]
    age = now - usage.get('ts', 0)
    if age > 20:
        lines.append(red('! limiter service has not updated for %ds - is it running?' % age))
    if not users:
        lines.append(yel('No accounts yet.'))
    tot_rate_d = tot_rate_u = 0
    for n in sorted(users):
        u = users[n]
        usg = usage['users'].get(n, new_usage(now))
        status = user_status(u, usg, now)
        tl = quota_bytes(u.get('total_gb', 0))
        dl = quota_bytes(u.get('daily_gb', 0))
        live = usg.get('last', 0) and now - usg['last'] <= 30
        lines.append('%s %s %s  %s' % (grn('●') if live else dim('○'), wht(n), dim('[%s]' % u['proto']), status_label(status)))
        if tl > 0:
            lines.append('   Total : %s / %s GB  %s' % (human(usg.get('total', 0)), gb_str(u['total_gb']),
                                                         progress_bar(usg.get('total', 0) * 100.0 / tl, 16)))
        else:
            lines.append('   Total : %s / Unlimited' % human(usg.get('total', 0)))
        if dl > 0:
            lines.append('   Today : %s / %s GB  %s' % (human(usg.get('daily', 0)), gb_str(u['daily_gb']),
                                                         progress_bar(usg.get('daily', 0) * 100.0 / dl, 16)))
        else:
            lines.append('   Today : %s' % human(usg.get('daily', 0)))
        lines.append('   Speed : down %s | up %s' % (human_rate(usg.get('rate_down', 0)), human_rate(usg.get('rate_up', 0))))
        lines.append('   Exp   : %s' % (fmt_time(u['expiry']) if u.get('expiry') else 'Never'))
        tot_rate_d += usg.get('rate_down', 0)
        tot_rate_u += usg.get('rate_up', 0)
    lines.append(dim('─' * 50))
    lines.append('All users now: down %s | up %s' % (human_rate(tot_rate_d), human_rate(tot_rate_u)))
    return '\n'.join(lines)


def cmd_monitor(a):
    if a.once:
        print(build_monitor())
        return
    try:
        while True:
            sys.stdout.write('\033[H\033[2J' + build_monitor() + '\n')
            sys.stdout.flush()
            time.sleep(1)
    except KeyboardInterrupt:
        print()


# ------------------------------------------------------------------ live device limit
# How it works (nothing here restarts Xray or cuts a connected device):
#   * only the NEW bytes of the Xray access log are read on every poll (no re-reading of a big file) and
#     nothing at all is read while no account has a device limit;
#   * every account remembers its devices (network block of the source IP) in the order they showed up;
#   * the first <limit> devices keep working, a device above the limit is refused for BLOCK_SECONDS
#     (kept refused while it keeps trying) by a routing rule that is added to the RUNNING Xray over its API;
#   * devices already connected are never disconnected, the rule only decides about new streams of the
#     extra device. Any API problem simply means "no refusal", never a restart.
RULE_PREFIX = 'ffdev:'
_live = {'applied': {}, 'pid': None, 'pid_ts': 0.0, 'retry': 0.0, 'fails': 0, 'warned': False}
_dev_rt = {'tail': None, 'on': False, 'saved': 0.0}
_api_caps = {}
_ts_cache = {}


class LogTail(object):
    """Reads only what the Xray access log gained since the last call."""
    MAX_READ = 2 * 1024 * 1024
    BACKLOG = 512 * 1024

    def __init__(self):
        self.ident = None
        self.pos = 0
        self.rest = b''

    def rewind(self):
        self.ident = None            # next read starts a little before the end to learn who is online now

    def skip_to_end(self):
        try:
            s = os.stat(ACCESS_LOG)
        except OSError:
            self.ident = None
            return
        self.ident, self.pos, self.rest = (s.st_dev, s.st_ino), s.st_size, b''

    def read(self):
        try:
            s = os.stat(ACCESS_LOG)
        except OSError:
            self.ident = None
            return []
        ident = (s.st_dev, s.st_ino)
        if self.ident != ident:
            first = self.ident is None
            self.ident = ident
            self.pos = max(0, s.st_size - self.BACKLOG) if first else 0     # new file after a log rotation
            self.rest = b''
        elif s.st_size < self.pos:                                           # file was truncated
            self.pos, self.rest = 0, b''
        if s.st_size <= self.pos:
            return []
        try:
            with open(ACCESS_LOG, 'rb') as f:
                f.seek(self.pos)
                chunk = f.read(self.MAX_READ)
        except (IOError, OSError):
            return []
        self.pos += len(chunk)
        data = self.rest + chunk
        cut = data.rfind(b'\n')
        if cut < 0:
            self.rest = data[-65536:]
            return []
        self.rest = data[cut + 1:]
        out = []
        for line in data[:cut].decode('utf-8', 'replace').split('\n'):
            m = LOG_RE.match(line)
            if not m:
                continue
            stamp = m.group(1)
            ts = _ts_cache.get(stamp)
            if ts is None:
                try:
                    ts = time.mktime(time.strptime(stamp, '%Y/%m/%d %H:%M:%S'))
                except ValueError:
                    continue
                if len(_ts_cache) > 64:
                    _ts_cache.clear()
                _ts_cache[stamp] = ts
            out.append((ts, _log_ip(m.group(2)), m.group(3)))
        return out


def xray_api(st, sub, args, timeout=8):
    return run([st['xray_bin'], 'api', sub, '--server=127.0.0.1:%d' % int(st['api_port'])] + list(args), timeout=timeout)


def xray_api_has(st, sub):
    """True when this Xray build knows `xray api <sub>` (checked once)."""
    key = (st['xray_bin'], sub)
    if key not in _api_caps:
        rc, out, err = run([st['xray_bin'], 'api', sub, '-h'], timeout=6)
        text = ((out or '') + (err or '')).lower()
        _api_caps[key] = ('unknown' not in text) and ('usage' in text or rc == 0)
    return _api_caps[key]


def xray_main_pid():
    rc, out, _ = run(['systemctl', 'show', '-p', 'MainPID', XRAY_SERVICE], timeout=5)
    if rc != 0:
        return None
    m = re.search(r'MainPID=(\d+)', out or '')
    return m.group(1) if m and m.group(1) != '0' else None


def enforce_device_limits(users, now):
    """Decide which devices are over their account's limit. Returns the routing rules that should be live
    ({ruleTag: rule}); sync_block_rules() puts them into the running Xray."""
    rt = _dev_rt
    if rt['tail'] is None:
        rt['tail'] = LogTail()
    limited = set(n for n, u in users.items() if user_conn_limit(u) > 0)
    lim = load_limits()
    blocks, devices = lim['blocks'], lim['devices']
    if not limited:
        rt['tail'].skip_to_end()
        rt['on'] = False
        if blocks or devices:
            lim['blocks'], lim['devices'] = {}, {}
            save_limits(lim)
        return {}
    if not rt['on']:
        rt['tail'].rewind()
        rt['on'] = True
    p4, p6 = device_prefixes()
    changed = False
    tried = {}
    for ts, ip, name in rt['tail'].read():
        if name not in limited or ip in LOCAL_IPS:
            continue                                  # a local source cannot be told apart from others
        key = device_key(ip, p4, p6)
        until = blocks.get(name, {}).get(key, 0)
        if until and ts < until:                      # refused device: not online, but keep refusing while it tries
            if ts > tried.get((name, key), 0):
                tried[(name, key)] = ts
            continue
        d = devices.setdefault(name, {})
        e = d.get(key)
        if not isinstance(e, dict) or 'first' not in e or 'last' not in e:
            e = d[key] = {'first': ts, 'last': ts}
            changed = True
        if ts > e['last']:
            e['last'] = ts
    for name in list(devices):                        # forget silent devices and accounts without a limit
        d = devices[name]
        if name not in limited or not isinstance(d, dict):
            del devices[name]
            changed = True
            continue
        for key in list(d):
            e = d[key]
            if not isinstance(e, dict) or now - e.get('last', 0) > DEVICE_WINDOW:
                del d[key]
                changed = True
        if not d:
            del devices[name]
    for name in sorted(limited):                      # over the limit: the newest devices are refused
        d = devices.get(name)
        cl = user_conn_limit(users[name])
        if not d or len(d) <= cl:
            continue
        for key, _e in sorted(d.items(), key=lambda kv: (kv[1]['first'], kv[0]))[cl:]:
            blocks.setdefault(name, {})[key] = now + BLOCK_SECONDS
            del d[key]
            changed = True
    for (name, key), ts in tried.items():             # a refused device that keeps trying stays refused
        if ts + BLOCK_SECONDS > blocks.get(name, {}).get(key, 0):
            blocks.setdefault(name, {})[key] = int(ts + BLOCK_SECONDS)
            changed = True
    desired = {}
    for name in list(blocks):
        b = blocks[name]
        for key in list(b):
            if b[key] <= now or name not in limited:
                del b[key]
                changed = True
            else:
                tag = RULE_PREFIX + name + '@' + key
                desired[tag] = {'type': 'field', 'ruleTag': tag, 'user': [name], 'source': [key],
                                'outboundTag': 'blocked'}
        if not b:
            del blocks[name]
    if changed or now - rt['saved'] >= 30:
        rt['saved'] = now
        save_limits(lim)
    return desired


def sync_block_rules(st, desired, now=None):
    """Make the running Xray carry exactly the `desired` refusals. Never restarts anything; on any problem
    it just tries again a few seconds later (and nobody is refused meanwhile)."""
    now = time.time() if now is None else now
    lv = _live
    applied = lv['applied']
    if not desired and not applied:
        return
    if now - lv['pid_ts'] >= 6:                       # Xray was restarted from outside: its live rules are gone
        lv['pid_ts'] = now
        pid = xray_main_pid()
        if pid is not None and lv['pid'] is not None and pid != lv['pid']:
            applied.clear()
        if pid is not None:
            lv['pid'] = pid
    stale = sorted(t for t in applied if t not in desired)
    fresh = dict((t, r) for t, r in desired.items() if t not in applied)
    if not stale and not fresh:
        return
    if now < lv['retry']:
        return
    if not (xray_api_has(st, 'adrules') and xray_api_has(st, 'rmrules')):
        if not lv['warned']:
            lv['warned'] = True
            sys.stderr.write('ffv2ray: this Xray build has no routing API, devices are only counted, not refused\n')
        return
    ok = True
    if stale:
        rc, out, err = xray_api(st, 'rmrules', stale)
        text = ((out or '') + (err or '')).lower()
        if rc == 0 or 'not found' in text or 'no such' in text or 'not exist' in text:
            for t in stale:
                applied.pop(t, None)
        else:
            ok = False
    if fresh and ok:
        path = os.path.join(V2_DIR, 'dev-rules.json')
        try:
            write_text(path, json.dumps({'routing': {'rules': [fresh[t] for t in sorted(fresh)]}}))
            rc, out, err = xray_api(st, 'adrules', [path])
        finally:
            try:
                os.remove(path)
            except OSError:
                pass
        if rc == 0:
            applied.update(fresh)
        else:
            ok = False
    if ok:
        lv['fails'] = 0
    else:
        lv['fails'] += 1
        lv['retry'] = now + min(60, 5 * lv['fails'])
        if lv['fails'] in (1, 10):
            sys.stderr.write('ffv2ray: could not update the live device rules (will retry)\n')


def daemon_tick(last_ts):
    """One poll: count traffic, enforce limits, drop expired trials, re-render when needed."""
    st = load_settings()
    if not st.get('domain'):
        return last_ts
    with locked():
        users = load_users()
        usage = load_usage()
        now = int(time.time())
        dt = (now - last_ts) if last_ts else 0
        deltas = query_stats(st)
        if deltas is not None:
            accumulate(usage, deltas, now, dt)      # first poll after a start (dt 0): count the traffic, but no speed
        else:
            usage['ts'] = now
        trial_gone = [n for n, u in users.items()
                      if u.get('trial') and u.get('expiry') and now >= u['expiry']]
        if trial_gone:
            for n in trial_gone:
                del users[n]
            save_users(users)
        save_usage(usage, users)
        desired = {}
        try:
            desired = enforce_device_limits(users, now)
        except Exception as exc:                   # a log problem must never stop the bandwidth limiter
            sys.stderr.write('ffv2ray device limit error: %s\n' % exc)
        apply_all()
    try:                                           # outside the lock: a slow API call never holds up the panel
        sync_block_rules(st, desired)
    except Exception as exc:
        sys.stderr.write('ffv2ray live device rules error: %s\n' % exc)
    return now


def cmd_daemon(a):
    last = 0
    while True:
        try:
            last = daemon_tick(last)
        except Exception as exc:                   # never let the limiter die
            sys.stderr.write('ffv2ray daemon error: %s\n' % exc)
        if a.once:
            return
        time.sleep(INTERVAL)


# ------------------------------------------------------------------ argument parsing
def num(s):
    try:
        v = float(s)
    except ValueError:
        raise argparse.ArgumentTypeError('not a number: %s' % s)
    if v < 0:
        raise argparse.ArgumentTypeError('must not be negative')
    return v


def build_parser():
    p = argparse.ArgumentParser(prog='ffv2ray')
    sub = p.add_subparsers(dest='cmd')
    sub.required = True

    sub.add_parser('api').set_defaults(fn=cmd_api)

    s = sub.add_parser('init')
    for opt in ('domain', 'tls-port', 'http-port', 'cert', 'key', 'xray-bin', 'nginx-bin', 'decoy-port'):
        s.add_argument('--' + opt, dest=opt.replace('-', '_'), default=None)
    s.set_defaults(fn=cmd_init)

    s = sub.add_parser('render')
    s.add_argument('--restart', action='store_true')
    s.set_defaults(fn=cmd_render)

    s = sub.add_parser('get')
    s.add_argument('key')
    s.set_defaults(fn=cmd_get)

    s = sub.add_parser('fakesite')
    s.add_argument('--template', default=None, help='business | cloud | blog')
    s.add_argument('--off', action='store_true', help='remove the fake website')
    s.set_defaults(fn=cmd_fakesite)

    s = sub.add_parser('clientopts')
    s.add_argument('--address', default=None, help='connect address / bug host (empty = use the domain)')
    s.add_argument('--sni', default=None, help='TLS server name (empty = same as the address)')
    s.add_argument('--host', default=None, help='WebSocket Host header (empty = the real domain)')
    s.add_argument('--reset', action='store_true')
    s.set_defaults(fn=cmd_clientopts)

    s = sub.add_parser('add')
    s.add_argument('--proto', required=True)
    s.add_argument('--name', required=True)
    s.add_argument('--days', type=num, default=0)
    s.add_argument('--hours', type=num, default=0)
    s.add_argument('--minutes', type=num, default=0)
    s.add_argument('--total', type=num, default=0)
    s.add_argument('--daily', type=num, default=0)
    s.add_argument('--trial', action='store_true')
    s.add_argument('--conn', type=int, default=0, help='max devices (0 = unlimited)')
    s.add_argument('--owner', default='admin')
    s.add_argument('--id', default='', help='custom short id / password (default: random UUID)')
    s.add_argument('--path', default='', help='custom WebSocket path (default: the protocol path)')
    s.set_defaults(fn=cmd_add)

    sub.add_parser('doctor').set_defaults(fn=cmd_doctor)

    s = sub.add_parser('transports')
    s.add_argument('--xhttp', choices=('on', 'off'), default=None)
    s.add_argument('--reality-port', dest='reality_port', type=int, default=None)
    s.add_argument('--reality-dest', dest='reality_dest', default=None)
    s.add_argument('--reality-sni', dest='reality_sni', default=None)
    s.add_argument('--regen-keys', dest='regen_keys', action='store_true')
    s.add_argument('--link-id', dest='link_id', choices=('uuid', 'raw'), default=None)
    s.add_argument('--reset', action='store_true', help='switch XHTTP / REALITY back on after a safe-mode shutdown')
    s.set_defaults(fn=cmd_transports)

    s = sub.add_parser('ssopts')
    s.add_argument('--port', type=int, default=None)
    s.add_argument('--host', default=None)
    s.add_argument('--reset', action='store_true', help='switch Shadowsocks back on after a safe-mode shutdown')
    s.set_defaults(fn=cmd_ssopts)

    s = sub.add_parser('setpath')
    s.add_argument('name')
    s.add_argument('path', nargs='?', default='')
    s.set_defaults(fn=cmd_setpath)

    s = sub.add_parser('exists')
    s.add_argument('name')
    s.set_defaults(fn=cmd_exists)

    for cname, fn in (('del', cmd_del), ('lock', cmd_lock), ('unlock', cmd_unlock),
                      ('show', cmd_show), ('usage', cmd_usage)):
        s = sub.add_parser(cname)
        s.add_argument('name')
        s.set_defaults(fn=fn)

    s = sub.add_parser('rename')
    s.add_argument('name')
    s.add_argument('new_name')
    s.set_defaults(fn=cmd_rename)

    s = sub.add_parser('renew')
    s.add_argument('name')
    s.add_argument('--days', type=num, required=True)
    s.add_argument('--reset', action='store_true')
    s.set_defaults(fn=cmd_renew)

    s = sub.add_parser('setexpiry')
    s.add_argument('name')
    s.add_argument('--days', type=num, default=None, help='days from today')
    s.add_argument('--never', action='store_true')
    s.add_argument('--mode', choices=['now', 'day'], default='now', help='now = exactly N days from now, day = through that day (00:00 EAT next day)')
    s.set_defaults(fn=cmd_setexpiry)

    s = sub.add_parser('limit')
    s.add_argument('name')
    s.add_argument('--total', type=num, default=None)
    s.add_argument('--daily', type=num, default=None)
    s.add_argument('--conn', type=int, default=None, help='max devices (0 = unlimited)')
    s.add_argument('--reset', action='store_true')
    s.set_defaults(fn=cmd_limit)

    sub.add_parser('cleanup').set_defaults(fn=cmd_cleanup)
    sub.add_parser('counts').set_defaults(fn=cmd_counts)

    s = sub.add_parser('names')
    s.add_argument('--proto', default=None)
    s.set_defaults(fn=cmd_names)

    s = sub.add_parser('list')
    s.add_argument('--proto', default=None)
    s.add_argument('--once', action='store_true', help='print once instead of the live view')
    s.set_defaults(fn=cmd_list)

    s = sub.add_parser('online')
    s.add_argument('name', nargs='?', default=None)
    s.add_argument('--proto', default=None)
    s.add_argument('--minutes', type=int, default=10)
    s.set_defaults(fn=cmd_online)

    s = sub.add_parser('monitor')
    s.add_argument('--once', action='store_true')
    s.set_defaults(fn=cmd_monitor)

    s = sub.add_parser('daemon')
    s.add_argument('--once', action='store_true')
    s.set_defaults(fn=cmd_daemon)
    return p


def _glue_dash_values(argv):
    """argparse reads '--id -abc' as two options and fails; '--id=-abc' works. Glue them."""
    out, i = [], 0
    while i < len(argv):
        t = argv[i]
        if t in ('--id', '--path', '--name', '--owner') and i + 1 < len(argv) and argv[i + 1].startswith('-'):
            out.append(t + '=' + argv[i + 1])
            i += 2
            continue
        out.append(t)
        i += 1
    return out


def main(argv=None):
    argv = _glue_dash_values(list(sys.argv[1:] if argv is None else argv))
    args = build_parser().parse_args(argv)
    try:
        args.fn(args)
    except BrokenPipeError:
        try:
            sys.stdout.close()
        except Exception:
            pass
        sys.exit(0)


if __name__ == '__main__':
    main()
FF_V2RAY_PY_EOF
    chmod 755 "$V2_MANAGER"
}

fetch_v2ray_manager() {
    # Built-in copy first (always works); a newer, compatible copy from the repo replaces it.
    write_v2ray_manager
    # The built-in manager has the live user dashboard; the repo copy only replaces it when asked for
    # (run with FFV2_USE_REPO_MANAGER=yes).
    [[ "${FFV2_USE_REPO_MANAGER:-no}" == "yes" ]] || return 0
    local tmp; tmp=$(mktemp)
    if curl -fsSL --retry 2 --connect-timeout 10 "$V2_REPO_BASE/ffv2ray.py" -o "$tmp" 2>/dev/null \
        && [ -s "$tmp" ] \
        && python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$tmp" 2>/dev/null \
        && [ "$(python3 "$tmp" api 2>/dev/null)" == "FFV2RAY-API 2" ]; then
        install -m 755 "$tmp" "$V2_MANAGER"
        echo -e "${C_GREEN}✅ Manager script loaded from the repo.${C_RESET}"
    else
        echo -e "${C_DIM}ℹ️ Using the built-in manager script (repo copy not available).${C_RESET}"
    fi
    rm -f "$tmp"
}

fetch_xray_binary() {
    local repo_name xr_arch
    case "$(uname -m)" in
        x86_64|amd64)  repo_name="xray";       xr_arch="64" ;;
        aarch64|arm64) repo_name="xray-arm64"; xr_arch="arm64-v8a" ;;
        armv7l|armv6l) repo_name="xray-arm32"; xr_arch="arm32-v7a" ;;
        i?86)          repo_name="xray-32";    xr_arch="32" ;;
        *) echo -e "${C_RED}❌ Unsupported CPU: $(uname -m)${C_RESET}"; return 1 ;;
    esac
    mkdir -p "$V2_LIB_DIR"
    local new="$V2_XRAY_BIN.new"
    rm -f "$new"

    # 1) repo folder (same repo as FastDns Moded)
    if curl -fsSL --retry 2 --connect-timeout 10 "$V2_REPO_BASE/$repo_name" -o "$new" 2>/dev/null \
        && [ -s "$new" ] && [ "$(head -c4 "$new" 2>/dev/null | tail -c3)" == "ELF" ]; then
        chmod 755 "$new"
        if "$new" version >/dev/null 2>&1; then
            mv -f "$new" "$V2_XRAY_BIN"
            echo -e "${C_GREEN}✅ Xray core loaded from the repo.${C_RESET}"
            return 0
        fi
    fi
    rm -f "$new"

    # 2) official Xray-core release
    echo -e "${C_DIM}ℹ️ Repo has no usable Xray binary, using the official Xray-core release...${C_RESET}"
    local tmpd; tmpd=$(mktemp -d)
    if curl -fsSL --retry 3 --connect-timeout 15 \
        "https://github.com/XTLS/Xray-core/releases/latest/download/Xray-linux-${xr_arch}.zip" -o "$tmpd/xray.zip" \
        && python3 -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extract("xray", sys.argv[2])' "$tmpd/xray.zip" "$tmpd" \
        && [ -s "$tmpd/xray" ]; then
        install -m 755 "$tmpd/xray" "$new"
        if "$new" version >/dev/null 2>&1; then
            mv -f "$new" "$V2_XRAY_BIN"
            rm -rf "$tmpd"
            echo -e "${C_GREEN}✅ Xray core installed: $("$V2_XRAY_BIN" version 2>/dev/null | head -n 1)${C_RESET}"
            return 0
        fi
    fi
    rm -rf "$tmpd" "$new"
    echo -e "${C_RED}❌ Could not download a working Xray binary.${C_RESET}"
    return 1
}

write_v2ray_units() {
    local py nginx_bin
    py=$(command -v python3)
    nginx_bin=$(command -v nginx || echo /usr/sbin/nginx)

    cat > "$V2_XRAY_SERVICE_FILE" <<EOF
[Unit]
Description=visibleTech Xray (VMess/VLESS/Trojan/Shadowsocks)
After=network.target

[Service]
Type=simple
User=root
ExecStart=$V2_XRAY_BIN run -config $V2_DIR/config.json
Restart=always
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF

    cat > "$V2_NGINX_SERVICE_FILE" <<EOF
[Unit]
Description=visibleTech V2Ray nginx front (WS/gRPC, TLS)
After=network.target ff-xray.service

[Service]
Type=simple
User=root
ExecStartPre=$nginx_bin -t -c $V2_DIR/nginx.conf
ExecStart=$nginx_bin -c $V2_DIR/nginx.conf -g 'daemon off;'
ExecReload=/bin/kill -HUP \$MAINPID
Restart=always
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF

    cat > "$V2_LIMITER_SERVICE_FILE" <<EOF
[Unit]
Description=visibleTech V2Ray bandwidth limiter and live counter
After=ff-xray.service

[Service]
Type=simple
User=root
Environment=FFV2_DIR=$V2_DIR
ExecStart=$py $V2_MANAGER daemon
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF

    if [ -d /etc/logrotate.d ]; then
        cat > /etc/logrotate.d/visibleTech-xray <<EOF
/var/log/xray/*.log {
    daily
    maxsize 20M
    rotate 3
    missingok
    notifempty
    copytruncate
    compress
}
EOF
    fi
    systemctl daemon-reload
}

install_v2ray() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🛰️ Install V2Ray (Xray): VMess / VLESS / Trojan / Shadowsocks ---${C_RESET}"

    if v2ray_installed; then
        v2ray_manager_menu
        return
    fi

    echo -e "\n${C_DIM}WS + gRPC on one TLS port and one non-TLS port, bandwidth limits per account.${C_RESET}"
    local def_domain v2_domain tls_port http_port
    def_domain=$(detect_preferred_host)
    read -p "👉 Enter your domain (its A record must point to this server) [$def_domain]: " v2_domain
    v2_domain=${v2_domain:-$def_domain}
    if [[ -z "$v2_domain" || ! "$v2_domain" =~ ^[A-Za-z0-9.-]+$ ]]; then
        echo -e "\n${C_RED}❌ Invalid domain.${C_RESET}"; return
    fi
    if mux_enabled; then
        mux_load_conf
        tls_port=${MUX_TLS_PORTS%% *}; http_port=${MUX_PLAIN_PORTS%% *}
        echo -e "${C_GREEN}🔀 The port multiplexer is active: V2Ray will share TLS port $tls_port and plain port $http_port.${C_RESET}"
    else
        read -p "👉 TLS port [443]: " tls_port
        tls_port=${tls_port:-443}
        read -p "👉 Non-TLS port [80]: " http_port
        http_port=${http_port:-80}
        if ! _valid_port "$tls_port" || ! _valid_port "$http_port" || [[ "$tls_port" == "$http_port" ]]; then
            echo -e "\n${C_RED}❌ Ports must be two different numbers between 1 and 65535.${C_RESET}"; return
        fi
        echo -e "${C_DIM}ℹ️ If the WebSocket proxy or Stunnel already use these ports, pick other ports here or stop them first (or enable the Port Multiplexer to share 80/443).${C_RESET}"
    fi

    local nginx_pre=false
    if systemctl is-active --quiet nginx || systemctl is-enabled --quiet nginx 2>/dev/null; then
        nginx_pre=true
    fi

    echo -e "\n${C_BLUE}📦 Installing nginx, python3, curl and openssl...${C_RESET}"
    ff_pkg_install nginx python3 curl openssl || {
        echo -e "${C_RED}❌ Failed to install the required packages.${C_RESET}"; return
    }
    if ! command -v nginx &>/dev/null; then
        echo -e "${C_RED}❌ nginx binary not found after installation.${C_RESET}"; return
    fi
    # we run our own nginx instance; the packaged default one must not hold port 80
    if ! $nginx_pre; then
        systemctl disable --now nginx >/dev/null 2>&1
    fi

    mkdir -p "$DB_DIR" "$SSL_CERT_DIR" "$V2_DIR"
    ST_CERT_MODE=""; ST_CERT_DOMAIN=""; ST_CERT_EMAIL=""
    echo -e "${C_DIM}Tip: use ${v2_domain} as the certificate name.${C_RESET}"
    select_stunnel_certificate || return

    if ! mux_enabled; then
        check_and_free_ports "$tls_port" "$http_port" || return
        check_and_open_firewall_port "$tls_port" tcp
        check_and_open_firewall_port "$http_port" tcp
    fi

    echo -e "\n${C_BLUE}📥 Fetching the Xray core and the manager...${C_RESET}"
    fetch_xray_binary || return
    fetch_v2ray_manager

    echo -e "\n${C_GREEN}📝 Writing configuration and services...${C_RESET}"
    v2 init --domain "$v2_domain" --tls-port "$tls_port" --http-port "$http_port" \
        --cert "$SSL_CERT_CHAIN_FILE" --key "$SSL_CERT_KEY_FILE" \
        --xray-bin "$V2_XRAY_BIN" --nginx-bin "$(command -v nginx)" >/dev/null || {
        echo -e "${C_RED}❌ Could not write the V2Ray settings.${C_RESET}"; return
    }
    echo "NGINX_PREEXISTING=\"$nginx_pre\"" > "$V2_DIR/install.conf"
    if [[ "$ST_CERT_MODE" == "certbot" ]] || [ -d /etc/letsencrypt/renewal-hooks/deploy ]; then
        mkdir -p /etc/letsencrypt/renewal-hooks/deploy
        printf '#!/bin/bash\nsystemctl reload %s 2>/dev/null || systemctl restart %s 2>/dev/null\n' \
            "$V2_NGINX_SERVICE" "$V2_NGINX_SERVICE" > /etc/letsencrypt/renewal-hooks/deploy/visibleTech-v2ray.sh
        chmod 755 /etc/letsencrypt/renewal-hooks/deploy/visibleTech-v2ray.sh
    fi
    write_v2ray_units
    mux_enabled && mux_sync_dropins     # nginx must not grab the shared ports
    systemctl enable "$V2_XRAY_SERVICE" "$V2_NGINX_SERVICE" "$V2_LIMITER_SERVICE" >/dev/null 2>&1
    systemctl restart "$V2_XRAY_SERVICE" "$V2_NGINX_SERVICE" "$V2_LIMITER_SERVICE"
    sleep 3

    local ok=true
    for svc in "$V2_XRAY_SERVICE" "$V2_NGINX_SERVICE" "$V2_LIMITER_SERVICE"; do
        if systemctl is-active --quiet "$svc"; then
            echo -e "  ${C_GREEN}✅ $svc is active${C_RESET}"
        else
            echo -e "  ${C_RED}❌ $svc failed to start${C_RESET}"
            journalctl -u "$svc" -n 8 --no-pager 2>/dev/null | sed 's/^/      /'
            ok=false
        fi
    done
    if mux_enabled; then
        echo -e "${C_BLUE}🔀 Adding the V2Ray routes to the port multiplexer...${C_RESET}"
        if mux_apply; then echo -e "  ${C_GREEN}✅ multiplexer updated${C_RESET}"; else echo -e "  ${C_RED}❌ multiplexer update failed${C_RESET}"; ok=false; fi
    fi
    if $ok; then
        echo -e "\n${C_GREEN}✅ SUCCESS: V2Ray (Xray) is installed.${C_RESET}"
        echo -e "   • Domain:       ${C_YELLOW}$v2_domain${C_RESET}"
        echo -e "   • TLS port:     ${C_YELLOW}$tls_port${C_RESET}   (WS + gRPC)"
        echo -e "   • Non-TLS port: ${C_YELLOW}$http_port${C_RESET}   (WS)"
        echo -e "   • Create accounts in: ${C_CYAN}Main Menu > V2Ray (Xray) Manager${C_RESET}"
        if [[ "$ST_CERT_MODE" == "self-signed" ]]; then
            echo -e "   ${C_YELLOW}⚠️ Self-signed certificate: clients must enable 'allow insecure'.${C_RESET}"
        fi
    fi
}

update_v2ray() {
    echo -e "\n${C_BLUE}♻️ Updating the Xray core and the manager (accounts are kept)...${C_RESET}"
    systemctl stop "$V2_XRAY_SERVICE" "$V2_LIMITER_SERVICE" >/dev/null 2>&1
    fetch_xray_binary || { systemctl start "$V2_XRAY_SERVICE" "$V2_LIMITER_SERVICE" >/dev/null 2>&1; return; }
    fetch_v2ray_manager
    write_v2ray_units
    v2 render --restart >/dev/null
    mux_enabled && mux_apply >/dev/null 2>&1
    systemctl restart "$V2_XRAY_SERVICE" "$V2_NGINX_SERVICE" "$V2_LIMITER_SERVICE"
    sleep 2
    if systemctl is-active --quiet "$V2_XRAY_SERVICE"; then
        echo -e "${C_GREEN}✅ Updated and running.${C_RESET}"
    else
        echo -e "${C_RED}❌ Xray did not start after the update.${C_RESET}"
        journalctl -u "$V2_XRAY_SERVICE" -n 10 --no-pager
    fi
}

uninstall_v2ray() {
    echo -e "\n${C_BOLD}${C_PURPLE}--- 🗑️ Uninstalling V2Ray (Xray) ---${C_RESET}"
    if ! v2ray_installed && [ ! -d "$V2_DIR" ] && [ ! -d "$V2_LIB_DIR" ]; then
        echo -e "${C_YELLOW}ℹ️ V2Ray is not installed, skipping.${C_RESET}"
        return
    fi
    local confirm="y" purge_nginx="n" NGINX_PREEXISTING="true"
    if [[ "$UNINSTALL_MODE" != "silent" ]]; then
        read -p "👉 This deletes ALL V2Ray accounts and their bandwidth counters. Continue? (y/n): " confirm
        if [[ "$confirm" != "y" && "$confirm" != "Y" ]]; then
            echo -e "\n${C_YELLOW}❌ Uninstallation cancelled.${C_RESET}"; return
        fi
    fi
    [ -f "$V2_DIR/install.conf" ] && source "$V2_DIR/install.conf"
    echo -e "${C_BLUE}🛑 Stopping services...${C_RESET}"
    systemctl stop "$V2_LIMITER_SERVICE" "$V2_NGINX_SERVICE" "$V2_XRAY_SERVICE" >/dev/null 2>&1
    systemctl disable "$V2_LIMITER_SERVICE" "$V2_NGINX_SERVICE" "$V2_XRAY_SERVICE" >/dev/null 2>&1
    rm -f "$V2_XRAY_SERVICE_FILE" "$V2_NGINX_SERVICE_FILE" "$V2_LIMITER_SERVICE_FILE" \
          /etc/logrotate.d/visibleTech-xray /etc/letsencrypt/renewal-hooks/deploy/visibleTech-v2ray.sh
    rm -rf "$V2_LIB_DIR" "$V2_DIR" /var/log/xray "/etc/systemd/system/${V2_NGINX_SERVICE}.service.d"
    systemctl daemon-reload
    mux_enabled && mux_apply >/dev/null 2>&1     # drop the V2Ray routes from the port multiplexer
    if [[ "$NGINX_PREEXISTING" != "true" ]]; then
        if [[ "$UNINSTALL_MODE" == "silent" ]]; then
            purge_nginx="y"
        else
            read -p "👉 Also remove the nginx package (installed for V2Ray)? (y/n): " purge_nginx
        fi
        if [[ "$purge_nginx" == "y" || "$purge_nginx" == "Y" ]]; then
            ff_pkg_purge nginx nginx-common >/dev/null 2>&1
            ff_pkg_autoremove
            echo -e "${C_GREEN}🗑️ nginx package removed.${C_RESET}"
        fi
    fi
    echo -e "${C_GREEN}✅ V2Ray (Xray) has been uninstalled.${C_RESET}"
}

# ---------------------------------------------------------------- account helpers
V2_SELECTED=""

_v2_pick_user() {   # $1 = proto (or empty for all)   $2 = title
    V2_SELECTED=""
    local proto="$1" title="$2"
    local -a rows=()
    if [[ -n "$proto" ]]; then
        mapfile -t rows < <(v2 names --proto "$proto")
    else
        mapfile -t rows < <(v2 names)
    fi
    if (( ${#rows[@]} == 0 )); then
        echo -e "\n${C_YELLOW}ℹ️ No accounts found.${C_RESET}"
        V2_SELECTED="NO_USERS"
        return
    fi
    echo -e "\n${C_BOLD}${C_PURPLE}${title}${C_RESET}\n"
    local i=1 line n p s e rest
    for line in "${rows[@]}"; do
        IFS='|' read -r n p s e rest <<< "$line"
        printf "  ${C_CHOICE}[%2d]${C_RESET} %-14s %-6s %-9s %s\n" "$i" "$n" "$p" "$s" "$rest"
        i=$((i + 1))
    done
    echo -e "\n  ${C_WARN}[ 0]${C_RESET} Cancel\n"
    local pick
    read -p "👉 Select account number: " pick
    if ! [[ "$pick" =~ ^[0-9]+$ ]] || (( pick < 1 || pick > ${#rows[@]} )); then
        return
    fi
    IFS='|' read -r V2_SELECTED _ <<< "${rows[$((pick - 1))]}"
}

_v2_num() {   # validates a non-negative number (max 4 decimals)
    [[ "$1" =~ $BW_INPUT_RE ]]
}

_v2_int() {   # validates a non-negative whole number (device limit)
    [[ "$1" =~ ^[0-9]{1,4}$ ]] && (( 10#$1 <= 1000 ))
}

v2_create_account() {
    local proto="$1" label="$2" name days total daily conn cid
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- ✨ Create XRAY $label WS Account ---${C_RESET}"
    read -p "👤 Username (or '0' to cancel): " name
    if [[ "$name" == "0" ]]; then echo -e "\n${C_YELLOW}❌ Cancelled.${C_RESET}"; return; fi
    if ! [[ "$name" =~ ^[A-Za-z0-9_-]{2,24}$ ]]; then
        echo -e "\n${C_RED}❌ Username must be 2-24 characters: letters, digits, _ or -${C_RESET}"; return
    fi
    if v2 exists "$name"; then
        echo -e "\n${C_RED}❌ Account '$name' already exists.${C_RESET}"; return
    fi
    read -p "🗓️ Account duration in days [30]: " days
    days=${days:-30}
    if ! [[ "$days" =~ ^[0-9]+$ ]] || (( days < 1 )); then echo -e "\n${C_RED}❌ Invalid number of days.${C_RESET}"; return; fi
    read -p "📦 Total bandwidth limit in GB (0 = unlimited) [0]: " total
    total=${total:-0}
    if ! _v2_num "$total"; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    read -p "📦 DAILY bandwidth limit in GB (0 = unlimited) [0]: " daily
    daily=${daily:-0}
    if ! _v2_num "$daily"; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    read -p "📱 Device limit - max devices connected at once (0 = unlimited) [1]: " conn
    conn=${conn:-1}
    if ! _v2_int "$conn"; then echo -e "\n${C_RED}❌ Invalid device limit (0-1000).${C_RESET}"; return; fi
    read -p "🆔 Custom ID (e.g. visible, 3-30 chars) - empty = random UUID: " cid
    if [[ -n "$cid" ]] && ! [[ "$cid" =~ ^[A-Za-z0-9._-]{3,30}$ ]]; then
        echo -e "\n${C_RED}❌ ID must be 3-30 characters: letters, digits, dot, _ or -${C_RESET}"; return
    fi
    local wpath base
    base=$(python3 -c 'import sys,importlib.util as u; s=u.spec_from_file_location("m",sys.argv[1]); m=u.module_from_spec(s); s.loader.exec_module(m); print(m.PROTOS[sys.argv[2]]["path"])' "$V2_MANAGER" "$proto" 2>/dev/null)
    read -p "🛣️ WebSocket path (e.g. /visible) - empty = default ${base:-/$proto}: " wpath
    ask_expiry_type
    v2 add --proto "$proto" --name "$name" --days "$days" --total "$total" --daily "$daily" --conn "$conn" ${cid:+--id="$cid"} ${wpath:+--path="$wpath"} >/dev/null || return
    if [[ "$EXP_MODE" == "day" ]]; then v2 setexpiry "$name" --days "$days" --mode day >/dev/null || return; fi
    clear; show_banner
    echo -e "${C_GREEN}✅ Account '$name' created!${C_RESET}"
    v2 show "$name"
    echo -e "\n${C_DIM}Bandwidth is counted live and the account is switched off automatically when the limit or expiry is reached.${C_RESET}"
    if (( 10#$conn > 0 )); then
        echo -e "${C_DIM}Device limit: $conn - extra devices (different IPs) are refused while the oldest ones stay connected.${C_RESET}"
    fi
}

v2_trial_account() {
    local proto="$1" label="$2" choice hours name total conn cid
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- ⏱️ Trial XRAY $label WS ---${C_RESET}"
    echo -e "\n${C_CYAN}Select trial duration:${C_RESET}\n"
    printf "  ${C_GREEN}[ 1]${C_RESET} ⏱️  1 Hour\n  ${C_GREEN}[ 2]${C_RESET} ⏱️  3 Hours\n  ${C_GREEN}[ 3]${C_RESET} ⏱️  6 Hours\n"
    printf "  ${C_GREEN}[ 4]${C_RESET} ⏱️  12 Hours\n  ${C_GREEN}[ 5]${C_RESET} 📅  1 Day\n  ${C_GREEN}[ 6]${C_RESET} ⚙️  Custom (hours)\n"
    echo -e "\n  ${C_RED}[ 0]${C_RESET} ↩️ Cancel\n"
    read -p "👉 Select duration: " choice
    case $choice in
        1) hours=1 ;; 2) hours=3 ;; 3) hours=6 ;; 4) hours=12 ;; 5) hours=24 ;;
        6) read -p "👉 Enter hours: " hours
           if ! [[ "$hours" =~ ^[0-9]+$ ]] || (( hours < 1 )); then echo -e "\n${C_RED}❌ Invalid hours.${C_RESET}"; return; fi ;;
        *) echo -e "\n${C_YELLOW}❌ Cancelled.${C_RESET}"; return ;;
    esac
    local default_name="trial_$(tr -dc 'a-z0-9' < /dev/urandom | head -c 5)"
    read -p "👤 Username [$default_name]: " name
    name=${name:-$default_name}
    if ! [[ "$name" =~ ^[A-Za-z0-9_-]{2,24}$ ]]; then echo -e "\n${C_RED}❌ Invalid username.${C_RESET}"; return; fi
    if v2 exists "$name"; then echo -e "\n${C_RED}❌ Account '$name' already exists.${C_RESET}"; return; fi
    read -p "📦 Bandwidth limit in GB (0 = unlimited) [1]: " total
    total=${total:-1}
    if ! _v2_num "$total"; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    read -p "📱 Device limit (0 = unlimited) [1]: " conn
    conn=${conn:-1}
    if ! _v2_int "$conn"; then echo -e "\n${C_RED}❌ Invalid device limit (0-1000).${C_RESET}"; return; fi
    read -p "🆔 Custom ID (e.g. visible, 3-30 chars) - empty = random UUID: " cid
    if [[ -n "$cid" ]] && ! [[ "$cid" =~ ^[A-Za-z0-9._-]{3,30}$ ]]; then
        echo -e "\n${C_RED}❌ ID must be 3-30 characters: letters, digits, dot, _ or -${C_RESET}"; return
    fi
    v2 add --proto "$proto" --name "$name" --hours "$hours" --total "$total" --daily 0 --conn "$conn" --trial ${cid:+--id="$cid"} >/dev/null || return
    clear; show_banner
    echo -e "${C_GREEN}✅ Trial account '$name' created for $hours hour(s).${C_RESET}"
    v2 show "$name"
    echo -e "\n${C_DIM}Trial accounts are deleted automatically when they expire.${C_RESET}"
}

v2_renew_account() {
    local proto="$1" label="$2" days reset_ans mode
    clear; show_banner
    _v2_pick_user "$proto" "--- 🔄 Set expiry (days from today) XRAY $label WS ---"
    [[ -z "$V2_SELECTED" || "$V2_SELECTED" == "NO_USERS" ]] && return
    echo -e "\n  ${C_CYAN}[1]${C_RESET} Set expiry to N days from TODAY"
    echo -e "  ${C_CYAN}[2]${C_RESET} Add N days to the current expiry"
    read -p "Choose [1]: " mode; mode=${mode:-1}
    [[ "$mode" == "1" || "$mode" == "2" ]] || { echo -e "\n${C_RED}Invalid choice.${C_RESET}"; return; }
    if [[ "$mode" == "1" ]]; then
        read -p "Number of days from today (expiry = today + days) [30]: " days
    else
        read -p "Days to add [30]: " days
    fi
    days=${days:-30}
    if ! [[ "$days" =~ ^[0-9]+$ ]] || (( days < 1 )); then echo -e "\n${C_RED}Invalid number of days.${C_RESET}"; return; fi
    read -p "Reset the bandwidth counters to zero? (y/n) [n]: " reset_ans
    if [[ "$mode" == "1" ]]; then
        ask_expiry_type
        v2 setexpiry "$V2_SELECTED" --days "$days" --mode "$EXP_MODE" >/dev/null || return
        [[ "$reset_ans" == "y" || "$reset_ans" == "Y" ]] && { v2 limit "$V2_SELECTED" --reset >/dev/null || return; }
        echo -e "\n${C_GREEN}'$V2_SELECTED' expiry updated (see "Expires" below).${C_RESET}"
    else
        if [[ "$reset_ans" == "y" || "$reset_ans" == "Y" ]]; then
            v2 renew "$V2_SELECTED" --days "$days" --reset >/dev/null || return
        else
            v2 renew "$V2_SELECTED" --days "$days" >/dev/null || return
        fi
        echo -e "\n${C_GREEN}'$V2_SELECTED' extended by $days day(s).${C_RESET}"
    fi
    v2 usage "$V2_SELECTED"
}

v2_delete_account() {
    local proto="$1" label="$2" confirm
    clear; show_banner
    _v2_pick_user "$proto" "--- 🗑️ Delete XRAY $label WS ---"
    [[ -z "$V2_SELECTED" || "$V2_SELECTED" == "NO_USERS" ]] && return
    read -p "👉 Delete '$V2_SELECTED'? (y/n): " confirm
    if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
        if v2 del "$V2_SELECTED" >/dev/null; then
            if ! { [[ -f "$DB_FILE" ]] && grep -q "^${V2_SELECTED}:" "$DB_FILE" 2>/dev/null; }; then
                rm -f "$ADMIN_MSG_DIR/${V2_SELECTED}.txt" 2>/dev/null
            fi
            echo -e "\n${C_GREEN}✅ '$V2_SELECTED' deleted.${C_RESET}"
        fi
    else
        echo -e "\n${C_YELLOW}❌ Cancelled.${C_RESET}"
    fi
}

v2_lock_toggle() {
    local proto="$1" label="$2" st
    clear; show_banner
    _v2_pick_user "$proto" "--- 🔒 Lock / Unlock XRAY $label WS ---"
    [[ -z "$V2_SELECTED" || "$V2_SELECTED" == "NO_USERS" ]] && return
    st=$(v2 names --proto "$proto" | awk -F'|' -v u="$V2_SELECTED" '$1==u{print $3}')
    if [[ "$st" == "locked" ]]; then
        v2 unlock "$V2_SELECTED" >/dev/null && echo -e "\n${C_GREEN}🔓 '$V2_SELECTED' unlocked.${C_RESET}"
    else
        v2 lock "$V2_SELECTED" >/dev/null && echo -e "\n${C_YELLOW}🔒 '$V2_SELECTED' locked.${C_RESET}"
    fi
}

v2_edit_limits() {
    local proto="$1" label="$2" total daily conn reset_ans
    clear; show_banner
    _v2_pick_user "$proto" "--- ✏️ Edit bandwidth / device limit: XRAY $label WS ---"
    [[ -z "$V2_SELECTED" || "$V2_SELECTED" == "NO_USERS" ]] && return
    echo
    v2 usage "$V2_SELECTED"
    echo
    read -p "📦 New TOTAL limit in GB (0 = unlimited, Enter = keep): " total
    read -p "📦 New DAILY limit in GB (0 = unlimited, Enter = keep): " daily
    read -p "📱 New DEVICE limit (0 = unlimited, Enter = keep): " conn
    local -a args=()
    if [[ -n "$total" ]]; then _v2_num "$total" || { echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; }; args+=(--total "$total"); fi
    if [[ -n "$daily" ]]; then _v2_num "$daily" || { echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; }; args+=(--daily "$daily"); fi
    if [[ -n "$conn" ]]; then _v2_int "$conn" || { echo -e "\n${C_RED}❌ Invalid device limit (0-1000).${C_RESET}"; return; }; args+=(--conn "$conn"); fi
    read -p "♻️ Reset the used-data counters to zero? (y/n) [n]: " reset_ans
    [[ "$reset_ans" == "y" || "$reset_ans" == "Y" ]] && args+=(--reset)
    if (( ${#args[@]} == 0 )); then echo -e "\n${C_YELLOW}ℹ️ Nothing changed.${C_RESET}"; return; fi
    v2 limit "$V2_SELECTED" "${args[@]}" >/dev/null && echo -e "\n${C_GREEN}✅ Limits updated.${C_RESET}"
}

v2_rename_account() {
    local proto="$1" label="$2" newname
    clear; show_banner
    _v2_pick_user "$proto" "--- ✏️ Rename XRAY $label WS account ---"
    [[ -z "$V2_SELECTED" || "$V2_SELECTED" == "NO_USERS" ]] && return
    echo -e "\n${C_DIM}The ID / link stays the same, so the customer's config keeps working.${C_RESET}"
    read -p "👤 New name for '$V2_SELECTED' (2-24 letters, digits, _ or -): " newname
    [[ -z "$newname" ]] && { echo -e "\n${C_YELLOW}ℹ️ Nothing changed.${C_RESET}"; return; }
    if v2 rename "$V2_SELECTED" "$newname"; then
        if [[ -f "$ADMIN_MSG_DIR/${V2_SELECTED}.txt" && ! -e "$ADMIN_MSG_DIR/${newname}.txt" ]]; then
            mv -f "$ADMIN_MSG_DIR/${V2_SELECTED}.txt" "$ADMIN_MSG_DIR/${newname}.txt" 2>/dev/null
        fi
        echo -e "\n${C_GREEN}✅ '$V2_SELECTED' is now '$newname'.${C_RESET}"
    fi
}

v2_ss_direct_settings() {
    local cur port host
    clear; show_banner
    echo -e "${C_TITLE}--- ⚡ Shadowsocks DIRECT port (TCP + UDP, fastest) ---${C_RESET}"
    echo -e "${C_DIM}Plain Shadowsocks on its own port. Use this one: WebSocket / gRPC cannot carry UDP (DNS), so those links may show 'connected but no internet'.${C_RESET}"
    cur=$(v2 ssopts 2>/dev/null)
    echo -e "\nCurrent: ${C_YELLOW}${cur:-unknown}${C_RESET}"
    read -p "🔌 New port (empty = keep): " port
    read -p "🌐 Host clients use (real server domain/IP, NOT a CDN-proxied name; empty = keep): " host
    [[ -z "$port" && -z "$host" ]] && { echo -e "\n${C_YELLOW}ℹ️ Nothing changed.${C_RESET}"; return; }
    if v2 ssopts ${port:+--port "$port"} ${host:+--host "$host"}; then
        echo -e "\n${C_GREEN}✅ Saved. Open the port TCP + UDP in your VPS provider firewall if it has one. Customers need the new link.${C_RESET}"
    fi
}

v2_transport_settings() {
    local cur xh rport rdest lid out
    clear; show_banner
    echo -e "${C_TITLE}--- 🚀 XHTTP / 🛡️ REALITY ---${C_RESET}"
    echo -e "${C_DIM}XHTTP: same port 443 as WS / gRPC (VMess, VLESS, Trojan), own path /<proto>-xhttp.${C_RESET}"
    echo -e "${C_DIM}REALITY (VLESS): its OWN public TCP port, no certificate, no nginx / HAProxy hop. Other protocols are not touched.${C_RESET}"
    cur=$(v2 transports 2>/dev/null)
    echo -e "\nCurrent: ${C_YELLOW}${cur:-unknown}${C_RESET}"
    read -p "🚀 XHTTP on/off (empty = keep): " xh
    read -p "🛡️ REALITY port (0 = off, empty = keep, e.g. 8443): " rport
    read -p "🆔 Link ID: uuid = real UUID, works in every app | raw = your custom id as typed, Xray-core apps only (empty = keep): " lid
    rdest=""
    if [[ -n "$rport" && "$rport" != "0" ]]; then
        read -p "🎭 REALITY camouflage site (real HTTPS site, empty = keep, e.g. www.microsoft.com): " rdest
    fi
    [[ -z "$xh" && -z "$rport" && -z "$rdest" && -z "$lid" ]] && { echo -e "\n${C_YELLOW}ℹ️ Nothing changed.${C_RESET}"; return; }
    if out=$(v2 transports ${xh:+--xhttp "$xh"} ${rport:+--reality-port "$rport"} ${rdest:+--reality-dest "$rdest"} ${lid:+--link-id "$lid"}); then
        [[ -n "$xh" ]] && mux_enabled && mux_apply >/dev/null 2>&1
        echo -e "\n${C_GREEN}✅ Saved: ${out}${C_RESET}"
        echo -e "${C_DIM}Open the REALITY port (TCP) in your VPS provider firewall if it has one. Customers need the new links (Show account).${C_RESET}"
    fi
}

v2_set_path() {
    local proto="$1" label="$2" wpath
    clear; show_banner
    _v2_pick_user "$proto" "--- 🛣️ Change WebSocket path of an XRAY $label WS account ---"
    [[ -z "$V2_SELECTED" || "$V2_SELECTED" == "NO_USERS" ]] && return
    echo -e "\n${C_DIM}The customer must import the new link / config afterwards. Empty = back to the default path.${C_RESET}"
    read -p "🛣️ New path for '$V2_SELECTED' (e.g. /visible): " wpath
    if v2 setpath "$V2_SELECTED" -- "$wpath"; then
        echo -e "\n${C_GREEN}✅ Path updated.${C_RESET}"
        v2 show "$V2_SELECTED"
    fi
}

v2_show_account() {
    local proto="$1" label="$2"
    clear; show_banner
    _v2_pick_user "$proto" "--- 📋 Show XRAY $label WS Account ---"
    [[ -z "$V2_SELECTED" || "$V2_SELECTED" == "NO_USERS" ]] && return
    v2 show "$V2_SELECTED"
}

v2_bandwidth_details() {
    local proto="$1" label="$2"
    clear; show_banner
    _v2_pick_user "$proto" "--- 📊 Bandwidth: XRAY $label WS ---"
    [[ -z "$V2_SELECTED" || "$V2_SELECTED" == "NO_USERS" ]] && return
    v2 usage "$V2_SELECTED"
}

v2ray_proto_menu() {
    local proto="$1" label="$2"
    while true; do
        clear; show_banner
        echo -e "${C_CYAN}┌────────────────────────────────────────────────┐${C_RESET}"
        echo -e "\n    ${C_BOLD}XRAY ${label^^} WS BY visibleTech${C_RESET}\n"
        echo -e "    ${C_CHOICE}[01]${C_RESET} Create XRAY $label WS"
        echo -e "    ${C_CHOICE}[02]${C_RESET} Trial XRAY $label WS"
        echo -e "    ${C_CHOICE}[03]${C_RESET} Set expiry (days from today) XRAY $label WS"
        echo -e "    ${C_CHOICE}[04]${C_RESET} Delete XRAY $label WS"
        echo -e "    ${C_CHOICE}[05]${C_RESET} Check User Login XRAY $label WS"
        echo -e "    ${C_CHOICE}[06]${C_RESET} List accounts + live bandwidth"
        echo -e "    ${C_CHOICE}[07]${C_RESET} Show account / links"
        echo -e "    ${C_CHOICE}[08]${C_RESET} Lock / Unlock account"
        echo -e "    ${C_CHOICE}[09]${C_RESET} Edit bandwidth / device limit"
        echo -e "    ${C_CHOICE}[10]${C_RESET} Bandwidth details (progress bar)"
        echo -e "    ${C_CHOICE}[11]${C_RESET} Rename account"
        echo -e "    ${C_CHOICE}[12]${C_RESET} Change WebSocket path"
        echo -e "\n${C_CYAN}└────────────────────────────────────────────────┘${C_RESET}\n"
        echo -e "    ${C_WARN}[00]${C_RESET} Main Menu\n"
        local opt
        if ! read -r -p "$(echo -e ${C_PROMPT}"Select menu : "${C_RESET})" opt; then echo; return; fi
        case $opt in
            1|01) v2_create_account "$proto" "$label"; press_enter ;;
            2|02) v2_trial_account "$proto" "$label"; press_enter ;;
            3|03) v2_renew_account "$proto" "$label"; press_enter ;;
            4|04) v2_delete_account "$proto" "$label"; press_enter ;;
            5|05) echo; v2 online --proto "$proto"; press_enter ;;
            6|06) echo; v2 list --proto "$proto"; press_enter ;;
            7|07) v2_show_account "$proto" "$label"; press_enter ;;
            8|08) v2_lock_toggle "$proto" "$label"; press_enter ;;
            9|09) v2_edit_limits "$proto" "$label"; press_enter ;;
            10) v2_bandwidth_details "$proto" "$label"; press_enter ;;
            11) v2_rename_account "$proto" "$label"; press_enter ;;
            12) v2_set_path "$proto" "$label"; press_enter ;;
            0|00) return ;;
            *) invalid_option ;;
        esac
    done
}

v2ray_settings_menu() {
    while true; do
        clear; show_banner
        echo -e "${C_BOLD}${C_PURPLE}--- ⚙️ V2Ray Settings ---${C_RESET}"
        echo -e "\n  ${C_CYAN}Domain:${C_RESET}       ${C_YELLOW}$(v2 get domain)${C_RESET}"
        echo -e "  ${C_CYAN}TLS port:${C_RESET}     ${C_YELLOW}$(v2 get tls_port)${C_RESET}"
        echo -e "  ${C_CYAN}Non-TLS port:${C_RESET} ${C_YELLOW}$(v2 get http_port)${C_RESET}"
        echo -e "  ${C_CYAN}Certificate:${C_RESET}  ${C_YELLOW}$(v2 get cert)${C_RESET}"
        echo -e "  ${C_CYAN}Xray core:${C_RESET}    ${C_YELLOW}$("$V2_XRAY_BIN" version 2>/dev/null | head -n 1)${C_RESET}"
        echo -e "  ${C_CYAN}Fake website:${C_RESET} ${C_YELLOW}$(v2 get fake_site | sed 's/^$/(off)/')${C_RESET}"
        echo -e "  ${C_CYAN}Config address:${C_RESET} ${C_YELLOW}$(v2 get cfg_address | sed 's/^$/(domain)/')${C_RESET}   ${C_CYAN}SNI:${C_RESET} ${C_YELLOW}$(v2 get cfg_sni | sed 's/^$/(same as address)/')${C_RESET}   ${C_CYAN}Host:${C_RESET} ${C_YELLOW}$(v2 get cfg_host | sed 's/^$/(domain)/')${C_RESET}"
        echo -e "\n${C_BOLD}Select an action:${C_RESET}\n"
        printf "  ${C_CHOICE}[ 1]${C_RESET} %s\n" "🌐 Change domain"
        printf "  ${C_CHOICE}[ 2]${C_RESET} %s\n" "🔌 Change ports"
        printf "  ${C_CHOICE}[ 3]${C_RESET} %s\n" "🔐 Replace / renew certificate"
        printf "  ${C_CHOICE}[ 4]${C_RESET} %s\n" "🎯 Client config options (bug host / SNI / Host)"
        printf "  ${C_CHOICE}[ 5]${C_RESET} %s\n" "♻️ Reset client config options"
        printf "  ${C_CHOICE}[ 6]${C_RESET} %s\n" "🌐 Fake website (decoy page for your domain)"
        echo -e "\n  ${C_WARN}[ 0]${C_RESET} ↩️ Return\n"
        local opt
        if ! read -r -p "$(echo -e ${C_PROMPT}"👉 Select an option: "${C_RESET})" opt; then echo; return; fi
        case $opt in
            1)
                local nd
                read -p "👉 New domain: " nd
                if [[ -n "$nd" && "$nd" =~ ^[A-Za-z0-9.-]+$ ]]; then
                    v2 init --domain "$nd" >/dev/null && echo -e "\n${C_GREEN}✅ Domain changed. Existing links must be re-shared (use 'Show account').${C_RESET}"
                else
                    echo -e "\n${C_RED}❌ Invalid domain.${C_RESET}"
                fi
                press_enter ;;
            2)
                local nt nh
                read -p "👉 New TLS port [$(v2 get tls_port)]: " nt;  nt=${nt:-$(v2 get tls_port)}
                read -p "👉 New non-TLS port [$(v2 get http_port)]: " nh; nh=${nh:-$(v2 get http_port)}
                if ! _valid_port "$nt" || ! _valid_port "$nh" || [[ "$nt" == "$nh" ]]; then
                    echo -e "\n${C_RED}❌ Invalid ports.${C_RESET}"
                else
                    systemctl stop "$V2_NGINX_SERVICE" >/dev/null 2>&1
                    if check_and_free_ports "$nt" "$nh" && check_and_open_firewall_port "$nt" tcp && check_and_open_firewall_port "$nh" tcp; then
                        v2 init --tls-port "$nt" --http-port "$nh" >/dev/null
                        systemctl restart "$V2_NGINX_SERVICE"
                        echo -e "\n${C_GREEN}✅ Ports changed. Existing links must be re-shared.${C_RESET}"
                    else
                        systemctl start "$V2_NGINX_SERVICE" >/dev/null 2>&1
                    fi
                fi
                press_enter ;;
            3)
                systemctl stop "$V2_NGINX_SERVICE" >/dev/null 2>&1
                ST_CERT_MODE=""; ST_CERT_DOMAIN=""; ST_CERT_EMAIL=""
                if select_stunnel_certificate; then
                    echo -e "${C_GREEN}✅ Certificate updated.${C_RESET}"
                fi
                systemctl restart "$V2_NGINX_SERVICE"
                press_enter ;;
            4)
                local ca cs ch co_args=()
                echo -e "\n${C_DIM}Used in the links and JSON configs. Enter = keep current, '-' = clear (back to default).${C_RESET}"
                echo -e "${C_DIM}Address = host the app connects to (bug host). SNI = TLS name. Host = WebSocket Host header (your real domain).\n   CloudFront: Address = dxxxx.cloudfront.net, SNI and Host are then set to the same name automatically (leave them empty).${C_RESET}\n"
                read -p "👉 Connect address / bug host [$(v2 get cfg_address)]: " ca
                read -p "👉 SNI [$(v2 get cfg_sni)]: " cs
                read -p "👉 Host header [$(v2 get cfg_host)]: " ch
                [[ -n "$ca" ]] && { [[ "$ca" == "-" ]] && ca=""; co_args+=(--address "$ca"); }
                [[ -n "$cs" ]] && { [[ "$cs" == "-" ]] && cs=""; co_args+=(--sni "$cs"); }
                [[ -n "$ch" ]] && { [[ "$ch" == "-" ]] && ch=""; co_args+=(--host "$ch"); }
                if (( ${#co_args[@]} == 0 )); then
                    echo -e "\n${C_YELLOW}ℹ️ Nothing changed.${C_RESET}"
                elif v2 clientopts "${co_args[@]}" >/dev/null; then
                    echo -e "\n${C_GREEN}✅ Saved. Open 'Show account' to get the new links / JSON configs.${C_RESET}"
                fi
                press_enter ;;
            5)
                v2 clientopts --reset >/dev/null && echo -e "\n${C_GREEN}✅ Client config options reset.${C_RESET}"
                press_enter ;;
            6)
                local fs_cur fs_ch fs_tpl=""
                fs_cur=$(v2 get fake_site)
                echo -e "\n${C_CYAN}Fake website:${C_RESET} ${C_YELLOW}${fs_cur:-not installed}${C_RESET}"
                echo -e "${C_DIM}Shown to anyone who opens your domain in a browser (http and https), so it looks like a normal website.${C_RESET}\n"
                printf "  ${C_CHOICE}[ 1]${C_RESET} %s\n" "🏢 Business - IT services company"
                printf "  ${C_CHOICE}[ 2]${C_RESET} %s\n" "☁️ Cloud hosting company"
                printf "  ${C_CHOICE}[ 3]${C_RESET} %s\n" "📝 Personal tech / travel blog"
                printf "  ${C_DANGER}[ 4]${C_RESET} %s\n" "🗑️ Remove the fake website"
                echo -e "  ${C_WARN}[ 0]${C_RESET} ↩️ Back\n"
                read -p "👉 Select: " fs_ch
                case $fs_ch in
                    1) fs_tpl=business ;; 2) fs_tpl=cloud ;; 3) fs_tpl=blog ;;
                    4) if v2 fakesite --off >/dev/null; then echo -e "\n${C_GREEN}✅ Fake website removed (your domain answers 404 again).${C_RESET}"; fi ;;
                    *) ;;
                esac
                if [[ -n "$fs_tpl" ]]; then
                    if v2 fakesite --template "$fs_tpl" >/dev/null; then
                        echo -e "\n${C_GREEN}✅ Fake website installed ($fs_tpl).${C_RESET}"
                        echo -e "${C_DIM}Open http://$(v2 get domain) in a browser to see it.${C_RESET}"
                    fi
                fi
                press_enter ;;
            0) return ;;
            *) invalid_option ;;
        esac
    done
}

v2ray_manager_menu() {
    while true; do
        clear; show_banner
        local n_vmess=0 n_vless=0 n_trojan=0 n_ss=0
        read -r n_vmess n_vless n_trojan n_ss <<< "$(v2 counts 2>/dev/null | sed 's/[a-z]*=//g')"
        local sx sn sl
        systemctl is-active --quiet "$V2_XRAY_SERVICE"   && sx="${C_STATUS_A}ON${C_RESET}"  || sx="${C_STATUS_I}OFF${C_RESET}"
        systemctl is-active --quiet "$V2_NGINX_SERVICE"  && sn="${C_STATUS_A}ON${C_RESET}"  || sn="${C_STATUS_I}OFF${C_RESET}"
        systemctl is-active --quiet "$V2_LIMITER_SERVICE" && sl="${C_STATUS_A}ON${C_RESET}" || sl="${C_STATUS_I}OFF${C_RESET}"
        echo -e "${C_CYAN}┌────────────────────────────────────────────────┐${C_RESET}"
        echo -e "\n    ${C_BOLD}XRAY / V2RAY MANAGER${C_RESET}\n"
        echo -e "    ${C_CYAN}Core   :${C_RESET} $("$V2_XRAY_BIN" version 2>/dev/null | head -n 1 | cut -c1-40)"
        echo -e "    ${C_CYAN}Domain :${C_RESET} $(v2 get domain)   TLS $(v2 get tls_port) / none-TLS $(v2 get http_port)\n"
        echo -e "${C_CYAN}└────────────────────────────────────────────────┘${C_RESET}"
        echo -e "      VMESS ${C_YELLOW}${n_vmess:-0}${C_RESET}    VLESS ${C_YELLOW}${n_vless:-0}${C_RESET}    TROJAN ${C_YELLOW}${n_trojan:-0}${C_RESET}    SHADOWSOCKS ${C_YELLOW}${n_ss:-0}${C_RESET}"
        echo -e "      XRAY : $sx   NGINX : $sn   LIMITER : $sl"
        echo -e "${C_CYAN}┌────────────────────────────────────────────────┐${C_RESET}\n"
        echo -e "    ${C_CHOICE}[01]${C_RESET} VMESS     ${C_CYAN}[Menu]${C_RESET}     ${C_CHOICE}[06]${C_RESET} LIVE BANDWIDTH"
        echo -e "    ${C_CHOICE}[02]${C_RESET} VLESS     ${C_CYAN}[Menu]${C_RESET}     ${C_CHOICE}[07]${C_RESET} ALL ACCOUNTS"
        echo -e "    ${C_CHOICE}[03]${C_RESET} TROJAN    ${C_CYAN}[Menu]${C_RESET}     ${C_CHOICE}[08]${C_RESET} CHECK LOGIN (ALL)"
        echo -e "    ${C_CHOICE}[04]${C_RESET} SETTING   ${C_CYAN}[Menu]${C_RESET}     ${C_CHOICE}[09]${C_RESET} CLEANUP EXPIRED"
        echo -e "    ${C_CHOICE}[05]${C_RESET} RESTART ALL         ${C_CHOICE}[10]${C_RESET} VIEW LOGS"
        echo -e "    ${C_CHOICE}[11]${C_RESET} UPDATE XRAY CORE    ${C_CHOICE}[12]${C_RESET} UNINSTALL"
        echo -e "    ${C_CHOICE}[13]${C_RESET} SHADOWSOCKS ${C_CYAN}[Menu]${C_RESET}   ${C_CHOICE}[14]${C_RESET} SHADOWSOCKS DIRECT PORT"
        echo -e "    ${C_CHOICE}[15]${C_RESET} HEALTH CHECK / AUTO-REPAIR"
        echo -e "    ${C_CHOICE}[16]${C_RESET} XHTTP / REALITY SETTINGS"
        echo -e "\n${C_CYAN}└────────────────────────────────────────────────┘${C_RESET}\n"
        echo -e "    ${C_WARN}[00]${C_RESET} Return\n"
        local opt
        if ! read -r -p "$(echo -e ${C_PROMPT}"Select menu : "${C_RESET})" opt; then echo; return; fi
        case $opt in
            1|01) v2ray_proto_menu vmess Vmess ;;
            2|02) v2ray_proto_menu vless Vless ;;
            3|03) v2ray_proto_menu trojan Trojan ;;
            4|04) v2ray_settings_menu ;;
            5|05)
                systemctl restart "$V2_XRAY_SERVICE" "$V2_NGINX_SERVICE" "$V2_LIMITER_SERVICE"
                sleep 2
                echo -e "\n${C_GREEN}✅ Services restarted.${C_RESET}"; press_enter ;;
            6|06) v2 monitor ;;
            7|07) echo; v2 list; press_enter ;;
            8|08) echo; v2 online; press_enter ;;
            9|09) echo; v2 cleanup; press_enter ;;
            10) echo; journalctl -u "$V2_XRAY_SERVICE" -u "$V2_NGINX_SERVICE" -u "$V2_LIMITER_SERVICE" -n 30 --no-pager; press_enter ;;
            11) update_v2ray; press_enter ;;
            12) uninstall_v2ray; press_enter; v2ray_installed || return ;;
            13) v2ray_proto_menu shadowsocks Shadowsocks ;;
            14) v2_ss_direct_settings; press_enter ;;
            15) clear; show_banner; echo -e "${C_TITLE}--- 🩺 V2Ray health check ---${C_RESET}\n"; v2 render --restart; v2 doctor; press_enter ;;
            16) v2_transport_settings; press_enter ;;
            0|00) return ;;
            *) invalid_option ;;
        esac
    done
}

v2ray_entry() {
    if v2ray_installed; then
        v2ray_manager_menu
    else
        install_v2ray
        press_enter
    fi
}

# --- ZiVPN Installation Logic ---
install_zivpn() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🚀 Installing ZiVPN (UDP/VPN) ---${C_RESET}"
    
    if [ -f "$ZIVPN_SERVICE_FILE" ]; then
        echo -e "\n${C_YELLOW}ℹ️ ZiVPN is already installed.${C_RESET}"
        return
    fi

    if [ ! -f "$BADVPN_SERVICE_FILE" ]; then
        echo -e "\n${C_YELLOW}⚠️ ZiVPN requires the badvpn (udpgw) backend to provide internet access.${C_RESET}"
        echo -e "${C_GREEN}📦 Automatically installing badvpn backend...${C_RESET}"
        sleep 2
        install_badvpn
        clear; show_banner
        echo -e "${C_BOLD}${C_PURPLE}--- 🚀 Resuming ZiVPN Installation ---${C_RESET}"
    fi

    check_and_free_ports 5667 || return
    check_and_open_firewall_port 5667 udp || return
    check_and_open_firewall_port_range "6000:19999" udp || return

    echo -e "\n${C_GREEN}⚙️ Checking system architecture...${C_RESET}"
    local arch=$(uname -m)
    local zivpn_url=""
    
    if [[ "$arch" == "x86_64" ]]; then
        zivpn_url="https://github.com/zahidbd2/udp-zivpn/releases/download/udp-zivpn_1.4.9/udp-zivpn-linux-amd64"
        echo -e "${C_BLUE}ℹ️ Detected AMD64/x86_64 architecture.${C_RESET}"
    elif [[ "$arch" == "aarch64" ]]; then
        zivpn_url="https://github.com/zahidbd2/udp-zivpn/releases/download/udp-zivpn_1.4.9/udp-zivpn-linux-arm64"
        echo -e "${C_BLUE}ℹ️ Detected ARM64 architecture.${C_RESET}"
    elif [[ "$arch" == "armv7l" || "$arch" == "arm" ]]; then
         zivpn_url="https://github.com/zahidbd2/udp-zivpn/releases/download/udp-zivpn_1.4.9/udp-zivpn-linux-arm"
         echo -e "${C_BLUE}ℹ️ Detected ARM architecture.${C_RESET}"
    else
        echo -e "${C_RED}❌ Unsupported architecture: $arch${C_RESET}"
        return
    fi

    echo -e "\n${C_GREEN}📦 Downloading ZiVPN binary...${C_RESET}"
    if ! wget -q --show-progress -O "$ZIVPN_BIN" "$zivpn_url"; then
        echo -e "${C_RED}❌ Download failed. Check internet connection.${C_RESET}"
        return
    fi
    chmod +x "$ZIVPN_BIN"

    echo -e "\n${C_GREEN}⚙️ Configuring ZIVPN...${C_RESET}"
    mkdir -p "$ZIVPN_DIR"
    
    # Generate Certificates
    echo -e "${C_BLUE}🔐 Generating self-signed certificates...${C_RESET}"
    if ! command -v openssl &>/dev/null; then
        ff_pkg_install openssl >/dev/null 2>&1 || {
            echo -e "${C_RED}❌ Failed to install openssl for ZiVPN certificate generation.${C_RESET}"
            return
        }
    fi
    
    openssl req -new -newkey rsa:4096 -days 365 -nodes -x509 \
        -subj "/C=US/ST=California/L=Los Angeles/O=Example Corp/OU=IT Department/CN=zivpn" \
        -keyout "$ZIVPN_KEY_FILE" -out "$ZIVPN_CERT_FILE" 2>/dev/null

    if [ ! -f "$ZIVPN_CERT_FILE" ]; then
        echo -e "${C_RED}❌ Failed to generate certificates.${C_RESET}"
        return
    fi

    # System Tuning
    echo -e "${C_BLUE}🔧 Tuning system network parameters...${C_RESET}"
    sysctl -w net.core.rmem_max=134217728 >/dev/null
    sysctl -w net.core.wmem_max=134217728 >/dev/null

    # Create Service
    echo -e "${C_BLUE}📝 Creating systemd service file...${C_RESET}"
    cat <<EOF > "$ZIVPN_SERVICE_FILE"
[Unit]
Description=zivpn VPN Server
After=network.target

[Service]
Type=simple
User=root
WorkingDirectory=$ZIVPN_DIR
ExecStart=$ZIVPN_BIN server -c $ZIVPN_CONFIG_FILE
Restart=always
RestartSec=3
Environment=ZIVPN_LOG_LEVEL=info
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW
NoNewPrivileges=true

[Install]
WantedBy=multi-user.target
EOF

    # Configure Passwords
    echo -e "\n${C_YELLOW}🔑 ZiVPN Password Setup${C_RESET}"
    read -p "👉 Enter passwords separated by commas (e.g., user1,user2) [Default: 'zi']: " input_config
    
    if [ -n "$input_config" ]; then
        IFS=',' read -r -a config_array <<< "$input_config"
        # Ensure array format for JSON
        json_passwords=$(printf '"%s",' "${config_array[@]}")
        json_passwords="[${json_passwords%,}]"
    else
        json_passwords='["zi"]'
    fi

    # Create Config File
    cat <<EOF > "$ZIVPN_CONFIG_FILE"
{
  "listen": ":5667",
   "cert": "$ZIVPN_CERT_FILE",
   "key": "$ZIVPN_KEY_FILE",
   "obfs":"zivpn",
   "auth": {
    "mode": "passwords", 
    "config": $json_passwords
  }
}
EOF

    echo -e "\n${C_GREEN}🚀 Starting ZiVPN Service...${C_RESET}"
    systemctl daemon-reload
    systemctl enable zivpn.service
    systemctl start zivpn.service

    # Port Forwarding / Firewall
    echo -e "${C_BLUE}🔥 Configuring Firewall Rules (Redirecting 6000-19999 -> 5667)...${C_RESET}"
    
    # Determine primary interface
    local iface=$(ip -4 route ls | grep default | grep -Po '(?<=dev )(\S+)' | head -1)
    
    if [ -n "$iface" ]; then
        iptables -t nat -C PREROUTING -i "$iface" -p udp --dport 6000:19999 -j DNAT --to-destination :5667 2>/dev/null || \
            iptables -t nat -A PREROUTING -i "$iface" -p udp --dport 6000:19999 -j DNAT --to-destination :5667
        # Note: IPTables rules are not persistent by default without iptables-persistent package
    else
        echo -e "${C_YELLOW}⚠️ Could not detect default interface for IPTables redirection.${C_RESET}"
    fi

    # Cleanup
    rm -f zi.sh zi2.sh 2>/dev/null

    if systemctl is-active --quiet zivpn.service; then
        echo -e "\n${C_GREEN}✅ ZiVPN Installed Successfully!${C_RESET}"
        echo -e "   - UDP Port: 5667 (Direct)"
        echo -e "   - UDP Ports: 6000-19999 (Forwarded)"
    else
        echo -e "\n${C_RED}❌ ZiVPN Service failed to start. Check logs: journalctl -u zivpn.service${C_RESET}"
    fi
}

uninstall_zivpn() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🗑️ Uninstall ZiVPN ---${C_RESET}"
    
    if [ ! -f "$ZIVPN_SERVICE_FILE" ] && [ ! -f "$ZIVPN_BIN" ]; then
        echo -e "\n${C_YELLOW}ℹ️ ZiVPN does not appear to be installed.${C_RESET}"
        return
    fi

    read -p "👉 Are you sure you want to uninstall ZiVPN? (y/n): " confirm
    if [[ "$confirm" != "y" ]]; then echo -e "${C_YELLOW}Cancelled.${C_RESET}"; return; fi

    echo -e "\n${C_BLUE}🛑 Stopping services...${C_RESET}"
    systemctl stop zivpn.service 2>/dev/null
    systemctl disable zivpn.service 2>/dev/null

    local iface
    iface=$(ip -4 route ls | grep default | grep -Po '(?<=dev )(\S+)' | head -1)
    if [ -n "$iface" ]; then
        iptables -t nat -D PREROUTING -i "$iface" -p udp --dport 6000:19999 -j DNAT --to-destination :5667 2>/dev/null || true
    fi
    
    echo -e "${C_BLUE}🗑️ Removing files...${C_RESET}"
    rm -f "$ZIVPN_SERVICE_FILE"
    rm -rf "$ZIVPN_DIR"
    rm -f "$ZIVPN_BIN"
    
    systemctl daemon-reload
    
    # Clean cache (from original uninstall script logic)
    echo -e "${C_BLUE}🧹 Cleaning memory cache...${C_RESET}"
    sync; echo 3 > /proc/sys/vm/drop_caches

    echo -e "\n${C_GREEN}✅ ZiVPN Uninstalled Successfully.${C_RESET}"
}

install_panel_menu() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 💻 Install X-UI / 3X-UI Panel ---${C_RESET}"
    echo -e "\n${C_CYAN}Select which panel to install:${C_RESET}\n"
    printf "  ${C_CHOICE}[ 1]${C_RESET} %-45s %s\n" "🚀 3X-UI Panel (MHSanaei)" "${C_STATUS_A}⭐ Default${C_RESET}"
    printf "  ${C_CHOICE}[ 2]${C_RESET} %-45s %s\n" "📦 X-UI Panel (alireza0)" ""
    echo -e "\n  ${C_RED}[ 0]${C_RESET} ❌ Cancel"
    echo
    read -p "👉 Select panel [1]: " panel_choice
    panel_choice=${panel_choice:-1}
    case $panel_choice in
        1) install_3xui_panel ;;
        2) install_xui_panel ;;
        0) echo -e "\n${C_YELLOW}❌ Installation cancelled.${C_RESET}" ;;
        *) echo -e "\n${C_RED}❌ Invalid option.${C_RESET}" ;;
    esac
}

install_3xui_panel() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🚀 Install 3X-UI Panel ---${C_RESET}"
    echo -e "\nThis will download and run the official installation script for 3X-UI (MHSanaei)."
    echo -e "Choose an installation option:\n"
    printf "  ${C_GREEN}[ 1]${C_RESET} %-40s\n" "Install the latest version of 3X-UI"
    printf "  ${C_GREEN}[ 2]${C_RESET} %-40s\n" "Install a specific version of 3X-UI"
    echo -e "\n  ${C_RED}[ 0]${C_RESET} ❌ Cancel Installation"
    echo
    read -p "👉 Select an option: " choice
    case $choice in
        1)
            echo -e "\n${C_BLUE}⚙️ Installing the latest version...${C_RESET}"
            bash <(curl -Ls https://raw.githubusercontent.com/mhsanaei/3x-ui/master/install.sh)
            ;;
        2)
            read -p "👉 Enter the version to install (e.g., 2.4.5): " version
            if [[ -z "$version" ]]; then
                echo -e "\n${C_RED}❌ Version number cannot be empty.${C_RESET}"
                return
            fi
            echo -e "\n${C_BLUE}⚙️ Installing version ${C_YELLOW}$version...${C_RESET}"
            bash <(curl -Ls "https://raw.githubusercontent.com/mhsanaei/3x-ui/v$version/install.sh") "v$version"
            ;;
        0)
            echo -e "\n${C_YELLOW}❌ Installation cancelled.${C_RESET}"
            ;;
        *)
            echo -e "\n${C_RED}❌ Invalid option.${C_RESET}"
            ;;
    esac
}

install_xui_panel() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 📦 Install X-UI Panel (Legacy) ---${C_RESET}"
    echo -e "\nThis will download and run the installation script for X-UI (alireza0)."
    echo -e "Choose an installation option:\n"
    printf "  ${C_GREEN}[ 1]${C_RESET} %-40s\n" "Install the latest version of X-UI"
    printf "  ${C_GREEN}[ 2]${C_RESET} %-40s\n" "Install a specific version of X-UI"
    echo -e "\n  ${C_RED}[ 0]${C_RESET} ❌ Cancel Installation"
    echo
    read -p "👉 Select an option: " choice
    case $choice in
        1)
            echo -e "\n${C_BLUE}⚙️ Installing the latest version...${C_RESET}"
            bash <(curl -Ls https://raw.githubusercontent.com/alireza0/x-ui/master/install.sh)
            ;;
        2)
            read -p "👉 Enter the version to install (e.g., 1.8.0): " version
            if [[ -z "$version" ]]; then
                echo -e "\n${C_RED}❌ Version number cannot be empty.${C_RESET}"
                return
            fi
            echo -e "\n${C_BLUE}⚙️ Installing version ${C_YELLOW}$version...${C_RESET}"
            VERSION=$version bash <(curl -Ls "https://raw.githubusercontent.com/alireza0/x-ui/$version/install.sh") "$version"
            ;;
        0)
            echo -e "\n${C_YELLOW}❌ Installation cancelled.${C_RESET}"
            ;;
        *)
            echo -e "\n${C_RED}❌ Invalid option.${C_RESET}"
            ;;
    esac
}

uninstall_xui_panel() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🗑️ Uninstall X-UI / 3X-UI Panel ---${C_RESET}"
    if ! command -v x-ui &> /dev/null; then
        echo -e "\n${C_YELLOW}ℹ️ No X-UI/3X-UI panel appears to be installed.${C_RESET}"
        return
    fi
    read -p "👉 Are you sure you want to thoroughly uninstall X-UI/3X-UI? (y/n): " confirm
    if [[ "$confirm" == "y" ]]; then
        echo -e "\n${C_BLUE}⚙️ Running the default uninstaller first...${C_RESET}"
        x-ui uninstall >/dev/null 2>&1
        echo -e "\n${C_BLUE}🧹 Performing a full cleanup to ensure complete removal...${C_RESET}"
        echo " - Stopping and disabling x-ui service..."
        systemctl stop x-ui >/dev/null 2>&1
        systemctl disable x-ui >/dev/null 2>&1
        echo " - Removing x-ui files and directories..."
        rm -f /etc/systemd/system/x-ui.service
        rm -f /usr/local/bin/x-ui
        rm -rf /usr/local/x-ui/
        rm -rf /etc/x-ui/
        echo " - Reloading systemd daemon..."
        systemctl daemon-reload
        echo -e "\n${C_GREEN}✅ X-UI/3X-UI has been thoroughly uninstalled.${C_RESET}"
    else
        echo -e "\n${C_YELLOW}❌ Uninstallation cancelled.${C_RESET}"
    fi
}

refresh_ssh_session_cache() {
    local now db_mtime
    printf -v now '%(%s)T' -1
    db_mtime=$(stat -c %Y "$DB_FILE" 2>/dev/null || echo 0)

    if (( SSH_SESSION_CACHE_TS > 0 && now - SSH_SESSION_CACHE_TS < SSH_SESSION_CACHE_TTL && db_mtime == SSH_SESSION_CACHE_DB_MTIME )); then
        return
    fi

    SSH_SESSION_COUNTS=()
    SSH_SESSION_PIDS=()
    SSH_SESSION_TOTAL=0
    SSH_SESSION_CACHE_DB_MTIME=$db_mtime

    if [[ ! -s "$DB_FILE" ]]; then
        SSH_SESSION_CACHE_TS=$now
        return
    fi

    local -A managed_user_lookup=()
    local -A uid_user_lookup=()
    local -A session_pids=()
    local -A loginuid_pids=()
    local managed_user system_user system_uid ssh_pid ssh_owner candidate_user login_uid

    while IFS=: read -r managed_user _rest; do
        [[ -n "$managed_user" && "$managed_user" != \#* ]] && managed_user_lookup["$managed_user"]=1
    done < "$DB_FILE"

    while IFS=: read -r system_user _ system_uid _rest; do
        [[ -n "$system_user" && "$system_uid" =~ ^[0-9]+$ ]] && uid_user_lookup["$system_uid"]="$system_user"
    done < /etc/passwd

    while read -r ssh_pid ssh_owner; do
        [[ "$ssh_pid" =~ ^[0-9]+$ ]] || continue

        # Method 1: process owner matches a managed user directly
        if [[ -n "$ssh_owner" && "$ssh_owner" != "root" && "$ssh_owner" != "sshd" && -n "${managed_user_lookup[$ssh_owner]+x}" ]]; then
            session_pids["$ssh_owner"]+="$ssh_pid "
        fi
    done < <(ps -C sshd,sshd-session -o pid=,user= 2>/dev/null)

    # Method 2: kernel loginuid with comm/PPid validation (more robust — matches limiter logic)
    local p pid_dir pid_num comm ppid_val session_user
    for p in /proc/[0-9]*/loginuid; do
        [[ -f "$p" ]] || continue
        login_uid=""
        read -r login_uid < "$p" || login_uid=""
        [[ "$login_uid" =~ ^[0-9]+$ && "$login_uid" != "4294967295" ]] || continue

        candidate_user="${uid_user_lookup[$login_uid]}"
        [[ -n "$candidate_user" && -n "${managed_user_lookup[$candidate_user]+x}" ]] || continue

        pid_dir=$(dirname "$p")
        pid_num=$(basename "$pid_dir")
        comm=""
        read -r comm < "$pid_dir/comm" 2>/dev/null || comm=""
        [[ "$comm" == "sshd" || "$comm" == "sshd-session" ]] || continue

        # Filter out the master sshd process (PPid=1)
        ppid_val=""
        while read -r key value; do
            [[ "$key" == "PPid:" ]] && { ppid_val="$value"; break; }
        done < "$pid_dir/status" 2>/dev/null
        [[ "$ppid_val" == "1" ]] && continue

        loginuid_pids["$candidate_user"]+="$pid_num "
    done

    local user pid
    for user in "${!managed_user_lookup[@]}"; do
        # CRITICAL: unset before declare to reset per-user (bash declare is function-scoped)
        unset unique_pids
        local -A unique_pids=()

        # Use ONLY ps-based session_pids for accurate counting.
        # loginuid_pids can double-count (root-owned sshd has user's loginuid on Ubuntu 24)
        for pid in ${session_pids[$user]}; do
            [[ "$pid" =~ ^[0-9]+$ ]] && unique_pids["$pid"]=1
        done

        SSH_SESSION_COUNTS["$user"]=${#unique_pids[@]}
        if (( ${#unique_pids[@]} > 0 )); then
            for pid in "${!unique_pids[@]}"; do
                SSH_SESSION_PIDS["$user"]+="$pid "
            done
            SSH_SESSION_TOTAL=$((SSH_SESSION_TOTAL + ${#unique_pids[@]}))
        fi
    done

    SSH_SESSION_CACHE_TS=$now
}

count_managed_online_sessions() {
    refresh_ssh_session_cache
    echo "$SSH_SESSION_TOTAL"
}

invalidate_banner_cache() {
    BANNER_CACHE_TS=0
    SSH_SESSION_CACHE_TS=0
}

refresh_banner_cache() {
    local now
    printf -v now '%(%s)T' -1
    if (( BANNER_CACHE_TS > 0 && now - BANNER_CACHE_TS < BANNER_CACHE_TTL )); then
        return
    fi

    if [[ -z "$BANNER_CACHE_OS_NAME" ]]; then
        BANNER_CACHE_OS_NAME=$(grep -oP 'PRETTY_NAME="\K[^"]+' /etc/os-release 2>/dev/null || echo "Linux")
    fi
    BANNER_CACHE_UP_TIME=$(uptime -p 2>/dev/null | sed 's/up //' || echo "unknown")
    BANNER_CACHE_RAM_USAGE=$(free -m | awk '/^Mem:/{if($2>0){printf "%.2f", $3*100/$2}else{print "0.00"}}')
    BANNER_CACHE_CPU_LOAD=$(awk '{print $1}' /proc/loadavg 2>/dev/null)
    if [[ -s "$DB_FILE" ]]; then
        BANNER_CACHE_TOTAL_USERS=0
        while IFS=: read -r _u _rest; do
            [[ -n "$_u" && "$_u" != \#* ]] && (( BANNER_CACHE_TOTAL_USERS++ ))
        done < "$DB_FILE"
    else
        BANNER_CACHE_TOTAL_USERS=0
    fi
    BANNER_CACHE_ONLINE_USERS=$(count_managed_online_sessions)
    BANNER_CACHE_TS=$now
}

# ====================================================================
# --- Main screen look: framed header + classic bordered list menu ---
# ====================================================================
MM_BORDER=$'\033[38;5;39m'     # frame colour
MM_BORDER2=$'\033[38;5;99m'    # bracket / ornament colour
MM_GOLD=$'\033[38;5;220m'
MM_NEON=$'\033[38;5;46m'
MM_PINK=$'\033[38;5;207m'
MM_CYAN=$'\033[38;5;51m'
MM_LIME=$'\033[38;5;118m'
MM_AMBER=$'\033[38;5;214m'
MM_ALERT=$'\033[38;5;196m'
MM_KEY=$'\033[38;5;244m'
MM_VAL=$'\033[38;5;255m'
MM_DOT=$'\033[38;5;238m'
MM_HINT=$'\033[38;5;245m'
MM_SUBTITLE="M A N A G E R"
MM_EDITION="v4.0.0  Premium Edition"
MM_W=64        # inner width of the frame (auto-fitted to the terminal)
MM_SEC=$MM_CYAN
MM_LOGO_W=47
MM_LOGO=(
    '██╗   ██╗██╗███████╗██╗██████╗ ██╗     ███████╗'
    '██║   ██║██║██╔════╝██║██╔══██╗██║     ██╔════╝'
    '██║   ██║██║███████╗██║██████╔╝██║     █████╗  '
    '╚██╗ ██╔╝██║╚════██║██║██╔══██╗██║     ██╔══╝  '
    ' ╚████╔╝ ██║███████║██║██████╔╝███████╗███████╗'
    '  ╚═══╝  ╚═╝╚══════╝╚═╝╚═════╝ ╚══════╝╚══════╝'
)
MM_LOGO_COL=(51 45 39 33 63 99)

_mm_rep() { local s="" i; for ((i=0; i<$2; i++)); do s+="$1"; done; printf '%s' "$s"; }

_mm_width() {
    local c; c=$(tput cols 2>/dev/null)
    [[ "$c" =~ ^[0-9]+$ ]] || c=${COLUMNS:-80}
    MM_W=$(( c - 4 ))
    (( MM_W > 64 )) && MM_W=64
    (( MM_W < 42 )) && MM_W=42
    return 0
}

# ╔══◆═════...═════◆══╗
_mm_top() {
    printf '  %s╔══◆%s◆══╗%s\n' "$MM_BORDER" "$(_mm_rep ═ $(( MM_W - 6 )))" "$C_RESET"
}
_mm_bot() {
    printf '  %s╚══◆%s◆══╝%s\n' "$MM_BORDER" "$(_mm_rep ═ $(( MM_W - 6 )))" "$C_RESET"
}
# ╠░▒▓ TITLE ▓▒░═════╣   (3rd arg "first" -> ╔ ╗ corners)
_mm_section() {
    local title="$1" col="${2:-$MM_CYAN}" l="╠" r="╣" fill
    [[ "$3" == "first" ]] && { l="╔"; r="╗"; }
    MM_SEC="$col"
    fill=$(( MM_W - 1 - 8 - ${#title} ))
    (( fill < 1 )) && fill=1
    printf '  %s%s═%s░▒▓ %s%s%s %s▓▒░%s%s%s%s\n' "$MM_BORDER" "$l" "$col" "$C_BOLD" "$title" "$C_RESET$col" "$col" \
        "$MM_BORDER" "$(_mm_rep ═ "$fill")" "$r" "$C_RESET"
}
_mm_sep() {
    printf '  %s╠%s╣%s\n' "$MM_BORDER" "$(_mm_rep ─ "$MM_W")" "$C_RESET"
}
# centred line inside the frame (plain text is used to measure width)
# visible length of a string, independent of the shell's locale (UTF-8 continuation bytes dropped)
_mm_len() { local s; s=$(printf '%s' "$1" | LC_ALL=C tr -d '\200-\277'); printf '%s' "${#s}"; }
_mm_center() {   # plain colour [visible-length]
    local plain="$1" col="$2" len="${3:-}" l r
    [[ -n "$len" ]] || len=$(_mm_len "$plain")
    l=$(( (MM_W - len) / 2 )); (( l < 0 )) && l=0
    r=$(( MM_W - len - l ));   (( r < 0 )) && r=0
    printf '  %s║%s%*s%s%s%s%*s%s║%s\n' "$MM_BORDER" "$C_RESET" "$l" "" "$col" "$plain" "$C_RESET" "$r" "" "$MM_BORDER" "$C_RESET"
}
_mm_logo() {
    local i
    for i in "${!MM_LOGO[@]}"; do
        _mm_center "${MM_LOGO[$i]}" $'\033[38;5;'"${MM_LOGO_COL[$i]}"'m'"$C_BOLD" "$MM_LOGO_W"
    done
}
# one "key: value" cell, padded to a fixed width
_mm_cell() {
    local k="$1" v="$2" w="$3" vc="$4" kw=8 room pad
    room=$(( w - kw - 3 )); (( room < 1 )) && room=1
    v="${v:0:room}"
    pad=$(( w - kw - 2 - ${#v} )); (( pad < 0 )) && pad=0
    printf '%s%-*s%s: %s%s%s%*s' "$MM_KEY" "$kw" "$k" "$C_RESET" "$vc" "$v" "$C_RESET" "$pad" ""
}
_mm_kv2() {   # key1 val1 key2 val2 color1 color2
    local lw=$(( (MM_W - 2) / 2 )) rw=$(( MM_W - 2 - (MM_W - 2) / 2 ))
    printf '  %s║%s ' "$MM_BORDER" "$C_RESET"
    _mm_cell "$1" "$2" "$lw" "${5:-$MM_VAL}"
    _mm_cell "$3" "$4" "$rw" "${6:-$MM_VAL}"
    printf ' %s║%s\n' "$MM_BORDER" "$C_RESET"
}
# list row:  ║  [01] » Label ........... hint ║
_mm_item() {   # number label hint [colour]
    local n="$1" label="$2" hint="$3" col="${4:-$MM_SEC}" num dots hl=0 ll
    printf -v num '%02d' "$((10#$n))"
    ll=${#label}
    [[ -n "$hint" ]] && hl=$(( ${#hint} + 1 ))
    dots=$(( MM_W - 11 - ll - hl ))
    if (( dots < 3 && hl > 0 )); then hint=""; hl=0; dots=$(( MM_W - 11 - ll )); fi
    if (( dots < 1 )); then label="${label:0:$(( MM_W - 12 ))}"; ll=${#label}; dots=$(( MM_W - 11 - ll )); fi
    printf '  %s║%s  %s[%s%s%s%s%s]%s %s»%s %s%s%s %s%s%s' \
        "$MM_BORDER" "$C_RESET" "$MM_BORDER2" "$col" "$C_BOLD" "$num" "$C_RESET" "$MM_BORDER2" "$C_RESET" \
        "$col" "$C_RESET" "$MM_VAL" "$label" "$C_RESET" "$MM_DOT" "$(_mm_rep . "$dots")" "$C_RESET"
    if [[ -n "$hint" ]]; then
        printf ' %s%s%s' "$MM_HINT" "$hint" "$C_RESET"
    fi
    printf ' %s║%s\n' "$MM_BORDER" "$C_RESET"
}
_mm_prompt() {
    printf '  %s┌──[%s %s%s%s@%s%s%s ]──[%s select option %s]%s\n  %s└──╼ %s$ %s' \
        "$MM_BORDER2" "$MM_NEON" "${USER:-root}" "$MM_GOLD" "$MM_BORDER2" "$MM_PINK" "visibleTech" "$MM_BORDER2" \
        "$MM_VAL" "$MM_BORDER2" "$C_RESET" "$MM_BORDER2" "$MM_NEON" "$C_RESET"
}

show_banner() {   # show_banner [full]  -> "full" adds the big logo (main menu only)
    refresh_banner_cache
    [[ -t 1 ]] && clear
    _mm_width
    echo
    _mm_top
    if [[ "$1" == "full" ]] && (( MM_W >= MM_LOGO_W + 4 )); then
        _mm_logo
        _mm_center "▓▒░  $MM_SUBTITLE  ░▒▓" "$MM_PINK$C_BOLD"
        _mm_center "$MM_EDITION" "$MM_HINT"
    else
        _mm_center "◆  V I S I B L E   T E C H  ◆" "$MM_GOLD$C_BOLD"
        _mm_center "$MM_SUBTITLE  ·  $MM_EDITION" "$MM_HINT"
    fi
    _mm_section "SYSTEM STATUS" "$MM_LIME"
    _mm_kv2 "OS"     "$BANNER_CACHE_OS_NAME"                   "Uptime" "$BANNER_CACHE_UP_TIME"
    _mm_kv2 "Memory" "${BANNER_CACHE_RAM_USAGE}% used"         "Online" "${BANNER_CACHE_ONLINE_USERS} sessions" "$MM_VAL" "$MM_GOLD"
    _mm_kv2 "Users"  "${BANNER_CACHE_TOTAL_USERS} accounts"    "Load"   "${BANNER_CACHE_CPU_LOAD} (1m)"         "$MM_VAL" "$MM_NEON"
    _mm_bot
}

protocol_menu() {
    while true; do
        show_banner
        local badvpn_status; if systemctl is-active --quiet badvpn; then badvpn_status="${C_STATUS_A}(Active)${C_RESET}"; else badvpn_status="${C_STATUS_I}(Inactive)${C_RESET}"; fi
        local udp_custom_status; if systemctl is-active --quiet udp-custom; then udp_custom_status="${C_STATUS_A}(Active)${C_RESET}"; else udp_custom_status="${C_STATUS_I}(Inactive)${C_RESET}"; fi
        local zivpn_status; if systemctl is-active --quiet zivpn.service; then zivpn_status="${C_STATUS_A}(Active)${C_RESET}"; else zivpn_status="${C_STATUS_I}(Inactive)${C_RESET}"; fi
        
        local ws_status="${C_STATUS_I}(Inactive)${C_RESET}"
        if systemctl is-active --quiet "$WS_SERVICE_NAME"; then
            ws_status="${C_STATUS_A}(Active - $(_cfg_get "$WS_CONFIG_FILE" WS_PORTS))${C_RESET}"
        fi

        local stunnel_status="${C_STATUS_I}(Inactive)${C_RESET}"
        if systemctl is-active --quiet "$STUNNEL_SERVICE_NAME"; then
            stunnel_status="${C_STATUS_A}(Active - $(_cfg_get "$STUNNEL_INFO_FILE" ST_PORT))${C_RESET}"
        fi

        local dnstt_status; if systemctl is-active --quiet server-sldns; then dnstt_status="${C_STATUS_A}(Active)${C_RESET}"; else dnstt_status="${C_STATUS_I}(Inactive)${C_RESET}"; fi
        
        local v2_status="${C_STATUS_I}(Inactive)${C_RESET}"; if systemctl is-active --quiet ff-xray; then v2_status="${C_STATUS_A}(Active)${C_RESET}"; fi

        local mux_status="${C_STATUS_I}(Disabled)${C_RESET}"
        if mux_enabled && systemctl is-active --quiet "$MUX_SERVICE_NAME"; then mux_status="${C_STATUS_A}(Active)${C_RESET}"; fi

        local xui_status; if command -v x-ui &> /dev/null; then xui_status="${C_STATUS_A}(Installed)${C_RESET}"; else xui_status="${C_STATUS_I}(Not Installed)${C_RESET}"; fi  # 3X-UI uses same 'x-ui' binary name
        
        echo -e "\n   ${C_TITLE}══════════════[ ${C_BOLD}🔌 PROTOCOL & PANEL MANAGEMENT ${C_RESET}${C_TITLE}]══════════════${C_RESET}"
        echo -e "     ${C_ACCENT}--- TUNNELLING PROTOCOLS---${C_RESET}"
        printf "     ${C_CHOICE}[ 1]${C_RESET} %-45s %s\n" "🚀 Install badvpn (UDP 7300)" "$badvpn_status"
        printf "     ${C_CHOICE}[ 2]${C_RESET} %-45s\n" "🗑️ Uninstall badvpn"
        printf "     ${C_CHOICE}[ 3]${C_RESET} %-45s %s\n" "🚀 Install udp-custom" "$udp_custom_status"
        printf "     ${C_CHOICE}[ 4]${C_RESET} %-45s\n" "🗑️ Uninstall udp-custom"
        printf "     ${C_CHOICE}[ 5]${C_RESET} %-45s %s\n" "🌐 Install WebSocket Proxy (HTTP -> SSH)" "$ws_status"
        printf "     ${C_CHOICE}[ 6]${C_RESET} %-45s\n" "🗑️ Uninstall WebSocket Proxy"
        printf "     ${C_CHOICE}[ 7]${C_RESET} %-45s %s\n" "📡 Install/Manage DNSTT Moded (Port 53)" "$dnstt_status"
        printf "     ${C_CHOICE}[ 8]${C_RESET} %-45s\n" "🗑️ Uninstall DNSTT"
        printf "     ${C_CHOICE}[ 9]${C_RESET} %-45s %s\n" "🔒 Install Stunnel (SSL/TLS)" "$stunnel_status"
        printf "     ${C_CHOICE}[10]${C_RESET} %-45s\n" "🗑️ Uninstall Stunnel"
        printf "     ${C_CHOICE}[11]${C_RESET} %-45s\n" "⚙️ Manage WebSocket & Stunnel (restart/logs)"
        printf "     ${C_CHOICE}[14]${C_RESET} %-45s %s\n" "🛡️ Install ZiVPN (UDP 5667)" "$zivpn_status"
        printf "     ${C_CHOICE}[15]${C_RESET} %-45s\n" "🗑️ Uninstall ZiVPN"
        printf "     ${C_CHOICE}[16]${C_RESET} %-45s %s\n" "🛰️ Install/Manage V2Ray (VMess/VLESS/Trojan/SS)" "$v2_status"
        printf "     ${C_CHOICE}[17]${C_RESET} %-45s\n" "🗑️ Uninstall V2Ray (Xray)"
        printf "     ${C_CHOICE}[18]${C_RESET} %-45s %s\n" "🔀 Port Multiplexer (SSH/WS/Stunnel/V2Ray on 80/443)" "$mux_status"
        
        echo -e "     ${C_ACCENT}--- 💻 MANAGEMENT PANELS ---${C_RESET}"
        printf "     ${C_CHOICE}[12]${C_RESET} %-45s %s\n" "💻 Install X-UI / 3X-UI Panel" "$xui_status"
        printf "     ${C_CHOICE}[13]${C_RESET} %-45s\n" "🗑️ Uninstall X-UI / 3X-UI Panel"
        
        echo -e "   ${C_DIM}~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~${C_RESET}"
        echo -e "     ${C_WARN}[ 0]${C_RESET} ↩️ Return"
        echo
        if ! read -r -p "$(echo -e ${C_PROMPT}"👉 Select an option: "${C_RESET})" choice; then
            echo
            return
        fi
        case $choice in
            1) install_badvpn; press_enter ;; 2) uninstall_badvpn; press_enter ;;
            3) install_udp_custom; press_enter ;; 4) uninstall_udp_custom; press_enter ;;
            5) install_websocket; press_enter ;; 6) uninstall_websocket; press_enter ;;
            7) install_dnstt; press_enter ;; 8) uninstall_dnstt; press_enter ;;
            9) install_stunnel; press_enter ;; 10) uninstall_stunnel; press_enter ;;
            11) ws_stunnel_menu ;;
            12) install_panel_menu; press_enter ;; 13) uninstall_xui_panel; press_enter ;;
            14) install_zivpn; press_enter ;; 15) uninstall_zivpn; press_enter ;;
            16) install_v2ray; press_enter ;; 17) uninstall_v2ray; press_enter ;;
            18) mux_menu ;;
            0) return ;;
            *) invalid_option ;;
        esac
    done
}


# ====================================================================
# --- Web Control Panel Functions ---
# ====================================================================

# Read KEY="value" from the panel config WITHOUT sourcing it (passwords may contain $ or #)
panel_conf_get() {
    [ -f "$PANEL_CONF" ] || return 0
    # works for KEY="value" (written by this menu) and KEY=value (written by the web panel itself)
    local v
    v=$(grep -m1 "^$1=" "$PANEL_CONF" 2>/dev/null | cut -d= -f2- | tr -d '\r')
    v="${v#\"}"; v="${v%\"}"; v="${v#\'}"; v="${v%\'}"
    printf '%s\n' "$v"
}

# usage: panel_conf_set KEY VALUE   (an empty VALUE removes the key). The web panel reads panel.conf live.
panel_conf_set() {
    local key="$1" val="$2" tmp
    [ -f "$PANEL_CONF" ] || return 1
    tmp=$(mktemp) || return 1
    grep -v "^${key}=" "$PANEL_CONF" > "$tmp" 2>/dev/null
    if [[ -n "$val" ]]; then printf '%s=%s\n' "$key" "$val" >> "$tmp"; fi
    cat "$tmp" > "$PANEL_CONF"; rm -f "$tmp"
    chmod 600 "$PANEL_CONF"
    return 0
}

# http or https: the web panel switches to HTTPS from its own Settings page (needs a domain + certificate)
panel_scheme() {
    if [[ "$(panel_conf_get PANEL_HTTPS)" == "1" ]]; then echo https; else echo http; fi
}

# host used when printing the panel URL: the Panel Domain if one is set, else the public IP
panel_url_host() {
    local d
    d="$(panel_conf_get PANEL_DOMAIN)"
    if [[ -n "$d" ]]; then echo "$d"; return; fi
    curl -s -4 --max-time 3 icanhazip.com 2>/dev/null || echo "YOUR_SERVER_IP"
}

# Download one panel file and make sure it is REAL (a missing file on GitHub returns a
# "404: Not Found" text page that curl would happily save as panel.py / index.html).
# usage: panel_fetch_file <name> <dest> <py|html>      tries .../panel/<name>, then the repo root
panel_fetch_file() {
    local name="$1" dest="$2" kind="$3" tmp base url good=0
    tmp="$(mktemp)"
    for base in "$PANEL_REPO_BASE" "${PANEL_REPO_BASE%/panel}"; do
        url="$base/$name"
        rm -f "$tmp"
        if curl -fsSL --retry 2 --connect-timeout 10 "$url" -o "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
            case "$kind" in
                py)   python3 -c 'import ast,sys; ast.parse(open(sys.argv[1], encoding="utf-8").read())' "$tmp" 2>/dev/null \
                        && grep -q "PanelAPIHandler" "$tmp" && good=1 ;;
                html) grep -qi "<html" "$tmp" && grep -qi "</html>" "$tmp" && good=1 ;;
            esac
        fi
        [ "$good" -eq 1 ] && break
    done
    if [ "$good" -ne 1 ]; then rm -f "$tmp"; return 1; fi
    sed -i 's/\r$//' "$tmp" 2>/dev/null
    mkdir -p "$(dirname "$dest")"
    mv -f "$tmp" "$dest"
    if [ "$kind" = "py" ]; then chmod 755 "$dest"; else chmod 644 "$dest"; fi
    echo -e "   ${C_GREEN}✓${C_RESET} ${name} ${C_DIM}← ${url}${C_RESET}"
    return 0
}

panel_fetch_all() {
    echo -e "${C_BLUE}📥 Downloading panel files from the repo...${C_RESET}"
    mkdir -p "$PANEL_HTML_DIR"
    local f
    for f in "panel.py:$PANEL_SCRIPT:py" "index.html:$PANEL_HTML_FILE:html"; do
        local name="${f%%:*}" rest="${f#*:}"
        local dest="${rest%:*}" kind="${rest##*:}"
        if ! panel_fetch_file "$name" "$dest" "$kind"; then
            echo -e "${C_RED}❌ Could not get a valid ${name} from the repo. Tried:${C_RESET}"
            echo -e "     ${PANEL_REPO_BASE}/${name}"
            echo -e "     ${PANEL_REPO_BASE%/panel}/${name}"
            echo -e "${C_YELLOW}   Upload panel.py and index.html into the 'panel' folder of github.com/wavy07/manage (branch main).${C_RESET}"
            return 1
        fi
    done
    return 0
}

panel_write_new_conf() {
    local panel_user panel_pass panel_secret
    panel_user="$PANEL_DEFAULT_USER"
    panel_pass="$PANEL_DEFAULT_PASS"
    panel_secret="$PANEL_DEFAULT_SECRET"
    mkdir -p "$DB_DIR"
    printf 'PANEL_USER="%s"\nPANEL_PASS_HASH="%s"\nPANEL_PASS_PLAIN="%s"\nPANEL_SECRET="%s"\n' \
        "$panel_user" "$(printf '%s' "$panel_pass" | sha256sum | awk '{print $1}')" "$panel_pass" "$panel_secret" > "$PANEL_CONF"
    chmod 600 "$PANEL_CONF"
}

write_panel_service() {
    cat > "$PANEL_SERVICE_FILE" <<SEOF
[Unit]
Description=visibleTech Web Control Panel
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=$(command -v python3 || echo /usr/bin/python3) $PANEL_SCRIPT
Restart=always
RestartSec=5
Nice=10
MemoryHigh=128M
MemoryMax=256M
Environment=PANEL_PORT=$PANEL_PORT
Environment=PANEL_DB_DIR=$DB_DIR

[Install]
WantedBy=multi-user.target
SEOF
    systemctl daemon-reload
}

# Open the secret URL on localhost and check that the page really comes back (HTTP 200)
panel_selftest() {
    local secret code
    secret="$(panel_conf_get PANEL_SECRET)"
    sleep 1
    code=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 5 "$(panel_scheme)://127.0.0.1:${PANEL_PORT}/${secret}")
    if [ "$code" = "200" ]; then
        echo -e "${C_GREEN}✅ Self-test passed: the panel page opens (HTTP 200).${C_RESET}"
        return 0
    fi
    echo -e "${C_RED}❌ Self-test failed: HTTP ${code} for /${secret}${C_RESET}"
    [ -s "$PANEL_HTML_FILE" ] || echo -e "${C_YELLOW}   • $PANEL_HTML_FILE is missing${C_RESET}"
    [ -s "$PANEL_CONF" ]      || echo -e "${C_YELLOW}   • $PANEL_CONF is missing${C_RESET}"
    echo -e "${C_YELLOW}   Last log lines:${C_RESET}"
    journalctl -u visibleTech-panel -n 8 --no-pager 2>/dev/null
    return 1
}

install_web_panel() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🌐 Installing Web Control Panel ---${C_RESET}"
    
    if [ -f "$PANEL_SERVICE_FILE" ]; then
        echo -e "\n${C_YELLOW}ℹ️ Web Panel is already installed.${C_RESET}"
        show_panel_credentials
        echo -e "\n${C_DIM}Page not opening? Use Web Control Panel > [6] Repair / update panel files.${C_RESET}"
        return
    fi
    
    # Check Python 3
    if ! command -v python3 &>/dev/null; then
        echo -e "${C_RED}❌ Python 3 is required but not installed.${C_RESET}"
        echo -e "${C_YELLOW}Installing python3...${C_RESET}"
        ff_pkg_install python3 || { echo -e "${C_RED}❌ Failed to install python3.${C_RESET}"; return; }
    fi
    
    echo -e "${C_BLUE}🔎 Checking if port $PANEL_PORT is available...${C_RESET}"
    check_and_free_ports "$PANEL_PORT" || return
    check_and_open_firewall_port "$PANEL_PORT" tcp || return
    
    panel_fetch_all || return
    panel_write_new_conf
    write_panel_service
    
    systemctl enable visibleTech-panel &>/dev/null
    systemctl restart visibleTech-panel &>/dev/null
    sleep 2
    
    if systemctl is-active --quiet visibleTech-panel; then
        local server_ip
        server_ip=$(panel_url_host)
        panel_selftest
        echo
        echo -e "${C_GREEN}=====================================================${C_RESET}"
        echo -e "${C_GREEN}     ✅ Web Control Panel Installed Successfully!     ${C_RESET}"
        echo -e "${C_GREEN}=====================================================${C_RESET}"
        echo -e "\n${C_CYAN}  🌐 Panel URL:${C_RESET}    ${C_YELLOW}$(panel_scheme)://${server_ip}:${PANEL_PORT}/$(panel_conf_get PANEL_SECRET)${C_RESET}"
        echo -e "${C_CYAN}  👤 Username:${C_RESET}     ${C_YELLOW}$(panel_conf_get PANEL_USER)${C_RESET}"
        echo -e "${C_CYAN}  🔑 Password:${C_RESET}     ${C_YELLOW}$(panel_conf_get PANEL_PASS_PLAIN)${C_RESET}"
        echo -e "${C_CYAN}  🔐 Secret Path:${C_RESET}   ${C_YELLOW}/$(panel_conf_get PANEL_SECRET)${C_RESET}"
        echo -e "\n${C_DIM}  Open TCP port ${PANEL_PORT} in your provider firewall / security group too.${C_RESET}"
        echo -e "${C_DIM}  Save these credentials! You can view them later from option [21] > [3].${C_RESET}"
    else
        echo -e "\n${C_RED}❌ Panel service failed to start. Checking logs:${C_RESET}"
        journalctl -u visibleTech-panel -n 15 --no-pager
    fi
}

# Re-download panel.py + index.html, rewrite the service and test it (fixes 404 / old installs)
repair_web_panel() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🛠️ Repair / Update Web Panel ---${C_RESET}\n"
    if [ ! -f "$PANEL_SERVICE_FILE" ]; then
        echo -e "${C_YELLOW}ℹ️ Web Panel is not installed. Use [1] Install Web Panel first.${C_RESET}"
        return
    fi
    if ! command -v python3 &>/dev/null; then
        ff_pkg_install python3 || { echo -e "${C_RED}❌ Failed to install python3.${C_RESET}"; return; }
    fi
    # an older install may have kept its settings in the previous data folder
    if [ ! -f "$PANEL_CONF" ] && [ -f /etc/firewallfalcon/panel.conf ]; then
        echo -e "${C_BLUE}📦 Moving panel settings from /etc/firewallfalcon ...${C_RESET}"
        mkdir -p "$DB_DIR" && cp /etc/firewallfalcon/panel.conf "$PANEL_CONF" && chmod 600 "$PANEL_CONF"
    fi
    panel_fetch_all || return
    if [ ! -f "$PANEL_CONF" ]; then
        echo -e "${C_YELLOW}ℹ️ No panel settings found, creating new credentials.${C_RESET}"
        panel_write_new_conf
    fi
    write_panel_service
    systemctl enable visibleTech-panel &>/dev/null
    systemctl restart visibleTech-panel &>/dev/null
    sleep 2
    if panel_selftest; then
        show_panel_credentials
    fi
}

uninstall_web_panel() {
    if [ ! -f "$PANEL_SERVICE_FILE" ]; then
        if [[ "$UNINSTALL_MODE" != "silent" ]]; then
            echo -e "${C_YELLOW}ℹ️ Web Panel is not installed.${C_RESET}"
        fi
        return
    fi
    
    if [[ "$UNINSTALL_MODE" != "silent" ]]; then
        echo -e "\n${C_BOLD}${C_PURPLE}--- 🗑️ Uninstalling Web Control Panel ---${C_RESET}"
        read -p "👉 Are you sure you want to uninstall the Web Panel? (y/n): " confirm
        if [[ "$confirm" != "y" ]]; then
            echo -e "\n${C_YELLOW}❌ Uninstallation cancelled.${C_RESET}"
            return
        fi
    fi
    
    echo -e "${C_BLUE}🛑 Stopping and removing Web Panel service...${C_RESET}"
    systemctl stop visibleTech-panel &>/dev/null
    systemctl disable visibleTech-panel &>/dev/null
    rm -f "$PANEL_SERVICE_FILE"
    rm -f "$PANEL_SCRIPT"
    rm -rf "$PANEL_HTML_DIR"
    rm -f "$PANEL_CONF"
    systemctl daemon-reload
    
    echo -e "${C_GREEN}✅ Web Panel has been uninstalled.${C_RESET}"
}

show_panel_credentials() {
    if [ ! -f "$PANEL_CONF" ]; then
        echo -e "\n${C_YELLOW}ℹ️ Web Panel is not installed.${C_RESET}"
        return
    fi
    
    local PANEL_USER PANEL_PASS_PLAIN PANEL_SECRET
    PANEL_USER="$(panel_conf_get PANEL_USER)"
    PANEL_PASS_PLAIN="$(panel_conf_get PANEL_PASS_PLAIN)"
    PANEL_SECRET="$(panel_conf_get PANEL_SECRET)"
    local server_ip secret_suffix
    server_ip=$(panel_url_host)
    secret_suffix=""
    if [[ -n "$PANEL_SECRET" ]]; then
        secret_suffix="/${PANEL_SECRET}"
    fi
    
    echo -e "\n${C_GREEN}=====================================================${C_RESET}"
    echo -e "${C_GREEN}         🌐 Web Panel Credentials                    ${C_RESET}"
    echo -e "${C_GREEN}=====================================================${C_RESET}"
    echo -e "\n${C_CYAN}  🌐 Panel URL:${C_RESET}    ${C_YELLOW}$(panel_scheme)://${server_ip}:${PANEL_PORT}${secret_suffix}${C_RESET}"
    echo -e "${C_CYAN}  👤 Username:${C_RESET}     ${C_YELLOW}${PANEL_USER}${C_RESET}"
    echo -e "${C_CYAN}  🔑 Password:${C_RESET}     ${C_YELLOW}${PANEL_PASS_PLAIN}${C_RESET}"
    if [[ -n "$(panel_conf_get PANEL_DOMAIN)" ]]; then
        echo -e "${C_CYAN}  🌍 Domain:${C_RESET}       ${C_YELLOW}$(panel_conf_get PANEL_DOMAIN)${C_RESET}"
    fi
    if [[ -n "$PANEL_SECRET" ]]; then
        echo -e "${C_CYAN}  🔐 Secret Path:${C_RESET}   ${C_YELLOW}/${PANEL_SECRET}${C_RESET}"
    fi
    
    if systemctl is-active --quiet visibleTech-panel 2>/dev/null; then
        echo -e "\n${C_CYAN}  📡 Status:${C_RESET}       ${C_GREEN}🟢 Running${C_RESET}"
    else
        echo -e "\n${C_CYAN}  📡 Status:${C_RESET}       ${C_RED}🔴 Stopped${C_RESET}"
    fi
}

change_panel_credentials() {
    if [ ! -f "$PANEL_CONF" ]; then
        echo -e "\n${C_YELLOW}ℹ️ Web Panel is not installed.${C_RESET}"
        return
    fi
    
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🔑 Change Web Panel Credentials & Secret Path ---${C_RESET}"
    show_panel_credentials
    
    echo ""
    read -p "👉 Enter new username (or press Enter to keep current): " new_user
    read -p "🔑 Enter new password (or press Enter to auto-generate): " new_pass
    read -p "🔐 Enter new secret URL path (e.g., secret123, or press Enter to keep): " new_secret
    
    local PANEL_USER PANEL_SECRET
    PANEL_USER="$(panel_conf_get PANEL_USER)"
    PANEL_SECRET="$(panel_conf_get PANEL_SECRET)"
    
    if [[ -z "$new_user" ]]; then
        new_user="$PANEL_USER"
    fi
    if [[ -z "$new_pass" ]]; then
        new_pass=$(tr -dc 'A-Za-z0-9@#' < /dev/urandom | head -c 16)
        echo -e "${C_GREEN}🔑 Auto-generated password: ${C_YELLOW}$new_pass${C_RESET}"
    fi
    if [[ -z "$new_secret" ]]; then
        new_secret="${PANEL_SECRET:-panel_$(tr -dc 'a-z0-9' < /dev/urandom | head -c 8)}"
    fi
    new_secret=$(echo "$new_secret" | sed 's/^\///')
    
    local new_hash keep_brand
    new_hash=$(echo -n "$new_pass" | sha256sum | awk '{print $1}')
    # the web panel also stores its custom name / logo / domain in panel.conf: keep them
    keep_brand=$(grep -E '^(PANEL_NAME|PANEL_LOGO|PANEL_DOMAIN)=' "$PANEL_CONF" 2>/dev/null)
    
    printf 'PANEL_USER="%s"\nPANEL_PASS_HASH="%s"\nPANEL_PASS_PLAIN="%s"\nPANEL_SECRET="%s"\n' \
        "$new_user" "$new_hash" "$new_pass" "$new_secret" > "$PANEL_CONF"
    [ -n "$keep_brand" ] && printf '%s\n' "$keep_brand" >> "$PANEL_CONF"
    chmod 600 "$PANEL_CONF"
    
    systemctl restart visibleTech-panel &>/dev/null
    echo -e "\n${C_GREEN}✅ Panel credentials & secret path updated!${C_RESET}"
    echo -e "  ${C_CYAN}👤 Username:${C_RESET}    ${C_YELLOW}$new_user${C_RESET}"
    echo -e "  ${C_CYAN}🔑 Password:${C_RESET}    ${C_YELLOW}$new_pass${C_RESET}"
    echo -e "  ${C_CYAN}🔐 Secret Path:${C_RESET}  ${C_YELLOW}/$new_secret${C_RESET}"
}

panel_domain_setup() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🌍 Web Panel Domain ---${C_RESET}\n"
    if [ ! -f "$PANEL_CONF" ]; then
        echo -e "${C_YELLOW}ℹ️ Web Panel is not installed. Use [1] Install Web Panel first.${C_RESET}"
        return
    fi

    local cur v2d ssd
    cur="$(panel_conf_get PANEL_DOMAIN)"
    v2d="$(v2ray_saved_domain)"
    ssd="$(ssh_saved_domain)"

    echo -e "  ${C_CYAN}Panel domain   :${C_RESET} ${C_YELLOW}${cur:-(not set - the server IP is used)}${C_RESET}"
    echo -e "  ${C_CYAN}V2Ray domain   :${C_RESET} ${C_YELLOW}${v2d:-(none)}${C_RESET}"
    echo -e "  ${C_CYAN}SSH WS/Stunnel :${C_RESET} ${C_YELLOW}${ssd:-(none)}${C_RESET}"
    echo

    # build the list of domains that are already in use on this server (no duplicates)
    local -a cand=() label=()
    local c i dup
    if [[ -n "$v2d" ]]; then cand+=("$v2d"); label+=("V2Ray domain"); fi
    if [[ -n "$ssd" ]]; then
        dup=false
        for i in "${!cand[@]}"; do
            if [[ "${cand[$i]}" == "$ssd" ]]; then label[$i]="V2Ray + SSH WS/Stunnel domain"; dup=true; fi
        done
        if ! $dup; then cand+=("$ssd"); label+=("SSH WS/Stunnel domain"); fi
    fi

    local chosen="" n=0 choice
    if [[ ${#cand[@]} -gt 0 ]]; then
        echo -e "${C_BOLD}Use a domain that is already configured on this server:${C_RESET}"
        for i in "${!cand[@]}"; do
            n=$((i+1))
            printf "  ${C_GREEN}[ %d]${C_RESET} %s ${C_DIM}(%s)${C_RESET}\n" "$n" "${cand[$i]}" "${label[$i]}"
        done
        local m_manual=$(( ${#cand[@]} + 1 ))
        printf "  ${C_GREEN}[ %d]${C_RESET} %s\n" "$m_manual" "Enter another domain manually"
        local m_clear=0
        if [[ -n "$cur" ]]; then
            m_clear=$(( ${#cand[@]} + 2 ))
            printf "  ${C_GREEN}[ %d]${C_RESET} %s\n" "$m_clear" "Remove the panel domain (use the server IP)"
        fi
        echo -e "  ${C_RED}[ 0]${C_RESET} ↩️  Back"
        echo
        read -r -p "👉 Enter your choice: " choice
        if [[ "$choice" == "0" || -z "$choice" ]]; then return; fi
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#cand[@]} )); then
            chosen="${cand[$((choice-1))]}"
        elif [[ "$choice" == "$m_manual" ]]; then
            chosen=""
        elif (( m_clear > 0 )) && [[ "$choice" == "$m_clear" ]]; then
            panel_conf_set PANEL_DOMAIN ""
            echo -e "\n${C_GREEN}✅ Panel domain removed. The panel URL uses the server IP again.${C_RESET}"
            return
        else
            echo -e "\n${C_RED}❌ Invalid choice.${C_RESET}"; return
        fi
    else
        echo -e "${C_YELLOW}ℹ️ No domain is configured for V2Ray, SSH WebSocket or Stunnel yet.${C_RESET}"
        echo -e "${C_DIM}   The domain you enter now is saved for the panel and also becomes the default${C_RESET}"
        echo -e "${C_DIM}   host shown for SSH WS / Stunnel and offered when you install V2Ray.${C_RESET}\n"
    fi

    if [[ -z "$chosen" ]]; then
        read -r -p "👉 Enter the domain (e.g. vpn.example.com), empty to cancel: " chosen
        chosen="${chosen//[[:space:]]/}"
        chosen="${chosen#http://}"; chosen="${chosen#https://}"; chosen="${chosen%%/*}"
        chosen="${chosen,,}"
        if [[ -z "$chosen" ]]; then echo -e "\n${C_YELLOW}❌ Action cancelled.${C_RESET}"; return; fi
        if ! _valid_domain_name "$chosen"; then
            echo -e "\n${C_RED}❌ '$chosen' is not a valid domain name (use a name like vpn.example.com, not an IP).${C_RESET}"
            return
        fi
    fi

    # DNS check: only a hint, the domain may legitimately sit behind a CDN (Imperva, Cloudflare...)
    local my_ip dns_ip
    my_ip=$(curl -s -4 --max-time 4 icanhazip.com 2>/dev/null)
    dns_ip=$(getent ahostsv4 "$chosen" 2>/dev/null | awk 'NR==1{print $1}')
    if [[ -z "$dns_ip" ]]; then
        echo -e "${C_YELLOW}⚠️ '$chosen' does not resolve yet. Point its A record to ${my_ip:-this server}.${C_RESET}"
    elif [[ -n "$my_ip" && "$dns_ip" != "$my_ip" ]]; then
        echo -e "${C_YELLOW}⚠️ '$chosen' resolves to $dns_ip, not to this server ($my_ip). Fine if it is behind a CDN.${C_RESET}"
    else
        echo -e "${C_GREEN}✔ '$chosen' points to this server.${C_RESET}"
    fi

    if ! panel_conf_set PANEL_DOMAIN "$chosen"; then
        echo -e "\n${C_RED}❌ Could not write $PANEL_CONF.${C_RESET}"; return
    fi
    echo -e "\n${C_GREEN}✅ Panel domain saved: ${C_YELLOW}$chosen${C_RESET}"
    echo -e "  ${C_CYAN}Panel URL:${C_RESET} ${C_YELLOW}$(panel_scheme)://${chosen}:${PANEL_PORT}/$(panel_conf_get PANEL_SECRET)${C_RESET}"
    echo -e "${C_DIM}  The panel Settings page shows and edits the same value (Access > Panel Domain).${C_RESET}"
}

web_panel_menu() {
    while true; do
        clear; show_banner
        echo -e "${C_BOLD}${C_PURPLE}--- 🌐 Web Control Panel ---${C_RESET}\n"
        
        if [ -f "$PANEL_SERVICE_FILE" ]; then
            if systemctl is-active --quiet visibleTech-panel 2>/dev/null; then
                echo -e "  ${C_DIM}Status: ${C_GREEN}🟢 Installed & Running${C_RESET}\n"
            else
                echo -e "  ${C_DIM}Status: ${C_RED}🔴 Installed but Stopped${C_RESET}\n"
            fi
        else
            echo -e "  ${C_DIM}Status: ${C_YELLOW}⚪ Not Installed${C_RESET}\n"
        fi
        
        printf "  ${C_GREEN}[ 1]${C_RESET} %-35s\n" "🚀 Install Web Panel"
        printf "  ${C_GREEN}[ 2]${C_RESET} %-35s\n" "🗑️  Uninstall Web Panel"
        printf "  ${C_GREEN}[ 3]${C_RESET} %-35s\n" "🔑 Show Panel Credentials"
        printf "  ${C_GREEN}[ 4]${C_RESET} %-35s\n" "🔄 Change Panel Credentials"
        printf "  ${C_GREEN}[ 5]${C_RESET} %-35s\n" "🔃 Restart Panel Service"
        printf "  ${C_GREEN}[ 6]${C_RESET} %-35s\n" "🛠️  Repair / update panel files"
        printf "  ${C_GREEN}[ 7]${C_RESET} %-35s\n" "🌍 Panel Domain (use V2Ray / SSH WS domain)"
        echo -e "\n  ${C_RED}[ 0]${C_RESET} ↩️  Back to Main Menu"
        echo
        
        read -r -p "👉 Enter your choice: " panel_choice
        case $panel_choice in
            1) install_web_panel; press_enter ;;
            2) uninstall_web_panel; press_enter ;;
            3) show_panel_credentials; press_enter ;;
            4) change_panel_credentials; press_enter ;;
            5)
                if [ -f "$PANEL_SERVICE_FILE" ]; then
                    systemctl restart visibleTech-panel &>/dev/null
                    sleep 1
                    if systemctl is-active --quiet visibleTech-panel; then
                        echo -e "\n${C_GREEN}✅ Web Panel service restarted successfully.${C_RESET}"
                    else
                        echo -e "\n${C_RED}❌ Failed to restart. Checking logs:${C_RESET}"
                        journalctl -u visibleTech-panel -n 10 --no-pager
                    fi
                else
                    echo -e "\n${C_YELLOW}ℹ️ Web Panel is not installed.${C_RESET}"
                fi
                press_enter
                ;;
            6) repair_web_panel; press_enter ;;
            7) panel_domain_setup; press_enter ;;
            0) return ;;
            *) invalid_option ;;
        esac
    done
}

uninstall_script() {
    clear; show_banner
    echo -e "${C_RED}=====================================================${C_RESET}"
    echo -e "${C_RED}       🔥 DANGER: UNINSTALL SCRIPT & ALL DATA 🔥      ${C_RESET}"
    echo -e "${C_RED}=====================================================${C_RESET}"
    echo -e "${C_YELLOW}This will PERMANENTLY remove this script and all its components, including:"
    echo -e " - The main command ($(command -v menu))"
    echo -e " - All configuration and user data ($DB_DIR)"
    echo -e " - The active limiter service ($LIMITER_SERVICE)"
    echo -e " - All installed services (badvpn, udp-custom, WebSocket, Stunnel, DNSTT)"
    echo -e "\n${C_RED}This action is irreversible.${C_RESET}"
    echo ""
    read -p "👉 Type 'yes' to confirm and proceed with uninstallation: " confirm
    if [[ "$confirm" != "yes" ]]; then
        echo -e "\n${C_GREEN}✅ Uninstallation cancelled.${C_RESET}"
        return
    fi
    local -a removable_users=()
    local remove_users_confirm
    local remove_users_on_uninstall=false
    mapfile -t removable_users < <(get_visibleTech_known_users)
    if [[ ${#removable_users[@]} -gt 0 ]]; then
        echo -e "\n${C_YELLOW}visibleTech SSH users detected on this VPS:${C_RESET} ${removable_users[*]}"
        read -p "👉 Do you also want to permanently delete these SSH users before uninstalling? (y/n): " remove_users_confirm
        if [[ "$remove_users_confirm" == "y" || "$remove_users_confirm" == "Y" ]]; then
            remove_users_on_uninstall=true
        fi
    fi
    export UNINSTALL_MODE="silent"
    echo -e "\n${C_BLUE}--- 💥 Starting Uninstallation 💥 ---${C_RESET}"
    
    if [[ "$remove_users_on_uninstall" == "true" ]]; then
        echo -e "\n${C_BLUE}🗑️ Removing visibleTech SSH users before uninstall...${C_RESET}"
        delete_visibleTech_user_accounts "${removable_users[@]}"
    fi
    
    echo -e "\n${C_BLUE}🗑️ Removing active limiter service...${C_RESET}"
    systemctl stop visibleTech-limiter &>/dev/null
    systemctl disable visibleTech-limiter &>/dev/null
    rm -f "$LIMITER_SERVICE"
    rm -f "$LIMITER_SCRIPT"
    
    echo -e "\n${C_BLUE}🗑️ Removing bandwidth monitoring service...${C_RESET}"
    systemctl stop visibleTech-bandwidth &>/dev/null
    systemctl disable visibleTech-bandwidth &>/dev/null
    rm -f "$BANDWIDTH_SERVICE"
    rm -f "$BANDWIDTH_SCRIPT"
    rm -rf "$LEGACY_BANDWIDTH_DIR"
    rm -f "$TRIAL_CLEANUP_SCRIPT"
    
    echo -e "\n${C_BLUE}\ud83d\uddd1\ufe0f Removing SSH login banner...${C_RESET}"
    rm -f "$LOGIN_INFO_SCRIPT"
    rm -f "$SSHD_FF_CONFIG"
    systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null
    
    chattr -i /etc/resolv.conf &>/dev/null

    uninstall_dnstt
    uninstall_badvpn
    uninstall_udp_custom
    uninstall_mux
    uninstall_websocket
    uninstall_stunnel
    uninstall_v2ray
    uninstall_zivpn
    uninstall_web_panel
    delete_dns_record
    
    echo -e "\n${C_BLUE}🔄 Reloading systemd daemon...${C_RESET}"
    systemctl daemon-reload
    
    echo -e "\n${C_BLUE}🗑️ Removing script and configuration files...${C_RESET}"
    rm -rf "$BADVPN_BUILD_DIR"
    rm -rf "$UDP_CUSTOM_DIR"
    rm -rf "$DB_DIR"
    rm -f "$(command -v menu)"
    
    echo -e "\n${C_GREEN}=============================================${C_RESET}"
    echo -e "${C_GREEN}      Script has been successfully uninstalled.     ${C_RESET}"
    echo -e "${C_GREEN}=============================================${C_RESET}"
    echo -e "\nAll associated files and services have been removed."
    echo "The 'menu' command will no longer work."
    exit 0
}

# --- NEW FEATURES ---

create_trial_account() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- ⏱️ Create Trial/Test Account ---${C_RESET}"
    
    # Ensure 'at' daemon is available
    if ! command -v at &>/dev/null; then
        echo -e "${C_YELLOW}⚠️ 'at' command not found. Installing...${C_RESET}"
        ff_pkg_install at >/dev/null 2>&1 || {
            echo -e "${C_RED}❌ Failed to install 'at'. Cannot schedule auto-expiry.${C_RESET}"
            return
        }
        systemctl enable atd &>/dev/null
        systemctl start atd &>/dev/null
    fi
    
    # Ensure atd is running
    if ! systemctl is-active --quiet atd; then
        systemctl start atd &>/dev/null
    fi
    
    echo -e "\n${C_CYAN}Select trial duration:${C_RESET}\n"
    printf "  ${C_GREEN}[ 1]${C_RESET} ⏱️  1 Hour\n"
    printf "  ${C_GREEN}[ 2]${C_RESET} ⏱️  2 Hours\n"
    printf "  ${C_GREEN}[ 3]${C_RESET} ⏱️  3 Hours\n"
    printf "  ${C_GREEN}[ 4]${C_RESET} ⏱️  6 Hours\n"
    printf "  ${C_GREEN}[ 5]${C_RESET} ⏱️  12 Hours\n"
    printf "  ${C_GREEN}[ 6]${C_RESET} 📅  1 Day\n"
    printf "  ${C_GREEN}[ 7]${C_RESET} 📅  3 Days\n"
    printf "  ${C_GREEN}[ 8]${C_RESET} ⚙️  Custom (enter hours)\n"
    echo -e "\n  ${C_RED}[ 0]${C_RESET} ↩️ Cancel"
    echo
    read -p "👉 Select duration: " dur_choice
    
    local duration_hours=0
    local duration_label=""
    case $dur_choice in
        1) duration_hours=1;   duration_label="1 Hour" ;;
        2) duration_hours=2;   duration_label="2 Hours" ;;
        3) duration_hours=3;   duration_label="3 Hours" ;;
        4) duration_hours=6;   duration_label="6 Hours" ;;
        5) duration_hours=12;  duration_label="12 Hours" ;;
        6) duration_hours=24;  duration_label="1 Day" ;;
        7) duration_hours=72;  duration_label="3 Days" ;;
        8) read -p "👉 Enter custom duration in hours: " custom_hours
           if ! [[ "$custom_hours" =~ ^[0-9]+$ ]] || [[ "$custom_hours" -lt 1 ]]; then
               echo -e "\n${C_RED}❌ Invalid number of hours.${C_RESET}"; return
           fi
           duration_hours=$custom_hours
           duration_label="$custom_hours Hours"
           ;;
        0) echo -e "\n${C_YELLOW}❌ Cancelled.${C_RESET}"; return ;;
        *) echo -e "\n${C_RED}❌ Invalid option.${C_RESET}"; return ;;
    esac
    
    # Username
    local rand_suffix=$(tr -dc 'a-z0-9' < /dev/urandom | head -c 5)
    local default_username="trial_${rand_suffix}"
    read -p "👤 Username [${default_username}]: " username
    username=${username:-$default_username}
    
    if id "$username" &>/dev/null || grep -q "^$username:" "$DB_FILE"; then
        echo -e "\n${C_RED}❌ Error: User '$username' already exists.${C_RESET}"; return
    fi
    
    # Password
    local password=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 8)
    read -p "🔑 Password [${password}]: " custom_pass
    password=${custom_pass:-$password}
    
    # Connection limit
    read -p "📶 Connection limit [1]: " limit
    limit=${limit:-1}
    if ! [[ "$limit" =~ ^[0-9]+$ ]]; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    
    # Bandwidth limit
    read -p "📦 Bandwidth limit in GB (0 = unlimited) [0]: " bandwidth_gb
    bandwidth_gb=${bandwidth_gb:-0}
    if ! [[ "$bandwidth_gb" =~ $BW_INPUT_RE ]]; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    bandwidth_gb=$(_bw_norm "$bandwidth_gb")
    
    # Calculate expiry
    local expire_date
    EXP_TS=$(( $(date +%s) + duration_hours * 3600 ))
    expire_date=$(eat_date_of "$EXP_TS")
    EXP_CHAGE=$(date -u -d "@$(( EXP_TS - 1 ))" +%Y-%m-%d)
    local expiry_timestamp
    expiry_timestamp=$(date -d "+${duration_hours} hours" '+%Y-%m-%d %H:%M:%S')
    
    # Create the system user
    ensure_visibleTech_system_group
    useradd -m -s /usr/sbin/nologin "$username"
    usermod -aG "$FF_USERS_GROUP" "$username" 2>/dev/null
    echo "$username:$password" | chpasswd
    chage -E "$EXP_CHAGE" "$username"
    echo "$username:$password:$expire_date:$limit:$bandwidth_gb:trial" >> "$DB_FILE"
    exact_set "$username" "$EXP_TS" "$expire_date"
    
    # Schedule auto-cleanup via 'at'
    echo "$TRIAL_CLEANUP_SCRIPT $username" | at now + ${duration_hours} hours 2>/dev/null
    
    local bw_display="Unlimited"
    if [[ "$bandwidth_gb" != "0" ]]; then bw_display="${bandwidth_gb} GB"; fi
    
    clear; show_banner
    echo -e "${C_GREEN}✅ Trial account created successfully!${C_RESET}\n"
    echo -e "${C_YELLOW}========================================${C_RESET}"
    echo -e "  ⏱️  ${C_BOLD}TRIAL ACCOUNT${C_RESET}"
    echo -e "${C_YELLOW}========================================${C_RESET}"
    echo -e "  - 👤 Username:          ${C_YELLOW}$username${C_RESET}"
    echo -e "  - 🔑 Password:          ${C_YELLOW}$password${C_RESET}"
    echo -e "  - ⏱️ Duration:          ${C_CYAN}$duration_label${C_RESET}"
    echo -e "  - 🕐 Auto-expires at:   ${C_RED}$expiry_timestamp${C_RESET}"
    echo -e "  - 📶 Connection Limit:  ${C_YELLOW}$limit${C_RESET}"
    echo -e "  - 📦 Bandwidth Limit:   ${C_YELLOW}$bw_display${C_RESET}"
    echo -e "${C_YELLOW}========================================${C_RESET}"
    echo -e "\n${C_DIM}The account will be automatically deleted when the trial expires.${C_RESET}"
    
    # Auto-ask for config generation
    echo
    read -p "👉 Generate client config for this trial user? (y/n): " gen_conf
    if [[ "$gen_conf" == "y" || "$gen_conf" == "Y" ]]; then
        generate_client_config "$username" "$password"
    fi
    
    invalidate_banner_cache
    refresh_dynamic_banner_routing_if_enabled
}

view_user_bandwidth() {
    _select_user_interface "--- 📊 View User Bandwidth ---"
    local u=$SELECTED_USER
    if [[ "$u" == "NO_USERS" || -z "$u" ]]; then return; fi
    
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 📊 Bandwidth Details: ${C_YELLOW}$u${C_PURPLE} ---${C_RESET}\n"
    
    local line; line=$(grep "^$u:" "$DB_FILE")
    local _u _p _e _l bandwidth_gb
    IFS=: read -r _u _p _e _l bandwidth_gb _ <<< "$line"
    [[ -z "$bandwidth_gb" ]] && bandwidth_gb="0"
    
    local used_bytes=0
    if [[ -f "$BANDWIDTH_DIR/${u}.usage" ]]; then
        read -r used_bytes < "$BANDWIDTH_DIR/${u}.usage" 2>/dev/null || used_bytes=0
        [[ -z "$used_bytes" ]] && used_bytes=0
    fi
    
    local used_mb; used_mb=$(awk "BEGIN {printf \"%.2f\", $used_bytes / 1048576}")
    local used_gb; used_gb=$(awk "BEGIN {printf \"%.3f\", $used_bytes / 1073741824}")
    
    echo -e "  ${C_CYAN}Data Used:${C_RESET}        ${C_WHITE}${used_gb} GB${C_RESET} (${used_mb} MB)"
    
    if [[ "$bandwidth_gb" == "0" ]]; then
        echo -e "  ${C_CYAN}Bandwidth Limit:${C_RESET}  ${C_GREEN}Unlimited${C_RESET}"
        echo -e "  ${C_CYAN}Status:${C_RESET}           ${C_GREEN}No quota restrictions${C_RESET}"
    else
        local quota_bytes; quota_bytes=$(awk "BEGIN {printf \"%.0f\", $bandwidth_gb * 1073741824}")
        local percentage; percentage=$(awk "BEGIN {printf \"%.1f\", ($used_bytes / $quota_bytes) * 100}")
        local remaining_bytes; remaining_bytes=$((quota_bytes - used_bytes))
        if [[ "$remaining_bytes" -lt 0 ]]; then remaining_bytes=0; fi
        local remaining_gb; remaining_gb=$(awk "BEGIN {printf \"%.3f\", $remaining_bytes / 1073741824}")
        
        echo -e "  ${C_CYAN}Bandwidth Limit:${C_RESET}  ${C_YELLOW}${bandwidth_gb} GB${C_RESET}"
        echo -e "  ${C_CYAN}Remaining:${C_RESET}        ${C_WHITE}${remaining_gb} GB${C_RESET}"
        echo -e "  ${C_CYAN}Usage:${C_RESET}            ${C_WHITE}${percentage}%${C_RESET}"
        
        # Progress bar
        local bar_width=30
        local filled; filled=$(awk "BEGIN {printf \"%.0f\", ($percentage / 100) * $bar_width}")
        if [[ "$filled" -gt "$bar_width" ]]; then filled=$bar_width; fi
        local empty=$((bar_width - filled))
        local bar_color="$C_GREEN"
        if (( $(awk "BEGIN {print ($percentage > 80)}" ) )); then bar_color="$C_RED"
        elif (( $(awk "BEGIN {print ($percentage > 50)}" ) )); then bar_color="$C_YELLOW"
        fi
        printf "  ${C_CYAN}Progress:${C_RESET}         ${bar_color}["
        for ((i=0; i<filled; i++)); do printf "█"; done
        for ((i=0; i<empty; i++)); do printf "░"; done
        printf "]${C_RESET} ${percentage}%%\n"
        
        if [[ "$used_bytes" -ge "$quota_bytes" ]]; then
            echo -e "\n  ${C_RED}⚠️ USER HAS EXCEEDED BANDWIDTH QUOTA — ACCOUNT LOCKED${C_RESET}"
        fi
    fi
}

bulk_create_users() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 👥 Bulk Create Users ---${C_RESET}"
    
    read -p "👉 Enter username prefix (e.g., 'user'): " prefix
    if [[ -z "$prefix" ]]; then echo -e "\n${C_RED}❌ Prefix cannot be empty.${C_RESET}"; return; fi
    
    read -p "🔢 How many users to create? " count
    if ! [[ "$count" =~ ^[0-9]+$ ]] || [[ "$count" -lt 1 ]] || [[ "$count" -gt 100 ]]; then
        echo -e "\n${C_RED}❌ Invalid count (1-100).${C_RESET}"; return
    fi
    
    read -p "🗓️ Account duration (in days) [30]: " days
    days=${days:-30}
    if ! [[ "$days" =~ ^[0-9]+$ ]]; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    
    read -p "📶 Connection limit per user [1]: " limit
    limit=${limit:-1}
    if ! [[ "$limit" =~ ^[0-9]+$ ]]; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    
    read -p "📦 Bandwidth limit in GB per user (0 = unlimited) [0]: " bandwidth_gb
    bandwidth_gb=${bandwidth_gb:-0}
    if ! [[ "$bandwidth_gb" =~ $BW_INPUT_RE ]]; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    bandwidth_gb=$(_bw_norm "$bandwidth_gb")
    
    read -p "📦 DAILY bandwidth limit in GB per user (0 = unlimited) [0]: " daily_bandwidth_gb
    daily_bandwidth_gb=${daily_bandwidth_gb:-0}
    if ! [[ "$daily_bandwidth_gb" =~ $BW_INPUT_RE ]]; then echo -e "\n${C_RED}❌ Invalid number.${C_RESET}"; return; fi
    daily_bandwidth_gb=$(_bw_norm "$daily_bandwidth_gb")
    
    local expire_date
    ask_expiry_type; exp_resolve "$days"; expire_date=$EXP_DATE
    local bw_display="Unlimited"; [[ "$bandwidth_gb" != "0" ]] && bw_display="${bandwidth_gb} GB"
    local daily_bw_display="Unlimited"; [[ "$daily_bandwidth_gb" != "0" ]] && daily_bw_display="${daily_bandwidth_gb} GB/day"
    ensure_visibleTech_system_group
    
    echo -e "\n${C_BLUE}⚙️ Creating $count users with prefix '${prefix}'...${C_RESET}\n"
    echo -e "${C_YELLOW}================================================================${C_RESET}"
    printf "${C_BOLD}${C_WHITE}%-20s | %-15s | %-12s${C_RESET}\n" "USERNAME" "PASSWORD" "EXPIRES"
    echo -e "${C_YELLOW}----------------------------------------------------------------${C_RESET}"
    
    local created=0
    for ((i=1; i<=count; i++)); do
        local username="${prefix}${i}"
        if id "$username" &>/dev/null || grep -q "^$username:" "$DB_FILE"; then
            echo -e "${C_RED}  ⚠️ Skipping '$username' — already exists${C_RESET}"
            continue
        fi
        local password=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 8)
        useradd -m -s /usr/sbin/nologin "$username"
        usermod -aG "$FF_USERS_GROUP" "$username" 2>/dev/null
        echo "$username:$password" | chpasswd
        chage -E "$EXP_CHAGE" "$username"
        echo "$username:$password:$expire_date:$limit:$bandwidth_gb:$daily_bandwidth_gb:bulk" >> "$DB_FILE"
        exact_set "$username" "$EXP_TS" "$expire_date"
        printf "  ${C_GREEN}%-20s${C_RESET} | ${C_YELLOW}%-15s${C_RESET} | ${C_CYAN}%-12s${C_RESET}\n" "$username" "$password" "$expire_date"
        created=$((created + 1))
    done
    
    echo -e "${C_YELLOW}================================================================${C_RESET}"
    echo -e "\n${C_GREEN}✅ Created $created users. Conn Limit: ${limit} | Total BW: ${bw_display} | Daily BW: ${daily_bw_display}${C_RESET}"
    
    invalidate_banner_cache
    refresh_dynamic_banner_routing_if_enabled
}

generate_client_config() {
    local user=$1
    local pass=$2
    
    local host_ip=$(curl -s -4 icanhazip.com)
    local host_domain
    host_domain=$(detect_preferred_host)
    [[ -z "$host_domain" ]] && host_domain="$host_ip"

    echo -e "\n${C_BOLD}${C_PURPLE}--- 📱 Client Connection Configuration ---${C_RESET}"
    echo -e "${C_CYAN}Copy the details below to your clipboard:${C_RESET}\n"

    echo -e "${C_YELLOW}========================================${C_RESET}"
    echo -e "👤 ${C_BOLD}User Details${C_RESET}"
    echo -e "   • Username: ${C_WHITE}$user${C_RESET}"
    echo -e "   • Password: ${C_WHITE}$pass${C_RESET}"
    echo -e "   • Host/IP : ${C_WHITE}$host_domain${C_RESET}"
    echo -e "${C_YELLOW}========================================${C_RESET}"
    
    # 1. SSH Direct
    echo -e "\n🔹 ${C_BOLD}SSH Direct${C_RESET}:"
    echo -e "   • Host: $host_domain"
    echo -e "   • Port: 22"
    echo -e "   • payload: (Standard SSH)"

    # 2. WebSocket / Stunnel
    print_tunnel_endpoints "$host_domain"

    # 3. UDP Custom
    if systemctl is-active --quiet udp-custom; then
        echo -e "\n🔹 ${C_BOLD}UDP Custom${C_RESET}:"
        echo -e "   • IP: $host_ip (Must use numeric IP)"
        echo -e "   • Port: 1-65535 (Exclude 53, 5300)"
        echo -e "   • Obfs: (None/Plain)"
    fi

    # 4. DNSTT (FastDns Moded)
    if systemctl is-active --quiet server-sldns; then
        echo -e "\n🔹 ${C_BOLD}DNSTT (FastDns)${C_RESET}:"
        echo -e "   • Nameserver: $(fastdns_main_domain)"
        local _xd
        while read -r _xd; do
            [[ -n "$_xd" ]] && echo -e "   • Extra Nameserver: $_xd"
        done < <(fastdns_extra_domains)
        echo -e "   • PubKey: $(fastdns_pubkey)"
        echo -e "   • DNS IP: 1.1.1.1 / 8.8.8.8"
    fi
    
    # 4b. V2Ray (Xray)
    if systemctl is-active --quiet ff-xray; then
        echo -e "\n🔹 ${C_BOLD}V2Ray (Xray: VMess / VLESS / Trojan / Shadowsocks)${C_RESET}:"
        echo -e "   • Domain: $(v2 get domain)"
        echo -e "   • TLS port: $(v2 get tls_port) (WS + gRPC)   Non-TLS port: $(v2 get http_port) (WS)"
        echo -e "   • Paths: /vmess  /vless  /trojan-ws  /ss-ws   gRPC: vmess-grpc  vless-grpc  trojan-grpc  ss-grpc"
        echo -e "   • Links per account: Main Menu > V2Ray (Xray) Manager"
    fi

    # 5. ZiVPN
    if systemctl is-active --quiet zivpn; then
        echo -e "\n🔹 ${C_BOLD}ZiVPN${C_RESET}:"
        echo -e "   • UDP Port: 5667"
        echo -e "   • Forwarded Ports: 6000-19999"
    fi
    
    echo -e "${C_YELLOW}========================================${C_RESET}"

}

client_config_menu() {
    _select_user_interface "--- 📱 Generate Client Config ---"
    local u=$SELECTED_USER
    if [[ "$u" == "NO_USERS" || -z "$u" ]]; then return; fi
    
    # We need to find the password. It's in the DB.
    local pass=$(grep "^$u:" "$DB_FILE" | cut -d: -f2)
    generate_client_config "$u" "$pass"
}

format_rate_from_kbps() {
    local kbps=${1:-0}
    if (( kbps >= 1024 )); then
        printf "%d.%02d MB/s" $((kbps / 1024)) $((((kbps % 1024) * 100) / 1024))
    else
        printf "%d KB/s" "$kbps"
    fi
}

# Lightweight Bash Monitor (No vnStat required)
simple_live_monitor() {
    local iface=$1
    local rx_file="/sys/class/net/$iface/statistics/rx_bytes"
    local tx_file="/sys/class/net/$iface/statistics/tx_bytes"
    local interval=2
    local stop_monitor=0
    local rx1 tx1 rx2 tx2 rx_diff tx_diff rx_kbs tx_kbs rx_fmt tx_fmt

    if [[ -z "$iface" || ! -r "$rx_file" || ! -r "$tx_file" ]]; then
        echo -e "\n${C_RED}❌ Could not read interface statistics for '${iface:-unknown}'.${C_RESET}"
        return
    fi

    echo -e "\n${C_BLUE}⚡ Starting Lightweight Traffic Monitor for $iface...${C_RESET}"
    echo -e "${C_DIM}Press [Ctrl+C] to stop.${C_RESET}\n"

    read -r rx1 < "$rx_file"
    read -r tx1 < "$tx_file"

    printf "%-15s | %-15s\n" "⬇️ Download" "⬆️ Upload"
    echo "-----------------------------------"

    trap 'stop_monitor=1' INT TERM
    while (( ! stop_monitor )); do
        sleep "$interval"
        read -r rx2 < "$rx_file" || break
        read -r tx2 < "$tx_file" || break

        rx_diff=$((rx2 - rx1))
        tx_diff=$((tx2 - tx1))
        (( rx_diff < 0 )) && rx_diff=0
        (( tx_diff < 0 )) && tx_diff=0

        rx_kbs=$((rx_diff / 1024 / interval))
        tx_kbs=$((tx_diff / 1024 / interval))
        rx_fmt=$(format_rate_from_kbps "$rx_kbs")
        tx_fmt=$(format_rate_from_kbps "$tx_kbs")

        printf "\r%-15s | %-15s" "$rx_fmt" "$tx_fmt"

        rx1=$rx2
        tx1=$tx2
    done
    trap - INT TERM
    echo
}

traffic_monitor_menu() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 📈 Network Traffic Monitor ---${C_RESET}"
    
    # Find active interface
    local iface=$(ip -4 route ls | grep default | grep -Po '(?<=dev )(\S+)' | head -1)
    
    echo -e "\nInterface: ${C_CYAN}${iface}${C_RESET}"
    
    echo -e "\n${C_BOLD}Select a monitoring option:${C_RESET}\n"
    printf "  ${C_CHOICE}[ 1]${C_RESET} %-40s\n" "⚡ Live Monitor ${C_DIM}(Lightweight, No Install)${C_RESET}"
    printf "  ${C_CHOICE}[ 2]${C_RESET} %-40s\n" "📊 View Total Traffic Since Boot"
    printf "  ${C_CHOICE}[ 3]${C_RESET} %-40s\n" "📅 Daily/Monthly Logs ${C_DIM}(Requires vnStat)${C_RESET}"
    
    echo -e "\n  ${C_WARN}[ 0]${C_RESET} ↩️ Return"
    echo
    read -p "👉 Enter choice: " t_choice
    case $t_choice in
        1) 
           simple_live_monitor "$iface"
           ;;
        2)
            local rx_total=$(cat /sys/class/net/$iface/statistics/rx_bytes)
            local tx_total=$(cat /sys/class/net/$iface/statistics/tx_bytes)
            local rx_mb=$((rx_total / 1024 / 1024))
            local tx_mb=$((tx_total / 1024 / 1024))
            echo -e "\n${C_BLUE}📊 Total Traffic (Since Boot):${C_RESET}"
            echo -e "   ⬇️ Download: ${C_WHITE}${rx_mb} MB${C_RESET}"
            echo -e "   ⬆️ Upload:   ${C_WHITE}${tx_mb} MB${C_RESET}"
            press_enter
            ;;
        3) 
           # vnStat Logic
           if ! command -v vnstat &> /dev/null; then
               echo -e "\n${C_YELLOW}⚠️ vnStat is not installed.${C_RESET}"
               echo -e "   This tool provides persistent history (Daily/Monthly reports)."
               echo -e "   It is lightweight but requires installation."
               read -p "👉 Install vnStat now? (y/n): " confirm
                if [[ "$confirm" == "y" || "$confirm" == "Y" ]]; then
                     echo -e "\n${C_BLUE}📦 Installing vnStat...${C_RESET}"
                     ff_pkg_install vnstat >/dev/null 2>&1 || {
                         echo -e "${C_RED}❌ Failed to install vnStat.${C_RESET}"
                         sleep 1
                         return
                     }
                     systemctl enable vnstat >/dev/null 2>&1
                     systemctl restart vnstat >/dev/null 2>&1
                    local default_iface=$(ip -4 route ls | grep default | grep -Po '(?<=dev )(\S+)' | head -1)
                    vnstat --add -i "$default_iface" >/dev/null 2>&1
                    echo -e "${C_GREEN}✅ Installed.${C_RESET}"
                    sleep 1
               else
                    return
               fi
           fi
           echo
           vnstat -i "$iface"
           echo -e "\n${C_DIM}Run 'vnstat -d' or 'vnstat -m' manually for specific views.${C_RESET}"
           press_enter
           ;;
        *) return ;;
    esac
}

torrent_block_menu() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🚫 Torrent Blocking (Anti-Torrent) ---${C_RESET}"
    
    # Check status
    local torrent_status="${C_STATUS_I}Disabled${C_RESET}"
    if iptables -L FORWARD | grep -q "ipp2p"; then
         torrent_status="${C_STATUS_A}Enabled${C_RESET}"
    elif iptables -L OUTPUT | grep -q "BitTorrent"; then
         # Fallback check for string matching
         torrent_status="${C_STATUS_A}Enabled${C_RESET}"
    fi
    
    echo -e "\n${C_WHITE}Current Status: ${torrent_status}${C_RESET}"
    echo -e "${C_DIM}This feature uses iptables string matching to block common torrent keywords.${C_RESET}"
    
    echo -e "\n${C_BOLD}Select an action:${C_RESET}\n"
    printf "  ${C_CHOICE}[ 1]${C_RESET} %-40s\n" "🔒 Enable Torrent Blocking"
    printf "  ${C_CHOICE}[ 2]${C_RESET} %-40s\n" "🔓 Disable Torrent Blocking"
    echo -e "\n  ${C_WARN}[ 0]${C_RESET} ↩️ Return"
    echo
    read -p "👉 Enter choice: " b_choice
    
    case $b_choice in
        1)
            echo -e "\n${C_BLUE}🛡️ Applying Anti-Torrent rules...${C_RESET}"
            # Clean old rules first to avoid duplicates
            _flush_torrent_rules
            
            # Block Common Torrent Ports/Keywords
            # String matching using iptables extension
            iptables -A FORWARD -m string --string "BitTorrent" --algo bm -j DROP
            iptables -A FORWARD -m string --string "BitTorrent protocol" --algo bm -j DROP
            iptables -A FORWARD -m string --string "peer_id=" --algo bm -j DROP
            iptables -A FORWARD -m string --string ".torrent" --algo bm -j DROP
            iptables -A FORWARD -m string --string "announce.php?passkey=" --algo bm -j DROP
            iptables -A FORWARD -m string --string "torrent" --algo bm -j DROP
            iptables -A FORWARD -m string --string "info_hash" --algo bm -j DROP
            iptables -A FORWARD -m string --string "get_peers" --algo bm -j DROP
            iptables -A FORWARD -m string --string "find_node" --algo bm -j DROP
            
            # Same for OUTPUT to be safe
            iptables -A OUTPUT -m string --string "BitTorrent" --algo bm -j DROP
            iptables -A OUTPUT -m string --string "BitTorrent protocol" --algo bm -j DROP
            iptables -A OUTPUT -m string --string "peer_id=" --algo bm -j DROP
            iptables -A OUTPUT -m string --string ".torrent" --algo bm -j DROP
            iptables -A OUTPUT -m string --string "announce.php?passkey=" --algo bm -j DROP
            iptables -A OUTPUT -m string --string "torrent" --algo bm -j DROP
            iptables -A OUTPUT -m string --string "info_hash" --algo bm -j DROP
            iptables -A OUTPUT -m string --string "get_peers" --algo bm -j DROP
            iptables -A OUTPUT -m string --string "find_node" --algo bm -j DROP
            
            # Attempt to save if iptables-persistent exists
            if ff_pkg_is_installed iptables-persistent &>/dev/null; then
                netfilter-persistent save &>/dev/null
            fi
            
            echo -e "${C_GREEN}✅ Torrent Blocking Enabled.${C_RESET}"
            press_enter
            ;;
        2)
            echo -e "\n${C_BLUE}🔓 Removing Anti-Torrent rules...${C_RESET}"
            _flush_torrent_rules
            if ff_pkg_is_installed iptables-persistent &>/dev/null; then
                netfilter-persistent save &>/dev/null
            fi
            echo -e "${C_GREEN}✅ Torrent Blocking Disabled.${C_RESET}"
            press_enter
            ;;
        *) return ;;
    esac
}

_flush_torrent_rules() {
    # Helper to remove rules containing specific strings
    # This is a bit brute-force but effective for this script's scope
    iptables -D FORWARD -m string --string "BitTorrent" --algo bm -j DROP 2>/dev/null
    iptables -D FORWARD -m string --string "BitTorrent protocol" --algo bm -j DROP 2>/dev/null
    iptables -D FORWARD -m string --string "peer_id=" --algo bm -j DROP 2>/dev/null
    iptables -D FORWARD -m string --string ".torrent" --algo bm -j DROP 2>/dev/null
    iptables -D FORWARD -m string --string "announce.php?passkey=" --algo bm -j DROP 2>/dev/null
    iptables -D FORWARD -m string --string "torrent" --algo bm -j DROP 2>/dev/null
    iptables -D FORWARD -m string --string "info_hash" --algo bm -j DROP 2>/dev/null
    iptables -D FORWARD -m string --string "get_peers" --algo bm -j DROP 2>/dev/null
    iptables -D FORWARD -m string --string "find_node" --algo bm -j DROP 2>/dev/null

    iptables -D OUTPUT -m string --string "BitTorrent" --algo bm -j DROP 2>/dev/null
    iptables -D OUTPUT -m string --string "BitTorrent protocol" --algo bm -j DROP 2>/dev/null
    iptables -D OUTPUT -m string --string "peer_id=" --algo bm -j DROP 2>/dev/null
    iptables -D OUTPUT -m string --string ".torrent" --algo bm -j DROP 2>/dev/null
    iptables -D OUTPUT -m string --string "announce.php?passkey=" --algo bm -j DROP 2>/dev/null
    iptables -D OUTPUT -m string --string "torrent" --algo bm -j DROP 2>/dev/null
    iptables -D OUTPUT -m string --string "info_hash" --algo bm -j DROP 2>/dev/null
    iptables -D OUTPUT -m string --string "get_peers" --algo bm -j DROP 2>/dev/null
    iptables -D OUTPUT -m string --string "find_node" --algo bm -j DROP 2>/dev/null
}

# ---------------------------------------------------------------------------
# Admin message (SSH: dynamic banner below "file zilizo connect"; V2Ray: client usage page)
#   - per-user message:  $ADMIN_MSG_DIR/<user>.txt
#   - global message:    $ADMIN_MSG_GLOBAL
#   A per-user message overrides the global one for that user.
#   Messages stay until you change or remove them.
# ---------------------------------------------------------------------------
_admin_msg_prepare() {
    mkdir -p "$ADMIN_MSG_DIR"
    chmod 755 "$ADMIN_MSG_DIR" 2>/dev/null
    # Make sure the running limiter knows how to show admin messages
    if ! grep -q "admin_message_global" "$LIMITER_SCRIPT" 2>/dev/null; then
        echo -e "${C_DIM}Updating banner worker for admin messages...${C_RESET}"
        setup_limiter_service >/dev/null 2>&1
    fi
    if ! is_dynamic_ssh_banner_enabled; then
        echo -e "\n${C_YELLOW}⚠️ Dynamic Account Banner is not enabled, so admin messages will not show yet.${C_RESET}"
        read -r -p "👉 Enable it now? (y/n): " en_dyn
        if [[ "$en_dyn" == "y" || "$en_dyn" == "Y" ]]; then
            setup_ssh_login_info && echo -e "${C_GREEN}✅ Dynamic account banner enabled.${C_RESET}"
        fi
    fi
}

_admin_msg_read_input() {
    # Sets ADMIN_MSG_INPUT (single line, max 300 chars, control chars removed)
    # $1 = optional hint shown under the prompt (default: SSH banner look)
    ADMIN_MSG_INPUT=""
    local raw hint="${1:-It will show as black text on a white background.}"
    echo -e "${C_DIM}Type the message (one line, max 300 characters). ${hint}${C_RESET}"
    if ! read -r -p "👉 Admin message: " raw; then
        echo; return 1
    fi
    raw=$(printf '%s' "$raw" | tr -d '\000-\037\177')
    raw="${raw:0:300}"
    if [[ -z "${raw//[[:space:]]/}" ]]; then
        echo -e "${C_YELLOW}ℹ️ Empty message, nothing saved.${C_RESET}"
        return 1
    fi
    ADMIN_MSG_INPUT="$raw"
    return 0
}

_admin_msg_apply() {
    # Banner worker rewrites banners every ~10s; no restart needed.
    invalidate_banner_cache 2>/dev/null
    echo -e "${C_DIM}Banner will update within ~10 seconds. Users see it on their next SSH connection.${C_RESET}"
}

admin_msg_set_global() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 📢 Admin Message for ALL Users ---${C_RESET}\n"
    _admin_msg_prepare
    if [[ -s "$ADMIN_MSG_GLOBAL" ]]; then
        echo -e "\n${C_CYAN}Current global message:${C_RESET} $(cat "$ADMIN_MSG_GLOBAL")\n"
    fi
    echo -e "${C_DIM}Note: users that have their own message will keep seeing their own.${C_RESET}\n"
    if _admin_msg_read_input; then
        printf '%s\n' "$ADMIN_MSG_INPUT" > "$ADMIN_MSG_GLOBAL"
        chmod 644 "$ADMIN_MSG_GLOBAL"
        echo -e "\n${C_GREEN}✅ Global admin message saved.${C_RESET}"
        _admin_msg_apply
    fi
    press_enter
}

admin_msg_set_user() {
    _select_user_interface "--- 📢 Admin Message for a Specific User ---"
    local u="$SELECTED_USER"
    if [[ -z "$u" || "$u" == "NO_USERS" ]]; then
        [[ "$u" == "NO_USERS" ]] && press_enter
        return
    fi
    echo
    _admin_msg_prepare
    if [[ -s "$ADMIN_MSG_DIR/${u}.txt" ]]; then
        echo -e "\n${C_CYAN}Current message for '$u':${C_RESET} $(cat "$ADMIN_MSG_DIR/${u}.txt")\n"
    fi
    echo -e "${C_BOLD}Message for user: ${C_YELLOW}$u${C_RESET}"
    if _admin_msg_read_input; then
        printf '%s\n' "$ADMIN_MSG_INPUT" > "$ADMIN_MSG_DIR/${u}.txt"
        chmod 644 "$ADMIN_MSG_DIR/${u}.txt"
        echo -e "\n${C_GREEN}✅ Admin message saved for '$u'.${C_RESET}"
        _admin_msg_apply
    fi
    press_enter
}

admin_msg_set_v2user() {
    clear; show_banner
    if ! v2ray_installed; then
        echo -e "\n${C_YELLOW}ℹ️ V2Ray is not installed, so there are no V2Ray accounts.${C_RESET}"
        press_enter; return
    fi
    _v2_pick_user "" "--- 📢 Admin Message for a Specific V2Ray User ---"
    local u="$V2_SELECTED"
    if [[ -z "$u" || "$u" == "NO_USERS" ]]; then
        [[ "$u" == "NO_USERS" ]] && press_enter
        return
    fi
    mkdir -p "$ADMIN_MSG_DIR"; chmod 755 "$ADMIN_MSG_DIR" 2>/dev/null
    echo
    if [[ -s "$ADMIN_MSG_DIR/${u}.txt" ]]; then
        echo -e "${C_CYAN}Current message for '$u':${C_RESET} $(cat "$ADMIN_MSG_DIR/${u}.txt")\n"
    fi
    echo -e "${C_BOLD}Message for V2Ray user: ${C_YELLOW}$u${C_RESET}"
    if _admin_msg_read_input "It appears on the client's usage page and in his V2Ray app."; then
        printf '%s\n' "$ADMIN_MSG_INPUT" > "$ADMIN_MSG_DIR/${u}.txt"
        chmod 644 "$ADMIN_MSG_DIR/${u}.txt"
        echo -e "\n${C_GREEN}✅ Admin message saved for V2Ray user '$u'.${C_RESET}"
        echo -e "${C_DIM}The client sees it on his usage link within a few seconds (the page refreshes itself).${C_RESET}"
        if [[ -f "$DB_FILE" ]] && grep -q "^${u}:" "$DB_FILE" 2>/dev/null; then
            echo -e "${C_YELLOW}⚠️ An SSH user with the same name exists; he will see this message in his SSH banner too.${C_RESET}"
        fi
    fi
    press_enter
}

admin_msg_remove_v2user() {
    clear; show_banner
    if ! v2ray_installed; then
        echo -e "\n${C_YELLOW}ℹ️ V2Ray is not installed, so there are no V2Ray accounts.${C_RESET}"
        press_enter; return
    fi
    _v2_pick_user "" "--- 🗑️ Remove Admin Message of a V2Ray User ---"
    local u="$V2_SELECTED"
    if [[ -z "$u" || "$u" == "NO_USERS" ]]; then
        [[ "$u" == "NO_USERS" ]] && press_enter
        return
    fi
    if [[ -f "$ADMIN_MSG_DIR/${u}.txt" ]]; then
        rm -f "$ADMIN_MSG_DIR/${u}.txt"
        echo -e "\n${C_GREEN}✅ Admin message removed for V2Ray user '$u'.${C_RESET}"
    else
        echo -e "\n${C_YELLOW}ℹ️ '$u' has no personal admin message.${C_RESET}"
    fi
    press_enter
}

admin_msg_view_all() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 👁️ Admin Messages ---${C_RESET}\n"
    if [[ -s "$ADMIN_MSG_GLOBAL" ]]; then
        echo -e "${C_CYAN}ALL users:${C_RESET} $(cat "$ADMIN_MSG_GLOBAL")"
    else
        echo -e "${C_DIM}ALL users: (no global message)${C_RESET}"
    fi
    echo
    local f u found=false kind
    local -A v2names=()
    if v2ray_installed; then
        local _row _n
        while IFS= read -r _row; do _n="${_row%%|*}"; [[ -n "$_n" ]] && v2names["$_n"]=1; done < <(v2 names 2>/dev/null)
    fi
    for f in "$ADMIN_MSG_DIR"/*.txt; do
        [[ -s "$f" ]] || continue
        found=true
        u=$(basename "$f" .txt)
        kind=""
        [[ -n "${v2names[$u]:-}" ]] && kind=" ${C_CYAN}[V2Ray]${C_RESET}"
        echo -e "${C_YELLOW}$u${C_RESET}${kind}: $(cat "$f")"
    done
    $found || echo -e "${C_DIM}No per-user messages set.${C_RESET}"
    press_enter
}

admin_msg_remove_user() {
    _select_user_interface "--- 🗑️ Remove Admin Message of a User ---"
    local u="$SELECTED_USER"
    if [[ -z "$u" || "$u" == "NO_USERS" ]]; then
        [[ "$u" == "NO_USERS" ]] && press_enter
        return
    fi
    if [[ -f "$ADMIN_MSG_DIR/${u}.txt" ]]; then
        rm -f "$ADMIN_MSG_DIR/${u}.txt"
        echo -e "\n${C_GREEN}✅ Admin message removed for '$u'.${C_RESET}"
        _admin_msg_apply
    else
        echo -e "\n${C_YELLOW}ℹ️ '$u' has no personal admin message.${C_RESET}"
    fi
    press_enter
}

admin_msg_remove_global() {
    if [[ -f "$ADMIN_MSG_GLOBAL" ]]; then
        rm -f "$ADMIN_MSG_GLOBAL"
        echo -e "\n${C_GREEN}✅ Global admin message removed.${C_RESET}"
        _admin_msg_apply
    else
        echo -e "\n${C_YELLOW}ℹ️ No global admin message is set.${C_RESET}"
    fi
    press_enter
}

admin_msg_remove_all() {
    read -r -p "👉 Remove ALL admin messages (global + every user)? (y/n): " c
    if [[ "$c" == "y" || "$c" == "Y" ]]; then
        rm -f "$ADMIN_MSG_GLOBAL"
        rm -f "$ADMIN_MSG_DIR"/*.txt 2>/dev/null
        echo -e "\n${C_GREEN}✅ All admin messages removed.${C_RESET}"
        _admin_msg_apply
    else
        echo -e "\n${C_YELLOW}❌ Cancelled.${C_RESET}"
    fi
    press_enter
}

admin_message_menu() {
    while true; do
        show_banner
        local g_state="${C_STATUS_I}not set${C_RESET}"
        [[ -s "$ADMIN_MSG_GLOBAL" ]] && g_state="${C_STATUS_A}set${C_RESET}"
        local n_users=0 f
        for f in "$ADMIN_MSG_DIR"/*.txt; do [[ -s "$f" ]] && ((n_users++)); done
        echo -e "\n   ${C_TITLE}═════════════════[ ${C_BOLD}📢 ADMIN MESSAGE${C_RESET}${C_TITLE} ]═════════════════${C_RESET}"
        echo -e "   Global message: ${g_state}   |   Users with own message: ${C_YELLOW}${n_users}${C_RESET}"
        echo -e "${C_DIM}SSH users: shows below 'file zilizo connect' in the dynamic banner. V2Ray users: shows on their usage page. A user's own message overrides the global one. Messages stay until you change them.${C_RESET}"
        printf "     ${C_CHOICE}[ 1]${C_RESET} %-40s\n" "📢 Set message for ALL users"
        printf "     ${C_CHOICE}[ 2]${C_RESET} %-40s\n" "👤 Set message for a specific SSH user"
        printf "     ${C_CHOICE}[ 3]${C_RESET} %-40s\n" "🦅 Set message for a specific V2Ray user"
        printf "     ${C_CHOICE}[ 4]${C_RESET} %-40s\n" "👁️ View all admin messages"
        printf "     ${C_DANGER}[ 5]${C_RESET} %-40s\n" "🗑️ Remove an SSH user's message"
        printf "     ${C_DANGER}[ 6]${C_RESET} %-40s\n" "🗑️ Remove a V2Ray user's message"
        printf "     ${C_DANGER}[ 7]${C_RESET} %-40s\n" "🗑️ Remove the global message"
        printf "     ${C_DANGER}[ 8]${C_RESET} %-40s\n" "🧹 Remove ALL admin messages"
        echo -e "   ${C_DIM}~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~${C_RESET}"
        echo -e "     ${C_WARN}[ 0]${C_RESET} ↩️ Return"
        echo
        if ! read -r -p "$(echo -e ${C_PROMPT}"👉 Select an option: "${C_RESET})" a_choice; then
            echo
            return
        fi
        case $a_choice in
            1) admin_msg_set_global ;;
            2) admin_msg_set_user ;;
            3) admin_msg_set_v2user ;;
            4) admin_msg_view_all ;;
            5) admin_msg_remove_user ;;
            6) admin_msg_remove_v2user ;;
            7) admin_msg_remove_global ;;
            8) admin_msg_remove_all ;;
            0) return ;;
            *) echo -e "\n${C_RED}❌ Invalid option.${C_RESET}" && sleep 1 ;;
        esac
    done
}

ssh_banner_menu() {
    while true; do
        show_banner
        local banner_mode
        local banner_status
        banner_mode=$(get_ssh_banner_mode)
        case "$banner_mode" in
            dynamic) banner_status="${C_STATUS_A}Dynamic${C_RESET}" ;;
            static) banner_status="${C_STATUS_A}Static${C_RESET}" ;;
            *) banner_status="${C_STATUS_I}Disabled${C_RESET}" ;;
        esac

        echo -e "\n   ${C_TITLE}═════════════════[ ${C_BOLD}🎨 SSH BANNER MODE: ${banner_status} ${C_RESET}${C_TITLE}]═════════════════${C_RESET}"
        echo -e "${C_DIM}Static mode uses 'Banner $SSH_BANNER_FILE'. Dynamic mode shows per-user account info.${C_RESET}"
        printf "     ${C_CHOICE}[ 1]${C_RESET} %-40s\n" "✨ Enable Dynamic Account Banner"
        printf "     ${C_CHOICE}[ 2]${C_RESET} %-40s\n" "📋 Paste or Replace Static Banner"
        printf "     ${C_CHOICE}[ 3]${C_RESET} %-40s\n" "👁️ View Current Static Banner"
        printf "     ${C_CHOICE}[ 4]${C_RESET} %-40s\n" "📝 Preview Dynamic Banner"
        printf "     ${C_CHOICE}[ 5]${C_RESET} %-40s\n" "📢 Admin Message (all / per user)"
        printf "     ${C_DANGER}[ 6]${C_RESET} %-40s\n" "🗑️ Disable All SSH Banners"
        echo -e "   ${C_DIM}~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~${C_RESET}"
        echo -e "     ${C_WARN}[ 0]${C_RESET} ↩️ Return"
        echo
        if ! read -r -p "$(echo -e ${C_PROMPT}"👉 Select an option: "${C_RESET})" choice; then
            echo
            return
        fi
        case $choice in
            1)
                if setup_ssh_login_info; then
                    echo -e "\n${C_GREEN}✅ Dynamic account banner enabled.${C_RESET}"
                    echo -e "${C_DIM}Users will now see their account info banner instead of the static banner.${C_RESET}"
                fi
                press_enter
                ;;
            2) set_ssh_banner_paste ;;
            3) view_ssh_banner ;;
            4) preview_dynamic_ssh_banner ;;
            5) admin_message_menu ;;
            6) remove_ssh_banner ;;
            0) return ;;
            *) echo -e "\n${C_RED}❌ Invalid option.${C_RESET}" && sleep 1 ;;
        esac
    done
}

auto_reboot_menu() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 🔄 Auto-Reboot Management ---${C_RESET}"
    
    # Check status
    local cron_check=$(crontab -l 2>/dev/null | grep "systemctl reboot")
    local status="${C_STATUS_I}Disabled${C_RESET}"
    if [[ -n "$cron_check" ]]; then
        status="${C_STATUS_A}Active (Midnight)${C_RESET}"
    fi
    
    echo -e "\n${C_WHITE}Current Status: ${status}${C_RESET}"
    
    echo -e "\n${C_BOLD}Select an action:${C_RESET}\n"
    printf "  ${C_CHOICE}[ 1]${C_RESET} %-40s\n" "🕐 Enable Daily Reboot (00:00 midnight)"
    printf "  ${C_CHOICE}[ 2]${C_RESET} %-40s\n" "❌ Disable Auto-Reboot"
    echo -e "\n  ${C_WARN}[ 0]${C_RESET} ↩️ Return"
    echo
    read -p "👉 Enter choice: " r_choice
    
    case $r_choice in
        1)
            # Remove existing to prevent duplicates
            (crontab -l 2>/dev/null | grep -v "systemctl reboot") | crontab -
            # Add new job
            (crontab -l 2>/dev/null; echo "0 0 * * * systemctl reboot") | crontab -
            echo -e "\n${C_GREEN}✅ Auto-reboot scheduled for every day at 00:00.${C_RESET}"
            press_enter
            ;;
        2)
            (crontab -l 2>/dev/null | grep -v "systemctl reboot") | crontab -
            echo -e "\n${C_GREEN}✅ Auto-reboot disabled.${C_RESET}"
            press_enter
            ;;
        *) return ;;
    esac
}


press_enter() {
    echo -e "\nPress ${C_YELLOW}[Enter]${C_RESET} to return to the menu..." && read -r || true
}
invalid_option() {
    echo -e "\n${C_RED}❌ Invalid option.${C_RESET}" && sleep 1
}

# ====================================================================
# --- VPS Reinstall (replaces this server's operating system) ---
# Does: set DNS -> install curl -> download reinstall.sh from the wavy07/manage repo -> run it
# ====================================================================
vps_reinstall_menu() {
    clear; show_banner
    echo -e "${C_BOLD}${C_PURPLE}--- 💽 VPS Reinstall (replace this server's OS) ---${C_RESET}"
    echo -e "\n${C_RED}${C_BOLD}⚠️  DANGER: the reinstall ERASES THE WHOLE DISK of this server.${C_RESET}"
    echo -e "${C_YELLOW}   All users, panels and settings on this VPS will be lost.${C_RESET}"
    echo -e "${C_DIM}   Keep a backup (menu option 18) and your provider console/VNC ready.${C_RESET}"
    echo -e "\n${C_CYAN}What will happen:${C_RESET}"
    echo -e "   1) Set DNS to 1.1.1.1 / 8.8.8.8 / 9.9.9.9"
    echo -e "   2) Install curl"
    echo -e "   3) Download reinstall.sh from ${C_DIM}${REINSTALL_URL}${C_RESET}"
    echo -e "   4) Run it - you choose the OS and version there"
    echo
    read -p "👉 Continue? (y/n): " rc_confirm
    if [[ "$rc_confirm" != "y" && "$rc_confirm" != "Y" ]]; then
        echo -e "\n${C_YELLOW}❌ Cancelled.${C_RESET}"
        return
    fi

    echo -e "\n${C_BLUE}[1/4] Setting DNS...${C_RESET}"
    chattr -i /etc/resolv.conf 2>/dev/null
    rm -f /etc/resolv.conf
    tee /etc/resolv.conf >/dev/null <<'RSEOF'
nameserver 1.1.1.1
nameserver 8.8.8.8
nameserver 9.9.9.9
RSEOF
    echo -e "${C_GREEN}   ✓ /etc/resolv.conf updated${C_RESET}"

    echo -e "\n${C_BLUE}[2/4] Installing curl...${C_RESET}"
    if command -v apt-get &>/dev/null; then
        apt update && apt install -y curl || { echo -e "${C_RED}❌ Could not install curl.${C_RESET}"; return; }
    else
        ff_pkg_install curl || { echo -e "${C_RED}❌ Could not install curl.${C_RESET}"; return; }
    fi

    echo -e "\n${C_BLUE}[3/4] Downloading reinstall.sh...${C_RESET}"
    rm -f "$REINSTALL_FILE"
    if ! curl -fsSL --retry 2 --connect-timeout 10 "$REINSTALL_URL" -o "$REINSTALL_FILE" \
         || [ ! -s "$REINSTALL_FILE" ] || ! head -n 1 "$REINSTALL_FILE" | grep -q '^#!' \
         || ! bash -n "$REINSTALL_FILE" 2>/dev/null; then
        rm -f "$REINSTALL_FILE"
        echo -e "${C_RED}❌ Could not download a valid reinstall.sh from:${C_RESET}"
        echo -e "   ${REINSTALL_URL}"
        echo -e "${C_YELLOW}   Upload reinstall.sh to the root of github.com/wavy07/manage (branch main) and try again.${C_RESET}"
        return
    fi
    chmod +x "$REINSTALL_FILE"
    echo -e "${C_GREEN}   ✓ saved to ${REINSTALL_FILE}${C_RESET}"

    echo -e "\n${C_BLUE}[4/4] Starting reinstall.sh ...${C_RESET}\n"
    bash "$REINSTALL_FILE"
}

# --- Script self-update -----------------------------------------------------
# Only the 'menu' command file is replaced. /etc/visibleTech (users, bandwidth usage, certificates,
# V2Ray accounts ...) and all services are left untouched. The old script is kept as a backup.

_fetch_url() {   # $1 = url, $2 = output file
    local url="$1" out="$2"
    local -a auth=()
    [[ -n "${GITHUB_TOKEN:-}" ]] && auth=(-H "Authorization: token $GITHUB_TOKEN")
    # raw.githubusercontent caches for a few minutes: a changing query string gets the newest file
    [[ "$url" == http* ]] && url="${url}?nocache=$(date +%s)"
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --retry 2 --connect-timeout 10 --max-time 120 -H 'Cache-Control: no-cache' \
            ${auth[@]+"${auth[@]}"} "$url" -o "$out" 2>/dev/null
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 20 -t 2 --no-cache -O "$out" "$url" 2>/dev/null
    else
        return 127
    fi
}

update_script() {   # $1 = "auto": no questions and no menu restart (used by: menu --update)
    local mode="${1:-ask}" url target tmp bdir stamp local_ver remote_ver
    url="${MENU_UPDATE_URL:-$MENU_REPO_URL}"
    target=$(command -v menu 2>/dev/null)
    [[ -n "$target" ]] && target=$(readlink -f "$target" 2>/dev/null || echo "$target")
    [[ -n "$target" && -f "$target" ]] || target="/usr/local/bin/menu"

    echo -e "\n${C_BOLD}${C_PURPLE}--- ⬆️ Update Script ---${C_RESET}"
    echo -e "${C_DIM}Downloads the newest menu from the GitHub repo and replaces only the script itself."
    echo -e "Users, bandwidth usage, V2Ray accounts, certificates and settings in $DB_DIR are not touched.${C_RESET}"
    echo -e "\n   • Source:  ${C_YELLOW}$url${C_RESET}"
    echo -e "   • Install: ${C_YELLOW}$target${C_RESET}"
    echo -e "   • Current: ${C_YELLOW}${SCRIPT_VERSION}${C_RESET}"

    if [[ "$mode" != "auto" ]]; then
        local go
        read -p "👉 Check for an update and install it? (y/n): " go
        [[ "$go" == "y" || "$go" == "Y" ]] || { echo -e "\n${C_YELLOW}❌ Cancelled.${C_RESET}"; return; }
    fi

    tmp=$(mktemp) || { echo -e "${C_RED}❌ Could not create a temporary file.${C_RESET}"; return 1; }
    echo -e "\n${C_BLUE}📥 Downloading...${C_RESET}"
    if ! _fetch_url "$url" "$tmp"; then
        echo -e "${C_RED}❌ Download failed (no internet, wrong URL, or a private repo - set GITHUB_TOKEN).${C_RESET}"
        rm -f "$tmp"; return 1
    fi
    sed -i 's/\r$//' "$tmp" 2>/dev/null     # in case the file was uploaded from Windows

    # never install something that is not a working copy of this menu
    if [[ ! -s "$tmp" ]] || ! head -n 1 "$tmp" | grep -q '^#!.*bash' \
        || ! grep -q '^main_menu()' "$tmp" || ! grep -q -- '--install-setup' "$tmp"; then
        echo -e "${C_RED}❌ The downloaded file is not a valid menu script. Nothing was changed.${C_RESET}"
        rm -f "$tmp"; return 1
    fi
    if ! bash -n "$tmp" 2>/dev/null; then
        echo -e "${C_RED}❌ The downloaded script has syntax errors. Nothing was changed.${C_RESET}"
        rm -f "$tmp"; return 1
    fi
    if grep -q -- '--version' "$tmp"; then     # newer scripts can report their version: make sure it really starts
        if ! timeout 20 bash "$tmp" --version 2>/dev/null | grep -q '^visibleTech menu'; then
            echo -e "${C_RED}❌ The downloaded script does not start correctly. Nothing was changed.${C_RESET}"
            rm -f "$tmp"; return 1
        fi
    fi

    remote_ver=$(grep -m1 '^SCRIPT_VERSION=' "$tmp" | cut -d'"' -f2)
    if [[ -f "$target" ]] && cmp -s "$tmp" "$target"; then
        echo -e "${C_GREEN}✅ You already have the newest version${remote_ver:+ ($remote_ver)}. Nothing to update.${C_RESET}"
        rm -f "$tmp"; return 0
    fi
    echo -e "   • Latest:  ${C_YELLOW}${remote_ver:-unknown}${C_RESET}"

    # keep the old script (outside $DB_DIR so it does not grow the user-data backups)
    bdir="/var/backups/visibleTech"
    stamp=$(date +%Y%m%d-%H%M%S)
    mkdir -p "$bdir"
    if [[ -f "$target" ]]; then
        cp -p "$target" "$bdir/menu.$stamp.bak" 2>/dev/null
        # shellcheck disable=SC2012
        ls -1t "$bdir"/menu.*.bak 2>/dev/null | tail -n +6 | xargs -r rm -f
    fi

    # write next to the target and rename: atomic, and safe while this very script is running
    mkdir -p "$(dirname "$target")"
    if ! install -m 755 "$tmp" "$target.new" || ! mv -f "$target.new" "$target"; then
        rm -f "$tmp" "$target.new"
        echo -e "${C_RED}❌ Could not write $target. The old script is unchanged.${C_RESET}"
        return 1
    fi
    rm -f "$tmp"
    echo -e "${C_GREEN}✅ Script updated${remote_ver:+ to $remote_ver}. All users and data were kept.${C_RESET}"
    [[ -f "$bdir/menu.$stamp.bak" ]] && echo -e "${C_DIM}   Old version saved as $bdir/menu.$stamp.bak (rollback: cp it back to $target)${C_RESET}"

    if [[ "$mode" == "auto" ]]; then
        echo -e "${C_DIM}   Run 'menu' to use the new version.${C_RESET}"
        return 0
    fi
    echo -e "\n${C_BLUE}🔄 Restarting the menu with the new version...${C_RESET}"
    sleep 1
    exec "$target"
}

# ===== Telegram auto-backup: the same user-data backup file is sent to Telegram on a schedule you choose (menu 25 > 5; default every 2 min); only the newest N (default 3) of THIS server are kept =====
VT_TG_CONF="/etc/visibleTech-tgbackup.conf"
VT_TG_STATE="/var/lib/visibleTech-tgbackup"
VT_TG_FILE="/root/visibleTech_users.tar.gz"     # the very same file that "Backup User Data" (option 18) writes
VT_TG_CRON="/etc/cron.d/visibleTech-tgbackup"

_vt_tg_load() {
    TG_ON=0; TG_TOKEN=""; TG_CHAT=""; TG_THREAD=""; TG_SOURCE=""; TG_KEEP=3
    TG_SCHED_MODE="min"; TG_SCHED_VAL="2"
    # shellcheck disable=SC1090
    [[ -f "$VT_TG_CONF" ]] && . "$VT_TG_CONF"
    _vt_tg_sched_valid "$TG_SCHED_MODE" "$TG_SCHED_VAL" || { TG_SCHED_MODE="min"; TG_SCHED_VAL="2"; }
    [[ "$TG_KEEP" =~ ^[0-9]+$ ]] && (( TG_KEEP >= 1 )) || TG_KEEP=3
    if [[ -z "$TG_SOURCE" ]]; then
        TG_SOURCE=$(hostname 2>/dev/null | tr 'A-Z' 'a-z' | tr -c 'a-z0-9_\n-' '-' | cut -c1-24)
        [[ -n "$TG_SOURCE" ]] || TG_SOURCE="server"
    fi
}

_vt_tg_save() {
    ( umask 077
      printf 'TG_ON=%q\nTG_TOKEN=%q\nTG_CHAT=%q\nTG_THREAD=%q\nTG_SOURCE=%q\nTG_KEEP=%q\nTG_SCHED_MODE=%q\nTG_SCHED_VAL=%q\n' \
          "$TG_ON" "$TG_TOKEN" "$TG_CHAT" "$TG_THREAD" "$TG_SOURCE" "$TG_KEEP" "$TG_SCHED_MODE" "$TG_SCHED_VAL" > "$VT_TG_CONF.tmp" ) \
        && mv -f "$VT_TG_CONF.tmp" "$VT_TG_CONF" && chmod 600 "$VT_TG_CONF"
}

# Telegram call; the bot token goes through stdin so it never shows in "ps"
_vt_tg_api() {
    local method="$1"; shift
    printf 'url = "https://api.telegram.org/bot%s/%s"\n' "$TG_TOKEN" "$method" | curl -sS --max-time 120 -K - "$@" 2>&1
}

# Same archive as "Backup User Data", but silent (used by the timer). $1 = output file
_vt_make_user_backup() {
    local out="$1" v2dir="${V2_DIR:-$DB_DIR/v2ray}" root stage rc
    [[ -d "$DB_DIR" ]] || return 1
    if declare -F v2ray_installed >/dev/null 2>&1 && v2ray_installed && [[ -n "${V2_MANAGER:-}" ]]; then
        timeout 20 env FFV2_DIR="$v2dir" python3 "$V2_MANAGER" daemon --once >/dev/null 2>&1
    fi
    root=$(_vt_backup_root_name)
    stage=$(mktemp -d) || return 1
    mkdir -p "$stage/$root"
    tar -C "$DB_DIR" --exclude='./bandwidth/pidtrack' --exclude='bandwidth/pidtrack' --exclude='*.tmp' -cf - . 2>/dev/null \
        | tar -C "$stage/$root" -xf - 2>/dev/null
    printf 'format=2\nsource=%s\ncreated=%s\nhost=%s\n' "$(basename "$0")" "$(date '+%F %T') EAT" "$(hostname)" > "$stage/$root/backup_meta"
    tar -czf "$out.tmp" -C "$stage" "$root"; rc=$?
    rm -rf "$stage"
    if (( rc <= 1 )) && tar -tzf "$out.tmp" >/dev/null 2>&1; then
        chmod 600 "$out.tmp"; mv -f "$out.tmp" "$out"; return 0
    fi
    rm -f "$out.tmp"; return 1
}

# Non-interactive: build the backup, send it, then delete this server's oldest messages (keeps the newest TG_KEEP). Used by cron: menu --tg-backup
vt_tg_backup_run() {
    [[ $EUID -eq 0 ]] || { echo "Run as root."; return 1; }
    _vt_tg_load
    if [[ "$TG_ON" != "1" || -z "$TG_TOKEN" || -z "$TG_CHAT" ]]; then echo "Telegram backup is not set up (menu option 25)."; return 1; fi
    command -v curl >/dev/null 2>&1 || { echo "curl is not installed."; return 1; }
    mkdir -p "$VT_TG_STATE"; chmod 700 "$VT_TG_STATE"
    (
        flock -n 9 || { echo "another backup is running"; exit 2; }
        _vt_make_user_backup "$VT_TG_FILE" || { echo "backup failed (no user data yet?)"; exit 1; }
        local size cap resp mid msgs="$VT_TG_STATE/msgs"
        size=$(stat -c %s "$VT_TG_FILE" 2>/dev/null || echo 0)
        if (( size > 49 * 1048576 )); then echo "backup is $((size / 1048576)) MB - Telegram bots can send up to 50 MB only"; exit 1; fi
        cap="#${TG_SOURCE} · $(date '+%F %H:%M') EAT · $(hostname) · $(( (size + 524288) / 1048576 )) MB"
        local args=(-F "chat_id=$TG_CHAT" -F "caption=$cap" -F "document=@${VT_TG_FILE};filename=visibleTech_users.tar.gz")
        [[ -n "$TG_THREAD" && "$TG_THREAD" != "0" ]] && args+=(-F "message_thread_id=$TG_THREAD")
        resp=$(_vt_tg_api sendDocument "${args[@]}")
        mid=$(printf '%s' "$resp" | grep -o '"message_id":[0-9]*' | head -1 | cut -d: -f2)
        if ! printf '%s' "$resp" | grep -q '"ok":true' || [[ -z "$mid" ]]; then
            echo "Telegram error: $(printf '%s' "$resp" | grep -o '"description":"[^"]*"' | head -1 | sed 's/"description"://' | tr -d '"' | cut -c1-160)"
            [[ -z "$resp" ]] && echo "no answer from Telegram (is api.telegram.org blocked on this server?)"
            exit 1
        fi
        echo "$TG_CHAT $mid" >> "$msgs"      # the new one is safe in Telegram first; only then the oldest are removed
        local total c m dresp
        total=$(grep -c . "$msgs")
        while (( total > TG_KEEP )); do
            read -r c m < <(head -n 1 "$msgs")
            dresp=$(_vt_tg_api deleteMessage -d "chat_id=$c" -d "message_id=$m")
            if printf '%s' "$dresp" | grep -q '"ok":true' || printf '%s' "$dresp" | grep -qiE "not found|can't be deleted"; then
                sed -i '1d' "$msgs"; (( total-- ))
            else
                break                          # network problem: tried again at the next backup
            fi
        done
        echo "Sent visibleTech_users.tar.gz to Telegram (#${TG_SOURCE}, keeping the newest ${TG_KEEP})"
    ) 9>"/run/visibleTech-tgbackup.lock"
}

# ---- Backup time / schedule (server clock = EAT) ----
# mode "min"   : every N minutes  (N divides 60, 1-30)
# mode "hour"  : every N hours    (N divides 24, 1-12)
# mode "daily" : every day at HH:MM[,HH:MM...] (24-hour clock, up to 6 times)
_vt_tg_sched_valid() {
    local mode="$1" val="$2" tok n=0
    case "$mode" in
        min)  [[ "$val" =~ ^[0-9]{1,2}$ ]] && (( 10#$val >= 1 && 10#$val <= 30 && 60 % 10#$val == 0 )) ;;
        hour) [[ "$val" =~ ^[0-9]{1,2}$ ]] && (( 10#$val >= 1 && 10#$val <= 12 && 24 % 10#$val == 0 )) ;;
        daily)
            [[ -n "$val" ]] || return 1
            local IFS=','
            for tok in $val; do
                [[ "$tok" =~ ^([0-9]{1,2}):([0-9]{2})$ ]] || return 1
                (( 10#${BASH_REMATCH[1]} <= 23 && 10#${BASH_REMATCH[2]} <= 59 )) || return 1
                (( n++ ))
            done
            (( n >= 1 && n <= 6 )) ;;
        *) return 1 ;;
    esac
}

# normalise "8:5,20:00" style input -> "08:05,20:00" (sorted, no duplicates)
_vt_tg_sched_norm_times() {
    local tok out=() IFS=','
    for tok in $1; do
        [[ "$tok" =~ ^([0-9]{1,2}):([0-9]{2})$ ]] && out+=("$(printf '%02d:%02d' "$((10#${BASH_REMATCH[1]}))" "$((10#${BASH_REMATCH[2]}))")")
    done
    printf '%s\n' "${out[@]}" | sort -u | paste -sd, -
}

_vt_tg_sched_label() {
    local n
    case "$TG_SCHED_MODE" in
        min)  n=$((10#$TG_SCHED_VAL)); (( n == 1 )) && echo "every minute" || echo "every ${n} minutes" ;;
        hour) n=$((10#$TG_SCHED_VAL)); (( n == 1 )) && echo "every hour" || echo "every ${n} hours" ;;
        daily) echo "every day at ${TG_SCHED_VAL//,/, } EAT" ;;
    esac
}

_vt_tg_sched_short() {
    local n
    case "$TG_SCHED_MODE" in
        min)  echo "every $((10#$TG_SCHED_VAL)) min" ;;
        hour) echo "every $((10#$TG_SCHED_VAL)) h" ;;
        daily) echo "daily ${TG_SCHED_VAL}" ;;
    esac
}

# cron time fields, one line per run time
_vt_tg_sched_cron_fields() {
    local tok IFS=','
    case "$TG_SCHED_MODE" in
        min)  echo "*/$((10#$TG_SCHED_VAL)) * * * *" ;;
        hour) echo "0 */$((10#$TG_SCHED_VAL)) * * *" ;;
        daily)
            for tok in $TG_SCHED_VAL; do
                printf '%d %d * * *\n' "$((10#${tok#*:}))" "$((10#${tok%%:*}))"
            done ;;
    esac
}

_vt_tg_cron_on() {
    local me fields
    _vt_tg_load
    me=$(command -v menu 2>/dev/null); [[ -x "/usr/local/bin/menu" ]] && me="/usr/local/bin/menu"
    [[ -n "$me" ]] || me=$(readlink -f "$0")
    mkdir -p /etc/cron.d
    {
        printf 'SHELL=/bin/sh\nPATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\n'
        while read -r fields; do
            [[ -n "$fields" ]] && printf '%s root %s --tg-backup >/dev/null 2>&1\n' "$fields" "$me"
        done < <(_vt_tg_sched_cron_fields)
    } > "$VT_TG_CRON"
    chmod 644 "$VT_TG_CRON"
    if ! command -v cron >/dev/null 2>&1 && ! command -v crond >/dev/null 2>&1; then
        (apt-get install -y cron >/dev/null 2>&1 || yum install -y cronie >/dev/null 2>&1) || true
    fi
    systemctl enable --now cron >/dev/null 2>&1 || systemctl enable --now crond >/dev/null 2>&1 || true
}
_vt_tg_cron_off() { rm -f "$VT_TG_CRON"; }

# Save a new schedule and (if auto-backup is ON) re-write the cron timer
_vt_tg_sched_apply() {
    local mode="$1" val="$2"
    if ! _vt_tg_sched_valid "$mode" "$val"; then echo -e "${C_RED}❌ Not a valid value.${C_RESET}"; return 1; fi
    _vt_tg_load
    TG_SCHED_MODE="$mode"; TG_SCHED_VAL="$val"
    _vt_tg_save || { echo -e "${C_RED}❌ Could not save the setting.${C_RESET}"; return 1; }
    if [[ "$TG_ON" == "1" ]]; then
        _vt_tg_cron_on
        echo -e "${C_GREEN}✅ Backup time saved: backups will be sent $(_vt_tg_sched_label).${C_RESET}"
    else
        echo -e "${C_GREEN}✅ Backup time saved: $(_vt_tg_sched_label).${C_RESET}"
        echo -e "${C_YELLOW}Auto-backup is currently OFF - turn it ON (option 2) to start sending.${C_RESET}"
    fi
}

tg_schedule_menu() {
    local ch v t
    while true; do
        clear; show_banner
        _vt_tg_load
        echo -e "${C_BOLD}${C_PURPLE}--- ⏰ Telegram Backup Time ---${C_RESET}"
        echo -e " Now:  ${C_YELLOW}$(_vt_tg_sched_label)${C_RESET}   ${C_DIM}(server time zone: EAT, now $(date '+%H:%M'))${C_RESET}"
        echo
        echo -e " ${C_CHOICE}1)${C_RESET} Every 2 minutes"
        echo -e " ${C_CHOICE}2)${C_RESET} Every 5 minutes"
        echo -e " ${C_CHOICE}3)${C_RESET} Every 15 minutes"
        echo -e " ${C_CHOICE}4)${C_RESET} Every 30 minutes"
        echo -e " ${C_CHOICE}5)${C_RESET} Every hour"
        echo -e " ${C_CHOICE}6)${C_RESET} Every 6 hours"
        echo -e " ${C_CHOICE}7)${C_RESET} Every day at a time I choose  ${C_DIM}(e.g. 03:00 or 08:00,20:00)${C_RESET}"
        echo -e " ${C_CHOICE}8)${C_RESET} Custom: every N minutes  ${C_DIM}(1,2,3,4,5,6,10,12,15,20,30)${C_RESET}"
        echo -e " ${C_CHOICE}9)${C_RESET} Custom: every N hours    ${C_DIM}(1,2,3,4,6,8,12)${C_RESET}"
        echo -e " ${C_CHOICE}0)${C_RESET} Back"
        read -r -p "👉 Choose: " ch || return
        case "$ch" in
            1) _vt_tg_sched_apply min 2; press_enter ;;
            2) _vt_tg_sched_apply min 5; press_enter ;;
            3) _vt_tg_sched_apply min 15; press_enter ;;
            4) _vt_tg_sched_apply min 30; press_enter ;;
            5) _vt_tg_sched_apply hour 1; press_enter ;;
            6) _vt_tg_sched_apply hour 6; press_enter ;;
            7)
                read -r -p "🕒 Time(s) in 24-hour HH:MM, comma separated (max 6) [$([[ "$TG_SCHED_MODE" == "daily" ]] && echo "$TG_SCHED_VAL" || echo "none")]: " t
                t=${t// /}
                if [[ -z "$t" ]]; then echo -e "${C_YELLOW}No change.${C_RESET}"
                else
                    v=$(_vt_tg_sched_norm_times "$t")
                    if _vt_tg_sched_valid daily "$v"; then _vt_tg_sched_apply daily "$v"
                    else echo -e "${C_RED}❌ Use the 24-hour format, for example 03:00 or 08:00,20:00.${C_RESET}"; fi
                fi
                press_enter ;;
            8)
                read -r -p "⏱  Every how many minutes? (1,2,3,4,5,6,10,12,15,20,30): " v
                _vt_tg_sched_apply min "$v"; press_enter ;;
            9)
                read -r -p "⏱  Every how many hours? (1,2,3,4,6,8,12): " v
                _vt_tg_sched_apply hour "$v"; press_enter ;;
            0|"") return ;;
            *) invalid_option ;;
        esac
    done
}

tg_backup_menu() {
    local ch tk cid th src kp
    while true; do
        clear; show_banner
        _vt_tg_load
        echo -e "${C_BOLD}${C_PURPLE}--- 📨 Telegram Auto-Backup ---${C_RESET}"
        echo -e "The backup file is sent to your Telegram bot chat ${C_YELLOW}$(_vt_tg_sched_label)${C_RESET}."
        echo -e "Only the newest ${C_YELLOW}${TG_KEEP}${C_RESET} backups of this server stay in Telegram: when a new one arrives the oldest is deleted."
        echo
        if [[ "$TG_ON" == "1" ]]; then echo -e " Status:   ${C_GREEN}ON${C_RESET}  (source name ${C_YELLOW}${TG_SOURCE}${C_RESET}, $(_vt_tg_sched_label))"; else echo -e " Status:   ${C_RED}OFF${C_RESET}"; fi
        echo -e " Bot:      $([[ -n "$TG_TOKEN" ]] && echo "${C_GREEN}token saved${C_RESET}" || echo "${C_GRAY}not set${C_RESET}")   Chat ID: ${C_YELLOW}${TG_CHAT:-not set}${C_RESET}"
        echo -e " File:     ${C_YELLOW}${VT_TG_FILE}${C_RESET} (same as option 18)"
        echo
        echo -e " ${C_CHOICE}1)${C_RESET} Set bot token / chat ID and turn ON"
        echo -e " ${C_CHOICE}2)${C_RESET} Turn auto-backup ON / OFF"
        echo -e " ${C_CHOICE}3)${C_RESET} Backup + send to Telegram now"
        echo -e " ${C_CHOICE}4)${C_RESET} Send a test message"
        echo -e " ${C_CHOICE}5)${C_RESET} Choose backup time  ${C_DIM}(now: $(_vt_tg_sched_short))${C_RESET}"
        echo -e " ${C_CHOICE}0)${C_RESET} Back"
        read -r -p "👉 Choose: " ch || return
        case "$ch" in
            1)
                read -r -s -p "🤖 Bot token (from @BotFather, hidden) [Enter = keep]: " tk; echo
                read -r -p "💬 Chat ID (your ID, or a group like -100...) [${TG_CHAT:-none}]: " cid
                read -r -p "🧵 Topic ID (only for a group with Topics, Enter = none) [${TG_THREAD:-none}]: " th
                read -r -p "🏷  Name of this server (letters/digits/-/_) [${TG_SOURCE}]: " src
                read -r -p "🗂  How many backups to keep in Telegram [${TG_KEEP}]: " kp
                [[ -n "$tk" ]] && TG_TOKEN="$tk"
                [[ -n "$cid" ]] && TG_CHAT="$cid"
                [[ -n "$th" ]] && TG_THREAD="$th"
                [[ -n "$src" ]] && TG_SOURCE=$(printf '%s' "$src" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9_\n-' '-' | cut -c1-24)
                [[ -n "$kp" ]] && TG_KEEP="$kp"
                if [[ ! "$TG_TOKEN" =~ ^[0-9]{5,15}:[A-Za-z0-9_-]{20,80}$ ]]; then echo -e "${C_RED}❌ That does not look like a bot token.${C_RESET}"; press_enter; continue; fi
                if [[ ! "$TG_CHAT" =~ ^(-?[0-9]{5,20}|@[A-Za-z0-9_]{4,40})$ ]]; then echo -e "${C_RED}❌ Chat ID must be a number like 7580427684 (a group starts with -100).${C_RESET}"; press_enter; continue; fi
                [[ "$TG_THREAD" =~ ^[0-9]+$ ]] || TG_THREAD=""
                [[ "$TG_KEEP" =~ ^[0-9]+$ ]] && (( TG_KEEP >= 1 && TG_KEEP <= 100 )) || TG_KEEP=3
                TG_ON=1; _vt_tg_save && _vt_tg_cron_on
                echo -e "${C_GREEN}✅ Saved. Auto-backup is ON ($(_vt_tg_sched_label)). Change the time with option 5.${C_RESET}"
                read -r -p "Send the first backup now? (y/n) [y]: " th
                if [[ "${th:-y}" =~ ^[Yy] ]]; then vt_tg_backup_run; fi
                press_enter ;;
            2)
                if [[ "$TG_ON" == "1" ]]; then TG_ON=0; _vt_tg_save; _vt_tg_cron_off; echo -e "${C_YELLOW}Auto-backup is OFF.${C_RESET}"
                elif [[ -n "$TG_TOKEN" && -n "$TG_CHAT" ]]; then TG_ON=1; _vt_tg_save; _vt_tg_cron_on; echo -e "${C_GREEN}✅ Auto-backup is ON ($(_vt_tg_sched_label)).${C_RESET}"
                else echo -e "${C_RED}Set the bot token and chat ID first (option 1).${C_RESET}"; fi
                press_enter ;;
            3) vt_tg_backup_run; press_enter ;;
            4)
                if [[ -z "$TG_TOKEN" || -z "$TG_CHAT" ]]; then echo -e "${C_RED}Set the bot token and chat ID first (option 1).${C_RESET}"
                else
                    local ta=(-d "chat_id=$TG_CHAT" --data-urlencode "text=✅ Telegram backup test from #${TG_SOURCE} ($(date '+%F %H:%M') EAT)")
                    [[ -n "$TG_THREAD" ]] && ta+=(-d "message_thread_id=$TG_THREAD")
                    if _vt_tg_api sendMessage "${ta[@]}" | grep -q '"ok":true'; then echo -e "${C_GREEN}✅ Test message sent - check Telegram.${C_RESET}"; else echo -e "${C_RED}❌ Telegram did not accept it. Check the token and chat ID (press Start in your bot first).${C_RESET}"; fi
                fi
                press_enter ;;
            5) tg_schedule_menu ;;
            0|"") return ;;
            *) invalid_option ;;
        esac
    done
}

main_menu() {
    while true; do
        export UNINSTALL_MODE="interactive"
        show_banner full

        _mm_section "USER MANAGEMENT" "$MM_CYAN" "first"
        _mm_item "1" "Create New User" "add account"
        _mm_item "2" "Delete User" "remove account"
        _mm_item "3" "Renew User Account" "extend expiry"
        _mm_item "4" "Lock User Account" "suspend login"
        _mm_item "5" "Unlock User Account" "restore login"
        _mm_item "6" "Edit User Details" "limits / pass"
        _mm_item "7" "List Managed Users" "all accounts"
        _mm_item "8" "Generate Client Config" "connection info"
        _mm_item "9" "Create Trial Account" "short-lived"
        _mm_item "10" "View User Bandwidth" "data usage"
        _mm_item "11" "Bulk Create Users" "many at once"
        _mm_section "VPN & PROTOCOLS" "$MM_LIME"
        _mm_item "12" "Protocol Manager" "tunnels & panels"
        _mm_item "13" "Traffic Monitor (Lite)" "live usage"
        _mm_item "14" "Block Torrent (Anti-P2P)" "firewall rules"
        _mm_section "SYSTEM SETTINGS" "$MM_AMBER"
        _mm_item "15" "Free Domain (deSEC)" "dynamic dns"
        _mm_item "16" "SSH Banner Config" "login banner"
        _mm_item "17" "Auto-Reboot Task" "scheduled"
        _mm_item "18" "Backup User Data" "save archive"
        _mm_item "19" "Restore User Data" "load archive"
        _mm_item "20" "Cleanup Expired Users" "purge old"
        _mm_item "21" "Web Control Panel" "browser admin"
        _mm_item "22" "V2Ray (Xray) Manager" "vmess / vless"
        _mm_item "23" "VPS Reinstall (OS)" "wipes server"
        _mm_item "24" "Update Script (keep data)" "self-update"
        _vt_tg_load; _mm_item "25" "Telegram Auto-Backup" "$([[ "$TG_ON" == "1" ]] && _vt_tg_sched_short || echo off)"
        _mm_section "DANGER ZONE" "$MM_ALERT"
        _mm_item "99" "Uninstall Script" "irreversible"
        _mm_item "0" "Exit" "leave menu" "$MM_GOLD"
        _mm_bot

        if ! read -r -p "$(_mm_prompt)" choice; then
            echo
            exit 0
        fi
        [[ "$choice" =~ ^[0-9]+$ ]] && choice=$((10#$choice))
        
        case $choice in
            1) create_user; press_enter ;;
            2) delete_user; press_enter ;;
            3) renew_user; press_enter ;;
            4) lock_user; press_enter ;;
            5) unlock_user; press_enter ;;
            6) edit_user; press_enter ;;
            7) list_users; press_enter ;;
            8) client_config_menu; press_enter ;;
            9) create_trial_account; press_enter ;;
            10) view_user_bandwidth; press_enter ;;
            11) bulk_create_users; press_enter ;;
            
            12) protocol_menu ;;
            13) traffic_monitor_menu ;;
            14) torrent_block_menu ;;
            
            15) dns_menu; press_enter ;;
            16) ssh_banner_menu ;;
            17) auto_reboot_menu ;;
            18) backup_user_data; press_enter ;;
            19) restore_user_data; press_enter ;;
            20) cleanup_expired; press_enter ;;
            21) web_panel_menu ;;
            22) v2ray_entry ;;
            23) vps_reinstall_menu; press_enter ;;
            24) update_script; press_enter ;;
            25) tg_backup_menu ;;
            
            99) uninstall_script ;;
            0) exit 0 ;;
            *) invalid_option ;;
        esac
    done
}

if [[ "$1" == "--install-setup" ]]; then
    vt_force_eat_system
    initial_setup
    exit 0
fi
if [[ "$1" == "--version" ]]; then
    echo "visibleTech menu $SCRIPT_VERSION"
    exit 0
fi
if [[ "${1:-}" == "--tg-backup" ]]; then
    vt_tg_backup_run
    exit $?
fi
if [[ "$1" == "--update" ]]; then
    [[ $EUID -eq 0 ]] || { echo "Run as root: sudo menu --update"; exit 1; }
    update_script auto
    exit $?
fi

require_interactive_terminal
vt_force_eat_system
sync_runtime_components_if_needed
main_menu
