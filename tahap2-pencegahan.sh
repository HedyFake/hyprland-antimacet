#!/usr/bin/env bash
# ==================================================================
#  anti-macet - Tahap 2: pencegahan. Dijalankan SEKALI sebagai root:
#      pkexec /usr/bin/bash /home/hedy/anti-macet/tahap2-pencegahan.sh
#  Disetujui pengguna pada 2026-12-18. File sistem yang diubah
#  dicadangkan dulu sebagai <file>.bak-anti-macet.
#
#  1. GRUB: libata.force=nolpm,noncq (SSD tanpa hemat daya & NCQ)
#  2. earlyoom menggantikan systemd-oomd
#  3. GPU kedua (R7 M440, PCI 0000:01:00.0) dikunci dari aplikasi
#  4. UPower: shutdown aman saat baterai 4%
#  5. smartmontools + laporan lengkap SSD (smartctl -x)
#
#  Aman dijalankan ulang: setiap langkah memeriksa keadaan dulu.
# ==================================================================
set -uo pipefail

PENGGUNA=hedy
HASIL=/home/$PENGGUNA/anti-macet/hasil
CATATAN=/var/lib/anti-macet/perubahan.txt   # dipakai uninstall.sh nanti
GAGAL=0

[ "$(id -u)" -eq 0 ] || { echo "Harus dijalankan sebagai root (pkexec)."; exit 1; }
mkdir -p "$HASIL" /var/lib/anti-macet
exec > >(tee -a "$HASIL/tahap2.log") 2>&1

ok()        { echo "  [OK] $*"; }
gagal()     { echo "  [GAGAL] $*"; GAGAL=$((GAGAL + 1)); }
catat()     { grep -qxF "$*" "$CATATAN" 2>/dev/null || echo "$*" >> "$CATATAN"; }
cadangkan() {
  local f=$1
  if [ -e "$f" ] && [ ! -e "$f.bak-anti-macet" ]; then
    cp -a "$f" "$f.bak-anti-macet" && echo "  cadangan dibuat: $f.bak-anti-macet"
  fi
}

export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=l
APT=(apt-get -y -o DPkg::Lock::Timeout=180)

echo "### anti-macet Tahap 2 - $(date '+%F %T')"

# ------------------------------------------------------------------
echo; echo "== 1. GRUB: SSD tanpa hemat daya SATA (LPM) dan tanpa NCQ =="
f=/etc/default/grub
cadangkan "$f"
if grep -q 'libata.force=' "$f"; then
  echo "  libata.force sudah ada, baris tidak diubah."
else
  sed -i -E 's/^(GRUB_CMDLINE_LINUX_DEFAULT="[^"]*)"/\1 libata.force=nolpm,noncq"/' "$f"
fi
grep '^GRUB_CMDLINE_LINUX_DEFAULT' "$f" | sed 's/^/  /'
if grep -q '^GRUB_CMDLINE_LINUX_DEFAULT=".*libata.force=nolpm,noncq' "$f"; then
  catat "grub /etc/default/grub"
  if update-grub 2>&1 | sed 's/^/  | /'; then
    n=$(grep -c 'libata.force=nolpm,noncq' /boot/grub/grub.cfg)
    if [ "$n" -gt 0 ]; then ok "update-grub selesai; $n baris boot memuat parameter baru (aktif setelah restart)"
    else gagal "grub.cfg tidak memuat libata.force"; fi
  else
    gagal "update-grub error"
  fi
else
  gagal "baris GRUB_CMDLINE_LINUX_DEFAULT tidak bisa diubah"
fi

# ------------------------------------------------------------------
echo; echo "== 2. earlyoom menggantikan systemd-oomd =="
"${APT[@]}" update 2>&1 | tail -3 | sed 's/^/  | /'
if "${APT[@]}" install earlyoom 2>&1 | tail -4 | sed 's/^/  | /' && dpkg-query -W earlyoom >/dev/null 2>&1; then
  ok "earlyoom terpasang: versi $(dpkg-query -W -f='${Version}' earlyoom)"
  catat "paket earlyoom"
  f=/etc/default/earlyoom
  cadangkan "$f"
  { grep -v '^EARLYOOM_ARGS=' "$f.bak-anti-macet" 2>/dev/null || true
    cat <<'CFG'

# [anti-macet] Saat RAM tersisa <= 5% DAN swap tersisa <= 50%, tutup aplikasi
# paling boros. Inti desktop, suara, jaringan, dan login tidak pernah ditutup.
# Tab browser diprioritaskan, karena bisa dimuat ulang.
EARLYOOM_ARGS="-r 3600 -m 5 -s 50 --avoid '^(Hyprland|Xwayland|Xorg|sddm|sddm-helper|sddm-greeter.*|kitty|waybar|swaync|hypridle|hyprlock|pipewire|pipewire-pulse|wireplumber|systemd|systemd-.*|dbus-daemon|dbus-broker.*|polkitd|xfce-polkit|NetworkManager|wpa_supplicant|earlyoom|anti-macet.*)$' --prefer '^(chrome|chromium|Web Content|Isolated Web Co)$'"
CFG
  } > "$f.tmp" && mv "$f.tmp" "$f"
  systemctl enable earlyoom >/dev/null 2>&1
  systemctl restart earlyoom
  sleep 2
  if systemctl is-active --quiet earlyoom; then
    ok "earlyoom aktif"
    journalctl -u earlyoom -b -n 15 --no-pager -o cat | grep -iE 'avoid|prefer|sending SIG|mem total|min:' | sed 's/^/  | /'
    systemctl disable --now systemd-oomd.socket systemd-oomd.service >/dev/null 2>&1
    systemctl mask systemd-oomd.socket systemd-oomd.service >/dev/null 2>&1
    catat "mask systemd-oomd"
    echo "  systemd-oomd sekarang: $(systemctl is-active systemd-oomd.service 2>&1) / $(systemctl is-enabled systemd-oomd.service 2>&1)"
  else
    gagal "earlyoom tidak aktif; systemd-oomd TIDAK dimatikan supaya tetap ada pelindung"
    journalctl -u earlyoom -b -n 10 --no-pager -o cat | sed 's/^/  | /'
  fi
else
  gagal "instal earlyoom; systemd-oomd tetap dibiarkan aktif"
fi

# ------------------------------------------------------------------
echo; echo "== 3. Kunci GPU kedua (R7 M440) dari aplikasi =="
D=/sys/bus/pci/devices/0000:01:00.0
I=/sys/bus/pci/devices/0000:00:01.0
if [ "$(cat $D/vendor 2>/dev/null)" = 0x1002 ] && [ "$(cat $D/device 2>/dev/null)" = 0x6900 ] \
   && [ "$(cat $I/boot_vga 2>/dev/null)" = 1 ]; then
  f=/etc/udev/rules.d/72-anti-macet-gpu-kedua.rules
  cat > "$f" <<'RULE'
# [anti-macet] GPU kedua (AMD Topaz R7 M440, PCI 0000:01:00.0) tidak tersambung ke
# layar dan kadang "copot" saat dibangunkan. Node-nya hanya boleh dibuka root, supaya
# aplikasi (Chrome, Vulkan/GTK4, dll.) tidak membangunkannya. GPU utama tidak disentuh.
# Nomor 72: sesudah 70-uaccess.rules memberi tag, sebelum 73-seat-late.rules memakainya.
# Membatalkan: hapus file ini, lalu restart.
SUBSYSTEM=="drm", KERNEL=="card[0-9]*|renderD[0-9]*", KERNELS=="0000:01:00.0", OWNER="root", GROUP="root", MODE="0600", TAG-="uaccess"
RULE
  catat "file $f"
  udevadm control --reload-rules
  for n in "$D"/drm/card[0-9]* "$D"/drm/renderD[0-9]*; do
    [ -e "$n" ] || continue
    udevadm trigger --action=change "$n"
  done
  udevadm settle -t 10
  for n in "$D"/drm/card[0-9]* "$D"/drm/renderD[0-9]*; do
    [ -e "$n" ] || continue
    dev=/dev/dri/$(basename "$n")
    echo "  setelah aturan udev: $(stat -c '%A %U:%G' "$dev") $dev"
    setfacl -b "$dev" 2>/dev/null          # buang izin ACL lama dari sesi login
    chown root:root "$dev"; chmod 0600 "$dev"
    if runuser -u "$PENGGUNA" -- test -r "$dev"; then gagal "$PENGGUNA masih bisa membuka $dev"
    else ok "$dev terkunci ($(stat -c '%A %U:%G' "$dev")), $PENGGUNA tidak bisa membukanya"; fi
  done
  igpu=$(readlink -f /dev/dri/by-path/pci-0000:00:01.0-render)
  echo "  GPU utama: $(stat -c '%A %U:%G' "$igpu") $igpu"
  runuser -u "$PENGGUNA" -- test -r "$igpu" && ok "GPU utama tetap bisa dipakai $PENGGUNA" \
    || gagal "GPU utama tidak bisa dibuka $PENGGUNA (seharusnya bisa!)"
else
  gagal "identitas GPU tidak sesuai dugaan; aturan udev TIDAK dibuat"
fi

# ------------------------------------------------------------------
echo; echo "== 4. UPower: shutdown aman saat baterai kritis =="
f=/etc/UPower/UPower.conf.d/90-anti-macet.conf
cat > "$f" <<'CFG'
# [anti-macet] HybridSleep tidak bisa jalan di laptop ini (Secure Boot + swap kecil),
# sehingga laptop mati mendadak saat baterai habis. Ganti dengan shutdown biasa.
[UPower]
PercentageLow=15.0
PercentageCritical=7.0
PercentageAction=4.0
CriticalPowerAction=PowerOff
CFG
catat "file $f"
systemctl restart upower
sleep 2
aksi=$(busctl call org.freedesktop.UPower /org/freedesktop/UPower org.freedesktop.UPower GetCriticalAction 2>&1)
echo "  aksi baterai kritis menurut UPower: $aksi"
case "$aksi" in *PowerOff*) ok "laptop akan shutdown sendiri saat baterai 4%";; *) gagal "UPower belum memakai PowerOff";; esac

# ------------------------------------------------------------------
echo; echo "== 5. smartmontools + laporan lengkap SSD =="
if "${APT[@]}" install --no-install-recommends smartmontools 2>&1 | tail -3 | sed 's/^/  | /' && command -v smartctl >/dev/null; then
  catat "paket smartmontools"
  smartctl -x /dev/sda > "$HASIL/smartctl-x.txt" 2>&1
  rc=$?
  ok "laporan disimpan: $HASIL/smartctl-x.txt (kode keluar smartctl: $rc)"
  smartctl -H /dev/sda | grep -iE 'overall-health|result' | sed 's/^/  | /'
else
  gagal "instal smartmontools"
fi

# ------------------------------------------------------------------
chown -R "$PENGGUNA:$PENGGUNA" "$HASIL"
echo; echo "### Selesai $(date '+%T'). Langkah gagal: $GAGAL"
echo "### Daftar perubahan (untuk uninstall.sh): $CATATAN"
sed 's/^/  - /' "$CATATAN"
