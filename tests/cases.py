"""QEMU regression cases for Bunix; shell commands only, no test hooks."""
import os
import shutil
import socket
import struct
import subprocess
import time
import zlib

from qemu import Boot, SkipCase

PROMPT = "ush> "

PROBE_LINES = [
    "#include <stdio.h>",
    'int main(void){printf("disk boot compile\\n");return 0;}',
]

SOURCE_READER = [
    "#include <syscalls.h>",
    "int main(void){",
    "char b[32];",
    'long n=bunix_readfile("/usr/src/tcc/config.h",b,24);',
    "bunix_write(b,n);",
    'bunix_write("\\n",1);',
    "return 0;",
    "}",
]

DOOM_KILLER = [
    "#include <syscalls.h>",
    "#include <dev.h>",
    "int main(void){",
    "char p[]={47,97,112,112,115,",
    "47,100,111,111,109,47,100,",
    "111,111,109,0};",
    "unsigned long pid=bunix_spawn_shared(p);",
    "bunix_sleepms(12000);",
    "bunix_kill(pid);return 0;}",
]

# Events are 64-bit words; QEMU injects real PS/2 movement.
MOUSE_PROBE = [
    "#include <stdio.h>",
    "#include <dev.h>",
    "int main(void){",
    "uint64_t e; unsigned long end=bunix_millis()+5000; int n=0;",
    "while(bunix_millis()<end){",
    "if(bunix_mouse_event(&e)){",
    'printf("mouse %ld %ld %u\\n",(long)(short)(e&0xffff),',
    "(long)(short)((e>>16)&0xffff),(unsigned)((e>>32)&0xff));",
    "n++; if(n>=3) break;",
    "}",
    "bunix_sleepms(10);",
    "}",
    'printf("events %d\\n",n);',
    "return n>0?0:1;",
    "}",
]

# /proc/audio counts blocks handed to the card and interrupts back.
AUDIO_PROBE = [
    "#include <stdio.h>",
    "#include <string.h>",
    "#include <dev.h>",
    "static short pcm[4096];",
    "int main(void){",
    "memset(pcm,0,sizeof pcm);",
    'printf("before\\n");',
    "if(bunix_audio_format(44100,2,16)!=0){",
    'printf("badfmt\\n");',
    "return 1;",
    "}",
    "bunix_audio_write(pcm,sizeof pcm);",
    'printf("after\\n");',
    "bunix_sleepms(700);",
    "return 0;",
    "}",
]

# With an argument this rings; without one it waits and reports.
SESSION_PROBE = [
    "#include <stdio.h>",
    "#include <syscalls.h>",
    "#include <dev.h>",
    "static void dump(void){",
    "char b[512];",
    "long n=bunix_sessions(b,sizeof b);",
    "b[n]=0;",
    'printf("%s",b);',
    "}",
    "int main(int argc,char **argv){",
    "unsigned long g;",
    "unsigned long pid;",
    "if(argc>1){",
    "bunix_sleepms(300);",
    'g=bunix_bell(0,"rung");',
    'printf("ring %lu\\n",g);',
    "return 0;",
    "}",
    'printf("start\\n");',
    "dump();",
    'g=bunix_bell(0,"probe");',
    'printf("bell %lu\\n",g);',
    "dump();",
    'printf("timeout %lu\\n",bunix_wait(0,g,200));',
    'printf("immediate %lu\\n",bunix_wait(0,g-1,0));',
    'pid=bunix_spawn_shared("/tmp/sessprobe ring");',
    'printf("spawn %lu\\n",pid);',
    'printf("woke %lu\\n",bunix_wait(0,g,2000));',
    "while(bunix_alive(pid))bunix_yield();",
    "dump();",
    'printf("invalid %lu %lu\\n",bunix_wait(99,g,0),',
    'bunix_bell(99,"bad"));',
    'printf("done\\n");',
    "return 0;",
    "}",
]

SECT = 512
RECOFF = 0x180
SBBACK = 32
SBLOG = 128
DGEN = 482
DCRC = 486
LOGLEN = 124


def quote(line):
    """Escape one line for the shell's quoted write argument."""
    return line.replace("\\", "\\\\").replace('"', '\\"')


def audio_counts(text):
    """Latest (blocks, irqs) from /proc/audio, or None."""
    found = None
    for line in text.splitlines():
        if not line.startswith("sb16 base "):
            continue
        f = line.split()
        try:
            found = (int(f[f.index("blocks") + 1]),
                     int(f[f.index("irqs") + 1]))
        except (ValueError, IndexError):
            return None
    return found


def ask(b, res, cmd, needle, timeout=15, name=None, prompt=True):
    # send() drains serial first; no separate prompt wait needed.
    b.send(cmd)
    ok = b.wait_text(needle, timeout)
    return res.check(name or needle.strip() or "prompt", ok)


def booted(b, res, name="boot", timeout=45):
    return res.check(name, b.wait_text(PROMPT, timeout))


def shot_pixel(path, x, y):
    """One pixel of a QEMU screendump as an RGB triple."""
    from qemu import ppm_pixels
    pixels = ppm_pixels(path)
    if pixels is None:
        return None
    with open(path, "rb") as f:
        raw = f.read()
    vals = []
    pos = 2
    while len(vals) < 2:
        while pos < len(raw) and raw[pos] in b" \t\r\n":
            pos += 1
        start = pos
        while pos < len(raw) and raw[pos] not in b" \t\r\n":
            pos += 1
        vals.append(int(raw[start:pos]))
    i = (y * vals[0] + x) * 3
    return (pixels[i], pixels[i + 1], pixels[i + 2])


def shot_diff(a, b):
    """How many pixels two screendumps of the same screen disagree on."""
    from qemu import ppm_pixels
    pa = ppm_pixels(a)
    pb = ppm_pixels(b)
    if pa is None or pb is None:
        return -1
    n = 0
    for i in range(0, min(len(pa), len(pb)) - 2, 3):
        if pa[i:i + 3] != pb[i:i + 3]:
            n += 1
    return n


def case_bao(ctx, res):
    """Bao keeps its tiles, focus and shortcuts working across window closes."""
    with ctx.boot("bao") as b:
        if not booted(b, res, "bao_boot"):
            return
        b.serdrain()
        b.send("wm bao")
        started = b.wait_text("bao: starting terminal shell", 20)
        if "no framebuffer" in b.serial():
            res.skip("the desktop cannot get a framebuffer in this build")
            return
        res.check("bao_started", started)
        res.check("bao_shell", b.wait_text(PROMPT, 20))
        time.sleep(1)
        one = b.shot("one")
        # One window: its focused title bar spans the whole width.
        res.check("bao_single_tile", shot_pixel(one, 700, 31) == (0, 0, 0))
        # Alt+n opens a second terminal; the right column gets its own title.
        b.cmd("sendkey alt-n", 0.3)
        time.sleep(1.5)
        two = b.shot("two")
        res.check("bao_alt_n_opens",
                  shot_pixel(two, 700, 31) == (0xDC, 0xDC, 0xDC))
        # Alt+c closes the focused window; the survivor retiles full width.
        b.cmd("sendkey alt-c", 0.3)
        time.sleep(1.5)
        after = b.shot("after")
        res.check("bao_alt_c_closes",
                  shot_pixel(after, 700, 31) == (0, 0, 0))
        # Typing still reaches the visible terminal after the close.
        b.send("echo BAOOK")
        time.sleep(1.5)
        typed = b.shot("typed")
        res.check("bao_focus_survives_close", shot_diff(after, typed) > 0)
        # With every window closed, Alt+n is the way back to a desktop.
        b.cmd("sendkey alt-c", 0.3)
        time.sleep(1.5)
        b.cmd("sendkey alt-n", 0.3)
        time.sleep(1.5)
        back = b.shot("back")
        res.check("bao_alt_n_after_last",
                  shot_pixel(back, 700, 31) == (0, 0, 0))


def write_lines(b, res, path, lines, name="source written"):
    for i, line in enumerate(lines):
        verb = "write " if i == 0 else "write -a "
        b.send('%s%s "%s\\n"' % (verb, path, quote(line)))
        if not b.wait_text("wrote", 15):
            return res.check("%s line %d" % (name, i), False)
    return res.check(name, True)


def compile_lines(b, res, path, lines, out, name):
    if not write_lines(b, res, path, lines):
        return False
    return ask(b, res, "cc -o %s %s" % (out, path), PROMPT, 60, name)


def install_disk(ctx, res, tag, disk, extra=()):
    with ctx.boot(tag + "-install", disk=disk, extra=extra) as b:
        if not booted(b, res, tag + "_boot"):
            return False
        if not ask(b, res, "install", "Bunix installer.", 20,
                   tag + "_installer"):
            return False
        return ask(b, res, "yes", "Bunix is on the disk", 60,
                   tag + "_installed")


def prepare_probed_disk(ctx, res, tag, name="diskprobe.img"):
    disk = ctx.disk(name)
    if not install_disk(ctx, res, tag, disk):
        return None
    with ctx.boot(tag + "-build", kernel=None, disk=disk,
                  extra=("-boot", "c")) as b:
        if not booted(b, res, tag + "_build_boot"):
            return None
        if not compile_lines(b, res, "/mnt/diskprobe.c", PROBE_LINES,
                             "/mnt/diskprobe", tag + "_build"):
            return None
        if not ask(b, res, "/mnt/diskprobe", "disk boot compile", 15,
                   tag + "_build_run"):
            return None
    return disk


# ---------------------------------------------------------------------------
# Cases
# ---------------------------------------------------------------------------

def case_shell(ctx, res):
    with ctx.boot("shell") as b:
        if not booted(b, res):
            return
        s = b.serial()
        res.check("bootlog", "initializing memory" in s and
                  "starting user init." in s)
        res.check("shell_first", "no desktop, starting shell only" in s)
        res.check("no_zero_stamp", "[0000000]" not in s)
        res.check("no_boot_prefix", "boot:" not in s)
        res.check("no_placeholder", "placeholder" not in s)

        ask(b, res, "help", "bunix shell. The commands are", 15, "help")
        b.wait_text("Type tutorial for a walk through the system.", 10)
        text = b.serial().replace("\r", "")
        start = text.rfind("bunix shell. The commands are:")
        end = text.find("\n\nThe up and down arrows", start)
        got = text[start:end] if start >= 0 and end > start else ""
        golden = os.path.join(os.path.dirname(__file__), "golden", "help.txt")
        with open(golden, "r") as f:
            want = f.read().strip("\n")
        res.check("help_unchanged", got == want)
        if got != want:
            res.note("help_diff", "expected %d bytes, got %d"
                     % (len(want), len(got)))

        ask(b, res, "version", "Bunix", 10, "version")
        ask(b, res, "which cc", "a command of the shell", 10, "which_cc")
        ask(b, res, "man cc", "compile", 10, "man_cc")
        ask(b, res, "alias ll=ls -l", PROMPT, 10, "alias_set")
        ask(b, res, "ll /bin", "reg", 10, "alias_runs")
        ask(b, res, "history", "alias ll=ls -l", 10, "history")
        ask(b, res, "unalias ll", PROMPT, 10, "alias_forget")
        ask(b, res, "echo $((2 + 3 * 4))", "14", 10, "arith_expand")
        ask(b, res, "echo $(echo hi)", "hi", 10, "cmd_subst")
        ask(b, res, "echo x{1..3}y", "x1y x2y x3y", 10, "brace_range")
        ask(b, res, "echo {a,b}", "a b", 10, "brace_list")

        # Up used to erase the prompt while recalling a command.
        ask(b, res, "clear", PROMPT, 10, "clear")
        b.serdrain()
        b.ser.sendall(b"\x1b[A")
        time.sleep(0.3)
        s = b.serial().replace("\r", "")
        res.check("history_prompt", PROMPT + "\x1b[Kclear" in s)
        res.check("history_no_prompt_erase",
                  PROMPT + ("\x1b[D" * len("clear")) + "\x1b[K" not in s)
        b.ser.sendall(b"\n")
        time.sleep(0.3)


def case_cc(ctx, res):
    with ctx.boot("cc") as b:
        if not booted(b, res):
            return
        if not write_lines(b, res, "/tmp/x.c", [
                "#include <stdio.h>",
                'int main(void){printf("abc\\n");return 0;}',
        ]):
            return
        ask(b, res, "/bin/cc -o /tmp/x /tmp/x.c", PROMPT, 30, "direct_cc")
        ask(b, res, "/tmp/x", "abc", 15, "direct_run")
        ask(b, res, "cc /tmp/x.c", PROMPT, 30, "shell_default")
        ask(b, res, "ls -l a.out", "a.out", 15, "a_out")
        ask(b, res, "/a.out", "abc", 15, "default_run")
        ask(b, res, "cc", "usage: cc", 10, "cc_usage")
        ask(b, res, "cc -z /tmp/x.c", PROMPT, 15, "unknown_flag")
        ask(b, res, "/a.out", "abc", 15, "still_works")
        res.check("host_source_absent",
                  not os.path.exists(ctx.host_path("x.c")))
        res.check("no_placeholder", "placeholder" not in b.serial())


def case_installer(ctx, res):
    small = ctx.disk("small.img", "64M")
    with ctx.boot("small-install", disk=small) as b:
        if not booted(b, res, "small_boot"):
            return
        ask(b, res, "install", "Bunix installer.", 20, "small_installer")
        b.wait_text("ush> ", 20)
        res.check("small_rejected",
                  "The disk is too small to hold Bunix." in b.serial())
        res.check("no_success_line", "Bunix is on the disk" not in b.serial())
        with open(small, "rb") as f:
            first = f.read(SECT)
        res.check("small_unwritten", b"Bunix boot" not in first)

    blank = ctx.disk("no.img")
    with ctx.boot("no-install", disk=blank) as b:
        if not booted(b, res, "no_boot"):
            return
        ask(b, res, "install", "Write to the disk?", 20, "no_prompt")
        ask(b, res, "no", "Nothing was written.", 20, "no_declined")
        with open(blank, "rb") as f:
            first = f.read(SECT)
        res.check("no_unwritten", b"Bunix boot" not in first)


def case_disk(ctx, res):
    disk = ctx.disk("disk.img")
    if not install_disk(ctx, res, "disk", disk):
        return
    with ctx.boot("disk-boot", kernel=None, disk=disk,
                  extra=("-boot", "c")) as b:
        if not booted(b, res, "disk_prompt"):
            return
        s = b.serial()
        res.check("bootsec", "Bunix boot" in s)
        res.check("kernel_read", "Bunix: kernel read" in s)
        res.check("jumping", "Bunix: jumping" in s)
        res.check("wm_none", "wm:        none" in s)
        res.check("installer_hint", "Type 'install'" in s)
        res.note("bootlog", "starting user init." in s)
        ask(b, res, "uname -a", "Bunix 0.1", 15, "shell_works")
        shot = b.shot("shell")
        bright = Boot.bright(shot)
        dark = Boot.dark(shot)
        res.note("screen_bright", bright)
        res.note("screen_dark", dark)
        # White paper with black ink, not the RGB test pattern of a VESA mode.
        res.check("screen_visible", bright > 100000 and dark > 500)

        # Text must reach the last row; 80x25 left most of the screen blank.
        b.send("seq 1 60")
        b.wait_text(PROMPT, 20)
        filled = b.shot("filled")
        last = Boot.dark_last_row(filled)
        res.note("ink_last_row", last)
        res.check("screen_full", last > 700)
        if not compile_lines(b, res, "/mnt/diskprobe.c", PROBE_LINES,
                             "/mnt/diskprobe", "disk_build"):
            return
        ask(b, res, "/mnt/diskprobe", "disk boot compile", 15, "disk_run")

        # On a disk boot the desktop starts the terminal shell.
        b.serdrain()
        b.send("wm")
        res.check("wm_prompt", b.wait_text("ush> ", 20))
        s = b.serial()
        res.check("wm_shell", "wm: starting terminal shell" in s)
        time.sleep(2)
        desk = b.shot("wm_from_shell")
        gray = Boot.gray(desk)
        res.note("wm_screen_gray", gray)
        res.check("wm_from_shell", gray > 10000)

    with ctx.boot("disk-reboot", kernel=None, disk=disk,
                  extra=("-boot", "c")) as b:
        if not booted(b, res, "reboot_prompt"):
            return
        ask(b, res, "/mnt/diskprobe", "disk boot compile", 15, "persisted")


def case_gpt(ctx, res):
    if not shutil.which("parted"):
        raise SkipCase("parted is not installed")
    disk = ctx.disk("gpt.img")
    subprocess.run(["parted", "-s", disk, "mklabel", "gpt",
                    "mkpart", "primary", "1MiB", "2MiB"],
                   check=True, stdout=subprocess.DEVNULL,
                   stderr=subprocess.DEVNULL)
    with ctx.boot("gpt-install", disk=disk) as b:
        if not booted(b, res, "gpt_boot"):
            return
        if not ask(b, res, "install", "Bunix installer.", 20,
                   "gpt_installer"):
            return
        res.check("detected_gpt", "Partition table: gpt" in b.serial())
        if not ask(b, res, "yes", "Bunix is on the disk", 60, "gpt_installed"):
            return
        res.check("wrote_gpt", "Writing the GPT... done." in b.serial())
    info = subprocess.run(["parted", "-s", disk, "print"],
                          capture_output=True, text=True)
    res.check("host_gpt", "Partition Table: gpt" in info.stdout)
    parts = (info.stdout.count("Bunix kernel") +
             info.stdout.count("Bunix files"))
    res.check("host_partitions", parts == 2)

    with ctx.boot("gpt-boot", kernel=None, disk=disk,
                  extra=("-boot", "c")) as b:
        if not booted(b, res, "gpt_prompt"):
            return
        s = b.serial()
        res.check("gpt_bootsec", "Bunix boot" in s)
        res.check("gpt_kernel_read", "Bunix: kernel read" in s)
        res.check("gpt_wm_none", "wm:        none" in s)
        if not compile_lines(b, res, "/mnt/gptprobe.c", [
                "#include <stdio.h>",
                'int main(void){printf("gpt boot compile\\n");return 0;}',
        ], "/mnt/gptprobe", "gpt_build"):
            return
        ask(b, res, "/mnt/gptprobe", "gpt boot compile", 15, "gpt_run")

    with ctx.boot("gpt-reboot", kernel=None, disk=disk,
                  extra=("-boot", "c")) as b:
        if not booted(b, res, "gpt_reboot_prompt"):
            return
        ask(b, res, "/mnt/gptprobe", "gpt boot compile", 15, "gpt_persisted")


def case_headless(ctx, res):
    disk = ctx.disk("headless.img")
    with ctx.boot("headless", disk=disk,
                  extra=("-append", "console=serial")) as b:
        if not booted(b, res, "headless_shell"):
            return
        s = b.serial()
        res.check("serial_only", "console: serial only" in s)
        res.check("no_video_line", "video:" not in s)
        res.check("no_keyboard", "no keyboard or pointer needed" in s)
        res.check("headless_wm_none", "wm:        none" in s)
        res.note("headless_bootlog", "starting user init." in s)
        ask(b, res, "help", "bunix shell. The commands are", 15,
            "headless_help")
        if not compile_lines(b, res, "/h.c", [
                "#include <stdio.h>",
                'int main(){puts("serial ok");return 0;}',
        ], "/h", "headless_build"):
            return
        ask(b, res, "/h", "serial ok", 15, "headless_run")
        ask(b, res, "clear", PROMPT, 15, "headless_clear")
        ask(b, res, "install", "Write to the disk?", 20, "headless_install")
        ask(b, res, "yes", "Bunix is on the disk", 60, "headless_written")
        res.check("no_mbr_duplicate", b.serial().count("ush> install") == 1)

    with ctx.boot("headless-disk", kernel=None, disk=disk, display="none",
                  extra=("-boot", "c", "-vga", "none")) as b:
        if not booted(b, res, "headless_disk_shell"):
            return
        s = b.serial()
        res.check("disk_serial_only", "console: serial only" in s)
        res.check("disk_no_keyboard", "no keyboard or pointer needed" in s)
        res.check("disk_wm_none", "wm:        none" in s)
        if not compile_lines(b, res, "/h.c", [
                "#include <stdio.h>",
                'int main(){puts("disk serial ok");return 0;}',
        ], "/h", "headless_disk_build"):
            return
        ask(b, res, "/h", "disk serial ok", 15, "headless_disk_run")


# Raw disk helpers for the filesystem damage cases.

def rd(path, off, n):
    with open(path, "rb") as f:
        f.seek(off)
        return bytearray(f.read(n))


def wr(path, off, data):
    with open(path, "r+b") as f:
        f.seek(off)
        f.write(data)


def rle(buf, off):
    return struct.unpack_from("<I", buf, off)[0]


def wle(buf, off, val):
    struct.pack_into("<I", buf, off, val & 0xFFFFFFFF)


def crc(buf):
    return zlib.crc32(bytes(buf)) & 0xFFFFFFFF


def dstart(path):
    return rle(rd(path, 0, SECT), RECOFF + 0x10)


def sb_off(path):
    return dstart(path) * SECT


def root_off(path):
    return (dstart(path) + 1) * SECT


def root(path):
    return rd(path, root_off(path), SECT)


def find_entry(buf, name):
    for i in range(buf[0]):
        off = 1 + i * 48
        nlen = buf[off + 1]
        nm = bytes(buf[off + 2:off + 2 + nlen]).decode("ascii", "replace")
        if nm == name:
            return i, off
    raise RuntimeError("entry not found: " + name)


def save_root(path, buf):
    wle(buf, DCRC, crc(buf[:DCRC]))
    wr(path, root_off(path), buf)


def make_log(gen, parent, idx, old, new, count):
    log = bytearray(LOGLEN)
    wle(log, 0, gen)
    wle(log, 4, 1)
    wle(log, 8, parent)
    wle(log, 12, idx)
    wle(log, 16, count)
    wle(log, 20, count)
    log[24:72] = old
    log[72:120] = new
    wle(log, 120, crc(log[:120]))
    return log


def disk_commands(ctx, res, tag, disk, commands):
    with ctx.boot(tag, kernel=None, disk=disk, extra=("-boot", "c")) as b:
        if not booted(b, res, tag + "_boot"):
            return None
        serial = ""
        for name, cmd, needle, timeout in commands:
            if not ask(b, res, cmd, needle, timeout, tag + "_" + name):
                break
        return b.serial()


def case_fsck(ctx, res):
    clean = prepare_probed_disk(ctx, res, "fsck")
    if not clean:
        return

    serial = disk_commands(ctx, res, "fsck-clean", clean,
                           [("check", "fsck", "no problems found", 30)])
    if serial:
        start = serial.rfind("Bunix filesystem check.")
        res.check("clean_report", "superblock: two good copies" in
                  serial[start:])

    bad = ctx.copy_disk(clean, "fsck-bad.img")
    buf = root(bad)
    _, off = find_entry(buf, "diskprobe")
    wle(buf, off + 34, 0xFFFFFFF0)
    save_root(bad, buf)
    serial = disk_commands(ctx, res, "fsck-bad", bad,
                           [("check", "fsck", "file blocks are out of range",
                             30)])
    if serial:
        res.check("bad_problems", "problems: 1" in serial)

    fix = ctx.copy_disk(clean, "fsck-fix.img")
    sb = rd(fix, sb_off(fix), SECT)
    sb[0:SBBACK] = bytearray(SBBACK)
    wr(fix, sb_off(fix), sb)
    serial = disk_commands(ctx, res, "fsck-fix1", fix, [
        ("check", "fsck", "one good copy", 30),
        ("repair", "fsck --fix", "superblock rebuilt", 30),
    ])
    if serial:
        res.check("fix_mount", "one good copy" in serial)
    serial = disk_commands(ctx, res, "fsck-fix2", fix, [
        ("check", "fsck", "no problems found", 30),
        ("program", "/mnt/diskprobe", "disk boot compile", 15),
    ])
    if serial:
        res.check("fix_clean", "two good copies" in serial)

    rollback = ctx.copy_disk(clean, "fsck-rollback.img")
    sb = rd(rollback, sb_off(rollback), SECT)
    buf = root(rollback)
    idx, off = find_entry(buf, "diskprobe")
    old = bytes(buf[off:off + 48])
    new = bytearray(old)
    wle(new, 34, 2)
    wle(new, 38, 1)
    gen = rle(sb, 16) + 1
    wr(rollback, sb_off(rollback) + SBLOG,
       make_log(gen, 1, idx, old, new, buf[0]))
    wle(buf, DGEN, gen - 1)
    save_root(rollback, buf)
    serial = disk_commands(ctx, res, "fsck-rollback", rollback, [
        ("program", "/mnt/diskprobe", "disk boot compile", 15),
        ("check", "fsck", "no problems found", 30),
    ])
    if serial:
        res.check("rollback_recovery",
                  "recovered an interrupted directory write" in serial)

    forward = ctx.copy_disk(clean, "fsck-forward.img")
    sb = rd(forward, sb_off(forward), SECT)
    buf = root(forward)
    idx, off = find_entry(buf, "diskprobe.c")
    old = bytes(buf[off:off + 48])
    new = bytearray(old)
    wle(new, 34, 0)
    wle(new, 38, 0)
    gen = rle(sb, 16) + 1
    wr(forward, sb_off(forward) + SBLOG,
       make_log(gen, 1, idx, old, new, buf[0]))
    buf[off:off + 48] = new
    wle(buf, DGEN, gen)
    save_root(forward, buf)
    serial = disk_commands(ctx, res, "fsck-forward", forward, [
        ("file", "wc -c /mnt/diskprobe.c", "0 /mnt/diskprobe.c", 15),
        ("check", "fsck", "no problems found", 30),
    ])
    if serial:
        res.check("forward_recovery",
                  "recovered an interrupted directory write" in serial)


def case_sources(ctx, res):
    disk = ctx.disk("sources.img")
    if not install_disk(ctx, res, "sources", disk):
        return
    with ctx.boot("sources-boot", kernel=None, disk=disk,
                  extra=("-boot", "c")) as b:
        if not booted(b, res, "sources_prompt"):
            return
        ask(b, res, "ls /usr/src", "tcc", 15, "usr_src_dirs")
        ask(b, res, "ls /usr/src/tcc", "config.h", 15, "tcc_sources")
        ask(b, res, "ls /usr/src/tcc/include", "stdarg.h", 15, "tcc_headers")
        ask(b, res, "ls /usr/src/libc", "stdio.c", 15, "libc_sources")
        ask(b, res, "ls /usr/src/bunix", "test_c.c", 15, "bunix_sources")
        host_size = os.path.getsize(os.path.join(
            os.path.dirname(os.path.dirname(__file__)), "tools", "tcc",
            "tcc.c"))
        ask(b, res, "wc -c /usr/src/tcc/tcc.c", str(host_size), 15,
            "tcc_source_size")
        ask(b, res, "cat /proc/files", "nodes in use", 15, "node_budget")

        if not compile_lines(b, res, "/tmp/readsrc.c", SOURCE_READER,
                             "/tmp/readsrc", "build_source_reader"):
            return
        ask(b, res, "/tmp/readsrc", "/* config.h - build s", 15,
            "read_bundled_source")

        ask(b, res, "tcc -c -nostdlib -I/usr/include -o /tmp/tcc.o "
            "/usr/src/tcc/tcc.c", PROMPT, 180, "compile_tcc_source")
        ask(b, res, "ls /tmp", "tcc.o", 15, "tcc_object_exists")
        ask(b, res, "tcc -c -nostdlib -I/usr/include -o /tmp/stdio.o "
            "/usr/src/libc/stdio.c", PROMPT, 60, "compile_libc_source")
        ask(b, res, "ls /tmp", "stdio.o", 15, "libc_object_exists")
        ask(b, res, "tcc -c -nostdlib -I/usr/include -o /tmp/testc.o "
            "/usr/src/bunix/test_c.c", PROMPT, 60, "compile_bunix_source")
        ask(b, res, "ls /tmp", "testc.o", 15, "bunix_object_exists")
        ask(b, res, "fsck", "no problems found", 30, "fsck_after_sources")
        s = b.serial()
        i = s.rfind("nodes in use")
        res.note("node_report", s[i:i + 40] if i >= 0 else "missing")


def case_registry(ctx, res):
    disk = ctx.disk("registry.img")
    if not install_disk(ctx, res, "registry", disk):
        return
    with ctx.boot("registry-boot", kernel=None, disk=disk,
                  extra=("-boot", "c")) as b:
        if not booted(b, res, "registry_prompt"):
            return
        ask(b, res, "which reg", "/bin/reg", 15, "reg_in_bin")
        if not compile_lines(b, res, "/mnt/regprobe.c", [
                "#include <stdio.h>",
                'int main(void){printf("registry probe\\n");return 0;}',
        ], "/mnt/regprobe", "guest_build"):
            return
        ask(b, res, "/mnt/regprobe", "registry probe", 15, "direct_run")
        ask(b, res, "reg", "reg: empty", 15, "empty_registry")
        ask(b, res, "reg add regprobe /mnt/regprobe /mnt/regprobe.c",
            "registered regprobe", 15, "registered")
        ask(b, res, "reg", "/mnt/apps/regprobe/regprobe", 15, "listed")
        ask(b, res, "reg path regprobe", "/mnt/apps/regprobe/regprobe", 15,
            "resolved")
        ask(b, res, "cat /mnt/apps/registry", "/mnt/apps/regprobe/regprobe",
            15, "manifest")
        ask(b, res, "reg run regprobe", "registry probe", 15, "run_by_name")
        ask(b, res, "fsck", "no problems found", 30, "fsck_after_register")
        ask(b, res, "cat /proc/files", "nodes in use", 15, "node_budget")

    with ctx.boot("registry-reboot", kernel=None, disk=disk,
                  extra=("-boot", "c")) as b:
        if not booted(b, res, "registry_reboot_prompt"):
            return
        ask(b, res, "reg", "/mnt/apps/regprobe/regprobe", 15, "persisted_list")
        ask(b, res, "reg run regprobe", "registry probe", 15,
            "persisted_run")
        ask(b, res, "reg rm regprobe", "removed regprobe", 15, "removed")
        ask(b, res, "reg", "reg: empty", 15, "empty_after_remove")


def case_session(ctx, res):
    with ctx.boot("session") as b:
        if not booted(b, res):
            return
        ask(b, res, "cat /proc/sessions", "0 - gen 0", 15,
            "proc_sessions_initial")
        if not compile_lines(b, res, "/tmp/sessprobe.c", SESSION_PROBE,
                             "/tmp/sessprobe", "session_build"):
            return
        if not ask(b, res, "/tmp/sessprobe", "done", 30, "session_run"):
            return
        ask(b, res, "cat /proc/sessions", "0 rung gen 2", 15,
            "proc_sessions_after")

        s = b.serial().replace("\r", "")
        start = s.rfind("start\n")
        got = s[start:] if start >= 0 else ""
        lines = [line.strip() for line in got.splitlines()]
        maxu = str(2 ** 64 - 1)

        def value(name):
            for line in lines:
                if line.startswith(name + " "):
                    return line[len(name) + 1:]
            return ""

        res.check("initial_record", "0 - gen 0" in got)
        res.check("first_bell", value("bell") == "1")
        res.check("tagged_record", "0 probe gen 1" in got)
        res.check("timeout", value("timeout") == maxu)
        res.check("immediate", value("immediate") == "1")
        pid = value("spawn")
        res.check("spawned", pid.isdigit() and int(pid) != 2 ** 64 - 1)
        res.check("woke", value("woke") == "2")
        res.check("ringer", value("ring") == "2")
        res.check("final_record", "0 rung gen 2" in got)
        res.check("invalid", value("invalid") == maxu + " " + maxu)
        res.check("program_done", "done" in lines)
        res.check("no_cannot_run", "cannot run" not in s)
        res.check("no_duplicate_prompt", "ush> ush>" not in s)


def case_doom(ctx, res):
    with ctx.boot("doom") as b:
        if not booted(b, res):
            return
        s = b.serial()
        res.check("bootlog", "initializing memory" in s and
                  "starting user init." in s)
        res.check("no_zero_stamp", "[0000000]" not in s)
        res.check("no_boot_prefix", "boot:" not in s)
        res.check("no_placeholder", "placeholder" not in s)
        for cmd, want in [
                ("help", "say what can be done"),
                ("version", "Bunix"),
                ("uname -a", "Bunix 0.1 x86_64"),
                ("ls /bin", "cc"),
                ("cat /proc/audio", "audio"),
                ("vol", "volume"),
                ("df", "filesystem"),
                ("free", "free"),
                ("which cc", "cc"),
                ("man cc", "compile"),
                ("history", "uname -a"),
        ]:
            ask(b, res, cmd, want, 15, "cmd_" + cmd.split()[0])

        if not compile_lines(b, res, "/tmp/spawn.c", DOOM_KILLER,
                             "/tmp/spawn", "spawn_source"):
            return
        ask(b, res, "/tmp/spawn", "I_InitGraphics", 20, "doom_spawned")
        time.sleep(6)
        colored = Boot.colored(b.shot("doom"))
        res.note("doom_colored", colored)
        res.check("doom_visible", colored > 0)
        ask(b, res, "uname -a", "Bunix 0.1 x86_64", 15, "shell_after_doom")
        ask(b, res, "ps", PROMPT, 15, "ps_after_doom")
        ask(b, res, "ls /bin", "cc", 15, "programs_after_doom")
        s = b.serial()
        res.check("cannot_run", "cannot run" not in s)
        res.check("duplicate_prompt", "ush> ush>" not in s)


def case_mouse(ctx, res):
    """Real PS/2 movement reaches a program through /dev/mouse."""
    with ctx.boot("mouse") as b:
        if not booted(b, res):
            return
        if not compile_lines(b, res, "/tmp/mouse.c", MOUSE_PROBE,
                             "/tmp/mouse", "mouse_source"):
            return
        b.send("/tmp/mouse")
        # Wait for the guest to poll; the first movement can be lost.
        time.sleep(0.3)
        for i in range(8):
            b.cmd("mouse_move %d %d" % ((i + 1) * 10, (i + 1) * 4), 0.3)
        res.check("mouse_probe_done", b.wait_text("events ", 12))

        events = []
        for line in b.serial().replace("\r", "").splitlines():
            f = line.split()
            if len(f) == 4 and f[0] == "mouse":
                try:
                    events.append((int(f[1]), int(f[2]), int(f[3])))
                except ValueError:
                    pass
        res.note("mouse_events", events)
        res.check("mouse_words", len(events) > 0)
        res.check("mouse_deltas", any(dx != 0 or dy != 0
                                      for dx, dy, _ in events))
        ask(b, res, "version", "Bunix 0.1", 15, "shell_after_mouse")
        s = b.serial()
        res.check("no_cannot_run", "cannot run" not in s)
        res.check("no_duplicate_prompt", "ush> ush>" not in s)


def case_sound(ctx, res):
    """A PCM write plays a block, raises its interrupt, and returns safely."""
    with ctx.boot("sound") as b:
        if not booted(b, res):
            return
        ask(b, res, "cat /proc/audio", "blocks", 15, "audio_status")
        before = audio_counts(b.serial())
        res.check("audio_card", before is not None)
        if before is None:
            return
        res.note("audio_before", before)

        if not compile_lines(b, res, "/tmp/audio.c", AUDIO_PROBE,
                             "/tmp/audio", "audio_source"):
            return
        ask(b, res, "/tmp/audio", "after", 15, "audio_written")
        ask(b, res, "cat /proc/audio", "blocks", 15, "audio_status_after")
        after = audio_counts(b.serial())
        res.note("audio_after", after)
        res.check("audio_blocks", after is not None and after[0] > before[0])
        res.check("audio_irqs", after is not None and after[1] > before[1])
        ask(b, res, "version", "Bunix 0.1", 15, "shell_after_audio")

        s = b.serial().replace("\r", "")
        res.check("no_bad_format", not any(
            line.strip() == "badfmt" for line in s.splitlines()))
        res.check("no_cannot_run", "cannot run" not in s)
        res.check("no_duplicate_prompt", "ush> ush>" not in s)


def case_file_edges(ctx, res):
    """Boundary cases found by users: append, move, copy, sort, seq, tail."""
    with ctx.boot("file-edges") as b:
        if not booted(b, res, "edges_boot"):
            return

        b.send("seq 1 7 3")
        b.wait_text(PROMPT, 15)
        s = b.serial().replace("\r", "")
        res.check("seq_inclusive", "seq 1 7 3\n1\n4\n7\nush> " in s)

        ask(b, res, "seq 13000 > /tmp/edge.txt", PROMPT, 30, "edge_input")
        ask(b, res, "wc -c /tmp/edge.txt", "66894", 15, "edge_size")
        ask(b, res, "write -a /tmp/edge.txt END", "wrote 3 bytes", 15,
            "edge_append")
        ask(b, res, "wc -c /tmp/edge.txt", "66897", 15, "edge_appended_size")
        s = b.serial().replace("\r", "")
        res.check("edge_no_truncate", "wrote 65536 bytes" not in s)

        ask(b, res, "cksum /tmp/edge.txt", "66897", 15, "edge_cksum_large")
        ask(b, res, "seq 13000 > /tmp/tail.txt", PROMPT, 30,
            "edge_tail_input")
        b.send("tail -n 3 /tmp/tail.txt")
        b.wait_text(PROMPT, 15)
        s = b.serial().replace("\r", "")
        res.check("edge_tail_large",
                  "tail -n 3 /tmp/tail.txt\n12998\n12999\n13000\nush> " in s)

        ask(b, res, "seq 1500 > /tmp/numbers", PROMPT, 20, "edge_sort_input")
        ask(b, res, "sort -n /tmp/numbers > /tmp/sorted", PROMPT, 30,
            "edge_sort_run")
        ask(b, res, "wc -l /tmp/sorted", "1500", 15, "edge_sort_all_lines")

        ask(b, res, "cp /tmp/ghost.txt /tmp/copied.txt", "cannot", 15,
            "edge_cp_missing")
        ask(b, res, "ls /tmp/copied.txt", "no such file", 15,
            "edge_cp_no_destination")

        ask(b, res, "touch /tmp/empty", "created", 15, "edge_empty_made")
        ask(b, res, "mv /tmp/empty /tmp/renamed", "moved 0 bytes", 15,
            "edge_mv_empty")
        ask(b, res, "ls /tmp/renamed", "/tmp/renamed", 15,
            "edge_empty_renamed")

        ask(b, res, "write /tmp/same.txt hello", "wrote 5 bytes", 15,
            "edge_self_source")
        ask(b, res, "mv /tmp/same.txt /tmp/same.txt", PROMPT, 15,
            "edge_mv_self")
        ask(b, res, "cat /tmp/same.txt", "hello", 15, "edge_self_kept")

        ask(b, res, "seq 13000 > /tmp/big.txt", PROMPT, 30, "edge_big_input")
        ask(b, res, "mv /tmp/big.txt /tmp/moved.txt", "moved 66894 bytes",
            20, "edge_mv_large")
        ask(b, res, "wc -c /tmp/moved.txt", "66894", 15,
            "edge_mv_large_size")

        s = b.serial().replace("\r", "")
        res.check("no_cannot_run", "cannot run" not in s)
        res.check("no_duplicate_prompt", "ush> ush>" not in s)


def case_perf(ctx, res):
    """Small, stable latency baseline: boot, builtins, and program starts."""
    t0 = time.time()
    with ctx.boot("perf") as b:
        if not booted(b, res, "perf_boot"):
            return
        res.note("boot_seconds", round(time.time() - t0, 2))

        # Relative timing only; QEMU speed varies by machine.
        count = 20
        t0 = time.time()
        ok = True
        for _ in range(count):
            b.send("true")
            if not b.wait_text(PROMPT, 10):
                ok = False
                break
        res.check("builtin_loop", ok)
        res.note("builtin_ms", round(1000.0 * (time.time() - t0) / count, 1))

        # A real program goes through lookup, ELF load, and a new process.
        count = 10
        t0 = time.time()
        ok = True
        for _ in range(count):
            b.send("seq 1 1")
            if not b.wait_text(PROMPT, 15):
                ok = False
                break
        res.check("program_loop", ok)
        res.note("program_ms", round(1000.0 * (time.time() - t0) / count, 1))

        s = b.serial().replace("\r", "")
        res.check("no_cannot_run", "cannot run" not in s)
        res.check("no_duplicate_prompt", "ush> ush>" not in s)


def case_top(ctx, res):
    """The process viewer should describe live work and leave the shell alive."""
    with ctx.boot("top") as b:
        if not booted(b, res, "top_boot"):
            return

        ask(b, res, "top -n 1", "PID COMMAND", 15, "top_snapshot")
        s = b.serial().replace("\r", "")
        res.check("top_header", "Bunix top" in s and "frames free" in s)
        res.check("top_lists_shell", "/sh" in s)

        b.send("top")
        if b.wait_text("q quit", 15):
            res.check("top_interactive", True)
            b.send("q")
            res.check("top_quit", b.wait_text(PROMPT, 10))
        else:
            res.check("top_interactive", False)

        ask(b, res, "version", "Bunix 0.1", 15, "shell_after_top")
        s = b.serial().replace("\r", "")
        res.check("top_no_cannot_run", "cannot run" not in s)
        res.check("top_no_duplicate_prompt", "ush> ush>" not in s)


def case_theme(ctx, res):
    """The desktop reads /usr/etc/theme and repaints when the file changes."""
    with ctx.boot("theme") as b:
        if not booted(b, res, "theme_boot"):
            return
        b.serdrain()
        b.send("wm")
        res.check("theme_wm_prompt", b.wait_text("ush> ", 20))
        res.check("theme_wm_shell",
                  "wm: starting terminal shell" in b.serial())
        time.sleep(1)
        default_shot = b.shot("default")
        default_px = b.color_count(default_shot, (0xC9, 0xC9, 0xC9))
        custom_px = b.color_count(default_shot, (0x10, 0x20, 0x30))
        res.note("default_pixels", default_px)
        res.check("theme_default", default_px > 10000 and custom_px == 0)

        ask(b, res, "theme set desktop 0x102030", "desktop will refresh", 15,
            "theme_set")
        ask(b, res, "theme get desktop", "0x102030", 15, "theme_get")
        time.sleep(0.5)
        changed_shot = b.shot("changed")
        res.note("changed_pixels", b.color_count(changed_shot, (0x10, 0x20, 0x30)))
        res.check("theme_applied", b.color_count(changed_shot,
                  (0x10, 0x20, 0x30)) > 10000)
        res.check("theme_default_gone", b.color_count(changed_shot,
                  (0xC9, 0xC9, 0xC9)) == 0)

        ask(b, res, "theme default", "desktop will refresh", 15, "theme_reset")
        time.sleep(0.5)
        reset_shot = b.shot("reset")
        res.check("theme_reset_applied", b.color_count(reset_shot,
                  (0xC9, 0xC9, 0xC9)) > 10000)

        # Bad keys and values are ignored; the good color stays.
        write_lines(b, res, "/usr/etc/theme", [
            "# hand written",
            "desktop=0x102030",
            "bogus=0xABCDEF",
            "desktop=oops",
        ], "theme_bad_source")
        ask(b, res, "theme reload", "refresh requested", 15,
            "theme_bad_reload")
        time.sleep(0.5)
        bad_shot = b.shot("bad")
        bad_px = b.color_count(bad_shot, (0x10, 0x20, 0x30))
        res.note("bad_pixels", bad_px)
        res.check("theme_bad_keeps_good", bad_px > 10000)

        # A file with no colors leaves the current ones alone.
        write_lines(b, res, "/usr/etc/theme", ["# no colors here"],
                    "theme_empty_source")
        ask(b, res, "theme reload", "refresh requested", 15,
            "theme_empty_reload")
        time.sleep(0.5)
        empty_shot = b.shot("empty")
        res.check("theme_empty_keeps_colors", b.color_count(empty_shot,
                  (0x10, 0x20, 0x30)) > 10000)

        # A missing file is safe; an explicit default restores the look.
        ask(b, res, "rm /usr/etc/theme", "removed", 15, "theme_remove")
        ask(b, res, "theme reload", "refresh requested", 15,
            "theme_missing_reload")
        time.sleep(0.5)
        missing_shot = b.shot("missing")
        res.check("theme_missing_keeps_colors", b.color_count(missing_shot,
                  (0x10, 0x20, 0x30)) > 10000)
        ask(b, res, "theme default", "desktop will refresh", 15,
            "theme_recreate")
        time.sleep(0.5)
        recreated_shot = b.shot("recreated")
        res.check("theme_recreate_applied", b.color_count(recreated_shot,
                  (0xC9, 0xC9, 0xC9)) > 10000)

        ask(b, res, "version", "Bunix 0.1", 15, "shell_after_theme")
        s = b.serial().replace("\r", "")
        res.check("theme_no_cannot_run", "cannot run" not in s)
        res.check("theme_no_duplicate_prompt", "ush> ush>" not in s)


def mei_raw(b, data, pause=0.15):
    """Send editor keystrokes without the newline send() would add."""
    b.ser.sendall(data)
    time.sleep(pause)


def output_after(s, command, index=0):
    """Take one shell output that follows a command echo."""
    parts = s.split(command)
    if len(parts) <= index + 1:
        return ""
    return parts[index + 1].split(PROMPT, 1)[0]


def open_mei(b, res, path, name):
    b.send("mei " + path)
    return res.check(name, b.wait_text("^S save", 15))


def case_mei(ctx, res):
    """The editor saves whole files, guards quitting and reads keys safely."""
    with ctx.boot("mei") as b:
        if not booted(b, res, "mei_boot"):
            return
        write_lines(b, res, "/tmp/mei.txt", ["one", "two"], "mei_source_written")

        # A first Ctrl-Q warns, a second one leaves the file alone.
        if not open_mei(b, res, "/tmp/mei.txt", "mei_open"):
            return
        mei_raw(b, b"X")
        mei_raw(b, b"\x11")
        res.check("mei_quit_warning", b.wait_text("unsaved changes", 10))
        mei_raw(b, b"\x11")
        res.check("mei_quit_guard", b.wait_text("mei: left", 10))
        ask(b, res, "cat /tmp/mei.txt", "two", 15, "mei_shell_after_quit")
        s = b.serial().replace("\r", "")
        res.check("mei_discard_kept_file",
                  output_after(s, "cat /tmp/mei.txt").startswith("\none\ntwo"))

        # Ctrl-S writes the whole buffer and Ctrl-X saves and leaves.
        if not open_mei(b, res, "/tmp/mei.txt", "mei_reopen"):
            return
        mei_raw(b, b"Z")
        mei_raw(b, b"\x13")
        res.check("mei_save", b.wait_text("mei: wrote", 10))
        mei_raw(b, b"\x18")
        res.check("mei_ctrl_x_quits", b.wait_text("mei: left", 10))
        ask(b, res, "cat /tmp/mei.txt", "Zone", 15, "mei_saved_content")

        # Escape, CSI cursor keys and modified Home/End must not hang or type.
        if not open_mei(b, res, "/tmp/mei.txt", "mei_open_keys"):
            return
        mei_raw(b, b"\x1b", 0.25)
        mei_raw(b, b"\x1b[A\x1b[B\x1b[1;5~\x1b[4;5~", 0.4)
        mei_raw(b, b"\x11")
        res.check("mei_escape_and_csi", b.wait_text("mei: left", 10))
        ask(b, res, "cat /tmp/mei.txt", "Zone", 15, "mei_keys_untyped")
        s = b.serial().replace("\r", "")
        keyed = output_after(s, "cat /tmp/mei.txt", 1)
        res.check("mei_keys_no_junk", keyed.startswith("\nZone\ntwo"))

        # A wide line keeps the cursor on screen and reports its real column.
        if not open_mei(b, res, "/tmp/mei.txt", "mei_open_wide"):
            return
        mei_raw(b, b"Q" * 90, 0.5)
        s = b.serial().replace("\r", "")
        res.check("mei_wide_line_col", "col 91" in s)
        res.check("mei_wide_scroll", "<" in s and ">" in s)
        mei_raw(b, b"\x11")
        mei_raw(b, b"\x11")
        res.check("mei_wide_quit", b.wait_text("mei: left", 10))

        # A file too large for the editor opens read-only, and stays that way.
        ask(b, res, "seq 1 30000 > /tmp/mei-big.txt", PROMPT, 30,
            "mei_big_source")
        b.send("mei /tmp/mei-big.txt")
        res.check("mei_big_readonly", b.wait_text("file is too large", 15))
        mei_raw(b, b"\x18")
        res.check("mei_big_save_refused", b.wait_text("read-only", 10))
        mei_raw(b, b"\x11")
        res.check("mei_big_quit", b.wait_text("mei: left", 10))
        ask(b, res, "wc -l /tmp/mei-big.txt", "30000", 15, "mei_big_untouched")

        ask(b, res, "version", "Bunix 0.1", 15, "shell_after_mei")
        s = b.serial().replace("\r", "")
        res.check("mei_no_cannot_run", "cannot run" not in s)
        res.check("mei_no_duplicate_prompt", "ush> ush>" not in s)


def case_net(ctx, res):
    # Host services on loopback, reached from the guest at 10.0.2.2.
    import threading
    from http.server import BaseHTTPRequestHandler, HTTPServer

    def tcp_echo():
        srv = socket.socket()
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("0.0.0.0", 19002))
        srv.listen(5)
        while True:
            try:
                conn, _ = srv.accept()
            except OSError:
                return
            try:
                data = conn.recv(4096)
                if data:
                    conn.sendall(b"echo:" + data)
            except OSError:
                pass
            conn.close()

    def udp_echo():
        srv = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("0.0.0.0", 19001))
        while True:
            try:
                data, addr = srv.recvfrom(4096)
            except OSError:
                return
            srv.sendto(b"echo:" + data, addr)

    class Page(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.0"

        def do_GET(self):
            if self.path == "/next":
                body = b"<html><body><p>secondpagehere</p></body></html>"
            else:
                body = (b"<html><body><p>bunixwebpage marker</p>"
                        b'<p><a href="/next">next page</a></p></body></html>')
            self.send_response(200)
            self.send_header("Content-Type", "text/html")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *args):
            pass

    threading.Thread(target=tcp_echo, daemon=True).start()
    threading.Thread(target=udp_echo, daemon=True).start()
    threading.Thread(
        target=lambda: HTTPServer(("0.0.0.0", 18080), Page).serve_forever(),
        daemon=True).start()
    time.sleep(0.3)

    extra = ("-netdev", "user,id=n0", "-device", "e1000,netdev=n0")
    with ctx.boot("net", extra=extra) as b:
        if not booted(b, res, "net_boot_prompt"):
            return
        s = b.serial()
        res.check("net_boot_line", "e1000" in s)
        ask(b, res, "ifconfig", "addr 10.0.2.15", 15, "ifconfig")
        ask(b, res, "route", "route default via 10.0.2.2", 15, "route")
        ask(b, res, "dhcp", "dhcp: got 10.0.2.", 30, "dhcp")
        ask(b, res, "ping -c 2 10.0.2.2", "2 received", 20, "ping")
        ask(b, res, "nslookup localhost", "-> 127.0.0.1", 15, "nslookup")

        b.send("nc 10.0.2.2 19002")
        time.sleep(1.0)
        b.send("hello-tcp")
        res.check("nc_tcp_echo", b.wait_text("echo:hello-tcp", 15))
        b.send("echo backinshell1")
        res.check("nc_tcp_exit", b.wait_text("backinshell1", 15))

        b.send("nc -u 10.0.2.2 19001")
        time.sleep(1.0)
        b.send("hello-udp")
        res.check("nc_udp_echo", b.wait_text("echo:hello-udp", 15))
        b.ser.sendall(b"\x03")
        time.sleep(0.5)
        b.send("echo backinshell2")
        res.check("nc_udp_ctrlc", b.wait_text("backinshell2", 15))

        ask(b, res, "httpget http://10.0.2.2:18080/page",
            "bunixwebpage", 20, "httpget")
        ask(b, res, "netstat", "addr 10.0.2.15", 15, "netstat")
        s = b.serial()
        res.check("net_no_duplicate_prompt", "ush> ush>" not in s)


def case_cfg(ctx, res):
    # bunix.cfg arrives as a multiboot module (-initrd): the resolution
    # comes up at 800x600 and /dev/cfg carries the same settings.
    cfg = ctx.host_path("bunix.cfg")
    with open(cfg, "w") as f:
        f.write("width=800\nheight=600\nhostname=testbox\n")
    extra = ("-netdev", "user,id=n0", "-device", "e1000,netdev=n0",
             "-initrd", cfg)
    with ctx.boot("cfg", extra=extra) as b:
        if not booted(b, res, "cfg_boot_prompt"):
            return
        res.check("cfg_resolution", "800x600" in b.serial())
        ask(b, res, "cat /dev/cfg", "hostname=testbox", 15, "cfg_devcfg")
        ask(b, res, "hostname", "testbox", 15, "cfg_hostname")
        ask(b, res, 'echo "hostname=other" > /dev/cfg', PROMPT, 15,
            "cfg_write")
        ask(b, res, "hostname", "other", 15, "cfg_hostname_written")
        ask(b, res, "cat /dev/cfg", "width=800", 15, "cfg_width_kept")

    # The same file on the boot disk fills in settings on later boots.
    disk = ctx.disk("cfg.img")
    with ctx.boot("cfgdisk", disk=disk) as b:
        if not booted(b, res, "cfgdisk_boot_prompt"):
            return
        ask(b, res, 'echo "hostname=diskbox" > /mnt/bunix.cfg', PROMPT, 15,
            "cfgdisk_write")
    with ctx.boot("cfgdisk2", disk=disk) as b:
        if not booted(b, res, "cfgdisk2_boot_prompt"):
            return
        ask(b, res, "hostname", "diskbox", 15, "cfgdisk_hostname")


def case_tuxbun(ctx, res):
    # /tuxhello is a static Linux ELF (tests/fixtures/tuxhello.s): it
    # checks arch_prctl+TLS, uname, brk, clock_gettime, mmap and getpid
    # through the TuxBun translation table, then prints its verdict.
    with ctx.boot("tuxbun") as b:
        if not booted(b, res, "tuxbun_boot_prompt"):
            return
        ask(b, res, "/tuxhello", "TUXBUN_OK", 20, "tuxbun_hello")
        ask(b, res, "echo alive", "alive", 15, "tuxbun_shell_alive")


def case_sigtest(ctx, res):
    # /sigtest is a static Linux ELF (tests/fixtures/sigtest.s): it installs
    # a signal handler via rt_sigaction, sends itself SIG(1) via kill, and
    # verifies the handler ran before returning to userspace (prints SIG_OK).
    with ctx.boot("tuxbun") as b:
        if not booted(b, res, "sigtest_boot_prompt"):
            return
        ask(b, res, "/sigtest", "SIG_OK", 20, "sigtest_delivery")


def case_futex(ctx, res):
    # /futex_test is a static Linux ELF (tests/fixtures/futex_test.s): it
    # verifies FUTEX_WAIT with an absolute timeout already in the past returns
    # ETIMEDOUT (-110) immediately instead of blocking forever.
    with ctx.boot("tuxbun") as b:
        if not booted(b, res, "futex_test_boot_prompt"):
            return
        ask(b, res, "/futex_test", "FUTEX_OK", 20, "futex_abs_timeout")


def case_socktest(ctx, res):
    # /socktest is a static Linux ELF (tests/fixtures/socktest.s): it
    # exercises socket/bind/listen/accept/connect/sendto/close through the
    # TuxBun translation table onto the Bunix net stack.
    with ctx.boot("tuxbun") as b:
        if not booted(b, res, "socktest_boot_prompt"):
            return
        ask(b, res, "/socktest", "SOCK_OK", 25, "socktest_syscalls")


def case_sockopt(ctx, res):
    # /sockopt is a static Linux ELF (tests/fixtures/sockopt_test.s): it
    # exercises getsockname/getpeername/getsockopt through the TuxBun
    # translation table onto the Bunix net stack.
    with ctx.boot("tuxbun") as b:
        if not booted(b, res, "sockopt_boot_prompt"):
            return
        ask(b, res, "/sockopt", "SOCKOPT OK", 25, "sockopt_syscalls")


def case_polltest(ctx, res):
    # /polltest is a static Linux ELF (tests/fixtures/polltest.s): it
    # exercises poll/epoll_create1/epoll_ctl/epoll_wait/epoll_pwait through
    # the TuxBun translation table.
    with ctx.boot("tuxbun") as b:
        if not booted(b, res, "polltest_boot_prompt"):
            return
        ask(b, res, "/polltest", "POLL_OK", 25, "polltest_epoll")


def case_hello_static(ctx, res):
    # /hello is a real static Linux C application compiled with gcc -static.
    # Tests argv handling, write, exit code.
    with ctx.boot("tuxbun") as b:
        if not booted(b, res, "hello_boot_prompt"):
            return
        ask(b, res, "/hello", ">>>HELLO_BASIC<<<", 20, "hello_basic")
        ask(b, res, "/hello arg123", "arg123", 10, "hello_argv")


def case_dynhello(ctx, res):
    # /dynhello is a dynamic Linux ELF (tests/fixtures/dynhello.s) that
    # uses /lib/ld-linux-x86-64.so.2 as its interpreter. Exercises ld.so
    # segment loading + R_X86_64_RELATIVE relocations.
    with ctx.boot("tuxbun") as b:
        if not booted(b, res, "dynhello_boot_prompt"):
            return
        # First check if file is accessible by trying to execute it
        # Use shell to capture output (may fail if ld.so fails)
        b.send("ls -la /dynhello\n")
        ok = b.wait_text("dynhello", 10)
        res.check("dynhello_ls", ok)
        # Also check if ld.so exists
        b.send("ls -la /lib/ld-linux-x86-64.so.2\n")
        ok = b.wait_text("ld-linux", 10)
        res.check("ldso_exists", ok)
        # Try executing with more detail
        b.send("/dynhello\n")
        # Wait for either success or error message
        ok = b.wait_text("DYNHELLO_OK", 5)
        res.check("dynhello_direct", ok)
        if not ok:
            # Check if "cannot run" was printed
            b.send("\n")
            b.wait_text(PROMPT, 5)
            # Now check what error was printed - look for "cannot run"
            ok2 = b.wait_text("cannot run", 2)
            res.check("dynhello_cannot_run", ok2)
            # Now check exit code
            b.send("echo EXIT_CODE=$?\n")
            ok3 = b.wait_text("EXIT_CODE", 5)
            res.check("dynhello_exit_code", ok3)
            # Try to capture the actual exit code value
            b.send("echo $?\n")
            b.wait_text(PROMPT, 5)
        # Also check if ld.so exists
        b.send("ls -la /lib/ld-linux-x86-64.so.2\n")
        b.wait_text("ld-linux", 10)


CASES = [
    ("shell", case_shell, False),
    ("perf", case_perf, False),
    ("top", case_top, False),
    ("theme", case_theme, False),
    ("bao", case_bao, False),
    ("mei", case_mei, False),
    ("file-edges", case_file_edges, False),
    ("cc", case_cc, False),
    ("installer", case_installer, False),
    ("disk", case_disk, False),
    ("gpt", case_gpt, True),
    ("headless", case_headless, True),
    ("fsck", case_fsck, False),
    ("sources", case_sources, True),
    ("registry", case_registry, False),
    ("session", case_session, False),
    ("mouse", case_mouse, False),
    ("sound", case_sound, False),
    ("net", case_net, False),
    ("cfg", case_cfg, False),
    ("tuxbun", case_tuxbun, False),
    ("sigtest", case_sigtest, False),
    ("futex", case_futex, False),
    ("socktest", case_socktest, False),
    ("sockopt", case_sockopt, False),
    ("polltest", case_polltest, False),
    ("hello_static", case_hello_static, False),
    ("dynhello", case_dynhello, False),
    ("doom", case_doom, True),
]


def by_name(name):
    for entry in CASES:
        if entry[0] == name:
            return entry[1]
    raise KeyError(name)
