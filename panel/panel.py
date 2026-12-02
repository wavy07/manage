#!/usr/bin/env python3
import os
import sys
import json
import time
import subprocess
import shutil
import secrets
import hashlib
import threading
import re
import shlex
import socket
import base64
import hmac
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from http import cookies
from urllib.parse import urlparse, parse_qs, quote
from datetime import datetime, timedelta, timezone
from html import escape as html_escape

# East Africa Time (EAT = UTC+3, no daylight saving) for EVERY time the panel shows, logs, saves or names a backup with.
# Set inside the program, so it does not depend on the server's own timezone.
os.environ["TZ"] = "EAT-3"
if hasattr(time, "tzset"):
    time.tzset()

# --- CONSTANTS ---
# Everything lives under ONE base directory. It must be the same as DB_DIR in menu.sh.
# (menu.sh passes it through the systemd unit: Environment=PANEL_DB_DIR=...)
DB_DIR = os.environ.get("PANEL_DB_DIR", "/etc/visibleTech").rstrip("/") or "/etc/visibleTech"
DB_FILE = DB_DIR + "/users.db"
RESELLERS_DB = DB_DIR + "/resellers.db"
BW_DIR = DB_DIR + "/bandwidth"
PANEL_CONF = DB_DIR + "/panel.conf"
PANEL_HTML_DIR = DB_DIR + "/panel"
PANEL_HTML = PANEL_HTML_DIR + "/index.html"
LOGO_PATH = PANEL_HTML_DIR + "/logo.png"
BANNERS_ENABLED = DB_DIR + "/banners_enabled"
BANNER_DIR = DB_DIR + "/banners"
SSHD_BANNER_CONF = "/etc/ssh/sshd_config.d/visibleTech.conf"
TRIAL_CLEANUP_SCRIPT = "/usr/local/bin/visibleTech-trial-cleanup.sh"
FF_USERS_GROUP = "ffusers"
DEFAULT_PANEL_NAME = "visibleTech"
DEFAULT_PANEL_LOGO = "\U0001F99C"   # parrot, same as index.html
# First-run login + secret path. They live only here (server side) and are never sent to the browser
# or written into index.html. Used ONLY when no panel login exists yet; an existing panel.conf is never touched.
DEFAULT_ADMIN_USER = "visible"
DEFAULT_ADMIN_PASS = "zombie"
DEFAULT_PANEL_SECRET = "panel_vy4au6zu"
try:
    PORT = int(os.environ.get("PANEL_PORT", "44380"))
except ValueError:
    PORT = 44380

# --- GLOBAL STATE ---
SESSION_FILE = DB_DIR + "/sessions.json"
sessions = {}  # token -> {"username": str, "role": "admin"|"reseller", "created_at": float}
# Accounts created by the online store (through its API key) get this owner label instead of "admin".
# It contains a "-", which a reseller name can never have, so it can never clash with a real reseller.
STORE_OWNER = "store-panel"

def load_sessions():
    global sessions
    try:
        if os.path.exists(SESSION_FILE):
            with open(SESSION_FILE, "r") as f:
                sessions = json.load(f)
    except Exception:
        sessions = {}

def save_sessions():
    try:
        os.makedirs(os.path.dirname(SESSION_FILE), exist_ok=True)
        with open(SESSION_FILE, "w") as f:
            json.dump(sessions, f)
    except Exception:
        pass

load_sessions()
db_lock = threading.Lock()

PROTOCOLS = [
    {"name": "OpenSSH", "service": "sshd", "service_alt": "ssh", "check_file": None, "port": "22"},
    {"name": "BadVPN (UDPGW)", "service": "badvpn", "check_file": "/etc/systemd/system/badvpn.service", "port": "7300"},
    {"name": "UDP Custom", "service": "udp-custom", "check_file": "/etc/systemd/system/udp-custom.service", "port": "36712"},
    {"name": "WebSocket Proxy", "service": "visibleTech-ws", "check_file": "/etc/systemd/system/visibleTech-ws.service",
     "port": "80", "port_conf": ("websocket_config.conf", "WS_PORTS")},
    {"name": "Stunnel (SSL/TLS)", "service": "visibleTech-stunnel", "check_file": "/etc/systemd/system/visibleTech-stunnel.service",
     "port": "443", "port_conf": ("stunnel_info.conf", "ST_PORT")},
    {"name": "HAProxy (Port Multiplexer)", "service": "visibleTech-mux", "check_file": "/etc/systemd/system/visibleTech-mux.service",
     "port": "80/443", "port_confs": [("mux/mux.conf", "MUX_PLAIN_PORTS"), ("mux/mux.conf", "MUX_TLS_PORTS")]},
    {"name": "FastDns (DNSTT)", "service": "server-sldns", "check_file": "/etc/systemd/system/server-sldns.service", "port": "53"},
    {"name": "EDNS Proxy", "service": "edns-proxy", "check_file": "/etc/systemd/system/edns-proxy.service", "port": "53"},
    {"name": "ZiVPN", "service": "zivpn", "check_file": "/etc/systemd/system/zivpn.service", "port": "5667"},
    {"name": "V2Ray (Xray)", "service": "ff-xray", "check_file": "/etc/systemd/system/ff-xray.service", "port": "443/80"},
    {"name": "X-UI / 3X-UI", "service": "x-ui", "check_file": "/etc/systemd/system/x-ui.service", "port": "2053"},
]

def conf_value(filename, key):
    """Read KEY="value" from a menu.sh config file in DB_DIR (no shell, no sourcing)."""
    try:
        with open(DB_DIR + "/" + filename, "r") as f:
            for line in f:
                line = line.strip()
                if line.startswith(key + "="):
                    return line.split("=", 1)[1].strip().strip('"').strip("'")
    except Exception:
        pass
    return ""

# --- UTILS ---
def run_cmd(cmd_args, ignore_errors=False):
    try:
        if isinstance(cmd_args, str):
            res = subprocess.run(cmd_args, shell=True, capture_output=True, text=True, timeout=10)
        else:
            res = subprocess.run(cmd_args, capture_output=True, text=True, timeout=10)
        if not ignore_errors and res.returncode != 0:
            print(f"Command error: {cmd_args} -> {res.stderr}", file=sys.stderr)
        return res.returncode, res.stdout.strip(), res.stderr.strip()
    except Exception as e:
        print(f"Exception running command {cmd_args}: {e}", file=sys.stderr)
        return -1, "", str(e)

GB_BYTES = 1073741824

def set_system_password(user, pwd):
    """Set a Linux password through stdin (no shell, so quotes / $ / spaces in passwords are safe)."""
    try:
        r = subprocess.run(["chpasswd"], input=f"{user}:{pwd}\n", capture_output=True, text=True, timeout=10)
        if r.returncode != 0:
            print(f"chpasswd error for {user}: {r.stderr}", file=sys.stderr)
        return r.returncode == 0
    except Exception as e:
        print(f"chpasswd exception for {user}: {e}", file=sys.stderr)
        return False

def force_delete_system_user(username):
    """Kill all processes and force-delete a Linux system user."""
    import time as _time
    # Kill all processes owned by this user
    exact_del(username)
    run_cmd(["pkill", "-9", "-u", username], ignore_errors=True)
    run_cmd(["killall", "-u", username, "-9"], ignore_errors=True)
    _time.sleep(0.5)
    # Force delete with retry
    code, _, _ = run_cmd(["userdel", "-rf", username], ignore_errors=True)
    if code != 0:
        # Retry after killing harder
        run_cmd(["pkill", "-9", "-u", username], ignore_errors=True)
        _time.sleep(1)
        run_cmd(["userdel", "-rf", username], ignore_errors=True)

# --- USERS DB ---
def parse_db_line(line):
    parts = line.strip().split(":")
    if len(parts) < 5:
        return None
    user = {
        "username": parts[0],
        "password": parts[1],
        "expire_date": parts[2],
        "conn_limit": int(parts[3]) if parts[3].isdigit() else 1,
        "bandwidth_gb": float(parts[4]),
        "daily_bandwidth_gb": 0.0,
        "account_type": "",
        "owner": "admin"
    }
    if len(parts) > 5:
        try:
            user["daily_bandwidth_gb"] = float(parts[5])
        except ValueError:
            user["daily_bandwidth_gb"] = 0.0
    if len(parts) > 6:
        user["account_type"] = parts[6]
    if len(parts) > 7:
        user["owner"] = parts[7] if parts[7] else "admin"
    return user

def read_db():
    users = []
    if not os.path.exists(DB_FILE):
        return users
    with open(DB_FILE, "r") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            u = parse_db_line(line)
            if u:
                users.append(u)
    return users

def _fmt_bw(v):
    """Format bandwidth: 0.0 -> '0', 3.5 -> '3.5', 10.0 -> '10'"""
    f = round(float(v), 4)          # panel/menu keep at most 4 decimals
    if f == int(f):
        return str(int(f))
    return ("%.4f" % f).rstrip("0").rstrip(".")   # never scientific notation (1e-05)

def format_db_line(u):
    bw = _fmt_bw(u.get('bandwidth_gb', 0))
    dbw = _fmt_bw(u.get('daily_bandwidth_gb', 0))
    owner = u.get('owner', 'admin')
    return f"{u['username']}:{u['password']}:{u['expire_date']}:{u['conn_limit']}:{bw}:{dbw}:{u.get('account_type','web')}:{owner}\n"

# --- RESELLERS DB ---
# line: username:password:expire_date:max_users:enabled[:type[:protocols[:max_conn[:slowdns[:max_total_conn]]]]]
#   max_conn  = highest connection/device limit this reseller may give to ONE account (0 = no cap)
#   max_total_conn = most connections (sum of the per-account limits of ALL his SSH accounts) this reseller may hand out (0 = no cap)
#   slowdns   = 1 when this V2Ray reseller may generate SlowDNS V2Ray configs (0/missing = no)
#   type      = ssh | v2ray      (old lines without a type are SSH resellers)
#   protocols = all | vmess,vless,trojan,shadowsocks   (only used by V2Ray resellers)
RESELLER_TYPES = ("ssh", "v2ray")

def norm_protos(val):
    """['all'] or an ordered list of valid V2Ray protocols ([] = nothing valid given)."""
    if isinstance(val, str):
        val = val.replace(";", ",").split(",")
    items = []
    for x in (val or []):
        x = str(x).strip().lower()
        if x == "all":
            return ["all"]
        if x in V2_PROTOS and x not in items:
            items.append(x)
    if len(items) == len(V2_PROTOS):
        return ["all"]
    return [p for p in V2_PROTOS if p in items]

def parse_reseller_line(line):
    parts = line.strip().split(":")
    if len(parts) < 5:
        return None
    rtype = parts[5].strip().lower() if len(parts) > 5 else "ssh"
    if rtype not in RESELLER_TYPES:
        rtype = "ssh"
    if rtype == "v2ray":
        protos = norm_protos(parts[6]) if len(parts) > 6 else ["all"]
    else:
        protos = []
    return {
        "username": parts[0],
        "password": parts[1],
        "expire_date": parts[2],
        "max_users": int(parts[3]) if parts[3].isdigit() else 10,
        "enabled": parts[4] == "1",
        "rtype": rtype,
        "protos": protos,
        "max_conn": int(parts[7]) if len(parts) > 7 and parts[7].strip().isdigit() else 0,
        "slowdns": rtype == "v2ray" and len(parts) > 8 and parts[8].strip() == "1",
        "max_total_conn": int(parts[9]) if len(parts) > 9 and parts[9].strip().isdigit() else 0
    }

def read_resellers():
    resellers = []
    if not os.path.exists(RESELLERS_DB):
        return resellers
    with open(RESELLERS_DB, "r") as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            r = parse_reseller_line(line)
            if r:
                resellers.append(r)
    return resellers

def format_reseller_line(r):
    enabled = "1" if r.get("enabled", True) else "0"
    rtype = r.get("rtype", "ssh")
    protos = ",".join(r.get("protos", [])) if rtype == "v2ray" else ""
    sd = "1" if (rtype == "v2ray" and r.get("slowdns")) else "0"
    return f"{r['username']}:{r['password']}:{r['expire_date']}:{r['max_users']}:{enabled}:{rtype}:{protos}:{int(r.get('max_conn', 0) or 0)}:{sd}:{int(r.get('max_total_conn', 0) or 0)}\n"

def write_resellers(resellers):
    os.makedirs(os.path.dirname(RESELLERS_DB), exist_ok=True)
    with open(RESELLERS_DB, "w") as f:
        for r in resellers:
            f.write(format_reseller_line(r))

def reseller_protos(r):
    """V2Ray protocols this reseller may sell (empty for SSH resellers)."""
    if not r or r.get("rtype") != "v2ray":
        return []
    return list(V2_PROTOS) if "all" in r.get("protos", []) else list(r.get("protos", []))

def get_reseller(session):
    if session.get("role") != "reseller":
        return None
    return next((x for x in read_resellers() if x["username"] == session.get("username")), None)

def reseller_conn_error(r, conn):
    """Error text when `conn` is above the reseller's per-account connection cap, else None."""
    cap = int((r or {}).get("max_conn", 0) or 0)
    if cap <= 0:
        return None
    if conn < 1 or conn > cap:
        return "Your max connection limit per account is %d" % cap
    return None

def reseller_total_used(owner, users=None, skip=None):
    """Sum of the connection limits of every SSH account owned by `owner` (account `skip` left out)."""
    users = read_db() if users is None else users
    return sum(int(u.get("conn_limit", 1) or 1) for u in users
               if u.get("owner") == owner and u["username"] != skip)

def reseller_total_room(r, users=None, skip=None):
    """Connections this SSH reseller can still hand out, or None when he has no total cap."""
    cap = int((r or {}).get("max_total_conn", 0) or 0)
    if cap <= 0 or (r or {}).get("rtype", "ssh") != "ssh":
        return None
    return max(0, cap - reseller_total_used(r["username"], users, skip))

def reseller_total_error(r, room, need):
    """Error text when `need` more connections do not fit in `room` (None room = no cap)."""
    if room is None or need <= room:
        return None
    cap = int(r.get("max_total_conn", 0) or 0)
    return "Total connection limit reached: your accounts may use %d connections in total and only %d are left" % (cap, room)

def reseller_problem(r):
    """Error text when the reseller may not work right now, else None."""
    if not r["enabled"]:
        return "Account is disabled"
    try:
        if datetime.strptime(r["expire_date"], "%Y-%m-%d") < datetime.now():
            return "Account has expired"
    except ValueError:
        pass
    return None

# --- RESELLER RENAME: move every account he created to the new name -------------------------
_v2_owner_lock = threading.Lock()

def reassign_owner(old, new):
    """Change the owner label from `old` to `new` on SSH accounts (users.db) and V2Ray accounts.
    Returns (ssh_count, v2ray_count)."""
    n_ssh = n_v2 = 0
    with db_lock:
        if os.path.exists(DB_FILE):
            with open(DB_FILE, "r") as f:
                lines = f.readlines()
            out = []
            for line in lines:
                parts = line.rstrip("\n").split(":")
                if len(parts) > 7 and parts[7] == old and not line.lstrip().startswith("#"):
                    parts[7] = new
                    out.append(":".join(parts) + "\n")
                    n_ssh += 1
                else:
                    out.append(line)
            if n_ssh:
                tmp = DB_FILE + ".tmp"
                with open(tmp, "w") as f:
                    f.writelines(out)
                try:
                    shutil.copymode(DB_FILE, tmp)
                except OSError:
                    pass
                os.replace(tmp, DB_FILE)
    try:
        if v2_installed():
            mod = v2_module()
            if mod:
                import fcntl
                with _v2_owner_lock:
                    os.makedirs(V2_DATA_DIR, exist_ok=True)
                    with open(os.path.join(V2_DATA_DIR, ".lock"), "a+") as lk:
                        fcntl.flock(lk, fcntl.LOCK_EX)
                        try:
                            users = mod.load_users()
                            for u in users.values():
                                if u.get("owner", "admin") == old:
                                    u["owner"] = new
                                    n_v2 += 1
                            if n_v2:
                                mod.save_users(users)
                        finally:
                            fcntl.flock(lk, fcntl.LOCK_UN)
    except Exception as e:
        print("V2Ray owner re-assign error: %s" % e, file=sys.stderr)
        raise
    return n_ssh, n_v2


def v2_users_safe():
    """All V2Ray accounts ({} when V2Ray is not installed or unreadable)."""
    try:
        if not v2_installed():
            return {}
        mod = v2_module()
        return mod.load_users() if mod else {}
    except Exception as e:
        print(f"V2Ray users read error: {e}", file=sys.stderr)
        return {}

def v2_usage_by_owner():
    """{owner: [accounts, total_used_bytes, daily_used_bytes]} for all V2Ray accounts."""
    out = {}
    try:
        if not v2_installed():
            return out
        mod = v2_module()
        users, usage = mod.load_users(), mod.load_usage().get("users", {})
        for n, u in users.items():
            usg = usage.get(n, {})
            a = out.setdefault(u.get("owner") or "admin", [0, 0, 0])
            a[0] += 1
            a[1] += int(usg.get("total", 0))
            a[2] += int(usg.get("daily", 0))
    except Exception as e:
        print(f"V2Ray usage totals error: {e}", file=sys.stderr)
    return out

def v2_owned_names(username, users=None):
    users = v2_users_safe() if users is None else users
    return [n for n, u in users.items() if u.get("owner", "admin") == username]

def v2_online_map():
    """{account: {ips, devices, conns, last}} for V2Ray accounts that are online right now."""
    out = {}
    try:
        if not v2_installed():
            return out
        mod = v2_module()
        act = mod.device_activity(mod.DEVICE_WINDOW)
        for n, d in act.items():
            cnt = mod.device_count(d)
            if cnt:
                out[n] = {"ips": len(d["ips"]), "devices": cnt, "conns": d["conns"], "last": int(d["last"])}
        now = time.time()
        for n, usg in mod.load_usage()["users"].items():
            last = usg.get("last", 0)
            if last and now - last <= 60 and n not in out:   # traffic on a long-lived connection
                out[n] = {"ips": 0, "devices": 1, "conns": 0, "last": int(last)}
    except Exception as e:
        print(f"V2Ray online read error: {e}", file=sys.stderr)
    return out

# --- ONLINE SESSIONS ---
def get_online_sessions(target_user=None):
    managed_users = set(u["username"] for u in read_db())
    if target_user and target_user not in managed_users:
        return 0
    
    user_pids = {}
    try:
        code, out, _ = run_cmd(["ps", "-C", "sshd,sshd-session", "-o", "pid=,user="], ignore_errors=True)
        if code == 0 and out:
            for line in out.strip().splitlines():
                parts = line.split()
                if len(parts) != 2:
                    continue
                pid, owner = parts
                if owner in ("root", "sshd", ""):
                    continue
                if owner not in managed_users:
                    continue
                if target_user and owner != target_user:
                    continue
                if owner not in user_pids:
                    user_pids[owner] = set()
                user_pids[owner].add(pid)
    except Exception as e:
        print(f"Error checking online sessions: {e}", file=sys.stderr)
        
    if target_user:
        return len(user_pids.get(target_user, set()))
    else:
        return sum(len(pids) for pids in user_pids.values())

def get_online_sessions_for_users(usernames):
    """Get online session counts for a set of usernames efficiently (single ps call)."""
    user_pids = {}
    try:
        code, out, _ = run_cmd(["ps", "-C", "sshd,sshd-session", "-o", "pid=,user="], ignore_errors=True)
        if code == 0 and out:
            for line in out.strip().splitlines():
                parts = line.split()
                if len(parts) != 2:
                    continue
                pid, owner = parts
                if owner in ("root", "sshd", ""):
                    continue
                if owner not in usernames:
                    continue
                if owner not in user_pids:
                    user_pids[owner] = set()
                user_pids[owner].add(pid)
    except Exception as e:
        print(f"Error checking online sessions: {e}", file=sys.stderr)
    return user_pids

def ssh_usage_of(username):
    """(total_used_bytes, daily_used_bytes) of one SSH account, from the limiter counters."""
    return (read_file_int(f"{BW_DIR}/{username}.usage"), read_file_int(f"{BW_DIR}/{username}.daily_usage"))

def ssh_usage_by_owner(users):
    """{owner: [accounts, total_used_bytes, daily_used_bytes]} for a list of users.db entries."""
    out = {}
    for u in users:
        t, d = ssh_usage_of(u["username"])
        a = out.setdefault(u.get("owner") or "admin", [0, 0, 0])
        a[0] += 1; a[1] += t; a[2] += d
    return out

def rename_ssh_user_files(old, new):
    """Move every per-user file (bandwidth counters, locks, banner, admin message) to the new name."""
    try:
        if os.path.isdir(BW_DIR):
            for fn in os.listdir(BW_DIR):
                p = os.path.join(BW_DIR, fn)
                if fn.startswith(old + ".") and os.path.isfile(p):
                    os.replace(p, os.path.join(BW_DIR, new + fn[len(old):]))
            pid_dir = os.path.join(BW_DIR, "pidtrack")
            if os.path.isdir(pid_dir):
                for fn in os.listdir(pid_dir):
                    if fn.startswith(old + "__"):
                        try:
                            os.remove(os.path.join(pid_dir, fn))
                        except OSError:
                            pass
        for d in (BANNER_DIR, V2_ADMIN_MSG_DIR):
            p = os.path.join(d, old + ".txt")
            if os.path.isfile(p):
                os.replace(p, os.path.join(d, new + ".txt"))
    except Exception as e:
        print(f"rename files error {old}->{new}: {e}", file=sys.stderr)

def read_file_int(path, default=0):
    try:
        if os.path.exists(path):
            with open(path, "r") as f:
                return int(f.read().strip())
    except Exception:
        pass
    return default

def refresh_ssh_banner_config():
    """Refresh dynamic SSH banner sshd config when banners are enabled."""
    try:
        refresh_reseller_static_banners()
    except Exception as e:
        print(f"Reseller banner refresh skipped: {e}", file=sys.stderr)
    if not os.path.exists(BANNERS_ENABLED):
        return
    sshd_ff_config = SSHD_BANNER_CONF
    banner_dir = BANNER_DIR
    os.makedirs(banner_dir, exist_ok=True)
    
    lines = ["# visibleTech - Dynamic per-user SSH banners\n"]
    users = read_db()
    for u in users:
        un = u["username"]
        lines.append(f"Match User {un}\n")
        lines.append(f"    Banner {banner_dir}/{un}.txt\n")
    
    new_content = "".join(lines)
    
    # Only update if changed
    old_content = ""
    if os.path.exists(sshd_ff_config):
        try:
            with open(sshd_ff_config, "r") as f:
                old_content = f.read()
        except:
            pass
    
    if new_content != old_content:
        try:
            with open(sshd_ff_config, "w") as f:
                f.write(new_content)
            # Ensure Include directive exists
            try:
                with open("/etc/ssh/sshd_config", "r") as f:
                    sshd_content = f.read()
                if "Include /etc/ssh/sshd_config.d/" not in sshd_content:
                    with open("/etc/ssh/sshd_config", "a") as f:
                        f.write("\nInclude /etc/ssh/sshd_config.d/*.conf\n")
            except:
                pass
            run_cmd("systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null", ignore_errors=True)
        except Exception as e:
            print(f"Error refreshing SSH banner config: {e}", file=sys.stderr)

# --- PANEL CREDS ---
def get_panel_creds():
    creds = {"PANEL_USER": "", "PANEL_PASS_HASH": "", "PANEL_PASS_PLAIN": "", "PANEL_SECRET": "", "PANEL_NAME": DEFAULT_PANEL_NAME, "PANEL_LOGO": DEFAULT_PANEL_LOGO, "PANEL_DOMAIN": "", "PANEL_HTTPS": "", "PANEL_CERT": "", "PANEL_KEY": "", "PANEL_API_KEY_HASH": ""}
    if os.path.exists(PANEL_CONF):
        with open(PANEL_CONF, "r") as f:
            for line in f:
                line = line.strip()
                if "=" in line:
                    k, v = line.split("=", 1)
                    v = v.strip().strip('"').strip("'")
                    if k in creds:
                        creds[k] = v
    if creds.get("PANEL_LOGO") in ("\U0001F985", ""):
        creds["PANEL_LOGO"] = DEFAULT_PANEL_LOGO
    return creds

def write_panel_creds(user, pass_plain, secret=None, panel_name=None, panel_logo=None, panel_domain=None):
    creds = get_panel_creds()
    creds["PANEL_USER"] = user
    creds["PANEL_PASS_PLAIN"] = pass_plain
    creds["PANEL_PASS_HASH"] = hashlib.sha256(pass_plain.encode()).hexdigest()
    if secret is not None:
        creds["PANEL_SECRET"] = secret.strip().lstrip('/')
    if panel_name is not None:
        creds["PANEL_NAME"] = panel_name.strip() or DEFAULT_PANEL_NAME
    if panel_logo is not None:
        creds["PANEL_LOGO"] = panel_logo.strip() or "🦜"
    if panel_domain is not None:
        creds["PANEL_DOMAIN"] = panel_domain
    
    os.makedirs(os.path.dirname(PANEL_CONF), exist_ok=True)
    with open(PANEL_CONF, "w") as f:
        for k, v in creds.items():
            f.write(f"{k}={v}\n")

# --- PANEL DOMAIN (shared with V2Ray / SSH WS / Stunnel) ---
PANEL_DOMAIN_RE = re.compile(r'^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$')
IPV4_RE = re.compile(r'^\d{1,3}(\.\d{1,3}){3}$')

def clean_panel_domain(value):
    """Normalise a typed domain ('' = clear). Raises ValueError when it is not a real domain name."""
    v = str(value or "").strip().lower()
    for pre in ("https://", "http://"):
        if v.startswith(pre):
            v = v[len(pre):]
    v = v.split("/", 1)[0].split(":", 1)[0].strip()
    if not v:
        return ""
    if "." not in v or IPV4_RE.match(v) or not PANEL_DOMAIN_RE.match(v) or ".." in v:
        raise ValueError("Invalid domain name (use something like vpn.example.com, not an IP)")
    return v

def detected_server_domains():
    """Domains already configured on this server: [{domain, source}] without duplicates."""
    found = []
    def add(d, src):
        try:
            d = clean_panel_domain(d)
        except ValueError:
            return
        if not d:
            return
        for f in found:
            if f["domain"] == d:
                if src not in f["source"]:
                    f["source"] += " + " + src
                return
        found.append({"domain": d, "source": src})
    try:
        with open(os.path.join(V2_DATA_DIR, "settings.json"), "r") as f:
            add(json.load(f).get("domain", ""), "V2Ray")
    except Exception:
        pass
    add(conf_value("stunnel_info.conf", "ST_CERT_DOMAIN"), "SSH WS/Stunnel")
    add(conf_value("dns_info.conf", "FULL_DOMAIN"), "SSH WS/Stunnel")
    return found

def seed_default_creds():
    """Fresh install only: create the default admin login and secret path when panel.conf has no login."""
    try:
        c = get_panel_creds()
        if c.get("PANEL_USER") and c.get("PANEL_PASS_HASH"):
            return False
        write_panel_creds(DEFAULT_ADMIN_USER, DEFAULT_ADMIN_PASS,
                          secret=(c.get("PANEL_SECRET") or DEFAULT_PANEL_SECRET))
        try:
            os.chmod(PANEL_CONF, 0o600)
        except OSError:
            pass
        print("No panel login found: default admin login and secret path created.", flush=True)
        return True
    except Exception as e:
        print(f"Could not create default panel login: {e}", file=sys.stderr, flush=True)
        return False

# --- SESSION ---
def cleanup_sessions():
    now = time.time()
    expired = [t for t, s in sessions.items() if now - s["created_at"] > 86400]
    for t in expired:
        del sessions[t]
    if expired:
        save_sessions()

def generate_password(length=8):
    chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"
    return "".join(secrets.choice(chars) for _ in range(length))

def calculate_expire_date(days):
    return (datetime.now() + timedelta(days=days)).strftime("%Y-%m-%d")


# ---- Expiry in East Africa Time (EAT = UTC+3, no daylight saving) ---------------------------------------------
#   mode "now": the account ends exactly N days from this moment (same clock time)
#   mode "day": valid through the chosen day, ends at 00:00 EAT the next day  (exp 17 May -> ends 18 May 00:00)
# The exact end moment of an SSH account is kept in expiry_exact.db as  user:epoch:YYYY-MM-DD
# (the date is the one written in users.db; when they differ the entry is ignored).
EAT = timezone(timedelta(hours=3))
EXACT_FILE = DB_DIR + "/expiry_exact.db"
_exact_cache = {"mtime": None, "data": {}}
_exact_lock = threading.Lock()


def exact_read():
    try:
        mt = os.stat(EXACT_FILE).st_mtime_ns
    except OSError:
        return {}
    if _exact_cache["mtime"] == mt:
        return _exact_cache["data"]
    d = {}
    try:
        with open(EXACT_FILE) as f:
            for line in f:
                q = line.rstrip("\n").split(":")
                if len(q) >= 3 and q[0] and q[1].isdigit():
                    d[q[0]] = (int(q[1]), q[2])
    except OSError:
        pass
    _exact_cache["mtime"], _exact_cache["data"] = mt, d
    return d


def _exact_write(d):
    os.makedirs(os.path.dirname(EXACT_FILE), exist_ok=True)
    tmp = EXACT_FILE + ".tmp"
    with open(tmp, "w") as f:
        for u, (ts, dt) in d.items():
            f.write("%s:%d:%s\n" % (u, ts, dt))
    os.replace(tmp, EXACT_FILE)
    _exact_cache["mtime"] = None


def exact_set(user, ts, date_str):
    with _exact_lock:
        d = dict(exact_read())
        d[user] = (int(ts), date_str)
        _exact_write(d)


def exact_del(user):
    with _exact_lock:
        d = dict(exact_read())
        if user in d:
            del d[user]
            _exact_write(d)


def exact_move(old, new):
    with _exact_lock:
        d = dict(exact_read())
        if old in d:
            d[new] = d.pop(old)
            _exact_write(d)


def eat_date_str(ts):
    return datetime.fromtimestamp(ts, EAT).strftime("%Y-%m-%d")


def fmt_eat(ts):
    return datetime.fromtimestamp(ts, EAT).strftime("%d %b %Y %H:%M") + " EAT"


def chage_date(ts):
    """Date for chage -E: never earlier than the exact end moment (the limiter ends the account on time)."""
    return datetime.fromtimestamp(ts - 1, timezone.utc).strftime("%Y-%m-%d")


def exp_mode_of(body):
    v = str((body or {}).get("expiry_type") or "").lower()
    return "day" if v in ("day", "start", "startofday", "start_of_day", "2") else "now"


def exp_from_days(mode, days, now=None):
    now = time.time() if now is None else now
    days = int(days)
    if mode == "day":
        d = datetime.fromtimestamp(now, EAT).date() + timedelta(days=days + 1)
        return int(datetime(d.year, d.month, d.day, tzinfo=EAT).timestamp())
    return int(now + days * 86400)


def exp_from_date(date_str, mode, now=None):
    """An exact calendar date typed by the admin (YYYY-MM-DD, EAT)."""
    now = time.time() if now is None else now
    y, m, d = (int(x) for x in date_str.split("-"))
    if mode == "day":
        nxt = datetime(y, m, d, tzinfo=EAT) + timedelta(days=1)
        return int(nxt.timestamp())
    clock = datetime.fromtimestamp(now, EAT)
    return int(datetime(y, m, d, clock.hour, clock.minute, tzinfo=EAT).timestamp())


def ssh_exp_ts(u, exact=None):
    """End moment (epoch) of an SSH account, 0 = never. Accounts without an exact entry keep the old rule."""
    ed = u.get("expire_date")
    if not ed or ed == "Never":
        return 0
    ex = (exact if exact is not None else exact_read()).get(u.get("username"))
    if ex and ex[1] == ed:
        return ex[0]
    try:
        return datetime.strptime(ed, "%Y-%m-%d").timestamp()
    except ValueError:
        return 0

def check_session(headers):
    """Returns session info dict or None if not authenticated."""
    cleanup_sessions()
    if "Cookie" in headers:
        C = cookies.SimpleCookie(headers["Cookie"])
        if "session" in C:
            token = C["session"].value
            if token in sessions:
                return sessions[token]
    return None

# --- HTTP HANDLER ---

# --- V2RAY (XRAY) MANAGEMENT ------------------------------------------------
# The panel reuses the SAME manager as the menu (ffv2ray.py): reads go through the module,
# changes go through its CLI, so locking, Xray config rendering and limits behave identically.
V2_MANAGER = os.environ.get("PANEL_V2_MANAGER", "/usr/local/lib/visibleTech-v2ray/ffv2ray.py")
V2_DATA_DIR = os.environ.get("FFV2_DIR", DB_DIR + "/v2ray")
V2_NAME_RE = re.compile(r'^[A-Za-z0-9_-]{2,24}$')
V2_PROTOS = ("vmess", "vless", "trojan", "shadowsocks")
SS_DEFAULT_METHOD = "chacha20-ietf-poly1305"      # cipher of Shadowsocks accounts that have no own "method"

def ss_userinfo(method, password):
    """SIP002 user info of an ss:// link: base64url(method:password), no padding."""
    return base64.urlsafe_b64encode(("%s:%s" % (method, password)).encode()).decode().rstrip("=")
V2_LIMITER_SERVICE = "ff-v2ray-limiter"
_v2_mod = None
_ANSI_RE = re.compile(r'\x1b\[[0-9;]*[A-Za-z]')

def v2_installed():
    return os.path.isfile(V2_MANAGER) and os.path.isfile(os.path.join(V2_DATA_DIR, "settings.json"))

def v2_module():
    """Load ffv2ray.py once (it reads FFV2_DIR when it is imported)."""
    global _v2_mod
    if _v2_mod is not None:
        return _v2_mod
    if not os.path.isfile(V2_MANAGER):
        return None
    os.environ["FFV2_DIR"] = V2_DATA_DIR
    os.environ["NO_COLOR"] = "1"
    import importlib.util
    spec = importlib.util.spec_from_file_location("ffv2ray_manager", V2_MANAGER)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    _v2_mod = mod
    return mod

def v2_cli(args, timeout=90):
    env = dict(os.environ, FFV2_DIR=V2_DATA_DIR, NO_COLOR="1")
    try:
        p = subprocess.run([sys.executable, V2_MANAGER] + [str(a) for a in args],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
                           timeout=timeout, universal_newlines=True)
        return p.returncode, _ANSI_RE.sub("", p.stdout or "").strip(), _ANSI_RE.sub("", p.stderr or "").strip()
    except Exception as e:
        return -1, "", str(e)

def v2_num(v, default=0.0, lo=0.0, hi=100000.0):
    try:
        x = float(v)
    except (TypeError, ValueError):
        return default
    if x != x:
        return default
    return max(lo, min(hi, x))

V2_SETEXP_CODE = r"""
import sys, importlib.util
spec = importlib.util.spec_from_file_location('ffv2ray_manager', sys.argv[1])
m = importlib.util.module_from_spec(spec)
spec.loader.exec_module(m)
name, ts = sys.argv[2], int(sys.argv[3])
m.need_installed()
with m.locked():
    users = m.load_users()
    if name not in users:
        sys.stderr.write('Error: account not found\n')
        sys.exit(1)
    users[name]['expiry'] = ts
    m.save_users(users)
    m.apply_all()
print('OK')
"""


def v2_set_expiry(name, ts, timeout=90):
    env = dict(os.environ, FFV2_DIR=V2_DATA_DIR, NO_COLOR="1")
    try:
        p = subprocess.run([sys.executable, "-c", V2_SETEXP_CODE, V2_MANAGER, name, str(int(ts))],
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
                           timeout=timeout, universal_newlines=True)
        return p.returncode, _ANSI_RE.sub("", p.stdout or "").strip(), _ANSI_RE.sub("", p.stderr or "").strip()
    except Exception as e:
        return -1, "", str(e)


def v2_fmt(x):
    return ("%g" % x)

def v2_summary(mod, name, u, usage, now):
    usg = usage["users"].get(name, {})
    status = mod.user_status(u, usg, now)
    tl = mod.quota_bytes(u.get("total_gb", 0))
    dl = mod.quota_bytes(u.get("daily_gb", 0))
    used, today = int(usg.get("total", 0)), int(usg.get("daily", 0))
    return {
        "name": name, "proto": u.get("proto"), "status": status,
        "status_text": mod.STATUS_TEXT.get(status, (status,))[0],
        "locked": bool(u.get("locked")), "trial": bool(u.get("trial")),
        "conn_limit": mod.user_conn_limit(u), "owner": u.get("owner", "admin"),
        "created": u.get("created", 0), "expiry": u.get("expiry", 0),
        "expiry_text": fmt_eat(u["expiry"]) if u.get("expiry") else "Never",
        "total_gb": u.get("total_gb", 0), "daily_gb": u.get("daily_gb", 0),
        "used": used, "today": today,
        "up": int(usg.get("up", 0)), "down": int(usg.get("down", 0)),
        "rate_up": int(min(usg.get("rate_up", 0), 1.25e9)), "rate_down": int(min(usg.get("rate_down", 0), 1.25e9)),
        "peak_up": int(min(max(usg.get("peak_up", 0), usg.get("rate_up", 0)), 1.25e9)),
        "peak_down": int(min(max(usg.get("peak_down", 0), usg.get("rate_down", 0)), 1.25e9)),
        "pct_total": round(min(100.0, used * 100.0 / tl), 1) if tl > 0 else None,
        "pct_daily": round(min(100.0, today * 100.0 / dl), 1) if dl > 0 else None,
    }


# --- SLOWDNS V2RAY ------------------------------------------------------------------------
# DNSTT (FastDns) can forward its tunnel to an Xray WebSocket inbound instead of SSH. The menu
# does the server side (DNSTT menu > Set forwarding target); the panel manages the tunnels,
# stores the default NS / resolver and builds the client config (HTTP Custom style) per account.
SLOWDNS_FILE = V2_DATA_DIR + "/slowdns.json"
FASTDNS_DIR = "/etc/fastdns"
FASTDNS_MAIN_UNIT = "/etc/systemd/system/server-sldns.service"
FASTDNS_TUNNELS = FASTDNS_DIR + "/tunnels.conf"
FASTDNS_PUB = FASTDNS_DIR + "/server.pub"
FASTDNS_MODED = "/usr/local/lib/visibleTech-fastdns/moded.sh"
SLOWDNS_PORTS = {"vmess": 10021, "vless": 10022, "trojan": 10023, "shadowsocks": 10024}      # Xray raw TCP "DNSTT doors" on 127.0.0.1 (fast mode)
SLOWDNS_LEGACY_PORTS = {"vmess": 10001, "vless": 10002, "trojan": 10003, "shadowsocks": 10004}   # older WebSocket inbounds (still recognised)
SLOWDNS_PATHS = {"vmess": "/vmess", "vless": "/vless", "trojan": "/trojan-ws", "shadowsocks": "/ss-ws"}
SLOWDNS_DOMAIN_RE = re.compile(r'^[a-z0-9]([a-z0-9.-]{0,251}[a-z0-9])?$')

def slowdns_allowed(actor):
    """Admin always; a reseller only when the admin switched SlowDNS access on for him."""
    return actor[0] == "admin" or bool(actor[1].get("slowdns"))

def slowdns_load():
    d = {"ns": "", "resolver": "", "resolver_name": "", "port": 10109}
    try:
        with open(SLOWDNS_FILE) as f:
            saved = json.load(f)
        if isinstance(saved, dict):
            for k in d:
                if k in saved:
                    d[k] = saved[k]
    except (OSError, ValueError):
        pass
    return d

def slowdns_save(d):
    os.makedirs(V2_DATA_DIR, exist_ok=True)
    tmp = SLOWDNS_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(d, f, indent=2)
    os.chmod(tmp, 0o600)
    os.replace(tmp, SLOWDNS_FILE)

def slowdns_norm_ns(v):
    v = str(v or "").strip().lower().rstrip(".")
    if not v:
        return ""
    if "." not in v or not SLOWDNS_DOMAIN_RE.match(v):
        raise ValueError("Invalid NS domain")
    return v

def slowdns_norm_port(v, default=10109):
    if v in (None, ""):
        return default
    try:
        p = int(v)
    except (TypeError, ValueError):
        raise ValueError("Port must be a number")
    if p < 1 or p > 65535:
        raise ValueError("Port must be 1-65535")
    return p

def slowdns_resolve(v):
    """DNS resolver given as an IPv4 address or a hostname -> IPv4 address ('' = none)."""
    v = str(v or "").strip()
    if not v:
        return ""
    if re.match(r'^\d{1,3}(\.\d{1,3}){3}$', v):
        if all(int(x) <= 255 for x in v.split(".")):
            return v
        raise ValueError("Invalid resolver IP")
    if not re.match(r'^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$', v):
        raise ValueError("Invalid resolver")
    try:
        return socket.gethostbyname(v)
    except OSError:
        raise ValueError("Could not resolve %s - enter its IP address instead" % v)

def slowdns_pubkey():
    try:
        with open(FASTDNS_PUB) as f:
            return f.readline().strip()
    except OSError:
        return ""

def slowdns_target_name(port):
    for n, pt in SLOWDNS_PORTS.items():
        if pt == port:
            return n
    for n, pt in SLOWDNS_LEGACY_PORTS.items():
        if pt == port:
            return n
    return "ssh" if port else "unknown"

def slowdns_tunnels(check_running=False):
    """Main + extra FastDns tunnels: [{domain, main, service, forward_port, target[, running]}]."""
    out = []

    def add(unit_file, svc, main):
        ex = ""
        try:
            with open(unit_file) as f:
                for line in f:
                    if line.startswith("ExecStart="):
                        ex = line.strip()
                        break
        except OSError:
            return
        m = re.search(r'-privkey-file \S+ (\S+) 127\.0\.0\.1:(\d+)\s*$', ex)
        if not m:
            return
        fp = int(m.group(2))
        t = {"domain": m.group(1).lower(), "main": main, "service": svc,
             "forward_port": fp, "target": slowdns_target_name(fp),
             "legacy": fp in SLOWDNS_LEGACY_PORTS.values()}
        if check_running:
            t["running"] = run_cmd(["systemctl", "is-active", svc], ignore_errors=True)[0] == 0
        out.append(t)

    add(FASTDNS_MAIN_UNIT, "server-sldns", True)
    try:
        with open(FASTDNS_TUNNELS) as f:
            for line in f:
                parts = line.split()
                if len(parts) >= 2 and parts[1].isdigit():
                    svc = "server-sldns-" + parts[1]
                    add("/etc/systemd/system/%s.service" % svc, svc, False)
    except OSError:
        pass
    return out

def slowdns_warning(ns, proto, is_admin):
    """Why this NS would not reach the account's V2Ray protocol ('' = fine)."""
    tunnels = slowdns_tunnels()
    if not tunnels:
        return "FastDns (DNSTT) is not installed on this server."
    for t in tunnels:
        if t["domain"] == ns:
            if t["forward_port"] == SLOWDNS_LEGACY_PORTS.get(proto):
                fix = "Press Upgrade in V2Ray > SlowDNS." if is_admin else "Ask the admin to upgrade it."
                return ("%s still uses the older WebSocket mode, so this raw TCP config will not connect. %s" % (ns, fix))
            if t["forward_port"] != SLOWDNS_PORTS.get(proto):
                fix = "Switch it in V2Ray > SlowDNS." if is_admin else "Ask the admin to switch it."
                return "%s currently forwards to %s, not to %s. %s" % (ns, t["target"].upper(), proto.upper(), fix)
            return ""
    return "%s is not one of this server's SlowDNS tunnel domains." % ns

def v2_dnstt_links(name, u):
    """The account's DNSTT (SlowDNS) link and JSON, same style as the TLS / none TLS / GRPC ones.
    The V2Ray part is the raw TCP door behind the app's local tunnel port; the DNSTT part (NS, key, resolver)
    rides along as extra parameters. [] when SlowDNS is not set up."""
    proto = u.get("proto")
    if proto not in SLOWDNS_PORTS or not os.path.isfile(FASTDNS_MAIN_UNIT):
        return []
    try:
        cfg = slowdns_load()
        ns = slowdns_norm_ns(cfg.get("ns")) or next((t["domain"] for t in slowdns_tunnels() if t["main"]), "")
        port = slowdns_norm_port(cfg.get("port"))
    except (ValueError, OSError):
        return []
    if not ns:
        return []
    resolver = cfg.get("resolver") or ""
    pubkey = slowdns_pubkey() or ""
    ident = u["id"]
    qz = lambda v: urllib.parse.quote(str(v), safe="")
    extra = "&slowdnsServer=%s" % qz(ns)
    if pubkey:
        extra += "&slowdnsPublicKey=%s" % qz(pubkey)
    if resolver:
        extra += "&dnsResolver=%s" % qz(resolver)
    tag = qz(name)
    if proto == "vless":
        link = "vless://%s@127.0.0.1:%d?type=tcp&security=none&encryption=none%s#%s" % (ident, port, extra, tag)
    elif proto == "shadowsocks":
        link = "ss://%s@127.0.0.1:%d?type=tcp&security=none%s#%s" % (
            ss_userinfo(u.get("method") or SS_DEFAULT_METHOD, ident), port, extra, tag)
    elif proto == "trojan":
        link = "trojan://%s@127.0.0.1:%d?type=tcp&security=none%s#%s" % (ident, port, extra, tag)
    else:
        obj = {"v": "2", "ps": name, "add": "127.0.0.1", "port": str(port), "id": ident, "aid": "0", "scy": "auto",
               "net": "tcp", "type": "none", "host": "", "path": "", "tls": "", "slowdnsServer": ns}
        if pubkey:
            obj["slowdnsPublicKey"] = pubkey
        if resolver:
            obj["dnsResolver"] = resolver
        link = "vmess://" + base64.b64encode(json.dumps(obj, separators=(",", ":")).encode()).decode()
    note = " (upgrade the tunnel first)" if slowdns_warning(ns, proto, True) else ""
    out = [{"label": "Link DNSTT" + note, "link": link}]
    if resolver:
        out.append({"label": "Json DNSTT" + note,
                    "link": json.dumps(slowdns_build_config(proto, ident, ns, resolver, port, pubkey, u.get("method")),
                                       separators=(",", ":"), ensure_ascii=False)})
    return out


def slowdns_build_config(proto, ident, ns, resolver, port, pubkey="", method=None):
    """Flat SlowDNS V2Ray config: raw TCP outbound to the app's local SlowDNS port, then the
    slowdns fields (NS, resolver) at the top level. Always serialises to valid JSON."""
    if proto == "vless":
        settings = {"vnext": [{"address": "127.0.0.1", "port": port,
                               "users": [{"encryption": "none", "id": ident, "level": 8}]}]}
    elif proto == "vmess":
        settings = {"vnext": [{"address": "127.0.0.1", "port": port,
                               "users": [{"id": ident, "alterId": 0, "security": "auto", "level": 8}]}]}
    elif proto == "shadowsocks":
        settings = {"servers": [{"address": "127.0.0.1", "port": port, "method": method or SS_DEFAULT_METHOD,
                                 "password": ident, "level": 8}]}
    else:
        settings = {"servers": [{"address": "127.0.0.1", "port": port, "password": ident, "level": 8}]}
    cfg = {
        "inbounds": [],
        "outbounds": [{
            "mux": {"enabled": False},
            "protocol": proto,
            "settings": settings,
            "streamSettings": {"network": "tcp"},
            "tag": proto.upper()
        }],
        "policy": {"levels": {"8": {"connIdle": 300, "downlinkOnly": 1, "handshake": 4, "uplinkOnly": 1}}},
        "version": "645",
        "slowdnsEnabled": "true",
        "slowdnsServer": ns,
        "dnsResolver": resolver,
        "protections": {}
    }
    if pubkey:                                       # one file with everything: V2Ray account + DNSTT NS, resolver and key
        cfg["slowdnsPublicKey"] = pubkey
    return cfg


# --- V2RAY SUBSCRIPTION (live "banner": info lines + usage headers, refreshed by the client app) ---
V2_SUB_KEY_FILE = os.path.join(V2_DATA_DIR, "sub.key")
V2_ADMIN_MSG_DIR = DB_DIR + "/admin_messages"
V2_ADMIN_MSG_GLOBAL = DB_DIR + "/admin_message_global.txt"
V2_SUB_RE = re.compile(r'^/sub/([A-Za-z0-9_-]{2,24})/([0-9a-f]{32})$')
_V2_GB = 1073741824.0

def v2_sub_secret():
    """Random server-side key (created once) used to sign per-account subscription tokens."""
    try:
        with open(V2_SUB_KEY_FILE, "r") as f:
            k = f.read().strip()
            if len(k) >= 32:
                return k
    except OSError:
        pass
    k = secrets.token_hex(24)
    os.makedirs(os.path.dirname(V2_SUB_KEY_FILE), exist_ok=True)
    fd = os.open(V2_SUB_KEY_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(k)
    return k

def v2_sub_token(name, u):
    msg = ("%s:%s" % (name, u.get("id", ""))).encode()
    return hmac.new(v2_sub_secret().encode(), msg, hashlib.sha256).hexdigest()[:32]

def v2_retitle(link, title):
    """Replace the profile name (remark) of a vmess/vless/trojan share link."""
    if link.startswith("vmess://"):
        try:
            b = link[8:]
            obj = json.loads(base64.b64decode(b + "=" * (-len(b) % 4)).decode("utf-8"))
            obj["ps"] = title
            raw = json.dumps(obj, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
            return "vmess://" + base64.b64encode(raw).decode()
        except Exception:
            return link
    return link.split("#", 1)[0] + "#" + quote(title, safe="")

def v2_info_link(title):
    """Non-working placeholder profile whose NAME carries a line of account info (shows as a banner row)."""
    return ("vless://00000000-0000-0000-0000-000000000000@127.0.0.1:1"
            "?encryption=none&type=tcp#" + quote(title, safe=""))

def v2_read_admin_msg(name):
    for p in ("%s/%s.txt" % (V2_ADMIN_MSG_DIR, name), V2_ADMIN_MSG_GLOBAL):
        try:
            if os.path.isfile(p) and os.path.getsize(p) > 0:
                with open(p, "r", encoding="utf-8", errors="ignore") as f:
                    t = f.read(600).replace("\r", " ").replace("\n", " ").strip()
                if t:
                    return t
        except OSError:
            pass
    return ""

def v2_build_subscription(mod, name, u, with_info=True):
    """Returns (headers, body_bytes) for one account."""
    st, usage = mod.load_settings(), mod.load_usage()
    now = int(time.time())
    usg = usage["users"].get(name, {})
    status = mod.user_status(u, usg, now)
    used, today = int(usg.get("total", 0)), int(usg.get("daily", 0))
    up, down = int(usg.get("up", 0)), int(usg.get("down", 0))
    tl = mod.quota_bytes(u.get("total_gb", 0))
    dl = mod.quota_bytes(u.get("daily_gb", 0))
    exp = int(u.get("expiry", 0) or 0)

    icon = {"active": "🟢", "locked": "🟡", "expired": "🔴", "quota": "🔴", "daily": "🟠"}.get(status, "⚪")
    stext = mod.STATUS_TEXT.get(status, (status,))[0]
    if exp:
        left = exp - now
        if left <= 0:
            exp_line = "📅 Expired %s" % fmt_eat(exp)
        else:
            d, h = left // 86400, (left % 86400) // 3600
            exp_line = "📅 Expires %s • %s" % (fmt_eat(exp),
                                               ("%dd %dh left" % (d, h)) if d else ("%dh left" % h))
    else:
        exp_line = "📅 Never expires ∞"
    if tl > 0:
        pct = min(100, int(used * 100 / tl))
        filled = (pct * 10 + 50) // 100
        bar = "▰" * filled + "▱" * (10 - filled)
        total_line = "📊 %s %d%% • %.2f/%s GB" % (bar, pct, used / _V2_GB, v2_fmt(float(u.get("total_gb", 0))))
    else:
        total_line = "📊 Used %.2f GB • Unlimited" % (used / _V2_GB)
    info = ["%s %s • %s" % (icon, name, stext), exp_line, total_line]
    if dl > 0:
        info.append("📈 Today %.2f/%s GB" % (today / _V2_GB, v2_fmt(float(u.get("daily_gb", 0)))))
    msg = v2_read_admin_msg(name)
    if msg:
        info.append("📢 " + msg)

    links = []
    if with_info:
        links += [v2_info_link(t) for t in info]
    if status == "active":
        short = {"Link TLS": "TLS", "Link none TLS": "NTLS", "Link GRPC": "gRPC",
                 "Link XHTTP": "XHTTP", "Link XHTTP none TLS": "XHTTP-NTLS"}
        build = getattr(mod, "_build_share_links", None)
        pairs = build(st, name, u) if build else [(l, k) for l, k in mod.build_links(st, name, u)
                                                  if l.startswith("Link")]
        for label, link in pairs:
            links.append(v2_retitle(link, "%s %s • %s" % (icon, name, short.get(label, label))))
    body = base64.b64encode("\n".join(links).encode("utf-8"))

    ui = ["upload=%d" % up, "download=%d" % down]
    if tl > 0:
        ui.append("total=%d" % tl)
    if exp:
        ui.append("expire=%d" % exp)
    headers = {
        "Content-Type": "text/plain; charset=utf-8",
        "Subscription-Userinfo": "; ".join(ui),
        "Profile-Title": "base64:" + base64.b64encode(("🦜 " + name).encode("utf-8")).decode(),
        "Profile-Update-Interval": "1",
        "Content-Disposition": 'attachment; filename="%s"' % name,
        "Cache-Control": "no-store",
        "announce": "base64:" + base64.b64encode(" | ".join(info).encode("utf-8")).decode(),
    }
    return headers, body


# --- V2RAY USAGE PAGE (public, token-protected link the client opens in a normal browser) ---
V2_USAGE_RE = re.compile(r'^/u/([A-Za-z0-9_-]{2,24})/([0-9a-f]{32})(/data)?$')
V2_PROTO_LABEL = {"vless": "VLESS", "vmess": "VMess", "trojan": "Trojan", "shadowsocks": "Shadowsocks"}

V2_USAGE_PAGE = r'''<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="robots" content="noindex,nofollow">
<meta name="referrer" content="no-referrer">
<meta name="theme-color" content="#070b16">
<title>%%NAME%% • Usage</title>
<style>
:root{--bg:#070b16;--tx:#eaf0ff;--mut:#8b97b8;--card:rgba(255,255,255,.055);--bd:rgba(255,255,255,.11);--trk:rgba(255,255,255,.09);
--a:#22d3ee;--b:#818cf8;--ok:#34d399;--warn:#fbbf24;--bad:#fb7185;--sh:0 20px 60px rgba(0,0,0,.45);--blob1:#4f46e5;--blob2:#06b6d4;--blob3:#c026d3}
@media (prefers-color-scheme:light){:root{--bg:#eef2ff;--tx:#0f172a;--mut:#5b6785;--card:rgba(255,255,255,.72);--bd:rgba(15,23,42,.08);--trk:rgba(15,23,42,.09);--sh:0 20px 50px rgba(79,70,229,.14);--blob1:#a5b4fc;--blob2:#67e8f9;--blob3:#f0abfc}.proto{color:#0e7490}}
*{box-sizing:border-box;margin:0;padding:0;-webkit-tap-highlight-color:transparent}
html,body{min-height:100%}
body{font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"Helvetica Neue",Arial,sans-serif;background:var(--bg);color:var(--tx);overflow-x:hidden;line-height:1.35}
.bg{position:fixed;inset:0;z-index:0;overflow:hidden;pointer-events:none}
.bg i{position:absolute;border-radius:50%;filter:blur(90px);opacity:.38;animation:fl 18s ease-in-out infinite alternate}
.bg i:nth-child(1){width:420px;height:420px;background:var(--blob1);top:-120px;left:-100px}
.bg i:nth-child(2){width:380px;height:380px;background:var(--blob2);bottom:-120px;right:-80px;animation-delay:-6s}
.bg i:nth-child(3){width:300px;height:300px;background:var(--blob3);top:45%;left:55%;opacity:.22;animation-delay:-12s}
@keyframes fl{to{transform:translate(60px,40px) scale(1.15)}}
.wrap{position:relative;z-index:1;max-width:560px;margin:0 auto;padding:max(22px,env(safe-area-inset-top)) 16px 40px}
.top{display:flex;align-items:center;gap:12px;margin-bottom:22px;animation:up .6s both}
.logo{width:46px;height:46px;border-radius:14px;background:linear-gradient(135deg,var(--a),var(--b));display:grid;place-items:center;font-size:24px;box-shadow:0 8px 24px rgba(99,102,241,.45);overflow:hidden;flex:none}
.logo img{width:100%;height:100%;object-fit:cover}
.brand{font-weight:700;font-size:17px;letter-spacing:.2px}
.brand small{display:block;font-weight:500;font-size:12px;color:var(--mut);margin-top:1px}
.pill{margin-left:auto;display:flex;align-items:center;gap:7px;padding:7px 13px;border-radius:99px;font-size:12.5px;font-weight:700;background:var(--card);border:1px solid var(--bd);backdrop-filter:blur(14px);-webkit-backdrop-filter:blur(14px);white-space:nowrap}
.pill b{width:8px;height:8px;border-radius:50%;background:var(--mut)}
.pill.ok{color:var(--ok)}.pill.ok b{background:var(--ok);box-shadow:0 0 0 0 var(--ok);animation:pu 2s infinite}
.pill.warn{color:var(--warn)}.pill.warn b{background:var(--warn)}
.pill.bad{color:var(--bad)}.pill.bad b{background:var(--bad)}
@keyframes pu{0%{box-shadow:0 0 0 0 rgba(52,211,153,.55)}70%{box-shadow:0 0 0 9px rgba(52,211,153,0)}100%{box-shadow:0 0 0 0 rgba(52,211,153,0)}}
.card{background:var(--card);border:1px solid var(--bd);border-radius:26px;backdrop-filter:blur(18px);-webkit-backdrop-filter:blur(18px);box-shadow:var(--sh);padding:22px;animation:up .7s both}
@keyframes up{from{opacity:0;transform:translateY(18px)}to{opacity:1;transform:none}}
.hello{font-size:13px;color:var(--mut);font-weight:600;text-transform:uppercase;letter-spacing:1.4px}
.uname{font-size:28px;font-weight:800;margin:2px 0 4px;word-break:break-all;background:linear-gradient(90deg,var(--tx),var(--a));-webkit-background-clip:text;background-clip:text;-webkit-text-fill-color:transparent}
.proto{display:inline-block;font-size:11.5px;font-weight:700;padding:3px 10px;border-radius:99px;background:linear-gradient(90deg,rgba(34,211,238,.18),rgba(129,140,248,.18));border:1px solid var(--bd);color:var(--a);letter-spacing:.5px}
.hero{display:flex;flex-direction:column;align-items:center;margin-top:18px}
.ring{position:relative;width:230px;height:230px}
.ring svg{width:100%;height:100%;transform:rotate(-90deg);overflow:visible}
.ring .trk{fill:none;stroke:var(--trk);stroke-width:15}
.ring .bar{fill:none;stroke:url(#g1);stroke-width:15;stroke-linecap:round;stroke-dasharray:578;stroke-dashoffset:578;transition:stroke-dashoffset 1.4s cubic-bezier(.2,.8,.2,1);filter:drop-shadow(0 0 10px rgba(34,211,238,.55))}
.ring.warn .bar{stroke:url(#g2);filter:drop-shadow(0 0 10px rgba(251,191,36,.55))}
.ring.bad .bar{stroke:url(#g3);filter:drop-shadow(0 0 10px rgba(251,113,133,.55))}
.ring.inf .bar{stroke-dasharray:3 13;stroke-dashoffset:0;animation:spin 22s linear infinite;transform-origin:center;transition:none}
@keyframes spin{to{transform:rotate(360deg)}}
.ctr{position:absolute;inset:0;display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center}
.pct{font-size:50px;font-weight:800;letter-spacing:-1.5px;line-height:1}
.pct sup{font-size:22px;font-weight:700;color:var(--mut);margin-left:2px;vertical-align:top;position:relative;top:6px}
.csub{font-size:12.5px;color:var(--mut);font-weight:600;margin-top:6px;text-transform:uppercase;letter-spacing:1.2px}
.line{margin-top:16px;text-align:center;font-size:15px;color:var(--mut)}
.line b{color:var(--tx);font-weight:700}
.rem{margin-top:6px;font-size:13px;color:var(--mut)}
.rem b{color:var(--ok)}
.notice{margin-top:16px;padding:12px 14px;border-radius:16px;font-size:13.5px;font-weight:600;display:none;border:1px solid var(--bd)}
.notice.show{display:block}
.notice.warn{background:rgba(251,191,36,.12);color:var(--warn)}
.notice.bad{background:rgba(251,113,133,.12);color:var(--bad)}
.msg{display:none;margin-top:14px;padding:13px 15px;border-radius:16px;font-size:13.5px;background:linear-gradient(90deg,rgba(34,211,238,.12),rgba(129,140,248,.12));border:1px solid var(--bd)}
.msg.show{display:flex;gap:10px;align-items:flex-start}
.grid{display:grid;grid-template-columns:1fr 1fr;gap:12px;margin-top:14px}
.tile{background:var(--card);border:1px solid var(--bd);border-radius:20px;padding:15px 16px;backdrop-filter:blur(14px);-webkit-backdrop-filter:blur(14px);animation:up .8s both}
.tile:nth-child(2){animation-delay:.07s}.tile:nth-child(3){animation-delay:.14s}.tile:nth-child(4){animation-delay:.21s}
.ti{width:34px;height:34px;border-radius:11px;display:grid;place-items:center;font-size:17px;margin-bottom:10px;background:linear-gradient(135deg,rgba(34,211,238,.2),rgba(129,140,248,.2))}
.tl{font-size:12px;color:var(--mut);font-weight:600;text-transform:uppercase;letter-spacing:1px}
.tv{font-size:21px;font-weight:800;margin-top:3px;letter-spacing:-.3px}
.tv small{font-size:12.5px;color:var(--mut);font-weight:600}
.mini{height:6px;border-radius:9px;background:var(--trk);margin-top:10px;overflow:hidden}
.mini i{display:block;height:100%;width:0;border-radius:9px;background:linear-gradient(90deg,var(--a),var(--b));transition:width 1.2s cubic-bezier(.2,.8,.2,1)}
.mini i.warn{background:linear-gradient(90deg,#fbbf24,#f97316)}.mini i.bad{background:linear-gradient(90deg,#fb7185,#e11d48)}
.exp{margin-top:14px;animation:up .9s both}
.exph{display:flex;justify-content:space-between;align-items:center;margin-bottom:14px}
.exph span{font-size:12px;color:var(--mut);font-weight:600;text-transform:uppercase;letter-spacing:1px}
.exph em{font-style:normal;font-size:13px;font-weight:700}
.cd{display:grid;grid-template-columns:repeat(4,1fr);gap:9px}
.cd div{text-align:center;padding:12px 4px;border-radius:16px;background:var(--trk)}
.cd b{display:block;font-size:26px;font-weight:800;font-variant-numeric:tabular-nums;line-height:1}
.cd small{display:block;font-size:11px;color:var(--mut);margin-top:5px;font-weight:600;text-transform:uppercase;letter-spacing:.8px}
.cd.inf div{display:none}.cd.inf .infb{display:block;grid-column:1/-1;font-size:19px;font-weight:800;padding:16px 10px}
.infb{display:none}
.foot{display:flex;align-items:center;justify-content:space-between;margin-top:20px;font-size:12.5px;color:var(--mut);animation:up 1s both}
.live{display:flex;align-items:center;gap:7px}
.live b{width:7px;height:7px;border-radius:50%;background:var(--ok);animation:pu 2s infinite}
.live.off b{background:var(--bad);animation:none}
button.rf{font:inherit;font-weight:700;font-size:12.5px;color:var(--tx);background:var(--card);border:1px solid var(--bd);border-radius:99px;padding:8px 15px;cursor:pointer;backdrop-filter:blur(14px);-webkit-backdrop-filter:blur(14px)}
button.rf:active{transform:scale(.95)}
.copy{text-align:center;margin-top:18px;font-size:11.5px;color:var(--mut);opacity:.75}
.err{display:none;text-align:center;padding:40px 10px}
.err h2{font-size:22px;margin-bottom:8px}.err p{color:var(--mut);font-size:14px}
body.dead .main{display:none}body.dead .err{display:block}
@media (min-width:600px){.ring{width:250px;height:250px}.uname{font-size:32px}}
@media (prefers-reduced-motion:reduce){*{animation:none!important;transition:none!important}}
</style>
</head>
<body>
<div class="bg"><i></i><i></i><i></i></div>
<div class="wrap">
  <div class="top">
    <div class="logo">%%LOGO%%</div>
    <div class="brand">%%PANEL%%<small>Account usage</small></div>
    <div class="pill" id="pill"><b></b><span id="st">…</span></div>
  </div>

  <div class="err card"><h2>Account not available</h2><p>This link is no longer valid or the account was removed.<br>Please contact your provider.</p></div>

  <div class="main">
    <div class="card">
      <div class="hello">Welcome back</div>
      <div class="uname">%%NAME%%</div>
      <span class="proto" id="proto">—</span>

      <div class="hero">
        <div class="ring" id="ring">
          <svg viewBox="0 0 200 200">
            <defs>
              <linearGradient id="g1" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#22d3ee"/><stop offset="1" stop-color="#818cf8"/></linearGradient>
              <linearGradient id="g2" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#fbbf24"/><stop offset="1" stop-color="#f97316"/></linearGradient>
              <linearGradient id="g3" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#fb7185"/><stop offset="1" stop-color="#e11d48"/></linearGradient>
            </defs>
            <circle class="trk" cx="100" cy="100" r="92"/>
            <circle class="bar" id="bar" cx="100" cy="100" r="92"/>
          </svg>
          <div class="ctr"><div class="pct" id="pct">0<sup>%</sup></div><div class="csub" id="csub">used</div></div>
        </div>
        <div class="line" id="line">&nbsp;</div>
        <div class="rem" id="rem"></div>
      </div>
      <div class="notice" id="notice"></div>
      <div class="msg" id="msg"><span>📢</span><span id="msgt"></span></div>
    </div>

    <div class="grid">
      <div class="tile"><div class="ti">📈</div><div class="tl">Today</div><div class="tv" id="today">0</div><div class="mini" id="tbar" style="display:none"><i></i></div></div>
      <div class="tile"><div class="ti">🖲️</div><div class="tl">Devices</div><div class="tv" id="dev">—</div></div>
      <div class="tile"><div class="ti">⬇️</div><div class="tl">Download</div><div class="tv" id="down">0</div></div>
      <div class="tile"><div class="ti">⬆️</div><div class="tl">Upload</div><div class="tv" id="up">0</div></div>
      <div class="tile"><div class="ti">⚡</div><div class="tl">Live speed &#8595;</div><div class="tv" id="rdn">0 B/s</div></div>
      <div class="tile"><div class="ti">⚡</div><div class="tl">Live speed &#8593;</div><div class="tv" id="rup">0 B/s</div></div>
      <div class="tile"><div class="ti">🚀</div><div class="tl">Max speed &#8595;</div><div class="tv" id="pdn">0 B/s</div></div>
      <div class="tile"><div class="ti">🚀</div><div class="tl">Max speed &#8593;</div><div class="tv" id="pup">0 B/s</div></div>
    </div>

    <div class="card exp">
      <div class="exph"><span>⏳ Time remaining</span><em id="edate">—</em></div>
      <div class="cd" id="cd">
        <div><b id="cd-d">0</b><small>Days</small></div>
        <div><b id="cd-h">0</b><small>Hours</small></div>
        <div><b id="cd-m">0</b><small>Min</small></div>
        <div><b id="cd-s">0</b><small>Sec</small></div>
        <div class="infb">∞ Never expires</div>
      </div>
      <div class="mini" id="vbar" style="display:none;margin-top:14px"><i></i></div>
    </div>

    <div class="foot">
      <div class="live" id="live"><b></b><span id="lt">Live</span></div>
      <button class="rf" id="rf" type="button">⟳ Refresh</button>
    </div>
  </div>
  <div class="copy">%%PANEL%% • Private link — don't share it with others</div>
</div>

<script>
(function(){
var $=function(i){return document.getElementById(i)};
var GB=1073741824,MB=1048576,C=578;
var D=null,off=0,lastOk=0,S={};
function fb(n){n=Math.max(0,n||0);if(n>=GB)return(n/GB).toFixed(2)+' GB';if(n>=MB)return(n/MB).toFixed(1)+' MB';if(n>=1024)return Math.round(n/1024)+' KB';return Math.round(n)+' B'}
function fr(n){n=Math.max(0,Math.round(n||0));return fb(n)+'/s'}
function ease(t){return 1-Math.pow(1-t,3)}
function tween(key,to,fn,ms){
  var from=S[key]||0;S[key]=to;if(from===to){fn(to);return}
  var t0=performance.now();ms=ms||900;
  (function f(t){var p=Math.min(1,(t-t0)/ms);fn(from+(to-from)*ease(p));if(p<1)requestAnimationFrame(f)})(t0);
}
function cls(p){return p>=90?'bad':p>=70?'warn':''}
function render(d){
  D=d;off=d.now-Date.now()/1000;lastOk=Date.now();
  var st=d.status,k=st==='active'?'ok':(st==='locked'||st==='daily')?'warn':'bad';
  $('pill').className='pill '+k;$('st').textContent=d.status_text||st;
  $('proto').textContent=d.proto_label;
  var ring=$('ring'),bar=$('bar');
  if(d.total_bytes>0){
    var p=d.pct_total||0,c=cls(p);
    ring.className='ring '+c;
    bar.style.strokeDashoffset=C*(1-p/100);
    tween('pct',p,function(v){$('pct').innerHTML=Math.round(v)+'<sup>%</sup>'},1100);
    $('csub').textContent='used';
    $('line').innerHTML='<b>'+fb(d.used)+'</b> of <b>'+fb(d.total_bytes)+'</b>';
    var left=Math.max(0,d.total_bytes-d.used);
    $('rem').innerHTML='<b>'+fb(left)+'</b> remaining';
  }else{
    ring.className='ring inf';bar.style.strokeDashoffset=0;
    $('pct').innerHTML='∞';$('csub').textContent='Unlimited data';
    $('line').innerHTML='<b>'+fb(d.used)+'</b> used so far';$('rem').textContent='';
  }
  tween('today',d.today,function(v){$('today').innerHTML=fb(v)+(d.daily_bytes>0?' <small>/ '+fb(d.daily_bytes)+'</small>':'')});
  var tb=$('tbar');
  if(d.daily_bytes>0){var tp=Math.min(100,d.today*100/d.daily_bytes);tb.style.display='block';var i=tb.firstChild;i.className=cls(tp);i.style.width=tp+'%'}else tb.style.display='none';
  tween('down',d.down,function(v){$('down').textContent=fb(v)});
  tween('up',d.up,function(v){$('up').textContent=fb(v)});
  $('rdn').textContent=fr(d.rate_down);$('rup').textContent=fr(d.rate_up);
  $('pdn').textContent=fr(Math.max(d.peak_down||0,d.rate_down||0));$('pup').textContent=fr(Math.max(d.peak_up||0,d.rate_up||0));
  $('dev').textContent='Unlimited';
  $('edate').textContent=d.expiry?d.expiry_date:'Never';
  var vb=$('vbar');
  if(d.expiry&&d.created&&d.expiry>d.created){var tot=d.expiry-d.created,el=Math.min(tot,Math.max(0,d.now-d.created)),vp=el*100/tot;vb.style.display='block';var j=vb.firstChild;j.className=cls(vp);j.style.width=vp+'%'}else vb.style.display='none';
  var n=$('notice'),txt='';
  if(st==='expired')txt='Your account has expired. Please contact your provider to renew.';
  else if(st==='quota')txt='You have used all of your data. Please contact your provider to top up.';
  else if(st==='daily')txt='Daily data limit reached. It will reset automatically.';
  else if(st==='locked')txt='This account is temporarily locked. Please contact your provider.';
  else if(d.total_bytes>0&&d.pct_total>=90)txt='You are almost out of data.';
  else if(d.expiry&&d.expiry-d.now<3*86400&&d.expiry>d.now)txt='Your account expires soon.';
  if(txt){n.textContent=txt;n.className='notice show '+(k==='bad'||d.pct_total>=90?'bad':'warn')}else n.className='notice';
  var m=$('msg');if(d.message){$('msgt').textContent=d.message;m.className='msg show'}else m.className='msg';
  tick();
}
function tick(){
  if(!D)return;
  var cd=$('cd');
  if(!D.expiry){cd.className='cd inf'}
  else{
    cd.className='cd';
    var l=Math.max(0,Math.floor(D.expiry-(Date.now()/1000+off)));
    $('cd-d').textContent=Math.floor(l/86400);
    $('cd-h').textContent=Math.floor(l%86400/3600);
    $('cd-m').textContent=Math.floor(l%3600/60);
    $('cd-s').textContent=l%60;
  }
  var a=Math.round((Date.now()-lastOk)/1000),lv=$('live');
  if(a>20){lv.className='live off';$('lt').textContent='Reconnecting…'}
  else{lv.className='live';$('lt').textContent=a<3?'Live • just now':'Live • '+a+'s ago'}
}
var base=location.pathname.replace(/\/+$/,'');
function load(){
  return fetch(base+'/data',{cache:'no-store'}).then(function(r){
    if(r.status===404){document.body.className='dead';return null}
    if(!r.ok)throw new Error(r.status);return r.json();
  }).then(function(d){if(d)render(d)}).catch(function(){});
}
$('rf').onclick=function(){var b=this;b.textContent='…';load().then(function(){b.textContent='⟳ Refresh'})};
setInterval(function(){if(!document.hidden)load()},3000);
setInterval(tick,1000);
document.addEventListener('visibilitychange',function(){if(!document.hidden)load()});
load();
})();
</script>
</body>
</html>
'''

def v2_usage_data(mod, name, u):
    """Public-safe account summary (no UUID / password / links)."""
    now = int(time.time())
    usage = mod.load_usage()
    s = v2_summary(mod, name, u, usage, now)
    fresh = now - int(usage.get("ts", 0) or 0) <= 15      # the limiter daemon refreshes the speed every ~3 s
    tl = mod.quota_bytes(u.get("total_gb", 0))
    dl = mod.quota_bytes(u.get("daily_gb", 0))
    exp = int(u.get("expiry", 0) or 0)
    return {
        "name": name, "now": now,
        "proto_label": V2_PROTO_LABEL.get(s["proto"], str(s["proto"] or "V2Ray").upper()),
        "status": s["status"], "status_text": s["status_text"],
        "used": s["used"], "today": s["today"], "up": s["up"], "down": s["down"],
        "rate_up": int(s.get("rate_up", 0)) if fresh else 0, "rate_down": int(s.get("rate_down", 0)) if fresh else 0,
        "peak_up": int(s.get("peak_up", 0)), "peak_down": int(s.get("peak_down", 0)),
        "total_bytes": int(tl) if tl > 0 else 0, "daily_bytes": int(dl) if dl > 0 else 0,
        "pct_total": s["pct_total"], "pct_daily": s["pct_daily"],
        "conn_limit": s["conn_limit"], "created": int(s.get("created", 0) or 0),
        "expiry": exp,
        "expiry_date": fmt_eat(exp) if exp else "Never",
        "message": v2_read_admin_msg(name),
    }

def v2_usage_page_html(name):
    creds = get_panel_creds()
    pname = html_escape(creds.get("PANEL_NAME") or DEFAULT_PANEL_NAME)
    logo = creds.get("PANEL_LOGO") or DEFAULT_PANEL_LOGO
    if logo == "custom" and os.path.exists(LOGO_PATH):
        logo_html = '<img src="/api/logo.png" alt="">'
    else:
        logo_html = html_escape(logo)
    return (V2_USAGE_PAGE.replace("%%NAME%%", html_escape(name))
            .replace("%%PANEL%%", pname).replace("%%LOGO%%", logo_html))


# =====================================================================================
# BACKUP / RESTORE, BACKGROUND JOBS, SERVER REINSTALL, PROTOCOL CONTROL  (admin only)
# =====================================================================================
import io
import tarfile
import tempfile
import zlib
import urllib.request

# Backups use the SAME archive layout as the menu (Backup User Data / Restore User Data):
#   visibleTech/  users.db, resellers.db, bandwidth/, v2ray/, ssl/, dns_info.conf, panel.conf, ... + backup_meta
# so a file made here restores in the menu, and a file made by the menu restores here.
BACKUP_SETTINGS_FILE = DB_DIR + "/backup_settings.json"
DEFAULT_BACKUP_DIR = "/root"                    # same folder the menu uses by default
BACKUP_ROOT_NAME = "visibleTech"                # top folder inside the archive (same as the menu)
BACKUP_NAME_RE = re.compile(r'^visibleTech[A-Za-z0-9._-]{0,100}\.tar\.gz$')
BACKUP_AUTO_RE = re.compile(r'^visibleTech_users_\d{8}-\d{6}[A-Za-z0-9-]*\.tar\.gz$')   # only these are pruned
BACKUP_MAX_UPLOAD = 1024 * 1024 * 1024          # 1 GB
BAD_BACKUP_DIRS = {"/", "/etc", "/bin", "/sbin", "/usr", "/lib", "/lib64", "/boot", "/dev",
                   "/proc", "/sys", "/run", "/var", "/home", "/tmp"}
SSH_LIMITER_SERVICE = "visibleTech-limiter"
BACKUP_DOWNLOADED = {}                          # name -> time it was fully downloaded (this panel run)


# ---------------- Telegram auto-backup (same config file, cron timer and sender as the menu: option 25) ----------------
TG_CONF = "/etc/visibleTech-tgbackup.conf"
TG_CRON = "/etc/cron.d/visibleTech-tgbackup"
TG_TOKEN_RE = re.compile(r'^[0-9]{5,15}:[A-Za-z0-9_-]{20,80}$')
TG_CHAT_RE = re.compile(r'^(-?[0-9]{5,20}|@[A-Za-z0-9_]{4,40})$')


def tg_sched_valid(mode, val):
    val = str(val)
    if mode == "min":
        return bool(re.match(r'^[0-9]{1,2}$', val)) and 1 <= int(val) <= 30 and 60 % int(val) == 0
    if mode == "hour":
        return bool(re.match(r'^[0-9]{1,2}$', val)) and 1 <= int(val) <= 12 and 24 % int(val) == 0
    if mode == "daily":
        toks = val.split(",")
        if not 1 <= len(toks) <= 6:
            return False
        for t in toks:
            m = re.match(r'^([0-9]{1,2}):([0-9]{2})$', t)
            if not m or int(m.group(1)) > 23 or int(m.group(2)) > 59:
                return False
        return True
    return False


def tg_norm_times(val):
    out = set()
    for t in str(val).replace(" ", "").split(","):
        m = re.match(r'^([0-9]{1,2}):([0-9]{2})$', t)
        if m:
            out.add("%02d:%02d" % (int(m.group(1)), int(m.group(2))))
    return ",".join(sorted(out))


def tg_sched_label(mode, val):
    if mode == "min":
        n = int(val)
        return "every minute" if n == 1 else "every %d minutes" % n
    if mode == "hour":
        n = int(val)
        return "every hour" if n == 1 else "every %d hours" % n
    return "every day at %s EAT" % str(val).replace(",", ", ")


def tg_default_source():
    s = re.sub(r'[^a-z0-9_-]', '-', socket.gethostname().lower())[:24]
    return s or "server"


def tg_load():
    c = {"on": False, "token": "", "chat": "", "thread": "", "source": "", "keep": 3, "mode": "min", "val": "2"}
    try:
        with open(TG_CONF) as f:
            for line in f:
                m = re.match(r'^([A-Z_]+)=(.*)$', line.rstrip("\n"))
                if not m:
                    continue
                try:
                    parts = shlex.split(m.group(2))
                    v = parts[0] if parts else ""
                except ValueError:
                    continue
                k = m.group(1)
                if k == "TG_ON":
                    c["on"] = (v == "1")
                elif k == "TG_TOKEN":
                    c["token"] = v
                elif k == "TG_CHAT":
                    c["chat"] = v
                elif k == "TG_THREAD":
                    c["thread"] = v
                elif k == "TG_SOURCE":
                    c["source"] = v
                elif k == "TG_KEEP" and v.isdigit() and int(v) >= 1:
                    c["keep"] = int(v)
                elif k == "TG_SCHED_MODE":
                    c["mode"] = v
                elif k == "TG_SCHED_VAL":
                    c["val"] = v
    except OSError:
        pass
    if not tg_sched_valid(c["mode"], c["val"]):
        c["mode"], c["val"] = "min", "2"
    if not c["source"]:
        c["source"] = tg_default_source()
    return c


def tg_save(c):
    text = "TG_ON=%s\nTG_TOKEN=%s\nTG_CHAT=%s\nTG_THREAD=%s\nTG_SOURCE=%s\nTG_KEEP=%s\nTG_SCHED_MODE=%s\nTG_SCHED_VAL=%s\n" % (
        "1" if c["on"] else "0", shlex.quote(c["token"]), shlex.quote(c["chat"]), shlex.quote(c["thread"]),
        shlex.quote(c["source"]), shlex.quote(str(c["keep"])), shlex.quote(c["mode"]), shlex.quote(str(c["val"])))
    tmp = TG_CONF + ".tmp"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.write(text)
    os.chmod(tmp, 0o600)
    os.replace(tmp, TG_CONF)


def tg_cron_fields(mode, val):
    if mode == "min":
        return ["*/%d * * * *" % int(val)]
    if mode == "hour":
        return ["0 */%d * * *" % int(val)]
    out = []
    for t in str(val).split(","):
        h, m = t.split(":")
        out.append("%d %d * * *" % (int(m), int(h)))
    return out


def tg_cron_on(c):
    lines = ["SHELL=/bin/sh", "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"]
    for fld in tg_cron_fields(c["mode"], c["val"]):
        lines.append("%s root %s --tg-backup >/dev/null 2>&1" % (fld, MENU_SCRIPT))
    os.makedirs("/etc/cron.d", exist_ok=True)
    with open(TG_CRON, "w") as f:
        f.write("\n".join(lines) + "\n")
    os.chmod(TG_CRON, 0o644)
    for svc in ("cron", "crond"):
        try:
            if subprocess.run(["systemctl", "enable", "--now", svc], capture_output=True, timeout=20).returncode == 0:
                break
        except Exception:
            pass


def tg_cron_off():
    try:
        os.remove(TG_CRON)
    except OSError:
        pass


def tg_public(c):
    return {"on": c["on"], "has_token": bool(c["token"]), "chat": c["chat"], "thread": c["thread"],
            "source": c["source"], "keep": c["keep"], "mode": c["mode"], "val": c["val"],
            "label": tg_sched_label(c["mode"], c["val"]), "cron": os.path.exists(TG_CRON)}


def tg_send_test(c):
    import urllib.request, urllib.parse, urllib.error
    data = {"chat_id": c["chat"], "text": "\u2705 Telegram backup test from #%s (%s EAT)" % (c["source"], time.strftime("%Y-%m-%d %H:%M"))}
    if c["thread"] and c["thread"] != "0":
        data["message_thread_id"] = c["thread"]
    req = urllib.request.Request("https://api.telegram.org/bot%s/sendMessage" % c["token"],
                                 data=urllib.parse.urlencode(data).encode())
    try:
        with urllib.request.urlopen(req, timeout=25) as r:
            resp = json.loads(r.read().decode("utf-8", "replace"))
    except urllib.error.HTTPError as e:
        try:
            resp = json.loads(e.read().decode("utf-8", "replace"))
        except Exception:
            resp = {}
    except Exception:
        raise RuntimeError("No answer from Telegram. Is api.telegram.org blocked on this server?")
    if not resp.get("ok"):
        raise RuntimeError("Telegram: %s" % (str(resp.get("description") or "not accepted. Check the token and chat ID (press Start in your bot first)")[:160]))



def backup_clean_dir(path):
    raw = str(path or "").strip()
    if (not raw.startswith("/") or ".." in raw.split("/") or len(raw) > 200
            or re.search(r'[\x00-\x1f]', raw)):
        raise ValueError("Folder must be a full path such as /root")
    norm = os.path.normpath(raw)
    if norm in BAD_BACKUP_DIRS:
        raise ValueError("Choose a dedicated folder, not %s itself" % norm)
    return norm


def backup_settings_load():
    d = {"dir": DEFAULT_BACKUP_DIR, "keep": 10}
    try:
        with open(BACKUP_SETTINGS_FILE) as f:
            s = json.load(f)
        if isinstance(s, dict):
            if isinstance(s.get("dir"), str) and s["dir"].strip():
                d["dir"] = s["dir"].strip()
            if isinstance(s.get("keep"), int) and 1 <= s["keep"] <= 200:
                d["keep"] = s["keep"]
    except (OSError, ValueError):
        pass
    return d


def backup_settings_save(d):
    os.makedirs(DB_DIR, exist_ok=True)
    tmp = BACKUP_SETTINGS_FILE + ".tmp"
    with open(tmp, "w") as f:
        json.dump(d, f, indent=2)
    os.chmod(tmp, 0o600)
    os.replace(tmp, BACKUP_SETTINGS_FILE)


def backup_dir():
    d = backup_settings_load()["dir"]
    try:
        d = backup_clean_dir(d)
    except ValueError:
        d = DEFAULT_BACKUP_DIR
    os.makedirs(d, mode=0o700, exist_ok=True)
    return d


def backup_path(name):
    """Full path of an existing backup file, or None (name is validated, no path tricks)."""
    name = str(name or "")
    if not BACKUP_NAME_RE.match(name):
        return None
    p = os.path.join(backup_dir(), name)
    return p if os.path.isfile(p) else None


def backup_info(path):
    st = os.stat(path)
    name = os.path.basename(path)
    return {"name": name, "size": st.st_size, "created": int(st.st_mtime),
            "created_text": time.strftime("%Y-%m-%d %H:%M", time.localtime(st.st_mtime)) + " EAT",
            "downloaded": name in BACKUP_DOWNLOADED}


def backup_list():
    d = backup_dir()
    out = []
    for fn in os.listdir(d):
        p = os.path.join(d, fn)
        if BACKUP_NAME_RE.match(fn) and os.path.isfile(p):
            out.append(backup_info(p))
    out.sort(key=lambda x: x["created"], reverse=True)
    return out


def backup_prune(keep):
    """Only panel-made, time-stamped backups are pruned; the menu's own file is never touched."""
    auto = [b for b in backup_list() if BACKUP_AUTO_RE.match(b["name"])]
    for it in auto[keep:]:
        try:
            os.remove(os.path.join(backup_dir(), it["name"]))
        except OSError:
            pass


def _tar_tree(tf, root, arc_root, skip_files, skip_dir):
    skip_dir = os.path.abspath(skip_dir)
    for cur, dirs, files in os.walk(root):
        ac = os.path.abspath(cur)
        if ac == skip_dir or ac.startswith(skip_dir + os.sep):
            dirs[:] = []
            continue
        dirs[:] = [d for d in dirs if d != "pidtrack" and not d.startswith(".restore-")
                   and not os.path.islink(os.path.join(cur, d))]
        rel = os.path.relpath(cur, root)
        arc = arc_root if rel == "." else arc_root + "/" + rel.replace(os.sep, "/")
        tf.add(cur, arcname=arc, recursive=False)
        for fn in files:
            p = os.path.join(cur, fn)
            if p in skip_files or os.path.islink(p) or not os.path.isfile(p):
                continue
            if fn.endswith((".tmp", ".part")):
                continue
            try:
                tf.add(p, arcname=arc + "/" + fn, recursive=False)
            except OSError:
                pass


def backup_create(label=""):
    bdir = backup_dir()
    label = re.sub(r'[^A-Za-z0-9-]', '', str(label or ""))[:20]
    # a normal backup is always "visibleTech_users.tar.gz" (exactly what the menu writes); only the automatic
    # safety copies (pre-restore ...) get a time-stamped name, so they can never overwrite the file being restored
    if label:
        name = "visibleTech_users_%s-%s.tar.gz" % (time.strftime("%Y%m%d-%H%M%S"), label)
    else:
        name = "visibleTech_users.tar.gz"
    final = os.path.join(bdir, name)
    BACKUP_DOWNLOADED.pop(name, None)               # a new file: it has not been downloaded yet
    tmp = final + ".part"
    n_ssh, n_v2, n_res = len(read_db()), len(v2_users_safe()), len(read_resellers())
    if n_v2 and v2_installed():                     # newest V2Ray traffic counters first (same as the menu)
        v2_cli(["daemon", "--once"], timeout=20)
    meta = ("format=2\nsource=panel.py\ncreated=%s\nhost=%s\n"
            % (time.strftime("%Y-%m-%d %H:%M:%S") + " EAT", socket.gethostname())).encode()
    try:
        with db_lock:                                   # consistent users.db while we copy
            with tarfile.open(tmp, "w:gz") as tf:
                _tar_tree(tf, DB_DIR, BACKUP_ROOT_NAME, {SESSION_FILE, PANEL_HTML}, bdir)
                ti = tarfile.TarInfo(BACKUP_ROOT_NAME + "/backup_meta")
                ti.size, ti.mtime, ti.mode = len(meta), int(time.time()), 0o600
                tf.addfile(ti, io.BytesIO(meta))
                if os.path.isdir(FASTDNS_DIR):          # DNSTT keys: clients keep working after a reinstall
                    _tar_tree(tf, FASTDNS_DIR, BACKUP_ROOT_NAME + "/fastdns", set(), bdir)
        os.chmod(tmp, 0o600)
        os.replace(tmp, final)
    finally:
        if os.path.exists(tmp):
            try:
                os.remove(tmp)
            except OSError:
                pass
    backup_prune(backup_settings_load()["keep"])
    info = backup_info(final)
    info["manifest"] = {"ssh_users": n_ssh, "v2ray_users": n_v2, "resellers": n_res}
    return info


def _clean_member_name(n):
    while n.startswith("./"):
        n = n[2:]
    return n.lstrip("/")


def backup_validate(path):
    """Accept a backup made by the menu or by this panel. Returns the backup_meta fields (may be empty)."""
    bad = "This is not a visibleTech user data backup"
    found, meta = False, {}
    try:
        with tarfile.open(path, "r:gz") as tf:
            for m in tf.getmembers():
                n = _clean_member_name(m.name)
                if ".." in n.split("/"):
                    raise ValueError("The file contains unsafe paths")
                if not m.isfile():
                    continue
                parts = n.split("/")
                for cand in ("/".join(parts), "/".join(parts[1:])):
                    if cand in ("users.db", "resellers.db", "v2ray/users.json") or cand.startswith("bandwidth/"):
                        found = True
                    if cand == "backup_meta" and m.size < 4096:
                        fh = tf.extractfile(m)
                        for line in (fh.read().decode("utf-8", "replace").splitlines() if fh else []):
                            if "=" in line:
                                k, v = line.split("=", 1)
                                meta[k.strip()] = v.strip()
    except ValueError:
        raise
    except (KeyError, tarfile.TarError, OSError, EOFError, zlib.error):
        raise ValueError("This is not a valid backup file")
    if not found:
        raise ValueError(bad + " (no users.db, resellers or V2Ray users inside)")
    return meta


def _safe_extract(tf, dest):
    """Extract regular files and folders only; links, devices and paths that escape dest are skipped."""
    dest = os.path.realpath(dest)
    for m in tf:
        n = _clean_member_name(m.name)
        if not n or n == ".":
            continue
        target = os.path.realpath(os.path.join(dest, n))
        if target != dest and not target.startswith(dest + os.sep):
            continue
        if m.isdir():
            os.makedirs(target, exist_ok=True)
        elif m.isfile():
            os.makedirs(os.path.dirname(target), exist_ok=True)
            src = tf.extractfile(m)
            with open(target, "wb") as out:
                shutil.copyfileobj(src, out)
            try:
                os.chmod(target, m.mode & 0o777)
                os.utime(target, (m.mtime, m.mtime))
            except OSError:
                pass


def _find_backup_src(stage):
    def ok(d):
        return (os.path.isfile(d + "/users.db") or os.path.isfile(d + "/resellers.db")
                or os.path.isdir(d + "/v2ray") or os.path.isdir(d + "/bandwidth"))
    if ok(stage):
        return stage
    for e in sorted(os.listdir(stage)):
        d = os.path.join(stage, e)
        if os.path.isdir(d) and ok(d):
            return d
    return None


def _copy_replace(src, dst, *, follow_symlinks=True):
    """Copy src over dst without opening dst for writing.
    Writing straight into a file that is running (like /etc/fastdns/dnstt-server) fails with
    'Text file busy'. Copy to a temp name in the same folder, then rename it over the target:
    the rename is atomic and works even while the old file is in use."""
    d = os.path.dirname(dst) or "."
    os.makedirs(d, exist_ok=True)
    tmp = os.path.join(d, ".%s.restore-tmp" % os.path.basename(dst))
    try:
        shutil.copy2(src, tmp)
        os.replace(tmp, dst)
    finally:
        if os.path.exists(tmp):
            try:
                os.remove(tmp)
            except OSError:
                pass
    return dst


def backup_restore(path, opts, log):
    log("Checking the backup file...")
    meta = backup_validate(path)
    if meta.get("created"):
        log("Backup made %s%s" % (meta["created"], (" on " + meta["host"]) if meta.get("host") else ""))
    os.makedirs(DB_DIR, exist_ok=True)
    try:
        log("Saving a safety copy of the current data first...")
        pre = backup_create("pre-restore")
        log("Safety copy: " + pre["name"])
    except Exception as e:
        log("Safety copy skipped: %s" % e)

    stage = tempfile.mkdtemp(prefix=".restore-", dir=DB_DIR)
    lim_was = []
    try:
        log("Unpacking...")
        with tarfile.open(path, "r:gz") as tf:
            _safe_extract(tf, stage)
        src = _find_backup_src(stage)
        if not src:
            raise RuntimeError("No users.db, bandwidth or v2ray folder found in the backup. Nothing to restore.")

        # the limiter services keep counters on disk: stop them while files are replaced (same as the menu)
        for svc in (SSH_LIMITER_SERVICE, V2_LIMITER_SERVICE):
            if run_cmd(["systemctl", "is-active", "--quiet", svc], ignore_errors=True)[0] == 0:
                lim_was.append(svc)
                run_cmd(["systemctl", "stop", svc], ignore_errors=True)

        skip = {"sessions.json", "panel/index.html", "backup_meta", "panel.conf"}
        copied = 0
        with db_lock:
            for cur, dirs, files in os.walk(src):
                rel = os.path.relpath(cur, src)
                rel = "" if rel == "." else rel
                top = rel.split(os.sep)[0] if rel else ""
                if top in ("backups", "bandwidth", "v2ray", "fastdns") or top.startswith(".restore-"):
                    dirs[:] = []
                    continue
                dst_dir = os.path.join(DB_DIR, rel)
                os.makedirs(dst_dir, exist_ok=True)
                for fn in files:
                    key = (rel.replace(os.sep, "/") + "/" + fn).lstrip("/")
                    if key in skip:
                        continue
                    _copy_replace(os.path.join(cur, fn), os.path.join(dst_dir, fn))
                    copied += 1
            if os.path.isfile(src + "/users.db"):
                log("User database restored")
            if os.path.isfile(src + "/resellers.db"):
                os.chmod(DB_DIR + "/resellers.db", 0o600)
                log("Reseller accounts restored")
            # bandwidth usage: replace the counters so the remaining bandwidth stays exactly as in the backup
            if os.path.isdir(src + "/bandwidth"):
                os.makedirs(BW_DIR, exist_ok=True)
                for fn in os.listdir(BW_DIR):
                    p = os.path.join(BW_DIR, fn)
                    if os.path.isfile(p):
                        os.remove(p)
                for fn in os.listdir(src + "/bandwidth"):
                    p = os.path.join(src + "/bandwidth", fn)
                    if os.path.isfile(p):
                        _copy_replace(p, os.path.join(BW_DIR, fn))
                os.makedirs(BW_DIR + "/pidtrack", exist_ok=True)
                log("Bandwidth usage restored")
            # panel login: like the menu, only filled in when this server has none (unless you tick the box)
            conf = DB_DIR + "/panel.conf"
            have_conf = os.path.isfile(conf) and os.path.getsize(conf) > 0
            if os.path.isfile(src + "/panel.conf") and (opts.get("panel_login") or not have_conf):
                _copy_replace(src + "/panel.conf", conf)
                os.chmod(conf, 0o600)
                log("Panel login and settings restored from the backup")
            if os.path.isdir(src + "/v2ray"):
                os.makedirs(V2_DATA_DIR, exist_ok=True)
                shutil.copytree(src + "/v2ray", V2_DATA_DIR, dirs_exist_ok=True, copy_function=_copy_replace)
                log("V2Ray users and usage restored")
            if os.path.isdir(src + "/fastdns"):
                shutil.copytree(src + "/fastdns", FASTDNS_DIR, dirs_exist_ok=True, copy_function=_copy_replace)
                log("DNSTT keys restored")
        log("Restored %d data files" % copied)

        if os.path.isdir(V2_DATA_DIR) and os.path.isfile(src + "/v2ray/users.json"):
            if v2_installed():
                code, out, err = v2_cli(["render", "--restart"], timeout=120)
                log("V2Ray configuration re-applied" if code == 0 else "V2Ray re-apply reported: %s" % (err or out)[:200])
            else:
                log("V2Ray is not installed here. Install it from the Services page; the restored accounts will then work.")

        log("Re-creating SSH accounts on this server...")
        run_cmd(["groupadd", "-f", FF_USERS_GROUP], ignore_errors=True)
        made = kept = bad = locked = 0
        today = datetime.now(EAT).strftime("%Y-%m-%d")           # days change at 00:00 EAT
        try:
            with open(BW_DIR + "/current_date") as f:
                bk_date = f.read().strip() or today
        except OSError:
            bk_date = today
        for u in read_db():
            un = u["username"]
            if not re.match(r'^[a-zA-Z0-9_]{1,32}$', un):
                bad += 1
                continue
            if run_cmd(["id", un], ignore_errors=True)[0] == 0:
                kept += 1
            else:
                run_cmd(["useradd", "-m", "-s", "/usr/sbin/nologin", un], ignore_errors=True)
                made += 1
            run_cmd(["usermod", "-aG", FF_USERS_GROUP, un], ignore_errors=True)
            set_system_password(un, u["password"])
            exp = u.get("expire_date") or "Never"
            _ts = ssh_exp_ts(u)
            run_cmd(["chage", "-E", "-1" if (exp == "Never" or not _ts) else chage_date(_ts), un], ignore_errors=True)
            # setting the password unlocked the account: keep it locked when the restored usage is over a quota
            used = read_file_int("%s/%s.usage" % (BW_DIR, un))
            if float(u.get("bandwidth_gb") or 0) > 0 and used >= round(float(u["bandwidth_gb"]) * 1073741824):
                run_cmd(["usermod", "-L", un], ignore_errors=True)
                locked += 1
            elif float(u.get("daily_bandwidth_gb") or 0) > 0 and bk_date == today:
                dused = read_file_int("%s/%s.daily_usage" % (BW_DIR, un))
                if dused >= round(float(u["daily_bandwidth_gb"]) * 1073741824):
                    run_cmd(["usermod", "-L", un], ignore_errors=True)
                    open("%s/%s.daily_locked" % (BW_DIR, un), "a").close()
                    locked += 1
        log("SSH accounts: %d created, %d already existed%s%s" % (
            made, kept, (", %d kept locked (quota used up)" % locked) if locked else "",
            (", %d skipped (bad name)" % bad) if bad else ""))
        try:
            refresh_ssh_banner_config()
        except Exception as e:
            log("Banner refresh skipped: %s" % e)
    finally:
        shutil.rmtree(stage, ignore_errors=True)
        for svc in lim_was:
            run_cmd(["systemctl", "start", svc], ignore_errors=True)
    log("Restore finished.")


# ---------------- SSH banner (same as the menu), 101 response text, per-reseller banners, panel HTTPS ----------------
SSH_BANNER_FILE = "/etc/bannerssh"
SSHD_MAIN_CONF = "/etc/ssh/sshd_config"
BANNER_TPL_DIR = DB_DIR + "/banner_tpl"              # per-reseller dynamic format: <reseller>.html (+ .raw.json = what was typed)
BANNER_STATIC_DIR = DB_DIR + "/banner_static"        # per-reseller static banner:  <reseller>.txt
SSHD_RESELLER_CONF = "/etc/ssh/sshd_config.d/visibleTech-reseller.conf"
LOGIN_INFO_SCRIPT = "/usr/local/bin/visibleTech-login-info.sh"
WS_RESP_FILE = DB_DIR + "/ws_response.conf"          # read by the WebSocket proxy (menu.sh) on every connection
WS_RESP_JSON = DB_DIR + "/ws_response.json"          # what was typed in the panel (so the form can be filled again)
NAME_RE = re.compile(r'^[A-Za-z0-9_.-]{1,32}$')
PANEL_SCHEME = "http"                                # set by main(): what the panel really serves right now


def _read_text(path, limit=40000):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read(limit)
    except Exception:
        return ""


def _write_text(path, text, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
    os.chmod(tmp, mode)
    os.replace(tmp, path)


def reload_sshd():
    """Validate the sshd config first, then reload. Returns (ok, error_text)."""
    rc, out, err = run_cmd("sshd -t", ignore_errors=True)
    if rc != 0:
        return False, (err or out or "sshd config test failed")[:300]
    run_cmd("systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null", ignore_errors=True)
    return True, ""


def _comment_banner_lines(only_static=False):
    """Comment out the global 'Banner ...' line(s) in sshd_config. Returns True when the file changed."""
    try:
        with open(SSHD_MAIN_CONF, "r", encoding="utf-8", errors="replace") as f:
            lines = f.read().split("\n")
    except Exception:
        return False
    changed = False
    for i, ln in enumerate(lines):
        m = re.match(r'^\s*Banner\s+(\S+)\s*$', ln)
        if m and (not only_static or m.group(1) == SSH_BANNER_FILE):
            lines[i] = "# " + ln.strip()
            changed = True
    if changed:
        _write_text(SSHD_MAIN_CONF, "\n".join(lines), 0o600)
    return changed


def ssh_banner_disable_dynamic():
    for p in (BANNERS_ENABLED, SSHD_BANNER_CONF, LOGIN_INFO_SCRIPT):
        try:
            os.remove(p)
        except OSError:
            pass
    shutil.rmtree(BANNER_DIR, ignore_errors=True)


def ssh_banner_state():
    dynamic = os.path.exists(BANNERS_ENABLED) and os.path.exists(SSHD_BANNER_CONF)
    static = False
    try:
        with open(SSHD_MAIN_CONF, "r", encoding="utf-8", errors="replace") as f:
            static = any(re.match(r'^\s*Banner\s+' + re.escape(SSH_BANNER_FILE) + r'\s*$', ln) for ln in f)
    except Exception:
        pass
    static = static and os.path.isfile(SSH_BANNER_FILE)
    return {"mode": "dynamic" if dynamic else ("static" if static else "off"),
            "static_text": _read_text(SSH_BANNER_FILE, 20000)}


def ssh_banner_set_static(text):
    text = str(text or "").replace("\r\n", "\n")
    if not text.strip():
        raise ValueError("The banner is empty")
    if len(text) > 20000:
        raise ValueError("Banner is too long (max 20000 characters)")
    backup = _read_text(SSHD_MAIN_CONF, 10 ** 7)
    _write_text(SSH_BANNER_FILE, text if text.endswith("\n") else text + "\n")
    ssh_banner_disable_dynamic()
    _comment_banner_lines()
    cur = _read_text(SSHD_MAIN_CONF, 10 ** 7)
    if not re.search(r'^Banner\s+' + re.escape(SSH_BANNER_FILE) + r'\s*$', cur, re.M):
        _write_text(SSHD_MAIN_CONF, cur.rstrip("\n") + "\n\n# visibleTech SSH Banner\nBanner " + SSH_BANNER_FILE + "\n", 0o600)
    ok, err = reload_sshd()
    if not ok:
        if backup:
            _write_text(SSHD_MAIN_CONF, backup, 0o600)
        raise ValueError("sshd refused the new configuration, nothing was changed: " + err)
    refresh_reseller_static_banners()


def ssh_banner_set_dynamic():
    try:
        os.makedirs(DB_DIR, exist_ok=True)
        open(BANNERS_ENABLED, "a").close()
    except Exception as e:
        raise ValueError("Could not enable dynamic banners: %s" % e)
    _comment_banner_lines(only_static=True)
    refresh_ssh_banner_config()
    ok, err = reload_sshd()
    if not ok:
        raise ValueError("sshd refused the new configuration: " + err)
    refresh_reseller_static_banners()


def ssh_banner_set_off():
    try:
        os.remove(SSH_BANNER_FILE)
    except OSError:
        pass
    ssh_banner_disable_dynamic()
    _comment_banner_lines(only_static=True)
    ok, err = reload_sshd()
    if not ok:
        raise ValueError("sshd refused the new configuration: " + err)
    refresh_reseller_static_banners()


# --- per-reseller banners ---
def reseller_ssh_names():
    return [r["username"] for r in read_resellers() if r.get("rtype", "ssh") == "ssh"]


def refresh_reseller_static_banners():
    """Static banner per reseller: one 'Match User' block per account of that reseller.
    Only used while the dynamic banner mode is off (the dynamic mode has its own per-reseller format)."""
    lines = []
    try:
        if not os.path.exists(BANNERS_ENABLED) and os.path.isdir(BANNER_STATIC_DIR):
            for u in read_db():
                owner = u.get("owner", "admin")
                f = "%s/%s.txt" % (BANNER_STATIC_DIR, owner)
                if owner != "admin" and NAME_RE.match(owner) and NAME_RE.match(u["username"]) \
                        and os.path.isfile(f) and os.path.getsize(f) > 0:
                    lines.append("Match User %s\n    Banner %s\n" % (u["username"], f))
    except Exception as e:
        print("Reseller banner refresh error: %s" % e, file=sys.stderr)
        return
    new = ("# visibleTech - static SSH banner per reseller\n" + "".join(lines)) if lines else ""
    old = _read_text(SSHD_RESELLER_CONF, 10 ** 7) if os.path.exists(SSHD_RESELLER_CONF) else ""
    if new == old:
        return
    try:
        if new:
            _write_text(SSHD_RESELLER_CONF, new)
            try:
                if "Include /etc/ssh/sshd_config.d/" not in _read_text(SSHD_MAIN_CONF, 10 ** 7):
                    with open(SSHD_MAIN_CONF, "a") as f:
                        f.write("\nInclude /etc/ssh/sshd_config.d/*.conf\n")
            except Exception:
                pass
        else:
            os.remove(SSHD_RESELLER_CONF)
        ok, err = reload_sshd()
        if not ok:
            print("Reseller banner config rejected by sshd (%s), removing it" % err, file=sys.stderr)
            try:
                os.remove(SSHD_RESELLER_CONF)
            except OSError:
                pass
            reload_sshd()
    except Exception as e:
        print("Reseller banner config error: %s" % e, file=sys.stderr)


def _reseller_check(name):
    name = str(name or "").strip()
    if not NAME_RE.match(name) or name not in [r["username"] for r in read_resellers()]:
        raise ValueError("Unknown reseller")
    return name


def reseller_banner_get(name):
    name = _reseller_check(name)
    raw = {}
    try:
        with open("%s/%s.raw.json" % (BANNER_TPL_DIR, name), "r", encoding="utf-8") as f:
            raw = json.load(f)
    except Exception:
        raw = {}
    return {"name": name,
            "static": _read_text("%s/%s.txt" % (BANNER_STATIC_DIR, name), 20000),
            "dynamic": raw.get("text", ""), "center": bool(raw.get("center", True)),
            "mode": ssh_banner_state()["mode"]}


def reseller_banner_set(name, kind, text="", center=True):
    name = _reseller_check(name)
    text = str(text or "").replace("\r\n", "\n").replace("\r", "\n")
    if kind == "static":
        f = "%s/%s.txt" % (BANNER_STATIC_DIR, name)
        if text.strip():
            if len(text) > 20000:
                raise ValueError("Banner is too long (max 20000 characters)")
            _write_text(f, text if text.endswith("\n") else text + "\n")
        else:
            try:
                os.remove(f)
            except OSError:
                pass
        refresh_reseller_static_banners()
    elif kind == "dynamic":
        html_f = "%s/%s.html" % (BANNER_TPL_DIR, name)
        raw_f = "%s/%s.raw.json" % (BANNER_TPL_DIR, name)
        if text.strip():
            if len(text) > 6000:
                raise ValueError("Format is too long (max 6000 characters)")
            body = text.replace("\n", "<br>")
            if center:
                body = '<center><div align="center" style="text-align:center;">' + body + '</div></center>'
            _write_text(html_f, body)
            _write_text(raw_f, json.dumps({"text": text, "center": bool(center)}))
        else:
            for p in (html_f, raw_f):
                try:
                    os.remove(p)
                except OSError:
                    pass
    else:
        raise ValueError("Unknown banner kind")


# --- text shown after "HTTP/1.1 101 " (and 200 for CONNECT) by the WebSocket proxy ---
WS_NAMED_COLORS = {
    "green": "#00e600", "red": "#ff2a2a", "blue": "#2e8bff", "yellow": "#ffe600", "orange": "#ff9800",
    "pink": "#ff4fa3", "purple": "#a855f7", "cyan": "#00e5ff", "magenta": "#ff00ff", "lime": "#aaff00",
    "white": "#ffffff", "gray": "#9aa0a6", "gold": "#ffc94d", "teal": "#14b8a6", "aqua": "#00ffff",
    "maroon": "#b03060", "navy": "#4060ff", "olive": "#b5b800", "silver": "#c0c0c0", "brown": "#c2763d",
}
WS_RAINBOW = ["#ff4d4d", "#ff9f43", "#ffd23f", "#7bed9f", "#4de1ff", "#7c6bff", "#ff6fae"]
HEX_COLOR_RE = re.compile(r'^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6})$')


def ws_color(value):
    v = str(value or "").strip().lower()
    if not v:
        return ""
    if v in WS_NAMED_COLORS:
        return WS_NAMED_COLORS[v]
    if HEX_COLOR_RE.match(v):
        return v
    raise ValueError("Unknown colour '%s' (use a colour name or a hex code like #00ff00)" % value)


def ws_render_reason(text, color, rainbow=False):
    text = re.sub(r'[\x00-\x1f\x7f]+', ' ', str(text or "")).strip()
    if not text:
        return ""
    if len(text) > 80:
        raise ValueError("Message is too long (max 80 characters)")
    esc = html_escape(text, quote=False)
    if rainbow:
        out, i = [], 0
        for ch in text:
            c = html_escape(ch, quote=False)
            if ch.strip():
                out.append('<font color="%s">%s</font>' % (WS_RAINBOW[i % len(WS_RAINBOW)], c))
                i += 1
            else:
                out.append(c)
        return "".join(out)
    col = ws_color(color)
    return '<font color="%s">%s</font>' % (col, esc) if col else esc


def ws_resp_state():
    try:
        with open(WS_RESP_JSON, "r", encoding="utf-8") as f:
            d = json.load(f)
    except Exception:
        d = {}
    d.setdefault("text101", "")
    d.setdefault("color101", "green")
    d.setdefault("rainbow101", False)
    d.setdefault("text200", "")
    d.setdefault("color200", "green")
    d.setdefault("rainbow200", False)
    d["colors"] = sorted(WS_NAMED_COLORS)
    d["ws_installed"] = os.path.exists("/etc/systemd/system/visibleTech-ws.service")
    try:
        with open("/usr/local/bin/visibleTech-ws.py", "r", encoding="utf-8", errors="replace") as f:
            d["ws_supports"] = "ws_response.conf" in f.read()
    except Exception:
        d["ws_supports"] = False
    return d


def ws_resp_save(body):
    d = {}
    lines = []
    for code in ("101", "200"):
        text = str(body.get("text" + code, "") or "").strip()
        color = str(body.get("color" + code, "") or "").strip().lower()
        rainbow = bool(body.get("rainbow" + code))
        html = ws_render_reason(text, color, rainbow)
        d["text" + code], d["color" + code], d["rainbow" + code] = text, color, rainbow
        if html:
            lines.append("R%s=%s\n" % (code, html))
    _write_text(WS_RESP_JSON, json.dumps(d))
    if lines:
        _write_text(WS_RESP_FILE, "".join(lines))
    else:
        try:
            os.remove(WS_RESP_FILE)
        except OSError:
            pass
    return ws_resp_state()


# --- panel domain + HTTPS (needed to install the panel as an app in Chrome) ---
CERT_HOOK = "/usr/local/bin/visibleTech-cert-hook.sh"
CERT_HOOK_SCRIPT = """#!/bin/bash
# visibleTech: free port 80 for Let's Encrypt (standalone) and give it back afterwards
SVCS="visibleTech-mux visibleTech-ws nginx apache2 haproxy"
STATE=/run/visibleTech-cert-stopped
case "$1" in
  pre)
    : > "$STATE"
    for s in $SVCS; do
      if systemctl is-active --quiet "$s" 2>/dev/null; then echo "$s" >> "$STATE"; systemctl stop "$s" 2>/dev/null; fi
    done
    sleep 1 ;;
  post)
    if [ -f "$STATE" ]; then
      while read -r s; do [ -n "$s" ] && systemctl start "$s" 2>/dev/null; done < "$STATE"
      rm -f "$STATE"
    fi ;;
esac
exit 0
"""


def save_panel_conf(updates):
    """Change keys in panel.conf without touching the login (same file format as write_panel_creds)."""
    creds = get_panel_creds()
    creds.update(updates)
    os.makedirs(os.path.dirname(PANEL_CONF), exist_ok=True)
    with open(PANEL_CONF, "w") as f:
        for k, v in creds.items():
            f.write("%s=%s\n" % (k, v))
    try:
        os.chmod(PANEL_CONF, 0o600)
    except OSError:
        pass


def cert_info(path, domain):
    """{covers, expires_days, self_signed} for a certificate file (uses the openssl command)."""
    info = {"covers": False, "days": None, "self_signed": False}
    rc, out, _ = run_cmd(["openssl", "x509", "-in", path, "-noout", "-text", "-enddate", "-issuer", "-subject"], ignore_errors=True)
    if rc != 0:
        return info
    names = set(re.findall(r'DNS:([^,\s]+)', out))
    cn = re.search(r'Subject:.*?CN\s*=\s*([^,\n]+)', out)
    if cn:
        names.add(cn.group(1).strip())
    for n in names:
        n = n.lower()
        if n == domain or (n.startswith("*.") and domain.split(".", 1)[-1] == n[2:] and "." in domain):
            info["covers"] = True
    m = re.search(r'notAfter=(.+)', out)
    if m:
        try:
            end = datetime.strptime(m.group(1).strip(), "%b %d %H:%M:%S %Y %Z").replace(tzinfo=timezone.utc)
            info["days"] = int((end - datetime.now(timezone.utc)).total_seconds() // 86400)
        except ValueError:
            pass
    iss = re.search(r'issuer=(.+)', out)
    sub = re.search(r'subject=(.+)', out)
    if iss and sub and iss.group(1).strip() == sub.group(1).strip():
        info["self_signed"] = True
    return info


def find_cert_for_domain(domain):
    """Look for a usable certificate that already exists on this server (certbot / SSH-Stunnel / V2Ray share them)."""
    cands = [("/etc/letsencrypt/live/%s/fullchain.pem" % domain, "/etc/letsencrypt/live/%s/privkey.pem" % domain, "Let's Encrypt"),
             (DB_DIR + "/ssl/visibleTech.crt", DB_DIR + "/ssl/visibleTech.key", "SSH / Stunnel certificate")]
    for crt, key, label in cands:
        if os.path.isfile(crt) and os.path.isfile(key):
            ci = cert_info(crt, domain)
            if ci["covers"] and (ci["days"] is None or ci["days"] > 0):
                return {"cert": crt, "key": key, "source": label, "days": ci["days"], "self_signed": ci["self_signed"]}
    return None


def https_state(handler=None):
    c = get_panel_creds()
    domain = c.get("PANEL_DOMAIN", "")
    cert = find_cert_for_domain(domain) if domain else None
    return {"domain": domain, "https_enabled": c.get("PANEL_HTTPS") == "1", "serving": PANEL_SCHEME,
            "connection": "https" if (handler is not None and hasattr(handler.connection, "cipher")) else "http",
            "port": PORT, "secret": c.get("PANEL_SECRET", ""), "cert": cert,
            "certbot": bool(shutil.which("certbot")), "detected_domains": detected_server_domains()}


def schedule_panel_restart(delay=2.0):
    def _go():
        time.sleep(delay)
        rc, _, _ = run_cmd("systemctl restart visibleTech-panel", ignore_errors=True)
        if rc != 0:
            try:
                os.execv(sys.executable, [sys.executable] + sys.argv)
            except Exception as e:
                print("Panel restart failed: %s" % e, file=sys.stderr)
    threading.Thread(target=_go, daemon=True).start()


def https_enable(domain, cert):
    save_panel_conf({"PANEL_DOMAIN": domain, "PANEL_HTTPS": "1", "PANEL_CERT": cert["cert"], "PANEL_KEY": cert["key"]})
    schedule_panel_restart()


def https_issue_job(domain, email, log):
    """Get a free Let's Encrypt certificate for the domain, then switch the panel to HTTPS."""
    log("Domain: %s" % domain)
    try:
        ips = sorted({x[4][0] for x in socket.getaddrinfo(domain, None, socket.AF_INET)})
        log("The domain points to: %s (it must be THIS server's public IP, or Let's Encrypt will fail)" % ", ".join(ips))
    except OSError:
        raise RuntimeError("The domain does not resolve yet. Point its DNS A record to this server first, wait a few minutes, then try again.")
    if not shutil.which("certbot"):
        log("Installing certbot ...")
        if run_streaming(["bash", "-c", "DEBIAN_FRONTEND=noninteractive apt-get install -y certbot"], log, timeout=900) != 0:
            raise RuntimeError("Could not install certbot")
    with open(CERT_HOOK, "w") as f:
        f.write(CERT_HOOK_SCRIPT)
    os.chmod(CERT_HOOK, 0o755)
    cmd = ["certbot", "certonly", "--standalone", "-d", domain, "--non-interactive", "--agree-tos"]
    cmd += ["-m", email] if email else ["--register-unsafely-without-email"]
    cmd += ["--pre-hook", CERT_HOOK + " pre", "--post-hook", CERT_HOOK + " post"]
    log("Port 80 is borrowed for about a minute (WebSocket / multiplexer pause briefly and come back).")
    rc = run_streaming(cmd, log, timeout=600)
    run_cmd([CERT_HOOK, "post"], ignore_errors=True)       # always give the services back
    if rc != 0:
        raise RuntimeError("Certbot failed. Check that the domain points to this server and port 80 is open in your provider firewall.")
    cert = find_cert_for_domain(domain)
    if not cert:
        raise RuntimeError("Certificate was issued but could not be found")
    https_enable(domain, cert)
    log("Done. The panel restarts in a few seconds and is then available at:")
    log("https://%s:%s/%s" % (domain, PORT, get_panel_creds().get("PANEL_SECRET", "")))


# ---------------- installable app (PWA): manifest, service worker, icons ----------------
PWA_ICON_192_B64 = (
    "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"
    "6vSMgbToH6sAAAAASUVORK5CYII="
)
PWA_ICON_512_B64 = (
    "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"
    "pCz6sjpymoUGCsSEg4Ie7/KDLWbmlzWXbBgmAMabzsyJNyUajvjBNt95zL2u9PsghlQQbbeGtW51csQsQRWi1PR6NmPLkpCE9kd4"
    "tMtfP+I7m/x4jwcjHpY0GPOw5GFJ44qLmouaQ2w3Bjezb68zAzIMEwDjZxX8Z0N5EejbTd+93SkDf7efVpeQe6GoAIg1CdeJxhWP"
    "CoxKiIAJChQ1lTWHBBVSopQ4CougqOlgTFsH2D3gg4LKiqpIZU1loDpSSq1bNYEmbfgWjA3DBMB4lRowcwtd13x/y9dRxoH3ynR6"
    "WebzyFBHqqCQaBTd/sg93sXuADHCMZLS/tjtj7kMpEKiVEcXkmv8OJM0yw+gQjJxrZDJsjOL+IZhAmC8KQgwLLne8t5T3kGMWOg4"
    "T8kxCRAiH9S8NeQHm7S5Q3VExohKOwfuoHAAg358GaexrfYOr6AG1EyopcY+Wo9IoGG8OdDc4lV7FQzDMH6GWHOCYRiGCYBhGIZh"
    "AmAYhmGYABiGYRgmAIZhGIYJgGEYhmECYBiGYZgAGIZhGCYAhmEYhgmAYRiGYQJgGIZhmAAYhmEYJgCGYRiGCYBhGIZhAmAYhmGY"
    "ABiGYRgmAIZhGIYJgGEYhmECYBiGYZgAGIZhGCYAhmEYhgmAYRiGYQJgGIZhmAAYhmGYABiGYRgmAIZhGIYJgGEYhmECYBiGYZgA"
    "GIZhGCYAhmEYhgmAYRiGYQJgGIZhmAAYhmEYJgCGYRiGCYBhGIZhAmAYhmGYABiGYRgmAIZhGIYJgGEYhmECYBiGYZgAGIZhGCYA"
    "hmEYhgmAYRiGYQJgGIZhmAAYhmEYJgCGYRiGCYBhGIYJgL0EhmEYJgCGYRiGCYBhGIZhAmAYhmGYABiGYRgmAIZhGIYJgGEYhmEC"
    "YBiGYZgAGIZhGCYAhmEYhgmAYRiGYQJgGIZhmAAYhmEYJgCGYRiGCYBhGIZhAmAYhmGYABiGYRgmAIZhGIYJgGEYhmECYBiGYZgA"
    "GIZhGCYAhmEYhgmAYRiGYQJgGIZhAmAYhmGYABiGYRgmAIZhGIYJgGEYhmECYBiGYZgAGIZhGCYAhmEYhgmAYRiGYQJgGIZhmAAY"
    "hmEYJgCGYRiGCYBhGIZhAmAYhmGYABiGYRgmAIZhGIYJgGEYhmECYBiGYZgAGIZhGCYAhmEYhgmAYRiGYQJgGIZhmAAYhmEYJgCG"
    "YRgmAIZhGIYJgGEYhmECYBiGYZgAGIZhGCYAhmEYhgmAYRiGYQJgGIZhmAAYhmEYJgCGYRiGCYBhGIZhAmAYhmGYABiGYRgmAIZh"
    "GMYr5/8D8+E1sy+kCYEAAAAASUVORK5CYII="
)

PWA_SW_JS = """// visibleTech panel service worker: lets the browser install the panel as an app.
// It never caches panel data; if the server cannot be reached it shows a small offline page.
const OFFLINE = '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">' +
  '<title>Offline</title><body style="margin:0;min-height:100vh;display:grid;place-items:center;background:#0a0e22;color:#e9ecff;font:16px system-ui,sans-serif;text-align:center">' +
  '<div><h2 style="margin:0 0 .5rem">Cannot reach the server</h2><p style="color:#9bb0a6;margin:0 0 1.2rem">Check your connection, then try again.</p>' +
  '<button onclick="location.reload()" style="background:#ff7a59;color:#1d0b05;border:0;border-radius:10px;padding:.7rem 1.4rem;font-weight:700;font-size:1rem">Retry</button></div>';
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));
self.addEventListener('fetch', e => {
  if (e.request.mode !== 'navigate') return;
  e.respondWith(fetch(e.request).catch(() => new Response(OFFLINE, {status: 503, headers: {'Content-Type': 'text/html; charset=utf-8'}})));
});
"""
PWA_FILES = ("manifest.webmanifest", "sw.js", "icon-192.png", "icon-512.png")


# ---------------- background jobs (live log shown in the panel) ----------------
JOBS = {}
jobs_lock = threading.Lock()


def job_start(kind, title, fn):
    with jobs_lock:
        for j in JOBS.values():
            if j["status"] == "running":
                raise ValueError("Another task is still running: %s" % j["title"])
        jid = secrets.token_hex(6)
        job = {"id": jid, "kind": kind, "title": title, "status": "running",
               "log": [], "started": time.time(), "ended": None}
        JOBS[jid] = job
        for old in sorted(JOBS.values(), key=lambda x: x["started"])[:-15]:
            JOBS.pop(old["id"], None)

    def log(line):
        with jobs_lock:
            if len(job["log"]) < 3000:
                job["log"].append(_ANSI_RE.sub("", str(line)).rstrip()[:500])

    def runner():
        try:
            fn(log)
            status = "done"
        except Exception as e:
            log("ERROR: %s" % e)
            status = "error"
        with jobs_lock:
            job["status"], job["ended"] = status, time.time()

    threading.Thread(target=runner, daemon=True).start()
    return jid


def job_public(job, since=0):
    with jobs_lock:
        return {"id": job["id"], "kind": job["kind"], "title": job["title"], "status": job["status"],
                "log": job["log"][since:], "next": len(job["log"]), "started": int(job["started"])}


def run_streaming(cmd, log, timeout=1800, input_text=None, cwd=None):
    env = dict(os.environ, HOME=os.environ.get("HOME") or "/root",
               PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", LC_ALL="C.UTF-8", LANG="C.UTF-8")
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE if input_text is not None else subprocess.DEVNULL,
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True, bufsize=1,
                         cwd=cwd, env=env)
    timer = threading.Timer(timeout, p.kill)
    timer.start()
    try:
        if input_text is not None:
            try:
                p.stdin.write(input_text)
                p.stdin.close()
            except OSError:
                pass
        for line in p.stdout:
            line = line.rstrip()
            if line:
                log(line)
        return p.wait()
    finally:
        timer.cancel()


# ---------------- server reinstall (bin456789/reinstall) ----------------
# Mirrors every option of the menu script reinstall.sh: Linux (all systems), Windows, DD image, Alpine Live,
# netboot.xyz and "cancel a pending reinstall".
REINSTALL_URL = "https://raw.githubusercontent.com/bin456789/reinstall/main/reinstall.sh"
REINSTALL_URLS = [REINSTALL_URL, "https://cnb.cool/bin456789/reinstall/-/git/raw/main/reinstall.sh"]
REINSTALL_DIR = "/root/reinstall-engine"

# (name, key, versions, type)   type: ver = pick a version | rolling = no version | redhat = needs a qcow2 link
REINSTALL_LINUX = [
    ("Ubuntu", "ubuntu", ["18.04", "20.04", "22.04", "24.04", "26.04"], "ver"),
    ("Debian", "debian", ["9", "10", "11", "12", "13"], "ver"),
    ("Kali Linux", "kali", ["last-snapshot", "rolling"], "ver"),
    ("Alpine", "alpine", ["3.21", "3.22", "3.23", "3.24"], "ver"),
    ("AlmaLinux", "almalinux", ["8", "9", "10"], "ver"),
    ("Rocky Linux", "rocky", ["8", "9", "10"], "ver"),
    ("Oracle Linux", "oracle", ["8", "9", "10"], "ver"),
    ("CentOS Stream", "centos", ["9", "10"], "ver"),
    ("Fedora", "fedora", ["43", "44"], "ver"),
    ("Anolis OS", "anolis", ["7", "8", "23"], "ver"),
    ("OpenCloudOS", "opencloudos", ["8", "9", "23"], "ver"),
    ("openEuler", "openeuler", ["20.03", "22.03", "24.03", "26.09"], "ver"),
    ("openSUSE", "opensuse", ["16.0", "tumbleweed"], "ver"),
    ("NixOS", "nixos", ["26.05"], "ver"),
    ("Arch Linux", "arch", [], "rolling"),
    ("Gentoo", "gentoo", [], "rolling"),
    ("AOSC OS", "aosc", [], "rolling"),
    ("fnOS", "fnos", ["1"], "ver"),
    ("FygoOS", "fygoos", ["1"], "ver"),
    ("Red Hat", "redhat", [], "redhat"),
]
REINSTALL_BY_KEY = {k: (n, v, t) for n, k, v, t in REINSTALL_LINUX}
REINSTALL_MODES = ("linux", "windows", "dd", "live", "netboot", "reset")

# Password: any printable ASCII character (no spaces), 4-128 long, not starting with "-".
# It is passed to the installer as a plain argument (no shell). The form warns about symbols that some installers
# change internally, but it no longer blocks them.
REINSTALL_PW_RE = re.compile(r'^[\x21-\x2c\x2e-\x7e][\x21-\x7e]{3,127}$')
REINSTALL_USER_RE = re.compile(r'^[A-Za-z_][A-Za-z0-9_.-]{0,31}$')
REINSTALL_VER_RE = re.compile(r'^[A-Za-z0-9._-]{1,32}$')
REINSTALL_URL_RE = re.compile(r'^https?://[^\s\'"`\\]{4,2000}$')
REINSTALL_NAME_RE = re.compile(r'^[A-Za-z0-9 ().,_-]{3,80}$')
REINSTALL_LANG_RE = re.compile(r'^[a-z]{2,3}(-[A-Za-z]{2,4}){1,2}$')


def reinstall_sysinfo():
    info = {"host": socket.gethostname(), "ip": "", "os": "Linux", "arch": os.uname().machine,
            "boot": "EFI" if os.path.isdir("/sys/firmware/efi") else "BIOS", "ram": "", "disk": "", "virt": "none"}
    try:
        info["ip"] = (run_cmd(["hostname", "-I"], ignore_errors=True)[1].split() or [""])[0]
    except Exception:
        pass
    try:
        with open("/etc/os-release") as f:
            for line in f:
                if line.startswith("PRETTY_NAME="):
                    info["os"] = line.split("=", 1)[1].strip().strip('"')
        with open("/proc/meminfo") as f:
            kb = int(f.readline().split()[1])
            info["ram"] = "%d MB" % (kb // 1024)
    except Exception:
        pass
    try:
        out = run_cmd(["lsblk", "-dnbo", "SIZE,TYPE"], ignore_errors=True)[1]
        total = sum(int(l.split()[0]) for l in out.splitlines() if len(l.split()) == 2 and l.split()[1] == "disk")
        if total:
            info["disk"] = "%d GB" % round(total / 1073741824)
    except Exception:
        pass
    v = run_cmd(["systemd-detect-virt"], ignore_errors=True)[1]
    info["virt"] = v or "none"
    return info


def reinstall_catalog():
    return {"linux": [{"name": n, "key": k, "versions": v, "type": t} for n, k, v, t in REINSTALL_LINUX],
            "info": reinstall_sysinfo()}


def reinstall_build(body):
    """Validate the form and build the engine arguments exactly like the menu does.
    Returns (args, label, destructive, reboots). Raises ValueError with a message for the user."""
    mode = str(body.get("mode", "linux")).lower()
    if mode not in REINSTALL_MODES:
        raise ValueError("Unknown reinstall mode")
    s = lambda k: str(body.get(k) or "").strip()
    args, destructive, reboots = [], True, True

    def need_password():
        pw = str(body.get("password") or "")
        if not REINSTALL_PW_RE.match(pw):
            raise ValueError("Password: 4-128 characters, no spaces, cannot start with -")
        return pw

    def common(want_key, password_required=True):
        user = s("username")
        if user:
            if not REINSTALL_USER_RE.match(user):
                raise ValueError("Username: letters, digits, _ . - only (max 32), must start with a letter")
            args.extend(["--username", user])
        if password_required or str(body.get("password") or ""):
            args.extend(["--password", need_password()])
        port = s("ssh_port")
        if port:
            if not port.isdigit() or not (1 <= int(port) <= 65535):
                raise ValueError("SSH port must be 1-65535")
            args.extend(["--ssh-port", port])
        if want_key:
            key = s("ssh_key")
            if key:
                if len(key) > 4096 or "\n" in key or "\r" in key:
                    raise ValueError("SSH key must be one line (public key, URL or github:USER)")
                args.extend(["--ssh-key", key])

    if mode == "linux":
        key = s("os").lower()
        if key not in REINSTALL_BY_KEY:
            raise ValueError("Choose a system from the list")
        name, versions, typ = REINSTALL_BY_KEY[key]
        args.append(key)
        label = name
        if typ == "ver":
            ver = s("version")
            if ver:
                if ver not in versions and not REINSTALL_VER_RE.match(ver):
                    raise ValueError("Invalid version")
                args.append(ver)
                label += " " + ver
            else:
                label += " (latest)"
        elif typ == "redhat":
            img = s("img")
            if not REINSTALL_URL_RE.match(img):
                raise ValueError("Red Hat needs the official qcow2 image link (http/https)")
            args.append("--img=" + img)
        if key == "ubuntu" and body.get("minimal"):
            args.append("--minimal")
        common(True)
    elif mode == "windows":
        name = s("image_name") or "Windows 11 Pro"
        lang = s("lang") or "en-us"
        if not REINSTALL_NAME_RE.match(name):
            raise ValueError("Image name has invalid characters")
        if not REINSTALL_LANG_RE.match(lang):
            raise ValueError("Language must look like en-us, fr-fr, zh-cn")
        args = ["windows", "--image-name", name, "--lang", lang]
        iso = s("iso")
        if iso:
            if not REINSTALL_URL_RE.match(iso):
                raise ValueError("ISO link must start with http:// or https://")
            args.extend(["--iso", iso])
        rdp = s("rdp_port")
        if rdp:
            if not rdp.isdigit() or not (1 <= int(rdp) <= 65535):
                raise ValueError("RDP port must be 1-65535")
            args.extend(["--rdp-port", rdp])
        if body.get("allow_ping"):
            args.append("--allow-ping")
        common(False)
        label = name
    elif mode == "dd":
        img = s("img")
        if not REINSTALL_URL_RE.match(img):
            raise ValueError("DD image link must start with http:// or https://")
        args = ["dd", "--img", img]
        common(True, password_required=False)
        label = "DD image"
    elif mode == "live":
        args, destructive = ["alpine", "--hold", "1"], False
        common(True)
        label = "Alpine Live OS"
    elif mode == "netboot":
        args, destructive = ["netboot.xyz"], False
        label = "netboot.xyz"
    else:
        args, destructive, reboots = ["reset"], False, False
        label = "Cancel pending reinstall"
    return args, label, destructive, reboots


def reinstall_mask(args):
    out, hide = [], False
    for a in args:
        out.append("'****'" if hide else shlex.quote(a))
        hide = (a == "--password")
    return " ".join(out)


def _reinstall_download(log):
    """Try every mirror; accept only a real, syntactically valid shell script."""
    last = "unknown error"
    os.makedirs(REINSTALL_DIR, exist_ok=True)
    for url in REINSTALL_URLS:
        try:
            log("Downloading the reinstall script from %s ..." % url.split("/")[2])
            req = urllib.request.Request(url, headers={"User-Agent": "visibleTech-panel"})
            with urllib.request.urlopen(req, timeout=60) as r:
                data = r.read()
            if not data.startswith(b"#!"):
                last = "the downloaded file is not a script"
                continue
            tmp = REINSTALL_DIR + "/reinstall.sh.new"
            with open(tmp, "wb") as f:
                f.write(data)
            if subprocess.run(["bash", "-n", tmp]).returncode != 0:
                last = "the downloaded script is damaged"
                continue
            path = REINSTALL_DIR + "/reinstall.sh"
            os.replace(tmp, path)
            os.chmod(path, 0o700)
            return path
        except Exception as e:
            last = str(e)
            log("  failed: %s" % last)
    raise RuntimeError("Could not download reinstall.sh (%s). Check DNS / outbound access to GitHub." % last)


def _reinstall_preflight(log):
    """Fail early with a clear reason instead of a cryptic engine error."""
    if os.geteuid() != 0:
        raise RuntimeError("The panel must run as root to reinstall the server")
    virt = run_cmd(["systemd-detect-virt"], ignore_errors=True)[1]
    if virt in ("openvz", "lxc", "lxc-libvirt", "docker", "podman"):
        raise RuntimeError("This server is a %s container. Reinstall only works on KVM/Xen/VMware/dedicated machines." % virt)
    for tool in ("curl", "awk", "ip"):
        if not shutil.which(tool):
            raise RuntimeError("Required tool '%s' is missing. Install it first (apt install curl gawk iproute2)." % tool)
    free_mb = None
    try:
        st = os.statvfs("/")
        free_mb = st.f_bavail * st.f_frsize // 1048576
    except OSError:
        pass
    if free_mb is not None and free_mb < 600:
        raise RuntimeError("Only %d MB free on / (need at least 600 MB for the installer files)" % free_mb)
    log("Check: virtualization=%s, free disk=%s MB" % (virt or "none", free_mb if free_mb is not None else "?"))


def reinstall_run(args, label, reboots, login_note, log):
    _reinstall_preflight(log)
    path = _reinstall_download(log)
    cmd = ["bash", path] + args
    # The panel service has MemoryHigh/MemoryMax limits (128M/256M). The installer unpacks and rebuilds an initrd,
    # which needs more than that (exit 137). Run it in its own scope, outside those limits.
    if shutil.which("systemd-run"):
        cmd = ["systemd-run", "--scope", "--quiet", "-p", "MemoryHigh=infinity", "-p", "MemoryMax=infinity"] + cmd
    log("Preparing: %s" % label)
    log("$ ./reinstall.sh %s" % reinstall_mask(args))
    code = run_streaming(cmd, log, timeout=1800, input_text="y\ny\ny\ny\ny\n", cwd=REINSTALL_DIR)
    if code != 0:
        hint = ""
        if code in (137, -9):
            hint = " (killed - out of memory; add swap or RAM and try again)"
        elif code == -15:
            hint = " (timed out)"
        raise RuntimeError("reinstall.sh stopped with code %d%s - the server was NOT changed. Read the lines above for the exact reason." % (code, hint))
    if not reboots:
        log("Done. The pending reinstall was cancelled. Nothing was changed and no reboot is needed.")
        return
    log("Preparation finished. The server restarts in 10 seconds.")
    log("This panel goes offline now. It takes about 5-30 minutes.")
    if login_note:
        log(login_note)

    def _go():
        try:
            subprocess.run(["sync"])
        finally:
            subprocess.run(["reboot"])
    threading.Timer(10, _go).start()


# ---------------- protocol control ----------------
PROTO_ACTIONS = ("start", "stop", "restart", "enable", "disable")
MENU_SCRIPT = os.environ.get("PANEL_MENU", "/usr/local/bin/menu")
PROTO_INSTALLERS_FILE = DB_DIR + "/protocol_installers.json"


def proto_find(service):
    return next((p for p in PROTOCOLS if p["service"] == service), None)


def proto_installer(service, action):
    """Command that installs/removes a protocol, or None when this server has no installer for it.
    1) DB_DIR/protocol_installers.json  {"service": {"install": "...", "uninstall": "..."}}
    2) a menu script that understands:  menu --panel-protocol install|uninstall <service>"""
    try:
        with open(PROTO_INSTALLERS_FILE) as f:
            cmd = (json.load(f).get(service) or {}).get(action)
        if cmd:
            return ["bash", "-c", str(cmd)]
    except (OSError, ValueError, AttributeError):
        pass
    try:
        with open(MENU_SCRIPT, "rb") as f:
            if b"--panel-protocol" in f.read():
                return ["bash", MENU_SCRIPT, "--panel-protocol", action, service]
    except OSError:
        pass
    return None


def _run_installer(cmd, log):
    code = run_streaming(cmd, log, timeout=1800)
    if code != 0:
        raise RuntimeError("The installer stopped with code %d" % code)
    log("Finished.")


class PanelAPIHandler(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass  # Suppress default logging

    def send_json(self, status, data, extra_headers=None):
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        self.wfile.write(json.dumps(data).encode('utf-8'))

    def _get_session(self):
        """Helper: returns session dict or sends 401 and returns None."""
        s = check_session(self.headers) or self._api_key_session()
        if not s:
            self.send_json(401, {"error": "Unauthorized"})
        return s

    # Routes the store's API key may call: create an SSH account, create a V2Ray account, test the key, ask whether a name exists (read-only). Nothing else.
    API_KEY_ROUTES = {("POST", "/api/users"), ("POST", "/api/v2ray/users"), ("GET", "/api/apikey/check"), ("GET", "/api/apikey/exists")}

    def _api_key_session(self):
        """Session for a request carrying a valid X-API-Key header, only on API_KEY_ROUTES (else None)."""
        key = (self.headers.get("X-API-Key") or "").strip()
        if not key or len(key) > 200:
            return None
        if (self.command, urlparse(self.path).path) not in self.API_KEY_ROUTES:
            return None
        creds = get_panel_creds()
        h = creds.get("PANEL_API_KEY_HASH", "")
        if not h or not hmac.compare_digest(hashlib.sha256(key.encode()).hexdigest(), h):
            return None
        return {"username": creds.get("PANEL_USER", "admin"), "role": "admin", "api_key": True}

    def _require_admin(self, session):
        """Helper: returns True if admin, else sends 403 and returns False."""
        if session.get("role") != "admin":
            self.send_json(403, {"error": "Admin access required"})
            return False
        return True

    def do_GET(self):
        try:
            parsed_path = urlparse(self.path)
            raw_path = parsed_path.path.strip()
            creds = get_panel_creds()
            secret = creds.get("PANEL_SECRET", "").strip().lstrip('/')

            if raw_path == "/api/apikey/check":          # the store tests its API key here
                if self._api_key_session():
                    return self.send_json(200, {"ok": True})
                return self.send_json(401, {"error": "Unauthorized"})

            if raw_path == "/api/apikey/exists":         # the store asks: is this SSH username / V2Ray name free on THIS server right now? (read-only)
                if not (check_session(self.headers) or self._api_key_session()):
                    return self.send_json(401, {"error": "Unauthorized"})
                q = parse_qs(parsed_path.query)
                kind = (q.get("type", [""])[0] or "").strip().lower()
                nm = (q.get("name", [""])[0] or "").strip()
                if kind == "ssh":
                    if not re.match(r'^[a-zA-Z0-9_]{3,32}$', nm):
                        return self.send_json(400, {"error": "Invalid SSH username"})
                    now_ts = time.time(); in_db = False; expired = False
                    exact_map = exact_read()
                    with db_lock:
                        for u in read_db():
                            if u["username"] == nm:
                                in_db = True
                                ets = ssh_exp_ts(u, exact_map)
                                expired = bool(ets and ets <= now_ts)
                                break
                    on_sys = run_cmd(["id", nm], ignore_errors=True)[0] == 0
                    return self.send_json(200, {"exists": bool(in_db or on_sys), "expired": bool(in_db and expired), "in_db": in_db, "on_system": on_sys})
                if kind == "v2ray":
                    if not V2_NAME_RE.match(nm):
                        return self.send_json(400, {"error": "Invalid V2Ray name"})
                    hit = None
                    for k, u in v2_users_safe().items():
                        if str(k).lower() == nm.lower():
                            hit = u if isinstance(u, dict) else {}
                            break
                    ex = hit is not None
                    exp = bool(ex and hit.get("expiry") and time.time() >= float(hit.get("expiry") or 0))
                    return self.send_json(200, {"exists": ex, "expired": exp})
                return self.send_json(400, {"error": "type must be ssh or v2ray"})

            # Public V2Ray subscription (token-protected, no panel login): /sub/<name>/<token>
            sub_path = raw_path
            if secret and sub_path.startswith("/" + secret + "/"):
                sub_path = sub_path[len(secret) + 1:]
            ms = V2_SUB_RE.match(sub_path)
            if ms:
                return self.handle_v2_subscription(ms.group(1), ms.group(2), parse_qs(parsed_path.query))

            # Public usage page for a client (token-protected, no panel login): /u/<name>/<token>
            mu = V2_USAGE_RE.match(sub_path)
            if mu:
                return self.handle_v2_usage(mu.group(1), mu.group(2), bool(mu.group(3)))

            # Installable-app files (public, no login needed): manifest, service worker, icons
            base = "/" + secret + "/" if secret else "/"
            pwa_rel = raw_path[len(base):] if raw_path.startswith(base) else None
            if pwa_rel in PWA_FILES:
                return self.handle_pwa(pwa_rel, base)

            # Check secret path matching for HTML serving
            is_html_request = False
            if not secret:
                if raw_path in ("/", "/index.html"):
                    is_html_request = True
            else:
                valid_paths = (f"/{secret}", f"/{secret}/", f"/{secret}/index.html")
                if raw_path in valid_paths:
                    is_html_request = True

            if is_html_request:
                if os.path.exists(PANEL_HTML):
                    with open(PANEL_HTML, "rb") as f:
                        content = f.read().replace(b"%%BASE%%", base.encode())
                    self.send_response(200)
                    self.send_header('Content-Type', 'text/html; charset=utf-8')
                    self.end_headers()
                    self.wfile.write(content)
                else:
                    msg = ("Panel page missing: " + PANEL_HTML + "\n"
                           "Run the menu: Web Control Panel > Repair / update panel files.\n").encode()
                    self.send_response(404)
                    self.send_header('Content-Type', 'text/plain; charset=utf-8')
                    self.end_headers()
                    self.wfile.write(msg)
                return

            # Clean API path if prefixed with secret
            api_path = raw_path
            if secret and api_path.startswith(f"/{secret}/api/"):
                api_path = api_path[len(secret) + 1:]
            
            if not api_path.startswith("/api/"):
                self.send_response(404)
                self.send_header('Content-Type', 'text/plain; charset=utf-8')
                self.end_headers()
                if secret:
                    self.wfile.write(b"404 Not Found\nOpen the full panel link (with the secret path) shown in the menu:\nWeb Control Panel > Show Panel Credentials\n")
                else:
                    self.wfile.write(b"404 Not Found\n")
                return

            # Public endpoint: branding (no auth required)
            if api_path == "/api/branding":
                creds = get_panel_creds()
                self.send_json(200, {
                    "panel_name": creds.get("PANEL_NAME", DEFAULT_PANEL_NAME),
                    "panel_logo": creds.get("PANEL_LOGO", "\U0001F99C"),
                    "has_custom_logo": os.path.exists(LOGO_PATH) and creds.get("PANEL_LOGO") == "custom"
                })
                return

            # Serve custom logo image (public, no auth)
            logo_path = LOGO_PATH
            if api_path == "/api/logo.png":
                if os.path.exists(logo_path):
                    with open(logo_path, "rb") as f:
                        img_data = f.read()
                    self.send_response(200)
                    self.send_header('Content-Type', 'image/png')
                    self.send_header('Cache-Control', 'public, max-age=3600')
                    self.end_headers()
                    self.wfile.write(img_data)
                else:
                    self.send_response(404)
                    self.end_headers()
                    self.wfile.write(b"No custom logo")
                return

            session = self._get_session()
            if not session:
                return

            if api_path == "/api/me":
                self.handle_get_me(session)
            elif api_path == "/api/dashboard":
                self.handle_get_dashboard(session)
            elif api_path == "/api/users":
                self.handle_get_users(session)
            elif api_path == "/api/protocols":
                if not self._require_admin(session):
                    return
                self.handle_get_protocols()
            elif api_path == "/api/tgbackup":
                if not self._require_admin(session):
                    return
                self.handle_tg_get()
            elif api_path == "/api/backup/list":
                if not self._require_admin(session):
                    return
                self.handle_backup_list()
            elif api_path == "/api/backup/download":
                if not self._require_admin(session):
                    return
                self.handle_backup_download(parse_qs(parsed_path.query))
            elif api_path == "/api/jobs":
                if not self._require_admin(session):
                    return
                self.handle_jobs_list()
            elif api_path.startswith("/api/jobs/"):
                if not self._require_admin(session):
                    return
                self.handle_job_get(api_path.split("/")[3], parse_qs(parsed_path.query))
            elif api_path == "/api/system/reinstall/options":
                if not self._require_admin(session):
                    return
                self.handle_reinstall_options()
            elif api_path == "/api/settings":
                if not self._require_admin(session):
                    return
                self.handle_get_settings()
            elif api_path == "/api/resellers":
                if not self._require_admin(session):
                    return
                self.handle_get_resellers()
            elif api_path.startswith("/api/x/"):
                if not self._require_admin(session):
                    return
                self.handle_x_get(api_path, parse_qs(parsed_path.query))
            elif api_path.startswith("/api/v2ray/"):
                actor = self._v2_actor(session)
                if actor is None:
                    return
                self.handle_v2_get(api_path, parse_qs(parsed_path.query), actor)
            else:
                self.send_json(404, {"error": "Not Found"})
        except Exception as e:
            print(f"Error handling GET {self.path}: {e}", file=sys.stderr)
            self.send_json(500, {"error": str(e)})

    def do_POST(self):
        parsed_path = urlparse(self.path)
        path = parsed_path.path
        
        content_length = int(self.headers.get('Content-Length', 0))
        
        # Handle logo upload BEFORE reading body as JSON (binary upload)
        if path == "/api/logo/upload":
            session = self._get_session()
            if not session:
                return
            if not self._require_admin(session):
                return
            raw_data = self.rfile.read(content_length) if content_length > 0 else b''
            self.handle_logo_upload(raw_data)
            return
        
        if path == "/api/backup/upload":
            session = self._get_session()
            if not session:
                return
            if not self._require_admin(session):
                return
            try:
                self.handle_backup_upload(parse_qs(parsed_path.query), content_length)
            except Exception as e:
                print(f"Backup upload error: {e}", file=sys.stderr)
                self.send_json(500, {"error": str(e)})
            return

        post_data = self.rfile.read(content_length)
        try:
            body = json.loads(post_data.decode('utf-8')) if post_data else {}
        except json.JSONDecodeError:
            body = {}

        if path == "/api/login":
            self.handle_login(body)
            return

        session = self._get_session()
        if not session:
            return

        if path == "/api/logout":
            self.handle_logout()
        elif path == "/api/logo/delete":
            if not self._require_admin(session):
                return
            self.handle_logo_delete()
        elif path == "/api/users":
            self.handle_post_users(body, session)
        elif path == "/api/users/bulk":
            self.handle_post_users_bulk(body, session)
        elif path == "/api/users/cleanup":
            self.handle_cleanup_expired_users(session)
        elif path.startswith("/api/users/") and path.endswith("/lock"):
            user = path.split("/")[3]
            self.handle_user_action(user, "lock", session=session)
        elif path.startswith("/api/users/") and path.endswith("/unlock"):
            user = path.split("/")[3]
            self.handle_user_action(user, "unlock", session=session)
        elif path.startswith("/api/users/") and path.endswith("/renew"):
            user = path.split("/")[3]
            self.handle_user_action(user, "renew", body=body, session=session)
        elif path.startswith("/api/users/") and path.endswith("/reset-bandwidth"):
            user = path.split("/")[3]
            self.handle_user_action(user, "reset-bandwidth", session=session)
        elif path.startswith("/api/protocols/") and path.endswith("/restart"):
            if not self._require_admin(session):
                return
            service = path.split("/")[3]
            self.handle_protocol_action(service, "restart")
        elif path == "/api/users/trial":
            self.handle_post_trial_user(body, session)
        elif path == "/api/resellers":
            if not self._require_admin(session):
                return
            self.handle_post_reseller(body)
        elif path == "/api/system/reboot":
            if not self._require_admin(session):
                return
            self.handle_system_reboot()
        elif path in ("/api/tgbackup/save", "/api/tgbackup/toggle", "/api/tgbackup/test", "/api/tgbackup/run"):
            if not self._require_admin(session):
                return
            try:
                {"/api/tgbackup/save": lambda: self.handle_tg_save(body),
                 "/api/tgbackup/toggle": lambda: self.handle_tg_toggle(body),
                 "/api/tgbackup/test": lambda: self.handle_tg_test(),
                 "/api/tgbackup/run": lambda: self.handle_tg_run()}[path]()
            except Exception as e:
                print(f"Error handling POST {path}: {e}", file=sys.stderr)
                self.send_json(500, {"error": str(e)})
        elif path in ("/api/backup/create", "/api/backup/delete", "/api/backup/restore",
                      "/api/backup/settings", "/api/system/reinstall"):
            if not self._require_admin(session):
                return
            try:
                {"/api/backup/create": lambda: self.handle_backup_create(),
                 "/api/backup/delete": lambda: self.handle_backup_delete(body),
                 "/api/backup/restore": lambda: self.handle_backup_restore(body),
                 "/api/backup/settings": lambda: self.handle_backup_settings(body),
                 "/api/system/reinstall": lambda: self.handle_reinstall(body)}[path]()
            except Exception as e:
                print(f"Error handling POST {path}: {e}", file=sys.stderr)
                self.send_json(500, {"error": str(e)})
        elif path.startswith("/api/protocols/") and path.count("/") == 4:
            if not self._require_admin(session):
                return
            svc, act = path.split("/")[3], path.split("/")[4]
            if act in ("install", "uninstall"):
                self.handle_protocol_install(svc, act)
            else:
                self.handle_protocol_action(svc, act)
        elif path.startswith("/api/resellers/") and path.endswith("/toggle"):
            if not self._require_admin(session):
                return
            reseller_name = path.split("/")[3]
            self.handle_toggle_reseller(reseller_name)
        elif path.startswith("/api/x/"):
            if not self._require_admin(session):
                return
            self.handle_x_post(path, body)
        elif path.startswith("/api/v2ray/"):
            actor = self._v2_actor(session)
            if actor is None:
                return
            self._v2_via_store = bool(session.get("api_key"))
            self.handle_v2_post(path, body, actor)
        else:
            self.send_json(404, {"error": "Not Found"})

    def do_PUT(self):
        parsed_path = urlparse(self.path)
        path = parsed_path.path
        
        session = self._get_session()
        if not session:
            return

        content_length = int(self.headers.get('Content-Length', 0))
        post_data = self.rfile.read(content_length)
        try:
            body = json.loads(post_data.decode('utf-8')) if post_data else {}
        except json.JSONDecodeError:
            body = {}

        if path.startswith("/api/users/"):
            user = path.split("/")[3]
            self.handle_put_user(user, body, session)
        elif path == "/api/settings":
            if not self._require_admin(session):
                return
            self.handle_put_settings(body)
        elif path.startswith("/api/resellers/"):
            if not self._require_admin(session):
                return
            reseller_name = path.split("/")[3]
            self.handle_put_reseller(reseller_name, body)
        else:
            self.send_json(404, {"error": "Not Found"})

    def do_DELETE(self):
        parsed_path = urlparse(self.path)
        path = parsed_path.path
        
        session = self._get_session()
        if not session:
            return

        if path.startswith("/api/resellers/"):
            if not self._require_admin(session):
                return
            reseller_name = path.split("/")[3]
            # Check query params for delete_users flag
            qs = parse_qs(urlparse(self.path).query)
            delete_users = qs.get("delete_users", ["0"])[0] == "1"
            self.handle_delete_reseller(reseller_name, delete_users)
        elif path.startswith("/api/v2ray/"):
            actor = self._v2_actor(session)
            if actor is None:
                return
            self.handle_v2_delete(path, actor)
        elif path.startswith("/api/users/"):
            user = path.split("/")[3]
            self.handle_delete_user(user, session)
        else:
            self.send_json(404, {"error": "Not Found"})

    # --- OWNERSHIP CHECK ---
    def _check_user_ownership(self, username, session):
        """Check if the session owner can manage this user. Returns True if allowed."""
        if session.get("role") == "admin":
            return True
        # Reseller can only manage their own users
        users = read_db()
        user = next((u for u in users if u["username"] == username), None)
        if not user:
            return False
        return user.get("owner", "admin") == session.get("username")

    # --- HANDLERS ---
    def handle_login(self, body):
        user = body.get("username", "")
        pwd = body.get("password", "")
        pwd_hash = hashlib.sha256(pwd.encode()).hexdigest()
        
        # Check admin credentials first
        creds = get_panel_creds()
        if user == creds.get("PANEL_USER") and pwd_hash == creds.get("PANEL_PASS_HASH"):
            token = secrets.token_hex(32)
            sessions[token] = {"username": user, "role": "admin", "created_at": time.time()}
            save_sessions()
            cookie_str = f"session={token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=86400" + ("; Secure" if PANEL_SCHEME == "https" else "")
            self.send_json(200, {"success": True, "role": "admin"}, {"Set-Cookie": cookie_str})
            return

        # Check reseller credentials
        resellers = read_resellers()
        for r in resellers:
            if r["username"] == user and r["password"] == pwd:
                if not r["enabled"]:
                    return self.send_json(401, {"error": "Account is disabled"})
                # Check reseller expiry
                try:
                    exp = datetime.strptime(r["expire_date"], "%Y-%m-%d")
                    if exp < datetime.now():
                        return self.send_json(401, {"error": "Account has expired"})
                except ValueError:
                    pass
                token = secrets.token_hex(32)
                sessions[token] = {"username": user, "role": "reseller", "created_at": time.time()}
                save_sessions()
                cookie_str = f"session={token}; Path=/; HttpOnly; SameSite=Lax; Max-Age=86400" + ("; Secure" if PANEL_SCHEME == "https" else "")
                self.send_json(200, {"success": True, "role": "reseller"}, {"Set-Cookie": cookie_str})
                return

        self.send_json(401, {"error": "Invalid credentials"})

    def handle_logout(self):
        if "Cookie" in self.headers:
            C = cookies.SimpleCookie(self.headers["Cookie"])
            if "session" in C:
                token = C["session"].value
                if token in sessions:
                    del sessions[token]
                    save_sessions()
        cookie_str = "session=; Path=/; HttpOnly; SameSite=Lax; Max-Age=0" + ("; Secure" if PANEL_SCHEME == "https" else "")
        self.send_json(200, {"success": True}, {"Set-Cookie": cookie_str})

    def handle_get_me(self, session):
        creds = get_panel_creds()
        data = {
            "role": session.get("role", "admin"),
            "username": session.get("username", ""),
            "panel_name": creds.get("PANEL_NAME", DEFAULT_PANEL_NAME),
            "panel_logo": creds.get("PANEL_LOGO", "🦜"),
            "has_custom_logo": os.path.exists(LOGO_PATH) and creds.get("PANEL_LOGO") == "custom"
        }
        if session.get("role") == "reseller":
            resellers = read_resellers()
            r = next((x for x in resellers if x["username"] == session["username"]), None)
            if r:
                data["expire_date"] = r["expire_date"]
                data["max_users"] = r["max_users"]
                data["max_conn"] = r.get("max_conn", 0)
                data["max_total_conn"] = r.get("max_total_conn", 0) if r["rtype"] == "ssh" else 0
                data["reseller_type"] = r["rtype"]
                data["allowed_protos"] = reseller_protos(r)
                data["slowdns"] = bool(r.get("slowdns"))
                if r["rtype"] == "v2ray":
                    data["created_users"] = len(v2_owned_names(session["username"]))
                else:
                    users = read_db()
                    owned = [u for u in users if u.get("owner") == session["username"]]
                    data["created_users"] = len(owned)
        self.send_json(200, data)

    def handle_get_dashboard(self, session):
        users = read_db()

        if session.get("role") == "reseller":
            # Reseller sees only their stats
            r = get_reseller(session)
            rtype = r["rtype"] if r else "ssh"
            if rtype == "v2ray":
                names = v2_owned_names(session["username"])
                om = v2_online_map()
                online_total = sum(om[n]["devices"] for n in names if n in om)
                created = len(names)
            else:
                owned_users = [u for u in users if u.get("owner") == session["username"]]
                owned_usernames = set(u["username"] for u in owned_users)
                online_pids = get_online_sessions_for_users(owned_usernames)
                online_total = sum(len(pids) for pids in online_pids.values())
                created = len(owned_users)

            if rtype == "v2ray":
                ssh_used = ssh_daily = 0
                _vm = v2_usage_by_owner().get(session["username"], [0, 0, 0])
                gen_used, gen_daily = _vm[1], _vm[2]
            else:
                ssh_used = sum(ssh_usage_of(x["username"])[0] for x in owned_users)
                ssh_daily = sum(ssh_usage_of(x["username"])[1] for x in owned_users)
                gen_used, gen_daily = ssh_used, ssh_daily

            self.send_json(200, {
                "user_count": created,
                "online_sessions": online_total,
                "protocols": [],
                "reseller_info": {
                    "ssh_used_bytes": ssh_used,
                    "ssh_daily_used_bytes": ssh_daily,
                    "used_bytes": gen_used,
                    "daily_used_bytes": gen_daily,
                    "max_users": r["max_users"] if r else 0,
                    "max_conn": r.get("max_conn", 0) if r else 0,
                    "max_total_conn": (r.get("max_total_conn", 0) if r and rtype == "ssh" else 0),
                    "total_conn_used": (sum(int(x.get("conn_limit", 1) or 1) for x in owned_users) if rtype == "ssh" else 0),
                    "created_users": created,
                    "expire_date": r["expire_date"] if r else "N/A",
                    "type": rtype,
                    "protos": reseller_protos(r),
                    "slowdns": bool(r and r.get("slowdns"))
                }
            })
            return

        # --- ADMIN BRANCH ---
        _, ip, _ = run_cmd("curl -s -4 --max-time 3 icanhazip.com")
        
        os_name = "Unknown OS"
        try:
            with open("/etc/os-release") as f:
                for line in f:
                    if line.startswith("PRETTY_NAME="):
                        os_name = line.split("=")[1].strip().strip('"')
                        break
        except Exception:
            pass

        _, uptime_str, _ = run_cmd("uptime -p")
        if uptime_str.startswith("up "):
            uptime_str = uptime_str[3:]

        ram_total = 0
        ram_available = 0
        try:
            with open("/proc/meminfo") as f:
                for line in f:
                    if line.startswith("MemTotal:"):
                        ram_total = int(line.split()[1]) // 1024
                    elif line.startswith("MemAvailable:"):
                        ram_available = int(line.split()[1]) // 1024
        except Exception:
            pass
        ram_used = ram_total - ram_available if ram_total > 0 else 0
        ram_percent = round((ram_used / ram_total) * 100, 1) if ram_total > 0 else 0.0

        cpu_load = 0.0
        try:
            with open("/proc/loadavg") as f:
                cpu_load = float(f.read().split()[0])
        except Exception:
            pass

        # Admin sees everything
        online_ssh = get_online_sessions()
        v2_users = v2_users_safe()
        v2_online = v2_online_map()
        online_v2 = sum(v["devices"] for n, v in v2_online.items() if n in v2_users)
        online_sessions = online_ssh + online_v2
        procs = self.get_protocols_status()
        self.send_json(200, {
            "server_ip": ip,
            "os_name": os_name,
            "uptime": uptime_str,
            "ram_percent": ram_percent,
            "ram_used_mb": ram_used,
            "ram_total_mb": ram_total,
            "cpu_load_1m": cpu_load,
            "user_count": len(users) + len(v2_users),
            "ssh_count": len(users),
            "ssh_used_bytes": sum(ssh_usage_of(x["username"])[0] for x in users),
            "ssh_daily_used_bytes": sum(ssh_usage_of(x["username"])[1] for x in users),
            "v2ray_count": len(v2_users),
            "v2ray_used_bytes": sum(a[1] for a in v2_usage_by_owner().values()),
            "v2ray_daily_used_bytes": sum(a[2] for a in v2_usage_by_owner().values()),
            "online_sessions": online_sessions,
            "online_ssh": online_ssh,
            "online_v2ray": online_v2,
            "protocols": procs
        })

    def get_protocols_status(self, detail=False):
        procs = []
        for p in PROTOCOLS:
            installed = False
            if p["check_file"] is None:
                installed = True
            else:
                installed = os.path.exists(p["check_file"])
                
            running = False
            if installed:
                code, _, _ = run_cmd(["systemctl", "is-active", p["service"]])
                if code == 0:
                    running = True
                elif "service_alt" in p:
                    code2, _, _ = run_cmd(["systemctl", "is-active", p["service_alt"]])
                    if code2 == 0:
                        running = True
                        
            port_txt = p["port"]
            if "port_conf" in p:
                val = conf_value(*p["port_conf"]).replace(" ", ",")
                if val:
                    port_txt = val
            if "port_confs" in p:
                vals = []
                for cf in p["port_confs"]:
                    v = conf_value(*cf).replace(" ", ",")
                    if v:
                        vals.append(v)
                if vals:
                    port_txt = ",".join(vals)
            item = {
                "name": p["name"],
                "service": p["service"],
                "installed": installed,
                "running": running,
                "port": port_txt
            }
            if detail:
                item["enabled"] = bool(installed and run_cmd(["systemctl", "is-enabled", p["service"]], ignore_errors=True)[0] == 0)
                item["can_install"] = p["service"] not in ("sshd", "ssh") and proto_installer(p["service"], "install") is not None
                item["can_manage"] = bool(installed)
            procs.append(item)
        return procs

    def handle_get_users(self, session):
        users = read_db()
        
        # Scope by role
        if session.get("role") == "reseller":
            users = [u for u in users if u.get("owner") == session["username"]]

        # Efficient batch online session lookup
        all_usernames = set(u["username"] for u in users)
        online_pids = get_online_sessions_for_users(all_usernames)

        exact_map = exact_read()
        result = []
        for u in users:
            un = u["username"]
            total_bw = read_file_int(f"{BW_DIR}/{un}.usage")
            daily_bw = read_file_int(f"{BW_DIR}/{un}.daily_usage")
            
            code, out, _ = run_cmd(["passwd", "-S", un])
            is_locked = False
            if code == 0 and len(out.split()) >= 2:
                is_locked = (out.split()[1] == "L")
                
            code2, _, _ = run_cmd(["id", un])
            exists_on_system = (code2 == 0)
            
            exp_ts = ssh_exp_ts(u, exact_map)
            is_expired = bool(exp_ts) and exp_ts <= time.time()
            
            online_count = len(online_pids.get(un, set()))
            
            u_ext = dict(u)
            u_ext["total_used_bytes"] = total_bw
            u_ext["daily_used_bytes"] = daily_bw
            u_ext["is_locked"] = is_locked
            u_ext["is_expired"] = is_expired
            u_ext["expire_ts"] = int(exp_ts)
            u_ext["expire_text"] = fmt_eat(exp_ts) if exp_ts else "Never"
            u_ext["is_online"] = online_count > 0
            u_ext["online_sessions"] = online_count
            u_ext["exists_on_system"] = exists_on_system
            
            result.append(u_ext)

        summary = {}
        for r_ in result:
            s_ = summary.setdefault(r_.get("owner") or "admin", {"accounts": 0, "online": 0, "used_bytes": 0, "daily_used_bytes": 0})
            s_["accounts"] += 1
            s_["online"] += r_["online_sessions"]
            s_["used_bytes"] += r_["total_used_bytes"]
            s_["daily_used_bytes"] += r_["daily_used_bytes"]

        self.send_json(200, {"users": result, "summary": summary})

    def _create_user(self, un, pwd, days, conn, bw, dbw, acct_type="web", owner="admin", exp_mode="now", exp_ts=None):
        if not re.match(r'^[a-zA-Z0-9_]{3,32}$', un):
            raise ValueError("Invalid username")
            
        if any(u["username"] == un for u in read_db()):
            raise ValueError("User already exists in DB")
            
        code, _, _ = run_cmd(["id", un])
        if code == 0:
            raise ValueError("User already exists on system")

        run_cmd(["useradd", "-m", "-s", "/usr/sbin/nologin", un])
        run_cmd(["usermod", "-aG", FF_USERS_GROUP, un], ignore_errors=True)
        set_system_password(un, pwd)
        
        ts_end = int(exp_ts) if exp_ts else exp_from_days(exp_mode, days)
        exp_date_str = eat_date_str(ts_end)
        run_cmd(["chage", "-E", chage_date(ts_end), un])
        
        new_u = {
            "username": un,
            "password": pwd,
            "expire_date": exp_date_str,
            "conn_limit": conn,
            "bandwidth_gb": bw,
            "daily_bandwidth_gb": dbw,
            "account_type": acct_type,
            "owner": owner
        }
        
        with db_lock:
            os.makedirs(os.path.dirname(DB_FILE), exist_ok=True)
            with open(DB_FILE, "a") as f:
                f.write(format_db_line(new_u))
        exact_set(un, ts_end, exp_date_str)
        new_u["expire_ts"] = ts_end
        new_u["expire_text"] = fmt_eat(ts_end)
        
        # Initialize bandwidth usage files to prevent immediate locking
        os.makedirs(BW_DIR, exist_ok=True)
        with open(f"{BW_DIR}/{un}.usage", "w") as f:
            f.write("0")
        with open(f"{BW_DIR}/{un}.daily_usage", "w") as f:
            f.write("0")
                
        refresh_ssh_banner_config()
        return new_u

    def handle_post_users(self, body, session):
        try:
            owner = STORE_OWNER if session.get("api_key") else (session.get("username", "admin") if session.get("role") == "reseller" else "admin")

            # Reseller quota check
            if session.get("role") == "reseller":
                resellers = read_resellers()
                r = next((x for x in resellers if x["username"] == session["username"]), None)
                if not r:
                    return self.send_json(403, {"error": "Reseller account not found"})
                if r.get("rtype", "ssh") != "ssh":
                    return self.send_json(403, {"error": "Your reseller account can only create V2Ray accounts"})
                users = read_db()
                owned = [u for u in users if u.get("owner") == session["username"]]
                if len(owned) >= r["max_users"]:
                    return self.send_json(403, {"error": f"User limit reached ({r['max_users']})"})

            un = body.get("username", "")
            pwd = body.get("password", "") or generate_password()
            days = int(body.get("days", 30))
            conn = int(body.get("conn_limit", 1))
            bw = round(float(body.get("bandwidth_gb", 0)), 4)
            dbw = round(float(body.get("daily_bandwidth_gb", 0)), 4)

            if session.get("role") == "reseller":
                err = reseller_conn_error(r, conn)
                if err:
                    return self.send_json(403, {"error": err})
                err = reseller_total_error(r, reseller_total_room(r, users), conn)
                if err:
                    return self.send_json(403, {"error": err})
            
            new_u = self._create_user(un, pwd, days, conn, bw, dbw, owner=owner, exp_mode=exp_mode_of(body))
            self.send_json(200, new_u)
        except Exception as e:
            self.send_json(400, {"error": str(e)})

    def handle_post_users_bulk(self, body, session):
        try:
            owner = session.get("username", "admin") if session.get("role") == "reseller" else "admin"
            
            # Reseller quota check
            remaining_quota = float('inf')
            if session.get("role") == "reseller":
                resellers = read_resellers()
                r = next((x for x in resellers if x["username"] == session["username"]), None)
                if not r:
                    return self.send_json(403, {"error": "Reseller account not found"})
                if r.get("rtype", "ssh") != "ssh":
                    return self.send_json(403, {"error": "Your reseller account can only create V2Ray accounts"})
                users = read_db()
                owned = [u for u in users if u.get("owner") == session["username"]]
                remaining_quota = r["max_users"] - len(owned)
                if remaining_quota <= 0:
                    return self.send_json(403, {"error": f"User limit reached ({r['max_users']})"})

            prefix = body.get("prefix", "user")
            count = min(int(body.get("count", 1)), int(remaining_quota))
            days = int(body.get("days", 30))
            conn = int(body.get("conn_limit", 1))
            bw = round(float(body.get("bandwidth_gb", 0)), 4)
            dbw = round(float(body.get("daily_bandwidth_gb", 0)), 4)

            if session.get("role") == "reseller":
                err = reseller_conn_error(r, conn)
                if err:
                    return self.send_json(403, {"error": err})
                room = reseller_total_room(r)
                err = reseller_total_error(r, room, conn)
                if err:
                    return self.send_json(403, {"error": err})
                if room is not None:
                    count = min(count, room // max(conn, 1))   # only as many accounts as the total cap allows
            
            created = []
            existing_users = set(u["username"] for u in read_db())
            
            idx = 1
            for _ in range(count):
                while f"{prefix}{idx}" in existing_users:
                    idx += 1
                un = f"{prefix}{idx}"
                pwd = generate_password()
                
                try:
                    u = self._create_user(un, pwd, days, conn, bw, dbw, "bulk", owner=owner, exp_mode=exp_mode_of(body))
                    created.append(u)
                    existing_users.add(un)
                except Exception as e:
                    pass # skip failures in bulk
                idx += 1
                
            self.send_json(200, {"users": created})
        except Exception as e:
            self.send_json(400, {"error": str(e)})

    def handle_post_trial_user(self, body, session):
        try:
            owner = session.get("username", "admin") if session.get("role") == "reseller" else "admin"

            # Reseller quota check
            if session.get("role") == "reseller":
                resellers = read_resellers()
                r = next((x for x in resellers if x["username"] == session["username"]), None)
                if not r:
                    return self.send_json(403, {"error": "Reseller account not found"})
                if r.get("rtype", "ssh") != "ssh":
                    return self.send_json(403, {"error": "Your reseller account can only create V2Ray accounts"})
                users = read_db()
                owned = [u for u in users if u.get("owner") == session["username"]]
                if len(owned) >= r["max_users"]:
                    return self.send_json(403, {"error": f"User limit reached ({r['max_users']})"})

            un = body.get("username", "")
            if not un:
                import random, string
                un = "trial_" + "".join(random.choices(string.ascii_lowercase + string.digits, k=5))
            pwd = body.get("password", "") or generate_password()
            hours = int(body.get("hours", 1))
            conn = int(body.get("conn_limit", 1))
            bw = round(float(body.get("bandwidth_gb", 0)), 4)

            if session.get("role") == "reseller":
                err = reseller_conn_error(r, conn)
                if err:
                    return self.send_json(403, {"error": err})
                err = reseller_total_error(r, reseller_total_room(r, users), conn)
                if err:
                    return self.send_json(403, {"error": err})
            
            # Calculate days for expiry
            if hours >= 24:
                days = hours // 24
            else:
                days = 1  # At least 1 day for chage, at job does real cleanup
            
            new_u = self._create_user(un, pwd, days, conn, bw, 0, acct_type="trial", owner=owner,
                                      exp_ts=int(time.time() + hours * 3600))
            
            # Schedule auto-cleanup via 'at' daemon
            cleanup_script = TRIAL_CLEANUP_SCRIPT
            if os.path.exists(cleanup_script):
                run_cmd(f"echo '{cleanup_script} {un}' | at now + {hours} hours", ignore_errors=True)
            
            # Calculate expiry timestamp for display
            from datetime import datetime, timedelta
            expiry_time = (datetime.now() + timedelta(hours=hours)).strftime("%Y-%m-%d %H:%M:%S")
            new_u["expiry_time"] = expiry_time
            new_u["hours"] = hours
            
            self.send_json(200, new_u)
        except Exception as e:
            self.send_json(400, {"error": str(e)})

    def handle_put_user(self, username, body, session):
        """Edit an SSH account.
        Admin  : everything (username, password, expiry, devices, bandwidth limits, used bandwidth, owner)
                 on ANY account, including the ones created by resellers.
        Reseller: only password / days / devices / bandwidth limits of his own accounts."""
        if not self._check_user_ownership(username, session):
            return self.send_json(403, {"error": "Access denied"})
        if not isinstance(body, dict):
            return self.send_json(400, {"error": "Invalid request"})
        is_admin = session.get("role") == "admin"
        admin_only = [k for k in ("new_username", "owner", "expire_date", "used_gb", "daily_used_gb") if k in body]
        if admin_only and not is_admin:
            return self.send_json(403, {"error": "Only the admin can change: " + ", ".join(admin_only)})

        with db_lock:
            users = read_db()
            idx = next((i for i, x in enumerate(users) if x["username"] == username), -1)
            if idx == -1:
                return self.send_json(404, {"error": "User not found"})
            u = users[idx]
            old_name = username
            new_name = old_name
            ch = {}

            # ---- validate everything first, change nothing until all values are good ----
            try:
                if "password" in body:
                    pwd = str(body["password"])
                    if not pwd or any(c in pwd for c in ":\r\n"):
                        raise ValueError("Password cannot be empty or contain ':' or line breaks")
                    ch["password"] = pwd
                if "days" in body:
                    dd = int(body["days"])
                    if dd < 0:
                        raise ValueError("Days must be 0 or more")
                    ts_new = exp_from_days(exp_mode_of(body), dd)
                    ch["expire_date"] = eat_date_str(ts_new)
                    ch["_exp_ts"] = ts_new
                if "expire_date" in body:
                    v = str(body["expire_date"]).strip()
                    if v != "Never":
                        try:
                            datetime.strptime(v, "%Y-%m-%d")
                        except ValueError:
                            raise ValueError("Invalid expiry date (use YYYY-MM-DD)")
                        ts_new = exp_from_date(v, exp_mode_of(body))
                        ch["expire_date"] = eat_date_str(ts_new)
                        ch["_exp_ts"] = ts_new
                    else:
                        ch["expire_date"] = "Never"
                        ch["_exp_ts"] = 0
                if "conn_limit" in body:
                    cl = int(body["conn_limit"])
                    if cl < 1:
                        raise ValueError("Devices must be at least 1")
                    if session.get("role") == "reseller":
                        rr = get_reseller(session)
                        err = reseller_conn_error(rr, cl)
                        if err:
                            return self.send_json(403, {"error": err})
                        err = reseller_total_error(rr, reseller_total_room(rr, users, skip=username), cl)
                        if err:
                            return self.send_json(403, {"error": err})
                    ch["conn_limit"] = cl
                for key in ("bandwidth_gb", "daily_bandwidth_gb"):
                    if key in body:
                        fv = round(float(body[key]), 4)
                        if fv < 0:
                            raise ValueError("Bandwidth cannot be negative")
                        ch[key] = fv
                for key, out_key in (("used_gb", "used_bytes"), ("daily_used_gb", "daily_used_bytes")):
                    if key in body:
                        fv = float(body[key])
                        if fv < 0:
                            raise ValueError("Used bandwidth cannot be negative")
                        ch[out_key] = int(fv * GB_BYTES)
                if "owner" in body:
                    no = str(body["owner"]).strip() or "admin"
                    if no not in ("admin", STORE_OWNER) and not any(r["username"] == no and r["rtype"] == "ssh" for r in read_resellers()):
                        raise ValueError("Owner must be admin, Store panel or an existing SSH reseller")
                    ch["owner"] = no
                if "new_username" in body:
                    nn = str(body["new_username"]).strip()
                    if nn and nn != old_name:
                        if not re.match(r'^[a-zA-Z0-9_]{3,32}$', nn):
                            raise ValueError("Invalid username (3-32 letters, digits or _)")
                        if any(x["username"] == nn for x in users):
                            raise ValueError("Username already exists in DB")
                        if run_cmd(["id", nn], ignore_errors=True)[0] == 0:
                            raise ValueError("Username already exists on the system")
                        new_name = nn
            except (ValueError, TypeError) as ex:
                return self.send_json(400, {"error": str(ex) or "Invalid value"})

            # quota state BEFORE the edit (used later to release a bandwidth lock when the edit fixes it)
            used0, dused0 = ssh_usage_of(old_name)

            def _over(tot_gb, day_gb, used, dused):
                return (tot_gb > 0 and used >= tot_gb * GB_BYTES) or (day_gb > 0 and dused >= day_gb * GB_BYTES)
            was_over = _over(u["bandwidth_gb"], u["daily_bandwidth_gb"], used0, dused0)

            # ---- apply ----
            if new_name != old_name:
                run_cmd(["pkill", "-9", "-u", old_name], ignore_errors=True)
                time.sleep(0.5)
                code, _, err = run_cmd(["usermod", "-l", new_name, old_name])
                if code != 0:
                    return self.send_json(500, {"error": "Could not rename the system user: " + (err or "usermod failed")})
                run_cmd(["groupmod", "-n", new_name, old_name], ignore_errors=True)
                run_cmd(["usermod", "-d", "/home/" + new_name, "-m", new_name], ignore_errors=True)
                rename_ssh_user_files(old_name, new_name)
                exact_move(old_name, new_name)
                u["username"] = new_name

            if "password" in ch:
                u["password"] = ch["password"]
                set_system_password(new_name, u["password"])
            if "expire_date" in ch:
                prev_ts = ssh_exp_ts(dict(u, username=new_name))
                ts_new = int(ch.get("_exp_ts") or 0)
                u["expire_date"] = ch["expire_date"]
                run_cmd(["chage", "-E", chage_date(ts_new) if ts_new else "-1", new_name])
                if ts_new:
                    exact_set(new_name, ts_new, u["expire_date"])
                else:
                    exact_del(new_name)
                if prev_ts and prev_ts <= time.time() and (not ts_new or ts_new > time.time()):
                    run_cmd(["usermod", "-U", new_name], ignore_errors=True)   # it was ended by its expiry: bring it back
            for key in ("conn_limit", "bandwidth_gb", "daily_bandwidth_gb", "owner"):
                if key in ch:
                    u[key] = ch[key]
            if "used_bytes" in ch or "daily_used_bytes" in ch:
                os.makedirs(BW_DIR, exist_ok=True)
                if "used_bytes" in ch:
                    with open(f"{BW_DIR}/{new_name}.usage", "w") as f:
                        f.write(str(ch["used_bytes"]))
                if "daily_used_bytes" in ch:
                    with open(f"{BW_DIR}/{new_name}.daily_usage", "w") as f:
                        f.write(str(ch["daily_used_bytes"]))

            # a quota lock is released only when this edit really brings the account back under its quotas
            used1, dused1 = ssh_usage_of(new_name)
            if was_over and not _over(u["bandwidth_gb"], u["daily_bandwidth_gb"], used1, dused1):
                run_cmd(["usermod", "-U", new_name], ignore_errors=True)
                run_cmd(f"rm -f {BW_DIR}/{new_name}.conn_locked {BW_DIR}/{new_name}.daily_locked", ignore_errors=True)

            with open(DB_FILE, "r") as f:
                lines = f.readlines()
            with open(DB_FILE, "w") as f:
                for line in lines:
                    if line.startswith(f"{old_name}:"):
                        f.write(format_db_line(u))
                    else:
                        f.write(line)

        if new_name != old_name:
            refresh_ssh_banner_config()
        self.send_json(200, u)

    def handle_delete_user(self, username, session):
        if not self._check_user_ownership(username, session):
            return self.send_json(403, {"error": "Access denied"})

        force_delete_system_user(username)
        
        with db_lock:
            lines = []
            if os.path.exists(DB_FILE):
                with open(DB_FILE, "r") as f:
                    lines = f.readlines()
                with open(DB_FILE, "w") as f:
                    for line in lines:
                        if not line.startswith(f"{username}:"):
                            f.write(line)
                            
        run_cmd(f"rm -f {BW_DIR}/{username}.*", ignore_errors=True)
        run_cmd(f"rm -f {BANNER_DIR}/{username}.txt", ignore_errors=True)
        refresh_ssh_banner_config()
        
        self.send_json(200, {"success": True})

    def handle_cleanup_expired_users(self, session):
        """Delete every expired SSH account. Admin: all of them. Reseller: only their own."""
        import glob as _glob
        is_admin = session.get("role") == "admin"
        me = session.get("username")
        now_ts = time.time()
        exact_map = exact_read()
        name_ok = re.compile(r'^[A-Za-z_][A-Za-z0-9_.-]{0,31}$')
        with db_lock:
            expired = []
            for u in read_db():
                if not is_admin and u.get("owner", "admin") != me:
                    continue
                ets = ssh_exp_ts(u, exact_map)
                if ets and ets <= now_ts and name_ok.match(u["username"]):
                    expired.append(u["username"])
        if not expired:
            return self.send_json(200, {"success": True, "removed": 0, "users": [],
                                        "message": "No expired accounts found"})
        for un in expired:
            force_delete_system_user(un)
        gone = set(expired)
        with db_lock:
            lines = []
            if os.path.exists(DB_FILE):
                with open(DB_FILE, "r") as f:
                    lines = f.readlines()
                with open(DB_FILE, "w") as f:
                    for line in lines:
                        if line.split(":", 1)[0] not in gone:
                            f.write(line)
        for un in expired:
            for p in _glob.glob("%s/%s.*" % (BW_DIR, un)):
                try:
                    os.remove(p)
                except OSError:
                    pass
            try:
                os.remove("%s/%s.txt" % (BANNER_DIR, un))
            except OSError:
                pass
        refresh_ssh_banner_config()
        self.send_json(200, {"success": True, "removed": len(expired), "users": expired,
                             "message": "Removed %d expired account(s)" % len(expired)})

    def handle_user_action(self, username, action, body=None, session=None):
        if not self._check_user_ownership(username, session):
            return self.send_json(403, {"error": "Access denied"})

        if action == "lock":
            run_cmd(["usermod", "-L", username])
            run_cmd(["killall", "-u", username, "-9"], ignore_errors=True)
            self.send_json(200, {"success": True})
            
        elif action == "unlock":
            run_cmd(["usermod", "-U", username])
            run_cmd(f"rm -f {BW_DIR}/{username}.conn_locked", ignore_errors=True)
            run_cmd(f"rm -f {BW_DIR}/{username}.daily_locked", ignore_errors=True)
            self.send_json(200, {"success": True})
            
        elif action == "renew":
            days = int(body.get("days", 30)) if body else 30
            if days < 0:
                return self.send_json(400, {"error": "Days must be 0 or more"})
            with db_lock:
                users = read_db()
                u = next((x for x in users if x["username"] == username), None)
                if not u:
                    return self.send_json(404, {"error": "User not found"})
                prev_ts = ssh_exp_ts(u)
                ts_new = exp_from_days(exp_mode_of(body), days)
                u["expire_date"] = eat_date_str(ts_new)
                run_cmd(["chage", "-E", chage_date(ts_new), username])
                exact_set(username, ts_new, u["expire_date"])
                if prev_ts and prev_ts <= time.time() and ts_new > time.time():
                    run_cmd(["usermod", "-U", username], ignore_errors=True)
                
                lines = []
                with open(DB_FILE, "r") as f:
                    lines = f.readlines()
                with open(DB_FILE, "w") as f:
                    for line in lines:
                        if line.startswith(f"{username}:"):
                            f.write(format_db_line(u))
                        else:
                            f.write(line)
            self.send_json(200, {"success": True, "expire_date": u["expire_date"],
                                 "expire_ts": ts_new, "expire_text": fmt_eat(ts_new)})
            
        elif action == "reset-bandwidth":
            os.makedirs(BW_DIR, exist_ok=True)
            with open(f"{BW_DIR}/{username}.usage", "w") as f:
                f.write("0")
            with open(f"{BW_DIR}/{username}.daily_usage", "w") as f:
                f.write("0")
            run_cmd(f"rm -f {BW_DIR}/{username}.conn_locked", ignore_errors=True)
            run_cmd(f"rm -f {BW_DIR}/{username}.daily_locked", ignore_errors=True)
            run_cmd(["usermod", "-U", username])
            self.send_json(200, {"success": True})
            
        else:
            self.send_json(400, {"error": "Unknown action"})

    def handle_get_protocols(self):
        self.send_json(200, self.get_protocols_status(detail=True))

    def handle_protocol_restart(self, service):
        code, out, err = run_cmd(["systemctl", "restart", service])
        if code == 0:
            self.send_json(200, {"success": True})
        else:
            self.send_json(500, {"success": False, "error": err})

    def handle_system_reboot(self):
        self.send_json(200, {"success": True, "message": "Rebooting system..."})
        # Schedule reboot in background so we can return response first
        threading.Timer(2.0, lambda: subprocess.run(["reboot"])).start()

    def handle_logo_upload(self, raw_data):
        try:
            if len(raw_data) > 2097152:  # 2MB max
                return self.send_json(400, {"error": "File too large (max 2MB)"})
            if len(raw_data) == 0:
                return self.send_json(400, {"error": "No file data"})
            
            logo_path = LOGO_PATH
            os.makedirs(os.path.dirname(logo_path), exist_ok=True)
            with open(logo_path, "wb") as f:
                f.write(raw_data)
            
            # Set PANEL_LOGO to 'custom' to signal frontend to use image
            creds = get_panel_creds()
            creds["PANEL_LOGO"] = "custom"
            os.makedirs(os.path.dirname(PANEL_CONF), exist_ok=True)
            with open(PANEL_CONF, "w") as f:
                for k, v in creds.items():
                    f.write(f"{k}={v}\n")
            
            self.send_json(200, {"success": True, "panel_logo": "custom"})
        except Exception as e:
            self.send_json(500, {"error": str(e)})

    def handle_logo_delete(self):
        logo_path = LOGO_PATH
        try:
            if os.path.exists(logo_path):
                os.remove(logo_path)
            creds = get_panel_creds()
            creds["PANEL_LOGO"] = "🦜"
            os.makedirs(os.path.dirname(PANEL_CONF), exist_ok=True)
            with open(PANEL_CONF, "w") as f:
                for k, v in creds.items():
                    f.write(f"{k}={v}\n")
            self.send_json(200, {"success": True, "panel_logo": "🦜"})
        except Exception as e:
            self.send_json(500, {"error": str(e)})

    def handle_get_settings(self):
        creds = get_panel_creds()
        self.send_json(200, {
            "username": creds.get("PANEL_USER", ""),
            "secret": creds.get("PANEL_SECRET", ""),
            "panel_name": creds.get("PANEL_NAME", DEFAULT_PANEL_NAME),
            "panel_logo": creds.get("PANEL_LOGO", "🦜"),
            "has_custom_logo": os.path.exists(LOGO_PATH) and creds.get("PANEL_LOGO") == "custom",
            "panel_domain": creds.get("PANEL_DOMAIN", ""),
            "detected_domains": detected_server_domains()
        })

    def handle_put_settings(self, body):
        creds = get_panel_creds()
        curr_pwd = body.get("current_password", "")
        new_user = body.get("new_username", "").strip() or creds.get("PANEL_USER", "")
        new_pwd = body.get("new_password", "").strip() or creds.get("PANEL_PASS_PLAIN", "")
        new_secret = body.get("new_secret", "").strip().lstrip('/')
        new_name = body.get("panel_name", "").strip()
        new_logo = body.get("panel_logo", "").strip()
        
        curr_hash = hashlib.sha256(curr_pwd.encode()).hexdigest()
        if curr_hash != creds.get("PANEL_PASS_HASH"):
            return self.send_json(401, {"error": "Invalid current password"})

        new_domain = None          # None = field not sent, keep the saved domain; "" = clear it
        if "panel_domain" in body:
            try:
                new_domain = clean_panel_domain(body.get("panel_domain"))
            except ValueError as e:
                return self.send_json(400, {"error": str(e)})

        write_panel_creds(new_user, new_pwd, secret=new_secret, panel_name=new_name or None, panel_logo=new_logo or None, panel_domain=new_domain)
        self.send_json(200, {"success": True, "secret": new_secret, "panel_name": new_name or creds.get("PANEL_NAME", DEFAULT_PANEL_NAME), "panel_logo": new_logo or creds.get("PANEL_LOGO", "🦜"),
                             "panel_domain": creds.get("PANEL_DOMAIN", "") if new_domain is None else new_domain})

    # --- RESELLER HANDLERS (admin only) ---
    def handle_get_resellers(self):
        resellers = read_resellers()
        users = read_db()
        v2_users = v2_users_safe()
        usage_map = ssh_usage_by_owner(users)
        v2_map = v2_usage_by_owner()
        conn_used_map = {}
        for u in users:
            o = u.get("owner", "admin")
            conn_used_map[o] = conn_used_map.get(o, 0) + int(u.get("conn_limit", 1) or 1)
        result = []
        for r in resellers:
            if r["rtype"] == "v2ray":
                created = len(v2_owned_names(r["username"], v2_users))
            else:
                created = len([u for u in users if u.get("owner") == r["username"]])
            is_expired = False
            try:
                exp = datetime.strptime(r["expire_date"], "%Y-%m-%d")
                is_expired = exp < datetime.now()
            except ValueError:
                pass
            result.append({
                "username": r["username"],
                "password": r["password"],
                "expire_date": r["expire_date"],
                "max_users": r["max_users"],
                "max_conn": r.get("max_conn", 0),
                "max_total_conn": r.get("max_total_conn", 0),
                "total_conn_used": 0 if r["rtype"] == "v2ray" else conn_used_map.get(r["username"], 0),
                "created_users": created,
                "ssh_used_bytes": 0 if r["rtype"] == "v2ray" else usage_map.get(r["username"], [0, 0, 0])[1],
                "ssh_daily_used_bytes": 0 if r["rtype"] == "v2ray" else usage_map.get(r["username"], [0, 0, 0])[2],
                "used_bytes": (v2_map if r["rtype"] == "v2ray" else usage_map).get(r["username"], [0, 0, 0])[1],
                "daily_used_bytes": (v2_map if r["rtype"] == "v2ray" else usage_map).get(r["username"], [0, 0, 0])[2],
                "enabled": r["enabled"],
                "is_expired": is_expired,
                "type": r["rtype"],
                "protos": r["protos"],
                "slowdns": bool(r.get("slowdns"))
            })
        self.send_json(200, {"resellers": result})

    def handle_post_reseller(self, body):
        try:
            un = body.get("username", "").strip()
            pwd = body.get("password", "") or generate_password()
            days = int(body.get("days", 30))
            max_users = int(body.get("max_users", 10))
            max_conn = int(body.get("max_conn", 0) or 0)
            max_total = int(body.get("max_total_conn", 0) or 0)
            if max_total < 0 or max_total > 100000:
                return self.send_json(400, {"error": "Max total connections must be 0-100000 (0 = no limit)"})
            if max_users < 1:
                return self.send_json(400, {"error": "Max accounts must be at least 1"})
            if max_conn < 0 or max_conn > 1000:
                return self.send_json(400, {"error": "Max connections per account must be 0-1000 (0 = no limit)"})
            rtype = str(body.get("type", "ssh")).strip().lower()

            if not re.match(r'^[a-zA-Z0-9_]{3,32}$', un):
                return self.send_json(400, {"error": "Invalid username (3-32 chars, alphanumeric + underscore)"})
            if rtype not in RESELLER_TYPES:
                return self.send_json(400, {"error": "Reseller type must be SSH or V2Ray"})
            if rtype == "v2ray":
                protos = norm_protos(body.get("protos", ["all"]))
                if not protos:
                    return self.send_json(400, {"error": "Choose at least one V2Ray protocol"})
            else:
                protos = []

            # Check conflicts with admin username
            creds = get_panel_creds()
            if un == creds.get("PANEL_USER") or un.lower() == "admin":
                return self.send_json(400, {"error": "Username conflicts with admin"})

            resellers = read_resellers()
            if any(r["username"] == un for r in resellers):
                return self.send_json(400, {"error": "Reseller already exists"})

            new_r = {
                "username": un,
                "password": pwd,
                "expire_date": calculate_expire_date(days),
                "max_users": max_users,
                "max_conn": max_conn,
                "max_total_conn": max_total,
                "enabled": True,
                "rtype": rtype,
                "protos": protos,
                "slowdns": bool(body.get("slowdns")) and rtype == "v2ray"
            }
            resellers.append(new_r)
            write_resellers(resellers)
            self.send_json(200, dict(new_r, type=rtype))
        except Exception as e:
            self.send_json(400, {"error": str(e)})

    def handle_put_reseller(self, username, body):
        resellers = read_resellers()
        idx = next((i for i, r in enumerate(resellers) if r["username"] == username), -1)
        if idx == -1:
            return self.send_json(404, {"error": "Reseller not found"})

        r = dict(resellers[idx])
        old_name, old_type = r["username"], r["rtype"]
        pass_changed = False
        try:
            # ---- validate everything first, change nothing until it all passes ----
            new_name = str(body.get("new_username", "") or "").strip()
            if new_name and new_name != old_name:
                if not re.match(r'^[a-zA-Z0-9_]{3,32}$', new_name):
                    return self.send_json(400, {"error": "Invalid username (3-32 chars, alphanumeric + underscore)"})
                creds = get_panel_creds()
                if new_name == creds.get("PANEL_USER") or new_name.lower() == "admin":
                    return self.send_json(400, {"error": "Username conflicts with admin"})
                if any(x["username"] == new_name for x in resellers):
                    return self.send_json(400, {"error": "Another reseller already uses this username"})
            else:
                new_name = old_name

            new_type = str(body.get("type", "") or old_type).strip().lower()
            if new_type not in RESELLER_TYPES:
                return self.send_json(400, {"error": "Reseller type must be SSH or V2Ray"})
            r["rtype"] = new_type

            if body.get("password"):
                r["password"] = str(body["password"])
                pass_changed = True

            days = body.get("days")
            if days not in (None, ""):
                days = int(days)
                if days < 1:
                    return self.send_json(400, {"error": "Days must be at least 1"})
                r["expire_date"] = calculate_expire_date(days)
            elif body.get("expire_date"):
                ed = str(body["expire_date"]).strip()
                try:
                    datetime.strptime(ed, "%Y-%m-%d")
                except ValueError:
                    return self.send_json(400, {"error": "Invalid expiry date"})
                r["expire_date"] = ed

            if "max_users" in body:
                mu = int(body["max_users"])
                if mu < 1:
                    return self.send_json(400, {"error": "Max accounts must be at least 1"})
                r["max_users"] = mu
            if "max_conn" in body:
                mc = int(body["max_conn"] or 0)
                if mc < 0 or mc > 1000:
                    return self.send_json(400, {"error": "Max connections per account must be 0-1000 (0 = no limit)"})
                r["max_conn"] = mc
            if "max_total_conn" in body:
                mt = int(body["max_total_conn"] or 0)
                if mt < 0 or mt > 100000:
                    return self.send_json(400, {"error": "Max total connections must be 0-100000 (0 = no limit)"})
                r["max_total_conn"] = mt

            if new_type == "v2ray":
                if "protos" in body:
                    protos = norm_protos(body["protos"])
                    if not protos:
                        return self.send_json(400, {"error": "Choose at least one V2Ray protocol"})
                    r["protos"] = protos
                elif old_type != "v2ray":
                    r["protos"] = ["all"]
                if "slowdns" in body:
                    r["slowdns"] = bool(body["slowdns"])
                elif old_type != "v2ray":
                    r["slowdns"] = False
            else:
                r["protos"] = []
                r["slowdns"] = False
        except (TypeError, ValueError):
            return self.send_json(400, {"error": "Invalid number in the form"})

        # ---- apply ----
        renamed = new_name != old_name
        moved = (0, 0)
        if renamed:
            try:
                moved = reassign_owner(old_name, new_name)
            except Exception as e:
                try:
                    reassign_owner(new_name, old_name)     # best-effort rollback
                except Exception:
                    pass
                return self.send_json(500, {"error": "Rename failed: %s" % e})
            r["username"] = new_name
        resellers[idx] = r
        write_resellers(resellers)

        # he must log in again after a rename or a service change (tabs / permissions change)
        if renamed or new_type != old_type:
            tokens = [t for t, s in sessions.items()
                      if s.get("username") == old_name and s.get("role") == "reseller"]
            for t in tokens:
                del sessions[t]
            if tokens:
                save_sessions()
        self.send_json(200, dict(r, type=r["rtype"], renamed=renamed,
                                 moved_ssh=moved[0], moved_v2ray=moved[1]))

    def handle_toggle_reseller(self, username):
        resellers = read_resellers()
        idx = next((i for i, r in enumerate(resellers) if r["username"] == username), -1)
        if idx == -1:
            return self.send_json(404, {"error": "Reseller not found"})

        resellers[idx]["enabled"] = not resellers[idx]["enabled"]
        write_resellers(resellers)
        self.send_json(200, {"success": True, "enabled": resellers[idx]["enabled"]})

    def handle_delete_reseller(self, username, delete_users=False):
        resellers = read_resellers()
        idx = next((i for i, r in enumerate(resellers) if r["username"] == username), -1)
        if idx == -1:
            return self.send_json(404, {"error": "Reseller not found"})

        if delete_users and resellers[idx]["rtype"] == "v2ray":
            for n in v2_owned_names(username):
                v2_cli(["del", n])
        elif delete_users:
            users = read_db()
            owned = [u for u in users if u.get("owner") == username]
            for u in owned:
                un = u["username"]
                force_delete_system_user(un)
                run_cmd(f"rm -f {BW_DIR}/{un}.*", ignore_errors=True)
                run_cmd(f"rm -f {BANNER_DIR}/{un}.txt", ignore_errors=True)
            
            with db_lock:
                if os.path.exists(DB_FILE):
                    with open(DB_FILE, "r") as f:
                        lines = f.readlines()
                    owned_names = set(u["username"] for u in owned)
                    with open(DB_FILE, "w") as f:
                        for line in lines:
                            parts = line.strip().split(":")
                            if parts and parts[0] not in owned_names:
                                f.write(line)

        del resellers[idx]
        write_resellers(resellers)

        # Invalidate reseller's sessions
        tokens_to_remove = [t for t, s in sessions.items() if s.get("username") == username and s.get("role") == "reseller"]
        for t in tokens_to_remove:
            del sessions[t]
        if tokens_to_remove:
            save_sessions()

        self.send_json(200, {"success": True})

    # ================= V2RAY (XRAY) =================
    def _v2_actor(self, session):
        """('admin', None) or ('reseller', record). Sends an error and returns None when not allowed."""
        if session.get("role") == "admin":
            return ("admin", None)
        r = get_reseller(session)
        if not r:
            self.send_json(403, {"error": "Reseller account not found"})
            return None
        bad = reseller_problem(r)
        if bad:
            self.send_json(403, {"error": bad})
            return None
        if r["rtype"] != "v2ray":
            self.send_json(403, {"error": "Your reseller account can only manage SSH accounts"})
            return None
        return ("reseller", r)

    @staticmethod
    def _v2_owns(actor, users, name):
        u = users.get(name)
        if not u:
            return False
        return actor[0] == "admin" or u.get("owner", "admin") == actor[1]["username"]

    def _v2_ready(self):
        if not v2_installed():
            self.send_json(409, {"error": "V2Ray is not installed. Install it from the menu (option 22) first."})
            return None
        try:
            mod = v2_module()
        except Exception as e:
            self.send_json(500, {"error": "Cannot load the V2Ray manager: %s" % e})
            return None
        if mod is None or getattr(mod, "FFV2RAY_API", 1) < 2:
            self.send_json(409, {"error": "The V2Ray manager is outdated (no device limit support). "
                                          "Update it from the menu: V2Ray > Update, then restart the panel."})
            return None
        return mod

    def handle_v2_subscription(self, name, token, qs):
        def deny():
            self.send_response(404)
            self.send_header('Content-Type', 'text/plain; charset=utf-8')
            self.end_headers()
            self.wfile.write(b"404 Not Found\n")
        try:
            if not v2_installed():
                return deny()
            mod = v2_module()
            u = mod.load_users().get(name) if mod else None
            if not u or not hmac.compare_digest(token, v2_sub_token(name, u)):
                return deny()
            with_info = qs.get("info", ["1"])[0] != "0"
            headers, body = v2_build_subscription(mod, name, u, with_info)
            self.send_response(200)
            for k, v in headers.items():
                self.send_header(k, v)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except Exception as e:
            print("subscription error: %s" % e, file=sys.stderr)
            try:
                deny()
            except Exception:
                pass

    def handle_v2_usage(self, name, token, is_data):
        def deny():
            body = b"404 Not Found\n"
            self.send_response(404)
            self.send_header('Content-Type', 'text/plain; charset=utf-8')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        try:
            if not v2_installed():
                return deny()
            mod = v2_module()
            u = mod.load_users().get(name) if mod else None
            if not u or not hmac.compare_digest(token, v2_sub_token(name, u)):
                return deny()
            if is_data:
                return self.send_json(200, v2_usage_data(mod, name, u),
                                      {"Cache-Control": "no-store", "X-Robots-Tag": "noindex"})
            body = v2_usage_page_html(name).encode("utf-8")
            self.send_response(200)
            self.send_header('Content-Type', 'text/html; charset=utf-8')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('X-Robots-Tag', 'noindex, nofollow')
            self.send_header('Referrer-Policy', 'no-referrer')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        except Exception as e:
            print("usage page error: %s" % e, file=sys.stderr)
            try:
                deny()
            except Exception:
                pass

    def _v2_usage_url(self, name, u):
        """Normal browser link the client can open to see his usage."""
        host = self.headers.get("X-Forwarded-Host") or ""
        scheme = (self.headers.get("X-Forwarded-Proto") or "").split(",")[0].strip().lower()
        if scheme not in ("http", "https"):
            scheme = PANEL_SCHEME                       # what this panel really serves (https when a certificate is loaded)
        if not host:
            dom = get_panel_creds().get("PANEL_DOMAIN", "")
            if dom and PANEL_SCHEME == "https":         # use the exact domain of the certificate, not the IP the admin typed
                host = dom + ("" if int(PORT) == 443 else ":%s" % PORT)
                scheme = "https"
            else:
                host = self.headers.get("Host") or ""
        if not host:
            return ""
        return "%s://%s/u/%s/%s" % (scheme, host, name, v2_sub_token(name, u))

    def _v2_detail(self, mod, name, actor=None):
        st, users, usage = mod.load_settings(), mod.load_users(), mod.load_usage()
        u = users.get(name)
        if not u:
            return None
        p = mod.PROTOS[u["proto"]]
        fields = [["Remarks", name], ["Domain", st["domain"]], ["Port TLS", st["tls_port"]],
                  ["Port none TLS", st["http_port"]], ["Port GRPC", st["tls_port"]],
                  ["Password" if u["proto"] in ("trojan", "shadowsocks") else "ID", u["id"]]]
        if u["proto"] == "shadowsocks":
            fields.append(["Method", u.get("method") or st.get("ss_method") or SS_DEFAULT_METHOD])
            fields.append(["Direct port (TCP+UDP, fastest)", "%s : %s" % (
                (st.get("ss_host") or "").strip() or st.get("domain", ""), st.get("ss_port", 8388))])
        if u["proto"] == "vless":
            fields.append(["Encryption", "none"])
        elif u["proto"] == "vmess":
            fields += [["AlterId", "0"], ["Security", "auto"]]
        fields += [["Network", "ws"], ["Path", u.get("path") or p["path"]], ["ServiceName", p["grpc"]]]
        xh = getattr(mod, "xhttp_supported", None)          # same check the menu uses (Xray core new enough?)
        if xh and xh(st) and p.get("xpath"):
            fields += [["XHTTP Path", p["xpath"]], ["XHTTP Mode", "auto (packet-up if your app asks)"]]
        cl = mod.user_conn_limit(u)
        fields.append(["Devices", str(cl) if cl > 0 else "Unlimited"])
        return {"user": v2_summary(mod, name, u, usage, int(time.time())), "fields": fields,
                "usage_url": self._v2_usage_url(name, u),
                "links": [{"label": l, "link": k} for l, k in mod.build_links(st, name, u)]
                         + (v2_dnstt_links(name, u) if (actor or getattr(self, "_v2_actor", None))
                            and slowdns_allowed(actor or self._v2_actor) else [])}

    def handle_v2_get(self, api_path, qs, actor):
        self._v2_actor = actor
        parts = api_path.strip("/").split("/")          # api / v2ray / <sub> / [name]
        sub = parts[2] if len(parts) > 2 else ""
        is_admin = actor[0] == "admin"
        if sub == "status" and not v2_installed():
            return self.send_json(200, {"installed": False})
        mod = self._v2_ready()
        if mod is None:
            return
        try:
            all_users = mod.load_users()
            mine = {n: u for n, u in all_users.items() if self._v2_owns(actor, all_users, n)}
            if sub == "status":
                st = mod.load_settings()
                counts = {p: 0 for p in V2_PROTOS}
                for u in mine.values():
                    counts[u.get("proto")] = counts.get(u.get("proto"), 0) + 1
                active = lambda n: run_cmd(["systemctl", "is-active", n], ignore_errors=True)[0] == 0
                data = {
                    "installed": True, "domain": st.get("domain", ""), "tls_port": st.get("tls_port"),
                    "http_port": st.get("http_port"), "counts": counts, "total": len(mine),
                    "xray_running": active(mod.XRAY_SERVICE), "nginx_running": active(mod.NGINX_SERVICE),
                    "limiter_running": active(V2_LIMITER_SERVICE),
                    "is_admin": is_admin,
                    "allowed_protos": list(V2_PROTOS) if is_admin else reseller_protos(actor[1]),
                    "slowdns": slowdns_allowed(actor)}
                if not is_admin:
                    data["max_users"] = actor[1]["max_users"]
                    data["max_conn"] = actor[1].get("max_conn", 0)
                    data["created"] = len(mine)
                return self.send_json(200, data)
            if sub == "users" and len(parts) == 3:
                proto = (qs.get("proto", [""])[0] or "").lower()
                usage, now = mod.load_usage(), int(time.time())
                order = {p: i for i, p in enumerate(V2_PROTOS)}
                names = sorted(mine, key=lambda n: (order.get(mine[n].get("proto"), 9), n))
                if proto in V2_PROTOS:
                    names = [n for n in names if mine[n].get("proto") == proto]
                return self.send_json(200, {"users": [v2_summary(mod, n, mine[n], usage, now) for n in names]})
            if sub == "users" and len(parts) == 4:
                if not V2_NAME_RE.match(parts[3]):
                    return self.send_json(400, {"error": "Invalid account name"})
                if parts[3] not in mine:
                    return self.send_json(404, {"error": "Account not found"})
                d = self._v2_detail(mod, parts[3])
                return self.send_json(200, d) if d else self.send_json(404, {"error": "Account not found"})
            if sub == "slowdns" and len(parts) == 3:
                return self._slowdns_info(actor)
            if sub == "users" and len(parts) == 5 and parts[4] == "slowdns":
                if not V2_NAME_RE.match(parts[3]):
                    return self.send_json(400, {"error": "Invalid account name"})
                if parts[3] not in mine:
                    return self.send_json(404, {"error": "Account not found"})
                return self._slowdns_config(actor, all_users[parts[3]], parts[3], qs)
            if sub == "online":
                om = v2_online_map()
                return self.send_json(200, {"online": {n: v for n, v in om.items() if n in mine}})
            if sub == "clientopts":
                if not self._v2_manager_has(mod, "cmd_clientopts"):
                    return
                st = mod.load_settings()
                return self.send_json(200, {"address": st.get("cfg_address", ""), "sni": st.get("cfg_sni", ""),
                                            "host": st.get("cfg_host", ""), "domain": st.get("domain", ""),
                                            "fake_site": st.get("fake_site", "")})
            if sub == "transports":
                if not is_admin:
                    return self.send_json(403, {"error": "Admin access required"})
                if not self._v2_manager_has(mod, "cmd_transports"):
                    return
                st = mod.load_settings()
                return self.send_json(200, {"xhttp": st.get("xhttp", "on"), "reality_port": int(st.get("reality_port") or 0),
                                            "reality_dest": st.get("reality_dest", ""), "reality_sni": st.get("reality_sni", ""),
                                            "public_key": st.get("reality_public", ""), "short_id": st.get("reality_short_id", ""),
                                            "safe_mode": st.get("ext_safe") or "normal", "domain": st.get("domain", ""),
                                            "link_id": st.get("link_id", "uuid")})
            return self.send_json(404, {"error": "Not Found"})
        except Exception as e:
            print("V2Ray GET error: %s" % e, file=sys.stderr)
            return self.send_json(500, {"error": str(e)})

    def _v2_run(self, args, mod, name=None, then_expiry=None):
        code, out, err = v2_cli(args)
        if code != 0:
            msg = (err or out or "Manager command failed").replace("Error: ", "").strip()
            return self.send_json(400, {"error": msg})
        if then_expiry and name:
            code, out, err = v2_set_expiry(name, then_expiry)
            if code != 0:
                return self.send_json(400, {"error": (err or out or "Could not set the expiry").replace("Error: ", "").strip()})
        d = self._v2_detail(mod, name) if name else None
        return self.send_json(200, dict(d or {}, success=True))

    def _v2_check_sell(self, mod, actor, proto):
        """Reseller rules for a NEW account: protocol allowed + quota left. True when fine."""
        if actor[0] == "admin":
            return True
        r = actor[1]
        if proto not in reseller_protos(r):
            self.send_json(403, {"error": "You are not allowed to sell %s accounts" % proto.upper()})
            return False
        owned = len(v2_owned_names(r["username"], mod.load_users()))
        if owned >= r["max_users"]:
            self.send_json(403, {"error": "Account limit reached (%d)" % r["max_users"]})
            return False
        return True

    def _v2_manager_has(self, mod, feature):
        """True when the installed V2Ray manager knows `feature`; else sends a clear 409."""
        if hasattr(mod, feature):
            return True
        self.send_json(409, {"error": "The V2Ray manager on this server is old and does not support this yet. "
                                      "Open the menu once (it refreshes the manager), then restart the panel: "
                                      "systemctl restart visibleTech-panel"})
        return False

    def _v2_conn_ok(self, actor, conn):
        """Reseller per-account connection cap for V2Ray (0/unlimited is refused when a cap is set)."""
        if actor[0] == "admin":
            return True
        err = reseller_conn_error(actor[1], conn)
        if err:
            self.send_json(403, {"error": err})
            return False
        return True

    def _slowdns_info(self, actor):
        if not slowdns_allowed(actor):
            return self.send_json(403, {"error": "SlowDNS access is not enabled for your account"})
        is_admin = actor[0] == "admin"
        tunnels = slowdns_tunnels(check_running=is_admin)
        if not is_admin:     # resellers only need the NS domains that already forward to V2Ray
            tunnels = [{"domain": t["domain"], "target": t["target"]} for t in tunnels if t["target"] in SLOWDNS_PORTS]
        return self.send_json(200, {"is_admin": is_admin, "installed": os.path.isfile(FASTDNS_MAIN_UNIT),
                                    "settings": slowdns_load(), "pubkey": slowdns_pubkey(), "tunnels": tunnels,
                                    "can_switch": os.path.isfile(FASTDNS_MODED)})

    def _slowdns_config(self, actor, u, name, qs):
        if not slowdns_allowed(actor):
            return self.send_json(403, {"error": "SlowDNS access is not enabled for your account"})
        cfg = slowdns_load()
        q = lambda k: (qs.get(k, [""])[0] or "").strip()
        try:
            ns = slowdns_norm_ns(q("ns")) or slowdns_norm_ns(cfg.get("ns"))
            if not ns:
                main = next((t["domain"] for t in slowdns_tunnels() if t["main"]), "")
                ns = main
            if not ns:
                return self.send_json(409, {"error": "No NS domain yet. Install FastDns from the menu, or set one in V2Ray > SlowDNS."})
            resolver = slowdns_resolve(q("resolver")) or cfg.get("resolver") or ""
            if not resolver:
                return self.send_json(409, {"error": "No DNS resolver set. Enter one here, or set a default in V2Ray > SlowDNS."})
            port = slowdns_norm_port(q("port"), slowdns_norm_port(cfg.get("port")))
        except ValueError as e:
            return self.send_json(400, {"error": str(e)})
        proto = u.get("proto")
        if proto not in SLOWDNS_PORTS:
            return self.send_json(400, {"error": "Unsupported protocol"})
        return self.send_json(200, {
            "config": slowdns_build_config(proto, u["id"], ns, resolver, port, slowdns_pubkey(), u.get("method")),
            "filename": "slowdns-v2ray-%s.json" % name,
            "ns": ns, "resolver": resolver, "port": port, "proto": proto,
            "pubkey": slowdns_pubkey(),
            "warning": slowdns_warning(ns, proto, actor[0] == "admin")})

    def _slowdns_save_settings(self, body):
        try:
            ns = slowdns_norm_ns(body.get("ns"))
            raw = str(body.get("resolver") or "").strip()
            ip = slowdns_resolve(raw)
            port = slowdns_norm_port(body.get("port"))
        except ValueError as e:
            return self.send_json(400, {"error": str(e)})
        cfg = {"ns": ns, "resolver": ip, "resolver_name": "" if raw == ip else raw, "port": port}
        try:
            slowdns_save(cfg)
        except OSError as e:
            return self.send_json(500, {"error": "Could not save: %s" % e})
        return self.send_json(200, {"success": True, "settings": cfg})

    def _slowdns_set_target(self, body):
        target = str(body.get("target", "")).strip().lower()
        domain = str(body.get("domain", "")).strip().lower()
        if target not in ("ssh",) + tuple(SLOWDNS_PORTS):
            return self.send_json(400, {"error": "Target must be SSH, VMess, VLess, Trojan or Shadowsocks"})
        if domain not in [t["domain"] for t in slowdns_tunnels()]:
            return self.send_json(404, {"error": "Unknown tunnel domain"})
        try:
            with open(FASTDNS_MODED, "rb") as f:
                has_feature = b"--set-target" in f.read()
        except OSError:
            has_feature = False
        if not has_feature:
            return self.send_json(409, {"error": "The FastDns script on this server is old. Open the menu once "
                                                 "(DNSTT, option 9) so it refreshes, then try again."})
        try:
            res = subprocess.run(["bash", FASTDNS_MODED, "--set-target", target, domain],
                                 capture_output=True, text=True, timeout=60)
        except Exception as e:
            return self.send_json(500, {"error": str(e)})
        text = re.sub(r'\x1b\[[0-9;]*m', '', (res.stdout or "") + "\n" + (res.stderr or ""))
        lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
        if res.returncode != 0:
            return self.send_json(400, {"error": (lines[-1] if lines else "Failed").lstrip("\u274c ").strip()})
        return self.send_json(200, {"success": True, "message": " ".join(lines[:2]) or "Updated",
                                    "tunnels": slowdns_tunnels(check_running=True)})

    def handle_v2_post(self, path, body, actor):
        self._v2_actor = actor
        mod = self._v2_ready()
        if mod is None:
            return
        owner = (STORE_OWNER if getattr(self, "_v2_via_store", False) else "admin") if actor[0] == "admin" else actor[1]["username"]
        parts = path.strip("/").split("/")
        sub = parts[2] if len(parts) > 2 else ""
        try:
            if path == "/api/v2ray/users":                       # create
                proto = str(body.get("proto", "")).lower()
                name = str(body.get("name", "")).strip()
                if proto not in V2_PROTOS:
                    return self.send_json(400, {"error": "Choose VMess, VLess, Trojan or Shadowsocks"})
                if not V2_NAME_RE.match(name):
                    return self.send_json(400, {"error": "Name: 2-24 letters, digits, _ or -"})
                if not self._v2_check_sell(mod, actor, proto):
                    return
                days = v2_num(body.get("days"), 30, 1, 3650)
                conn = int(v2_num(body.get("conn_limit"), 1, 0, 1000))
                if not self._v2_conn_ok(actor, conn):
                    return
                if str(body.get("custom_id") or "").strip() and not self._v2_manager_has(mod, "ID_RE"):
                    return
                ws_path = str(body.get("ws_path") or "").strip()
                if ws_path and not self._v2_manager_has(mod, "cmd_setpath"):
                    return
                return self._v2_run(["add", "--proto", proto, "--name", name, "--days", v2_fmt(days),
                                     "--total", v2_fmt(v2_num(body.get("total_gb"))),
                                     "--daily", v2_fmt(v2_num(body.get("daily_gb"))),
                                     "--conn", str(conn), "--owner", owner]
                                    + (["--id", str(body.get("custom_id")).strip()] if str(body.get("custom_id") or "").strip() else [])
                                    + (["--path", ws_path] if ws_path else []),
                                    mod, name,
                                    then_expiry=(exp_from_days("day", int(days)) if exp_mode_of(body) == "day" else None))
            if path == "/api/v2ray/trial":                       # trial
                proto = str(body.get("proto", "")).lower()
                if proto not in V2_PROTOS:
                    return self.send_json(400, {"error": "Choose VMess, VLess, Trojan or Shadowsocks"})
                if not self._v2_check_sell(mod, actor, proto):
                    return
                name = str(body.get("name", "")).strip()
                if not name:
                    import random
                    users = mod.load_users()
                    while True:
                        name = "trial%04d" % random.randint(0, 9999)
                        if name not in users:
                            break
                if not V2_NAME_RE.match(name):
                    return self.send_json(400, {"error": "Name: 2-24 letters, digits, _ or -"})
                hours = v2_num(body.get("hours"), 1, 1, 720)
                conn = int(v2_num(body.get("conn_limit"), 1, 0, 1000))
                if not self._v2_conn_ok(actor, conn):
                    return
                if str(body.get("custom_id") or "").strip() and not self._v2_manager_has(mod, "ID_RE"):
                    return
                return self._v2_run(["add", "--proto", proto, "--name", name, "--hours", v2_fmt(hours),
                                     "--total", v2_fmt(v2_num(body.get("total_gb"))), "--trial",
                                     "--conn", str(conn), "--owner", owner]
                                    + (["--id", str(body.get("custom_id")).strip()] if str(body.get("custom_id") or "").strip() else []),
                                    mod, name)
            if path == "/api/v2ray/clientopts":
                if actor[0] != "admin":
                    return self.send_json(403, {"error": "Admin access required"})
                if not self._v2_manager_has(mod, "cmd_clientopts"):
                    return
                args = ["clientopts"]
                if body.get("reset"):
                    args.append("--reset")
                for key in ("address", "sni", "host"):
                    if key in body:
                        args += ["--" + key, str(body.get(key) or "").strip()]
                code, out, err = v2_cli(args)
                if code != 0:
                    return self.send_json(400, {"error": (err or out or "Failed").replace("Error: ", "").strip()})
                try:
                    data = json.loads(out)
                except Exception:
                    data = {}
                return self.send_json(200, dict(data, success=True))
            if path == "/api/v2ray/transports":
                if actor[0] != "admin":
                    return self.send_json(403, {"error": "Admin access required"})
                if not self._v2_manager_has(mod, "cmd_transports"):
                    return
                args = ["transports"]
                if body.get("reset"):
                    args.append("--reset")
                if body.get("regen_keys"):
                    args.append("--regen-keys")
                if "reality_port" in body:
                    args += ["--reality-port", str(int(v2_num(body.get("reality_port"), 0, 0, 65535)))]
                if str(body.get("link_id") or "") in ("uuid", "raw"):
                    args += ["--link-id", str(body.get("link_id"))]
                for key, flag in (("reality_dest", "--reality-dest"), ("reality_sni", "--reality-sni")):
                    if str(body.get(key) or "").strip():
                        args += [flag, str(body.get(key)).strip()]
                code, out, err = v2_cli(args, timeout=120)
                if code != 0:
                    return self.send_json(400, {"error": (err or out or "Failed").replace("Error: ", "").strip()})
                try:
                    data = json.loads(out.splitlines()[-1])
                except Exception:
                    data = {}
                return self.send_json(200, dict(data, success=True))
            if path == "/api/v2ray/fakesite":
                if actor[0] != "admin":
                    return self.send_json(403, {"error": "Admin access required"})
                if not self._v2_manager_has(mod, "cmd_fakesite"):
                    return
                tpl = str(body.get("template") or "").strip()
                if body.get("off") or not tpl:
                    args = ["fakesite", "--off"]
                elif tpl in ("business", "cloud", "blog"):
                    args = ["fakesite", "--template", tpl]
                else:
                    return self.send_json(400, {"error": "Unknown template"})
                code, out, err = v2_cli(args)
                if code != 0:
                    return self.send_json(400, {"error": (err or out or "Failed").replace("Error: ", "").strip()})
                try:
                    data = json.loads(out)
                except Exception:
                    data = {}
                return self.send_json(200, dict(data, success=True))
            if path in ("/api/v2ray/slowdns/settings", "/api/v2ray/slowdns/target"):
                if actor[0] != "admin":
                    return self.send_json(403, {"error": "Admin access required"})
                if path.endswith("/settings"):
                    return self._slowdns_save_settings(body)
                return self._slowdns_set_target(body)
            if path == "/api/v2ray/cleanup":
                if actor[0] != "admin":
                    return self.send_json(403, {"error": "Admin access required"})
                code, out, err = v2_cli(["cleanup"])
                return self.send_json(200 if code == 0 else 400, {"success": code == 0, "message": out or err})
            if sub == "users" and len(parts) == 5:
                name, action = parts[3], parts[4]
                if not V2_NAME_RE.match(name):
                    return self.send_json(400, {"error": "Invalid account name"})
                if not self._v2_owns(actor, mod.load_users(), name):
                    return self.send_json(404, {"error": "Account not found"})
                if action in ("lock", "unlock"):
                    return self._v2_run([action, name], mod, name)
                if action == "rename":
                    # admin only: change the account name (the id/UUID stays, clients keep working, Xray is not restarted)
                    if actor[0] != "admin":
                        return self.send_json(403, {"error": "Only the admin can rename an account"})
                    new_name = str(body.get("new_name") or "").strip()
                    if not V2_NAME_RE.match(new_name):
                        return self.send_json(400, {"error": "Name must be 2-24 characters: letters, digits, _ or -"})
                    if not self._v2_manager_has(mod, "cmd_rename"):
                        return
                    code, out, err = v2_cli(["rename", name, new_name])
                    if code != 0:
                        return self.send_json(400, {"error": (err or out or "Could not rename the account").replace("Error: ", "").strip()})
                    try:                                    # the account's own admin message follows the new name
                        src = os.path.join(V2_ADMIN_MSG_DIR, name + ".txt")
                        dst = os.path.join(V2_ADMIN_MSG_DIR, new_name + ".txt")
                        if os.path.isfile(src) and not os.path.exists(dst):
                            os.rename(src, dst)
                    except OSError:
                        pass
                    d = self._v2_detail(mod, new_name)
                    return self.send_json(200, dict(d or {}, success=True))
                if action == "expiry":
                    # set the exact expiry date/time (epoch seconds), or 0 = never (admin only)
                    if body.get("from_today") not in (None, ""):
                        # expiry = now + N days (N counted from today, not from the old expiry)
                        days_ft = v2_num(body.get("from_today"), 30, 0, 3650)
                        ts = exp_from_days("day", int(days_ft)) if exp_mode_of(body) == "day" else int(time.time() + days_ft * 86400)
                    elif body.get("never"):
                        if actor[0] != "admin":
                            return self.send_json(403, {"error": "Only the admin can remove the expiry date"})
                        ts = 0
                    else:
                        try:
                            ts = int(float(body.get("expiry")))
                        except (TypeError, ValueError):
                            return self.send_json(400, {"error": "Choose a valid expiry date"})
                        if ts < 946684800 or ts > int(time.time()) + 20 * 365 * 86400:
                            return self.send_json(400, {"error": "Expiry date is out of range"})
                    code, out, err = v2_set_expiry(name, ts)
                    if code != 0:
                        print("V2Ray expiry error (%s): code=%s out=%s err=%s" % (name, code, out, err), file=sys.stderr)
                        return self.send_json(400, {"error": (err or out or "Could not change the expiry").replace("Error: ", "").strip()})
                    d = self._v2_detail(mod, name)
                    return self.send_json(200, dict(d or {}, success=True))
                if action == "renew":
                    days = v2_num(body.get("days"), 30, 1, 3650)
                    args = ["renew", name, "--days", v2_fmt(days)]
                    if body.get("reset"):
                        args.append("--reset")
                    return self._v2_run(args, mod, name)
                if action == "limit":
                    args = ["limit", name, "--total", v2_fmt(v2_num(body.get("total_gb"))),
                            "--daily", v2_fmt(v2_num(body.get("daily_gb")))]
                    if "conn_limit" in body:
                        new_conn = int(v2_num(body.get("conn_limit"), 1, 0, 1000))
                        if not self._v2_conn_ok(actor, new_conn):
                            return
                        args += ["--conn", str(new_conn)]
                    if body.get("reset"):
                        args.append("--reset")
                    return self._v2_run(args, mod, name)
            return self.send_json(404, {"error": "Not Found"})
        except Exception as e:
            print("V2Ray POST error: %s" % e, file=sys.stderr)
            return self.send_json(500, {"error": str(e)})

    def handle_v2_delete(self, path, actor):
        mod = self._v2_ready()
        if mod is None:
            return
        parts = path.strip("/").split("/")
        if len(parts) == 4 and parts[2] == "users" and V2_NAME_RE.match(parts[3]):
            if not self._v2_owns(actor, mod.load_users(), parts[3]):
                return self.send_json(404, {"error": "Account not found"})
            return self._v2_run(["del", parts[3]], mod)
        return self.send_json(404, {"error": "Not Found"})

    # ================= BACKUP / JOBS / REINSTALL / PROTOCOL CONTROL (admin only) =================
    def handle_backup_list(self):
        try:
            d = backup_dir()
            items = backup_list()
        except OSError as e:
            return self.send_json(500, {"error": "Cannot use the backup folder: %s" % e})
        s = backup_settings_load()
        self.send_json(200, {"dir": d, "keep": s["keep"], "default_dir": DEFAULT_BACKUP_DIR, "backups": items})

    def handle_backup_create(self):
        try:
            info = backup_create()
        except Exception as e:
            return self.send_json(500, {"error": "Backup failed: %s" % e})
        self.send_json(200, dict(info, success=True))

    def handle_backup_download(self, qs):
        name = qs.get("name", [""])[0]
        path = backup_path(name)
        if not path:
            return self.send_json(404, {"error": "Backup not found"})
        size = os.path.getsize(path)
        try:
            self.send_response(200)
            self.send_header("Content-Type", "application/gzip")
            self.send_header("Content-Disposition", 'attachment; filename="%s"' % name)
            self.send_header("Content-Length", str(size))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            sent = 0
            with open(path, "rb") as f:
                while True:
                    chunk = f.read(262144)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    sent += len(chunk)
            if sent == size:
                BACKUP_DOWNLOADED[name] = time.time()
        except (BrokenPipeError, ConnectionResetError):
            pass

    def handle_backup_delete(self, body):
        path = backup_path(body.get("name"))
        if not path:
            return self.send_json(404, {"error": "Backup not found"})
        try:
            os.remove(path)
        except OSError as e:
            return self.send_json(500, {"error": str(e)})
        BACKUP_DOWNLOADED.pop(os.path.basename(path), None)
        self.send_json(200, {"success": True})

    def handle_tg_get(self):
        self.send_json(200, tg_public(tg_load()))

    def handle_tg_save(self, body):
        c = tg_load()
        tok = str(body.get("token") or "").strip()
        if tok:
            c["token"] = tok
        if not TG_TOKEN_RE.match(c["token"]):
            return self.send_json(400, {"error": "That does not look like a bot token (get it from @BotFather)"})
        chat = str(body.get("chat") or "").strip()
        if not TG_CHAT_RE.match(chat):
            return self.send_json(400, {"error": "Chat ID must be a number like 7580427684 (a group starts with -100)"})
        c["chat"] = chat
        th = str(body.get("thread") or "").strip()
        c["thread"] = th if th.isdigit() else ""
        src = re.sub(r'[^a-z0-9_-]', '-', str(body.get("source") or "").strip().lower())[:24]
        if src:
            c["source"] = src
        try:
            keep = int(body.get("keep", 3))
        except (TypeError, ValueError):
            keep = 3
        c["keep"] = keep if 1 <= keep <= 100 else 3
        mode = str(body.get("mode") or c["mode"])
        val = str(body.get("val") or c["val"]).replace(" ", "")
        if mode == "daily":
            val = tg_norm_times(val)
        if not tg_sched_valid(mode, val):
            return self.send_json(400, {"error": "Invalid backup time. Minutes: 1,2,3,4,5,6,10,12,15,20,30. Hours: 1,2,3,4,6,8,12. Daily: HH:MM (max 6)."})
        c["mode"], c["val"] = mode, val
        c["on"] = bool(body.get("on", True))
        tg_save(c)
        if c["on"]:
            tg_cron_on(c)
        else:
            tg_cron_off()
        self.send_json(200, dict(tg_public(c), success=True))

    def handle_tg_toggle(self, body):
        c = tg_load()
        want = bool(body.get("on"))
        if want and not (c["token"] and c["chat"]):
            return self.send_json(400, {"error": "Save the bot token and chat ID first"})
        c["on"] = want
        tg_save(c)
        if want:
            tg_cron_on(c)
        else:
            tg_cron_off()
        self.send_json(200, dict(tg_public(c), success=True))

    def handle_tg_test(self):
        c = tg_load()
        if not (c["token"] and c["chat"]):
            return self.send_json(400, {"error": "Save the bot token and chat ID first"})
        try:
            tg_send_test(c)
        except Exception as e:
            return self.send_json(400, {"error": str(e)})
        self.send_json(200, {"success": True})

    def handle_tg_run(self):
        c = tg_load()
        if not (c["on"] and c["token"] and c["chat"]):
            return self.send_json(400, {"error": "Save the settings and turn auto-backup ON first"})
        try:
            r = subprocess.run([MENU_SCRIPT, "--tg-backup"], capture_output=True, text=True, timeout=300)
        except subprocess.TimeoutExpired:
            return self.send_json(500, {"error": "Timed out while sending the backup"})
        except OSError as e:
            return self.send_json(500, {"error": "Cannot run the menu script: %s" % e})
        out = ((r.stdout or "") + (r.stderr or "")).strip()[-300:]
        if r.returncode != 0:
            return self.send_json(400, {"error": out or "Backup was not sent"})
        self.send_json(200, {"success": True, "message": out})

    def handle_backup_settings(self, body):
        try:
            d = backup_clean_dir(body.get("dir") or DEFAULT_BACKUP_DIR)
            keep = int(body.get("keep", 10))
            if keep < 1 or keep > 200:
                raise ValueError("Keep between 1 and 200 backups")
            os.makedirs(d, mode=0o700, exist_ok=True)
            if not os.access(d, os.W_OK):
                raise ValueError("The panel cannot write to that folder")
        except (ValueError, TypeError, OSError) as e:
            return self.send_json(400, {"error": str(e) or "Invalid value"})
        backup_settings_save({"dir": d, "keep": keep})
        self.send_json(200, {"success": True, "dir": d, "keep": keep})

    def handle_backup_upload(self, qs, length):
        if length <= 0 or length > BACKUP_MAX_UPLOAD:
            return self.send_json(400, {"error": "Choose a backup file (max 1 GB)"})
        name = re.sub(r'[^A-Za-z0-9._-]', '_', qs.get("name", [""])[0])[:100]
        if not BACKUP_NAME_RE.match(name):
            name = "visibleTech_users_uploaded-%s.tar.gz" % time.strftime("%Y%m%d-%H%M%S")
        bdir = backup_dir()
        dest = os.path.join(bdir, name)
        if os.path.exists(dest):
            dest = os.path.join(bdir, name[:-7] + "-uploaded-%s.tar.gz" % time.strftime("%H%M%S"))
        tmp = dest + ".part"
        remaining = length
        with open(tmp, "wb") as f:
            while remaining > 0:
                chunk = self.rfile.read(min(262144, remaining))
                if not chunk:
                    break
                f.write(chunk)
                remaining -= len(chunk)
        if remaining:
            os.remove(tmp)
            return self.send_json(400, {"error": "Upload was interrupted - try again"})
        try:
            backup_validate(tmp)
        except ValueError as e:
            os.remove(tmp)
            return self.send_json(400, {"error": str(e)})
        os.chmod(tmp, 0o600)
        os.replace(tmp, dest)
        self.send_json(200, dict(backup_info(dest), success=True))

    def handle_backup_restore(self, body):
        name = body.get("name")
        path = backup_path(name)
        if not path:
            return self.send_json(404, {"error": "Backup not found"})
        try:
            backup_validate(path)
        except ValueError as e:
            return self.send_json(400, {"error": str(e)})
        opts = {"panel_login": bool(body.get("panel_login", False))}
        try:
            jid = job_start("restore", "Restore " + os.path.basename(path), lambda log: backup_restore(path, opts, log))
        except ValueError as e:
            return self.send_json(409, {"error": str(e)})
        self.send_json(200, {"success": True, "job": jid})

    def handle_job_get(self, job_id, qs):
        job = JOBS.get(job_id)
        if not job:
            return self.send_json(404, {"error": "Task not found"})
        try:
            since = max(0, int(qs.get("since", ["0"])[0]))
        except ValueError:
            since = 0
        self.send_json(200, job_public(job, since))

    def handle_jobs_list(self):
        with jobs_lock:
            items = sorted(JOBS.values(), key=lambda x: x["started"], reverse=True)[:5]
            out = [{"id": j["id"], "title": j["title"], "status": j["status"], "kind": j["kind"]} for j in items]
        self.send_json(200, {"jobs": out})

    def handle_reinstall_options(self):
        self.send_json(200, reinstall_catalog())

    def handle_reinstall(self, body):
        try:
            args, label, destructive, reboots = reinstall_build(body)
        except ValueError as e:
            return self.send_json(400, {"error": str(e)})
        cmd_preview = "./reinstall.sh " + reinstall_mask(args)
        if body.get("preview"):
            return self.send_json(200, {"success": True, "label": label, "destructive": destructive, "command": cmd_preview})
        if destructive:
            if body.get("confirm") != "REINSTALL":
                return self.send_json(400, {"error": "Type REINSTALL to confirm"})
            if not body.get("skip_backup"):
                bname = str(body.get("backup_name", ""))
                if not backup_path(bname) or bname not in BACKUP_DOWNLOADED:
                    return self.send_json(400, {"error": "Create a backup and download it to your device first (or tick 'skip backup')"})
        # what to tell the user at the end
        ip = reinstall_sysinfo().get("ip") or "SERVER-IP"
        mode = str(body.get("mode", "linux")).lower()
        user = str(body.get("username") or "").strip()
        if mode == "windows":
            port = str(body.get("rdp_port") or "").strip() or "3389"
            note = "Connect with Remote Desktop to %s:%s as %s with the password you typed." % (ip, port, user or "administrator")
        elif mode in ("netboot", "live") or mode == "dd":
            port = str(body.get("ssh_port") or "").strip() or "22"
            note = "Use your provider console (VNC) for netboot.xyz." if mode == "netboot" else \
                "Sign in: ssh -p %s %s@%s  (the password you typed, if you set one)" % (port, user or "root", ip)
        else:
            port = str(body.get("ssh_port") or "").strip() or "22"
            note = "Sign in: ssh -p %s %s@%s  (the password you typed)" % (port, user or "root", ip)
        try:
            jid = job_start("reinstall", "Reinstall: " + label,
                            lambda log: reinstall_run(args, label, reboots, note, log))
        except ValueError as e:
            return self.send_json(409, {"error": str(e)})
        self.send_json(200, {"success": True, "job": jid})

    def handle_protocol_action(self, service, action):
        p = proto_find(service)
        if not p or action not in PROTO_ACTIONS:
            return self.send_json(404, {"error": "Unknown service or action"})
        if service in ("sshd", "ssh") and action in ("stop", "disable"):
            return self.send_json(400, {"error": "Stopping SSH would lock you out of the server"})
        if p.get("check_file") and not os.path.exists(p["check_file"]):
            return self.send_json(409, {"error": "%s is not installed" % p["name"]})
        units = [service] + ([p["service_alt"]] if p.get("service_alt") else [])
        err = ""
        for unit in units:
            code, _, err = run_cmd(["systemctl", action, unit], ignore_errors=True)
            if code == 0:
                return self.send_json(200, {"success": True})
        self.send_json(500, {"success": False, "error": err or "systemctl failed"})

    def handle_protocol_install(self, service, action):
        p = proto_find(service)
        if not p or service in ("sshd", "ssh") or action not in ("install", "uninstall"):
            return self.send_json(404, {"error": "Unknown service or action"})
        cmd = proto_installer(service, action)
        if not cmd:
            return self.send_json(409, {"error": "This server has no installer for %s yet. "
                                                 "Add one in %s or update the menu script." % (p["name"], PROTO_INSTALLERS_FILE)})
        try:
            jid = job_start("protocol", "%s %s" % (action.title(), p["name"]), lambda log: _run_installer(cmd, log))
        except ValueError as e:
            return self.send_json(409, {"error": str(e)})
        self.send_json(200, {"success": True, "job": jid})

    # --- SSH banner / 101 message / per-reseller banners / HTTPS domain (admin only) ---
    def handle_x_get(self, api_path, qs):
        try:
            if api_path == "/api/x/ssh-banner":
                return self.send_json(200, ssh_banner_state())
            if api_path == "/api/x/ws-response":
                return self.send_json(200, ws_resp_state())
            if api_path == "/api/x/reseller-banner":
                if qs.get("name"):
                    return self.send_json(200, reseller_banner_get(qs["name"][0]))
                return self.send_json(200, {"resellers": reseller_ssh_names(), "mode": ssh_banner_state()["mode"]})
            if api_path == "/api/x/https":
                return self.send_json(200, https_state(self))
            if api_path == "/api/x/apikey":
                return self.send_json(200, {"set": bool(get_panel_creds().get("PANEL_API_KEY_HASH"))})
        except ValueError as e:
            return self.send_json(400, {"error": str(e)})
        except Exception as e:
            print(f"Error handling GET {api_path}: {e}", file=sys.stderr)
            return self.send_json(500, {"error": str(e)})
        self.send_json(404, {"error": "Not Found"})

    def handle_x_post(self, path, body):
        try:
            if path == "/api/x/ssh-banner":
                act = body.get("action")
                if act == "static":
                    ssh_banner_set_static(body.get("text"))
                elif act == "dynamic":
                    ssh_banner_set_dynamic()
                elif act == "off":
                    ssh_banner_set_off()
                else:
                    return self.send_json(400, {"error": "Unknown action"})
                return self.send_json(200, dict(ssh_banner_state(), success=True))
            if path == "/api/x/ws-response":
                return self.send_json(200, dict(ws_resp_save(body), success=True))
            if path == "/api/x/reseller-banner":
                reseller_banner_set(body.get("name"), body.get("kind"), body.get("text", ""), body.get("center", True))
                return self.send_json(200, dict(reseller_banner_get(body.get("name")), success=True))
            if path == "/api/x/apikey":
                act = body.get("action")
                if act == "generate":
                    key = "vtk_" + secrets.token_urlsafe(32)
                    save_panel_conf({"PANEL_API_KEY_HASH": hashlib.sha256(key.encode()).hexdigest()})
                    return self.send_json(200, {"success": True, "key": key})
                if act == "revoke":
                    save_panel_conf({"PANEL_API_KEY_HASH": ""})
                    return self.send_json(200, {"success": True})
                return self.send_json(400, {"error": "Unknown action"})
            if path == "/api/x/https":
                act = body.get("action")
                creds = get_panel_creds()
                if act == "disable":
                    save_panel_conf({"PANEL_HTTPS": "0"})
                    schedule_panel_restart()
                    return self.send_json(200, {"success": True, "restart": True})
                if act in ("enable", "issue"):
                    domain = clean_panel_domain(body.get("domain") or creds.get("PANEL_DOMAIN", ""))
                    if not domain:
                        raise ValueError("Type your domain first (for example vpn.example.com)")
                    if act == "enable":
                        cert = find_cert_for_domain(domain)
                        if not cert or cert.get("self_signed"):   # a self-signed certificate is never trusted by Chrome -> get a real one
                            return self.send_json(200, {"success": False, "need_cert": True, "domain": domain, "self_signed": bool(cert)})
                        https_enable(domain, cert)
                        return self.send_json(200, {"success": True, "restart": True, "domain": domain,
                                                    "url": "https://%s:%s/%s" % (domain, PORT, creds.get("PANEL_SECRET", ""))})
                    email = str(body.get("email") or "").strip()
                    if email and not re.match(r'^[^\s@\'"`;|&$<>\\]+@[^\s@\'"`;|&$<>\\]+\.[A-Za-z]{2,}$', email):
                        raise ValueError("That e-mail address does not look right")
                    jid = job_start("https", "Certificate for %s" % domain, lambda log: https_issue_job(domain, email, log))
                    return self.send_json(200, {"success": True, "job": jid, "domain": domain})
                return self.send_json(400, {"error": "Unknown action"})
        except ValueError as e:
            return self.send_json(400, {"error": str(e)})
        except Exception as e:
            print(f"Error handling POST {path}: {e}", file=sys.stderr)
            return self.send_json(500, {"error": str(e)})
        self.send_json(404, {"error": "Not Found"})

    def handle_pwa(self, name, base):
        creds = get_panel_creds()
        pname = (creds.get("PANEL_NAME") or "visibleTech Panel").strip() or "visibleTech Panel"
        headers = {"Cache-Control": "no-cache"}
        if name == "manifest.webmanifest":
            ctype = "application/manifest+json"
            data = json.dumps({
                "id": base, "name": pname, "short_name": pname[:12], "description": "Server control panel",
                "start_url": base, "scope": base, "display": "standalone",
                "background_color": "#0a0e22", "theme_color": "#0a0e22",
                "icons": [
                    {"src": base + "icon-192.png", "sizes": "192x192", "type": "image/png", "purpose": "any"},
                    {"src": base + "icon-512.png", "sizes": "512x512", "type": "image/png", "purpose": "any"},
                    {"src": base + "icon-512.png", "sizes": "512x512", "type": "image/png", "purpose": "maskable"}]
            }).encode()
        elif name == "sw.js":
            ctype = "application/javascript; charset=utf-8"
            data = PWA_SW_JS.encode()
            headers["Service-Worker-Allowed"] = base
        else:
            import base64
            ctype = "image/png"
            data = base64.b64decode(PWA_ICON_192_B64 if "192" in name else PWA_ICON_512_B64)
            headers["Cache-Control"] = "public, max-age=86400"
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        for k, v in headers.items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)


def _cert_reload_loop(ctx, cert, key):
    """Let's Encrypt renews every ~60 days: pick the new certificate up without restarting the panel."""
    def stamp():
        try:
            return (os.stat(cert).st_mtime, os.stat(key).st_mtime)
        except OSError:
            return None
    last = stamp()
    while True:
        time.sleep(3600)
        cur = stamp()
        if cur and cur != last:
            try:
                ctx.load_cert_chain(cert, key)
                last = cur
                print("Panel certificate reloaded.", flush=True)
            except Exception as e:
                print(f"Panel certificate reload failed: {e}", file=sys.stderr, flush=True)


def main():
    global PANEL_SCHEME
    os.makedirs(os.path.dirname(DB_FILE), exist_ok=True)
    seed_default_creds()
    server_address = ('0.0.0.0', PORT)
    httpd = ThreadingHTTPServer(server_address, PanelAPIHandler)
    scheme = "http"
    conf = get_panel_creds()
    if os.environ.get("PANEL_HTTPS") == "1" or conf.get("PANEL_HTTPS") == "1":   # set in the panel: Settings > HTTPS
        cert = os.environ.get("PANEL_CERT") or conf.get("PANEL_CERT") or DB_DIR + "/ssl/visibleTech.crt"
        key = os.environ.get("PANEL_KEY") or conf.get("PANEL_KEY") or DB_DIR + "/ssl/visibleTech.key"
        try:
            import ssl
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.minimum_version = ssl.TLSVersion.TLSv1_2
            ctx.load_cert_chain(cert, key)
            httpd.socket = ctx.wrap_socket(httpd.socket, server_side=True, do_handshake_on_connect=False)
            scheme = "https"
            threading.Thread(target=_cert_reload_loop, args=(ctx, cert, key), daemon=True).start()
        except Exception as e:
            print(f"HTTPS requested but not enabled ({e}); serving plain HTTP instead.", file=sys.stderr, flush=True)
    PANEL_SCHEME = scheme
    print(f"Starting {scheme} server on port {PORT} (data dir {DB_DIR}, html {PANEL_HTML}, html exists: {os.path.exists(PANEL_HTML)}, conf exists: {os.path.exists(PANEL_CONF)})", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
    httpd.server_close()
    print("Server stopped.")

if __name__ == '__main__':
    main()
