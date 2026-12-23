"""QEMU regression cases for Bunix; shell commands only, no test hooks."""
import array
import hashlib
import os
import re
import shutil
import socket
import struct
import subprocess
import time
import zlib

from qemu import (Boot, SkipCase, ppm_expected_size, ppm_near, ppm_pixels,
                  ppm_size, ppm_text)

PROMPT = "ush> "

PROBE_LINES = [
    "#include <stdio.h>",
    'int main(void){printf("disk boot compile\\n");return 0;}',
]

RNG_PROBE = [
    "#include <stdio.h>",
    "#include <syscalls.h>",
    "int main(void){",
    "unsigned char b[300];",
    "for (int i=0;i<300;i++) b[i]=0xAA;",
    "long r=(long)syscall2(SYS_GETRANDOM,(uint64_t)b,300);",
    "unsigned same=0;",
    "for (int i=0;i<300;i++) if (b[i]==0xAA) same++;",
    "int filled=same<30;",
    "long z=(long)syscall2(SYS_GETRANDOM,(uint64_t)b,0);",
    "long bad=(long)syscall2(SYS_GETRANDOM,0x40000000,8);",
    'printf("r=%ld filled=%d z=%ld bad=%ld\\n",r,filled,z,bad);',
    "return 0;",
    "}",
]

SHTEST_PROBE = [
    "#include <stdio.h>",
    "#include <dev.h>",
    "#include <syscalls.h>",
    "int main(void){",
    "int s=bunix_socket(1);",
    "int c=bunix_connect(s,0x0A000202,19003);",
    "uint64_t end=bunix_millis()+5000;",
    "while(bunix_millis()<end && !bunix_pollnet(s,1)) bunix_yield();",
    "long w=bunix_sendto(s,\"ping\",4,0,0);",
    "int d=bunix_sock_shutdown(s,1);",
    "char b[64]; uint32_t ip; uint16_t p; long r=-1;",
    "end=bunix_millis()+5000;",
    "while(bunix_millis()<end){",
    "r=bunix_recvfrom(s,b,sizeof b-1,&ip,&p);",
    "if(r>0) break;",
    "bunix_yield();",
    "}",
    "if(r>0) b[r]=0; else b[0]=0;",
    'printf("w=%ld c=%d d=%d r=%ld data=%s\\n",w,c,d,r,b);',
    "return 0;",
    "}",
]

BULK_PROBE = [
    "#include <stdio.h>",
    "#include <dev.h>",
    "#include <syscalls.h>",
    "int main(void){",
    "int s=bunix_socket(1);",
    "int c=bunix_connect(s,0x0A000202,19004);",
    "uint64_t end=bunix_millis()+8000;",
    "while(bunix_millis()<end && !bunix_pollnet(s,1)) bunix_yield();",
    "static char chunk[4096];",
    "for(int i=0;i<4096;i++) chunk[i]='A';",
    "int left=65536;",
    "end=bunix_millis()+15000;",
    "while(left>0 && bunix_millis()<end){",
    "long n=bunix_sendto(s,chunk,left<4096?left:4096,0,0);",
    "if(n>0) left-=n; else bunix_yield();",
    "}",
    "int d=bunix_sock_shutdown(s,1);",
    "char line[32]; int ln=0;",
    "end=bunix_millis()+20000;",
    "while(ln<31 && bunix_millis()<end){",
    "char one; long r=bunix_recvfrom(s,&one,1,0,0);",
    "if(r!=1){ bunix_yield(); continue; }",
    "if(one=='\\n') break;",
    "line[ln++]=one;",
    "}",
    "line[ln]=0;",
    "long total=0; int ok=1; char tail[4]={0,0,0,0};",
    "end=bunix_millis()+60000;",
    "while(total<131076 && bunix_millis()<end){",
    "char tmp[1024]; long r=bunix_recvfrom(s,tmp,sizeof tmp,0,0);",
    "if(r<=0){ bunix_yield(); continue; }",
    "for(long k=0;k<r;k++){",
    "if(total<131072 && (unsigned char)tmp[k]!=(unsigned char)(total&0xFF)) ok=0;",
    "tail[total%4]=tmp[k]; total++;",
    "}",
    "}",
    'printf("c=%d d=%d left=%d line=%s total=%ld ok=%d tail=%c%c%c\\n",',
    "c,d,left,line,total,ok,tail[0],tail[1],tail[2]);",
    "return 0;",
    "}",
]

SLOW_PROBE = [
    "#include <stdio.h>",
    "#include <dev.h>",
    "#include <syscalls.h>",
    "int main(void){",
    "int s=bunix_socket(1);",
    "bunix_connect(s,0x0A000202,19004);",
    "while(!bunix_pollnet(s,1)) bunix_yield();",
    "bunix_sock_shutdown(s,1);",
    "uint64_t end=bunix_millis()+3000;",
    "while(bunix_millis()<end) bunix_yield();",
    "long total=0; int ok=1; int skip=6; static char tmp[700];",
    "for(;;){",
    "long r=bunix_recvfrom(s,tmp,sizeof tmp,0,0);",
    "if(r==-1){ bunix_yield(); continue; }",
    "if(r<=0) break;",
    "for(long k=0;k<r;k++,total++){",
    "long at=total-skip;",
    "if(at>=0 && at<131072 && (unsigned char)tmp[k]!=(at&0xFF)) ok=0;",
    "}",
    "}",
    'printf("slow total=%ld ok=%d\\n",total,ok);',
    "return 0;",
    "}",
]

HOLD_PROBE = [
    "#include <syscalls.h>",
    "int main(void){",
    "int s=bunix_socket(1);",
    "bunix_connect(s,0x0A000202,7);",
    "for(;;) bunix_yield();",
    "}",
]

THIEF_PROBE = [
    "#include <stdio.h>",
    "#include <syscalls.h>",
    "int main(void){",
    "int n=0; char c;",
    "for(int s=0;s<32;s++){",
    "if(bunix_recvfrom(s,&c,1,0,0)>=0) n++;",
    "if(bunix_sendto(s,\"x\",1,0,0)>0) n++;",
    "if(bunix_sock_shutdown(s,2)>0) n++;",
    "if(bunix_sockclose(s)>0) n++;",
    "}",
    'printf("stolen=%d\\n",n);',
    "return 0;",
    "}",
]

USERCOPY_PROBE = [
    "#include <stdio.h>",
    "#include <syscalls.h>",
    "int main(void){",
    "char out[32];",
    "uint64_t bad=0x40000000;",
    "long a=bunix_readfile(\"/hello\",(void*)bad,8);",
    "long b=bunix_readfile(\"/hello\",out,8);",
    "long c=bunix_writefile(\"/tmp/uc.txt\",(void*)bad,8);",
    "long d=(long)bunix_write((void*)bad,8);",
    "long f=bunix_stat(\"/hello\",0);",
    'printf("a=%ld b=%ld c=%ld d=%ld f=%ld\\n",a,b,c,d,f);',
    "return 0;",
    "}",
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

# OPL3 register writes through /dev/opl: reset, OPL3 enable, and key-off.
OPL_PROBE = [
    "#include <stdio.h>",
    "#include <dev.h>",
    "int main(void){",
    "unsigned char t[]={0,1,0x20,0,8,0,1,5,1,",
    "0,0xA0,0,0,0xB0,0};",
    'if(bunix_opl_write(t,sizeof t)!=(ssize_t)sizeof t){',
    'printf("badwrite\\n");',
    "return 1;",
    "}",
    'printf("oplok\\n");',
    "return 0;",
    "}",
]

# A WAV bigger than play's old single-buffer limit (262144 bytes).
LONG_WAV_PROBE = [
    "#include <stdio.h>",
    "#include <string.h>",
    "#include <syscalls.h>",
    "static unsigned char wav[300044];",
    "static void le16(unsigned char *p,unsigned v){",
    "p[0]=(unsigned char)v;p[1]=(unsigned char)(v>>8);",
    "}",
    "static void le32(unsigned char *p,unsigned v){",
    "p[0]=(unsigned char)v;p[1]=(unsigned char)(v>>8);",
    "p[2]=(unsigned char)(v>>16);p[3]=(unsigned char)(v>>24);",
    "}",
    "int main(void){",
    "int i;",
    "memset(wav,0,sizeof wav);",
    'memcpy(wav,"RIFF",4);le32(wav+4,sizeof wav-8);',
    'memcpy(wav+8,"WAVE",4);',
    'memcpy(wav+12,"fmt ",4);le32(wav+16,16);',
    "le16(wav+20,1);le16(wav+22,2);",
    "le32(wav+24,44100);le32(wav+28,44100*4);",
    "le16(wav+32,4);le16(wav+34,16);",
    'memcpy(wav+36,"data",4);le32(wav+40,300000);',
    "for(i=44;i<(int)sizeof wav;i++)wav[i]=(unsigned char)(i*7);",
    'if(bunix_writefile("/tmp/long.wav",wav,sizeof wav)!=(ssize_t)sizeof wav){',
    'printf("badwrite\\n");',
    "return 1;",
    "}",
    'printf("wavready\\n");',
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


def find_parted():
    exe = shutil.which("parted")
    if exe:
        return exe
    for path in ("/usr/sbin/parted", "/sbin/parted"):
        if os.path.exists(path):
            return path
    return None


def case_gpt(ctx, res):
    parted = find_parted()
    if not parted:
        raise SkipCase("parted is not installed")
    disk = ctx.disk("gpt.img")
    subprocess.run([parted, "-s", disk, "mklabel", "gpt",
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
    info = subprocess.run([parted, "-s", disk, "print"],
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


def case_boot(ctx, res):
    with ctx.boot("boot") as b:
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


def case_opl(ctx, res):
    """Programs the OPL3 through /dev/opl and returns to the shell."""
    with ctx.boot("opl") as b:
        if not booted(b, res):
            return
        if not compile_lines(b, res, "/tmp/opl.c", OPL_PROBE,
                             "/tmp/opl", "opl_source"):
            return
        ask(b, res, "/tmp/opl", "oplok", 30, "opl_written")
        ask(b, res, "version", "Bunix 0.1", 15, "shell_after_opl")
        s = b.serial().replace("\r", "")
        res.check("no_cannot_run", "cannot run" not in s)
        res.check("no_bad_write", not any(
            line.strip() == "badwrite" for line in s.splitlines()))
        res.check("no_duplicate_prompt", "ush> ush>" not in s)


def case_play(ctx, res):
    """play streams a WAV larger than one buffer to the audio device."""
    with ctx.boot("play") as b:
        if not booted(b, res):
            return
        ask(b, res, "cat /proc/audio", "blocks", 15, "audio_status")
        before = audio_counts(b.serial())
        res.check("audio_card", before is not None)
        if before is None:
            return
        res.note("audio_before", before)

        if not compile_lines(b, res, "/tmp/mkwav.c", LONG_WAV_PROBE,
                             "/tmp/mkwav", "wav_source"):
            return
        ask(b, res, "/tmp/mkwav", "wavready", 60, "wav_written")
        ask(b, res, "play /tmp/long.wav", PROMPT, 60, "wav_played")

        ask(b, res, "cat /proc/audio", "blocks", 15, "audio_status_after")
        after = audio_counts(b.serial())
        res.note("audio_after", after)
        res.check("audio_blocks", after is not None and after[0] > before[0])
        ask(b, res, "version", "Bunix 0.1", 15, "shell_after_play")

        s = b.serial().replace("\r", "")
        res.check("no_cannot_run", "cannot run" not in s)
        res.check("no_play_error", "play: " not in s)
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
        default_px = b.color_count(default_shot, (0x77, 0x77, 0x77))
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
                  (0x77, 0x77, 0x77)) == 0)

        ask(b, res, "theme default", "desktop will refresh", 15, "theme_reset")
        time.sleep(0.5)
        reset_shot = b.shot("reset")
        res.check("theme_reset_applied", b.color_count(reset_shot,
                  (0x77, 0x77, 0x77)) > 10000)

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
                  (0x77, 0x77, 0x77)) > 10000)

        ask(b, res, "version", "Bunix 0.1", 15, "shell_after_theme")
        s = b.serial().replace("\r", "")
        res.check("theme_no_cannot_run", "cannot run" not in s)
        res.check("theme_no_duplicate_prompt", "ush> ush>" not in s)


REPAINT_PROBE = [
    "#include <stdio.h>",
    "#include <syscalls.h>",
    "#include <dev.h>",
    "int main(void){",
    "char b[40];",
    "for(int i=0;;i++){",
    "bunix_sleepms(2000);",
    "int n=sprintf(b,\"desktop=0x%06X\\n\",0x777777+(i&1));",
    "bunix_writefile(\"/usr/etc/theme\",b,n);",
    "}}",
]

ROWS_PROBE = [
    "#include <stdio.h>",
    "#include <syscalls.h>",
    "int main(void){",
    "unsigned r=0,c=0;",
    "bunix_screen(&r,&c);",
    "printf(\"rows=%u cols=%u\\n\",r,c);",
    "return 0;",
    "}",
]


BURST_PROBE = [
    "#include <stdio.h>",
    "#include <syscalls.h>",
    "#include <dev.h>",
    "int main(int argc,char**argv){",
    "uint32_t w,h,a,b,*px; uint64_t id; (void)argc;",
    "if(bunix_win_map(argv[1],&w,&h,&px,&id)!=0) return 1;",
    "uint32_t c=argv[1][0]=='a'?0xFF0000:0x0000FF;",
    "for(;;){",
    "for(int n=0;n<120;n++){",
    "bunix_win_dims(&w,&h);",
    "for(uint32_t i=0;i<w*h;i++) px[i]=c^(n<<9);",
    "bunix_flip(id); }",
    "for(uint32_t i=0;i<w*h/2;i++) px[i]=0x00FF00;",
    "do { bunix_sleepms(50); bunix_win_dims(&a,&b); }",
    "while(a==w&&b==h);",
    "}}",
]


def case_wm_frames(ctx, res):
    """A window keeps the last finished frame, never one still being drawn."""
    with ctx.boot("frames") as b:
        if not booted(b, res):
            return
        if not compile_lines(b, res, "/tmp/s.c", BURST_PROBE, "/tmp/s",
                             "burst_probe"):
            return
        w = Browser(b)
        last = {"a": b"\xff\xee\x00", "b": b"\x00\xee\xff"}

        def drag(x, y, x1, y1, button=1):
            w.move(x, y)
            b.cmd("mouse_button %d" % button, 0.15)
            w.move(x1, y1)
            b.cmd("mouse_button 0", 0.2)

        def filled(name, x, y, x1, y1, timeout=20):
            def test():
                b.serdrain()
                w.look()
                data = ppm_pixels(w.path)
                return all(data[(row * 1024 + x) * 3:(row * 1024 + x1) * 3]
                           == last[name] * (x1 - x) for row in range(y, y1))
            return until(test, timeout)

        b.serdrain()
        b.send("wm")
        if not res.check("starts", b.wait_text(PROMPT, 20)):
            return
        w.move(4, 4)
        b.send("/tmp/s a &")
        res.check("last_frame", filled("a", 192, 184, 832, 584))
        time.sleep(0.5)
        w.move(400, 400)
        w.move(4, 4)
        res.check("unfinished_stays_hidden",
                  filled("a", 192, 184, 832, 584, 1))

        drag(188, 400, 40, 400)
        w.move(4, 4)
        res.check("last_frame_resized", filled("a", 44, 184, 832, 584))

        drag(300, 181, 300, 401, 2)
        w.tap(900, 230)
        b.send("/tmp/s b &")
        time.sleep(0.3)
        drag(41, 650, 81, 650)
        w.move(4, 4)
        res.check("both_finish_b", filled("b", 192, 184, 832, 360))
        res.check("both_finish_a", filled("a", 90, 600, 820, 740))

        w.tap(900, 230)
        ask(b, res, "killall -KILL s", PROMPT, 10, "killed")
        time.sleep(0.5)
        w.move(4, 4)
        res.check("windows_gone",
                  b.color_count(b.shot("gone"), tuple(last["a"])) == 0
                  and b.color_count(b.shot("gone"), tuple(last["b"])) == 0)


def case_bao(ctx, res):
    """The tiling desktop gives every window a tile and takes it back."""
    with ctx.boot("bao") as b:
        if not booted(b, res):
            return
        if not compile_lines(b, res, "/tmp/size.c", ROWS_PROBE, "/tmp/size",
                             "size_probe"):
            return
        w = Browser(b)

        def pixel(x, y):
            b.serdrain()
            w.look()
            at = (y * 1024 + x) * 3
            return ppm_pixels(w.path)[at:at + 3]

        b.serdrain()
        b.send("bao")
        if not res.check("starts", b.wait_text(PROMPT, 20)):
            return
        ask(b, res, "/tmp/size", "rows=44 cols=83", 10, "fills_screen")
        b.serdrain()
        b.send("abaco")
        res.check("program_tiled", until(
            lambda: pixel(400, 755) == b"\xdc\xdc\xdc", 10))
        b.ser.sendall(b"\x1b")
        time.sleep(0.3)
        b.ser.sendall(b"q")
        res.check("back_to_shell", b.wait_text(PROMPT, 10))
        ask(b, res, "/tmp/size", "rows=44 cols=83", 10, "fills_again")


def case_wm(ctx, res):
    """The menu opens on the empty desktop and acts on the window picked."""
    menu, edge, idle = (0xEA, 0xFF, 0xEA), (0x55, 0xAA, 0xAA), (0x9E, 0xEE, 0xEE)
    new, resize, move, delete, hide, leave, first = range(7)
    with ctx.boot("wm") as b:
        if not booted(b, res):
            return
        if not compile_lines(b, res, "/tmp/r.c", REPAINT_PROBE, "/tmp/r",
                             "repaint_probe"):
            return
        if not compile_lines(b, res, "/tmp/size.c", ROWS_PROBE, "/tmp/size",
                             "size_probe"):
            return
        w = Browser(b)

        def snap():
            b.serdrain()
            time.sleep(0.2)
            w.look()
            return ppm_pixels(w.path)

        def count(rgb):
            snap()
            return b.color_count(w.path, rgb)

        def place():
            data = snap()
            at = next(i for i in range(0, len(data), 3)
                      if data[i:i + 3] == bytes(edge)) // 3
            return at % 1024, at // 1024

        def pick(item):
            w.tap(40, 30, 2)
            w.tap(80, 30 + 14 + 20 * item)

        def drag(x, y, x1, y1, button=1):
            w.move(x, y)
            b.cmd("mouse_button %d" % button, 0.15)
            w.move(x1, y1)
            time.sleep(0.2)
            b.cmd("mouse_button 0", 0.2)

        def shells():
            b.serdrain()
            b.send("ps")
            time.sleep(0.5)
            return b.serial().rsplit("ush> ps", 1)[-1].count("/sh")

        b.serdrain()
        b.send("wm")
        if not res.check("starts", b.wait_text(PROMPT, 20)):
            return
        ask(b, res, "/tmp/size", "rows=22 cols=80", 10, "program_size")
        w.move(500, 400)
        b.serdrain()
        b.send("clear")
        b.send("seq 1 60")
        b.wait_text("60", 10)
        bottom = snap()
        for _ in range(3):
            b.cmd("mouse_move 0 0 1", 0.2)
        res.check("wheel_scrolls_back", snap() != bottom)
        for _ in range(3):
            b.cmd("mouse_move 0 0 -1", 0.2)
        res.check("wheel_returns", snap() == bottom)
        w.move(500, 400)
        w.tap(500, 400, 2)
        res.check("no_menu_in_window", count(menu) == 0)
        w.tap(40, 30, 2)
        res.check("menu_stays_open", count(menu) > 5000)
        w.tap(400, 40)
        res.check("click_away_closes", count(menu) == 0)
        before = shells()

        def pointer(x, y):
            w.move(x, y)
            data = snap()
            return b"".join(data[(row * 1024 + x - 6) * 3:
                                 (row * 1024 + x + 8) * 3]
                            for row in range(y - 6, y + 8))

        arrow = pointer(600, 100)
        tools = {}
        for item in (resize, move, delete, hide):
            pick(item)
            tools[item] = pointer(600, 100)
            w.tap(600, 100)
            res.check("tool_%d_puts_back" % item,
                      pointer(600, 100) == arrow)

        pick(new)
        tools[new] = pointer(600, 100)
        res.check("own_pointer_each",
                  len(set(tools.values()) | {arrow}) == 6)
        b.serdrain()
        drag(300, 60, 700, 180)
        res.check("new_shell", b.wait_text("user shell", 10))
        ask(b, res, "/tmp/size", "rows=7 cols=31", 10, "swept_size")
        res.check("one_more_shell", shells() == before + 1)
        res.check("one_current", count(edge) > 0 and count(idle) > 0)

        b.send("sleep 500")
        time.sleep(0.5)
        pick(hide)
        w.tap(400, 100)
        res.check("hidden", count(idle) == 0)
        b.serdrain()
        b.send("echo below$((1+1))")
        res.check("focus_moves_on", b.wait_text("below2", 10))
        pick(first)
        res.check("shown_again", count(idle) > 0)
        pick(delete)
        w.tap(400, 100)
        time.sleep(0.5)
        res.check("delete_kills", shells() == before)
        res.check("child_killed", "sleep 500" not in
                  b.serial().rsplit("ush> ps", 1)[-1])

        pick(resize)
        w.move(900, 500)
        b.cmd("mouse_button 1", 0.15)
        w.move(500, 400)
        res.check("tool_kept_while_used", pointer(500, 100) == tools[resize])
        w.move(500, 400)
        b.cmd("mouse_button 0", 0.2)
        res.check("arrow_after_use", pointer(600, 100) == arrow)
        ask(b, res, "/tmp/size", "rows=15 cols=46", 10, "resized")
        pick(move)
        drag(100, 300, 200, 400)
        spot = place()
        res.check("moved", spot == (122, 304), str(spot))
        drag(200, 420, 260, 460)
        drag(300, 420, 360, 460, 2)
        res.check("drag_inside_is_not_move", place() == spot)
        drag(300, 305, 340, 325, 2)
        spot = place()
        res.check("border_moves", spot == (162, 324), str(spot))

        opened = True
        for _ in range(12):
            b.serdrain()
            b.send("abaco")
            opened = opened and until(
                lambda: count((0xDC, 0xDC, 0xDC)) > 9000, 8)
            b.ser.sendall(b"\x1b")
            time.sleep(0.3)
            b.ser.sendall(b"q")
            opened = opened and b.wait_text(PROMPT, 8)
        res.check("many_launches", opened)

        b.send("/tmp/r &")
        time.sleep(0.5)
        pick(new)
        w.tap(20, 250)
        time.sleep(1)
        b.send("ls /bin")
        time.sleep(1)
        pick(move)
        drag(500, 400, 560, 330)
        pick(resize)
        drag(200, 300, 150, 350)
        w.tap(40, 700, 2)
        w.tap(600, 720)
        shots = []
        until(lambda: shots.append(snap()) or shots[-1] != shots[0], 8)
        res.check("repainted", shots[-1] != shots[0])
        res.check("nothing_stale", max(
            abs(p - q) for p, q in zip(shots[-1], shots[0])) <= 1)

        pick(leave)
        b.serdrain()
        b.send("echo console$((1+1))")
        res.check("exit_to_console", b.wait_text("console2", 10))
        b.send("wm")
        res.check("starts_again", b.wait_text("user shell", 20))
        b.serdrain()
        b.send("killall -KILL wm")
        time.sleep(1)
        b.send("echo alive$((1+1))")
        res.check("survives_kill", b.wait_text("alive2", 10))
        res.check("console_back", count((0x77, 0x77, 0x77)) == 0)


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
        res.check("mei_wide_line_col", b.wait_text("col 91", 15))
        s = b.serial().replace("\r", "")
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

    def tcp_half():
        srv = socket.socket()
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("0.0.0.0", 19003))
        srv.listen(5)
        while True:
            try:
                conn, _ = srv.accept()
            except OSError:
                return
            try:
                data = b""
                while True:
                    part = conn.recv(4096)
                    if not part:
                        break
                    data += part
                conn.sendall(b"final:" + data)
            except OSError:
                pass
            conn.close()

    def tcp_bulk():
        srv = socket.socket()
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("0.0.0.0", 19004))
        srv.listen(5)
        while True:
            try:
                conn, _ = srv.accept()
            except OSError:
                return
            try:
                data = b""
                while True:
                    part = conn.recv(8192)
                    if not part:
                        break
                    data += part
                conn.sendall(b"got:%d\n" % len(data))
                conn.sendall(bytes(i & 0xFF for i in range(131072)))
                conn.sendall(b"END\n")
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
    threading.Thread(target=tcp_half, daemon=True).start()
    threading.Thread(target=tcp_bulk, daemon=True).start()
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
        ask(b, res, "nslookup nonexistent.invalid", "cannot resolve", 20,
            "nslookup_fail")
        ask(b, res, "nc 10.0.2.2 1", "nc: connect failed", 15, "nc_refused")
        ask(b, res, "httpget http://10.0.2.2:1/", "cannot fetch", 15,
            "httpget_fail")

        # The browser first: its serial history then proves the tags went.
        b.send("www http://10.0.2.2:18080/page")
        res.check("www_page", b.wait_text("bunixwebpage", 20))
        b.send("1")
        res.check("www_follow", b.wait_text("secondpagehere", 15))
        s = b.serial()
        res.check("www_link_listed", "[1] /next" in s)
        res.check("www_no_tags", "<p>bunixwebpage" not in s)
        b.send("q")
        res.check("www_quit", b.wait_text(PROMPT, 15))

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
        if compile_lines(b, res, "/tmp/hc.c", SHTEST_PROBE, "/tmp/hc",
                         "halfclose_compile"):
            ask(b, res, "/tmp/hc", "c=1 d=1 r=10 data=final:ping", 20,
                "halfclose_reply")
            ask(b, res, "netstat", "time-wait", 15, "netstat_timewait")
        if compile_lines(b, res, "/tmp/bulk.c", BULK_PROBE, "/tmp/bulk",
                         "bulk_compile"):
            ask(b, res, "/tmp/bulk",
                "c=1 d=1 left=0 line=got:65536 total=131076 ok=1 tail=END",
                30, "bulk_transfer")
        ask(b, res, "netstat", "addr 10.0.2.15", 15, "netstat")
        s = b.serial()
        res.check("net_no_duplicate_prompt", "ush> ush>" not in s)


def serve(handler):
    import threading
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(8)

    def loop():
        while True:
            conn, _ = srv.accept()
            try:
                handler(conn)
            except OSError:
                pass
            conn.close()

    threading.Thread(target=loop, daemon=True).start()
    return srv.getsockname()[1]


def bulk_server(conn):
    data = b""
    while True:
        part = conn.recv(8192)
        if not part:
            break
        data += part
    conn.sendall(b"got:%d\n" % len(data))
    conn.sendall(bytes(i & 0xFF for i in range(131072)) + b"END\n")


def echo_server(conn):
    while True:
        data = conn.recv(4096)
        if not data:
            return
        conn.sendall(b"echo:" + data)


def until(test, timeout=10):
    end = time.time() + timeout
    while time.time() < end:
        if test():
            return True
        time.sleep(0.05)
    return False


def case_net_loss(ctx, res):
    from ether import ACK, Wire
    with Wire(services={19004: serve(bulk_server)}) as w, \
            ctx.boot("loss", extra=w.args()) as b:
        if not booted(b, res):
            return
        lost = []
        w.drop_in = lambda kind, n: kind == "syn" and len(lost) < 2 \
            and not lost.append(n)
        if not compile_lines(b, res, "/tmp/bulk.c", BULK_PROBE, "/tmp/bulk",
                             "bulk_compile"):
            return
        bulk = "c=1 d=1 left=0 line=got:65536 total=131076 ok=1 tail=END"
        ask(b, res, "/tmp/bulk", bulk, 40, "syn_loss")
        res.check("syn_retried", len(lost) == 2)
        w.drop_in = lambda kind, n: kind == "data" and n % 9 == 0
        w.drop_out = lambda kind, n: n % 7 == 0
        ask(b, res, "/tmp/bulk", bulk, 60, "loss_both_ways")
        w.drop_in = lambda kind, n: False
        w.drop_out = lambda kind, n: False
        w.swap_out = lambda n: n % 3 == 0
        started = time.time()
        ask(b, res, "/tmp/bulk", bulk, 40, "reordering")
        res.note("reordered_seconds", round(time.time() - started, 1))
        w.swap_out = lambda n: False

        if compile_lines(b, res, "/tmp/slow.c", SLOW_PROBE, "/tmp/slow",
                         "slow_compile"):
            mark = len(w.segments)
            ask(b, res, "/tmp/slow", "slow total=131082 ok=1", 40,
                "slow_reader")
            low = min(g[4] for g in w.segments[mark:] if g[3] == ACK)
            res.check("window_closed", low < 1460, "lowest %d" % low)


def case_net_tcp(ctx, res):
    from ether import ACK, FIN, RST, SYN, Wire
    with Wire(services={7: serve(echo_server), 9: "silent"}) as w, \
            ctx.boot("tcp", extra=w.args()) as b:
        if not booted(b, res):
            return
        mark = len(w.segments)
        started = time.time()
        ask(b, res, "nc 10.0.2.2 9", "nc: connect failed", 20,
            "connect_timeout")
        res.check("connect_timeout_bounded", time.time() - started < 15)
        res.check("connect_retried", sum(
            1 for g in w.segments[mark:] if g[3] == SYN) >= 3)
        ask(b, res, "nc 10.0.2.2 10", "nc: connect failed", 5, "refused")

        b.send("nc 10.0.2.2 7")
        res.check("nc_open", until(lambda: any(
            k[1] == 7 for k in w.conns)))
        time.sleep(0.5)
        key = [k for k in w.conns if k[1] == 7][-1]
        conn = w.conns[key]
        w.tcp(key, conn.nxt + 0x20000, conn.rcv, RST)
        b.send("stillopen")
        res.check("blind_reset_ignored", b.wait_text("echo:stillopen", 10))
        w.tcp(key, conn.nxt, conn.rcv, RST)
        b.send("")
        ask(b, res, "echo afterreset", "afterreset", 10, "reset_ends_nc")

        if not compile_lines(b, res, "/tmp/hold.c", HOLD_PROBE, "/tmp/hold",
                             "hold_compile"):
            return
        mark = len(w.segments)
        b.send("/tmp/hold &")
        res.check("job_connected", until(lambda: any(
            g[0][1] == 7 and g[3] == ACK for g in w.segments[mark:])))
        if compile_lines(b, res, "/tmp/thief.c", THIEF_PROBE, "/tmp/thief",
                         "thief_compile"):
            ask(b, res, "/tmp/thief", "stolen=0", 10, "socket_ownership")
        ask(b, res, "netstat", "established", 10, "job_still_open")
        mark = len(w.segments)
        ask(b, res, "killall -KILL hold", PROMPT, 10, "job_killed")
        res.check("kill_closes_tcp", until(lambda: any(
            g[0][1] == 7 and g[3] & (FIN | RST) for g in w.segments[mark:])))


def case_net_udp(ctx, res):
    from ether import Wire
    names = {"host.test": "10.0.2.9"}
    with Wire(names=names, lease=8) as w, \
            ctx.boot("udp", extra=w.args()) as b:
        if not booted(b, res):
            return
        ask(b, res, "ping -c 2 10.0.2.2", "2 received", 15, "ping")
        res.check("guest_arps", w.arp_seen > 0)
        ask(b, res, "ping -c 2 8.8.8.8", "2 received", 15, "ping_routed")
        ask(b, res, "ifconfig", "arp 10.0.2.2 ", 10, "gateway_cached")
        res.check("no_offlink_arp", "arp 8.8.8.8" not in b.serial())
        before = len(w.icmp)
        w.ip("10.0.2.2", "10.0.2.15", 1,
             b"\x08\x00\xe5\xca\x12\x34\x00\x01")
        res.check("idle_echo_reply", until(lambda: any(
            p[0] == 0 for _, p in w.icmp[before:]), 5))
        w.udp("10.0.2.2", 5000, "10.0.2.15", 4242, b"x")
        res.check("port_unreachable", until(lambda: any(
            p[0] == 3 and p[1] == 3 for _, p in w.icmp[before:]), 5))
        b.cmd("set_link n0 off")
        ask(b, res, "ifconfig", "link down", 10, "link_down")
        ask(b, res, "ping -c 1 10.0.2.2", "0 received", 10, "ping_no_link")
        b.cmd("set_link n0 on", 1.0)
        ask(b, res, "ifconfig", "link up", 10, "link_up")
        ask(b, res, "ping -c 1 10.0.2.2", "1 received", 10, "ping_relinked")

        ask(b, res, "nslookup host.test", "host.test -> 10.0.2.9", 10, "dns")
        ask(b, res, "nslookup missing.test", "cannot resolve", 3,
            "dns_nxdomain")
        a_rec = b"\0\1\0\1\0\0\0\x3c\0\4"

        def reply(q, ask_, answers, count, flags=b"\x81\x80"):
            return (q[:2] + flags + b"\0\1" + bytes([0, count])
                    + b"\0\0\0\0" + ask_ + answers)

        def cname(name, q, ask_):
            alias = b"\3www\5alias\0"
            return [reply(q, ask_, b"\xc0\x0c\0\5\0\1\0\0\0\x3c"
                          + bytes([0, len(alias)]) + alias + alias + a_rec
                          + bytes([10, 0, 2, 44]), 2)]

        def forged(name, q, ask_):
            bad = b"\xc0\x0c" + a_rec + bytes([6, 6, 6, 6])
            good = b"\xc0\x0c" + a_rec + bytes([10, 0, 2, 45])
            other = ask_.replace(b"host", b"evil")
            return [reply(bytes([q[0] ^ 1, q[1]]), ask_, bad, 1),
                    reply(q, other, bad, 1), b"\0" * 5,
                    reply(q, ask_, good, 1)]

        def broken(name, q, ask_):
            return [reply(q, ask_, b"\x3f" + b"a" * 9, 9)]

        def looped(name, q, ask_):
            return [reply(q, ask_, b"\xc0\x0c\0\5\0\1\0\0\0\x3c\xff\xff",
                          200)]

        silent = []
        for name, hook, want in [
                ("dns_cname", cname, "-> 10.0.2.44"),
                ("dns_forged", forged, "-> 10.0.2.45"),
                ("dns_truncated", broken, "cannot resolve"),
                ("dns_bad_length", looped, "cannot resolve"),
                ("dns_retry", lambda *a: None if len(silent) > 1
                 else silent.append(1) or [], "-> 10.0.2.9")]:
            w.dns_hook = hook
            ask(b, res, "nslookup host.test", want, 10, name)
        w.dns_hook = lambda *a: []
        started = time.time()
        ask(b, res, "nslookup host.test", "cannot resolve", 12,
            "dns_timeout")
        res.check("dns_timeout_bounded", time.time() - started < 9)
        w.dns_hook = None

        w.offer = "10.0.2.77"
        b.send("dhcp -d &")
        res.check("dhcp_lease", b.wait_text(
            "dhcp: got 10.0.2.77 mask 255.255.255.0 gw 10.0.2.2 dns 10.0.2.3"
            " lease 8s", 15))
        res.check("dhcp_from_zero", w.dhcp_seen[0][1] == "0.0.0.0")
        res.check("dhcp_renewed", b.wait_text("dhcp: renewed 10.0.2.77", 10))
        res.check("dhcp_renew_unicast", w.dhcp_seen[-1][1:3]
                  == ("10.0.2.77", "10.0.2.77"))
        w.nak = True
        w.offer = "10.0.2.78"
        res.check("dhcp_refused", b.wait_text("dhcp: got 10.0.2.78", 20))
        b.serdrain()
        ask(b, res, "killall dhcp", PROMPT, 10, "dhcp_stopped")
        ask(b, res, "ping -c 1 10.0.2.2", "1 received", 10, "ping_new_addr")
        ask(b, res, "nc 127.0.0.1 7", "connect failed", 5, "no_loopback")


def case_net_ids(ctx, res):
    from ether import Wire
    with Wire() as w, ctx.boot("ids", extra=w.args("e1000-82545em")) as b:
        if booted(b, res):
            ask(b, res, "ping -c 2 10.0.2.2", "2 received", 15, "ping_82545em")
    with Wire() as w, ctx.boot("bridge", extra=(
            "-device", "pci-bridge,id=br0,chassis_nr=1") + tuple(
            x.replace("netdev=n0", "netdev=n0,bus=br0,addr=3")
            for x in w.args())) as b:
        if booted(b, res):
            ask(b, res, "ping -c 2 10.0.2.2", "2 received", 15, "ping_bridged")
    with ctx.boot("none", extra=("-nic", "none")) as b:
        if booted(b, res):
            res.check("no_nic", "net:       none" in b.serial())
            ask(b, res, "ping -c 1 10.0.2.2", "no socket", 10, "ping_no_nic")


class Pki:
    def __init__(self, path):
        self.path = path
        os.makedirs(path, exist_ok=True)
        self.ca = self.authority("ca")
        self.rogue = self.authority("rogue")

    def file(self, name):
        return os.path.join(self.path, name)

    def run(self, *args):
        subprocess.run(("openssl",) + args, check=True, cwd=self.path,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def authority(self, name):
        self.run("req", "-x509", "-newkey", "ec", "-pkeyopt",
                 "ec_paramgen_curve:P-256", "-nodes", "-keyout", name + ".key",
                 "-out", name + ".pem", "-days", "3650", "-subj",
                 "/CN=" + name, "-addext", "keyUsage=critical,keyCertSign")
        return self.file(name + ".pem")

    def cert(self, name, host, ca="ca", key="ec", dates=None):
        with open(self.file(name + ".ext"), "w") as f:
            f.write("subjectAltName=DNS:%s\nbasicConstraints=CA:FALSE\n"
                    % host)
        kind = ("rsa:2048",) if key == "rsa" else (
            "ec", "-pkeyopt", "ec_paramgen_curve:P-256")
        self.run("req", "-newkey", *kind, "-nodes", "-keyout", name + ".key",
                 "-out", name + ".csr", "-subj", "/CN=" + host)
        span = ("-days", "3650") if dates is None else (
            "-not_before", dates[0], "-not_after", dates[1])
        self.run("x509", "-req", "-in", name + ".csr", "-CA", ca + ".pem",
                 "-CAkey", ca + ".key", "-CAcreateserial", "-out",
                 name + ".pem", "-extfile", name + ".ext", *span)
        return self.file(name + ".pem"), self.file(name + ".key")


def web(pages, tls=None, version=None):
    import ssl
    import threading
    context = None
    if tls:
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(*tls)
        if version:
            context.minimum_version = version
            context.maximum_version = version
    srv = socket.socket()
    srv.bind(("127.0.0.1", 0))
    srv.listen(16)
    seen = []

    def one(conn):
        conn.settimeout(30)
        try:
            if context:
                conn = context.wrap_socket(conn, server_side=True)
            data = b""
            while b"\r\n\r\n" not in data:
                part = conn.recv(4096)
                if not part:
                    return
                data += part
            path = data.split(b" ")[1].decode()
            seen.append((path, data))
            reply = pages(path) if callable(pages) else pages.get(path)
            if reply is None:
                reply = page(b"not here", status="404 Not Found")
            for part in reply if isinstance(reply, list) else [reply]:
                if isinstance(part, float):
                    time.sleep(part)
                else:
                    conn.sendall(part)
            if context:
                conn = conn.unwrap()
        except (OSError, ValueError):
            pass
        finally:
            conn.close()

    def loop():
        while True:
            conn, _ = srv.accept()
            threading.Thread(target=one, args=(conn,), daemon=True).start()

    threading.Thread(target=loop, daemon=True).start()
    return srv.getsockname()[1], seen


def page(body, status="200 OK", headers=(), kind="text/html"):
    head = ["HTTP/1.1 " + status, "Content-Type: " + kind,
            "Content-Length: %d" % len(body)] + list(headers)
    return "\r\n".join(head).encode() + b"\r\n\r\n" + body


def add_ca(b, res, path):
    if not ask(b, res, "mkdir /mnt/etc", "created", 10, "ca_dir"):
        return False
    with open(path) as f:
        return write_lines(b, res, "/mnt/etc/ca.pem", f.read().splitlines(),
                           "ca written")


def case_http(ctx, res):
    from ether import Wire
    big = bytes(i * 7 & 0xFF for i in range(200000))
    raw = b"HTTP/1.1 200 OK\r\n"
    chunks = b"Transfer-Encoding: chunked\r\n\r\n"
    pages = {
        "/": page(b"rootpage"),
        "/missing": page(b"gonepage", "404 Not Found"),
        "/chunked": [raw + chunks + b"5\r\nchu", 0.1, b"nk\r\n", 0.1,
                     b"A;x=y\r\ned-is-good\r\n0\r\nTrailer: 1\r\n\r\n"],
        "/badchunk": raw + chunks + b"zz\r\nhello\r\n0\r\n\r\n",
        "/cutchunk": raw + chunks + b"20\r\nhello",
        "/cut": raw + b"Content-Length: 100\r\n\r\nonlythis",
        "/badlength": raw + b"Content-Length: 12x\r\n\r\nhello",
        "/until": raw + b"\r\nuntil-close",
        "/lf": b"HTTP/1.0 200 OK\nX: y\n\nbare-newlines",
        "/early": b"HTTP/1.1 103 Early Hints\r\nLink: x\r\n\r\n"
                  + page(b"after-early"),
        "/huge": raw + b"X: " + b"a" * 9000 + b"\r\n\r\nhello",
        "/garbage": b"\x00\x01\x02 not http at all\r\n\r\n",
        "/empty": b"",
        "/a/b/start": page(b"", "302 Found", ["Location: ../up?q=1"]),
        "/a/up?q=1": page(b"moved-here"),
        "/abs": page(b"", "301 Moved Permanently",
                     ["Location: http://other.test/landed"]),
        "/loop": page(b"", "302 Found", ["Location: /loop"]),
        "/ftp": page(b"", "302 Found", ["Location: ftp://x/y"]),
        "/big": page(big),
        "/links": page(b'<p>linkpage</p><a href="sub/x.html">one</a>'
                       b'<a href="?q=2">two</a><a href="//other.test/z">'
                       b'three</a><a href="mailto:a@b">four</a>'),
        "/sub/x.html": page(b"subpage"),
        "/links?q=2": page(b"querypage"),
    }
    port, seen = web(pages)
    other, _ = web({"/landed": page(b"landed-elsewhere"),
                    "/z": page(b"schemeless")})
    names = {"web.test": "10.0.2.9", "other.test": "10.0.2.10"}
    services = {("10.0.2.9", 80): port, ("10.0.2.10", 80): other,
                ("10.0.2.9", 81): "silent"}
    with Wire(names=names, services=services) as w, \
            ctx.boot("http", extra=w.args()) as b:
        if not booted(b, res):
            return
        for path, want in [
                ("", "rootpage"), ("/missing", "gonepage"),
                ("/chunked", "chunked-is-good"),
                ("/until", "until-close"), ("/lf", "bare-newlines"),
                ("/early", "after-early"),
                ("/a/b/start", "moved-here"), ("/abs", "landed-elsewhere"),
                ("/badchunk", "bad chunked reply"),
                ("/cutchunk", "cut short"), ("/cut", "cut short"),
                ("/badlength", "bad content length"),
                ("/huge", "headers are too long"),
                ("/garbage", "not HTTP"), ("/empty", "cut short"),
                ("/loop", "too many redirects"),
                ("/ftp", "moved to a bad address")]:
            ask(b, res, "httpget http://web.test" + path, want, 15,
                "http_" + (path.strip("/").replace("/", "_") or "root"))
        res.check("http_host", b"\r\nHost: web.test\r\n" in seen[0][1])
        ask(b, res, "httpget http://nowhere.test/", "cannot find that host",
            10, "http_no_host")
        ask(b, res, "httpget -o /tmp/big http://web.test/big", PROMPT, 30,
            "http_save")
        want = "%d" % len(big)
        ask(b, res, "wc -c /tmp/big", want, 10, "http_saved_size")
        ask(b, res, "httpget -o /tmp/cut http://web.test/cut", "cut short",
            10, "http_save_cut")
        ask(b, res, "stat /tmp/cut", "stat: ", 10, "http_no_partial")
        ask(b, res, "httpget -o /tmp/no http://web.test/missing",
            "answered 404", 10, "http_save_status")

        b.send("www web.test/links")
        res.check("www_links", b.wait_text("[4] mailto:a@b", 15))
        b.send("1")
        res.check("www_relative", b.wait_text("subpage", 10))
        b.send("/links")
        res.check("www_absolute", b.wait_text("linkpage", 10))
        b.send("2")
        res.check("www_query", b.wait_text("querypage", 10))
        b.send("/links")
        res.check("www_again", b.wait_text("linkpage", 10))
        b.send("4")
        res.check("www_not_web", b.wait_text("bad address", 10))
        b.send("3")
        res.check("www_schemeless", b.wait_text("schemeless", 10))
        ask(b, res, "q", PROMPT, 10, "www_done")


def case_https(ctx, res):
    import ssl
    from ether import Wire
    if not shutil.which("openssl"):
        raise SkipCase("openssl not found")
    pki = Pki(ctx.host_path("pki"))
    pages = {"/": page(b"securepage")}
    hosts = {
        "ec.test": web(pages, pki.cert("ec", "ec.test")),
        "rsa.test": web(pages, pki.cert("rsa", "rsa.test", key="rsa")),
        "a.wild.test": web(pages, pki.cert("wild", "*.wild.test")),
        "wrong.test": web(pages, pki.cert("wrong", "right.test")),
        "expired.test": web(pages, pki.cert(
            "expired", "expired.test",
            dates=("20200101000000Z", "20210101000000Z"))),
        "future.test": web(pages, pki.cert(
            "future", "future.test",
            dates=("20900101000000Z", "20910101000000Z"))),
        "rogue.test": web(pages, pki.cert("evil", "rogue.test", ca="rogue")),
        "new.test": web(pages, pki.cert("new", "new.test"),
                        ssl.TLSVersion.TLSv1_3),
    }
    pki.run("req", "-x509", "-newkey", "ec", "-pkeyopt",
            "ec_paramgen_curve:P-256", "-nodes", "-keyout", "self.key",
            "-out", "self.pem", "-days", "3650", "-subj", "/CN=self.test",
            "-addext", "subjectAltName=DNS:self.test")
    hosts["self.test"] = web(pages, (pki.file("self.pem"),
                                     pki.file("self.key")))
    names, services = {}, {}
    for i, (name, (port, _)) in enumerate(hosts.items()):
        names[name] = "10.0.2.%d" % (20 + i)
        services[(names[name], 443)] = port
    disk = ctx.disk("https.img")
    with Wire(names=names, services=services) as w, ctx.boot(
            "https", disk=disk, extra=("-cpu", "max") + w.args()) as b:
        if not booted(b, res):
            return
        ask(b, res, "httpget https://ec.test/", "not from a known authority",
            20, "https_unknown_ca")
        if not add_ca(b, res, pki.ca):
            return
        for host, want in [
                ("ec", "securepage"), ("rsa", "securepage"),
                ("a.wild", "securepage"), ("wrong", "for another host"),
                ("expired", "expired or is not valid yet"),
                ("future", "expired or is not valid yet"),
                ("rogue", "not from a known authority"),
                ("self", "not from a known authority"),
                ("new", "share no secure settings")]:
            ask(b, res, "httpget https://%s.test/" % host, want, 20,
                "https_" + host.replace(".", "_"))
        for host in ("wrong", "expired", "future", "rogue", "self"):
            res.check("https_%s_sent_nothing" % host,
                      not hosts[host + ".test"][1])
        ask(b, res, "httpget https://10.0.2.20/", "for another host", 20,
            "https_by_address")


def case_https_use(ctx, res):
    from ether import Wire
    if not shutil.which("openssl"):
        raise SkipCase("openssl not found")
    pki = Pki(ctx.host_path("pki"))
    big = bytes(i * 7 & 0xFF for i in range(200000))
    secure, _ = web({"/": page(b"securepage"), "/big": page(big),
                     "/cut": b"HTTP/1.1 200 OK\r\nContent-Length: 99"
                             b"\r\n\r\nshort",
                     "/down": page(b"", "302 Found",
                                   ["Location: http://plain.test/"])},
                    pki.cert("ec", "ec.test"))
    plain, plain_seen = web({"/": page(b"plainpage"),
                             "/up": page(b"", "301 Moved Permanently",
                                         ["Location: https://ec.test/"])})
    names = {"ec.test": "10.0.2.20", "plain.test": "10.0.2.21"}
    services = {("10.0.2.20", 443): secure, ("10.0.2.21", 80): plain}
    disk = ctx.disk("https.img")
    with Wire(names=names, services=services) as w, ctx.boot(
            "https", disk=disk, extra=("-cpu", "max") + w.args()) as b:
        if not booted(b, res) or not add_ca(b, res, pki.ca):
            return
        ask(b, res, "httpget https://ec.test/down", "refused to leave HTTPS",
            20, "https_no_downgrade")
        res.check("https_plain_not_asked", not plain_seen)
        ask(b, res, "httpget http://plain.test/up", "securepage", 20,
            "http_to_https")
        ask(b, res, "httpget https://ec.test/cut", "cut short", 20,
            "https_cut")
        ask(b, res, "httpget -o /tmp/big https://ec.test/big", PROMPT, 30,
            "https_save")
        ask(b, res, "cksum /tmp/big", "%d %d /tmp/big" % (cksum(big),
                                                          len(big)),
            10, "https_saved_bytes")
        b.send("www https://ec.test/")
        res.check("https_www", b.wait_text("securepage", 20))
        ask(b, res, "q", PROMPT, 10, "https_www_done")
    with Wire(names=names, services=services) as w, ctx.boot(
            "norng", extra=("-cpu", "qemu64") + w.args()) as b:
        if booted(b, res):
            ask(b, res, "httpget https://ec.test/", "no secure random", 20,
                "https_needs_rng")


def cksum(data):
    total = 0
    for byte in data:
        total = (total << 1 | total >> 15) & 0xFFFF
        total = total + byte & 0xFFFF
    return total


RENAME_PROBE = [
    "#include <stdio.h>",
    "#include <string.h>",
    "#include <syscalls.h>",
    "int main(int c,char**v){",
    'long r=syscall4(SYS_RENAME,(uint64_t)v[1],strlen(v[1]),(uint64_t)v[2],strlen(v[2]));',
    'printf("rename=%ld\\n",r);',
    "return 0;",
    "}",
]


def small_disk(ctx, name, room):
    with ctx.boot("probe", disk=ctx.disk("probe.img")) as b:
        b.wait_text(PROMPT, 45)
        b.send("cat /proc/disk")
        b.wait_text("last error", 10)
        start = int(re.search(r"filesystem at (\d+)", b.serial()).group(1))
    return ctx.disk(name, str(start * SECT + room))


def case_storage(ctx, res):
    disk = small_disk(ctx, "storage.img", 5 << 20)
    with ctx.boot("storage", disk=disk) as b:
        if not booted(b, res):
            return
        ask(b, res, 'write /mnt/keep "old contents\\n"', "wrote 13", 10,
            "keep_written")
        if not compile_lines(b, res, "/tmp/ren.c", RENAME_PROBE, "/tmp/ren",
                             "rename_compile"):
            return
        ask(b, res, "dd if=/dev/urandom of=/mnt/a bs=16384 count=1", PROMPT,
            10, "seed")
        started = time.time()
        ask(b, res, "dd if=/dev/zero of=/mnt/big bs=16384 count=128; echo bigdone",
            "\nbigdone", 30, "append_2m")
        res.note("append_seconds", round(time.time() - started, 1))
        ask(b, res, "wc -c /mnt/big", "2097152 ", 15, "append_size")
        ask(b, res, "dd if=/dev/zero of=/mnt/fill bs=65536 count=400",
            "dd: cannot write /mnt/fill", 60, "disk_full")
        ask(b, res, "cp /mnt/big /mnt/copy", "cp: cannot write", 30,
            "full_copy")
        ask(b, res, "fsck", "no problems found", 30, "fsck_full")
        ask(b, res, "cat /mnt/keep", "old contents", 10, "keep_survives")
        ask(b, res, "rm /mnt/fill", "removed", 10, "fill_removed")
        ask(b, res, "cp /mnt/big /mnt/copy", "copied /mnt/big to /mnt/copy",
            30, "space_reused")
        ask(b, res, "cmp /mnt/big /mnt/copy && echo same", "\nsame", 20,
            "copy_matches")
        ask(b, res, 'write /mnt/fresh "new contents\\n"', "wrote 13", 10,
            "fresh_written")
        ask(b, res, "/tmp/ren /mnt/fresh /mnt/keep", "rename=1", 10,
            "rename_over")
        ask(b, res, "cat /mnt/keep", "new contents", 10, "rename_content")
        ask(b, res, "/tmp/ren /mnt/none /mnt/keep", "rename=0", 10,
            "rename_missing")
        ask(b, res, "/tmp/ren /mnt/keep /mnt", "rename=0", 10, "rename_dir")
        ask(b, res, "/tmp/ren /mnt/keep /tmp/keep", "rename=0", 10,
            "rename_across")
        ask(b, res, "fsck", "no problems found", 30, "fsck_after")
        ask(b, res, "sync", PROMPT, 10, "sync")
    with ctx.boot("storage2", disk=disk) as b:
        if not booted(b, res):
            return
        ask(b, res, "cat /mnt/keep", "new contents", 10, "rename_persisted")
        ask(b, res, "cmp /mnt/big /mnt/copy && echo same", "\nsame", 20,
            "copy_persisted")
        ask(b, res, "ls /mnt", "keep", 10, "listing")
        res.check("source_gone", "fresh" not in b.serial().split("ls /mnt")[-1])


class Repo:
    HOST = "raw.githubusercontent.com"
    ROOT = "/odxnoj-sh/bunix-pkgs/main/"

    def __init__(self, ctx):
        if not shutil.which("openssl"):
            raise SkipCase("openssl not found")
        self.pki = Pki(ctx.host_path("pki"))
        self.files = {}
        self.port, self.seen = web(self.reply,
                                   self.pki.cert("raw", self.HOST))
        self.names = {self.HOST: "10.0.2.30"}
        self.services = {("10.0.2.30", 443): self.port}

    def reply(self, path):
        data = self.files.get(path[len(self.ROOT):])
        if data is None or isinstance(data, list):
            return data
        reply = page(data, kind="application/octet-stream")
        return [reply[i:i + 2**20] for i in range(0, len(reply), 2**20)]

    def add(self, name, version, image, about="a test package", files=(),
            arch="x86_64", abi="1", needs="", sums=None):
        base = "packages/%s/%s/" % (name, version)
        everything = [("executable.elf", image)] + list(files)
        text = ["name " + name, "version " + version, "arch " + arch,
                "abi " + abi, "exec executable.elf", "about " + about]
        if needs:
            text.append("needs " + needs)
        for fname, data in everything:
            digest = hashlib.sha256(data).hexdigest()
            text.append("file %s %d %s" % (fname, len(data), sums or digest))
            self.files[base + fname] = data
        self.files[base + "manifest"] = "\n".join(text).encode() + b"\n"
        rows = self.files.get("index", b"").decode().splitlines()
        rows.append("%s %s %s" % (name, version, about))
        self.files["index"] = "\n".join(rows).encode() + b"\n"

    def boot(self, ctx, tag, disk, extra=()):
        from ether import Wire
        wire = Wire(names=self.names, services=self.services)
        return wire, ctx.boot(tag, disk=disk, extra=("-cpu", "max")
                              + wire.args() + tuple(extra))


def built(name):
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    with open(os.path.join(root, "build", name), "rb") as f:
        return f.read()


def case_bnuy(ctx, res):
    repo = Repo(ctx)
    hello, other = built("elf_hello"), built("elf_hostname")
    repo.add("demo", "1.0", hello, "greets the user",
             files=[("NOTES", b"first notes\n"), ("OLD", b"goes away\n")],
             needs="missinglib")
    repo.add("tool", "0.9", other, "names the machine")
    repo.add("ls", "1.0", hello, "wants to replace ls")
    disk = ctx.disk("bnuy.img")
    wire, guest = repo.boot(ctx, "bnuy", disk)
    with wire, guest as b:
        if not booted(b, res) or not add_ca(b, res, repo.pki.ca):
            return
        ask(b, res, "demo", "unknown command: demo", 10, "not_yet")
        ask(b, res, "bnuy install demo", "run bnuy update", 10, "no_index")
        ask(b, res, "bnuy repo list", "https://" + repo.HOST + repo.ROOT, 10,
            "repo_list")
        ask(b, res, "bnuy repo set http://plain.test/x",
            "must start with https://", 10, "repo_https_only")
        ask(b, res, "bnuy update", "3 packages listed", 20, "update")
        ask(b, res, "bnuy search GREETS", "demo 1.0  greets the user", 10,
            "search")
        ask(b, res, "bnuy search zebra", "nothing matches", 10,
            "search_none")
        ask(b, res, "bnuy info demo", "installed  no", 10, "info_before")
        ask(b, res, "bnuy install demo", "installed demo 1.0", 20, "install")
        res.check("needs_shown",
                  "demo needs missinglib" in b.serial() or
                  b.wait_text("demo needs missinglib", 5))
        ask(b, res, "demo", "hello", 10, "runs_by_name")
        ask(b, res, "which demo", "demo: /mnt/apps/demo/demo", 10, "which")
        ask(b, res, "type demo", "an installed program", 10, "type")
        ask(b, res, "demo | wc -l", "1", 10, "in_a_pipe")
        ask(b, res, "cat /mnt/apps/demo/NOTES", "first notes", 10,
            "extra_file")
        ask(b, res, "reg", "demo /mnt/apps/demo/demo bnuy", 10, "registered")
        ask(b, res, "reg rm demo", "use bnuy", 10, "reg_leaves_it")
        ask(b, res, "bnuy install demo", "already installed", 10,
            "duplicate")
        ask(b, res, "bnuy install ls", "is a command of the system", 10,
            "builtin_kept")
        ask(b, res, "bnuy install nothere", "no package called nothere", 10,
            "unknown_package")
        ask(b, res, "bnuy install demo 7.7", "does not have packages/demo",
            10, "unknown_version")
        ask(b, res, "bnuy install tool 0.9", "installed tool 0.9", 20,
            "install_version")
        ask(b, res, "tool", "bunix", 10, "second_program")
        ask(b, res, "bnuy list", "tool 0.9", 10, "list")
        repo.add("demo", "1.9", hello, "greets the user")
        repo.add("demo", "1.10", other, "names it now",
                 files=[("NOTES", b"second notes\n")])
        ask(b, res, "bnuy update", "5 packages listed", 20, "update_again")
        ask(b, res, "bnuy upgrade", "installed demo 1.10", 20, "upgrade")
        ask(b, res, "demo", "bunix", 10, "upgraded_program")
        ask(b, res, "cat /mnt/apps/demo/NOTES", "second notes", 10,
            "upgraded_file")
        ask(b, res, "stat /mnt/apps/demo/OLD", "stat: ", 10,
            "old_file_gone")
        ask(b, res, "bnuy info demo", "installed  1.10", 10, "info_after")
        ask(b, res, "fsck", "no problems found", 30, "fsck")
        ask(b, res, "sync", "disk flushed", 10, "sync")
    wire, guest = repo.boot(ctx, "again", disk)
    with wire, guest as b:
        if not booted(b, res):
            return
        ask(b, res, "demo", "bunix", 10, "after_reboot")
        ask(b, res, "write /mnt/apps/tool/mine \"kept\\n\"", "wrote 5", 10,
            "user_file")
        ask(b, res, "bnuy remove tool", "it has other files", 10,
            "remove_keeps_user_files")
        ask(b, res, "tool", "unknown command: tool", 10, "removed_program")
        ask(b, res, "bnuy remove demo", "removed demo", 10, "remove")
        ask(b, res, "demo", "unknown command: demo", 10, "removed_demo")
        ask(b, res, "reg", "reg: empty", 10, "unregistered")
        ask(b, res, "bnuy remove demo", "demo is not installed", 10,
            "remove_twice")
        ask(b, res, "stat /mnt/apps/demo", "stat: ", 10, "directory_gone")
        ask(b, res, "fsck", "no problems found", 30, "fsck_after")


def case_bnuy_bad(ctx, res):
    repo = Repo(ctx)
    hello = built("elf_hello")

    def patched(at, value):
        return hello[:at] + value + hello[at + len(value):]

    repo.add("good", "1.0", hello)
    repo.add("badsum", "1.0", hello, sums="ab" * 32)
    repo.add("arm", "1.0", hello, arch="aarch64")
    repo.add("oldabi", "1.0", hello, abi="99")
    repo.add("armelf", "1.0", patched(18, b"\xb7\x00"))
    repo.add("elf32", "1.0", patched(4, b"\x01"))
    repo.add("text", "1.0", b"#!/bin/sh\necho hi\n" * 9)
    repo.add("entry", "1.0", patched(24, b"\0" * 8))
    repo.add("torn", "1.0", hello)
    repo.files["packages/torn/1.0/executable.elf"] = [
        page(hello)[:len(hello) // 2]]
    repo.add("long", "1.0", hello)
    repo.files["packages/long/1.0/executable.elf"] = [
        b"HTTP/1.1 200 OK\r\n\r\n" + hello + b"more"]
    repo.add("path", "1.0", hello)
    m = repo.files["packages/path/1.0/manifest"]
    repo.files["packages/path/1.0/manifest"] = m.replace(
        b"file executable.elf", b"file ../../../usr/lib/x 1 " + b"a" * 64
        + b"\nfile executable.elf")
    repo.add("liar", "1.0", hello)
    repo.files["packages/liar/1.0/manifest"] = \
        repo.files["packages/good/1.0/manifest"]
    repo.add("nofile", "1.0", hello)
    del repo.files["packages/nofile/1.0/executable.elf"]
    disk = ctx.disk("bad.img")
    wire, guest = repo.boot(ctx, "bad", disk)
    with wire, guest as b:
        if not booted(b, res):
            return
        ask(b, res, "bnuy update", "not from a known authority", 20,
            "untrusted_repository")
        if not add_ca(b, res, repo.pki.ca):
            return
        ask(b, res, "bnuy update", "13 packages listed", 20, "update")
        for name, want in [
                ("badsum", "does not match its checksum"),
                ("arm", "is for aarch64, not x86_64"),
                ("oldabi", "another version of Bunix"),
                ("armelf", "is not a program for this machine"),
                ("elf32", "is not a program for this machine"),
                ("text", "is not a program for this machine"),
                ("entry", "is not a program for this machine"),
                ("torn", "the download stopped"),
                ("long", "does not match its checksum"),
                ("path", "is not valid"), ("liar", "is not valid"),
                ("nofile", "does not have")]:
            ask(b, res, "bnuy install " + name, want, 20, "bad_" + name)
            ask(b, res, name, "unknown command: " + name, 10,
                name + "_not_runnable")
        ask(b, res, "ls /mnt/apps", "registry", 10, "apps_listing")
        listing = b.serial().split("ls /mnt/apps")[-1]
        res.check("no_leftovers", "badsum" not in listing
                  and "torn" not in listing)
        ask(b, res, "bnuy install good", "installed good 1.0", 20, "good")
        repo.files["index"] = b"good one ../x\nbad/name 1.0 x\n"
        ask(b, res, "bnuy update", "package list is not valid", 20,
            "bad_index")
        ask(b, res, "bnuy info good", "installed  1.0", 10, "old_index_kept")
    with ctx.boot("nodisk") as b:
        if booted(b, res):
            ask(b, res, "bnuy list", "bnuy: no disk", 10, "no_disk")


def case_bnuy_full(ctx, res):
    repo = Repo(ctx)
    repo.add("good", "1.0", built("elf_hello"))
    repo.add("huge", "1.0", built("elf_hostname") + bytes(3 << 19))
    disk = small_disk(ctx, "full.img", 3 << 20)
    wire, guest = repo.boot(ctx, "full", disk)
    with wire, guest as b:
        if not booted(b, res) or not add_ca(b, res, repo.pki.ca):
            return
        ask(b, res, "bnuy update", "2 packages listed", 20, "update")
        ask(b, res, "bnuy install good", "installed good 1.0", 20, "good")
        ask(b, res, "dd if=/dev/zero of=/mnt/fill bs=65536 count=400",
            "dd: cannot write", 60, "fill")
        ask(b, res, "bnuy install huge", "the disk is full", 40, "disk_full")
        ask(b, res, "good", "hello", 10, "good_still_runs")
        ask(b, res, "stat /mnt/apps/huge", "stat: ", 10, "huge_gone")
        ask(b, res, "rm /mnt/fill", "removed", 10, "freed")
        ask(b, res, "bnuy install huge", "installed huge 1.0", 40,
            "huge_after_freeing")
        ask(b, res, "huge", "bunix", 10, "huge_runs")
        ask(b, res, "fsck", "no problems found", 30, "fsck")


def built_packages(ctx):
    repo = Repo(ctx)
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    built = os.path.join(root, "build", "repo")
    if not os.path.exists(os.path.join(built, "index")):
        raise SkipCase("run make packages first")
    for top, _, files in os.walk(built):
        for name in files:
            path = os.path.join(top, name)
            with open(path, "rb") as f:
                repo.files[os.path.relpath(path, built)] = f.read()
    return repo


def case_doom_package(ctx, res):
    repo = built_packages(ctx)
    wire, guest = repo.boot(ctx, "doom", ctx.disk("doom.img"))
    with wire, guest as b:
        if not booted(b, res) or not add_ca(b, res, repo.pki.ca):
            return
        ask(b, res, "doom", "unknown command: doom", 10, "not_in_kernel")
        ask(b, res, "bnuy update", "packages listed", 20, "update")
        if not ask(b, res, "bnuy install doom", "installed doom 1.1", 60,
                   "install"):
            return
        if not ask(b, res, "doom", "I_InitGraphics", 60, "doom_spawned"):
            return
        res.check("doom_visible", until(
            lambda: Boot.colored(b.shot("doom")) > 0, 20))
        b.cmd("sendkey f10")
        b.cmd("sendkey y")
        if not res.check("doom_returned", b.wait_text(PROMPT, 30)):
            return
        ask(b, res, "uname -a", "Bunix 0.1 x86_64", 15, "shell_after_doom")
        ask(b, res, "ps", PROMPT, 15, "ps_after_doom")
        ask(b, res, "bnuy remove doom", "removed doom", 10, "remove")
        ask(b, res, "doom", "unknown command: doom", 10, "gone")


LUA_PROBE = [
    'local f = io.open("/tmp/n", "w") f:write("one\\n2.5 7\\n") f:close()',
    'f = io.open("/tmp/n", "r+") local a = f:read("l") local x, y = f:read("n", "n") f:close()',
    'print(a, x + y, #io.open("/tmp/n"):read("a"), 2^53 == 1 << 53, 7 // 2)',
    'print(string.format("%.3f %g", math.sin(1), 1e20), os.date("!%F", 951782400))',
]

def changed(before, path):
    with open(path, "rb") as f:
        return sum(a != b for a, b in zip(before, f.read()))


PUZZLES = ["mines", "sudoku", "fifteen", "net", "samegame", "flood",
           "lightup", "untangle", "bridges", "loopy", "pattern", "towers",
           "tents", "dominosa", "flip", "slant", "keen", "galaxies", "map",
           "pegs", "guess", "inertia", "cube"]


def install_all(b, res, repo, names):
    if not booted(b, res) or not add_ca(b, res, repo.pki.ca):
        return False
    ask(b, res, "bnuy update", "packages listed", 20, "update")
    return all([ask(b, res, "bnuy install " + n, "\ninstalled " + n, 30,
                    "install_" + n) for n in names])


def case_apps(ctx, res):
    repo = built_packages(ctx)
    wire, guest = repo.boot(ctx, "apps", ctx.disk("apps.img"))
    with wire, guest as b:
        if not install_all(b, res, repo,
                           ["lua", "sqlite", "figlet", "sl", "zork"]):
            return
        if write_lines(b, res, "/tmp/t.lua", LUA_PROBE, "lua_written"):
            ask(b, res, "lua /tmp/t.lua", "one\t9.5\t10\ttrue\t3\r\n"
                "0.841 1e+20\t2000-02-29", 15, "lua_runs")
        ask(b, res, "figlet Bunix", "|____/ \\__,_|_| |_|_/_/\\_\\", 10,
            "figlet_draws")
        ask(b, res, "sqlite /mnt/t.db", "sqlite> ", 10, "sqlite_starts")
        b.send("create table t(a, b); begin; insert into t values(1, 'x');")
        b.send("rollback; insert into t values(20, 'hop'), (3, 'bun');")
        ask(b, res, "select (a * 2) || b from t order by a;",
            "6bun\r\n40hop", 10, "sqlite_query")
        ask(b, res, ".quit", PROMPT, 10, "sqlite_quits")
        ask(b, res, "sqlite /mnt/t.db select count(*) from t;", "\n2\r\n", 10,
            "sqlite_kept")
        ask(b, res, "zork", "small mailbox here", 15, "zork_starts")
        ask(b, res, "open mailbox", "reveals a leaflet", 10, "zork_plays")
        ask(b, res, "quit", "wish to leave", 10, "zork_asks")
        ask(b, res, "y", PROMPT, 10, "zork_quits")
        b.send("sl")
        res.check("sl_runs", b.wait_text("(@@@)", 15))
        res.check("sl_ends", b.wait_text(PROMPT, 40))
        ask(b, res, "fsck", "no problems found", 30, "fsck")


def windows(ctx, res, tag, names):
    repo = built_packages(ctx)
    wire, guest = repo.boot(ctx, tag, ctx.disk(tag + ".img"))
    with wire, guest as b:
        if not install_all(b, res, repo, names):
            return
        ask(b, res, names[0], "no desktop, start one with wm", 10, "needs_wm")
        b.send("wm")
        if not res.check("desktop", b.wait_text(PROMPT, 20)):
            return
        time.sleep(1)
        with open(b.shot("app"), "rb") as f:
            before = f.read()
        for name in names:
            b.serdrain()
            b.send(name)
            if not res.check(name + "_shown", until(
                    lambda: changed(before, b.shot("app")) > 200000, 20)):
                return
            for key in ("right", "ret", "down", "ret"):
                b.cmd("sendkey " + key, 0.1)
            b.cmd("sendkey " + ("esc" if name == "gameboy" else "q"))
            res.check(name + "_quits", b.wait_text(PROMPT, 10))


def case_games(ctx, res):
    windows(ctx, res, "games", ["gameboy"] + PUZZLES[:6])


def case_puzzles(ctx, res):
    windows(ctx, res, "puzzles", PUZZLES[6:14])


def case_puzzles_more(ctx, res):
    windows(ctx, res, "puzzles-more", PUZZLES[14:])


JS_PROBE = [
    'print([3,1,2].sort().join("-"), JSON.stringify({x:[1,null]}), args[0])',
    'print(/(\\d+)-(\\d+)/.exec("tel 12-34")[2], Math.cbrt(-27))',
    'writeFile("/tmp/o", "hi\\n"); print(readFile("/tmp/o").length)',
    'print(new Date(0).toISOString()); null.x',
]


def case_tools(ctx, res):
    repo = built_packages(ctx)
    wire, guest = repo.boot(ctx, "tools", ctx.disk("tools.img"))
    with wire, guest as b:
        if not install_all(b, res, repo, ["js", "bzip2", "zork2", "zork3"]):
            return
        if write_lines(b, res, "/tmp/t.js", JS_PROBE, "js_written"):
            ask(b, res, "js /tmp/t.js yo", '1-2-3 {"x":[1,null]} yo\r\n'
                "34 -3\r\n3\r\n1970-01-01T00:00:00.000Z\r\nTypeError", 10,
                "js_runs")
        ask(b, res, "js", "js> ", 10, "js_starts")
        ask(b, res, "[1,2].map(function(x){return x*20})", "20,40", 10,
            "js_answers")
        ask(b, res, "quit", PROMPT, 10, "js_quits")
        b.send("cp /mnt/apps/js/js /tmp/a; cp /tmp/a /tmp/b; bzip2 /tmp/a")
        ask(b, res, "bzip2 -d /tmp/a.bz2; cmp /tmp/a /tmp/b; echo same",
            "echo same\r\nsame", 30, "bzip2_round_trip")
        if compile_lines(b, res, "/tmp/dn.c", [
                "#include <stdio.h>", "#include <netdb.h>",
                'int main(void){struct hostent *h=gethostbyname("%s");'
                % repo.HOST,
                'printf("at %x\\n",h?*(unsigned *)h->h_addr_list[0]:0);',
                "return 0;}"], "/tmp/dn", "dns_compile"):
            ask(b, res, "/tmp/dn", "at a00021e", 10, "dns_order")
        for name, words in (("zork2", "ancient barrow"),
                            ("zork3", "endless stair")):
            ask(b, res, name, words, 15, name + "_starts")
            ask(b, res, "quit", "wish to leave", 10, name + "_asks")
            ask(b, res, "y", PROMPT, 10, name + "_quits")
        ask(b, res, "fsck", "no problems found", 30, "fsck")


RED_CODE = bytes.fromhex(
    "78a2ff9a2c022010fb2c022010fba93f8d0620a9008d0620a9168d0720a9008d0620"
    "8d06208d05208d0520a90a8d0120a9018d1540a9bf8d0040a9088d0140a9fd8d0240"
    "a9008d03404c4980")


def recording(ctx, name):
    path = ctx.host_path(name)
    ctx.audio = "wav,path=" + path
    return path


def heard(path):
    with open(path, "rb") as f:
        pcm = array.array("h", f.read()[44:])
    left = pcm[0::2]
    loud = [i for i, v in enumerate(left) if abs(v) > 200]
    if not loud:
        return 0, 0
    left = left[loud[0]:loud[-1]]
    rises = [i for i, (a, b) in enumerate(zip(left, left[1:])) if a < 0 <= b]
    waves = sorted(b - a for a, b in zip(rises, rises[1:]))
    return len(left) / 44100, 44100 / waves[len(waves) // 2] if waves else 0


def case_nes(ctx, res):
    repo = built_packages(ctx)
    repo.files["red.nes"] = (b"NES\x1a\x01\x01" + bytes(10)
                             + RED_CODE.ljust(0x3FFC, b"\0")
                             + b"\x00\x80\x00\x80" + bytes(8192))
    sound = recording(ctx, "nes.wav")
    wire, guest = repo.boot(ctx, "nes", ctx.disk("nes.img"))
    with wire, guest as b:
        if not install_all(b, res, repo, ["nes"]):
            return
        ask(b, res, "httpget -o /tmp/red.nes https://" + repo.HOST + repo.ROOT
            + "red.nes", PROMPT, 20, "game_fetched")
        ask(b, res, "nes /tmp/none", "cannot read /tmp/none", 10, "missing")
        ask(b, res, "nes /mnt/apps/nes/LICENSE", "not a NES game", 10, "bad")
        b.send("wm")
        if not res.check("desktop", b.wait_text(PROMPT, 20)):
            return
        time.sleep(1)
        b.serdrain()
        b.send("nes /tmp/red.nes")
        res.check("red_screen", until(
            lambda: open(b.shot("red"), "rb").read().count(b"\xf8\x38\x00")
            > 50000, 20))
        time.sleep(3)
        b.cmd("sendkey esc")
        res.check("quits", b.wait_text(PROMPT, 10))
    seconds, pitch = heard(sound)
    res.check("plays_an_a", seconds > 0.5 and abs(pitch - 440) < 6)


def case_quake(ctx, res):
    repo = built_packages(ctx)
    sound = recording(ctx, "quake.wav")
    disk = ctx.disk("quake.img")
    wire, guest = repo.boot(ctx, "quake", disk)
    with wire, guest as b:
        if not booted(b, res) or not add_ca(b, res, repo.pki.ca):
            return
        ask(b, res, "bnuy update", "packages listed", 20, "update")
        if not ask(b, res, "bnuy install quake", "\ninstalled quake", 150,
                   "install"):
            return
        ask(b, res, "quake", "no desktop, start one with wm", 10, "needs_wm")
        b.send("wm")
        if not res.check("desktop", b.wait_text(PROMPT, 20)):
            return
        time.sleep(1)
        with open(b.shot("before"), "rb") as f:
            before = f.read()
        b.serdrain()
        b.send("quake +map lq_e0m6")
        if not res.check("shown", until(
                lambda: changed(before, b.shot("quake")) > 500000, 30)):
            return
        time.sleep(3)
        with open(b.shot("still"), "rb") as f:
            before = f.read()
        for _ in range(8):
            b.cmd("mouse_move 40 0", 0.1)
        res.check("mouse_turns", until(
            lambda: changed(before, b.shot("turned")) > 500000, 5))
        b.cmd("sendkey f6")
        time.sleep(2)
        for key in ("esc", "up", "ret", "y"):
            b.cmd("sendkey " + key)
            time.sleep(0.7)
        res.check("quits", b.wait_text(PROMPT, 15))
        ask(b, res, "ls /mnt/apps/quake", "lq_quick.sav", 10, "saved")
        ask(b, res, "head /mnt/apps/quake/config.cfg", "bind", 10, "config")
        ask(b, res, "sync", PROMPT, 10, "synced")
    res.check("sound", heard(sound)[0] > 3)
    quake_together(ctx, res, disk)


def quake_together(ctx, res, disk):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
    nic = ("-device", "e1000,netdev=n", "-netdev", "user,id=n")
    host = ctx.boot("host", disk=ctx.copy_disk(disk, "host.img"), extra=nic[:3]
                    + (nic[3] + ",hostfwd=udp:127.0.0.1:%d-:%d"
                       % (port, port),))
    with host as a, ctx.boot("guest", disk=disk, extra=nic) as b:
        for g, name in ((a, "host"), (b, "guest")):
            if not booted(g, res, name + "_boot"):
                return
            g.send("wm")
            if not res.check(name + "_desktop", g.wait_text(PROMPT, 20)):
                return
        time.sleep(1)
        a.send("quake -port %d -listen 4 +map lq_e0m6" % port)
        time.sleep(6)
        b.send("quake +connect 10.0.2.2:%d" % port)
        time.sleep(6)
        with open(b.shot("joined"), "rb") as f:
            before = f.read()
        b.cmd("sendkey w 1000")
        res.check("joined_and_walked", until(
            lambda: changed(before, b.shot("walked")) > 500000, 10))


class Browser:
    W, H = 640, 400

    def __init__(self, b):
        self.b = b
        self.path = os.path.join(b.dir, b.tag + "-abaco.ppm")
        self.pointer = None

    def start(self, line):
        self.b.serdrain()
        self.b.send("wm")
        if not self.b.wait_text("ush> ", 20):
            return False
        self.move(4, 4)
        self.b.send(line)
        return until(lambda: "Quit" in self.look()[0], 20)

    def look(self):
        if os.path.exists(self.path):
            os.unlink(self.path)
        self.b.cmd("screendump " + self.path, 0.1)
        until(lambda: os.path.exists(self.path) and
              os.path.getsize(self.path) >= ppm_expected_size(self.path) > 0,
              5)
        full = ppm_size(self.path)
        self.x = (full[0] - self.W - 8) // 2 + 4
        self.y = (full[1] - self.H - 8) // 2 + 4
        spots = [(4, 2), (56, 22)]
        spots += [(18, 44 + 16 * i) for i in range(21)] + [(4, 383)]
        return ppm_text(self.path, [(self.x + x, self.y + y)
                                    for x, y in spots], 51)

    def body(self):
        return "\n".join(self.look()[2:-1])

    def keys(self, data):
        self.b.ser.sendall(data)

    def shows(self, *needles, timeout=15):
        def test():
            self.last = "\n".join(self.look())
            return all(n in self.last for n in needles)
        found = until(test, timeout)
        if not found:
            print("wanted", needles, "in\n" + self.last)
        return found

    def go(self, url, *needles, timeout=15):
        self.keys(b"l" + url.encode() + b"\n")
        return self.shows(*needles, timeout=timeout)

    def move(self, x, y):
        if self.pointer is None:
            for _ in range(6):
                self.b.cmd("mouse_move -200 -200", 0.05)
            self.pointer = (0, 0)
        while self.pointer != (x, y):
            step = [max(-100, min(100, to - at))
                    for to, at in zip((x, y), self.pointer)]
            self.b.cmd("mouse_move %d %d" % tuple(step), 0.05)
            self.pointer = tuple(at + d for at, d in zip(self.pointer, step))

    def tap(self, x, y, button=1):
        self.move(x, y)
        self.b.cmd("mouse_button %d" % button, 0.15)
        self.b.cmd("mouse_button 0", 0.1)

    def click(self, x, y, button=1):
        self.tap(self.x + x, self.y + y, button)
        self.move(4, 4)

    def click_text(self, needle, button=1):
        for i, row in enumerate(self.look()[2:-1]):
            if needle in row:
                self.click(18 + 12 * row.index(needle) + 6,
                           44 + 16 * i + 8, button)
                return True
        return False


ABACO_PAGE = b"""<!DOCTYPE html><HTML><head><title>Front &amp; centre</title>
<style>p { color: red }</style><script>if (a < b) document.write("no")</script>
</head><body><!-- hidden > words --><h1>Big heading</h1>
<p>Some <b>bold</b>
   text, &lt;tag&gt; caf&eacute; caf\xc3\xa9 &#8220;quoted&#x201d; a&nbsp;b
<p>line one<br>line two
<ul><li>apple<li><p>pear</p><ul><li>nested</ul></ul><ol><li>first<li>second</ol>
<table><tr><th>Name</th><th>Size</th></tr><tr><td><p>alpha</p></td><td>12</td>
</tr></table><hr><pre>
a  b
  c</pre>
<a href="two.html">next to it</a> <img src="x.png" alt="a cat">
</body></html>"""

ABACO_LINKS = b"""<title>Links</title><a href="../up.html?a=1&amp;b=2">up</a>
<a href='/root.html'>root</a> <a href=//w.test/host.html>host</a>
<a href="?q=2">query</a> <a href="mailto:x@y.z">mail</a>
<a href="#end">jump</a><br>""" + b"filler<br>" * 60 + b"<p id=end>the end"

ABACO_BROKEN = [
    b"<p>before <a href=\"x>after</p><b>more",
    b"<<p>a < b && c &bogus; &#xZZ; &#99999999; &amp",
    b"</ul></ul></table></a><li>loose<td>cell<tr><h1>head<p>plain",
    b"<title>never closed<p>shown",
    b"text<!-- never closed <p>gone",
    b"\x00\xff\xfe\xc3 bytes \xe2\x82<",
    b"<" + b"b" * 5000 + b">long name <a" + b" x" * 9000 + b">many",
    b"<ul>" * 3000 + b"deep" + b"</ul>" * 4000 + b"out",
    b"open tag <a href=",
]


def case_abaco(ctx, res):
    from ether import Wire
    long_page = b"".join(b"<p>row %d of the long page" % i
                         for i in range(6000))
    files = {
        "/": page(ABACO_PAGE), "/two.html": page(b"<h2>Second</h2>two"),
        "/dir/links.html": page(ABACO_LINKS), "/up.html?a=1&b=2":
        page(b"went up"), "/root.html": page(b"at the root"),
        "/host.html": page(b"host page"),
        "/dir/links.html?q=2": page(b"query page"),
        "/plain.txt": page(b"a <b>\n\n  raw", kind="text/plain"),
        "/long.html": page(long_page),
        "/base.html": page(b"<base href=/dir/><a href=links.html>based</a>"),
    }
    for i, text in enumerate(ABACO_BROKEN):
        files["/bad%d" % i] = page(text)
    port, seen = web(files)
    wire = Wire(names={"w.test": "10.0.2.9"}, services={80: port})
    with wire, ctx.boot("abaco", extra=wire.args()) as b:
        if not booted(b, res):
            return
        ask(b, res, "abaco w.test", "no desktop", 10, "needs_desktop")
        w = Browser(b)
        if not res.check("window", w.start("abaco w.test")):
            return
        res.check("loaded", w.shows("http://w.test/", "Front & centre"))
        text = w.body()
        res.note("page", text.splitlines())
        for name, want in [
                ("heading", "Big heading\n\nSome bold text, <tag> cafe cafe"),
                ("entities", "\"quoted\" a b"),
                ("line_break", "line one\nline two\n"),
                ("lists", "  * apple\n  * pear\n    * nested\n"),
                ("numbered", "  1. first\n  2. second\n"),
                ("table", "Name            Size\nalpha           12"),
                ("preformatted", "a  b\n  c")]:
            res.check(name, want in text)
        res.check("nothing_hidden_shown", "hidden" not in text
                  and "color" not in text and "write" not in text)
        res.check("image_text", w.shows("next to it [a cat]") or
                  (w.keys(b"\x1b[4~") or w.shows("next to it [a cat]")))
        w.keys(b"\t")
        res.check("link_target", w.shows("two.html"))
        w.keys(b"\n")
        res.check("relative_link", w.shows("w.test/two.html", "Second\n\ntwo"))
        w.keys(b"b")
        res.check("back", w.shows("next to it") and
                  w.look()[1].split()[0] == "http://w.test/")
        w.keys(b"f")
        res.check("forward", w.shows("w.test/two.html", "two"))
        w.keys(b"f")
        res.check("no_more", w.shows("this is the last page"))
        had = len(seen)
        w.keys(b"r")
        res.check("reload", until(lambda: len(seen) == had + 1))

        res.check("typed_url", w.go("w.test/dir/links.html", "up root host"))
        for i, (path, want) in enumerate([
                ("/up.html?a=1&b=2", "went up"),
                ("/root.html", "at the root"), ("/host.html", "host page"),
                ("/dir/links.html?q=2", "query page")]):
            w.keys(b"\t" * (i + 1) + b"\n")
            res.check("link_%d" % i, w.shows(want) and seen[-1][0] == path)
            w.keys(b"b")
            w.shows("up root host")
        w.keys(b"\t" * 5 + b"\n")
        res.check("mail_refused", w.shows("cannot open mailto:"))
        had = len(seen)
        w.keys(b"\t\n")
        res.check("anchor", w.shows("the end") and len(seen) == had)
        w.go("w.test/base.html", "based")
        w.keys(b"\t\n")
        res.check("base", w.shows("up root host"))
        res.check("plain_text", w.go("w.test/plain.txt", "a <b>\n\n  raw"))

        for i, (want, foot) in enumerate([
                ("before after\n\nmore", ""), ("<\n\na < b && c &bogus; &#xZZ;", ""),
                ("* loose", ""), ("shown", "never closed"), ("text", ""),
                ("bytes", ""), ("long name many", ""), ("deep", ""),
                ("open tag", "")]):
            res.check("broken_%d" % i, w.go("w.test/bad%d" % i, "/bad%d" % i,
                                            want, foot))

        res.check("long_page", w.go("w.test/long.html", "row 0 of"))
        w.keys(b"\x1b[6~")
        res.check("page_down", w.shows("row 15 of"))
        w.keys(b"\x1b[4~")
        res.check("page_end", w.shows("row 5999 of"))
        w.keys(b"\x1b[1~")
        res.check("page_home", w.shows("row 0 of"))
        w.keys(b"q")
        res.check("quit", b.wait_text(PROMPT, 10))
        res.check("window_gone", "Quit" not in w.look()[0])
        ask(b, res, "version", "Bunix 0.1", 15, "shell_after")


def case_abaco_mouse(ctx, res):
    from ether import Wire
    files = {
        "/a": page(b"<title>A</title>page a <a href=/b>to b</a>"),
        "/b": page(b"<title>B</title>page b"),
        "/long": page(b"".join(b"<p>row %d end" % i for i in range(300))),
        "/big": page(b"word " * 230000),
    }
    port, seen = web(files)
    wire = Wire(names={"w.test": "10.0.2.9"}, services={80: port})
    with wire, ctx.boot("mouse", extra=wire.args()) as b:
        if not booted(b, res):
            return
        w = Browser(b)
        if not res.check("window", w.start("abaco w.test/a &")):
            return
        res.check("loaded", w.shows("page a to b"))
        res.check("click_link", w.click_text("to b") and w.shows("page b"))
        w.click(4 + 12, 10)
        res.check("click_back", w.shows("page a to b"))
        w.click(4 + 12 * 5, 10)
        res.check("click_forward", w.shows("page b"))
        w.click(4 + 12, 10)
        w.shows("page a")
        res.check("right_click_new_page", w.click_text("to b", 2)
                  and w.shows("page b", "2/2"))
        w.click(4 + 12 * 21, 10)
        res.check("next_page", w.shows("page a", "1/2"))
        w.click(4 + 12 * 26, 10)
        res.check("close_page", w.shows("page b", "1/1"))
        w.click(200, 30)
        w.keys(b"w.test/long\n")
        res.check("click_url", w.shows("row 0 end"))
        w.click(5, 44 + 335)
        res.check("scroll_bar", w.shows("row 299 end"))

        w.keys(b"\x1b[1~")
        w.shows("row 0 end")
        w.move(500, 400)
        b.cmd("mouse_move 0 0 -1", 0.3)
        res.check("wheel_down", w.shows("row 6 end")
                  and "row 0 end" not in " ".join(w.look()))
        b.cmd("mouse_move 0 0 1", 0.3)
        res.check("wheel_up", w.shows("row 0 end"))
        w.keys(b"\x1b[4~")

        w.tap(60, 330)
        b.send("abaco w.test/a")
        res.check("second_window", w.shows("page a to b", "1/1"))
        w.keys(b"\t\n")
        res.check("second_follows", w.shows("page b"))
        w.keys(b"q")
        b.wait_text(PROMPT, 5)

        def free_frames():
            w.tap(60, 330)
            b.send("cat /proc/mem")
            b.wait_text("frames free ", 5)
            time.sleep(0.2)
            n = int(re.findall(r"frames free (\d+)", b.serial())[-1])
            w.tap(400, 190)
            return n

        w.tap(400, 190)
        res.check("first_kept", w.shows("row 299 end"))
        res.check("too_long", w.go("w.test/big", "over 1 MB"))
        before = free_frames()
        for i in range(4):
            w.keys(b"b")
            w.shows("row 299 end")
            w.keys(b"f")
            w.shows("over 1 MB")
        after = free_frames()
        res.note("frames", (before, after))
        res.check("memory_reused", before == after)
        res.check("still_answers", w.go("w.test/b", "page b"))


JPEG = (
    "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAA0JCgsKCA0LCgsODg0PEyAVExISEyccHhcg"
    "LikxMC4pLSwzOko+MzZGNywtQFdBRkxOUlNSMj5aYVpQYEpRUk//2wBDAQ4ODhMREyYV"
    "FSZPNS01T09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09P"
    "T09PT0//wAARCAAgADADASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAT/xAAU"
    "EAEAAAAAAAAAAAAAAAAAAAAA/8QAFQEBAQAAAAAAAAAAAAAAAAAAAAb/xAAUEQEAAAAA"
    "AAAAAAAAAAAAAAAA/9oADAMBAAIRAxEAPwCsBJqoAAAAAAAAAB//2Q==")
PROGRESSIVE = (
    "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAA0JCgsKCA0LCgsODg0PEyAVExISEyccHhcg"
    "LikxMC4pLSwzOko+MzZGNywtQFdBRkxOUlNSMj5aYVpQYEpRUk//2wBDAQ4ODhMREyYV"
    "FSZPNS01T09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09P"
    "T09PT0//wgARCAAgADADASIAAhEBAxEB/8QAFQABAQAAAAAAAAAAAAAAAAAAAAT/xAAV"
    "AQEBAAAAAAAAAAAAAAAAAAAABf/aAAwDAQACEAMQAAABnFiYAAAAB//EABQQAQAAAAAA"
    "AAAAAAAAAAAAAED/2gAIAQEAAQUCR//EABQRAQAAAAAAAAAAAAAAAAAAACD/2gAIAQMB"
    "AT8BX//EABQRAQAAAAAAAAAAAAAAAAAAACD/2gAIAQIBAT8BX//EABQQAQAAAAAAAAAA"
    "AAAAAAAAAED/2gAIAQEABj8CR//EABQQAQAAAAAAAAAAAAAAAAAAAED/2gAIAQEAAT8h"
    "R//aAAwDAQACAAMAAAAQAAAAAA//xAAUEQEAAAAAAAAAAAAAAAAAAAAg/9oACAEDAQE/"
    "EF//xAAUEQEAAAAAAAAAAAAAAAAAAAAg/9oACAECAQE/EF//xAAUEAEAAAAAAAAAAAAA"
    "AAAAAABA/9oACAEBAAE/EEf/2Q==")
GIF = (
    "R0lGODdhKAAYAIEAAACgAAAAAAAAAAAAACwAAAAAKAAYAEAINAABCBxIsKDBgwgTKlzI"
    "sKHDhxAjSpxIsaLFixgzatzIsaPHjyBDihxJsqTJkyhTqlzpMCAAOw==")


def png(width, height, pixel):
    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data +
                struct.pack(">I", zlib.crc32(kind + data)))
    rows = (b"\0" + bytes(pixel) * width) * height
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(
        ">IIBBBBB", width, height, 8, {3: 2, 4: 6}[len(pixel)], 0, 0, 0)) +
        chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def case_abaco_pics(ctx, res):
    import base64
    from ether import Wire
    raw = {
        "/red.png": png(40, 30, (255, 0, 0)),
        "/wide.png": png(2000, 100, (0, 0, 255)),
        "/half.png": png(50, 20, (0, 0, 0, 51)),
        "/dot.png": png(1, 1, (0, 255, 255)),
        "/flat.jpg": base64.b64decode(JPEG),
        "/late.jpg": base64.b64decode(PROGRESSIVE),
        "/leaf.gif": base64.b64decode(GIF),
        "/cut.png": png(40, 30, (255, 0, 255))[:60],
        "/junk.png": b"\x89PNG\r\n\x1a\n" + b"\xff" * 3000,
        "/huge.png": png(8000, 4000, (255, 0, 255)),
        "/tall.png": png(100, 1600, (128, 64, 0)),
    }
    files = {name: page(data, kind="image/x") for name, data in raw.items()}
    files["/"] = page(b"""<p>before<img src=red.png alt="a red box">after
        <p><img src=dot.png><a href=next.html><img src=leaf.gif></a>
        <p><img src="flat.jpg"> <img src=late.jpg><br><img src=half.png>
        <p>last words""")
    files["/next.html"] = page(b"next page")
    files["/bad.html"] = page(b"""<img src=cut.png alt=one><p>
        <img src=junk.png alt=two><p><img src=huge.png alt=three><p>
        <img src=none.png alt=four><p><img alt=five><p>
        <img src="mailto:x" alt=six><p><img src=red.png alt=seven>done""")
    files["/size.html"] = page(b"""<img src=red.png width=80><p>
        <img src=red.png width=10 height=60><p><img src=wide.png>""")
    files["/many.html"] = page(b"<img src=tall.png>" * 40 + b"<p>end")
    port, seen = web(files)
    wire = Wire(names={"w.test": "10.0.2.9"}, services={80: port})
    with wire, ctx.boot("pics", extra=wire.args()) as b:
        if not booted(b, res):
            return
        w = Browser(b)
        if not res.check("window", w.start("abaco w.test")):
            return

        def count(rgb):
            w.look()
            return b.color_count(w.path, rgb)

        def painted(name, rgb, want, timeout=15):
            ok = until(lambda: count(rgb) == want, timeout)
            res.check(name, ok, "" if ok else str(count(rgb)))

        painted("png", (255, 0, 0), 1200)
        painted("gif", (0, 160, 0), 40 * 24 - 2 * (40 + 22))
        res.check("jpeg", until(lambda: ppm_near(
            w.look() and w.path, (250, 120, 10)) == 48 * 32))
        res.check("progressive_jpeg", until(lambda: ppm_near(
            w.look() and w.path, (10, 120, 250)) == 48 * 32))
        painted("alpha", (204, 204, 204), 1000)
        text = w.body()
        res.check("text_around", text.startswith("before\n")
                  and "\nafter\n" in text and "last words" in text
                  and "red box" not in text)
        w.click(18 + 20, 44 + 16 * 6 + 8)
        res.check("click_picture", w.shows("next page"))
        res.check("pictures_gone", count((255, 0, 0)) == 0)
        w.keys(b"b")
        painted("back", (255, 0, 0), 1200)

        w.go("w.test/bad.html", "[one]")
        painted("good_after_bad", (255, 0, 0), 1200, 20)
        res.check("alt_kept", w.shows("[one]", "[two]", "[three]", "[four]",
                                      "[six]", "done"))
        w.go("w.test/size.html", "w.test/size.html")
        painted("sizes", (255, 0, 0), 80 * 60 + 10 * 60)
        painted("shrunk", (0, 0, 255), 612 * 30)
        w.go("w.test/red.png", "w.test/red.png")
        painted("opened_directly", (255, 0, 0), 1200)
        res.check("junk_reported", w.go("w.test/junk.png",
                                        "cannot read this picture"))

        w.go("w.test/many.html", "w.test/many.html")
        res.check("all_fetched", until(lambda: sum(
            p == "/tall.png" for p, _ in seen) == 40, 30))
        w.keys(b"\x1b[4~")
        res.check("scrolls", w.shows("end"))
        w.keys(b"r")
        res.check("reload_keeps_place", until(lambda: sum(
            p == "/tall.png" for p, _ in seen) == 80, 30)
            and w.shows("end") and count((128, 64, 0)) > 0)
        w.keys(b"r")
        time.sleep(0.5)
        w.keys(b"\x1b")
        had = len(seen)
        time.sleep(1)
        res.check("esc_stops", len(seen) <= had + 1)
        res.check("still_answers", w.go("w.test/next.html", "next page"))


def case_abaco_web(ctx, res):
    import json
    from ether import Wire
    if not shutil.which("openssl"):
        raise SkipCase("openssl not found")
    pki = Pki(ctx.host_path("pki"))
    hits = [{"URL": "http://w.test/hit", "Title": "Tom &amp; J\u00e9rry",
             "Snippet": "from the page", "Description": ""},
            {"URL": "https://good.test/", "Title": "",
             "Snippet": "no", "Description": "about \"it\""},
            {"NextOffset": 24, "Extra": [1, {"a": [None]}, "x"]}]
    replies = {
        "/json/?q=plan+9%26c": page(json.dumps(hits).encode(),
                                    kind="application/json"),
        "/json/?q=plan+9%26c&p=2": page(b"[]", kind="application/json"),
        "/json/?q=broken": page(b'[{"URL": "http://w.test/", "Tit',
                                kind="application/json"),
        "/json/?q=wrong": page(b"<html>sorry", kind="application/json"),
        "/json/?q=busy": page(b"try later", "503 Unavailable"),
    }
    wiby, asked = web(replies, pki.cert("wiby", "wiby.me"))
    good, _ = web({"/": page(b"<p>over https")},
                  pki.cert("good", "good.test"))
    fake, _ = web({"/": page(b"<p>never shown")},
                  pki.cert("fake", "fake.test", ca="rogue"))
    plain, _ = web({
        "/hit": page(b"found it"), "/moved": page(
            b"", "302 Found", ["Location: https://good.test/"]),
        "/cut": [page(b"x" * 900)[:400]],
        "/zip": page(b"PK", kind="application/zip"),
        "/stall": [page(b"y" * 90000)[:40000], 30.0]})
    wire = Wire(names={"w.test": "10.0.2.9", "wiby.me": "10.0.2.31",
                       "good.test": "10.0.2.32", "fake.test": "10.0.2.33"},
                services={("10.0.2.9", 80): plain, ("10.0.2.31", 443): wiby,
                          ("10.0.2.32", 443): good,
                          ("10.0.2.33", 443): fake})
    with wire, ctx.boot("web", disk=ctx.disk("web.img"),
                        extra=("-cpu", "max") + wire.args()) as b:
        if not booted(b, res) or not add_ca(b, res, pki.ca):
            return
        w = Browser(b)
        if not res.check("window", w.start("abaco")):
            return
        res.check("home", w.shows("Search with Wiby", "1/1")
                  and not asked)
        w.keys(b"plan 9&c\n")
        res.check("home_search", w.shows("Search: plan 9&c", "about"))
        w.keys(b"b")
        res.check("back_home", w.shows("Search with Wiby"))
        w.keys(b"f")
        res.check("forward_again", w.shows("Search: plan 9&c"))
        w.keys(b"w")
        res.check("new_page_home", w.shows("Search with Wiby", "2/2"))
        w.keys(b"\x1b")
        time.sleep(0.3)
        w.keys(b"x")
        res.check("home_closed", w.shows("Search: plan 9&c", "1/1"))
        res.check("https", w.go("https://good.test/", "over https"))
        res.check("redirect_to_https", w.go("w.test/moved", "over https",
                                            "https://good.test/"))
        res.check("bad_certificate",
                  w.go("https://fake.test/", "not from a known"))
        res.check("page_kept", "over https" in w.body())
        res.check("not_found", w.go("w.test/none", "not here",
                                    "the server answered 404"))
        res.check("no_host", w.go("nowhere.test", "cannot find that host"))
        res.check("cut_short", w.go("w.test/cut", "cut short"))
        res.check("unknown_kind", w.go("w.test/zip", "cannot show application"))
        res.check("bad_address", w.go("a b/c", "bad address"))

        def search(words, *needles, timeout=15):
            w.keys(b"s" + words + b"\n")
            return w.shows(*needles, timeout=timeout)

        res.check("search", search(b"plan 9&c", "Search: plan 9&c",
                                   "Results from wiby.me"))
        text = w.body()
        res.note("results", text.splitlines())
        res.check("result", "Tom & Jerry\nhttp://w.test/hit\nfrom the page"
                  in text)
        res.check("result_description",
                  "https://good.test/\nhttps://good.test/\nabout \"it\""
                  in text)
        w.keys(b"\t")
        res.check("wiby_link", w.shows("https://wiby.me/"))
        w.keys(b"\t\n")
        res.check("open_result", w.shows("found it", "w.test/hit"))
        w.keys(b"b")
        res.check("back_to_results", w.shows("Tom & Jerry"))
        w.keys(b"\t\t\t\t\n")
        res.check("more_results", w.shows("Nothing was found.")
                  and asked[-1][0].endswith("&p=2"))
        res.check("broken_json", search(b"broken", "makes no sense"))
        res.check("not_json", search(b"wrong", "makes no sense"))
        res.check("search_error", search(b"busy", "try later",
                                         "the server answered 503"))
        w.keys(b"lw.test/stall\n")
        res.check("loading", w.shows("KB (Esc stops)"))
        res.check("timeout", w.shows("the server stopped answering",
                                     timeout=25))
        res.check("after_timeout", w.go("w.test/hit", "found it"))


def case_older_disk(ctx, res):
    disk = ctx.disk("older.img")
    with ctx.boot("write", disk=disk) as b:
        if not booted(b, res):
            return
        ask(b, res, "write /mnt/keep \"precious\\n\"", "wrote 9", 10,
            "written")
        ask(b, res, "cat /proc/disk", "last error", 10, "disk_info")
        ask(b, res, "sync", "disk flushed", 10, "sync")
        start = int(re.search(r"filesystem at (\d+)", b.serial()).group(1))
    with open(disk, "r+b") as f:
        f.seek(start * SECT)
        data = f.read(1 << 20)
        f.seek(start * SECT)
        f.write(bytes(len(data)))
        f.seek((start + 8192) * SECT)
        f.write(data)
    with ctx.boot("find", disk=disk) as b:
        if not booted(b, res):
            return
        ask(b, res, "cat /mnt/keep", "\nprecious", 10, "found")
        ask(b, res, "cat /proc/disk", "filesystem at %d" % (start + 8192),
            10, "older_place")
        ask(b, res, "fsck", "no problems found", 30, "fsck")


def case_rng(ctx, res):
    with ctx.boot("rng-hw", extra=("-cpu", "max")) as b:
        if not booted(b, res, "rng_hw_boot"):
            return
        res.check("rng_hw_source", "rng:       rdseed" in b.serial())
        ask(b, res, "dd if=/dev/urandom bs=16 count=1 > /tmp/a", PROMPT,
            15, "rng_read_a")
        ask(b, res, "dd if=/dev/urandom bs=16 count=1 > /tmp/b", PROMPT,
            15, "rng_read_b")
        ask(b, res, "cmp /tmp/a /tmp/b", "differ", 15, "rng_distinct")
        if compile_lines(b, res, "/tmp/gr.c", RNG_PROBE, "/tmp/gr",
                         "rng_compile"):
            ask(b, res, "/tmp/gr", "r=300 filled=1 z=0 bad=-1", 15,
                "rng_syscall")

    with ctx.boot("rng-none") as b:
        if not booted(b, res, "rng_none_boot"):
            return
        res.check("rng_none_source", "rng:       unavailable" in b.serial())
        if compile_lines(b, res, "/tmp/gr.c", RNG_PROBE, "/tmp/gr",
                         "rng_fail_compile"):
            ask(b, res, "/tmp/gr", "r=-1 filled=0 z=0 bad=-1", 15,
                "rng_syscall_fails")


def case_usercopy(ctx, res):
    with ctx.boot("usercopy") as b:
        if not booted(b, res, "usercopy_boot"):
            return
        if not compile_lines(b, res, "/tmp/uc.c", USERCOPY_PROBE, "/tmp/uc",
                             "usercopy_compile"):
            return
        ask(b, res, "/tmp/uc", "a=0 b=8 c=0 d=0 f=0", 15,
            "usercopy_rejected")
        ask(b, res, "echo stillalive", "stillalive", 15, "usercopy_survived")


CLIB_PROBE = [
    "#include <stdio.h>",
    "#include <string.h>",
    "#include <math.h>",
    "#include <time.h>",
    "int main(void){",
    "int a=0,n=0; float f=0; char c=0,w[8]; time_t t=951782400;",
    'sscanf("12,x7.5k=v","%d,%c%f%[a-z]%n",&a,&c,&f,w,&n);',
    'printf("scan %d %c %.1f %s %d\\n",a,c,f,w,n);',
    'printf("math %g %g %.4f %.4f %g\\n",floor(-3.5),pow(2,53),sin(2),log(10),fmod(7.5,2));',
    'printf("form %.2f %8.3e %g %g\\n",3.14159,1234.5,1e-5,0.1);',
    'struct tm *m=gmtime(&t); printf("date %d-%d-%d %d\\n",m->tm_year,m->tm_mon,m->tm_mday,mktime(m)==t);',
    'FILE *p=fopen("/tmp/k","w"); fputs("hello",p); fclose(p);',
    'p=fopen("/tmp/k","r+"); int h=fgetc(p); ungetc(h,p); h=fgetc(p);',
    "fseek(p,1,SEEK_SET); fputc(97,p); fclose(p);",
    'p=fopen("/tmp/k","r"); fgets(w,8,p); printf("file %c %s %d\\n",h,w,fclose(p));',
    'p=fopen("/none/k","w"); fputs("x",p); printf("lost %d\\n",fclose(p)==EOF);',
    "return 0;}",
]


def case_clib(ctx, res):
    with ctx.boot("clib") as b:
        if not booted(b, res) or not compile_lines(
                b, res, "/tmp/cl.c", CLIB_PROBE, "/tmp/cl", "compile"):
            return
        ask(b, res, "/tmp/cl", "scan 12 x 7.5 k 8\r\n"
            "math -4 9.0072e+15 0.9093 2.3026 1.5\r\n"
            "form 3.14 1.234e+03 1e-05 0.1\r\n"
            "date 100-1-29 1\r\n"
            "file h hallo 0\r\nlost 1", 10, "output")


CASES = [
    ("shell", case_shell, False),
    ("perf", case_perf, False),
    ("top", case_top, False),
    ("wm", case_wm, True),
    ("bao", case_bao, True),
    ("wm-frames", case_wm_frames, True),
    ("theme", case_theme, False),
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
    ("opl", case_opl, False),
    ("play", case_play, False),
    ("net", case_net, False),
    ("net-loss", case_net_loss, False),
    ("net-tcp", case_net_tcp, False),
    ("net-udp", case_net_udp, False),
    ("net-ids", case_net_ids, False),
    ("http", case_http, False),
    ("https", case_https, False),
    ("https-use", case_https_use, False),
    ("storage", case_storage, False),
    ("older-disk", case_older_disk, False),
    ("rng", case_rng, False),
    ("usercopy", case_usercopy, False),
    ("boot", case_boot, False),
    ("bnuy", case_bnuy, False),
    ("bnuy-bad", case_bnuy_bad, False),
    ("bnuy-full", case_bnuy_full, False),
    ("doom", case_doom_package, True),
    ("apps", case_apps, True),
    ("games", case_games, True),
    ("puzzles", case_puzzles, True),
    ("puzzles-more", case_puzzles_more, True),
    ("tools", case_tools, False),
    ("nes", case_nes, True),
    ("quake", case_quake, True),
    ("clib", case_clib, True),
    ("abaco", case_abaco, True),
    ("abaco-mouse", case_abaco_mouse, True),
    ("abaco-pics", case_abaco_pics, True),
    ("abaco-web", case_abaco_web, True),
]


def by_name(name):
    for entry in CASES:
        if entry[0] == name:
            return entry[1]
    raise KeyError(name)
