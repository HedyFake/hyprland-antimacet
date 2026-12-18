#!/usr/bin/env bash
# =============================================================================
# anti-macet — Gelombang 1 (dijalankan SEKALI sebagai root lewat pkexec)
#   1. Perlindungan SSD langsung aktif (tanpa restart): LPM SATA -> max_performance,
#      antrean NCQ -> 1. Hilang saat restart; setelah itu GRUB libata.force yang menjaga.
#   2. SysRq 244 (tombol darurat Alt+PrtSc+huruf) lewat /etc/sysctl.d.
#   3. Tes baca mandiri SSD: selektif di dua area yang dulu error, lalu tes penuh.
#      Hanya membaca. Dihentikan otomatis kalau muncul error ata baru.
# Tidak ada fsck, mkfs, dd, parted, wipefs, remount, atau restart di sini.
# =============================================================================
set -u
PENGGUNA=hedy
HASIL=/home/$PENGGUNA/anti-macet/hasil
LOG=$HASIL/gelombang1.log
MANIFEST=/var/lib/anti-macet/perubahan.txt
mkdir -p "$HASIL" /var/lib/anti-macet
exec > >(tee -a "$LOG") 2>&1

ok()    { echo "  [OK]    $*"; }
gagal() { echo "  [GAGAL] $*"; }
info()  { echo "  [info]  $*"; }
catat() { grep -qxF "$*" "$MANIFEST" 2>/dev/null || echo "$*" >> "$MANIFEST"; }

echo "=== Gelombang 1 anti-macet: $(date '+%F %T') ==="
[ "$(id -u)" = 0 ] || { echo "Harus root (pkexec)."; exit 1; }

# --- Cari disk sistem dan port ata-nya (dibaca dari /sys, bukan ditebak) -------
SRC=$(findmnt -no SOURCE /)
DISK=$(lsblk -no PKNAME "$SRC" 2>/dev/null | head -1)
DEVPATH=$(readlink -f "/sys/block/$DISK/device" 2>/dev/null)
ATA=$(echo "$DEVPATH" | grep -oE '/ata[0-9]+/' | tr -d /)
HOST=$(echo "$DEVPATH" | grep -oE '/host[0-9]+/' | tr -d / | head -1)
echo "Disk sistem: $SRC -> $DISK, port $ATA, $HOST"
if [ -z "$DISK" ] || [ -z "$ATA" ] || [ -z "$HOST" ]; then
  gagal "tidak bisa memastikan disk/port; langkah 1 dan 3 dilewati"; DISK=""
fi

# Jumlah baris log kernel sekarang, untuk mendeteksi error BARU selama tes.
awal_dmesg=$(dmesg | wc -l)
error_ata_baru() {
  dmesg | tail -n +"$((awal_dmesg + 1))" \
    | grep -E "$ATA(\.[0-9]+)?: .*(exception|failed command|hard resetting|illegal qc_active|giving up|COMRESET|SError)|I/O error, dev $DISK" \
    | head -5
}

# --- Langkah 1: perlindungan SSD langsung aktif -------------------------------
echo; echo "== Langkah 1: perlindungan SSD tanpa restart =="
if [ -n "$DISK" ]; then
  LPM=/sys/class/scsi_host/$HOST/link_power_management_policy
  QD=/sys/block/$DISK/device/queue_depth
  info "sebelum: LPM=$(cat "$LPM" 2>/dev/null)  queue_depth=$(cat "$QD")"
  echo max_performance > "$LPM" 2>/dev/null || gagal "gagal menulis $LPM"
  echo 1 > "$QD" 2>/dev/null || gagal "gagal menulis $QD"
  sleep 2
  l=$(cat "$LPM" 2>/dev/null); q=$(cat "$QD")
  info "sesudah: LPM=$l  queue_depth=$q"
  [ "$l" = max_performance ] && ok "hemat daya SATA dimatikan" || gagal "LPM masih $l"
  [ "$q" = 1 ] && ok "NCQ dimatikan (antrean 1)" || gagal "queue_depth masih $q"
  e=$(error_ata_baru); [ -z "$e" ] && ok "tidak ada error ata setelah perubahan" || { gagal "error ata muncul:"; echo "$e"; }
fi

# --- Langkah 2: SysRq 244 ------------------------------------------------------
echo; echo "== Langkah 2: SysRq =="
F=/etc/sysctl.d/90-anti-macet-sysrq.conf
info "sebelum: kernel.sysrq=$(cat /proc/sys/kernel/sysrq)"
cat > "$F" <<'CONF'
# [anti-macet 2026-12-18] Tombol darurat SysRq (tahan Alt+PrtSc, tekan huruf).
# 244 = 4 (R: ambil alih keyboard) + 16 (S: simpan data) + 32 (U: kunci disk)
#     + 64 (E/I/F: tutup proses) + 128 (B/O: restart/matikan). Bawaan Ubuntu: 176.
# Hapus file ini untuk kembali ke bawaan.
kernel.sysrq = 244
CONF
chmod 644 "$F"
sysctl -q -p "$F"
v=$(cat /proc/sys/kernel/sysrq)
[ "$v" = 244 ] && ok "kernel.sysrq = 244 (aktif sekarang dan setiap boot)" || gagal "kernel.sysrq = $v"
catat "file $F"

# --- Langkah 3: tes baca mandiri SSD ------------------------------------------
echo; echo "== Langkah 3: tes baca mandiri SSD =="
LAPORAN=$HASIL/ssd-tes-mandiri.txt
tunggu_tes() {   # $1 = batas detik
  local batas=$1 t=0 st
  while [ $t -lt "$batas" ]; do
    sleep 5; t=$((t + 5))
    e=$(error_ata_baru)
    if [ -n "$e" ]; then
      gagal "error ata BARU selama tes — tes dihentikan:"; echo "$e"
      smartctl -X "/dev/$DISK" >/dev/null 2>&1
      return 2
    fi
    st=$(smartctl -c "/dev/$DISK" 2>/dev/null | grep -A1 'Self-test execution status' | tr -s ' \t\n' ' ')
    case "$st" in
      *"in progress"*) [ $((t % 30)) = 0 ] && info "masih berjalan ($t detik): $(echo "$st" | grep -oE '[0-9]+% of test remaining')" ;;
      *) info "selesai setelah ±$t detik"; return 0 ;;
    esac
  done
  info "belum selesai setelah $batas detik; dibiarkan berjalan di dalam SSD (tidak berbahaya)"
  return 1
}
if [ -n "$DISK" ] && command -v smartctl >/dev/null; then
  {
    echo "Tes baca mandiri SSD — $(date '+%F %T')"
    echo "Disk: /dev/$DISK ($(cat /sys/block/$DISK/device/model 2>/dev/null))"
  } > "$LAPORAN"
  if smartctl -c "/dev/$DISK" | grep -A1 'Self-test execution status' | grep -q 'in progress'; then
    info "ada tes lain yang sedang berjalan; tunggu dulu"; tunggu_tes 300
  fi
  info "tes selektif: LBA 213800000-213820000 dan 1569220000-1569240000 (area error lama)"
  smartctl -t select,213800000-213820000 -t select,1569220000-1569240000 "/dev/$DISK" | grep -E 'Testing has begun|Please wait|SPAN|Can.t|failed|not supported' | head -6
  tunggu_tes 600; r1=$?
  if [ $r1 -ne 2 ]; then
    info "tes penuh (extended); pabrik menyebut ±2 menit"
    smartctl -t long "/dev/$DISK" | grep -E 'Testing has begun|Please wait|Can.t|failed' | head -3
    tunggu_tes 900
  fi
  {
    echo; echo "== Log tes mandiri =="; smartctl -l selftest "/dev/$DISK" | sed -n '/SMART Self-test log/,$p'
    echo; echo "== Log tes selektif =="; smartctl -l selective "/dev/$DISK" | sed -n '/SMART Selective self-test log/,$p'
    echo; echo "== Statistik perangkat (perbandingan) =="
    smartctl -l devstat "/dev/$DISK" | grep -E 'Uncorrectable|Resets Between|Hardware Resets|CRC|Power-on Hours|Logical Sectors (Read|Written)|Percentage Used'
    echo; echo "== Jumlah error di log error SMART =="; smartctl -l error "/dev/$DISK" | grep -E 'Error Count|No Errors' | head -2
    echo; echo "== Error ata baru di log kernel selama gelombang ini =="; e=$(error_ata_baru); echo "${e:-(tidak ada)}"
  } >> "$LAPORAN" 2>&1
  sed -n '/== Log tes mandiri ==/,/== Statistik/p' "$LAPORAN" | grep -E '^# ?[0-9]|Num|Selective|SPAN|^ +[0-9]' | head -12
  grep -A8 '== Statistik' "$LAPORAN" | tail -n +2
  ok "laporan lengkap: $LAPORAN"
else
  gagal "smartctl tidak ada atau disk tidak jelas; tes dilewati"
fi

chown -R "$PENGGUNA:$PENGGUNA" "$HASIL"
echo; echo "=== Gelombang 1 selesai: $(date '+%F %T') ==="
