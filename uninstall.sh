#!/usr/bin/env bash
# =============================================================================
#  anti-macet — UNINSTALL: kembalikan laptop seperti sebelum anti-macet
#  • Memulihkan setiap file dari salinannya (*.bak-anti-macet).
#  • Menghapus file dan layanan buatan anti-macet (daftar sistem:
#    /var/lib/anti-macet/perubahan.txt).
#  • TIDAK menghapus data Anda. Rekaman video tetap. Profil WhatsApp dan paket
#    yang dipasang hanya dihapus bila Anda menjawab "y".
#  • Tidak me-restart otomatis.
#  Jalankan dari terminal:  ~/anti-macet/uninstall.sh
# =============================================================================
set -u
PENGGUNA=hedy
RUMAH=/home/$PENGGUNA
MANIFEST=/var/lib/anti-macet/perubahan.txt
DIRI=$(readlink -f "$0")

tanya() {   # tanya "pertanyaan" -> 0 bila y
  local j; read -r -p "$1 [y/N] " j </dev/tty || return 1
  [ "${j,,}" = y ] || [ "${j,,}" = ya ]
}

# ============================ BAGIAN SISTEM (root) ===========================
if [ "${1:-}" = --sistem ]; then
  [ "$(id -u)" = 0 ] || { echo "Bagian sistem harus root."; exit 1; }
  HAPUS_PAKET=${2:-0}
  export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
  echo "== Bagian sistem =="
  systemctl disable --now anti-macet.service 2>/dev/null && echo "  layanan anti-macet dimatikan"
  rm -f /etc/systemd/system/anti-macet.service && systemctl daemon-reload
  rm -rf /usr/local/lib/anti-macet /run/anti-macet
  rm -f /usr/local/bin/segarkan /etc/smartmontools/run.d/50-anti-macet
  # Pulihkan file sistem yang diubah (salinan dikembalikan, lalu dihapus)
  for b in /etc/default/grub.bak-anti-macet /etc/default/earlyoom.bak-anti-macet; do
    [ -e "$b" ] && mv -f "$b" "${b%.bak-anti-macet}" && echo "  dipulihkan: ${b%.bak-anti-macet}"
  done
  update-grub >/dev/null 2>&1 && echo "  GRUB diperbarui (libata.force hilang setelah restart)"
  rm -f /etc/udev/rules.d/72-anti-macet-gpu-kedua.rules && udevadm control --reload-rules
  echo "  kunci GPU kedua dilepas (berlaku setelah restart)"
  rm -f /etc/UPower/UPower.conf.d/90-anti-macet.conf && systemctl try-restart upower.service
  rm -f /etc/sysctl.d/90-anti-macet-sysrq.conf && sysctl --system >/dev/null 2>&1
  echo "  SysRq kembali ke bawaan: $(sysctl -n kernel.sysrq)"
  B=/usr/local/bin/nwg-dock-hyprland
  [ -e "$B.bak-anti-macet" ] && mv -f "$B.bak-anti-macet" "$B" && chmod 755 "$B" && echo "  program dock dikembalikan"
  systemctl unmask systemd-oomd.socket systemd-oomd.service >/dev/null 2>&1
  if [ "$HAPUS_PAKET" = 1 ]; then
    mapfile -t PAKET < <(awk '$1=="paket"{print $2}' "$MANIFEST" 2>/dev/null)
    if [ "${#PAKET[@]}" -gt 0 ]; then
      echo "  Paket yang dipasang anti-macet: ${PAKET[*]}"
      echo "  apt akan menampilkan daftar yang dihapus; periksa dulu sebelum menjawab."
      apt-get purge "${PAKET[@]}"
    fi
    rm -f /etc/apt/sources.list.d/onlyoffice.sources /usr/share/keyrings/onlyoffice.gpg
    systemctl enable --now systemd-oomd.socket systemd-oomd.service >/dev/null 2>&1 \
      && echo "  systemd-oomd (bawaan Ubuntu) aktif lagi"
  else
    systemctl restart earlyoom.service 2>/dev/null
    echo "  paket tetap terpasang; earlyoom memakai pengaturan aslinya."
    echo "  systemd-oomd tidak lagi diblokir; nyalakan bila earlyoom dihapus:"
    echo "    sudo systemctl enable --now systemd-oomd.socket systemd-oomd.service"
  fi
  rm -rf /var/lib/anti-macet
  echo "  (log lama tetap disimpan di /var/log/anti-macet)"
  exit 0
fi

# =========================== BAGIAN PENGGUNA (hedy) ==========================
[ "$(id -u)" != 0 ] || { echo "Jalankan sebagai pengguna biasa (tanpa sudo); kata sandi diminta nanti."; exit 1; }
cat <<'TEKS'
Uninstall anti-macet akan:
  - memulihkan pengaturan Hyprland, Waybar, hypridle, Dock.sh dari salinannya
  - menghapus Segarkan, pengawas anti-macet, WhatsApp-toggle, Perekam Layar,
    mode ringan, Super+R, dan tombol di bar atas
  - memulihkan GRUB, earlyoom, aturan GPU kedua, SysRq, UPower, dock (perlu kata sandi)
  - TIDAK menghapus rekaman video, dokumen, atau data lain
Setelah selesai, restart laptop sendiri agar semuanya kembali seperti semula.
TEKS
tanya "Lanjutkan uninstall?" || { echo "Dibatalkan."; exit 0; }
HAPUS_PAKET=0
tanya "Hapus juga paket yang dipasang anti-macet (earlyoom, smartmontools, wf-recorder, inotify-tools, font, OnlyOffice)?" && HAPUS_PAKET=1
HAPUS_WA=0
tanya "Hapus profil WhatsApp di laptop ini (Anda harus scan QR lagi nanti)?" && HAPUS_WA=1

echo "== Bagian pengguna =="
while IFS= read -r -d '' b; do
  mv -f "$b" "${b%.bak-anti-macet}" && echo "  dipulihkan: ${b#"$RUMAH"/}"
done < <(find "$RUMAH/.config" "$RUMAH/.local" -name '*.bak-anti-macet' -print0 2>/dev/null)
rm -f "$RUMAH/.local/bin/whatsapp-toggle" "$RUMAH/.local/bin/perekam-layar" "$RUMAH/.local/bin/segarkan-gui" \
      "$RUMAH/.config/hypr/UserScripts/ModeRingan.sh"
rm -f "$RUMAH/.local/share/applications/"{perekam-layar,whatsapp-anti-macet,segarkan,google-chrome}.desktop
rm -f "$RUMAH/.local/share/icons/hicolor/scalable/apps/"anti-macet-*.svg
rm -rf "$RUMAH/.local/state/anti-macet" "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/anti-macet" \
       "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/perekam-layar"
update-desktop-database -q "$RUMAH/.local/share/applications" 2>/dev/null
for u in localsearch-3.service localsearch-control-3.service localsearch-writeback-3.service; do
  [ "$(systemctl --user is-enabled "$u" 2>/dev/null)" = masked ] && systemctl --user unmask "$u" && echo "  $u tidak diblokir lagi"
done
if [ "$HAPUS_WA" = 1 ]; then
  pkill -f -- "--user-data-dir=$RUMAH/.local/share/anti-macet/whatsapp-chrome" 2>/dev/null; sleep 1
  rm -rf "$RUMAH/.local/share/anti-macet/whatsapp-chrome" && echo "  profil WhatsApp dihapus"
else
  echo "  profil WhatsApp disimpan: ~/.local/share/anti-macet/whatsapp-chrome"
fi
rmdir "$RUMAH/.local/share/anti-macet" 2>/dev/null
hyprctl reload >/dev/null 2>&1
systemctl --user restart hypridle.service 2>/dev/null
pkill -USR2 -x waybar 2>/dev/null
echo "  Hyprland, hypridle, dan Waybar dimuat ulang"

echo; echo "Sekarang bagian sistem; dialog kata sandi akan muncul."
pkexec "$DIRI" --sistem "$HAPUS_PAKET" || echo "Bagian sistem gagal/dibatalkan. Ulangi: pkexec $DIRI --sistem $HAPUS_PAKET"
echo
echo "Selesai. Volume mikrofon tidak diubah (atur sendiri lewat ikon mic di bar)."
echo "Silakan RESTART laptop sendiri agar GRUB dan aturan GPU kembali seperti semula."
