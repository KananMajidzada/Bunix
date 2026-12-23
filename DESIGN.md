# Design

## The shape of the system

Bunix is native first. The kernel offers its own system calls and an in-kernel
file tree, and exposes devices and system state as files under `/dev` and
`/proc`. It is not a Unix clone and does not try to be. C and Hare programs
use runtimes that translate familiar calls onto the native interface.

The layering, from bottom to top:

	userland/    shell, tools, window manager, C runtime and libc sources
	user/        generated tables of program images and embedded files
	kernel       boot, memory, scheduler, syscalls, drivers, fs, net

A device, a network stack, a window system, and a process's own address space
are all reached through the kernel file tree and the namespace each process
builds for itself out of the shared root, binds and grafts. The kernel's job
is to make that model fast and safe, not to guess what a POSIX program wants.

## Files

The kernel keeps a tree of nodes with names and contents. A node can be an
ordinary memory buffer, a disk-backed file or directory, a generated virtual
file, or a control file whose reads and writes call into a driver. Directories
are nodes with fixed child arrays. The initial tree contains `/dev`, `/proc`,
`/tmp`, `/usr`, `/bin` and `/dock`, plus the greeting `/hello`; a disk
filesystem mounts at `/mnt`.

Open handles live in each process namespace and name a node by index. Paths
are walked from the namespace root or working directory one name at a time,
and `.` and `..` are folded away during the walk.

## Why a single kernel

Bunix is a single kernel image, not a microkernel. Drivers, the filesystem and
the network stack live in the kernel where direct access to memory, DMA and
interrupts is simple. Policy such as the shell, tools and window manager stays
in userspace. A microkernel here would trade a small amount of isolation for a
large amount of IPC before any of it earned its keep.

## Boot

The kernel is a Multiboot 1 image. The boot loader enters us in 32-bit
protected mode; `rt/start.s` raises the CPU into long mode with an identity map
of the first gigabyte, then calls into Hare. The runtime runs the `@init`
functions and calls `main`, which receives the physical address of the
Multiboot information structure. One `@init` probes the primary IDE controller
through the `block` module and learns its size, when a drive is present.

There is no higher-half mapping yet. The kernel runs where it is loaded, at
`0x04000000` (64 MiB), and moves once there is a reason to.

Bunix can also start itself, from a disk it was installed onto. That path has
two stages, because one sector is not enough.

The boot sector lives in the first sector of the drive and is 512 bytes. It
has to fit in one sector and below 0x7E00 in memory, which leaves it no room
to be clever. It does two things: it asks the BIOS for the memory map, and it
reads the second stage into 0x8000. It cannot read the kernel itself: the
kernel is over a megabyte, and the BIOS read service only reaches the first
megabyte of memory.

The second stage is 8 KiB at 0x8000. It has its own driver for the ATA
controller, polling the data port a sector at a time, because the BIOS read
service cannot reach the kernel either. It loads the kernel to `0x04000000`,
puts the machine into 32-bit protected mode, builds the multiboot information
structure, and jumps to the kernel. It has to switch to protected mode
first: jumping into a 64-bit kernel while the CPU is still in real mode
resets the machine, which looks exactly like a boot that does not work.

The memory map is the trick that keeps the two paths the same. The boot
sector asks the BIOS for the E820 map and writes it out in the multiboot
form, so the kernel reads the same structure whichever way it was started.
When the bootloader says nothing about the memory, the kernel takes the whole
of it above the kernel to be there to be used.

The disk layout is:

	sector 0        the boot sector, with a partition table
	sector 1        the second stage
	sector 2048     the kernel
	sector 6144     the filesystem

The boot sector keeps a record of where the kernel and the filesystem are, so
the kernel can find the filesystem on a disk it did not write itself.

## Installing

Everything the installer needs is a file: `/dev/bootsec` holds the boot
sector, `/dev/stage2` holds the second stage, and `/dev/kernel` holds the
kernel. The kernel folds the first two into itself as byte tables, so a
machine can be given the means to install itself.

The installer is text, and it asks before it writes. It says how big the disk
is, how big the kernel is, and where the two will go, and waits for a yes.
Answering no leaves the disk as it was. There is no second stage of the
install, and no separate program to copy onto a floppy: the installer is a
program like any other, and it is run from the shell.

The kernel is over a megabyte, so it cannot be held in memory and written in
one go. The `readat` and `writeat` calls move a file a piece at a time, from
an offset, and the installer uses them to copy the kernel onto the disk
without ever holding all of it.

## Storage

An ATA PIO driver in `block/` talks to the primary IDE controller on the
conventional ports, one sector at a time, polling for busy and data-ready
instead of using interrupts. The whole drive is reachable raw as `/dev/disk`:
any byte offset is translated into whole sectors, with read-modify-write for
partial ones.

A second, higher layer keeps the file tree on the drive. The tree that lives
under `/mnt` is disk-backed in `BUNX4`: a superblock block holds two checked
copies of the generation, root block and next free block plus a directory log;
directory blocks hold up to ten 48-byte entries of type, name, data block,
length, time and mode, and chain up to sixteen blocks; file contents live in
contiguous data blocks. Every create, write, and remove writes straight through
to the sectors, so the same file is there on the next boot. Dirs and files
created anywhere else in the initial tree are still memory-only. The raw
`/dev/disk` node is unfenced, so writing it can scribble on the format.

QEMU backs the drive with a raw file, so a sector written today stays in the
file and is still there on the next boot.

## Graphics

The boot header asks for a linear 1024x768x32 framebuffer. When the loader
supplies one, `fb` maps it — it lives above 1 GiB — into every address space
through a single shared page-directory table, and only falls back to setting a
VBE mode itself when there is no loader framebuffer.

Drawing never touches the device directly. `fb` keeps a shadow copy of the
screen in ordinary RAM and every primitive writes there; `present` copies the
whole shadow to the framebuffer in one pass. A frame is therefore always a
complete, consistent picture, and moving or resizing a window cannot leave a
trail behind, because nothing is ever drawn over stale device pixels.

The mouse is a PS/2 device on the keyboard controller's aux port. The console's
wait loops poll it, decode three-byte packets, and hand the deltas and button
mask to the window manager; the keyboard status byte's aux bit keeps mouse
bytes out of the key stream. More than one thread can be waiting for input at
once, so packet assembly runs with interrupts held, and a guard serialises the
redraw that follows. The yield path polls as well, so the pointer keeps moving
while a spawned program runs.

`/wm` is a small rio-style window manager over the frame buffer: a stack of
overlapping terminals, each with a border and a scrollbar on the left. The
right button on the empty desktop raises a menu holding `New`, `Resize`,
`Move`, `Delete`, `Hide`, and `Exit`; a choice becomes the pointer until it has
been used once. The left button on a border resizes and the right button moves.
Deleting a window writes its session to `/dev/sessionkill`, which kills the
shell and everything started from it. Console output goes to whatever window
has focus.
Opening a window makes a fresh shell for it, so a new terminal is ready to type
in.

The window manager is a user program. It reads the screen's size from
`/proc/fb`, pixels from `/dev/gfxframe`, pointer edges from `/dev/mouse`, and
tagged console bytes from `/dev/sessionout`; it answers drawing-surface
requests through `/dev/gfxreq` and `/dev/gfxreply`, and publishes focus, dims,
and shell bindings through `/dev/sessionfocus`, `/dev/gfxdims`, and
`/dev/sessionbind`. The kernel's `session` and `gfx` modules are only generic
channels: an opaque number for input/output routing, one holding area for the
newest frame, and `/dev/sessionexit` to say when a drawing thread has gone.
They know nothing about windows or desktops, so another window manager can use
the same files. There is no `wm/` code in the kernel. A manager takes its
surfaces back when their owner exits, which is why closing a game returns the
screen to the shell instead of leaving the last frame on it.

A drawing program can share frames with the manager instead of sending pixels
through a file. The manager makes a surface the size of the screen with system
call 28, maps it with 29, and gives the program its id in the fourth word of
`/dev/gfxreply` and the third number of `/dev/win`. `bunix_win_map()` in the
program runtime asks for the window, maps that id, and hands the program a
pixel pointer and a surface id, with `/dev/fb` left as the fallback. `/dev/win`
answers for the window of the program that reads it, so several programs can
draw at once. The manager passes the pointer on through `/dev/winmouse`: it
writes the session and one word of x, y and buttons, and the program that owns
the window reads the word back. A program that writes `1` to `/dev/wingrab`
takes the mouse until it writes `0` or exits: while its window has the focus the
pointer is hidden and stays put, and the word holds signed movement, with bit 40
set. The program
writes pixels straight into them, and rings `/dev/flip` with
the id when a frame is ready. Every surface has its own pending frame, and the
write returns once the manager has taken it, so a program cannot draw into a
frame that is being read. The manager reads the id and the size the program
last saw, copies the frame, and repaints only the damaged rectangles; a picture
drawn for an old size is never shown with the wrong row length. A window slot
keeps its surface for the next program, and all surfaces go back when the
manager exits. Shared mappings are marked so a process leaving does not free
frames the manager still reads. The size is taken from the screen once, so
resizing a window does not remap the surface or change its id. Programs that do not map a surface
keep using `/dev/fb`, so a serial-only boot and another manager still work.

Which manager starts is a choice, not a kernel setting: `make BOOT_WM=/mywm`
builds with that program as the default, and a boot loader's `wm=/other`
command line wins at run time. It still has to be in the built program image,
like any other program.

## Audio

Sound is a file like everything else. `/dev/audio` takes PCM samples and plays
them; `/dev/audioctl` says and sets the format as `rate channels bits volume`,
takes `volume N` to set the machine's volume from 0 to 100, and takes `stop`;
`/proc/audio` says what card was found. The `vol` shell command is just a
reader and writer of that control file. A program that already
knows how to write a file can make a sound, with no sound system call and no
knowledge of the hardware. The helpers in `userland/rt/dev.h` wrap the three
files for C programs, so a port gets sound by calling them just as it gets
pixels from `/dev/fb` and keys from `/dev/kbd`.

The driver is a Sound Blaster 16. It is found by resetting the DSP and asking
for its version, then reading the interrupt line and DMA channels out of the
mixer, so a card on a nonstandard line still works. Sixteen-bit signed and
eight-bit unsigned samples, mono or stereo, are all accepted; the rate can be
anything from 5 kHz to 45 kHz. Samples go into a ring buffer in low memory,
where the ISA DMA controller can reach them, and are handed to the card a block
at a time. The block-done interrupt starts the next block, so the card keeps
playing between the program's writes. A write waits only when the ring is
full, which also paces a program that is producing sound in real time. If the
card is not there, the files answer with nothing and the machine is simply
quiet; no program has to know the difference.

The card belongs to one program at a time. When that program leaves, whatever
it had queued is stopped, so a game does not leave a tune playing in an empty
desktop. The layer above the driver knows nothing about SB16 registers, which
leaves room for an AC'97 driver later without changing any program.

Doom is the first user of the interface. Its WAD holds eight-bit mono DMX
samples; the game's own Bunix sound module converts them to sixteen-bit stereo
at the card's rate, mixes up to sixteen effects with Doom's volume and
separation, and writes the result to `/dev/audio`. The game generates sound
against the same clock it runs on, so an effect is heard when it happens and
not after the next frame. Music comes from a MUS/MIDI sequencer written against
the GENMIDI patches in the WAD. It programs the SB16's OPL3 through `/dev/opl`
when the chip is there, and otherwise renders the same notes as PCM through
`/dev/audio` with `doom -softopl`. Both paths are ordinary file writes, so the
game knows nothing about port I/O or the card.

## Processes and memory

Kernel threads are scheduled round-robin by the timer. Each thread carries a
stack and a saved register frame; the timer interrupt swaps frames to switch.

Waiting programs poll and yield. A thread that yields twice with nothing but
empty polls in between rests until an interrupt arrives or another thread makes
a call that does something. When every thread is resting or asleep the boot
thread halts the processor until the next interrupt.

User processes run in ring 3. The GDT carries ring-3 code and data segments plus
a TSS that holds the kernel stack used when a trap enters the kernel. System
calls arrive on `int 0x80`, with the number in `rax` and arguments in `rdi`,
`rsi`, `rdx`, and `rcx`.

Every process has its own page tables. The first gigabyte of physical memory
is identity mapped supervisor-only except for the user window slots, so traps,
system calls and DMA buffers stay reachable after the switch. The user window
is sixteen 2 MiB slots from 4 MiB to 36 MiB; each process maps its image
starting at `0x400000`, its heap, an argument page and a 16-page stack into
those slots through dedicated page tables. The scheduler loads the right page
tables on each switch. User memory is handed out by mapping fresh frames into that
window. A process that touches supervisor memory or an unmapped address is
killed, and the rest of the system keeps running. When a process exits or is
killed, its page tables, every frame mapped into its window, its kernel stack,
and its private file nodes go back to their allocators.

## Namespaces

Each process also carries a file namespace: its own handle table and its own
flavor of the root directory. `init` and the kernel live on the shared root,
which holds `/dev`, `/proc`, and the files anyone creates there. A freshly
spawned process instead gets a private root with `/dev` and `/proc` bound in
and its own `/tmp`, so its files are private to it. The kernel file tree keeps
one handle table per namespace and starts every attach at that namespace's
root.

A namespace also holds the directory its process is in. A path that starts
with a slash is looked for from the root of the namespace; a path that does
not is looked for from there, and `.` and `..` are folded away on the way.
The directory is a node in the tree rather than a name, so two processes can
be in different places at once, and a process that shares a namespace with
the one that started it starts where that one is. The `chdir` and `pwd` calls
are how a process says where it is.

A namespace can also weave another tree into itself. `weave src dst` puts an
alias at `dst` that walks through `src`, and `unweave dst` takes only that
alias back out. Both commands write words to `/dev/weave`; the kernel keeps
the grafts per namespace and drops them when the process leaves. The tree
behind a graft belongs to whoever made it, so neither weaving nor leaving
changes the original.

Services are found through the dock. `post name path` writes to
`/dev/dockctl` and puts an alias under `/dock`; `withdraw name` removes it.
The dock is bound into every namespace, so one program can publish a tree and
another can weave `/dock/name` wherever it wants it. A posted name belongs to
the process that published it and goes away when that process leaves. The
kernel holds names, never copies of the service's files.

## The port environment

The kernel speaks its own calls; a POSIX layer shoved into it would be the
wrong thing to put there. The shims live in userspace instead. The C runtime
and libc in `userland/rt` wrap the native calls with `open`, `read`, `write`,
`close`, `socket` and the rest of the familiar C interface; the Hare shim in
`userland/posix` offers the same file shape to Hare programs.

The native calls move whole files: `readfile` fills a buffer and `writefile`
drains one. Opening for read slurps the file into a buffer and hands out
slices of it; opening for write collects bytes and flushes them on close.
Descriptors 0, 1, and 2 are the console, and a read from 0 waits on the
keyboard. Socket descriptors live in the C networking layer and are routed
back to the socket syscalls.

Each program has an image of its own. `userland/prog/<name>` is built and
linked at BASE (`0x400000`), and the images are folded into the kernel as raw
bytes beside a table naming each one; `/bin` exposes the same names. When a
process asks for a program, the loader picks an image by the first word of the
command line — a path is stripped to its last element — and starts it in the
caller's namespace, so it opens the same files the caller would. A path naming
an executable ELF file on disk is read and mapped directly. If no image
matches, the shell image runs instead, so built-ins keep working.

`/bin/cc` is the C compiler driver. It runs the bundled Tiny C Compiler against
the Bunix headers, crt and libc archive to produce an ELF executable that the
loader can run from disk.

## The shell

The shell is the userland program the kernel starts first, and it is the way
into everything else. It keeps a working directory, a history of the commands
that have been run, and a set of aliases. The arrow keys walk the history and
move along the line, and the escape sequences the kernel's keyboard driver
already sends are what the shell reads them from.

The commands of the shell itself work on paths, so they follow the working
directory: `cat`, `write`, `mkdir`, `rm` and `hd` take a path, and `cd` moves
between them. The rest are about the machine: `pwd`, `env`, `export`, `unset`,
`alias`, `unalias`, `history`, `which`, `man`, `uptime`, `free`, `sleep`,
`clear`, `true` and `false`. `weave`, `unweave`, `post` and `withdraw` work
on grafts and posted services.

`tutorial` is a walk through the system for someone who has just landed in it.
It goes a page at a time, and a page is meant to fit on the screen: where you
are, files and directories, finding things, the files that are not files, and
programs and the machine. Every example in it is a command that was run before
it was written down. `man` is the other end of it: one line about one command.

A program with an image of its own is found through `/bin` and run by name.
The loader takes the first word of the line to pick the image, so the program
is handed the rest of the line and nothing else: `sort /tmp/x` arrives at
`sort` as `/tmp/x`.

A word with a `*` in it is looked for before the line is handed over, and
the names that match take its place. Only a command that takes paths is
looked at this way, since the text of a write is not a path and a `*` in it
is just a `*`. A word that matches nothing is left as it was, so the program
can say that it cannot find it.

The output of a command can be sent to a file, with `>` to start the file
over and with `>>` to add to what is in it. The redirection is done by the
kernel rather than by the shell, because the shell is not the only thing
whose output can be redirected: a program with an image of its own writes
through the same call. The kernel keeps the file and the place in it per
thread, and a program started while the output is going to a file inherits
it, so `ls /usr > /tmp/list` puts the listing of the directory in the file,
and not just the echo of it.

A word can be in quotes, and the quotes come off before the program sees the
word, so a name with a space in it stays one word:
`cat "/tmp/with space.txt"`. When a line is built again after a `*` has been
looked for, a word with a space in it is put back in quotes, so it is still
one word when the program splits it.

A pipe is a file. `a | b` runs `a` with its output going to `/dev/pipe0`, and
then runs `b` with that file as its last argument, so

	ush> cat /usr/include/stdio.h | wc -l

counts the lines `cat` wrote. Each pipe in a longer line has a file of its
own, and the file is taken away when the last command is done. The two
commands do not run at once — the one on the left has finished before the one
on the right starts — so this is not a pipe of two ends and something in the
middle, but it is a real file, and the commands that take a path work through
it. A command that does not take a path cannot stand on the right of a pipe.

## Conventions

The tree follows the upstream Hare style guide, with a few local habits kept
consistent everywhere:

- Tabs for indentation, one statement per line, 80 columns.
- `snake_case` for functions and variables, `UPPER_CASE` for constants.
- Comments explain why, not what; there are few of them.
- One idea per module. The kernel talks to hardware through `arch`, learns
  where it is from `boot`, and speaks to the operator through `console`.

## Status

Done: the boot path, serial and VGA consoles, the Multiboot memory map, a
physical frame allocator, timer interrupts with an IDT, a runtime heap, kernel
threads, a first userspace process, per-process address spaces, several
processes running at once, a user-mode init with an interactive shell, an
in-memory file tree with create, read, write, and remove, a per-process
namespace that binds in the shared /dev and
/proc while giving every process private space of its own, full reclamation of
a process's memory, page tables, and files when it leaves, and an ATA PIO
driver that turns an IDE drive into a persistent raw `/dev/disk`, and a
disk filesystem mounted at `/mnt` that keeps the file tree across reboots.

Done also: a graphical console. A framebuffer, a PS/2 mouse, and a rio-style
window manager with overlapping terminals, a pop-up menu, border resize, title
drag, and hide and delete, all drawn through a RAM shadow buffer that is copied
to the device whole.

Done also: a working directory for every process, so a path that does not
start with a slash is looked for from where the process is, and `cd` and
`pwd` say so. The shell has a history the arrow keys walk, aliases, and an
environment of its own.

Done also: a boot from a real disk. A boot sector and a second stage that
put the kernel on a drive and start it, and an installer that does the
writing and asks before it writes. The kernel, the second stage and the boot
sector are files in the kernel, so the machine can install itself.

Done also: the output of a command can be sent to a file, with `>` and
`>>`, for the commands the shell has built in and for the programs that have
an image of their own.

Done also: a word can be in quotes, so a name with a space in it is one word,
and the quotes come off before the program sees it.

Done also: a pipe, as a file. The command on the left writes to `/dev/pipeN`
and the command on the right is given that file, so the filters that take a
path work through a pipe even though the two commands run one after the
other, and not at the same time.

Done also: the small flags that make the filters worth having. `sort` takes
`-n` for numbers, `-r` for the order turned around and `-u` for a line that
repeats the one before it, `grep` takes `-i`, `-v`, `-n` and `-c`, `comm`
prints the three columns and keeps `-1`, `-2` and `-3` from showing one,
`head` and `tail` take the count as `-n 5` or as `-5`, `cp` copies a tree
with `-r` and takes more than one file. `tr` holds ranges, as in `a-z`, and
`split` takes the name the pieces are given.

Done also: a panic screen. An unhandled kernel fault stops the machine and
draws a plain white screen with black text: a title, the reason, and the
register dump. The same lines go out on the serial line. The shell's `panic`
and `fault` commands reach the same screen by causing a real fault, with
titles `Kernel Panic` and `Fault`. A fault in a user program is still just
that program's problem, and is handled by killing it.

Done also: sound as a file. A Sound Blaster 16 is found and driven through
`/dev/audio` and `/dev/audioctl`, with a ring buffer and interrupt-driven DMA
in the kernel, and `tone` plays through it. The `vol` command sets a system
volume applied for every program. Doom uses the same files for its effects, but
it needs nothing of the card that any other program does not have. Quitting a
drawing program calls `exit`, which reaps the process, frees its window and
stops its sound; deleting its drawing window from the desktop does the same.
Either way the shell prompt comes back and no program is left running unseen.

Done also: namespaces can weave in trees of their own, and services can post
names in the dock for others to weave. The shell commands do the same work any
program can do through `/dev/weave` and `/dev/dockctl`, and both kinds of name
are released with the process that made them. Any drawing program can take a
shared surface: `bunix_win_map()` asks for a window, maps the frames and hands
back the surface id; the program writes pixels into them and rings `/dev/flip`,
and the manager composes the finished picture without copying it across a
system call. Doom and `fbtest` both use that one path.

Sessions carry a short tag and a generation as well. A program can ring a
session bell to change the tag and wake waiters; another can park in a wait
until the generation moves on or a deadline passes. The kernel does no window
policy here, and the shell has no special command for it.

Done also: the port environment. The C runtime and libc in `userland/rt` and
the Hare shim in `userland/posix` give programs `open`, `read`, `write`,
`close`, and `lseek` over the native whole-file calls. Programs are separate
images embedded in the kernel or loaded from disk ELF files, and `/bin/cc`
compiles C against the Bunix headers, crt and libc.

Done also: networking. An e1000 driver and ARP, IPv4, ICMP, UDP and TCP live
in the kernel, with socket syscalls, `/dev/netcfg` and `/dev/netinfo`, and
userland tools for DHCP, configuration, ping, DNS, TCP/UDP, HTTP and status.
TLS is BearSSL in `tools/bearssl`, linked into the programs that need it through
`userland/tls`; `userland/http` is the one HTTP client they share.
The stack is poll-driven and deliberately minimal; the supported hardware and
current limits are in [README.md](README.md) and [HARDWARE.md](HARDWARE.md).

Done also: packages. A repository is plain files: `index` has a line `name
version about` per package, and `packages/<name>/<version>/manifest` has the
keys `name`, `version`, `arch`, `abi`, `exec`, `about`, `needs` and one `file
<name> <bytes> <sha256>` per file. `bnuy` downloads each file next to its final
place, checks it, and renames it with system call 60 once all are good.
Installed programs are lines in the registry `reg` already used, and the loader
looks in `/mnt/apps/<name>/<name>` only when nothing else has the name.

## Roadmap

1. Console, memory map, and a physical page allocator. [done]
2. Interrupts, a timer, and a scheduler. [done]
3. Kernel threads and a first userspace process. [done]
4. An in-kernel file tree and a per-process namespace. [done]
5. `/dev`, `/proc`, and an init process. [done]
6. The port environment: a POSIX library, a shell, and a C compiler driver.
   [done; `userland/rt` libc and `/bin/cc`]
7. A filesystem with persistence. [done]
8. A working directory for every process, and a shell that follows it.
   [done]
9. A boot from a disk: a boot sector, a second stage, and an installer.
   [done]
10. Output redirection. [done]
11. A pipe, as a file. [done]
12. Sound as a file, with a Sound Blaster 16 behind it and drawing programs
    using it.
    [done; WAV playback via play, DOOM music via OPL3]
13. Private grafts and a service dock reached through control files. [done]
14. Shared drawing surfaces with a flip doorbell for programs that draw.
    [done]
15. An e1000 network card, IPv4/ARP/ICMP/UDP/TCP, socket syscalls and
    userland network tools.
    [done; poll-driven, limits in README.md and HARDWARE.md]
