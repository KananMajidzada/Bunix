Bunix — Bunny's Unix
it was originally created by KananMajidzada and continued by me.

Bunix is a small Unix-like operating system written in Hare. It boots on x86-64,
comes with its own shell, window manager, C compiler, editor, filesystem and
sound, and it can boot from a hard disk or USB drive without a host kernel.

The idea is simple: programs are ordinary programs. The shell is a program, the
desktop is a program, the C compiler is a program, and DOOM is a program. The
kernel provides files, processes, memory, devices and a framebuffer. It does not
know the names of your apps.

![Bunix at the shell](doc/readme-shell.png)

At `ush>` you can start working right away. Type `help` to see what the shell
knows, or `tutorial` for a guided walk through the system. `date` shows the RTC
clock, `sync` flushes disk writes, `reboot` restarts, and `halt`/`shutdown`
powers off.

![Bunix desktop](doc/readme-desktop.png)

Typing `wm` starts the window manager. It opens a terminal window with a fresh
`ush>` prompt, and you can keep working there.

Try it quickly

Build it:

```sh
make
```

Then boot the kernel directly in QEMU:

```sh
GDK_BACKEND=x11 /usr/bin/qemu-system-x86_64 -m 256 -cpu max \
  -kernel bunix.bin -display gtk,grab-on-hover=on -serial stdio
```

Or just:

```sh
make run
```

`make run` also gives the machine a Sound Blaster 16 and connects its sound to
your speakers. `make run-nographic` runs the same machine without a window.
The run targets use KVM when available and fall back to software CPU emulation.
To force software emulation for comparison, use `make run QEMU_ACCEL=tcg`.

Use `/usr/bin/qemu-system-x86_64`, not the copy in `~/.local/bin`; that copy was
built without GTK video support. If your system QEMU lives somewhere else, set
`QEMU` in `config.mk`.

The QEMU window shows the framebuffer. The terminal you started QEMU from is
the serial line, so it also shows `ush>` and accepts typing.

## Keyboard focus on Wayland

On a Wayland desktop, GTK sometimes leaves keyboard focus with the terminal
that launched QEMU. `make run` now forces X11 and grabs keys on hover. For a
manual QEMU command, force the backend yourself:

```sh
GDK_BACKEND=x11 /usr/bin/qemu-system-x86_64 ...your usual arguments...
```

On the Bunix development machine this is already set in the shell startup
files, and a small autostart helper focuses new QEMU windows. This is a host
display issue, not the Bunix keyboard driver.

Installing Bunix on a disk

The installer needs a disk of at least **128 MB**. A smaller disk is refused
with:

```text
The disk is too small to hold Bunix.
```

Make a blank raw disk image:

```sh
qemu-img create -f raw disk.img 128M
```

Boot Bunix with that disk attached:

```sh
/usr/bin/qemu-system-x86_64 -m 256 -cpu max \
  -kernel bunix.bin -display gtk -serial stdio \
  -drive file=disk.img,format=raw,if=ide
```

At the `ush>` prompt, type:

```text
ush> install
```

The installer shows the disk, its size and its partition table. It explains
what it will write before it writes anything. Read it, then answer:

```text
Write to the disk? (yes/no) yes
```

Only the full word `yes` starts the write. Anything else leaves the disk alone.
When it finishes you will see:

```text
Bunix is on the disk. Take it out, put it in the machine
you want, and start it from the disk.
```

The installer writes a new MBR, the second stage, the kernel and the Bunix
filesystem. It also understands GPT disks: a GPT disk gets a fresh GPT and a
protective MBR. Files already inside the Bunix filesystem keep their contents.

Now boot from the disk itself, with no `-kernel`:

```sh
/usr/bin/qemu-system-x86_64 -m 256 -cpu max \
  -drive file=disk.img,format=raw,if=ide -boot c \
  -display gtk -serial stdio \
  -audiodev pa,id=snd0 -device sb16,audiodev=snd0 \
  -M pcspk-audiodev=snd0
```

Bunix starts at `ush>`. No desktop is running yet:

```text
no desktop started. Type 'install' to put Bunix on a disk.
bunix user shell, type 'help'
ush>
```

Type `wm` to start the desktop:

```text
ush> wm
```

The desktop opens its own shell in the first terminal window. A boot line can
still pass `wm=/wm` to start the desktop during boot.

Right-click the empty desktop for the menu. Choosing an item turns the pointer
into that tool, and the pointer goes back to an arrow after one use:

| Item | Then |
| --- | --- |
| New | hold a button and sweep out the new terminal |
| Resize | press on a window near a corner and drag that corner |
| Move | press on a window and drag it |
| Delete | click the window to close; its programs are killed |
| Hide | click the window to hide; it is listed in the menu until it is picked |
| Exit | close every window and return to the console shell |

Clicking the empty desktop puts any tool except New back unused. Dragging a
border with the left button resizes a window, and with the right button moves
it. A right-click inside a program's window goes to the program. The wheel
scrolls the terminal under the pointer, and pages in `abaco`. `bao` starts the
tiling desktop instead.

The shell

`ush` keeps a working directory, a history and a few aliases. The up and down
arrows walk the history, and the prompt stays in front of the command.

```text
ush> cd /usr/include
ush> ls stdio.h
stdio.h
ush> pwd
/usr/include
ush> alias ll="ls -l"
ush> ll /bin
hello                       12392
wc                          21552
ush> history
1  cd /usr/include
2  ls stdio.h
```

Everything you can name is a file: directories, the disk, memory, pipes, the
screen and the keyboard. That makes the shell small, because most work is just
reading and writing files.

A `*` is expanded for commands that take paths:

```text
ush> cd /usr/include
ush> ls std*.h
stdalign.h
stdarg.h
stdbool.h
```

A `>` writes output to a file, and `>>` adds to it:

```text
ush> ls /usr/include > /tmp/list
ush> wc -l /tmp/list
44 /tmp/list
```

A pipe is a file too. The left command finishes first, then the right command
reads the file it made:

```text
ush> cat /tmp/list | grep std | head -3
stdalign.h
stdarg.h
stdbool.h
```

Words grow before the command runs: `$NAME` is a variable, `$?` the last exit
status, `$((...))` arithmetic, `$(...)` the output of a command, and `{a,b}`
or `{1..9}` pick a few words at once.

```text
ush> echo $((2 + 3)) $(echo hi) x{1..3}y
5 hi x1y x2y x3y
```

`exec cmd` runs `cmd` and then leaves the shell, which is how a boot script
hands the machine over. Programs sleep in the kernel (`sleep`, `nanosleep`,
`pause`, `alarm`), and a parent hears `SIGCHLD` when a child exits.
Directories in the initial tree hold up to 128 entries; directory blocks on
disk hold 10 entries each and chain up to 16 blocks.

Quotes keep a name with a space together:

```text
ush> write "/tmp/with space.txt" "a line\n"
ush> cat "/tmp/with space.txt"
a line
```

Type `man <command>` for one command, `help` for the list, and `tutorial 1`
through `tutorial 5` for the long explanation.

Watching processes

`top` is a program, not a kernel feature. It reads the same process list that
`ps` uses, adds uptime and free memory from `/proc`, and refreshes while it
runs.

```text
ush> top
Bunix top  up 12s  tasks 3  frames free 65280 of 65536
  PID COMMAND
...
q quit  r refresh  k kill pid
```

Press `q` to get the prompt back. `top -n 1` prints one snapshot and leaves,
which is handy when you only want to look once. Bunix does not keep
per-process CPU or memory counters yet, so `top` does not guess them.

Compiling C inside Bunix

`/bin/cc` is an ordinary program. Write a source file with the shell, compile
it, and run the result:

```text
ush> write /tmp/hello.c "#include <stdio.h>\nint main(void){printf(\"hello from Bunix\\n\");return 0;}\n"
wrote 74 bytes
ush> cc -o /tmp/hello /tmp/hello.c
ush> /tmp/hello
hello from Bunix
```

The compiler, its C runtime and some Bunix C programs are stored in the image:

```text
ush> ls /usr/src
demo.c  helpers.c  tcc  libc  bunix
ush> wc -c /usr/src/tcc/tcc.c
12949 /usr/src/tcc/tcc.c
ush> tcc -c -nostdlib -I/usr/include -o /tmp/tcc.o /usr/src/tcc/tcc.c
```

`/usr/include` holds the headers. These sources are read-only; write your own
work to `/tmp` or `/mnt`. A program can be registered with `reg`, which keeps
its entry and executable on disk:

```text
ush> cc -o /mnt/hello /tmp/hello.c
ush> reg add hello /mnt/hello /tmp/hello.c
registered hello
ush> reg run hello
hello from Bunix
```

`reg path hello` prints the executable path, and `reg rm hello` removes the
entry. `reg` itself is just another program in `/bin`.

`mei` is a small editor that draws on the console. Open a file with
`mei /tmp/notes.txt`. Arrow keys move, Ctrl-S saves, Ctrl-X saves and leaves,
and Ctrl-Q leaves without saving after one warning. Escape clears the message.
A file too large for the editor opens read-only instead of being cut short, and
a save is checked before it replaces the original.

Desktop colors

The desktop keeps its colors in a plain text file at `/usr/etc/theme`. Change
one color with `theme set`, read one back with `theme get`, or put everything
back with `theme default`:

```text
ush> theme set desktop 0x102030
ush> theme get desktop
0x102030
ush> theme default
```

You can also edit `/usr/etc/theme` yourself and run `theme reload`. Lines the
window manager does not understand are ignored. A file that is empty or goes
missing leaves the colors as they are, and `theme default` puts them back. The
kernel console keeps its own colors either way.

Sound

Sound is file-based too. There is no special sound syscall and nothing extra to
link: if your program can write a file, it can make a noise.

```text
ush> cat /proc/audio
sb16 base 544 irq 5 dma 1 5 blocks 0 irqs 0 queued 0 volume 100
ush> tone
tone: played 440 Hz for a second
ush> vol
volume 100
ush> vol 40
volume 40
```

`play` turns a WAV file into sound:

```text
ush> play /mnt/song.wav
ush>
```

It reads 8-bit or 16-bit PCM, mono or stereo, and converts 8-bit samples to
16-bit on the way. The file is read and played in chunks, so a whole song
works without being held in one buffer. A file that is not WAV, or has a
sample size other than 8 or 16 bits, is refused.

Write PCM samples to `/dev/audio`. Read `/dev/audioctl` to see the format and
write to it to change the rate, channels, bits or volume. `vol 0` mutes the
whole machine; `vol 100` is full volume. The volume belongs to the machine, so
it stays put when another program starts playing.

The driver supports a Sound Blaster 16 using ISA DMA and interrupts. If there
is no card, the sound files simply answer with nothing and the rest of the
system keeps working.

`make run` adds QEMU's sound card. `make run-wav` records the output to
`/tmp/bunix.wav` instead of playing it.

DOOM

![DOOM on Bunix](doc/readme-doom.png)

DOOM is a normal user program. It opens a window through `/dev/win`, reads keys
from `/dev/kbd`, draws on `/dev/fb` and writes sound effects to `/dev/audio`.
There is no game-specific path in the kernel.

Install it once, then start it from the shell:

```text
ush> bnuy update
ush> bnuy install doom
ush> doom
```

DOOM is a package, not part of the kernel image. The package holds the engine,
its licences and the unmodified DOOM 1.9 shareware WAD, which id Software let
people pass on freely. To play another WAD, name it with `doom -iwad <file>`.

Controls are keyboard only:

| Key | Action |
|---|---|
| Arrows | move and turn |
| Shift | run |
| Ctrl | fire |
| Alt + arrows | strafe |
| `,` and `.` | strafe left and right |
| Space | use, open doors, press switches |
| Tab | map |
| `1`–`7` | weapons |
| Esc | menu |
| F1–F9 | DOOM's own help and status screens |

Sound effects work, and so does music. The WAD's music is MIDI for an OPL3
chip, so on a Sound Blaster 16 Bunix programs the chip through `/dev/opl`.
On a machine without OPL hardware, start DOOM as `doom -softopl` to render the
music in software and play it as PCM through `/dev/audio`. When you quit from
DOOM's menu, the process really ends and you get `ush>` back.

Filesystem and recovery

Bunix keeps two copies of its filesystem superblock, each with a generation
and checksum. Directory blocks have their own checksums, and a write records
its directory change in a small log before changing data. If a write is
interrupted, the next mount either accepts the new entry or puts the old one
back.

`fsck` checks that structure directly from the raw disk:

```text
ush> fsck
Bunix filesystem check.
disk: 262144 sectors, filesystem at 145408
superblock: two good copies
generation 6, next free block 76
checked 1 directories, 2 files, 75 blocks.
no problems found.
```

`fsck --fix` can rebuild a damaged superblock and reclaim old blocks. It does
not guess at file contents or rewrite files.

A disk can also be attached to QEMU for ordinary file storage; it appears at
`/mnt`. Since it is a file on the host, copying `disk.img` copies everything on
the disk.

Serial-only boot

For a machine with no screen, add `console=serial` to the boot command line:

```sh
/usr/bin/qemu-system-x86_64 -m 256 -cpu max -kernel bunix.bin \
  -append console=serial -display none -serial stdio
```

The log and then `ush>` come out on COM1 at 115200 baud, 8N1. The window
manager, framebuffer and PS/2 devices are not started. The same path is chosen
automatically when a disk boot finds no video device.

Networking

An Intel 82540EM e1000 network card drives Ethernet, ARP, IPv4, ICMP echo,
UDP and TCP in the kernel. `make run` attaches one through QEMU user
networking, so the guest starts at 10.0.2.15/24 with gateway 10.0.2.2 and DNS
at 10.0.2.3. Run `dhcp` to take the address from QEMU's DHCP server instead,
`ifconfig` to show or set `addr mask gw dns`, and `route` to show the single
default route.

Configuration and status are files: `/dev/netcfg` holds the four addresses as
text and can be read or written, and `/dev/netinfo` reports the address, MAC,
link state, default route, ARP cache and sockets. Socket syscalls cover TCP
streams, UDP datagrams and raw ICMP, and readiness is queried with `poll`
(`POLLNET`). The card is polled rather than interrupt-driven: packet input and
ARP/TCP timers advance when a program yields, sleeps or checks a socket, so the
shell and tools keep the stack moving while they wait.

The tools are `ping`, `nslookup`, `nc` (TCP or UDP, connect or listen),
`netstat`, `httpget` and `www`, a small text browser: it prints a page
without tags, lists its links, and follows the number you type, or `q` to
leave. C programs get the usual socket calls, with one honest difference:
addresses are in host byte order, so `htons` and friends are no-ops here.
`dhcp -d` stays in the background and renews the lease.

`httpget`, `www`, `abaco` and `bnuy` speak HTTP/1.1 and HTTPS. TLS is BearSSL:
TLS 1.2 only, with the chain, the host name and the dates checked against the
Mozilla roots in `/usr/lib/cacert.pem` and any PEM certificates you add in
`/mnt/etc/ca.pem`. Revocation is not checked and the RTC is read as UTC, so a
wrong clock makes certificates fail. HTTPS needs a processor with RDRAND or
RDSEED; in QEMU that means `-cpu max`, which `make run` sets.

The limits are deliberate: one IPv4 address and default route, no IPv6, no
loopback or local delivery, no IPv4 fragmentation or reassembly, a 16-entry ARP
cache, 32 sockets, 32 KiB TCP send and receive buffers, a 16-entry listen
backlog and a 30-second TIME_WAIT. UDP sends up to 1400 bytes and queues eight
datagrams per socket; DNS handles A records.

```sh
dhcp
ping -c 3 example.com
www http://example.com/
```

Browsing

`abaco` is a graphical browser for the desktop. Start `wm`, then:

```text
ush> abaco example.com
```

Without an address it opens a page to search with
[Wiby](https://wiby.me/), as does `New`. Press Esc and then `l` there to type an
address instead.

The top line holds commands to click, the second the address, and the bottom
line shows messages and link targets. It draws text, headings, lists, simple
tables, links and pictures; there are no styles, forms or scripts, and letters
outside ASCII are shown as the nearest ASCII ones. The left button follows a
link, any other button opens it in a new page, up to four.

Pictures are PNG, JPEG, BMP and the first frame of a GIF. Each one gets its own
lines, shrunk to the width of the window. They load after the text, one at a
time. A picture that is missing, over 1 MB, too large to decode in 12 MB or in
another format leaves its alternative text. An HTTPS page only loads HTTPS
pictures. The decoder is `stb_image` in `tools/stb`.

| Key | Action |
|---|---|
| Tab or n, p | next and previous link |
| Enter, o | open the link here, or in a new page |
| b, f, r | back, forward, reload |
| l | type an address |
| s | search with [Wiby](https://wiby.me/) |
| arrows, Space, Page Up/Down, Home, End | scroll |
| w, t, x | new, next and close page |
| Esc | stop loading or typing |
| q | quit |

Under `bao` the keyboard works but the mouse stays with the window manager.

Packages

`bnuy` installs programs from a package repository over HTTPS:

```text
ush> bnuy update
ush> bnuy search game
ush> bnuy install doom
ush> bnuy upgrade
ush> bnuy remove doom
```

Installing needs a disk with a Bunix filesystem. Files land in
`/mnt/apps/<name>` only after their size and SHA-256 match the manifest and the
program is a valid x86-64 ELF file. An installed program runs by its name;
built-in commands and `/bin` come first. Dependencies are shown, not installed.

| Package | What it is |
|---|---|
| `doom` | DOOM with the shareware episode |
| `quake` | Quake with the free [LibreQuake](https://github.com/lavenderdotpet/LibreQuake) levels, 45 MB |
| `lua` | [Lua](https://www.lua.org/) 5.4.8: `lua file.lua`, or `lua` for a prompt |
| `js` | JavaScript by [Duktape](https://duktape.org/): `js file.js`, or `js` for a prompt |
| `bzip2` | `bzip2 file` packs it, `bzip2 -d file.bz2` unpacks it |
| `sqlite` | [SQLite](https://www.sqlite.org/) 3.55: `sqlite file.db`, with SQL after it or at its prompt |
| `zork` | Zork I, the text adventure; `zork <file>` plays another Z-machine story |
| `zork2`, `zork3` | the rest of the Zork trilogy |
| `gameboy` | Game Boy emulator with *Tobu Tobu Girl*; `gameboy <file.gb>` plays another game |
| `nes` | NES emulator with [*falling*](https://github.com/xram64/falling-nes); `nes <file.nes>` plays another game |
| `figlet` | big letters: `figlet hello`, `figlet -f slant hello` |
| `sl` | a steam locomotive for when you mistype `ls` |
| `mines` | find the mines; right-click marks one |
| `sudoku` | click a square, type a number |
| `fifteen` | slide the tiles into order |
| `net` | click to turn the pieces until everything is connected |
| `samegame` | clear groups of the same colour |
| `flood` | flood the grid with one colour |
| `lightup` | place bulbs to light every square |
| `untangle` | drag the points until no lines cross |
| `bridges` | join the islands with bridges |
| `loopy` | draw one loop around the numbers |
| `pattern` | paint the hidden picture |
| `towers` | place towers so the views match |
| `tents` | put a tent next to every tree |
| `dominosa` | find the dominoes in the grid |
| `flip` | turn all the lights on |
| `slant` | draw slanting lines without a loop |
| `keen` | a number square with sums |
| `galaxies` | split the grid into symmetric shapes |
| `map` | colour the map with four colours |
| `pegs` | jump pegs until one is left |
| `guess` | find the hidden colour code |
| `inertia` | slide to the gems, miss the mines |
| `cube` | roll the cube over the blue squares |

In Quake the arrows or `w` `a` `s` `d` move, Ctrl or the left mouse button
shoots, Space jumps, F6 saves, F9 loads and Esc opens the menu. Under `wm` the
mouse looks around; Esc gives the pointer back. `quake +map lq_e0m3` starts at a
level. `quake -listen 4 +map lq_e0m6` hosts a game on UDP port 26000 and
`quake +connect <address>` or `<address>:<port>` joins one. The engine is from 1996 and was not built
for hostile servers, so join only ones you trust.

On the Game Boy and the NES the arrows move, `x` is A, `z` is B, Enter is Start, Backspace
is Select and Esc quits. `gameboy` plays original Game Boy games and
keeps saves next to the game as `.sav`. Zork runs on
[Frotz](https://davidgriffith.gitlab.io/frotz/); the emulators are
[Peanut-GB](https://github.com/deltabeard/Peanut-GB) and
[agnes](https://github.com/kgabis/agnes).

The puzzles are from [Simon Tatham's collection](https://www.chiark.greenend.org.uk/~sgtatham/puzzles/)
and need the desktop. `n` starts a new game, `u` undoes, `r` redoes and `q`
quits; the arrows and Enter work instead of the mouse. A game size can follow
the name, as in `mines 16x16n40`.

The default repository is
`https://raw.githubusercontent.com/odxnoj-sh/bunix-pkgs/main/`. `bnuy repo set
<url>` changes it. `make packages` builds it in `build/repo`.

Tests

```sh
make test
make test-quick
python3 tests/run.py --case disk --case fsck
```

`make test` boots the kernel you just built and runs the full regression suite
from the shell prompt. It checks startup text, the help screen, C compilation,
128 MB disk install and disk boot, GPT install, serial-only boot, filesystem
damage and repair, embedded sources, the program registry, session events,
file edge cases, the process viewer, desktop themes, sound, mouse, networking,
HTTPS, packages, the browser, DOOM and shell behavior after it. It also records a small latency baseline for
boot, shell builtins and program starts.

Each case creates its own disks and sockets under `tests/work`. It does not
touch disks outside that directory and never uses the internet. The GPT case
needs `parted` and the HTTPS cases need `openssl`; they are skipped if those are
not installed. `make test-list` names every case.

If something breaks

A bad address in a user program kills that program; the desktop keeps running.
If the kernel itself faults, it stops safely and prints a white panic screen
with the reason and a register dump. The same text goes to the serial line.
Reboot to recover (`reboot`, or Ctrl+Alt+Del).

Two commands can demonstrate this, but they stop the machine, so only run them
when you are ready to reboot:

```text
ush> panic
ush> fault
```

See [HARDWARE.md](HARDWARE.md) for supported real hardware and current limits.

Build from source

You need `hare`, `qbe`, `as` and `ld` on your PATH.

```sh
make
```

That produces `bunix.bin`. `make packages` builds the package repository, and
`make package-doom` only DOOM. `make clean` removes everything in `build`.

License

Bunix is GPL-3.0.

If a sentence in this README or a code comment is wrong or unclear, please open
an issue.
