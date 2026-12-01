#!/usr/bin/env bash
# =============================================================================
# Papao VPS Setup — Hermes Telegram Gateway + FreeLLMAPI (satu perintah)
# =============================================================================
# Dipakai di console VPS Ubuntu sebagai root. VPS yang menarik (pull) setup
# ini sendiri — Papao TIDAK perlu SSH masuk.
#
# CARA PAKAI (satu perintah, jangan curl|bash — stdin harus bebas supaya
# prompt token/key di bawah bisa dibaca dari keyboard):
#   curl -fsSL -o /tmp/setup-vps.sh \
#     https://raw.githubusercontent.com/Prawira97/papao-vps-setup/main/setup-vps.sh \
#     && bash /tmp/setup-vps.sh
#
# APA YANG DIINSTAL
#   - Dasar: apt update, timezone Asia/Makassar, ufw (port 443 SSH + 22),
#     fail2ban, swap 2 GB bila RAM < 2 GB
#   - Node.js 22 LTS + git + curl + python3
#   - Hermes Agent v0.23.x (channel stable, installer resmi NousResearch)
#     provider Gemini, model gemini-3.5-flash-lite, balasan Bahasa Indonesia
#   - FreeLLMAPI dari source (tashfeenahmed/freellmapi): server :3001,
#     dashboard :5173, jalan via systemd (bukan Docker)
#   - systemd service hermes-gateway + freellmapi (auto-start saat boot,
#     auto-restart), watchdog cron tiap 5 menit
#
# RAHASIA
#   Script ini TIDAK berisi token/key/password apa pun. Telegram bot token
#   dan Gemini API key diminta secara interaktif (tidak tampil di layar)
#   lalu disimpan 0600 di /root/.hermes/.env. Bila input kosong, script
#   berhenti dengan pesan jelas. Menjalankan ulang script aman (idempotent):
#   bagian yang sudah terinstal dilewati, .env yang sudah ada dipertahankan.
#
# SUMBER (cara instalasi sama seperti instalasi lokal Papao 30 Nov 2026):
#   - Hermes:   https://github.com/NousResearch/hermes-agent (install.sh,
#                channel stable, --non-interactive --skip-browser
#                --skip-computer-use; binary: ~/.local/bin/hermes)
#   - FreeLLMAPI: https://github.com/tashfeenahmed/freellmapi
#                (git clone + npm install + npm run dev; server :3001,
#                dashboard :5173, health: GET /api/ping)
# =============================================================================
set -euo pipefail

HERMES_HOME="${HERMES_HOME:-/root/.hermes}"
FREELLMAPI_DIR="${FREELLMAPI_DIR:-/root/freellmapi}"
LOG_FILE="/var/log/papao-vps-setup.log"
export DEBIAN_FRONTEND=noninteractive

say()  { printf '\033[1;32m==>\033[0m %s\n' "$*" | tee -a "$LOG_FILE"; }
warn() { printf '\033[1;33mPERINGATAN:\033[0m %s\n' "$*" | tee -a "$LOG_FILE" >&2; }
die()  { printf '\033[1;31mGAGAL:\033[0m %s\n' "$*" | tee -a "$LOG_FILE" >&2; exit 1; }

# --- 0. Prasyarat ------------------------------------------------------------
[ "$(id -u)" -eq 0 ] || die "Jalankan sebagai root (contoh: sudo bash /tmp/setup-vps.sh)."
touch "$LOG_FILE" 2>/dev/null || LOG_FILE="/tmp/papao-vps-setup.log"
command -v curl >/dev/null 2>&1 || { apt-get update -qq && apt-get install -y -qq curl ca-certificates; }
[ -f /etc/os-release ] && grep -qiE 'ID=(ubuntu|debian)' /etc/os-release \
  || warn "OS bukan Ubuntu/Debian — lanjut dengan risiko sendiri."
say "Papao VPS Setup mulai ($(date '+%Y-%m-%d %H:%M %Z')). Log: $LOG_FILE"

# --- 1. Dasar sistem ---------------------------------------------------------
say "[1/7] Update paket + timezone + keamanan dasar..."
apt-get update -qq
apt-get install -y -qq git curl ca-certificates gnupg python3 build-essential \
  ufw fail2ban openssl jq 2>&1 | tail -n 3 >> "$LOG_FILE" || \
  warn "sebagian paket gagal dipasang — cek $LOG_FILE"
timedatectl set-timezone Asia/Makassar 2>/dev/null \
  || ln -sf /usr/share/zoneinfo/Asia/Makassar /etc/localtime
# Swap 2 GB bila RAM < 2 GB dan belum ada swap (idempotent).
MEM_KB="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
if [ "$MEM_KB" -lt 2000000 ] && [ ! -e /swapfile ] && ! swapon --show 2>/dev/null | grep -q .; then
  say "RAM < 2 GB — membuat swapfile 2 GB..."
  fallocate -l 2G /swapfile 2>/dev/null || dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
  chmod 600 /swapfile && mkswap /swapfile >/dev/null && swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
# Firewall: SSH VPS ini di port 443 — buka 443 dulu, baru aktifkan ufw.
if command -v ufw >/dev/null 2>&1; then
  ufw allow 443/tcp >/dev/null 2>&1 || true
  ufw allow 22/tcp >/dev/null 2>&1 || true
  ufw --force enable >/dev/null 2>&1 || warn "ufw gagal diaktifkan"
fi
systemctl enable --now fail2ban 2>/dev/null || warn "fail2ban gagal start"

# --- 2. Node.js 22 LTS (FreeLLMAPI butuh Node >= 20.18, < 25) ----------------
need_node() {
  ! command -v node >/dev/null 2>&1 && return 0
  local major
  major="$(node -v | sed 's/^v//; s/\..*//')"
  [ "$major" -ge 20 ] && [ "$major" -lt 25 ] && return 1 || return 0
}
if need_node; then
  say "[2/7] Memasang Node.js 22 LTS (NodeSource)..."
  curl -fsSL https://deb.nodesource.com/setup_22.x -o /tmp/nodesetup.sh \
    || die "Tidak bisa mengunduh NodeSource setup (cek koneksi VPS)."
  bash /tmp/nodesetup.sh >/dev/null 2>&1
  apt-get install -y -qq nodejs
fi
say "Node $(node -v), npm $(npm -v), Python $(python3 --version | cut -d' ' -f2)"

# --- 3. Rahasia (interaktif, tidak tampil di layar) --------------------------
# Boleh juga dipasok lewat environment (tanpa prompt), contoh:
#   TELEGRAM_BOT_TOKEN=xxx GEMINI_API_KEY=yyy bash /tmp/setup-vps.sh
say "[3/7] Kredensial (token/key TIDAK akan tampil di layar)..."
mkdir -p "$HERMES_HOME"
chmod 700 "$HERMES_HOME"
ENV_FILE="$HERMES_HOME/.env"
touch "$ENV_FILE"; chmod 600 "$ENV_FILE"

# set_env_key KUNCI NILAI — ganti baris yang ada atau tambah bila belum ada.
set_env_key() {
  local key="$1" val="$2" tmp
  tmp="$(mktemp)"
  grep -v "^${key}=" "$ENV_FILE" > "$tmp" 2>/dev/null || true
  printf '%s=%s\n' "$key" "$val" >> "$tmp"
  mv "$tmp" "$ENV_FILE"; chmod 600 "$ENV_FILE"
}
existing_key() { grep -q "^$1=[^[:space:]]" "$ENV_FILE" 2>/dev/null; }

prompt_secret() { # $1=nama var, $2=teks prompt
  local var="$1" prompt="$2" val="" tries=0
  if [ -n "${!var:-}" ]; then printf '%s\n' "${!var}"; return 0; fi
  if existing_key "$var"; then echo "SUDAH-ADA"; return 0; fi
  while [ $tries -lt 3 ]; do
    printf '%s: ' "$prompt" >&2
    IFS= read -r -s val || true
    printf '\n' >&2
    if [ -n "${val//[[:space:]]/}" ]; then printf '%s\n' "$val"; return 0; fi
    tries=$((tries + 1))
    warn "Input kosong (percobaan $tries/3)."
  done
  die "$var kosong setelah 3 percobaan. Jalankan ulang script dan isi $var."
}
TELEGRAM_BOT_TOKEN="$(prompt_secret TELEGRAM_BOT_TOKEN "Tempel Telegram bot token (dari @BotFather)")"
GEMINI_API_KEY="$(prompt_secret GEMINI_API_KEY "Tempel Gemini API key (Google AI Studio)")"
[ "$TELEGRAM_BOT_TOKEN" != "SUDAH-ADA" ] && set_env_key TELEGRAM_BOT_TOKEN "$TELEGRAM_BOT_TOKEN"
[ "$GEMINI_API_KEY" != "SUDAH-ADA" ] && {
  set_env_key GEMINI_API_KEY "$GEMINI_API_KEY"
  set_env_key GOOGLE_API_KEY "$GEMINI_API_KEY"
}
unset TELEGRAM_BOT_TOKEN GEMINI_API_KEY
say "Kredensial tersimpan 0600 di $ENV_FILE (nilai tidak pernah dicetak)."

# --- 4. Hermes Agent (installer resmi, channel stable) -----------------------
say "[4/7] Memasang Hermes Agent (installer resmi NousResearch, channel stable)..."
export HERMES_HOME PATH="$HOME/.local/bin:/root/.local/bin:$PATH"
if ! command -v hermes >/dev/null 2>&1 || ! hermes --version >/dev/null 2>&1; then
  curl -fsSL https://raw.githubusercontent.com/NousResearch/hermes-agent/main/install.sh \
    -o /tmp/hermes-install.sh \
    || die "Tidak bisa mengunduh installer Hermes (cek koneksi VPS)."
  if ! bash /tmp/hermes-install.sh --channel stable --non-interactive \
        --skip-browser --skip-computer-use >>"$LOG_FILE" 2>&1; then
    warn "Instalasi Hermes percobaan 1 gagal — coba sekali lagi..."
    bash /tmp/hermes-install.sh --channel stable --non-interactive \
      --skip-browser --skip-computer-use >>"$LOG_FILE" 2>&1 \
      || die "Instalasi Hermes gagal. Cek $LOG_FILE (ujung log)."
  fi
fi
hermes --version 2>&1 | head -n 2 | tee -a "$LOG_FILE"

# Konfigurasi model: provider Gemini langsung, model gemini-3.5-flash-lite,
# balasan Bahasa Indonesia. Patch YAML murni-stdlib (tanpa PyYAML).
say "Mengatur model Hermes: provider gemini, gemini-3.5-flash-lite, bahasa id..."
[ -f "$HERMES_HOME/config.yaml" ] || hermes --version >/dev/null 2>&1 || true
python3 - "$HERMES_HOME/config.yaml" <<'PYEOF'
import sys
path = sys.argv[1]
want = {("model", "default"): '"gemini-3.5-flash-lite"',
        ("model", "provider"): '"gemini"',
        ("display", "language"): "id"}
try:
    lines = open(path).read().splitlines()
except FileNotFoundError:
    lines = ["model:", "display:"]
out, section, seen = [], None, set()
for line in lines:
    stripped = line.lstrip()
    if stripped and not stripped.startswith("#") and not line.startswith((" ", "\t")) and stripped.endswith(":"):
        section = stripped[:-1]
    if section in ("model", "display") and not stripped.startswith("#"):
        for (sec, key), val in want.items():
            if sec == section and stripped.startswith(key + ":"):
                line = "  %s: %s" % (key, val)
                seen.add((sec, key))
    out.append(line)
for (sec, key), val in want.items():
    if (sec, key) not in seen:
        if sec not in [l.rstrip(":") for l in out if l and not l[0].isspace() and l.rstrip().endswith(":")]:
            out.append("%s:" % sec)
        idx = next(i for i, l in enumerate(out) if l == "%s:" % sec)
        out.insert(idx + 1, "  %s: %s" % (key, val))
open(path, "w").write("\n".join(out) + "\n")
print("config.yaml dipatch: model.provider=gemini, model.default=gemini-3.5-flash-lite, display.language=id")
PYEOF

# --- 5. FreeLLMAPI dari source (tanpa Docker) --------------------------------
say "[5/7] Memasang FreeLLMAPI dari source (tashfeenahmed/freellmapi)..."
if [ ! -d "$FREELLMAPI_DIR/.git" ]; then
  git clone --depth 1 https://github.com/tashfeenahmed/freellmapi.git "$FREELLMAPI_DIR" \
    >>"$LOG_FILE" 2>&1 || die "git clone FreeLLMAPI gagal."
else
  say "FreeLLMAPI sudah ada — update (ff-only, abaikan bila gagal)..."
  git -C "$FREELLMAPI_DIR" pull --ff-only >>"$LOG_FILE" 2>&1 || true
fi
mkdir -p "$FREELLMAPI_DIR/tmp"
# ENCRYPTION_KEY untuk database lokal FreeLLMAPI (dibuat sekali, dipertahankan).
if [ ! -f "$FREELLMAPI_DIR/.env" ]; then
  KEY="$(openssl rand -hex 32)"
  umask 077
  printf '# Dibuat oleh papao-vps-setup (ENCRYPTION_KEY database lokal FreeLLMAPI)\nENCRYPTION_KEY=%s\nPORT=3001\nHOST_BIND=127.0.0.1\n' "$KEY" > "$FREELLMAPI_DIR/.env"
  umask 022
  unset KEY
fi
cd "$FREELLMAPI_DIR"
export TMPDIR="$FREELLMAPI_DIR/tmp"
npm install --no-audit --no-fund >>"$LOG_FILE" 2>&1 \
  || die "npm install FreeLLMAPI gagal. Cek $LOG_FILE (ujung log)."

# --- 6. systemd service + watchdog -------------------------------------------
say "[6/7] Membuat systemd service + watchdog 5 menit..."
cat > /etc/systemd/system/freellmapi.service <<EOF
[Unit]
Description=FreeLLMAPI (server :3001 + dashboard :5173)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=$FREELLMAPI_DIR
Environment=TMPDIR=$FREELLMAPI_DIR/tmp
Environment=PORT=3001
Environment=HOST=127.0.0.1
ExecStart=/usr/bin/npm run dev
Restart=always
RestartSec=10
StandardOutput=append:/var/log/freellmapi.log
StandardError=append:/var/log/freellmapi.log

[Install]
WantedBy=multi-user.target
EOF

cat > /etc/systemd/system/hermes-gateway.service <<EOF
[Unit]
Description=Hermes Telegram Gateway
After=network-online.target freellmapi.service
Wants=network-online.target

[Service]
Type=simple
User=root
Environment=HERMES_HOME=$HERMES_HOME
Environment=PATH=/root/.local/bin:/usr/local/bin:/usr/bin:/bin
EnvironmentFile=-$HERMES_HOME/proxy.env
WorkingDirectory=/root
ExecStart=/root/.local/bin/hermes gateway run
Restart=always
RestartSec=10
StandardOutput=append:$HERMES_HOME/gateway.log
StandardError=append:$HERMES_HOME/gateway.log

[Install]
WantedBy=multi-user.target
EOF

# Watchdog sederhana: tiap 5 menit pastikan kedua service jalan + API merespons.
cat > "$HERMES_HOME/watchdog.sh" <<'WDEOF'
#!/usr/bin/env bash
# Papao VPS watchdog — cron tiap 5 menit. Restart service yang mati.
LOG="/root/.hermes/watchdog.log"
stamp() { date '+%Y-%m-%d %H:%M:%S'; }
systemctl is-active --quiet hermes-gateway \
  || { echo "$(stamp) hermes-gateway mati -> restart" >> "$LOG"; systemctl restart hermes-gateway; }
if ! curl -fsS --max-time 10 http://127.0.0.1:3001/api/ping >/dev/null 2>&1; then
  echo "$(stamp) FreeLLMAPI /api/ping gagal -> restart freellmapi" >> "$LOG"
  systemctl restart freellmapi
fi
WDEOF
chmod +x "$HERMES_HOME/watchdog.sh"
{ crontab -l 2>/dev/null | grep -v "watchdog.sh"; echo "*/5 * * * * $HERMES_HOME/watchdog.sh"; } | crontab -
systemctl daemon-reload
systemctl enable --now freellmapi.service
systemctl enable --now hermes-gateway.service

# --- 7. Verifikasi akhir -----------------------------------------------------
say "[7/7] Verifikasi..."
ok=1
for i in $(seq 1 30); do
  curl -fsS --max-time 5 http://127.0.0.1:3001/api/ping >/dev/null 2>&1 && break
  sleep 2
  [ "$i" = 30 ] && ok=0
done
[ "$ok" = 1 ] && say "FreeLLMAPI merespons: GET http://127.0.0.1:3001/api/ping OK" \
  || warn "FreeLLMAPI belum merespons /api/ping setelah 60 dtk — cek: journalctl -u freellmapi -n 50"
systemctl is-active --quiet hermes-gateway \
  && say "hermes-gateway: active" \
  || warn "hermes-gateway belum active — cek: journalctl -u hermes-gateway -n 50"
systemctl is-active --quiet freellmapi \
  && say "freellmapi: active" \
  || warn "freellmapi belum active — cek: journalctl -u freellmapi -n 50"
sleep 5
if grep -qiE "Connected to Telegram|set_my_commands OK" "$HERMES_HOME/gateway.log" 2>/dev/null; then
  say "Gateway terhubung ke Telegram (bukti di $HERMES_HOME/gateway.log)."
else
  warn "Belum ada bukti 'Connected to Telegram' di log — gateway mungkin masih start, atau token salah. Cek: tail -n 50 $HERMES_HOME/gateway.log"
fi
cat <<'EOF'

==================== SELESAI ====================
Service:
  systemctl status hermes-gateway freellmapi
  Log gateway:  tail -f /root/.hermes/gateway.log
  Log FreeLLMAPI: tail -f /var/log/freellmapi.log
  Log watchdog: tail -f /root/.hermes/watchdog.log

LANGKAH MANUAL YANG MASIH PERLU (sekali saja):
  1. Di Telegram, kirim /start ke bot kamu. Bila bot tidak membalas,
     jalankan: hermes gateway setup   (lalu ikuti panduannya)
  2. FreeLLMAPI (opsional, multi-model): dari komputer kamu, buat terowongan
     SSH ke dashboard:  ssh -L 3001:localhost:3001 root@IP-VPS -p 443
     lalu buka http://localhost:3001 — tambah Gemini API key di halaman
     Keys, salin "unified API key" dari header, lalu:
       grep -q '^CUSTOM_API_KEY=' /root/.hermes/.env \
         && sed -i 's/^CUSTOM_API_KEY=.*/CUSTOM_API_KEY=<tempel-di-sini>/' /root/.hermes/.env \
         || echo 'CUSTOM_API_KEY=<tempel-di-sini>' >> /root/.hermes/.env
       systemctl restart hermes-gateway
     (Untuk beralih ke rute FreeLLMAPI: ubah model.provider jadi "custom"
     dan model.base_url jadi http://127.0.0.1:3001/v1 di
     /root/.hermes/config.yaml, lalu restart gateway.)
  3. Bila gateway mati dan watchdog tidak menolong: reboot VPS —
     kedua service nyala otomatis saat boot.
===================================================
EOF
