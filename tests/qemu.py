"""QEMU harness for the Bunix suite; each boot owns its sockets and process."""
import os
import re
import select
import socket
import subprocess
import time


class SkipCase(Exception):
    pass


class Boot:
    def __init__(self, ctx, tag, kernel=None, disk=None, extra=(),
                 display=None, memory="256"):
        self.ctx = ctx
        self.tag = tag
        self.dir = ctx.case_dir
        self.mon_path = os.path.join(self.dir, tag + "-mon.sock")
        self.ser_path = os.path.join(self.dir, tag + "-ser.sock")
        self.serial_path = os.path.join(self.dir, tag + "-serial.log")
        self.qemu_path = os.path.join(self.dir, tag + "-qemu.log")
        self.shot_path = None
        for path in (self.mon_path, self.ser_path, self.serial_path,
                     self.qemu_path):
            try:
                os.unlink(path)
            except FileNotFoundError:
                pass

        args = [ctx.qemu, "-m", memory]
        if kernel:
            args += ["-kernel", kernel]
        args += [
            "-display", display or ctx.display,
            "-serial", "unix:" + self.ser_path + ",server=on,wait=off",
            "-monitor", "unix:" + self.mon_path + ",server=on,wait=off",
            "-audiodev", ctx.audio + ",id=snd0",
            "-device", "sb16,audiodev=snd0",
            "-M", "pcspk-audiodev=snd0",
        ]
        if disk:
            args += ["-drive", "file=" + disk + ",format=raw,if=ide"]
        args += list(extra)
        self.args = args

        self.qlog = open(self.qemu_path, "wb")
        self.q = subprocess.Popen(
            args, stdout=self.qlog, stderr=subprocess.STDOUT,
            stdin=subprocess.DEVNULL, start_new_session=True)
        self.closed = False
        self.m = None
        self.ser = None
        self.log = None
        try:
            self.m = self._connect(self.mon_path)
            self.ser = self._connect(self.ser_path)
            self.log = open(self.serial_path, "wb")
        except Exception:
            self.close()
            raise

    @staticmethod
    def _connect(path):
        for _ in range(300):
            if os.path.exists(path):
                try:
                    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                    s.connect(path)
                    s.setblocking(False)
                    return s
                except OSError:
                    pass
            time.sleep(0.05)
        raise RuntimeError("QEMU did not open " + path)

    def drain(self, sock, store=None, pause=0.02):
        out = b""
        while True:
            ready, _, _ = select.select([sock], [], [], pause)
            if not ready:
                break
            try:
                chunk = sock.recv(65536)
            except BlockingIOError:
                break
            if not chunk:
                break
            out += chunk
            if store:
                store.write(chunk)
                store.flush()
        return out

    def cmd(self, line, wait=0.2):
        self.drain(self.m)
        self.m.sendall((line + "\n").encode())
        time.sleep(wait)
        return self.drain(self.m)

    def send(self, line):
        self.drain(self.ser, self.log)
        self.ser.sendall((line + "\n").encode())

    def serdrain(self):
        return self.drain(self.ser, self.log)

    def wait_text(self, text, timeout=30):
        end = time.time() + timeout
        got = b""
        while time.time() < end:
            got += self.serdrain()
            if text.encode() in got:
                return True
            time.sleep(0.05)
        return False

    def serial(self):
        self.serdrain()
        self.log.flush()
        with open(self.serial_path, "rb") as f:
            return f.read().decode("utf-8", "replace")

    def shot(self, name):
        path = os.path.join(self.dir, self.tag + "-" + name + ".ppm")
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass
        self.cmd("screendump " + path, 0.8)
        for _ in range(40):
            if os.path.exists(path) and os.path.getsize(path):
                want = ppm_expected_size(path)
                if want > 0 and os.path.getsize(path) >= want:
                    self.shot_path = path
                    return path
            time.sleep(0.1)
        return None

    @staticmethod
    def colored(path):
        return ppm_colored(path)

    @staticmethod
    def color_count(path, rgb):
        return ppm_color_count(path, rgb)

    @staticmethod
    def bright(path):
        return ppm_bright(path)

    @staticmethod
    def dark(path):
        return ppm_dark(path)

    @staticmethod
    def gray(path):
        return ppm_gray(path)

    @staticmethod
    def dark_last_row(path):
        return ppm_dark_last_row(path)

    def close(self):
        if self.closed:
            return
        self.closed = True
        for sock in (self.m, self.ser):
            if sock is None:
                continue
            try:
                sock.close()
            except OSError:
                pass
        if self.log is not None:
            try:
                self.log.close()
            except OSError:
                pass
        try:
            self.qlog.close()
        except OSError:
            pass
        try:
            self.q.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.q.kill()
            try:
                self.q.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass

    def __enter__(self):
        return self

    def __exit__(self, kind, value, traceback):
        # Ask the machine to quit before closing the sockets.
        if not self.closed and self.m is not None:
            try:
                self.m.sendall(b"quit\n")
                time.sleep(0.2)
            except OSError:
                pass
        self.close()
        return False


def ppm_pixels(path):
    """Return the 8-bit RGB bytes of a QEMU PPM screendump."""
    if not path:
        return None
    with open(path, "rb") as f:
        data = f.read()
    if not data.startswith(b"P6"):
        return None
    pos = 2
    vals = []
    while len(vals) < 3:
        while pos < len(data) and data[pos] in b" \t\r\n":
            pos += 1
        if pos < len(data) and data[pos] == 0x23:  # '#'
            while pos < len(data) and data[pos] != 0x0a:
                pos += 1
            continue
        start = pos
        while pos < len(data) and data[pos] not in b" \t\r\n":
            pos += 1
        try:
            vals.append(int(data[start:pos]))
        except ValueError:
            return None
    if pos >= len(data):
        return None
    return data[pos + 1:]


def ppm_expected_size(path):
    """Byte size of a complete P6 image, or -1 while the header is short."""
    with open(path, "rb") as f:
        data = f.read()
    if not data.startswith(b"P6"):
        return -1
    pos = 2
    vals = []
    while len(vals) < 3:
        while pos < len(data) and data[pos] in b" \t\r\n":
            pos += 1
        if pos < len(data) and data[pos] == 0x23:  # '#'
            while pos < len(data) and data[pos] != 0x0a:
                pos += 1
            continue
        start = pos
        while pos < len(data) and data[pos] not in b" \t\r\n":
            pos += 1
        if start == pos:
            return -1
        try:
            vals.append(int(data[start:pos]))
        except ValueError:
            return -1
    width, height, _ = vals
    return pos + 1 + width * height * 3


def ppm_size(path):
    with open(path, "rb") as f:
        return tuple(int(n) for n in f.read(32).split()[1:3])


def font():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    with open(os.path.join(root, "fb", "font.ha")) as f:
        rows = re.findall(r"\[((?:0x[0-9A-F]{2}(?:, )?){5})\]", f.read())
    return {tuple(int(n, 16) for n in row.split(", ")): chr(32 + i)
            for i, row in enumerate(rows)}


def ppm_text(path, lines, cols):
    pixels = ppm_pixels(path)
    width = ppm_size(path)[0]
    glyphs = font()

    def at(x, y):
        i = (y * width + x) * 3
        return pixels[i:i + 3]

    out = []
    for x, y in lines:
        row = ""
        for i in range(cols):
            left = x + 12 * i
            paper = at(left, y)
            bits = tuple(sum((at(left + 1 + 2 * c, y + 1 + 2 * r) != paper)
                             << r for r in range(7)) for c in range(5))
            row += glyphs.get(bits, "~")
        out.append(row.rstrip())
    return out


def ppm_color_count(path, rgb):
    """Count pixels whose RGB triple is exactly rgb in a QEMU screendump."""
    pixels = ppm_pixels(path)
    if pixels is None:
        return -1
    r, g, b = rgb
    n = 0
    for i in range(0, len(pixels) - 2, 3):
        if pixels[i] == r and pixels[i + 1] == g and pixels[i + 2] == b:
            n += 1
    return n


def ppm_near(path, rgb):
    pixels = ppm_pixels(path)
    r, g, b = rgb
    return sum(1 for i in range(0, len(pixels) - 2, 3)
               if abs(pixels[i] - r) < 6 and abs(pixels[i + 1] - g) < 6
               and abs(pixels[i + 2] - b) < 6)


def ppm_colored(path):
    """Count noticeably coloured pixels in a QEMU PPM screendump."""
    pixels = ppm_pixels(path)
    if pixels is None:
        return -1
    n = 0
    for i in range(0, len(pixels) - 2, 3):
        r, g, b = pixels[i], pixels[i + 1], pixels[i + 2]
        if max(r, g, b) - min(r, g, b) > 20:
            n += 1
    return n


def ppm_bright(path):
    """Count white pixels, the paper of the framebuffer text console."""
    pixels = ppm_pixels(path)
    if pixels is None:
        return -1
    n = 0
    for i in range(0, len(pixels) - 2, 3):
        if min(pixels[i], pixels[i + 1], pixels[i + 2]) > 180:
            n += 1
    return n


def ppm_dark(path):
    """Count dark pixels, the ink of the framebuffer text console."""
    pixels = ppm_pixels(path)
    if pixels is None:
        return -1
    n = 0
    for i in range(0, len(pixels) - 2, 3):
        if max(pixels[i], pixels[i + 1], pixels[i + 2]) < 60:
            n += 1
    return n


def ppm_gray(path):
    """Count mid-grey pixels, the desktop the window manager paints."""
    pixels = ppm_pixels(path)
    if pixels is None:
        return -1
    n = 0
    for i in range(0, len(pixels) - 2, 3):
        r, g, b = pixels[i], pixels[i + 1], pixels[i + 2]
        if r == g == b and 100 < r < 230:
            n += 1
    return n


def ppm_dark_last_row(path):
    """Lowest row containing ink, to prove the text grid fills the screen."""
    if not path:
        return -1
    with open(path, "rb") as f:
        data = f.read()
    if not data.startswith(b"P6"):
        return -1
    pos = 2
    vals = []
    while len(vals) < 3:
        while pos < len(data) and data[pos] in b" \t\r\n":
            pos += 1
        if pos < len(data) and data[pos] == 0x23:  # '#'
            while pos < len(data) and data[pos] != 0x0a:
                pos += 1
            continue
        start = pos
        while pos < len(data) and data[pos] not in b" \t\r\n":
            pos += 1
        try:
            vals.append(int(data[start:pos]))
        except ValueError:
            return -1
    if len(vals) != 3 or pos >= len(data):
        return -1
    width, height = vals[0], vals[1]
    pixels = data[pos + 1:]
    last = -1
    for y in range(height):
        row = pixels[y * width * 3:(y + 1) * width * 3]
        for i in range(0, len(row) - 2, 3):
            if max(row[i], row[i + 1], row[i + 2]) < 60:
                last = y
                break
    return last


class Context:
    def __init__(self, kernel, workdir, qemu, qemu_img, display, audio, keep):
        self.kernel = kernel
        self.workdir = workdir
        self.qemu = qemu
        self.qemu_img = qemu_img
        self.display = display
        self.audio = audio
        self.keep = keep
        self.case_name = ""
        self.case_dir = workdir
        os.makedirs(workdir, exist_ok=True)

    def begin(self, name):
        self.case_name = name
        self.case_dir = os.path.join(self.workdir, name)
        if not self.keep and os.path.isdir(self.case_dir):
            for root, dirs, files in os.walk(self.case_dir, topdown=False):
                for f in files:
                    try:
                        os.unlink(os.path.join(root, f))
                    except OSError:
                        pass
                for d in dirs:
                    try:
                        os.rmdir(os.path.join(root, d))
                    except OSError:
                        pass
            try:
                os.rmdir(self.case_dir)
            except OSError:
                pass
        os.makedirs(self.case_dir, exist_ok=True)

    def boot(self, tag, kernel=True, disk=None, extra=(), display=None):
        if kernel is True:
            kernel = self.kernel
        return Boot(self, tag, kernel=kernel, disk=disk, extra=extra,
                    display=display)

    def disk(self, name, size="128M"):
        path = os.path.join(self.case_dir, name)
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass
        subprocess.run([self.qemu_img, "create", "-q", "-f", "raw", path, size],
                       check=True, stdout=subprocess.DEVNULL)
        return path

    def copy_disk(self, src, name):
        import shutil
        path = os.path.join(self.case_dir, name)
        shutil.copyfile(src, path)
        return path

    def host_path(self, name):
        return os.path.join(self.case_dir, name)
