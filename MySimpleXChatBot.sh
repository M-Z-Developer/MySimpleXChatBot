#!/usr/bin/env bash
set -uo pipefail

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
APP_HOME="${SIMPLEX_BOT_HOME:-${HOME}/.simplex_bot}"
DB_DIR="${APP_HOME}/db"
FILES_DIR="${APP_HOME}/files"
TMP_DIR="${APP_HOME}/tmp"
CONFIG_FILE="${APP_HOME}/config.json"
STATE_FILE="${APP_HOME}/state.json"
PORT="${SIMPLEX_BOT_PORT:-5225}"
DEFAULT_BOT_NAME="${SIMPLEX_BOT_NAME:-SimpleX Bot}"
GITHUB_RAW_URL="${SIMPLEX_BOT_UPDATE_URL:-https://raw.githubusercontent.com/M-Z-Developer/MySimpleXChatBot/main/MySimpleXChatBot.sh}"

export PATH="${HOME}/.local/bin:${PATH}"

info() { printf '\033[1;36m[*]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[+]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
err()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; }
die()  { err "$@"; exit 1; }

is_termux() { [[ -n "${TERMUX_VERSION:-}" || -d "/data/data/com.termux/files/usr" ]]; }
has() { command -v "$1" >/dev/null 2>&1; }

detect_arch() {
  case "$(uname -m)" in
    aarch64|arm64) ARCH_TAG="aarch64" ;;
    x86_64|amd64)  ARCH_TAG="x86_64" ;;
    armv7l|armv7)  ARCH_TAG="armv7" ;;
    *) die "معمارية غير مدعومة: $(uname -m)" ;;
  esac
}

detect_os() {
  case "$(uname -s)" in
    Linux)  if is_termux; then OS_KIND="termux"; else OS_KIND="linux"; fi ;;
    Darwin) OS_KIND="macos" ;;
    *) die "نظام تشغيل غير مدعوم: $(uname -s)" ;;
  esac
}

get_glibc_version() {
  local v=""
  if has getconf; then v=$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}'); fi
  if [[ -z "$v" ]] && has ldd; then v=$(ldd --version 2>/dev/null | head -1 | grep -oE '[0-9]+\.[0-9]+' | head -1); fi
  echo "${v:-0.0}"
}

glibc_at_least() {
  local need_major=$1 need_minor=$2 have
  have=$(get_glibc_version)
  local hmaj=${have%%.*} hmin=${have#*.}
  hmin=${hmin%%.*}
  (( hmaj > need_major )) || { (( hmaj == need_major )) && (( hmin >= need_minor )); }
}

install_pkg() {
  local pkgs=("$@") sudo_cmd=""
  [[ "${EUID:-$(id -u)}" -ne 0 ]] && has sudo && sudo_cmd="sudo"
  if has apt-get; then $sudo_cmd apt-get update -y && $sudo_cmd apt-get install -y "${pkgs[@]}" ca-certificates
  elif has dnf; then $sudo_cmd dnf install -y "${pkgs[@]}" ca-certificates
  elif has pacman; then $sudo_cmd pacman -Sy --noconfirm "${pkgs[@]}"
  elif has apk; then $sudo_cmd apk add --no-cache "${pkgs[@]}" ca-certificates
  elif has zypper; then $sudo_cmd zypper install -y "${pkgs[@]}"
  else die "يرجى تثبيت الحزم التالية يدوياً: ${pkgs[*]}"
  fi
}

install_deps() {
  case "$OS_KIND" in
    termux)
      local need=()
      has curl || need+=(curl)
      has python3 || need+=(python)
      [[ ${#need[@]} -gt 0 ]] && { info "تثبيت: ${need[*]}"; pkg install -y "${need[@]}" || die "فشل تثبيت ${need[*]}"; }
      if ! pkg list-installed 2>/dev/null | grep -q "^glibc-repo/"; then
        pkg install -y glibc-repo && pkg update -y >/dev/null 2>&1 || die "فشل تثبيت glibc-repo"
      fi
      if ! pkg list-installed 2>/dev/null | grep -q "^glibc-runner/"; then
        pkg install -y glibc-runner || die "فشل تثبيت glibc-runner"
      fi
      local glibs=(openssl-glibc zlib-glibc ca-certificates-glibc libgmp-glibc gmp-glibc ncurses-glibc numactl-glibc libnuma-glibc) inst=()
      for p in "${glibs[@]}"; do
        if apt-cache show "$p" >/dev/null 2>&1 && ! pkg list-installed 2>/dev/null | grep -q "^${p}/"; then
          inst+=("$p")
        fi
      done
      [[ ${#inst[@]} -gt 0 ]] && pkg install -y "${inst[@]}" >/dev/null 2>&1 || true
      mkdir -p "${PREFIX}/etc" "${PREFIX}/glibc/etc"
      [[ -s "${PREFIX}/etc/resolv.conf" ]] || printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > "${PREFIX}/etc/resolv.conf"
      [[ -s "${PREFIX}/glibc/etc/resolv.conf" ]] || cp "${PREFIX}/etc/resolv.conf" "${PREFIX}/glibc/etc/resolv.conf"
      ;;
    linux)
      local missing=()
      has curl || missing+=(curl)
      has python3 || missing+=(python3)
      [[ ${#missing[@]} -gt 0 ]] && { info "تثبيت التبعيات: ${missing[*]}"; install_pkg "${missing[@]}"; }
      ;;
    macos)
      for c in curl python3; do
        if ! has "$c"; then
          has brew && brew install "$c" || die "ثبّت Homebrew ثم نفّذ: brew install $c"
        fi
      done
      ;;
  esac
}

download_simplex() {
  if has simplex-chat && simplex-chat -v >/dev/null 2>&1; then
    ok "simplex-chat جاهز: $(simplex-chat -v 2>/dev/null | head -1)"
    return 0
  fi

  local target="${HOME}/.local/bin/simplex-chat"
  mkdir -p "$(dirname "$target")"

  case "$OS_KIND" in
    macos)
      info "تنزيل simplex-chat لـ macOS (${ARCH_TAG})..."
      curl -fL "https://github.com/simplex-chat/simplex-chat/releases/latest/download/simplex-chat-macos-${ARCH_TAG}" -o "${target}.elf" || die "فشل التنزيل"
      chmod 755 "${target}.elf" && mv "${target}.elf" "$target"
      ;;
    termux)
      info "تنزيل simplex-chat لـ Termux (${ARCH_TAG})..."
      curl -fL "https://github.com/simplex-chat/simplex-chat/releases/latest/download/simplex-chat-ubuntu-22_04-${ARCH_TAG}" -o "${target}.elf" || die "فشل التنزيل"
      chmod 755 "${target}.elf"
      local ld_so
      ld_so=$(find "${PREFIX}/glibc/lib" -maxdepth 1 -name 'ld-linux-*.so.*' 2>/dev/null | head -1)
      [[ -z "$ld_so" ]] && die "لم يُعثر على ld-linux في ${PREFIX}/glibc/lib"
      cat > "$target" <<EOF
#!/data/data/com.termux/files/usr/bin/bash
unset LD_PRELOAD
exec "${ld_so}" --library-path "${PREFIX}/glibc/lib" "${target}.elf" "\$@"
EOF
      chmod 755 "$target"
      ;;
    linux)
      if glibc_at_least 2 35; then
        info "تنزيل simplex-chat لـ Linux (${ARCH_TAG})..."
        if curl -fL "https://github.com/simplex-chat/simplex-chat/releases/latest/download/simplex-chat-ubuntu-22_04-${ARCH_TAG}" -o "${target}.elf" 2>/dev/null; then
          chmod 755 "${target}.elf"
          if "${target}.elf" -v >/dev/null 2>&1; then
            mv "${target}.elf" "$target"
            ok "تم التثبيت."
            return 0
          fi
          rm -f "${target}.elf"
        fi
      fi
      info "تنزيل الإصدار المتوافق v5.4.3 (${ARCH_TAG})..."
      local old_arch="$ARCH_TAG"
      [[ "$ARCH_TAG" == "x86_64" ]] && old_arch="x86-64"
      if curl -fL "https://github.com/simplex-chat/simplex-chat/releases/download/v5.4.3/simplex-chat-ubuntu-20_04-${old_arch}" -o "${target}.elf" 2>/dev/null; then
        chmod 755 "${target}.elf"
        if "${target}.elf" -v >/dev/null 2>&1; then
          mv "${target}.elf" "$target"
          ok "تم التثبيت (v5.4.3)."
          return 0
        fi
        rm -f "${target}.elf"
      fi
      die "لا يوجد ثنائي جاهز متوافق مع هذا النظام."
      ;;
  esac
  ok "تم تثبيت simplex-chat."
}

wait_port() {
  local dl=$((SECONDS + 30))
  while (( SECONDS < dl )); do
    if (echo > "/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; then return 0; fi
    sleep 0.3
  done
  return 1
}

stop_existing() {
  local pid_file pid_val
  for pid_file in "${APP_HOME}/bot.pid" "${APP_HOME}/daemon.pid"; do
    if [[ -f "$pid_file" ]]; then
      pid_val=$(cat "$pid_file" 2>/dev/null || true)
      if [[ -n "$pid_val" ]] && kill -0 "$pid_val" 2>/dev/null; then
        kill -TERM "$pid_val" 2>/dev/null || true
        sleep 0.4
        kill -9 "$pid_val" 2>/dev/null || true
      fi
      rm -f "$pid_file"
    fi
  done
  if [[ -d /proc ]]; then
    local pid_num cmdline
    for pid in /proc/[0-9]*; do
      [[ -d "$pid" ]] || continue
      pid_num=${pid#/proc/}
      cmdline=$(tr '\0' ' ' < "$pid/cmdline" 2>/dev/null) || continue
      case "$cmdline" in
        *simplex-chat*"-p $PORT"*) kill "$pid_num" 2>/dev/null || true ;;
        *bot.py*"$PORT"*) kill "$pid_num" 2>/dev/null || true ;;
      esac
    done
  fi
  sleep 0.4
}

extract_one_time_link() {
python3 - "$PORT" "$CONFIG_FILE" "$STATE_FILE" "$DEFAULT_BOT_NAME" <<'BOOT_PY'
import base64, json, os, socket, struct, sys, time

PORT, CONFIG_FILE, STATE_FILE, DEFAULT_BOT_NAME = int(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]

def load_json(p):
    if os.path.isfile(p):
        try:
            with open(p, "r", encoding="utf-8") as f: return json.load(f)
        except Exception: pass
    return {}

class WS:
    def __init__(self, host, port, timeout=10):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall((
            f"GET / HTTP/1.1\r\nHost: {host}:{port}\r\nUpgrade: websocket\r\n"
            f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
        ).encode())
        buf = b""
        while b"\r\n\r\n" not in buf:
            c = self.sock.recv(4096)
            if not c: raise RuntimeError("closed")
            buf += c
        self.extra = buf[buf.index(b"\r\n\r\n")+4:]
    def _read(self, n):
        chunks = []
        if self.extra:
            t = self.extra[:n]; chunks.append(t); self.extra = self.extra[len(t):]; n -= len(t)
        while n > 0:
            c = self.sock.recv(n)
            if not c: raise EOFError()
            chunks.append(c); n -= len(c)
        return b"".join(chunks)
    def send(self, obj):
        p = json.dumps(obj, ensure_ascii=False).encode()
        m = os.urandom(4); h = bytearray([0x81]); ln = len(p)
        if ln < 126: h.append(0x80 | ln)
        elif ln < 65536: h.append(0x80 | 126); h.extend(struct.pack("!H", ln))
        else: h.append(0x80 | 127); h.extend(struct.pack("!Q", ln))
        h.extend(m)
        self.sock.sendall(bytes(h) + bytes(b ^ m[i%4] for i,b in enumerate(p)))
    def recv(self, timeout=10):
        self.sock.settimeout(timeout); chunks = []
        while True:
            b1, b2 = self._read(2)
            fin, op, ln = b1 & 0x80, b1 & 0x0F, b2 & 0x7F
            if ln == 126: ln = struct.unpack("!H", self._read(2))[0]
            elif ln == 127: ln = struct.unpack("!Q", self._read(8))[0]
            m = self._read(4) if (b2 & 0x80) else None
            p = self._read(ln)
            if m: p = bytes(b ^ m[i%4] for i,b in enumerate(p))
            if op == 0x8: raise EOFError()
            if op in (0x9, 0xA): continue
            chunks.append(p)
            if fin: return json.loads(b"".join(chunks).decode())

def find_link(obj):
    link = ""
    def walk(x):
        nonlocal link
        if isinstance(x, dict):
            for k in ("connFullLink", "connLink", "invitationLink", "connReqContact"):
                v = x.get(k)
                if isinstance(v, str) and v.strip(): link = link or v.strip()
            for v in x.values(): walk(v)
        elif isinstance(x, list):
            for v in x: walk(v)
        elif isinstance(x, str):
            s = x.strip()
            if s.startswith("simplex:") or "simplex.chat/contact#" in s or "simplex.chat/invitation#" in s:
                link = link or s
    walk(obj)
    return link

ws = None
for _ in range(30):
    try: ws = WS("127.0.0.1", PORT); break
    except Exception: time.sleep(0.4)
if not ws: sys.exit(3)

corr = [0]
def cmd(c, t=20):
    corr[0] += 1; cid = str(corr[0])
    ws.send({"corrId": cid, "cmd": c})
    dl = time.time() + t
    while time.time() < dl:
        try: r = ws.recv(timeout=2)
        except socket.timeout: continue
        if r.get("corrId") == cid: return r.get("resp", {})
    return {"type": "timeout"}

u = cmd("/user")
if u.get("type") != "activeUser": sys.exit(1)
uid = u["user"]["userId"]

cfg = load_json(CONFIG_FILE)
st = load_json(STATE_FILE)
prof = dict(u["user"].get("profile") or {})
changed = False
bot_name = cfg.get("bot_name") or DEFAULT_BOT_NAME
if prof.get("displayName") != bot_name: prof["displayName"] = bot_name; changed = True
if cfg.get("bot_bio") and prof.get("fullName") != cfg.get("bot_bio"): prof["fullName"] = cfg["bot_bio"]; changed = True
if cfg.get("bot_avatar") and prof.get("image") != cfg.get("bot_avatar"): prof["image"] = cfg["bot_avatar"]; changed = True
if changed: cmd(f"/_profile {uid} {json.dumps(prof, ensure_ascii=False)}")

if st.get("owner_contact_id") is not None:
    cmd(f"/_delete_address {uid}")
    print("LOCKED:1")
    sys.exit(0)

cmd(f"/_address_settings {uid} {json.dumps({'businessAddress': False, 'autoAccept': {'acceptIncognito': False}})}")
cmd(f"/_delete_address {uid}")

for c_str in (f"/_connect {uid}", f"/_address {uid}"):
    link = find_link(cmd(c_str))
    if link:
        print(f"ONETIME:{link}")
        sys.exit(0)

sys.exit(2)
BOOT_PY
}

write_bot_code() {
  cat > "${APP_HOME}/bot.py" <<'BOT_PY'
import base64
import collections
import json
import os
import queue
import shlex
import shutil
import signal
import socket
import struct
import subprocess
import sys
import threading
import time

PORT = int(sys.argv[1])
FILES_DIR = sys.argv[2]
APP_HOME = sys.argv[3]
SCRIPT_PATH = sys.argv[4]
DEFAULT_BOT_NAME = sys.argv[5]
GITHUB_RAW_URL = sys.argv[6]

CONFIG_FILE = os.path.join(APP_HOME, "config.json")
STATE_FILE = os.path.join(APP_HOME, "state.json")
PENDING_RESTART_FILE = os.path.join(APP_HOME, "pending_restart.json")
AVATAR_MAX_BYTES = 220 * 1024
IMAGE_EXTS = {".jpg", ".jpeg", ".png", ".webp", ".gif", ".bmp"}

config_lock = threading.Lock()
state_file_lock = threading.Lock()
ws_lock = threading.Lock()
ws_ref = [None]
corr_lock = threading.Lock()
corr_counter = [0]
pending_corrs = {}
state_lock = threading.Lock()
seen_items = collections.deque(maxlen=1000)
seen_set = set()
pending_files = {}
receive_requested = set()
welcomed_contacts = set()
interactive_state = {}
update_mode = {"needs_mentions": None}
uid_holder = {"uid": None}

def log(m):
    print(f"[BOT {time.strftime('%H:%M:%S')}] {m}", flush=True)

def atomic_write_json(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
    os.replace(tmp, path)

def load_config():
    with config_lock:
        cfg = {"bot_name": DEFAULT_BOT_NAME, "bot_bio": "", "bot_avatar": ""}
        if os.path.isfile(CONFIG_FILE):
            try:
                with open(CONFIG_FILE, "r", encoding="utf-8") as f:
                    d = json.load(f)
                if isinstance(d, dict): cfg.update(d)
            except Exception: pass
        return cfg

def save_config(cfg):
    with config_lock:
        atomic_write_json(CONFIG_FILE, cfg)

def load_state():
    with state_file_lock:
        if os.path.isfile(STATE_FILE):
            try:
                with open(STATE_FILE, "r", encoding="utf-8") as f:
                    return json.load(f)
            except Exception: pass
        return {"owner_contact_id": None, "address_deleted": False}

def save_state(st):
    with state_file_lock:
        atomic_write_json(STATE_FILE, st)

class WS:
    def __init__(self, host, port, timeout=15):
        self.sock = socket.create_connection((host, port), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode()
        self.sock.sendall((
            f"GET / HTTP/1.1\r\nHost: {host}:{port}\r\nUpgrade: websocket\r\n"
            f"Connection: Upgrade\r\nSec-WebSocket-Key: {key}\r\nSec-WebSocket-Version: 13\r\n\r\n"
        ).encode())
        buf = b""
        while b"\r\n\r\n" not in buf:
            c = self.sock.recv(4096)
            if not c: raise RuntimeError("closed")
            buf += c
        self.extra = buf[buf.index(b"\r\n\r\n") + 4:]
        self.send_lock = threading.Lock()

    def _read(self, n):
        chunks = []
        if self.extra:
            t = self.extra[:n]; chunks.append(t); self.extra = self.extra[len(t):]; n -= len(t)
        while n > 0:
            c = self.sock.recv(n)
            if not c: raise EOFError()
            chunks.append(c); n -= len(c)
        return b"".join(chunks)

    def send(self, obj):
        p = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        m = os.urandom(4); h = bytearray([0x81]); ln = len(p)
        if ln < 126: h.append(0x80 | ln)
        elif ln < 65536: h.append(0x80 | 126); h.extend(struct.pack("!H", ln))
        else: h.append(0x80 | 127); h.extend(struct.pack("!Q", ln))
        h.extend(m)
        frame = bytes(h) + bytes(b ^ m[i % 4] for i, b in enumerate(p))
        with self.send_lock:
            self.sock.sendall(frame)

    def recv(self, timeout=60):
        self.sock.settimeout(timeout); chunks = []
        while True:
            b1, b2 = self._read(2)
            fin, op, ln = b1 & 0x80, b1 & 0x0F, b2 & 0x7F
            if ln == 126: ln = struct.unpack("!H", self._read(2))[0]
            elif ln == 127: ln = struct.unpack("!Q", self._read(8))[0]
            m = self._read(4) if (b2 & 0x80) else None
            p = self._read(ln)
            if m: p = bytes(b ^ m[i % 4] for i, b in enumerate(p))
            if op == 0x8: raise EOFError()
            if op in (0x9, 0xA): continue
            chunks.append(p)
            if fin: return json.loads(b"".join(chunks).decode("utf-8"))

    def close(self):
        try: self.sock.close()
        except Exception: pass

def connect_ws():
    for _ in range(60):
        try: return WS("127.0.0.1", PORT)
        except Exception: time.sleep(1.5)
    return None

def send_cmd(c, timeout=20):
    with corr_lock:
        corr_counter[0] += 1
        cid = str(corr_counter[0])
        q = queue.Queue(maxsize=1)
        pending_corrs[cid] = q
    try:
        with ws_lock: ws = ws_ref[0]
        if not ws: return {"type": "disconnected"}
        ws.send({"corrId": cid, "cmd": c})
        try: return q.get(timeout=timeout)
        except queue.Empty: return {"type": "timeout"}
    finally:
        with corr_lock: pending_corrs.pop(cid, None)

def send_cmd_bg(c):
    threading.Thread(target=send_cmd, args=(c, 15), daemon=True).start()

def chat_prefix(target):
    kind, tid = target
    return f"@{tid}" if kind == "direct" else f"#{tid}"

def send_text_msg(target, text):
    if not target or not text: return None
    p = json.dumps([{"msgContent": {"type": "text", "text": text}}], ensure_ascii=False)
    res = send_cmd(f"/_send {chat_prefix(target)} json {p}", timeout=20)
    if res.get("type") == "chatCmdError": return None
    items = res.get("chatItems") or []
    if items:
        ci = items[0].get("chatItem") or items[0]
        return (ci.get("meta") or {}).get("itemId")
    return None

def update_text_msg(target, item_id, text):
    if not target or item_id is None: return False
    prefix = chat_prefix(target)
    def _try(with_mentions):
        upd = {"msgContent": {"type": "text", "text": text}}
        if with_mentions: upd["mentions"] = {}
        return send_cmd(f"/_update item {prefix} {item_id} json {json.dumps(upd, ensure_ascii=False)}", timeout=15)
    pref = update_mode["needs_mentions"]
    if pref is None:
        res = _try(False)
        if res.get("type") == "chatCmdError":
            res2 = _try(True)
            if res2.get("type") != "chatCmdError":
                update_mode["needs_mentions"] = True
                return True
            return False
        update_mode["needs_mentions"] = False
        return True
    return _try(pref).get("type") != "chatCmdError"

def update_simplex_profile(display_name=None, bio=None, avatar_data_url=None):
    uid = uid_holder.get("uid")
    if uid is None:
        u = send_cmd("/user")
        if u.get("type") == "activeUser":
            uid = u["user"]["userId"]
            uid_holder["uid"] = uid
        else:
            return False, "تعذر قراءة المستخدم النشط"
    u = send_cmd("/user")
    prof = dict((u.get("user") or {}).get("profile") or {})
    if display_name is not None: prof["displayName"] = display_name
    if bio is not None: prof["fullName"] = bio
    if avatar_data_url is not None: prof["image"] = avatar_data_url
    res = send_cmd(f"/_profile {uid} {json.dumps(prof, ensure_ascii=False)}", timeout=20)
    return (res.get("type") != "chatCmdError"), str(res)

def delete_simplex_address_now():
    uid = uid_holder.get("uid")
    if uid is not None:
        send_cmd(f"/_delete_address {uid}", timeout=10)
        st = load_state()
        st["address_deleted"] = True
        save_state(st)
        log("🔒 تم حذف رابط الدعوة بعد الاتصال الأول.")

def help_text(cfg):
    bname = cfg.get("bot_name") or DEFAULT_BOT_NAME
    return (
        f"👋 *مرحباً بك في {bname}*\n\n"
        "*الأوامر المتاحة:*\n"
        "• `/rename الاسم الجديد` — تغيير اسم الدردشة\n"
        "• `/rephoto` — تغيير صورة الدردشة (أرسل الصورة مع الأمر أو بعده)\n"
        "• `/rebio الوصف الجديد` — تغيير وصف الدردشة\n"
        "• `/update` — تحديث الأداة من GitHub وإعادة تشغيلها\n"
        "• `/help` — عرض هذه التعليمات"
    )

def guess_mime(raw_bytes, filename=""):
    if raw_bytes.startswith(b"\x89PNG\r\n\x1a\n"): return "image/png"
    if raw_bytes.startswith(b"\xff\xd8\xff"): return "image/jpeg"
    if raw_bytes.startswith((b"GIF87a", b"GIF89a")): return "image/gif"
    if raw_bytes[:4] == b"RIFF" and raw_bytes[8:12] == b"WEBP": return "image/webp"
    ext = os.path.splitext(filename.lower())[1]
    return {".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".webp": "image/webp", ".gif": "image/gif"}.get(ext, "image/jpeg")

def prepare_avatar_url(raw_bytes=None, filename="", data_url=None):
    if data_url and raw_bytes is None:
        if data_url.startswith("data:") and ";base64," in data_url:
            raw_bytes = base64.b64decode(data_url.split(";base64,", 1)[1])
            if len(raw_bytes) <= AVATAR_MAX_BYTES:
                return data_url
        else:
            return data_url
    if len(raw_bytes) > AVATAR_MAX_BYTES:
        raise RuntimeError(f"حجم الصورة ({len(raw_bytes)//1024} KB) يتجاوز الحد المسموح ({AVATAR_MAX_BYTES//1024} KB). أرسل صورة أصغر.")
    mime = guess_mime(raw_bytes, filename)
    return f"data:{mime};base64,{base64.b64encode(raw_bytes).decode('ascii')}"

def schedule_restart():
    restart_log = os.path.join(APP_HOME, "restart.log")
    with open(restart_log, "ab") as lf:
        subprocess.Popen(
            ["bash", "-lc", f"sleep 1.5; bash {shlex.quote(SCRIPT_PATH)} restart"],
            stdin=subprocess.DEVNULL, stdout=lf, stderr=subprocess.STDOUT,
            cwd=APP_HOME, start_new_session=True, close_fds=True,
        )

def apply_avatar_update(target, image_bytes=None, filename="", inline_data_url=None):
    try:
        avatar_url = prepare_avatar_url(raw_bytes=image_bytes, filename=filename, data_url=inline_data_url)
        ok_p, err_p = update_simplex_profile(avatar_data_url=avatar_url)
        if not ok_p: raise RuntimeError(err_p)
        cfg = load_config(); cfg["bot_avatar"] = avatar_url; save_config(cfg)
        send_text_msg(target, "✅ تم تغيير صورة الدردشة بنجاح.")
    except Exception as e:
        send_text_msg(target, f"⚠️ تعذر تغيير الصورة: {e}")

def handle_command(target, text, image_bytes=None, filename="", inline_data_url=None):
    st_i = interactive_state.get(target)
    if st_i:
        if text.strip().lower() in ("/cancel", "إلغاء", "الغاء"):
            interactive_state.pop(target, None)
            send_text_msg(target, "👌 تم الإلغاء.")
            return True
        if st_i == "awaiting_avatar":
            if image_bytes is None and inline_data_url is None:
                send_text_msg(target, "🖼️ أرسل الآن صورة لتعيينها صورةً للدردشة (أو `/cancel` للإلغاء).")
                return True
            interactive_state.pop(target, None)
            apply_avatar_update(target, image_bytes, filename, inline_data_url)
            return True
        if st_i == "awaiting_bio":
            new_bio = text.strip()
            if not new_bio:
                send_text_msg(target, "📝 أرسل الوصف الجديد للدردشة (أو `/cancel` للإلغاء).")
                return True
            interactive_state.pop(target, None)
            ok_p, err_p = update_simplex_profile(bio=new_bio)
            if ok_p:
                cfg = load_config(); cfg["bot_bio"] = new_bio; save_config(cfg)
                send_text_msg(target, f"✅ تم تحديث وصف الدردشة إلى:\n{new_bio}")
            else:
                send_text_msg(target, f"⚠️ تعذر تحديث الوصف: {err_p}")
            return True

    if not text.startswith("/"):
        return False

    parts = text.strip().split(None, 1)
    cmd = parts[0].lower()
    rest = parts[1].strip() if len(parts) > 1 else ""
    cfg = load_config()

    if cmd in ("/start", "/help"):
        send_text_msg(target, help_text(cfg))
        return True

    if cmd == "/rename":
        if not rest:
            send_text_msg(target, "✏️ الاستخدام: `/rename الاسم الجديد`")
            return True
        new_name, new_bio = [x.strip() for x in rest.split("|", 1)] if "|" in rest else (rest.strip(), None)
        ok_p, err_p = update_simplex_profile(display_name=new_name, bio=new_bio)
        if ok_p:
            cfg["bot_name"] = new_name
            if new_bio is not None: cfg["bot_bio"] = new_bio
            save_config(cfg)
            send_text_msg(target, f"✅ تم تغيير اسم الدردشة إلى: *{new_name}*")
        else:
            send_text_msg(target, f"⚠️ تعذر تغيير الاسم: {err_p}")
        return True

    if cmd in ("/rebio", "/bio", "/desc"):
        if not rest:
            interactive_state[target] = "awaiting_bio"
            send_text_msg(target, "📝 أرسل الآن الوصف الجديد للدردشة (أو `/cancel` للإلغاء):")
            return True
        ok_p, err_p = update_simplex_profile(bio=rest)
        if ok_p:
            cfg["bot_bio"] = rest; save_config(cfg)
            send_text_msg(target, f"✅ تم تحديث وصف الدردشة إلى:\n{rest}")
        else:
            send_text_msg(target, f"⚠️ تعذر تحديث الوصف: {err_p}")
        return True

    if cmd in ("/rephoto", "/avatar"):
        if image_bytes is not None or inline_data_url is not None:
            apply_avatar_update(target, image_bytes, filename, inline_data_url)
        else:
            interactive_state[target] = "awaiting_avatar"
            send_text_msg(target, "🖼️ أرسل الآن الصورة الجديدة للدردشة (أو `/cancel` للإلغاء):")
        return True

    if cmd == "/update":
        msg_id = send_text_msg(target, "⏳ جارٍ التحديث من GitHub...")
        tmp_dl = SCRIPT_PATH + ".update.tmp"
        try:
            dl_cmd = ["curl", "-fsSL", "-o", tmp_dl, GITHUB_RAW_URL] if shutil.which("curl") else ["wget", "-qO", tmp_dl, GITHUB_RAW_URL]
            p_dl = subprocess.run(dl_cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)
            if p_dl.returncode != 0 or not os.path.isfile(tmp_dl) or os.path.getsize(tmp_dl) < 500:
                raise RuntimeError("فشل تنزيل التحديث من GitHub")
            p_chk = subprocess.run(["bash", "-n", tmp_dl], stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15)
            if p_chk.returncode != 0:
                raise RuntimeError("الملف المنزّل غير صالح برمجياً")
            os.chmod(tmp_dl, 0o755)
            os.replace(tmp_dl, SCRIPT_PATH)
            if msg_id is not None:
                update_text_msg(target, msg_id, "🔄 تم التحديث، جارٍ إعادة التشغيل...")
            atomic_write_json(PENDING_RESTART_FILE, {"target": [target[0], target[1]], "msg_id": msg_id, "ts": time.time()})
            schedule_restart()
        except Exception as e:
            if os.path.exists(tmp_dl):
                try: os.unlink(tmp_dl)
                except Exception: pass
            err_txt = f"❌ فشل التحديث: {e}"
            if not (msg_id is not None and update_text_msg(target, msg_id, err_txt)):
                send_text_msg(target, err_txt)
        return True

    return False

def mark_seen(item_id):
    if item_id is None: return True
    with state_lock:
        if item_id in seen_set: return False
        if len(seen_items) == seen_items.maxlen:
            seen_set.discard(seen_items.popleft())
        seen_items.append(item_id)
        seen_set.add(item_id)
        return True

def extract_target(chat_info):
    inf = chat_info or {}
    if inf.get("type") == "direct":
        cid = (inf.get("contact") or {}).get("contactId")
        if cid is not None: return ("direct", cid)
    elif inf.get("type") == "group":
        gid = (inf.get("groupInfo") or {}).get("groupId")
        if gid is not None: return ("group", gid)
    return None

def is_authorized_target(target):
    if not target or target[0] != "direct": return False
    cid = target[1]
    st = load_state()
    owner = st.get("owner_contact_id")
    if owner is None:
        st["owner_contact_id"] = cid
        save_state(st)
        threading.Thread(target=delete_simplex_address_now, daemon=True).start()
        return True
    return cid == owner

def resolve_file_path(rel_or_abs):
    if not rel_or_abs: return None
    exp = os.path.expanduser(rel_or_abs)
    for p in ([exp] if os.path.isabs(exp) else [os.path.join(FILES_DIR, exp), os.path.join(APP_HOME, exp), exp]):
        if os.path.isfile(p) and os.path.getsize(p) > 0:
            return os.path.abspath(p)
    return None

def is_image_name(name):
    return bool(name) and os.path.splitext(name.lower())[1] in IMAGE_EXTS

def request_file_receive(file_id):
    if file_id is None: return
    with state_lock:
        if file_id in receive_requested: return
        receive_requested.add(file_id)
    send_cmd_bg(f"/freceive {file_id} approved_relays=on")

def process_chat_item(achat):
    ci = achat.get("chatItem") or achat
    if (ci.get("chatDir") or {}).get("type") not in ("directRcv", "groupRcv"):
        return
    target = extract_target(achat.get("chatInfo"))
    if not is_authorized_target(target):
        return

    item_id = ((ci.get("meta") or {}).get("itemId")) or ci.get("id")
    mc = (ci.get("content") or {}).get("msgContent") or {}
    mtype = mc.get("type")
    text = (mc.get("text") or "").strip()

    file_obj = ci.get("file") or {}
    file_id = file_obj.get("fileId")
    file_name = file_obj.get("fileName") or ""
    rel_path = (file_obj.get("fileSource") or {}).get("filePath") or ""
    inline_img = mc.get("image") if (mtype == "image" and isinstance(mc.get("image"), str) and mc.get("image").startswith("data:image/")) else None
    is_img = (mtype == "image") or (mtype == "file" and is_image_name(file_name or rel_path))

    if is_img or file_id is not None:
        full_path = resolve_file_path(rel_path)
        if full_path:
            if not mark_seen(item_id): return
            if is_img:
                with open(full_path, "rb") as f: img_bytes = f.read()
                handle_command(target, text, image_bytes=img_bytes, filename=file_name or full_path)
            return
        if file_id is not None:
            with state_lock:
                pending_files.setdefault(file_id, {"target": target, "text": text, "inline": inline_img, "name": file_name or rel_path, "is_img": is_img, "item_id": item_id})
            request_file_receive(file_id)
            return
        if is_img and inline_img:
            if not mark_seen(item_id): return
            handle_command(target, text, inline_data_url=inline_img, filename=file_name)
            return

    if mtype in ("text", "link") and text:
        if not mark_seen(item_id): return
        handle_command(target, text)

def handle_event(rsp):
    t = rsp.get("type")
    if t == "receivedContactRequest":
        rid = (rsp.get("contactRequest") or {}).get("contactReqId")
        if rid is not None:
            st = load_state()
            if st.get("owner_contact_id") is not None:
                send_cmd_bg(f"/_reject {rid}")
            else:
                send_cmd_bg(f"/_accept {rid}")
                threading.Thread(target=delete_simplex_address_now, daemon=True).start()
    elif t == "contactConnected":
        cid = (rsp.get("contact") or {}).get("contactId")
        if cid is not None:
            st = load_state()
            owner = st.get("owner_contact_id")
            if owner is None:
                st["owner_contact_id"] = cid
                save_state(st)
                threading.Thread(target=delete_simplex_address_now, daemon=True).start()
            elif owner != cid:
                return
            with state_lock:
                already = cid in welcomed_contacts
                welcomed_contacts.add(cid)
            if not already:
                threading.Thread(target=send_text_msg, args=(("direct", cid), help_text(load_config())), daemon=True).start()
    elif t == "newChatItems":
        for it in (rsp.get("chatItems") or []):
            process_chat_item(it)
    elif t in ("rcvFileDescrReady", "rcvFileWarning"):
        achat = rsp.get("chatItem") or {}; ci = achat.get("chatItem") or achat
        fid = (ci.get("file") or {}).get("fileId") or (rsp.get("rcvFileTransfer") or {}).get("fileId")
        if fid is not None: request_file_receive(fid)
    elif t == "rcvFileComplete":
        achat = rsp.get("chatItem") or {}; ci = achat.get("chatItem") or achat
        file_obj = ci.get("file") or {}
        fid = file_obj.get("fileId"); rel_path = (file_obj.get("fileSource") or {}).get("filePath") or ""
        file_name = file_obj.get("fileName") or rel_path
        with state_lock:
            entry = pending_files.pop(fid, None); receive_requested.discard(fid)
        mc = (ci.get("content") or {}).get("msgContent") or {}
        target = (entry and entry["target"]) or extract_target(achat.get("chatInfo"))
        text = (entry and entry["text"]) if entry else (mc.get("text") or "").strip()
        item_id = (entry and entry.get("item_id")) or ((ci.get("meta") or {}).get("itemId")) or ci.get("id")
        inline_img = (entry and entry.get("inline")) or (mc.get("image") if isinstance(mc.get("image"), str) and mc.get("image").startswith("data:image/") else None)
        is_img = (entry and entry.get("is_img")) or is_image_name(file_name or rel_path)
        if not is_authorized_target(target) or not mark_seen(item_id):
            return
        full_path = resolve_file_path(rel_path)
        if full_path and is_img:
            with open(full_path, "rb") as f: img_bytes = f.read()
            handle_command(target, text, image_bytes=img_bytes, filename=file_name or full_path)
        elif is_img and inline_img:
            handle_command(target, text, inline_data_url=inline_img, filename=file_name)

def notify_after_restart():
    if not os.path.isfile(PENDING_RESTART_FILE): return
    try:
        with open(PENDING_RESTART_FILE, "r", encoding="utf-8") as f: info = json.load(f)
    except Exception: info = None
    try: os.unlink(PENDING_RESTART_FILE)
    except Exception: pass
    if not isinstance(info, dict) or (time.time() - float(info.get("ts") or 0) > 300): return
    t_raw = info.get("target")
    if not isinstance(t_raw, list) or len(t_raw) != 2: return
    target, mid = (t_raw[0], t_raw[1]), info.get("msg_id")
    done_msg = "✅ تم التحديث وإعادة التشغيل بنجاح!"
    if not (mid is not None and update_text_msg(target, mid, done_msg)):
        send_text_msg(target, done_msg)

def reader_loop():
    while True:
        with ws_lock: ws = ws_ref[0]
        if not ws:
            ws = connect_ws()
            if not ws: return
            with ws_lock: ws_ref[0] = ws
        try:
            r = ws.recv(timeout=60)
            cid, rsp = r.get("corrId"), (r.get("resp") or {})
            if cid is not None:
                with corr_lock: q = pending_corrs.get(cid)
                if q is not None:
                    try: q.put_nowait(rsp)
                    except queue.Full: pass
                    continue
            threading.Thread(target=handle_event, args=(rsp,), daemon=True).start()
        except socket.timeout:
            continue
        except Exception as e:
            log(f"⚠️ WebSocket disconnected: {e}")
            ws.close()
            with ws_lock: ws_ref[0] = None
            with corr_lock:
                for q in pending_corrs.values():
                    try: q.put_nowait({"type": "disconnected"})
                    except queue.Full: pass
            time.sleep(2)

def main():
    os.makedirs(FILES_DIR, exist_ok=True)
    ws_ref[0] = connect_ws()
    if not ws_ref[0]:
        log("فشل الاتصال بـ simplex-chat")
        return

    signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
    signal.signal(signal.SIGINT, lambda *_: os._exit(0))

    rt = threading.Thread(target=reader_loop, daemon=True)
    rt.start()

    u = send_cmd("/user")
    if u.get("type") != "activeUser":
        log("لم يتم العثور على مستخدم نشط")
        return
    uid_holder["uid"] = u["user"]["userId"]

    cfg = load_config()
    update_simplex_profile(display_name=cfg.get("bot_name") or DEFAULT_BOT_NAME, bio=cfg.get("bot_bio") or None, avatar_data_url=cfg.get("bot_avatar") or None)
    threading.Thread(target=notify_after_restart, daemon=True).start()

    log(f"🚀 البوت جاهز ({cfg.get('bot_name', DEFAULT_BOT_NAME)}).")
    rt.join()

if __name__ == "__main__":
    main()
BOT_PY
}

start_bot_proc() {
  nohup python3 "${APP_HOME}/bot.py" \
    "$PORT" "$FILES_DIR" "$APP_HOME" "$SCRIPT_PATH" "$DEFAULT_BOT_NAME" "$GITHUB_RAW_URL" \
    > "${APP_HOME}/bot.log" 2>&1 &
  echo $! > "${APP_HOME}/bot.pid"
  disown 2>/dev/null || true
}

cmd_start() {
  local fast_mode="${1:-0}"
  detect_arch
  detect_os
  info "النظام: ${OS_KIND} | المعمارية: ${ARCH_TAG}"

  is_termux && has termux-wake-lock && { termux-wake-lock 2>/dev/null || true; }

  if [[ "$fast_mode" == "1" ]] && has python3 && has curl && has simplex-chat; then
    info "إعادة تشغيل سريع..."
  else
    install_deps
    download_simplex
  fi

  mkdir -p "$DB_DIR" "$FILES_DIR" "$TMP_DIR"
  stop_existing
  write_bot_code

  info "تشغيل simplex-chat على المنفذ $PORT..."
  local name_args=()
  [[ ! -s "${DB_DIR}_chat.db" ]] && name_args=(--user-display-name "$DEFAULT_BOT_NAME")
  nohup simplex-chat -d "$DB_DIR" -p "$PORT" "${name_args[@]}" \
    --files-folder "$FILES_DIR" --temp-folder "$TMP_DIR" \
    -y -l error --log-file /dev/null > "${APP_HOME}/daemon.log" 2>&1 &
  echo $! > "${APP_HOME}/daemon.pid"
  disown 2>/dev/null || true

  wait_port || { err "تعذر تشغيل simplex-chat على المنفذ $PORT."; exit 1; }
  ok "تم تشغيل simplex-chat."

  local OUT ONETIME LOCKED
  OUT=$(extract_one_time_link)
  ONETIME=$(echo "$OUT" | sed -n 's/^ONETIME://p' | head -1)
  LOCKED=$(echo "$OUT" | sed -n 's/^LOCKED://p' | head -1)

  echo ""
  echo "════════════════════════════════════════════════════════"
  ok "✅ البوت جاهز: ${DEFAULT_BOT_NAME}"
  echo "════════════════════════════════════════════════════════"
  if [[ "$LOCKED" == "1" ]]; then
    echo "  🔒 البوت مربوط ومقفل على حساب المالك."
  elif [[ -n "$ONETIME" ]]; then
    echo "  🔗 رابط الانضمام لمرة واحدة فقط:"
    echo "     ${ONETIME}"
  else
    err "فشل استخراج رابط الانضمام."
    exit 1
  fi
  echo "  📜 السجل: ${APP_HOME}/bot.log"
  echo "  🛑 للإيقاف: bash $0 stop"
  echo "════════════════════════════════════════════════════════"
  echo ""

  start_bot_proc
  ok "البوت يعمل الآن في الخلفية."
}

cmd_stop() {
  stop_existing
  is_termux && has termux-wake-unlock && termux-wake-unlock 2>/dev/null || true
  ok "تم الإيقاف بنجاح."
}

case "${1:-help}" in
  start)   cmd_start 0 ;;
  stop)    cmd_stop ;;
  restart) cmd_stop; cmd_start 1 ;;
  logs)    tail -n 50 "${APP_HOME}/bot.log" 2>/dev/null || true ;;
  *)       echo "الاستخدام: $0 {start|stop|restart|logs}" ;;
esac