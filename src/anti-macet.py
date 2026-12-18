#!/usr/bin/python3 -I
# -*- coding: utf-8 -*-
# =============================================================================
#  anti-macet — pengawas ringan untuk laptop ini (layanan systemd, root)
#
#  - Membaca log kernel LANGSUNG dari /dev/kmsg. Tidak ada polling per detik:
#    proses tidur sampai kernel menulis pesan baru (cek ringan tiap 30 detik
#    hanya untuk RAM, baterai, dan status SSD dari /proc dan /sys).
#  - Notifikasi desktop untuk: SSD (illegal qc_active, hard resetting link,
#    giving up, I/O error, read-only), GPU amdgpu timeout/reset, kernel
#    Oops/BUG/hang, RAM hampir penuh (pemicu PSI), suhu, baterai lemah, dan
#    peringatan smartd.
#  - Notifikasi dari jenis yang sama paling sering 1x per 5 menit (kecuali
#    kejadiannya lebih parah dari yang terakhir dikirim).
#  - Log di /run/anti-macet (RAM). Disalin ke /var/log/anti-macet hanya saat
#    disk normal. Memori proses dikunci di RAM (mlockall) sejak boot.
#  - Notifikasi dikirim oleh proses anak yang berjalan sebagai pengguna biasa.
#  Uji aman: --uji FILE (baris log palsu), --uji-ram PERSEN, --uji-baterai PERSEN.
# =============================================================================
import ctypes
import errno
import glob
import json
import os
import pwd
import queue
import re
import select
import shutil
import signal
import subprocess
import sys
import threading
import time
from collections import deque

VERSI = "1.0 (2026-12-18)"
SEGARKAN = "/usr/local/bin/segarkan"
JEDA_CEK = 30            # detik, cek ringan berkala
BATAS_LOG_RUN = 1 << 20  # 1 MB log di RAM


def arg(nama, bawaan=None):
    if nama in sys.argv:
        i = sys.argv.index(nama)
        if i + 1 < len(sys.argv):
            return sys.argv[i + 1]
    return bawaan


ANAK = "--anak-notif" in sys.argv
UJI = arg("--uji")
PENGGUNA = arg("--pengguna", "hedy")
RUN = arg("--run-dir") or ("/run/anti-macet" if not UJI else
                           os.path.join(os.environ.get("XDG_RUNTIME_DIR", "/tmp"), "anti-macet-uji", "run"))
LOGDISK = arg("--log-disk") or ("/var/log/anti-macet" if not UJI else os.path.join(RUN, "disk"))
JEDA_DEDUP = float(arg("--dedupe-detik", "300"))
UJI_RAM = arg("--uji-ram")
UJI_BAT = arg("--uji-baterai")
AWALAN = "[UJI] " if UJI else ""

libc = ctypes.CDLL(None, use_errno=True)
PR_SET_PDEATHSIG, PR_SET_NAME = 1, 15
MCL_CURRENT, MCL_FUTURE, MCL_ONFAULT = 1, 2, 4


def beri_nama(nama):
    libc.prctl(PR_SET_NAME, ctypes.c_char_p(nama.encode()[:15]), 0, 0, 0)


def kunci_memori(flag):
    if libc.mlockall(flag) == 0:
        return "ya"
    return "tidak (" + os.strerror(ctypes.get_errno()) + ")"


# =============================================================================
#  Proses anak: kirim notifikasi ke sesi pengguna lewat D-Bus (Gio)
# =============================================================================
def anak_notif():
    beri_nama("anti-macet-ntf")
    libc.prctl(PR_SET_PDEATHSIG, signal.SIGTERM, 0, 0, 0)
    uid = os.getuid()
    soket = f"/run/user/{uid}/bus"
    import gi
    gi.require_version("Gio", "2.0")
    from gi.repository import Gio, GLib
    simpan = {"c": None}

    def sambung():
        if not os.path.exists(soket):
            return None
        try:
            c = Gio.DBusConnection.new_for_address_sync(
                "unix:path=" + soket,
                Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT |
                Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
            c.set_exit_on_close(False)
            return c
        except GLib.Error:
            return None

    def kirim(n):
        for _ in range(2):
            c = simpan["c"]
            if c is None or c.is_closed():
                c = simpan["c"] = sambung()
            if c is None:
                return False
            try:
                urg = {"kritis": 2, "peringatan": 1}.get(n.get("tingkat"), 0)
                petunjuk = {"urgency": GLib.Variant("y", urg)}
                c.call_sync("org.freedesktop.Notifications", "/org/freedesktop/Notifications",
                            "org.freedesktop.Notifications", "Notify",
                            GLib.Variant("(susssasa{sv}i)", (
                                "Anti-macet", 0, n.get("ikon", "dialog-warning"), n["judul"],
                                n["pesan"], [], petunjuk, -1)),
                            GLib.VariantType("(u)"), Gio.DBusCallFlags.NONE, 5000, None)
                return True
            except GLib.Error:
                simpan["c"] = None
        return False

    # Pemanasan: sambung sekali supaya kode D-Bus sudah termuat, lalu kunci di RAM.
    simpan["c"] = sambung()
    if simpan["c"] is not None:
        try:
            simpan["c"].call_sync("org.freedesktop.DBus", "/org/freedesktop/DBus",
                                  "org.freedesktop.DBus", "GetId", None, None,
                                  Gio.DBusCallFlags.NONE, 3000, None)
        except GLib.Error:
            pass
    kunci_memori(MCL_CURRENT | MCL_FUTURE | MCL_ONFAULT)

    antre = deque(maxlen=30)          # notifikasi yang menunggu sesi desktop siap
    sisa = b""
    fd = sys.stdin.fileno()
    while True:
        siap, _, _ = select.select([fd], [], [], 30 if antre else None)
        if siap:
            data = os.read(fd, 65536)
            if not data:
                return 0              # induk berhenti
            sisa += data
            while b"\n" in sisa:
                baris, sisa = sisa.split(b"\n", 1)
                try:
                    antre.append(json.loads(baris))
                except ValueError:
                    pass
        while antre:
            if not kirim(antre[0]):
                break
            antre.popleft()


# =============================================================================
#  Proses induk (root): baca kmsg, PSI, cek berkala
# =============================================================================
class Pengawas:
    def __init__(self):
        self.disk, self.ata = self.disk_dan_ata()
        self.aturan = self.buat_aturan()
        self.status = {}
        self.dedup = {}
        self.tertunda = []            # baris log yang belum disalin ke disk
        self.seq = -1
        self.anak = None
        self.anak_mulai = 0.0
        self.smartd_posisi = 0
        self.antre_disk = queue.Queue()
        self.boot_id = open("/proc/sys/kernel/random/boot_id").read().strip()
        self.root = os.geteuid() == 0
        try:
            self.pw = pwd.getpwnam(PENGGUNA)
        except KeyError:
            self.pw = pwd.getpwuid(os.getuid())

    # ---------- lingkungan ----------
    @staticmethod
    def disk_dan_ata():
        disk = "sda"
        try:
            with open("/proc/self/mountinfo") as f:
                for ln in f:
                    b = ln.split()
                    if b[4] == "/":
                        nyata = os.path.realpath(f"/sys/dev/block/{b[2]}")
                        if os.path.exists(os.path.join(nyata, "partition")):
                            nyata = os.path.dirname(nyata)
                        disk = os.path.basename(nyata)
                        break
        except OSError:
            pass
        m = re.search(r"/(ata\d+)/", os.path.realpath(f"/sys/block/{disk}/device"))
        return disk, (m.group(1) if m else None)

    def buat_aturan(self):
        A = re.escape(self.ata) if self.ata else r"ata\d+"
        D = re.escape(self.disk)
        R = []

        def a(kat, peringkat, pola, judul, pesan, ikon="dialog-warning"):
            R.append((kat, peringkat, re.compile(pola), judul, pesan, ikon))

        simpan = ("Simpan pekerjaan sekarang. Kalau terulang, cadangkan file penting: "
                  "Super+R → Menu darurat → Cadangkan ke flashdisk.")
        # Urutan penting: yang paling spesifik/parah lebih dulu.
        a("uji", 1, r"^anti-macet-uji:", "Uji jalur notifikasi",
          "Pengawas anti-macet bekerja: pesan uji dari log kernel sampai ke layar.", "dialog-information")
        a("disk", 3, rf"\b{A}(\.\d+)?: .*(EH pending after \d+ tries, giving up|giving up)",
          "SSD TERPUTUS",
          "Sistem menyerah menghubungi SSD; file tidak bisa disimpan lagi. Catat apa yang sedang "
          "dikerjakan, lalu restart aman: tahan Alt+PrtSc, tekan R E I S U B perlahan.", "drive-harddisk")
        a("disk", 3, rf"EXT4-fs \({D}\d*\): Remounting filesystem read-only|"
                     rf"Aborting journal on device {D}|EXT4-fs error \(device {D}\d*\)",
          "Disk TERKUNCI baca-saja",
          "Sistem file mengunci diri supaya data tidak rusak. Jangan paksa membuka kuncinya. "
          "Buka Super+R → Menu darurat → Cadangkan ke flashdisk, lalu restart.", "drive-harddisk")
        a("disk", 2, rf"\b{A}(\.\d+)?: .*illegal qc_active transition",
          "SSD: perintah kacau (qc_active)",
          "Pengendali SATA melaporkan perintah SSD yang kacau — tanda awal SSD bisa terputus. " + simpan,
          "drive-harddisk")
        a("disk", 2, rf"\b{A}(\.\d+)?: hard resetting link",
          "SSD: sambungan di-reset paksa", "Sambungan ke SSD baru saja di-reset. " + simpan, "drive-harddisk")
        a("disk", 2, rf"I/O error, dev {D}\b|Buffer I/O error on dev {D}|"
                     rf"\[{D}\] .*(Medium Error|Unrecovered read error|FAILED Result)",
          "SSD: gagal baca/tulis (I/O error)",
          "Ada data yang gagal dibaca/ditulis di SSD. Cadangkan file penting sekarang.", "drive-harddisk")
        a("disk", 1, rf"\b{A}(\.\d+)?: .*(exception Emask|failed command|COMRESET failed|SError:|"
                     rf"link is slow to respond|SATA link down)",
          "SSD: error SATA", "Pengendali SATA mencatat error pada SSD. " + simpan, "drive-harddisk")
        a("gpu", 2, r"amdgpu.*(ring \S+ timeout|GPU reset|gpu reset|Fence fallback timer expired|"
                    r"job timed ?out|\*ERROR\*.*(timeout|hang|IB test failed))|amdgpu_job_timedout",
          "GPU: tugas macet (timeout)",
          "GPU melaporkan tugas yang macet. Kalau layar tersendat: Super+R → Segarkan tampilan. "
          "Kalau beku total: tahan Alt+PrtSc, tekan R, lalu Ctrl+Alt+F3.", "video-display")
        a("gpu_lepas", 0, r"pciehp.*Slot\(\d+\): Link Down", "GPU kedua lepas dari sistem", "", "")
        a("kernel", 2, r"INFO: task .+ blocked for more than \d+ seconds",
          "Ada program tertahan lebih dari 2 menit",
          "Biasanya karena menunggu disk atau GPU. Simpan pekerjaan; kalau sistem terasa beku, "
          "restart disarankan.", "dialog-error")
        a("kernel", 2, r"(BUG: |Oops|general protection fault|kernel BUG at|watchdog: BUG: soft lockup|"
                       r"rcu: INFO: rcu_\w+ (self-)?detected stall|Kernel panic)",
          "Kernel: ada kesalahan serius",
          "Kernel mencatat kesalahan (Oops/BUG/lockup). Simpan pekerjaan; restart dalam waktu "
          "dekat disarankan.", "dialog-error")
        a("ram", 2, r"(Memory cgroup out of memory|Out of memory): Killed process \d+ \((?P<nama>[^)]*)\)",
          "RAM habis: aplikasi ditutup", "Kernel menutup {nama} karena kehabisan memori.", "dialog-warning")
        a("suhu", 2, r"temperature above threshold|critical temperature reached|thermal.*shut ?down",
          "Laptop kepanasan",
          "Suhu CPU melewati batas, laptop memperlambat diri. Pastikan lubang angin tidak tertutup.",
          "dialog-warning")
        return R

    # ---------- log & status ----------
    def tulis_log(self, teks):
        baris = time.strftime("%F %T ") + teks.replace("\n", " ") + "\n"
        jalur = os.path.join(RUN, "kejadian.log")
        try:
            if os.path.exists(jalur) and os.path.getsize(jalur) > BATAS_LOG_RUN:
                isi = open(jalur).read()
                open(jalur, "w").write(isi[len(isi) // 2:])
            with open(jalur, "a") as f:
                f.write(baris)
        except OSError:
            pass
        self.tertunda.append(baris)
        del self.tertunda[:-2000]

    def simpan_status(self):
        data = dict(self.status)
        data.update({"versi": VERSI, "boot_id": self.boot_id, "diperbarui": time.time(),
                     "disk_nama": self.disk, "ata": self.ata, "pid": os.getpid(), "mode_uji": bool(UJI)})
        sementara = os.path.join(RUN, ".status.json.baru")
        try:
            with open(sementara, "w") as f:
                json.dump(data, f, indent=1)
            os.chmod(sementara, 0o644)
            os.replace(sementara, os.path.join(RUN, "status.json"))
        except OSError:
            pass

    def muat_status(self):
        try:
            with open(os.path.join(RUN, "status.json")) as f:
                lama = json.load(f)
            if lama.get("boot_id") == self.boot_id:
                for k, v in lama.items():
                    if isinstance(v, dict) and "jumlah" in v:
                        self.status[k] = v
            with open(os.path.join(RUN, "seq")) as f:
                b = f.read().split()
            if len(b) == 2 and b[0] == self.boot_id:
                self.seq = int(b[1])
        except (OSError, ValueError):
            pass

    def simpan_seq(self):
        try:
            with open(os.path.join(RUN, "seq"), "w") as f:
                f.write(f"{self.boot_id} {self.seq}\n")
        except OSError:
            pass

    # ---------- disk sehat? (hanya baca RAM: /proc, /sys) ----------
    def masalah_disk(self):
        masalah = []
        try:
            with open(f"/sys/block/{self.disk}/device/state") as f:
                st = f.read().strip()
            if st != "running":
                masalah.append(("SSD TERPUTUS", f"Status SSD '{st}'. File tidak bisa disimpan. Catat "
                                "pekerjaan Anda, lalu restart aman: Alt+PrtSc + R E I S U B."))
        except OSError:
            masalah.append(("SSD TIDAK TERLIHAT", "Sistem tidak lagi melihat SSD. Restart aman: "
                            "Alt+PrtSc + R E I S U B."))
        try:
            with open("/proc/self/mounts") as f:
                for ln in f:
                    b = ln.split()
                    if b[1] in ("/", "/home") and "ro" in b[3].split(","):
                        masalah.append(("Disk TERKUNCI baca-saja",
                                        f"{b[1]} terkunci baca-saja. Jangan paksa membuka kunci. "
                                        "Super+R → Menu darurat → Cadangkan ke flashdisk."))
        except OSError:
            pass
        return masalah

    def disk_sehat(self):
        d = self.status.get("disk", {})
        return not self.masalah_disk() and time.time() - float(d.get("terakhir", 0)) > 600

    def pekerja_disk(self):
        while True:
            baris = self.antre_disk.get()
            try:
                os.makedirs(LOGDISK, mode=0o755, exist_ok=True)
                jalur = os.path.join(LOGDISK, "kejadian.log")
                if os.path.exists(jalur) and os.path.getsize(jalur) > 5 * BATAS_LOG_RUN:
                    os.replace(jalur, jalur + ".1")
                with open(jalur, "a") as f:
                    f.write("".join(baris))
            except OSError:
                pass

    def salin_ke_disk(self):
        if self.tertunda and self.disk_sehat():
            self.antre_disk.put(list(self.tertunda))
            self.tertunda.clear()

    # ---------- notifikasi ----------
    def mulai_anak(self):
        perintah = [sys.executable, "-I", os.path.realpath(__file__), "--anak-notif"]
        opsi = {}
        if self.root:
            opsi = {"user": self.pw.pw_uid, "group": self.pw.pw_gid, "extra_groups": []}
        lingk = {"HOME": self.pw.pw_dir, "USER": self.pw.pw_name, "PATH": "/usr/bin:/bin",
                 "XDG_RUNTIME_DIR": f"/run/user/{self.pw.pw_uid}", "LANG": "C.UTF-8"}
        try:
            self.anak = subprocess.Popen(perintah, stdin=subprocess.PIPE, env=lingk,
                                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                         cwd="/", **opsi)
            self.anak_mulai = time.time()
        except OSError as e:
            self.anak = None
            self.tulis_log(f"[pengawas] gagal menjalankan pengirim notifikasi: {e}")

    def kirim(self, judul, pesan, tingkat, ikon):
        data = (json.dumps({"judul": AWALAN + judul, "pesan": pesan, "tingkat": tingkat,
                            "ikon": ikon}) + "\n").encode()
        for _ in range(2):
            if self.anak is None or self.anak.poll() is not None:
                if time.time() - self.anak_mulai < 10 and self.anak is not None:
                    return
                self.mulai_anak()
                if self.anak is None:
                    return
            try:
                self.anak.stdin.write(data)
                self.anak.stdin.flush()
                return
            except (BrokenPipeError, OSError):
                self.anak = None

    def kejadian(self, kat, peringkat, judul, pesan, ikon, baris=None):
        now = time.time()
        s = self.status.setdefault(kat, {"jumlah": 0, "baris_total": 0, "terakhir": 0, "baris": ""})
        if now - float(s["terakhir"]) > 5:
            s["jumlah"] += 1          # baris dalam 5 detik dihitung satu kejadian
        s["baris_total"] += 1
        s["terakhir"] = now
        s["judul"] = judul
        if baris:
            s["baris"] = baris[:300]
        self.tulis_log(f"[{kat}] {judul}: {baris or pesan}")
        if peringkat > 0:
            d = self.dedup.get(kat)
            if d is None or now - d["waktu"] >= JEDA_DEDUP or peringkat > d["peringkat"]:
                tambahan = ""
                if d and d["ditahan"]:
                    tambahan = f"\n(+{d['ditahan']} kejadian serupa sejak notifikasi sebelumnya)"
                tingkat = "kritis" if peringkat >= 2 and not UJI else "peringatan"  # uji: hilang sendiri
                self.kirim(judul, pesan + tambahan, tingkat, ikon)
                self.dedup[kat] = {"waktu": now, "peringkat": peringkat, "ditahan": 0}
                self.tulis_log(f"[notifikasi] {judul}")
            else:
                d["ditahan"] += 1
        self.simpan_status()

    def periksa_baris(self, pesan):
        for kat, peringkat, pola, judul, isi, ikon in self.aturan:
            m = pola.search(pesan)
            if m:
                nama = m.groupdict().get("nama") if pola.groupindex else None
                self.kejadian(kat, peringkat, judul, isi.format(nama=nama or "sebuah aplikasi"),
                              ikon, baris=pesan)
                return

    # ---------- sumber kejadian ----------
    def baca_kmsg(self, fd):
        while True:
            try:
                data = os.read(fd, 8192)
            except BlockingIOError:
                break
            except BrokenPipeError:     # EPIPE: sebagian catatan tertimpa, lanjut
                continue
            except OSError as e:
                if e.errno == errno.EPIPE:
                    continue
                if e.errno == errno.EAGAIN:
                    break
                raise
            if not data:
                break
            kepala, _, isi = data.decode("utf-8", "replace").partition(";")
            try:
                seq = int(kepala.split(",")[1])
            except (IndexError, ValueError):
                seq = -1
            if 0 <= seq <= self.seq:
                continue
            self.seq = max(self.seq, seq)
            self.periksa_baris(isi.split("\n", 1)[0])
        self.simpan_seq()

    def pasang_psi(self):
        try:
            fd = os.open("/proc/pressure/memory", os.O_RDWR | os.O_NONBLOCK)
            os.write(fd, b"some 150000 1000000\0")   # macet >150 ms dalam 1 detik
            return fd
        except OSError as e:
            self.tulis_log(f"[pengawas] pemicu PSI tidak bisa dipasang: {e}")
            return None

    @staticmethod
    def meminfo():
        m = {}
        with open("/proc/meminfo") as f:
            for ln in f:
                k, v = ln.split(":", 1)
                m[k] = int(v.split()[0])
        return m

    def cek_ram(self, sebab):
        m = self.meminfo()
        persen = 100.0 * m["MemAvailable"] / m["MemTotal"]
        if UJI_RAM:
            persen = float(UJI_RAM)
        if persen < 8 or (sebab == "psi" and persen < 12):
            self.kejadian("ram_rendah", 2, "RAM hampir penuh",
                          f"Sisa RAM {persen:.0f}%. Tutup aplikasi atau tab yang tidak dipakai. "
                          "Kalau sisa 5%, earlyoom akan menutup aplikasi terbesar (biasanya Chrome).",
                          "dialog-warning", baris=f"MemAvailable {persen:.1f}% ({sebab})")
        elif sebab == "psi":
            self.tulis_log(f"[ram] tekanan memori sesaat, RAM tersedia masih {persen:.0f}%")

    def cek_baterai(self):
        for b in glob.glob("/sys/class/power_supply/BAT*"):
            try:
                kap = int(open(b + "/capacity").read())
                st = open(b + "/status").read().strip()
            except (OSError, ValueError):
                continue
            if UJI_BAT:
                kap, st = int(UJI_BAT), "Discharging"
            if st != "Discharging":
                continue
            if kap <= 8:
                self.kejadian("baterai", 2, f"Baterai kritis {kap}%",
                              "Colokkan charger sekarang. Laptop akan mati otomatis (aman) di 4%.",
                              "battery-caution", baris=f"baterai {kap}%")
            elif kap <= 15:
                self.kejadian("baterai", 1, f"Baterai lemah {kap}%",
                              "Colokkan charger supaya laptop tidak mati mendadak.",
                              "battery-low", baris=f"baterai {kap}%")

    def baca_smartd(self):
        jalur = os.path.join(RUN, "smartd-masuk.txt")
        try:
            with open(jalur) as f:
                f.seek(self.smartd_posisi)
                baris = f.readlines()
                self.smartd_posisi = f.tell()
        except OSError:
            return
        for b in baris:
            bagian = b.rstrip("\n").split("\t", 2)
            jenis = bagian[1] if len(bagian) == 3 else ""
            pesan = bagian[2] if len(bagian) == 3 else b.strip()
            if jenis == "EmailTest":   # uji jalur (smartd -M test), bukan kerusakan
                self.kejadian("uji", 1, "Tes peringatan SMART (bukan kerusakan)",
                              f"Jalur smartd ke anti-macet berfungsi. {pesan[:160]}",
                              "dialog-information", baris="smartd uji: " + pesan)
                continue
            self.kejadian("disk", 2, "SSD: peringatan dari SMART",
                          f"smartd melaporkan: {pesan[:200]}. Cadangkan file penting.",
                          "drive-harddisk", baris="smartd: " + pesan)

    def cek_berkala(self):
        self.cek_ram("berkala")
        self.cek_baterai()
        for judul, pesan in self.masalah_disk():
            self.kejadian("disk", 3, judul, pesan, "drive-harddisk", baris=judul)
        self.baca_smartd()
        self.salin_ke_disk()
        if self.anak is not None and self.anak.poll() is not None:
            self.anak = None          # akan dijalankan lagi saat ada notifikasi

    # ---------- jalan ----------
    def siapkan(self):
        beri_nama("anti-macet")
        os.makedirs(RUN, mode=0o755, exist_ok=True)
        self.muat_status()
        if self.root and os.path.exists(SEGARKAN):
            try:      # salinan di RAM: tetap bisa dibuka walau SSD bermasalah
                shutil.copy2(SEGARKAN, os.path.join(RUN, "segarkan"))
                os.chmod(os.path.join(RUN, "segarkan"), 0o755)
            except OSError:
                pass
        self.mulai_anak()
        threading.stack_size(512 * 1024)   # stack kecil: memori yang dikunci tetap hemat
        threading.Thread(target=self.pekerja_disk, daemon=True).start()
        smartd = os.path.join(RUN, "smartd-masuk.txt")
        self.smartd_posisi = os.path.getsize(smartd) if os.path.exists(smartd) else 0
        kunci = kunci_memori(MCL_CURRENT | MCL_FUTURE) if self.root else "tidak (mode uji)"
        self.tulis_log(f"[pengawas] mulai versi {VERSI}; disk {self.disk} di {self.ata}; "
                       f"memori dikunci: {kunci}; pengguna notifikasi: {self.pw.pw_name}")
        self.simpan_status()

    def jalan_uji(self):
        with open(UJI) as f:
            for ln in f:
                ln = ln.rstrip("\n")
                if ln and not ln.startswith("#"):
                    self.periksa_baris(ln)
        self.cek_berkala()
        time.sleep(4)                 # beri waktu anak mengirim notifikasi
        if self.anak:
            self.anak.stdin.close()
            try:
                self.anak.wait(5)
            except subprocess.TimeoutExpired:
                self.anak.kill()

    def jalan(self):
        fd = os.open("/dev/kmsg", os.O_RDONLY | os.O_NONBLOCK)
        psi = self.pasang_psi()
        p = select.poll()
        p.register(fd, select.POLLIN)
        if psi is not None:
            p.register(psi, select.POLLPRI)
        berikut = time.monotonic()
        self.baca_kmsg(fd)
        while True:
            for f, ev in p.poll(max(0.0, berikut - time.monotonic()) * 1000):
                if f == fd:
                    self.baca_kmsg(fd)
                elif f == psi:
                    if ev & select.POLLPRI:
                        self.cek_ram("psi")
                    if ev & (select.POLLERR | select.POLLNVAL):
                        p.unregister(psi)
                        psi = None
            if time.monotonic() >= berikut:
                self.cek_berkala()
                berikut = time.monotonic() + JEDA_CEK


def main():
    if ANAK:
        return anak_notif()
    w = Pengawas()

    def berhenti(sig, _frame):
        w.tulis_log(f"[pengawas] berhenti (sinyal {sig})")
        w.salin_ke_disk()
        time.sleep(0.3)
        sys.exit(0)

    signal.signal(signal.SIGTERM, berhenti)
    w.siapkan()
    if UJI:
        w.jalan_uji()
        return 0
    w.jalan()


if __name__ == "__main__":
    sys.exit(main())
