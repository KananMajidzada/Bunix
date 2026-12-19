# Bunix build configuration.

PYTHON = python3
HARE = hare
HAREC = harec
QBE = qbe
AS = as
LD = ld
OBJCOPY = objcopy
AR = ar

# Host C compiler. Used to build the freestanding C runtime that cross-compiled
# Bunix programs link against, and by bcc to do the actual compiling.
CC = cc

# Target architecture. Only x86_64 is implemented.
ARCH = x86_64

# Boot at the shell. The boot line can override with wm=/other, and make with BOOT_WM=/other.
BOOT_WM = none

# Build modes (pick one or combine):
#
#   make                 # Normal Bunix: no Linux syscalls, boots to shell.
#   make TUXBUN=1        # Bunix + TuxBun Linux ELF syscall translation layer.
#   make X11=1           # Bunix + X11 compatibility layer (implies TUXBUN=1).

# Enable TuxBun Linux ELF syscall translation layer.
# Set to 0 to build Bunix without TuxBun (smaller kernel, no Linux binary support).
TUXBUN ?= 0

# X11: when 1, includes an X11 compatibility layer (stubs + framebuffer
# interface). A full X11 server is not implemented; this provides the build
# hook and basic syscall surface. Normal Bunix uses its native Bao WM.
# When X11 is on, TuxBun is required.
X11 ?= 0
ifeq ($(X11),1)
TUXBUN = 1
endif

# The build in ~/.local/bin has only the "none" display and "wav" audio
# backends, so it cannot open a window or play through the host's speakers.
# The system QEMU has gtk/sdl and pulseaudio; use it for `make run`.
QEMU = /usr/bin/qemu-system-x86_64
QEMU_IMG = qemu-img
