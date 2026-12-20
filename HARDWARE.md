# Hardware expectations

Bunix is an x86-64 kernel. This is a record of what the drivers expect and
which limits are still deliberate. It is written so that a machine that does
not match can be recognised quickly, without mistaking a driver assumption
for a kernel bug.

## Boot and memory

- The kernel is linked and loaded at `0x04000000`. The native boot sector
  opens A20 before reading it, with the `0x92` fast gate and a keyboard
  controller fallback.
- BIOS E820 is collected in the boot sector and handed to the kernel as a
  Multiboot memory map. Only type 1 entries count as usable RAM, and the boot
  sector now stores the final descriptor before stopping.
- The `qemu-system-x86_64 -kernel bunix.bin` form used by `make run` is a test
  convenience: QEMU's Multiboot loader understands the a.out-kludge fields in
  the kernel header. Native boot uses the installed boot sector and stage2.
- Disk boot reads the drive the BIOS passed in `DL`. Stage2 uses that drive's
  ATA ports in LBA28 PIO mode. A USB disk works when the BIOS presents it as
  an IDE drive; a native AHCI or NVMe drive is not supported. The installer
  reports the removable-media bit from IDENTIFY so a USB stick can be checked
  before anything is written.
- On an MBR disk the boot sector reads stage2 from LBA1. On a GPT disk it
  reads stage2 from LBA34, after the header and the primary partition array;
  the protective MBR at LBA0 is what the BIOS sees. The installer writes both
  primary and backup GPT headers and arrays, with CRCs.
- The MBR written by `install` stores a 32-bit LBA and sector count, so disks
  above 2 TiB are out of range. GPT entries use 64-bit LBAs, but stage2 still
  boots through LBA28, so the kernel itself must remain below 2 TiB.

## Storage and filesystem

- The on-disk filesystem is marked `BUNX3`. Older `BUNX2` disks have neither
  backup superblocks nor checksums and are not read as this format; install
  fresh or copy files out before upgrading.
- A directory block holds at most eleven entries. The in-memory trees used by
  the compiler still hold more; the limit is only for blocks that live on the
  disk.
- Data writes go to fresh contiguous blocks instead of overwriting the old
  run. The old blocks are left behind, so repeated writes to the same file use
  more space until `fsck --fix` recomputes the next free block. This is what
  keeps an interrupted write from being visible through the old directory
  entry.
- The superblock has two copies with generations and checksums, and each
  directory block has a generation and checksum. A write puts the old and new
  directory entries in a small log before changing the directory. At mount the
  kernel either keeps the new entry or restores the old one, then clears the
  log and prints a recovery line.
- `fsck` reads `/dev/disk` directly. It does not need a kernel ioctl or a
  special mount mode. It reports damage instead of guessing file contents;
  `--fix` only rewrites the superblock sector and asks for a reboot.

## Compiler sources

- `/usr/src/tcc`, `/usr/src/libc` and `/usr/src/bunix` are byte tables in the
  kernel image, made from the host build's actual sources. They appear on every
  boot, including a native disk boot, because the installer writes the kernel
  that carries them; they are not copied into the disk filesystem.
- The files are read-only. `/usr/include` has the matching headers, and
  `/usr/lib` has the objects and archive those sources produced. A guest can
  inspect them and compile them to objects in `/tmp` without a host tree.
- Rebuilding the compiler binary from its own source is not part of this
  bundle: the runtime archive does not carry every helper the host compiler
  supplies, so a full in-guest link still needs those helpers added.
- `reg` keeps guest-built programs in a plain manifest at
  `/mnt/apps/registry` and copies their ELF images under `/mnt/apps/<name>`.
  It uses the ordinary absolute-path loader; there is no kernel registry.
  Offset reads of writable files copy straight from the file's node buffer,
  so copying a guest-built executable is not limited by the kernel's scratch
  buffer size.

## Display

- The kernel needs a 32-bpp RGB linear framebuffer. A Multiboot loader can
  provide one; the native stage2 asks VESA BIOS for mode `0x4118`
  (1024x768x32) before leaving real mode and passes the mode information in
  the Multiboot fields.
- If neither source supplies a framebuffer, the old Bochs VBE fallback still
  sets a 1024x768x32 mode on QEMU's stdvga. That path is QEMU-specific.
- The console also writes VGA text memory. It is used for early output and as
  the text fallback when no linear framebuffer is active.

## Input

- The keyboard is PS/2. Initialization asks for scancode set 1, which is the
  set the translation tables understand, and enables IRQ1 only after the IDT
  and PIC have been installed.
- The full six-byte Pause sequence is consumed, so it cannot leave phantom
  key presses behind.
- The mouse is PS/2 with three-byte packets. A wheeled mouse is not detected,
  so wheel events will not work.
- USB HID devices are not supported. On USB-only machines, use a USB-to-PS/2
  adapter or a BIOS that emulates PS/2 devices.

## Timers and interrupts

- One CPU only. There is no local APIC, no SMP startup, and no TSC-based
  timekeeping.
- The legacy PIC is remapped and the PIT runs at 100 Hz, so millisecond time
  moves in 10 ms steps. Kernel stacks are four pages and user stacks are 16
  pages; deep recursion or heavy interrupt nesting can overflow them.

## Sessions and waiting

- A session is still an opaque number. The kernel records only a short tag and
  a generation counter for it; windows, focus and names stay in the userland
  window manager.
- `/proc/sessions` and the `SESSIONS` syscall print one line per used session:
  `session tag gen counter`. A tag is at most 32 printable non-space bytes, so
  it remains one word in that listing.
- `BELL` writes a new tag, increments the generation and wakes that session's
  waiters. `WAIT` parks the caller until the generation moves on; a nonzero
  timeout also wakes it from the PIT clock. A dead or killed waiter is dropped
  without leaving a stale wakeup behind.
- The C wrappers are `bunix_bell`, `bunix_wait` and `bunix_sessions`; Hare has
  `rt::bell`, `rt::wait` and `rt::sessions`. Passing `~0` for the session
  selects the caller's own session. Nothing here adds a shell command or a
  special path for a particular program.

## Audio

- Sound is SB16 only, probed at I/O bases `0x220`, `0x240`, `0x260` and
  `0x280`. It uses the ISA DMA channels reported by the SB16 mixer register;
  the low-channel bit 2 correctly means DMA3, and the high bits mean DMA5..7.
- Programs use `/dev/audio`, `/dev/audioctl` and `/proc/audio`; there is no
  sound syscall and no special kernel path for a particular program. If no
  card is found, writes succeed silently.
- DOOM plays its samples through this interface. Its music is MIDI for an
  OPL3 chip: on an SB16 it is programmed through `/dev/opl`. Without OPL
  hardware, `doom -softopl` renders the music as PCM through `/dev/audio`.

## Serial

- COM1 is optional. The boot sectors and the kernel probe the 16550 scratch
  register before using it. Boot code has bounded transmit waits so that a
  machine without a UART cannot hang; the kernel's serial output waits for a
  real UART to drain rather than dropping bytes when the other end is slow.
- Boot messages go to the serial line when it is present, and to the terminal
  on screen. The graphical window is independent of the serial line.
- Adding `console=serial` to the boot command line makes the serial line the
  only console: the kernel skips the framebuffer, VGA text, PS/2 keyboard,
  mouse and window manager, and starts the ordinary shell on COM1 at 115200
  8N1. The same mode is selected automatically on a disk boot when neither the
  loader nor the VBE fallback can supply a framebuffer. `install`, `cc` and
  the rest of the shell work unchanged in this mode.

## Regression suite

`make test` runs the QEMU cases in `tests/`. They boot the built `bunix.bin`,
use a 128 MB raw disk, and check both the normal graphical path and the serial
console. The shell help text has a golden copy in `tests/golden/help.txt`, so
a change to shell behaviour has to be deliberate. Disk images, serial logs and
screendumps stay under `tests/work`.

The suite is a QEMU check, not a claim about every physical machine. It still
catches the hardware-facing paths the kernel uses: ATA LBA, MBR and GPT boot,
PS/2 input, the framebuffer, SB16 through `/dev/audio`, and blocking session
waits. A boot with no video device is exercised separately to prove the serial
fallback. Real hardware still needs its own on-machine pass.
