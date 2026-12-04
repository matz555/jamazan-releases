#!/usr/bin/env bash
# Jam Azan — pemasang Pi customer. Tiada login GitHub/Google.
# Guna:  curl -fsSL <feed>/code-latest/bootstrap.sh | sudo bash
set -Eeuo pipefail
[[ "$(id -u)" == 0 ]] || { echo "Jalankan sebagai root: sudo bash $0" >&2; exit 1; }

APP="${APP_DIR:-/home/pi/azan}"
SVC_USER="${SVC_USER:-pi}"
FEED="${FEED:-https://github.com/matz555/jamazan-releases/releases/download}"
TMP="$(mktemp -d -p /var/tmp)"; trap 'rm -rf "$TMP"' EXIT
fetch(){ curl -fsSL --retry 3 --connect-timeout 15 --max-time 900 "$1"; }
jget(){ python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$1" "$2"; }

# ---- 1. Pakej sistem ----
if [ "${SKIP_APT:-0}" != "1" ]; then
  echo "[1/6] Pakej sistem..."
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y --no-install-recommends \
    python3 python3-venv python3-pip rsync curl ca-certificates \
    mpv alsa-utils unclutter xdotool unzip || \
  apt-get install -y python3 python3-venv python3-pip rsync curl ca-certificates mpv alsa-utils
  apt-get install -y chromium || apt-get install -y chromium-browser || \
    echo "[!] Chromium tiada — kiosk takkan jalan"
else
  echo "[1/6] SKIP_APT=1 — langkau apt"
fi

# ---- 2. Kod dari feed ----
echo "[2/6] Muat turun kod..."
fetch "$FEED/code-latest/manifest.json" > "$TMP/code.json"
VER="$(jget "$TMP/code.json" version)"
fetch "$FEED/code-latest/jamazan-code.tar.gz" > "$TMP/code.tgz"
WANT="$(jget "$TMP/code.json" sha256)"
GOT="$(sha256sum "$TMP/code.tgz" | cut -d' ' -f1)"
[[ "$WANT" == "$GOT" ]] || { echo "sha256 kod tidak padan — batal" >&2; exit 1; }
mkdir -p "$TMP/code"; tar -xzf "$TMP/code.tgz" -C "$TMP/code"

mkdir -p "$APP"/data/{audio,prayertimes,hadith,backgrounds}
rsync -a --delete --exclude='settings.json' "$TMP/code/app/" "$APP/app/"
rsync -a --delete "$TMP/code/scripts/" "$APP/scripts/"
rsync -a --delete "$TMP/code/systemd/" "$APP/systemd/"
[ -d "$TMP/code/data/hadith" ] && rsync -a "$TMP/code/data/hadith/" "$APP/data/hadith/"
[ -d "$TMP/code/data/backgrounds" ] && rsync -a "$TMP/code/data/backgrounds/" "$APP/data/backgrounds/"
cp -f "$TMP/code/VERSION" "$APP/VERSION"
cp -f "$TMP/code/requirements.txt" "$APP/requirements.txt"
chown -R "$SVC_USER":"$SVC_USER" "$APP"
echo "    Kod v$VER dipasang."

# ---- 3. venv ----
echo "[3/6] Persekitaran Python..."
[ -d "$APP/venv" ] || runuser -u "$SVC_USER" -- python3 -m venv "$APP/venv"
runuser -u "$SVC_USER" -- "$APP/venv/bin/pip" install -q --upgrade pip
runuser -u "$SVC_USER" -- "$APP/venv/bin/pip" install -q -r "$APP/requirements.txt"

# ---- 4. Audio ----
echo "[4/6] Audio..."
if [ "${SKIP_ASSETS:-0}" != "1" ]; then
  fetch "$FEED/audio-latest/manifest.json" > "$TMP/audio.json"
  AVER="$(jget "$TMP/audio.json" audio_version)"
  fetch "$FEED/audio-latest/jamazan-audio.tar.gz" > "$TMP/audio.tgz"
  WANT="$(jget "$TMP/audio.json" sha256)"
  GOT="$(sha256sum "$TMP/audio.tgz" | cut -d' ' -f1)"
  [[ "$WANT" == "$GOT" ]] || { echo "sha256 audio tidak padan — batal" >&2; exit 1; }
  tar -xzf "$TMP/audio.tgz" -C "$TMP"
  rsync -a "$TMP/data/audio/" "$APP/data/audio/"
  printf '%s' "$AVER" > "$APP/data/audio/.version"
  chown -R "$SVC_USER":"$SVC_USER" "$APP/data/audio"
  echo "    Audio $AVER dipasang."
else
  echo "    SKIP_ASSETS=1 — langkau audio"
fi

# ---- 5. Servis + penjadual kemas kini ----
echo "[5/6] Servis systemd..."
if [ "${SKIP_SYSTEMD:-0}" != "1" ]; then
  install -m 644 "$APP/systemd/jamazan.service" /etc/systemd/system/jamazan.service
  install -m 755 "$APP/scripts/update-feed.sh" /usr/local/sbin/jamazan-update
  install -m 644 "$APP/systemd/jamazan-update.timer" /etc/systemd/system/jamazan-update.timer
  cat > /tmp/jz-update.service <<UNIT
[Unit]
Description=Semak kemas kini Jam Azan (feed awam)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=$SVC_USER
ExecStart=/usr/local/sbin/jamazan-update
UNIT
  install -m 644 /tmp/jz-update.service /etc/systemd/system/jamazan-update.service
  printf '%s\n' "$SVC_USER ALL=(root) NOPASSWD: /usr/bin/systemctl restart jamazan.service" > /tmp/jz-sudo
  install -m 440 -o root -g root /tmp/jz-sudo /etc/sudoers.d/jamazan-update
  visudo -cf /etc/sudoers.d/jamazan-update
  rm -f /tmp/jz-sudo /tmp/jz-update.service

  systemctl daemon-reload
  systemctl enable --now jamazan.service jamazan-update.timer
  loginctl enable-linger "$SVC_USER" || true
  echo "    jamazan.service: $(systemctl is-active jamazan.service)"
  echo "    timer: $(systemctl is-active jamazan-update.timer)"
else
  echo "    SKIP_SYSTEMD=1 — langkau systemd"
fi

# ---- 6. Kiosk autostart ----
echo "[6/6] Kiosk autostart..."
AUTOSTART="/home/$SVC_USER/.config/autostart"
install -d -o "$SVC_USER" -g "$SVC_USER" "$AUTOSTART"
cat > "$AUTOSTART/jamazan-kiosk.desktop" <<DESK
[Desktop Entry]
Type=Application
Name=Jam Azan Kiosk
Exec=$APP/scripts/kiosk.sh
X-GNOME-Autostart-enabled=true
StartupNotify=false
DESK
chown "$SVC_USER":"$SVC_USER" "$AUTOSTART/jamazan-kiosk.desktop"
chmod +x "$APP/scripts/kiosk.sh" 2>/dev/null || true

IP="$(hostname -I | awk '{print $1}')"
cat <<DONE

==============================================
  SIAP — Jam Azan v$VER
==============================================
  Paparan TV  : http://$IP:8080/
  Panel admin : http://$IP:8080/admin
  Kemas kini : setiap 15 minit (feed awam)

  LANGKAH SETERUSNYA:
  1. Buka panel admin, tukar nama masjid + ZON waktu solat
  2. Tekan "Muat Turun Semula" untuk waktu solat
  3. Kalau TV tak 1080p: bash $APP/scripts/fix_display.sh
  4. sudo reboot
==============================================
DONE
