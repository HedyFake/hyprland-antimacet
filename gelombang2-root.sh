#!/usr/bin/env bash
# =============================================================================
# anti-macet — Gelombang 2 (dijalankan SEKALI sebagai root lewat pkexec)
#   1. Pasang Segarkan ke /usr/local/bin/segarkan (milik root, tidak bisa diubah user).
#   2. Pasang dan nyalakan layanan pengawas "anti-macet" (otomatis sejak boot).
#   3. Uji jalur notifikasi: satu baris uji ke log kernel.
#   4. Sambungkan peringatan SMART (smartd) ke pengawas, lalu uji jalurnya.
#   5. earlyoom: lindungi GDM (bukan SDDM), start-hyprland, portal, keyring.
#   6. Dock bawah dimatikan permanen: programnya dipindah ke *.bak-anti-macet.
#   7. Pasang wf-recorder, inotify-tools, font pengganti font Word, OnlyOffice.
# Tidak ada fsck, mkfs, dd, parted, wipefs, remount, drop_caches, atau restart.
# =============================================================================
set -u
export LC_ALL=C.UTF-8 PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
PENGGUNA=hedy
DASAR=/home/$PENGGUNA/anti-macet
SRC=$DASAR/src
HASIL=$DASAR/hasil
LOG=$HASIL/gelombang2.log
MANIFEST=/var/lib/anti-macet/perubahan.txt
KUNCI_SUMBER=/tmp/claude-1000/s/420273650019/scratchpad/unduh-onlyoffice-kunci/GPG-KEY-ONLYOFFICE
SIDIK_ONLYOFFICE=E09CA29F6E178040EF22B4098320CA65CB2DE8E5
mkdir -p "$HASIL" /var/lib/anti-macet
exec > >(tee -a "$LOG") 2>&1
ok()    { echo "  [OK]    $*"; }
gagal() { echo "  [GAGAL] $*"; }
info()  { echo "  [info]  $*"; }
catat() { grep -qxF "$*" "$MANIFEST" 2>/dev/null || echo "$*" >> "$MANIFEST"; }
langkah() { echo; echo "--- [$(date +%T)] $* ---"; }
echo "=== Gelombang 2 anti-macet: $(date '+%F %T') ==="
[ "$(id -u)" = 0 ] || { echo "Harus root (pkexec)."; exit 1; }

# --- 1. Segarkan -------------------------------------------------------------
langkah "1. Pasang Segarkan"
if install -o root -g root -m 0755 "$SRC/segarkan" /usr/local/bin/segarkan; then
  catat "file /usr/local/bin/segarkan"; ok "$(/usr/local/bin/segarkan --versi 2>&1 | head -1)"
else gagal "segarkan tidak terpasang"; fi

# --- 2. Layanan pengawas -----------------------------------------------------
langkah "2. Pasang dan nyalakan layanan anti-macet"
if python3 -I -c 'import ast,sys; ast.parse(open(sys.argv[1]).read())' "$SRC/anti-macet.py"; then
  install -d -o root -g root -m 0755 /usr/local/lib/anti-macet
  install -o root -g root -m 0644 "$SRC/anti-macet.py" /usr/local/lib/anti-macet/anti-macet.py
  install -o root -g root -m 0644 "$SRC/anti-macet.service" /etc/systemd/system/anti-macet.service
  catat "file /usr/local/lib/anti-macet/anti-macet.py"
  catat "file /etc/systemd/system/anti-macet.service"
  systemd-analyze verify /etc/systemd/system/anti-macet.service 2>&1 | grep -v '^$' | head -5
  systemctl daemon-reload
  if systemctl enable --now anti-macet.service; then
    catat "layanan anti-macet.service"
    for _ in $(seq 1 20); do [ -s /run/anti-macet/status.json ] && break; sleep 0.25; done
    sleep 1
    if systemctl is-active --quiet anti-macet.service; then ok "layanan aktif, otomatis sejak boot: $(systemctl is-enabled anti-macet.service)"
    else gagal "layanan tidak aktif"; fi
    systemctl status anti-macet.service --no-pager -n 6 2>&1 | sed 's/^/    /'
  else gagal "systemctl enable --now anti-macet.service"; fi
else gagal "anti-macet.py tidak lolos cek sintaks; layanan tidak dipasang"; fi

# --- 3. Uji jalur notifikasi -------------------------------------------------
langkah "3. Uji jalur notifikasi lewat log kernel"
if systemctl is-active --quiet anti-macet.service; then
  echo "anti-macet-uji: tes jalur notifikasi (gelombang 2)" > /dev/kmsg
  sleep 4
  python3 -I - <<'PY'
import json
try:
    s = json.load(open("/run/anti-macet/status.json"))
except Exception as e:
    print("  [GAGAL] status.json tidak terbaca:", e); raise SystemExit
print("  [info]  status:", json.dumps({k: s.get(k) for k in ("versi", "disk_nama", "ata", "pid", "mode_uji")}, ensure_ascii=False))
u = s.get("uji")
if isinstance(u, dict) and u.get("jumlah"):
    print("  [OK]    baris uji tertangkap:", u.get("jumlah"), "kali, terakhir:", str(u.get("baris", ""))[:120])
else:
    print("  [GAGAL] baris uji belum tercatat di status.json:", json.dumps(u, ensure_ascii=False)[:200])
PY
  for n in anti-macet anti-macet-ntf; do
    for p in $(pgrep -x "$n"); do
      echo "  [info]  $n pid $p, pengguna $(ps -o user= -p "$p"), RSS $(ps -o rss= -p "$p" | tr -d ' ') KB, $(grep VmLck /proc/"$p"/status | tr -s ' \t' ' ')"
    done
  done
  pgrep -x anti-macet-ntf >/dev/null && ok "proses notifikasi berjalan sebagai pengguna biasa" || gagal "proses notifikasi tidak ditemukan"
else gagal "dilewati: layanan tidak aktif"; fi

# --- 4. smartd -> pengawas ----------------------------------------------------
langkah "4. Sambungkan peringatan SMART ke pengawas"
if [ -d /etc/smartmontools/run.d ]; then
  install -o root -g root -m 0755 "$SRC/smartd-50-anti-macet" /etc/smartmontools/run.d/50-anti-macet
  catat "file /etc/smartmontools/run.d/50-anti-macet"
  run-parts --test --lsbsysinit /etc/smartmontools/run.d | sed 's/^/  [info]  akan dijalankan smartd: /'
  SMARTD_FAILTYPE=EmailTest SMARTD_MESSAGE="Uji jalur smartd ke anti-macet (gelombang 2)" \
    /etc/smartmontools/run.d/50-anti-macet && ok "kait smartd menulis: $(tail -n 1 /run/anti-macet/smartd-masuk.txt 2>/dev/null)"
  info "pengawas membacanya dalam 30 detik dan menampilkan notifikasi 'Tes peringatan SMART'"
else gagal "/etc/smartmontools/run.d tidak ada"; fi

# --- 5. earlyoom ---------------------------------------------------------------
langkah "5. earlyoom: perbarui daftar program yang dilindungi"
F=/etc/default/earlyoom
[ -e "$F.bak-anti-macet" ] || cp -a "$F" "$F.bak-anti-macet"   # salinan lama (Tahap 2) tetap
if python3 -I - "$F" <<'PY'
import sys
p = sys.argv[1]
baru = ("EARLYOOM_ARGS=\"-r 3600 -m 5 -s 50 --avoid '^(Hyprland|start-hyprland|Xwayland|Xorg|gdm.*|"
        "kitty|waybar|swaync|hypridle|hyprlock|pipewire|pipewire-pulse|wireplumber|xdg-desktop-por.*|"
        "gnome-keyring-d|systemd|systemd-.*|dbus-daemon|dbus-broker.*|polkitd|xfce-polkit|NetworkManager|"
        "wpa_supplicant|earlyoom|anti-macet.*)$' --prefer '^(chrome|chromium|Web Content|Isolated Web Co)$'\"")
baris = open(p).read().split("\n"); n = 0
for i, b in enumerate(baris):
    if b.startswith("EARLYOOM_ARGS="):
        sudah = any("[anti-macet 2026-12-18] login manager" in x for x in baris[max(0, i - 3):i])
        baris[i] = ("" if sudah else
                    "# [anti-macet 2026-12-18] login manager di laptop ini GDM (bukan SDDM); juga lindungi\n"
                    "# start-hyprland, portal desktop, dan keyring.\n") + baru; n += 1
if n != 1:
    print("  [GAGAL] baris EARLYOOM_ARGS aktif ditemukan", n, "kali; tidak diubah"); sys.exit(1)
open(p, "w").write("\n".join(baris))
PY
then
  systemctl restart earlyoom; sleep 1.5
  P=$(systemctl show earlyoom -p ExecMainPID --value)
  if systemctl is-active --quiet earlyoom && tr '\0' ' ' < /proc/"$P"/cmdline | grep -q 'gdm\.\*'; then
    ok "earlyoom aktif dengan daftar baru"
  else gagal "earlyoom tidak aktif / daftar baru tidak terbaca — kembalikan: cp $F.bak-anti-macet $F"; fi
  journalctl -u earlyoom -n 4 --no-pager -o cat 2>/dev/null | sed 's/^/    /'
fi

# --- 6. Dock bawah -----------------------------------------------------------
langkah "6. Dock bawah dimatikan permanen"
B=/usr/local/bin/nwg-dock-hyprland
if [ -e "$B" ]; then
  pkill -x nwg-dock-hyprla 2>/dev/null
  if mv "$B" "$B.bak-anti-macet" && chmod 0644 "$B.bak-anti-macet"; then
    catat "pindah $B -> $B.bak-anti-macet"
    ok "dock tidak bisa dijalankan lagi (kembalikan: mv $B.bak-anti-macet $B && chmod 755 $B)"
  else gagal "gagal memindah $B"; fi
else info "$B tidak ada (sudah dipindah sebelumnya?)"; fi

# --- 7. Paket ------------------------------------------------------------------
langkah "7a. Sumber paket resmi OnlyOffice (kunci diperiksa sidik jarinya)"
APT=(apt-get -o DPkg::Lock::Timeout=600 -y)
export DEBIAN_FRONTEND=noninteractive
SUMBER_OO=0
T=$(mktemp -d)
if [ -s "$KUNCI_SUMBER" ] && cp "$KUNCI_SUMBER" "$T/kunci.asc"; then
  FPR=$(gpg --homedir "$T" --batch --show-keys --with-colons "$T/kunci.asc" 2>/dev/null | awk -F: '/^fpr/{print $10; exit}')
  if [ "$FPR" = "$SIDIK_ONLYOFFICE" ]; then
    gpg --homedir "$T" --batch --dearmor < "$T/kunci.asc" > /usr/share/keyrings/onlyoffice.gpg
    chmod 0644 /usr/share/keyrings/onlyoffice.gpg
    printf '%s\n' "# [anti-macet 2026-12-18] Sumber resmi OnlyOffice Desktop Editors" \
      "Types: deb" "URIs: https://download.onlyoffice.com/repo/debian" "Suites: squeeze" \
      "Components: main" "Signed-By: /usr/share/keyrings/onlyoffice.gpg" \
      > /etc/apt/sources.list.d/onlyoffice.sources
    catat "file /usr/share/keyrings/onlyoffice.gpg"
    catat "file /etc/apt/sources.list.d/onlyoffice.sources"
    SUMBER_OO=1; ok "kunci cocok ($FPR), sumber ditambahkan"
  else gagal "sidik jari kunci TIDAK cocok ($FPR); OnlyOffice dilewati"; fi
else gagal "file kunci OnlyOffice tidak ada; OnlyOffice dilewati"; fi
rm -rf "$T"

langkah "7b. apt-get update"
"${APT[@]}" update 2>&1 | tail -n 12

langkah "7c. Perekam layar, inotify-tools, font pengganti font Word"
echo "ttf-mscorefonts-installer msttcorefonts/accepted-mscorefonts-eula select true" | debconf-set-selections
info "lisensi (EULA) font Microsoft disetujui otomatis atas nama pengguna"
for paket in wf-recorder inotify-tools fonts-crosextra-carlito fonts-crosextra-caladea ttf-mscorefonts-installer; do
  if "${APT[@]}" install --no-install-recommends "$paket" > "$HASIL/apt-$paket.log" 2>&1; then
    catat "paket $paket"; ok "$paket $(dpkg-query -W -f='${Version}' "$paket" 2>/dev/null)"
  else gagal "$paket (lihat hasil/apt-$paket.log)"; tail -n 4 "$HASIL/apt-$paket.log" | sed 's/^/    /'; fi
done

langkah "7d. OnlyOffice Desktop Editors (unduhan besar, beberapa menit)"
if [ "$SUMBER_OO" = 1 ]; then
  if "${APT[@]}" install --no-install-recommends onlyoffice-desktopeditors > "$HASIL/apt-onlyoffice.log" 2>&1; then
    catat "paket onlyoffice-desktopeditors"
    ok "onlyoffice-desktopeditors $(dpkg-query -W -f='${Version}' onlyoffice-desktopeditors 2>/dev/null)"
  else gagal "OnlyOffice (lihat hasil/apt-onlyoffice.log)"; tail -n 8 "$HASIL/apt-onlyoffice.log" | sed 's/^/    /'; fi
else info "dilewati"; fi

langkah "Ringkasan"
systemctl is-active anti-macet.service earlyoom.service | paste -sd' ' | sed 's/^/  [info]  anti-macet, earlyoom: /'
fc-list | grep -ciE 'carlito|caladea|times new roman|arial' | sed 's/^/  [info]  berkas font kompatibel Word: /'
chown "$PENGGUNA:$PENGGUNA" "$LOG" "$HASIL"/apt-*.log 2>/dev/null
echo "=== SELESAI $(date '+%F %T') ==="
