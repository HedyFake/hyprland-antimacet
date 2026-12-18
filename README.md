# Panduan anti-macet — kalau terjadi A, lakukan B

| Kalau terjadi… | Lakukan… |
|---|---|
| Aplikasi macet, lambat, atau tidak merespons | Tekan **Super+R** (atau klik **↻** di bar atas). Pilih aplikasinya, lalu **Tutup**. Aplikasi yang beku diberi tanda merah. |
| Bar atas hilang atau tampilan kacau | **Super+R**, lalu pilih **Segarkan tampilan saja**. |
| Layar beku, mouse masih bergerak | **Super+R**. Kalau tidak muncul, ikuti baris berikut. |
| Layar dan mouse beku total | **Ctrl+Alt+F3**, login (nama `hedy` + kata sandi), ketik `segarkan`. Kembali ke desktop: **Ctrl+Alt+F2**. |
| Di TTY, perintah `segarkan` tidak mau terbuka (disk bermasalah) | Ketik `python3 /run/anti-macet/segarkan`. Salinan ini ada di RAM. |
| Ctrl+Alt+F3 pun tidak bereaksi | Pakai **tombol darurat** di bawah. |
| Notifikasi **"SSD TERPUTUS"** atau **"Disk TERKUNCI baca-saja"** | **Jangan restart dulu.** Colok flashdisk, tekan Super+R → menu darurat: **Cadangkan folder rumah ke flashdisk** → **Salin log ke flashdisk** → baru **Restart**. |
| Notifikasi **"RAM hampir penuh"** | Tutup tab Chrome yang tidak dipakai. Super+R menunjukkan aplikasi yang paling boros. |
| Terminal mengeluh riwayat zsh rusak | Ketik `segarkan --perbaiki-zsh`. File lama disimpan, tidak dihapus. |
| Ingin tampilan lebih ringan (tanpa animasi atau blur) | **Super+Shift+R**, atau klik kanan **↻**. Tekan lagi untuk mematikan. |
| Mengunci layar | **Ctrl+Alt+L** |
| WhatsApp | Klik **ikon hijau** di bar atas; klik lagi untuk menyembunyikan. Jangan tutup dengan ✕, nanti harus memuat ulang. |
| Merekam layar | Menu aplikasi → **Perekam Layar**. Untuk berhenti, klik **● REKAM** di bar atas. Hasilnya MP4 di folder `Video/Rekaman`. Perekaman memakai GPU, jadi beban CPU-nya hanya sekitar 10%. |
| Suara mikrofon kemresek | Volume mic sekitar **20%**. Arahkan mouse ke ikon speaker, lalu gulir di ikon mic (0–100%). Klik kanan ikon mic untuk penggeser. Di atas 20% suara mulai pecah. Mic bawaan laptop ini memang **berdesis** walau volumenya kecil. Untuk rekaman penting, pakai earphone/headset ber-mic. |

## Tombol darurat (SysRq) — hanya kalau benar-benar beku
Tahan **Alt + PrtSc** (kalau tidak bereaksi: **Alt + Fn + PrtSc**), lalu tekan satu huruf:
- **F**: menutup paksa satu program yang paling boros RAM. Coba ini dulu.
- **R**, lalu **Ctrl+Alt+F3**: merebut kembali keyboard, lalu pindah ke TTY.
- **Restart aman**: tekan **R E I S U B** pelan-pelan, **2–3 detik per huruf**. Langkah S dan U menyimpan dan mengamankan disk sebelum B me-restart.
- **Jangan pernah tekan K**: semua program di layar ikut tertutup tanpa menyimpan.

## Yang diubah oleh anti-macet
- Layar tidak pernah mati atau tidur sendiri. Menutup layar laptop tetap membuatnya tidur (suspend).
- Dock bawah dihapus permanen, juga saat layout Waybar diganti.
- GPU kedua (R7 M440) dikunci karena dulu sering terputus dan membuat macet. GPU utama tetap dipakai.
- SSD: mode hemat daya SATA dan antrean NCQ dimatikan (`libata.force=nolpm,noncq`) supaya SSD tidak terputus.
- **earlyoom** menutup tab Chrome lebih dulu bila RAM hampir habis. Hyprland, terminal, dan login dilindungi.
- **Pengawas anti-macet** berjalan sejak boot dan memberi notifikasi bila ada masalah SSD, GPU, RAM, atau suhu.
- Baterai 4%: laptop mati sendiri dengan aman (data tidak rusak).
- Mikrofon bawaan 20%, dan Chrome/WhatsApp tidak boleh menaikkannya sendiri (untuk Chrome berlaku setelah Chrome ditutup total lalu dibuka lagi).
- OnlyOffice memakai tema Terang yang mirip Word. Font pengganti Calibri/Cambria serta font Microsoft sudah terpasang.

## Status SSD (jujur)
Tes baca penuh SMART **lulus tanpa error** (Desember 2026, 1451 jam pakai), dan sejak instal ulang tidak ada error baru. Namun SSD ini pernah mencatat **5356 sektor tidak terbaca** dan ribuan reset. **Masih bisa dipakai untuk sementara.** Rutinlah **mencadangkan** file penting dan **rencanakan mengganti SSD**.

## Mengembalikan semuanya
Ketik `~/anti-macet/uninstall.sh` di terminal. Skrip itu memulihkan semua salinan `.bak-anti-macet`, lalu meminta kata sandi. Data Anda tidak dihapus.
