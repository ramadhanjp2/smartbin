#!/usr/bin/env python3
"""
SmartBIN - AI service (server <-> ESP32-A lewat serial USB), versi 1.3

ESP32-A mengirim perintah satu baris, server membalas satu baris JSON:

  PING                 -> {"ev":"pong","model":"...","cam":true,"conf":0.6}
  CLASSIFY <id>        -> {"ev":"result","kelas":"organik","kelas_model":"organik","confidence":0.93,
                           "agree":5,"frames":5,"reason":"ok","bbox":[...],"ms":420}
  CONF 0.70            -> {"ev":"conf","value":0.7}     (ubah T_CONF saat berjalan)
  STATUS               -> {"ev":"status", ...}

  kelas  = keputusan akhir: "organik" | "anorganik" | "residu"
  reason = "ok" | "low_conf" | "unstable" | "cam_error"   (selain "ok" berarti kelas = "residu")
  Baris lain (log debug ESP32, byte sampah saat boot) diabaikan.

Protokol sama dengan versi 1.1. Perubahan:
  * Serial dibuka dengan DTR/RTS mati, jadi ESP32-A tidak ter-reset saat service mulai/sambung ulang.
  * Semua frame voting diproses dalam SATU panggilan model (batch), lebih cepat dari satu per satu.
  * Foto disimpan di thread terpisah, setelah jawaban dikirim (tidak menambah latensi).
  * Kamera yang macet (tidak ada frame baru) dibuka ulang otomatis; opsi resolusi/MJPG.
  * Buffer serial dibatasi dan karakter non-ASCII dibuang, jadi sampah saat ESP32 boot tidak berbahaya.
  * Argumen jumlah frame hanya diterima bila 1-2 digit; id transaksi angka panjang tidak lagi
    diartikan sebagai jumlah frame.

Contoh:
  python ai_service.py --port /dev/serial/by-id/usb-... --http-port 8001   # produksi
  python ai_service.py --stdin                                             # uji: ketik PING / CLASSIFY
  python ai_service.py --port none --http-port 8001                        # tanpa ESP32, HTTP lokal saja

HTTP: GET /health  GET /status  POST /classify?n=5  POST /conf?value=0.7
      GET /info (kesehatan + klasifikasi terbaru)  GET /snapshot.jpg  GET /last.jpg (foto klasifikasi terakhir + label)  GET /stream.mjpg
      Dengan --http-token semua selain /health butuh header 'Authorization: Bearer <token>'.
"""
import argparse
import collections
import hmac
import json
import os
import queue
import re
import shutil
import signal
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

os.environ.setdefault("TF_CPP_MIN_LOG_LEVEL", "2")

import cv2
import numpy as np
from tensorflow import keras

CLASS_NAMES = ["anorganik", "organik"]               # urutan class_probs (sama dengan skrip training)
RESIZE = {"linear": cv2.INTER_LINEAR, "area": cv2.INTER_AREA, "cubic": cv2.INTER_CUBIC}
FIRST_FRAME_DEADLINE = 2.0                           # detik; harus < T_AI milik ESP32-A
MIN_FRAME_GAP = 0.10                                 # jarak minimal antar frame voting (detik)
MAX_LINE = 256                                       # batas panjang satu baris serial
MAX_FRAMES = 15
VERSION = "1.3"
START = time.time()

COMMAND_RE = re.compile(r"^(PING|STATUS|CONF|CLASSIFY)\b\s*(.*)$", re.IGNORECASE)
NON_PRINTABLE_RE = re.compile(r"[^\x20-\x7e]")

VERBOSE = False


def log(msg):
    print(time.strftime("%H:%M:%S"), msg, file=sys.stderr, flush=True)


def sd_notify(message):
    """Kirim status ke systemd (Type=notify). Tidak berbuat apa-apa bila tidak dijalankan lewat systemd."""
    path = os.environ.get("NOTIFY_SOCKET")
    if not path:
        return
    if path.startswith("@"):
        path = "\0" + path[1:]
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
    try:
        sock.connect(path)
        sock.sendall(message.encode("utf-8"))
    except OSError:
        pass
    finally:
        sock.close()


# ----------------------------------------------------------------------------
# Kamera: thread pembaca, hanya frame terbaru yang disimpan
# ----------------------------------------------------------------------------
def parse_source(text):
    return int(text) if str(text).isdigit() else text


def is_device(src):
    return isinstance(src, int) or str(src).startswith("/dev/video")


class Grabber:
    def __init__(self, source, width=0, height=0, fourcc=""):
        self.source = source
        self.width, self.height, self.fourcc = width, height, fourcc
        self.lock = threading.Lock()
        self.frame, self.stamp, self.error = None, 0.0, "Kamera belum dibuka"
        threading.Thread(target=self._run, daemon=True, name="grabber").start()

    def _open(self):
        if is_device(self.source):
            cap = cv2.VideoCapture(self.source, getattr(cv2, "CAP_V4L2", 0))
        else:
            cap = cv2.VideoCapture(str(self.source))
        if cap.isOpened():
            cap.set(cv2.CAP_PROP_BUFFERSIZE, 1)
            if self.fourcc and len(self.fourcc) == 4:
                cap.set(cv2.CAP_PROP_FOURCC, cv2.VideoWriter_fourcc(*self.fourcc.upper()))
            if self.width and self.height:
                cap.set(cv2.CAP_PROP_FRAME_WIDTH, self.width)
                cap.set(cv2.CAP_PROP_FRAME_HEIGHT, self.height)
        return cap

    def _run(self):
        cap = None
        while True:
            if cap is None or not cap.isOpened():
                cap = self._open()
                if not cap.isOpened():
                    self.error = f"Tidak bisa membuka {self.source}"
                    time.sleep(1)
                    continue
                log(f"Kamera {self.source} terbuka")
            ok, frame = cap.read()
            if not ok:
                self.error = "Gagal membaca frame"
                cap.release()
                cap = None
                time.sleep(0.3)
                continue
            # frame tidak pernah diubah setelah disimpan, jadi pembaca tidak perlu menyalinnya
            with self.lock:
                self.frame, self.stamp, self.error = frame, time.time(), None
            if not is_device(self.source):
                time.sleep(1 / 30)

    def latest(self):
        with self.lock:
            return self.frame, self.stamp


# ----------------------------------------------------------------------------
# Model
# ----------------------------------------------------------------------------
class Detector:
    def __init__(self, path, resize, warm_batch):
        self.path = path
        self.model = keras.models.load_model(path, compile=False)
        self.size = int(self.model.input_shape[1])
        self.interp = RESIZE[resize]
        for n in sorted({1, max(1, warm_batch)}):                 # pemanasan tiap ukuran batch yang dipakai
            self.model(np.zeros((n, self.size, self.size, 3), "float32"), training=False)

    def _prep(self, frame_bgr):
        rgb = cv2.cvtColor(frame_bgr, cv2.COLOR_BGR2RGB)
        return cv2.resize(rgb, (self.size, self.size), interpolation=self.interp).astype("float32")

    def run_batch(self, frames_bgr):
        """Satu panggilan model untuk semua frame. Mengembalikan (boxes [N,4], probs [N,C])."""
        x = keras.applications.mobilenet_v2.preprocess_input(np.stack([self._prep(f) for f in frames_bgr]))
        out = self.model(x, training=False)
        if isinstance(out, dict):
            boxes, probs = np.asarray(out["bbox"]), np.asarray(out["class_probs"])
        else:
            boxes, probs = np.asarray(out[0]), np.asarray(out[1])
        sums = probs.sum(axis=1)
        if np.any(np.abs(sums - 1.0) > 1e-3) or probs.min() < 0:      # jaga-jaga bila logit
            e = np.exp(probs - probs.max(axis=1, keepdims=True))
            probs = e / e.sum(axis=1, keepdims=True)
        return boxes.astype(float), probs.astype(float)


# ----------------------------------------------------------------------------
# Layanan
# ----------------------------------------------------------------------------
class Service:
    def __init__(self, grab, det, args):
        self.grab, self.det, self.args = grab, det, args
        self.conf = args.conf
        self.save_dir = None if args.no_save else Path(args.out)
        self.busy = threading.Lock()
        self.count = 0
        self.serial_open = False
        self.alive = time.time()
        self.save_q = queue.Queue(maxsize=32)
        self.last = None                       # (frame, hasil) klasifikasi terakhir, untuk /last.jpg
        self.recent = collections.deque(maxlen=20)   # hasil klasifikasi terbaru, untuk /info
        if self.save_dir:
            self.save_dir.mkdir(parents=True, exist_ok=True)
            threading.Thread(target=self._save_worker, daemon=True, name="saver").start()

    def beat(self):
        self.alive = time.time()

    def cam_ok(self):
        frame, stamp = self.grab.latest()
        return frame is not None and (time.time() - stamp) < 2.0

    def health(self):
        return {"ok": True, "cam": self.cam_ok(), "serial": self.serial_open, "model": Path(self.det.path).name,
                "conf": self.conf, "classified": self.count, "uptime_s": int(time.time() - START),
                "version": VERSION, "camera_error": self.grab.error}

    def info(self):
        """Ringkasan untuk layar kamera admin: kesehatan layanan + klasifikasi terbaru."""
        recent = list(self.recent)
        return {**self.health(), "min_agree": self.args.min_agree, "frames": self.args.frames,
                "last": recent[0] if recent else None, "recent": recent}

    def status_line(self):
        return (f"siap | T_CONF={self.conf} | serial {'terbuka' if self.serial_open else 'tidak/menunggu'} | "
                f"kamera {'OK' if self.cam_ok() else 'tidak ada gambar'} | {self.count} klasifikasi")

    @staticmethod
    def dumps(obj):
        return json.dumps(obj, separators=(",", ":"), ensure_ascii=False)

    # --- klasifikasi -------------------------------------------------------
    def classify(self, n, t_cmd):
        t0 = time.time()
        frames, last_used = [], 0.0
        deadline = t_cmd + FIRST_FRAME_DEADLINE
        while len(frames) < n and time.time() < deadline:
            frame, stamp = self.grab.latest()
            # hanya frame yang diambil SETELAH perintah tiba, dan berjarak agar tidak kembar
            if frame is None or stamp < t_cmd or stamp - last_used < MIN_FRAME_GAP:
                if not frames and self.grab.error and time.time() > t_cmd + 0.6:
                    break                      # kamera jelas bermasalah: jangan buat ESP32-A menunggu
                time.sleep(0.005)
                continue
            last_used = stamp
            frames.append(frame)
        if not frames:
            return {"ev": "result", "kelas": "residu", "kelas_model": None, "confidence": 0.0, "agree": 0,
                    "frames": 0, "reason": "cam_error", "bbox": None, "ms": int((time.time() - t0) * 1000)}

        boxes, probs = self.det.run_batch(frames)
        mean_p = probs.mean(axis=0)
        idx = int(np.argmax(mean_p))
        conf = float(mean_p[idx])
        agree = int(np.sum(np.argmax(probs, axis=1) == idx))
        if conf < self.conf:
            kelas, reason = "residu", "low_conf"
        elif agree / len(frames) < self.args.min_agree:
            kelas, reason = "residu", "unstable"
        else:
            kelas, reason = CLASS_NAMES[idx], "ok"
        res = {"ev": "result", "kelas": kelas, "kelas_model": CLASS_NAMES[idx], "confidence": round(conf, 3),
               "agree": agree, "frames": len(frames), "reason": reason,
               "bbox": [round(float(v), 3) for v in boxes.mean(axis=0)],
               "ms": int((time.time() - t0) * 1000)}
        self.count += 1
        self.last = (frames[-1], res)
        self.recent.appendleft({"waktu": time.strftime("%Y-%m-%dT%H:%M:%S%z"), **res})
        self._enqueue_save(frames[-1], res, self.count)
        return res

    # --- simpan foto di thread terpisah -----------------------------------
    def _enqueue_save(self, frame, res, seq):
        if not self.save_dir:
            return
        try:
            self.save_q.put_nowait((frame, res, seq, time.localtime()))
        except queue.Full:
            log("Antrean simpan foto penuh; foto dilewati")

    def _save_worker(self):
        while True:
            frame, res, seq, lt = self.save_q.get()
            try:
                day = self.save_dir / time.strftime("%Y%m%d", lt)
                day.mkdir(parents=True, exist_ok=True)
                name = f"{time.strftime('%H%M%S', lt)}_{seq:04d}_{res['kelas']}_{int(res['confidence'] * 100)}.jpg"
                cv2.imwrite(str(day / name), frame, [cv2.IMWRITE_JPEG_QUALITY, 92])
                with (self.save_dir / "log.jsonl").open("a", encoding="utf-8") as f:
                    f.write(json.dumps({"waktu": time.strftime("%Y-%m-%d %H:%M:%S", lt),
                                        "berkas": f"{day.name}/{name}", **res}, ensure_ascii=False) + "\n")
            except OSError as e:
                log(f"Simpan foto gagal: {e}")

    # --- perintah ----------------------------------------------------------
    def handle(self, line):
        """Terima satu baris mentah; kembalikan string JSON balasan atau None bila bukan perintah."""
        t_cmd = time.time()
        clean = NON_PRINTABLE_RE.sub("", line).strip()
        m = COMMAND_RE.match(clean)
        if not m:
            if VERBOSE and clean:
                log(f"baris diabaikan: {clean[:60]!r}")
            return None
        cmd, rest = m.group(1).upper(), m.group(2).split()

        if cmd == "PING":
            return self.dumps({"ev": "pong", "model": Path(self.det.path).name, "cam": self.cam_ok(),
                               "conf": self.conf})
        if cmd == "STATUS":
            return self.dumps({"ev": "status", "cam": self.cam_ok(), "conf": self.conf, "frames": self.args.frames,
                               "min_agree": self.args.min_agree, "classified": self.count,
                               "error": self.grab.error})
        if cmd == "CONF":
            if len(rest) != 1:
                return self.dumps({"ev": "error", "msg": "format: CONF 0.70"})
            try:
                v = float(rest[0])
            except ValueError:
                return self.dumps({"ev": "error", "msg": "format: CONF 0.70"})
            if not 0.0 <= v <= 1.0:
                return self.dumps({"ev": "error", "msg": "nilai harus 0..1"})
            self.conf = v
            log(f"T_CONF diubah menjadi {v}")
            return self.dumps({"ev": "conf", "value": v})
        # CLASSIFY: argumen 1-2 digit = jumlah frame; selain itu (mis. id transaksi) diabaikan
        n = self.args.frames
        if rest and re.fullmatch(r"\d{1,2}", rest[0]):
            n = int(rest[0])
        n = max(1, min(MAX_FRAMES, n))
        tid = rest[0] if rest and not re.fullmatch(r"\d{1,2}", rest[0]) else "-"
        if not self.busy.acquire(timeout=5):
            return self.dumps({"ev": "error", "msg": "sibuk"})
        try:
            res = self.classify(n, t_cmd)
        finally:
            self.busy.release()
        log(f"CLASSIFY {tid[:12]} -> {res['kelas']} ({res['reason']}) conf={res['confidence']} "
            f"sepakat={res['agree']}/{res['frames']} {res['ms']} ms")
        return self.dumps(res)


# ----------------------------------------------------------------------------
# Mode layanan
# ----------------------------------------------------------------------------
def serve_stdin(svc):
    log("Mode stdin: ketik PING, STATUS, CONF 0.7, atau CLASSIFY lalu Enter. Ctrl+D untuk keluar.")
    for line in sys.stdin:
        svc.beat()
        reply = svc.handle(line)
        if reply:
            print(reply, flush=True)


def serve_idle(svc):
    log("Tanpa serial (--port none): hanya HTTP lokal yang melayani.")
    while True:
        svc.beat()
        time.sleep(0.5)


def serve_serial(svc, port, baud):
    import serial
    while True:
        ser = serial.Serial()
        try:
            ser.port, ser.baudrate = port, baud
            ser.timeout, ser.write_timeout = 0.2, 1.0
            ser.dtr = False          # jangan reset ESP32-A (auto-reset board memakai DTR/RTS)
            ser.rts = False
            ser.open()
            ser.reset_input_buffer()
            svc.serial_open = True
            log(f"Serial {port} terbuka @ {baud}. Menunggu perintah dari ESP32-A.")
            buf = bytearray()
            while True:
                svc.beat()
                chunk = ser.read(ser.in_waiting or 1)
                if not chunk:
                    continue
                buf += chunk
                if b"\n" not in buf and len(buf) > MAX_LINE:
                    buf.clear()                       # sampah tanpa newline: buang
                    continue
                while True:
                    i = buf.find(b"\n")
                    if i < 0:
                        break
                    raw = bytes(buf[:i])
                    del buf[:i + 1]
                    if len(raw) > MAX_LINE:
                        continue
                    reply = svc.handle(raw.decode("utf-8", "ignore"))
                    if reply:
                        ser.write((reply + "\n").encode("utf-8"))
                        ser.flush()
        except (serial.SerialException, OSError) as e:
            svc.serial_open = False
            log(f"Serial bermasalah ({e}); mencoba lagi 2 detik")
        finally:
            svc.serial_open = False
            try:
                ser.close()
            except Exception:
                pass
        for _ in range(4):
            svc.beat()
            time.sleep(0.5)


def encode_jpeg(frame, width, quality, label=None):
    """Kecilkan frame ke lebar `width` (0 = asli), beri label opsional, lalu encode ke JPEG."""
    h, w = frame.shape[:2]
    if width and w > width:
        frame = cv2.resize(frame, (width, int(h * width / w)), interpolation=cv2.INTER_AREA)
    elif label:
        frame = frame.copy()
    if label:
        cv2.rectangle(frame, (0, 0), (frame.shape[1], 24), (0, 0, 0), -1)
        cv2.putText(frame, label, (6, 17), cv2.FONT_HERSHEY_SIMPLEX, 0.5, (255, 255, 255), 1, cv2.LINE_AA)
    ok, buf = cv2.imencode(".jpg", frame, [cv2.IMWRITE_JPEG_QUALITY, int(quality)])
    return buf.tobytes() if ok else None


def start_http(svc, host, port):
    args = svc.args
    token = args.http_token
    stream_slots = threading.BoundedSemaphore(args.stream_clients)

    def num(q, key, default, lo, hi):
        try:
            return max(lo, min(hi, float(q.get(key, [default])[0])))
        except (TypeError, ValueError):
            return default

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def _send(self, code, obj):
            body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def _send_jpeg(self, data):
            self.send_response(200)
            self.send_header("Content-Type", "image/jpeg")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(data)

        def log_message(self, *args):
            pass

        def _authorized(self):
            if not token:
                return True
            return hmac.compare_digest(self.headers.get("Authorization", ""), f"Bearer {token}")

        def _snapshot(self, q):
            frame, stamp = svc.grab.latest()
            if frame is None or time.time() - stamp > 3.0:
                return self._send(503, {"error": "kamera tidak ada gambar", "detail": svc.grab.error})
            data = encode_jpeg(frame, int(num(q, "w", args.stream_width, 0, 1920)),
                               num(q, "q", args.stream_quality, 20, 95))
            self._send_jpeg(data) if data else self._send(500, {"error": "encode gagal"})

        def _last(self, q):
            last = svc.last
            if last is None:
                return self._send(404, {"error": "belum ada klasifikasi"})
            frame, res = last
            label = f"{res['kelas']} ({res['reason']}) conf={res['confidence']} {res['agree']}/{res['frames']}"
            data = encode_jpeg(frame, int(num(q, "w", 0, 0, 1920)), num(q, "q", 85, 20, 95), label)
            self._send_jpeg(data) if data else self._send(500, {"error": "encode gagal"})

        def _stream(self, q):
            if not stream_slots.acquire(blocking=False):
                return self._send(503, {"error": "terlalu banyak penonton"})
            try:
                fps = num(q, "fps", args.stream_fps, 1, 15)
                width = int(num(q, "w", args.stream_width, 0, 1920))
                quality = num(q, "q", args.stream_quality, 20, 95)
                self.send_response(200)
                self.send_header("Content-Type", "multipart/x-mixed-replace; boundary=frame")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Connection", "close")
                self.end_headers()
                self.close_connection = True
                period, last_stamp, t_end = 1.0 / fps, 0.0, time.time() + args.stream_max_s
                while time.time() < t_end:           # batas durasi: thread tidak menggantung bila klien hilang
                    t = time.time()
                    frame, stamp = svc.grab.latest()
                    if frame is not None and stamp != last_stamp and t - stamp < 3.0:
                        data = encode_jpeg(frame, width, quality)
                        if data:
                            self.wfile.write(b"--frame\r\nContent-Type: image/jpeg\r\nContent-Length: "
                                             + str(len(data)).encode() + b"\r\n\r\n" + data + b"\r\n")
                            self.wfile.flush()
                        last_stamp = stamp
                    time.sleep(max(0.01, period - (time.time() - t)))
            except (BrokenPipeError, ConnectionError, OSError):
                pass
            finally:
                stream_slots.release()

        def do_GET(self):
            u = urlparse(self.path)
            if u.path == "/health":                  # tanpa token: tidak berisi data sensitif
                h = svc.health()
                return self._send(200 if h["cam"] else 503, h)
            if not self._authorized():
                return self._send(401, {"error": "token salah atau tidak ada"})
            q = parse_qs(u.query)
            if u.path == "/status":
                self._send(200, json.loads(svc.handle("STATUS")))
            elif u.path == "/info":
                self._send(200, svc.info())
            elif u.path == "/snapshot.jpg":
                self._snapshot(q)
            elif u.path == "/last.jpg":
                self._last(q)
            elif u.path == "/stream.mjpg":
                self._stream(q)
            else:
                self._send(404, {"error": "tidak ada. Pakai /health, /status, /snapshot.jpg, /last.jpg, "
                                          "/stream.mjpg, POST /classify, POST /conf"})

        def do_POST(self):
            if not self._authorized():
                return self._send(401, {"error": "token salah atau tidak ada"})
            u = urlparse(self.path)
            q = parse_qs(u.query)
            if u.path == "/classify":
                n = q.get("n", [""])[0]
                reply = json.loads(svc.handle("CLASSIFY" + (f" {n}" if n.isdigit() else "")))
                self._send(503 if reply.get("ev") == "error" else 200, reply)
            elif u.path == "/conf":
                j = json.loads(svc.handle(f"CONF {q.get('value', [''])[0]}"))
                self._send(200 if j.get("ev") == "conf" else 400, j)
            else:
                self._send(404, {"error": "tidak ada"})

    srv = ThreadingHTTPServer((host, port), Handler)
    srv.daemon_threads = True
    threading.Thread(target=srv.serve_forever, daemon=True, name="http").start()
    log(f"HTTP: http://{host}:{port}  token={'ya' if token else 'tidak'}  "
        f"(/health, /snapshot.jpg, /last.jpg, /stream.mjpg, POST /classify, POST /conf)")


def start_notifier(svc):
    """Lapor STATUS dan WATCHDOG ke systemd. WATCHDOG hanya dikirim bila loop utama dan kamera masih hidup."""
    if not os.environ.get("NOTIFY_SOCKET"):
        return
    usec = int(os.environ.get("WATCHDOG_USEC", "0") or 0)
    interval = min(10.0, usec / 1e6 / 2) if usec else 10.0

    def loop():
        while True:
            if usec and time.time() - svc.alive < 20:
                sd_notify("WATCHDOG=1")
            sd_notify("STATUS=" + svc.status_line())
            time.sleep(interval)
    threading.Thread(target=loop, daemon=True, name="notifier").start()


def cleanup_old(save_dir, keep_days):
    cutoff = time.strftime("%Y%m%d", time.localtime(time.time() - keep_days * 86400))
    for d in sorted(save_dir.iterdir()):
        if d.is_dir() and re.fullmatch(r"\d{8}", d.name) and d.name < cutoff:
            shutil.rmtree(d, ignore_errors=True)
            log(f"Folder foto lama dihapus: {d.name} (lebih dari {keep_days} hari)")


def start_cleanup(svc, keep_days):
    if not svc.save_dir or keep_days <= 0:
        return

    def loop():
        while True:
            try:
                cleanup_old(svc.save_dir, keep_days)
            except OSError as e:
                log(f"Pembersihan foto gagal: {e}")
            time.sleep(3600)
    threading.Thread(target=loop, daemon=True, name="cleanup").start()


def main():
    global VERBOSE
    ap = argparse.ArgumentParser(description="AI service SmartBIN (serial ke ESP32-A)")
    ap.add_argument("--model", default="models/mobilenetv2_detector.keras")
    ap.add_argument("--camera", default="/dev/video2", help="perangkat kamera, mis. /dev/video3")
    ap.add_argument("--cam-width", type=int, default=0, help="lebar capture (0 = default kamera)")
    ap.add_argument("--cam-height", type=int, default=0, help="tinggi capture (0 = default kamera)")
    ap.add_argument("--cam-fourcc", default="", help="mis. MJPG: hemat bandwidth USB dan CPU")
    ap.add_argument("--port", help="port serial ESP32-A, mis. /dev/ttyUSB0; 'none' = tanpa serial (HTTP saja)")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--stdin", action="store_true", help="uji tanpa ESP32: perintah dari keyboard")
    ap.add_argument("--conf", type=float, default=0.60, help="T_CONF awal (di bawah ini = residu)")
    ap.add_argument("--frames", type=int, default=5, help="jumlah frame voting")
    ap.add_argument("--min-agree", type=float, default=0.6, help="porsi frame yang harus sepakat (0..1)")
    ap.add_argument("--resize", choices=list(RESIZE), default="linear")
    ap.add_argument("--out", default="output/service", help="folder foto + log setiap klasifikasi")
    ap.add_argument("--no-save", action="store_true", help="jangan simpan foto dan log")
    ap.add_argument("--keep-days", type=int, default=14, help="hapus folder foto lebih tua dari n hari (0 = simpan terus)")
    ap.add_argument("--http-port", type=int, default=0, help="port HTTP lokal untuk /health dan /classify (0 = mati)")
    ap.add_argument("--http-host", default="127.0.0.1", help="alamat HTTP; default hanya dari mesin ini")
    ap.add_argument("--http-token", default=os.environ.get("AI_HTTP_TOKEN", ""),
                    help="token Bearer untuk HTTP (atau env AI_HTTP_TOKEN); wajib bila --http-host bukan loopback")
    ap.add_argument("--stream-fps", type=float, default=5.0, help="fps default /stream.mjpg")
    ap.add_argument("--stream-width", type=int, default=640, help="lebar default stream/snapshot (0 = asli)")
    ap.add_argument("--stream-quality", type=int, default=70, help="kualitas JPEG stream/snapshot (20-95)")
    ap.add_argument("--stream-max-s", type=int, default=600, help="durasi maksimal satu koneksi stream (detik)")
    ap.add_argument("--stream-clients", type=int, default=3, help="jumlah penonton stream bersamaan")
    ap.add_argument("--verbose", action="store_true", help="catat juga baris serial yang bukan perintah")
    args = ap.parse_args()
    VERBOSE = args.verbose
    args.frames = max(1, min(MAX_FRAMES, args.frames))
    if args.http_port and not args.http_token and args.http_host not in ("127.0.0.1", "localhost", "::1"):
        ap.error("--http-host selain loopback wajib memakai --http-token (atau env AI_HTTP_TOKEN)")
    if not args.stdin and not args.port:
        ap.error("isi --port (mis. /dev/ttyUSB0) atau pakai --stdin untuk uji tanpa ESP32")

    log(f"Memuat model {args.model} ...")
    det = Detector(args.model, args.resize, args.frames)
    grab = Grabber(parse_source(args.camera), args.cam_width, args.cam_height, args.cam_fourcc)
    t_wait = time.time()
    while grab.latest()[0] is None and time.time() - t_wait < 6:      # tunggu frame pertama sebelum melayani
        time.sleep(0.1)
    if grab.latest()[0] is None:
        log(f"PERINGATAN: kamera belum memberi gambar ({grab.error}). Layanan tetap jalan dan akan mencoba lagi.")
    svc = Service(grab, det, args)
    log(f"Siap: kelas {CLASS_NAMES}, T_CONF={svc.conf}, voting {args.frames} frame, kamera {args.camera}")
    signal.signal(signal.SIGTERM, lambda *_: (sd_notify("STOPPING=1"), sys.exit(0)))
    start_cleanup(svc, args.keep_days)
    if args.http_port:
        start_http(svc, args.http_host, args.http_port)
    start_notifier(svc)
    sd_notify("READY=1")
    if args.stdin:
        serve_stdin(svc)
    elif str(args.port).lower() == "none":
        serve_idle(svc)
    else:
        serve_serial(svc, args.port, args.baud)


if __name__ == "__main__":
    main()
