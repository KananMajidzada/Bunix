.POSIX:
.SUFFIXES:
.SECONDARY:

include config.mk

.PHONY: FORCE

SRCS = $(shell find . -name '*.ha' -o -name '*.s' -o -name '*.sc')

# Programs the shell runs by name: ELF for nm, flat blob for the loader.
PROGS = hello wc grep cp cc test_c fbtest tone wm tcc mei doom \
	ls sort uniq head tail tr rev seq expr basename dirname \
	stat du df test find tree \
	mv nl cut paste comm diff od strings cksum file uname id split \
	ps kill top theme install fsck reg \
	sed dd cmp tee printf time pgrep killall watch less cal calc \
	play view snap pack unpack snake chmod chown ln bao \
	yes tac expand fold base64 sleep true false pwd echo hostname whoami mktemp truncate xargs \
	ifconfig ping route netstat nc httpget nslookup dhcp

HARE_PROGS = $(filter-out $(C_PROGS),$(PROGS))
C_PROGS = test_c fbtest tone

PROG_ELFS = $(addprefix build/elf_,$(PROGS))
PROG_BINS = $(addprefix build/prog_,$(addsuffix .bin,$(PROGS)))

all: bunix.bin

# HAREPATH=. keeps the build on this tree's runtime and modules.
bunix: build/doom1.wad user/tuxhello.ha user/sigtest.ha user/futex_test.ha user/socktest.ha user/sockopt.ha user/polltest.ha user/inotify_test.ha user/fstest.ha user/capp.ha user/ldso.ha user/dynhello.ha user/blob.ha user/progs.ha user/progs.s user/hdrs.ha \
	       user/src.ha user/csrc.ha user/crt.ha user/libc.ha user/bootsec.ha \
	       user/wad.ha user/bootwm.ha config_build/config_build.ha user/wad.s $(SRCS)
	HAREPATH=. $(HARE) build -F -a$(ARCH) -o $@

# QEMU wants 32-bit ELF; pass a flat image and let rt/start.s go long.
bunix.bin: bunix
	$(OBJCOPY) -O binary bunix $@

# userland/ links at a fixed address and is embedded as a flat blob for the shell.
USER_SRCS = $(shell find userland -name '*.ha' -o -name '*.s' -o -name '*.sc')

build/userprog: $(USER_SRCS)
	@mkdir -p build
	cd userland && HAREPATH=. $(HARE) build -F -a$(ARCH) -o $(CURDIR)/build/userprog

build/prog.bin: build/userprog
	$(OBJCOPY) -O binary $< $@

user/blob.ha: build/prog.bin
	@{ n=$$(wc -c < build/prog.bin); \
	   e=$$(nm build/userprog | awk '$$3 == "_start" { print $$1 }'); \
	   x=$$(nm build/userprog | awk '$$3 == "__image_end" { print $$1 }'); \
	   printf 'export const prog: [%s]u8 = [' "$$n"; \
	   od -An -tu1 -v build/prog.bin | awk '{ for (i = 1; i <= NF; i++) printf "%s,", $$i }'; \
	   printf '];\nexport const entry: u64 = 0x%s;\nexport const image_end: u64 = 0x%s;\n' "$$e" "$$x"; } > $@

# Generated from BOOT_WM; a boot argument still overrides it.
user/bootwm.ha: FORCE
	@python3 -c 'import json,sys; open(sys.argv[2], "w").write("export const wm: str = %s;\n" % json.dumps(sys.argv[1]))' '$(BOOT_WM)' $@.tmp
	@cmp -s $@.tmp $@ || mv $@.tmp $@
	@rm -f $@.tmp

# Generated from TUXBUN/LINUX_MODE/X11 make variables. Controls kernel features.
config_build/config_build.ha: FORCE
	@mkdir -p config_build
	@python3 -c 'import sys; open(sys.argv[4], "w").write("export const tuxbun_enabled: bool = %s;\nexport const linux_mode: bool = %s;\nexport const x11_enabled: bool = %s;\n" % ("true" if sys.argv[1] == "1" else "false", "true" if sys.argv[2] == "1" else "false", "true" if sys.argv[3] == "1" else "false"))' '$(TUXBUN)' '$(LINUX_MODE)' '$(X11)' $@.tmp
	@cmp -s $@.tmp $@ || mv $@.tmp $@
	@rm -f $@.tmp

# Define TCC_DIR early: later wildcard prerequisites need it at parse time.
TCC_DIR = tools/tcc

# tcc headers win overlaps in /usr/include; userland/include adds target-only ones.
HDRS_STAGE = build/headers
user/hdrs.ha: $(wildcard $(TCC_DIR)/include/*.h) $(wildcard userland/rt/*.h) \
              $(wildcard userland/rt/sys/*.h) $(wildcard userland/include/*.h) \
              tools/embed.py
	@rm -rf $(HDRS_STAGE)
	@mkdir -p $(HDRS_STAGE)/sys
	@cp userland/rt/*.h $(HDRS_STAGE)/
	@cp userland/rt/sys/*.h $(HDRS_STAGE)/sys/
	@cp userland/include/*.h $(HDRS_STAGE)/
	@cp $(TCC_DIR)/include/*.h $(HDRS_STAGE)/
	python3 tools/embed.py $(HDRS_STAGE) $@ header

user/tuxhello.ha: build/tuxhello.elf tools/embed.py
	@mkdir -p build/tuxstage
	cp build/tuxhello.elf build/tuxstage/tuxhello
	python3 tools/embed.py build/tuxstage $@ tuxhello

user/sigtest.ha: build/sigtest.elf tools/embed.py
	@mkdir -p build/sigstage
	cp build/sigtest.elf build/sigstage/sigtest
	python3 tools/embed.py build/sigstage $@ sigtest

user/futex_test.ha: build/futex_test.elf tools/embed.py
	@mkdir -p build/futexstage
	cp build/futex_test.elf build/futexstage/futex_test
	python3 tools/embed.py build/futexstage $@ futex_test

build/futex_test.elf: tests/fixtures/futex_test.s
	@mkdir -p build
	as -o build/futex_test.o $<
	ld -static -o $@ build/futex_test.o

user/socktest.ha: build/socktest.elf tools/embed.py
	@mkdir -p build/sockstage
	cp build/socktest.elf build/sockstage/socktest
	python3 tools/embed.py build/sockstage $@ socktest

build/socktest.elf: tests/fixtures/socktest.s
	@mkdir -p build
	as -o build/socktest.o $<
	ld -static -o $@ build/socktest.o

user/sockopt.ha: build/sockopt.elf tools/embed.py
	@mkdir -p build/sockoptstage
	cp build/sockopt.elf build/sockoptstage/sockopt
	python3 tools/embed.py build/sockoptstage $@ sockopt

build/sockopt.elf: tests/fixtures/sockopt_test.s
	@mkdir -p build
	as -o build/sockopt.o $<
	ld -static -o $@ build/sockopt.o

user/inotify_test.ha: build/inotify_test.elf tools/embed.py
	@mkdir -p build/inotifystage
	cp build/inotify_test.elf build/inotifystage/inotify_test
	python3 tools/embed.py build/inotifystage $@ inotify_test

build/inotify_test.elf: /tmp/kilo/inotify_test.s
	@mkdir -p build
	as -o build/inotify_test.o $<
	ld -static -o $@ build/inotify_test.o

user/capp.ha: tests/fixtures/capp tools/embed.py
	@mkdir -p build/cappstage
	cp tests/fixtures/capp build/cappstage/capp
	python3 tools/embed.py build/cappstage $@ capp

user/fstest.ha: build/fstest.elf tools/embed.py
	@mkdir -p build/fsteststage
	cp build/fstest.elf build/fsteststage/fstest
	python3 tools/embed.py build/fsteststage $@ fstest

build/fstest.elf: tests/fixtures/fstest.s
	@mkdir -p build
	as -o build/fstest.o $<
	ld -static -o $@ build/fstest.o

user/polltest.ha: build/polltest.elf tools/embed.py
	@mkdir -p build/pollstage
	cp build/polltest.elf build/pollstage/polltest
	python3 tools/embed.py build/pollstage $@ polltest

build/polltest.elf: tests/fixtures/polltest.s
	@mkdir -p build
	as -o build/polltest.o $<
	ld -static -o $@ build/polltest.o

build/tuxhello.elf: tests/fixtures/tuxhello.s
	@mkdir -p build
	as -o build/tuxhello.o $<
	ld -static -o $@ build/tuxhello.o

build/sigtest.elf: tests/fixtures/sigtest.s
	@mkdir -p build
	as -o build/sigtest.o $<
	ld -static -o $@ build/sigtest.o

build/ldso.elf: tests/fixtures/ldso.s
	@mkdir -p build
	as -o build/ldso.o $<
	ld -static -o $@ build/ldso.o

user/ldso.ha: build/ldso.elf tools/embed.py
	@mkdir -p build/ldsostage
	cp build/ldso.elf build/ldsostage/ld-linux-x86-64.so.2
	python3 tools/embed.py build/ldsostage $@ ldso

build/dynhello.elf: tests/fixtures/dynhello.s
	@mkdir -p build
	as -o build/dynhello.o $<
	ld -pie -dynamic-linker /lib/ld-linux-x86-64.so.2 -nostdlib -o $@ build/dynhello.o

user/dynhello.ha: build/dynhello.elf tools/embed.py
	@mkdir -p build/dynstg
	cp build/dynhello.elf build/dynstg/dynhello
	python3 tools/embed.py build/dynstg $@ dynhello

user/src.ha: $(wildcard $(TCC_DIR)/examples/*.c) tools/embed.py
	python3 tools/embed.py $(TCC_DIR)/examples $@ src

# Boot sector and second stage are folded into the kernel for self-install.
build/bootsec.elf: boot/bootsec.S boot/bootsec.ld
	@mkdir -p build
	$(AS) --32 -o build/bootsec.o boot/bootsec.S
	$(LD) -m elf_i386 -T boot/bootsec.ld -o $@ build/bootsec.o

build/bootsec.bin: build/bootsec.elf
	$(OBJCOPY) -O binary $< $@

build/stage2.elf: boot/stage2.S boot/stage2.ld
	@mkdir -p build
	$(AS) --32 -o build/stage2.o boot/stage2.S
	$(LD) -m elf_i386 -T boot/stage2.ld -o $@ build/stage2.o

build/stage2.bin: build/stage2.elf
	$(OBJCOPY) -O binary $< $@

user/bootsec.ha: build/bootsec.bin build/stage2.bin
	@{ printf 'export const bootsec: [%s]u8 = [' "$$(wc -c < build/bootsec.bin)"; \
	   od -An -tu1 -v build/bootsec.bin | awk '{ for (i = 1; i <= NF; i++) printf "%s,", $$i }'; \
	   printf '];\n'; \
	   printf 'export const stage2: [%s]u8 = [' "$$(wc -c < build/stage2.bin)"; \
	   od -An -tu1 -v build/stage2.bin | awk '{ for (i = 1; i <= NF; i++) printf "%s,", $$i }'; \
	   printf '];\n'; } > $@

build/elf_%: $(USER_SRCS)
	@mkdir -p build
	cd userland/prog/$* && HAREPATH=$(CURDIR)/userland $(HARE) build -F -a$(ARCH) -o $(CURDIR)/build/elf_$*

build/prog_%.bin: build/elf_%
	$(OBJCOPY) -O binary $< $@

# No libc, stack canary (%fs unset) or FPU state; hidden symbols avoid a PLT.
C_RT_DIR = userland/rt
C_RT_CFLAGS = -ffreestanding -nostdlib -fno-pic -fno-pie -fno-builtin \
	-fno-stack-protector -mno-red-zone -mfpmath=sse -O2 -fvisibility=hidden
C_RT_SRCS = crt0.S cstart.c setjmp.S heap.c string.c stdio.c posix.c initfini.c \
	ctype.c math.c stdlib.c scan.c stubs.c net.c
# All objects depend on the headers: a stale one keeps the old syscall ABI.
C_RT_HDRS = $(wildcard $(C_RT_DIR)/*.h) $(wildcard $(C_RT_DIR)/sys/*.h)
C_RT_OBJS = $(patsubst %,build/rt/%.o,$(basename $(C_RT_SRCS)))

build/rt/%.o: $(C_RT_DIR)/%.c $(C_RT_HDRS)
	@mkdir -p build/rt
	$(CC) $(C_RT_CFLAGS) -I$(C_RT_DIR) -c $< -o $@

build/rt/%.o: $(C_RT_DIR)/%.S $(C_RT_HDRS)
	@mkdir -p build/rt
	$(CC) $(C_RT_CFLAGS) -c $< -o $@

$(C_RT_DIR)/libc.a: $(C_RT_OBJS)
	$(AR) rcs $@ $(C_RT_OBJS)

# Embed CRT and libc from the build; a checked-in copy once went stale.
CRT_STAGE = build/crt
RT_STAGE = build/lib

build/crt/crt1.o: $(C_RT_DIR)/crt0.S tools/bcc/bcc
	@mkdir -p $(CRT_STAGE)
	./tools/bcc/bcc -c -o $@ $<

build/crt/crti.o: $(C_RT_DIR)/crti.S
	@mkdir -p $(CRT_STAGE)
	$(CC) -c $< -o $@

build/crt/crtn.o: $(C_RT_DIR)/crtn.S
	@mkdir -p $(CRT_STAGE)
	$(CC) -c $< -o $@

user/crt.ha: build/crt/crt1.o build/crt/crti.o build/crt/crtn.o tools/embed.py
	python3 tools/embed.py $(CRT_STAGE) $@ crt

user/libc.ha: $(C_RT_DIR)/libc.a tools/embed.py
	@rm -rf $(RT_STAGE)
	@mkdir -p $(RT_STAGE)
	cp $(C_RT_DIR)/libc.a $(RT_STAGE)/libc.a
	python3 tools/embed.py $(RT_STAGE) $@ libc

# tcc and runtime sources are embedded so a disk boot can compile its own tools.
CSRC_STAGE = build/csrc
CSRC_SRCS = $(wildcard $(TCC_DIR)/*.c) $(wildcard $(TCC_DIR)/*.h) \
	    $(wildcard $(TCC_DIR)/*.def) $(wildcard $(TCC_DIR)/include/*.h) \
	    $(wildcard $(TCC_DIR)/examples/*.c) \
	    $(wildcard $(C_RT_DIR)/*.c) $(wildcard $(C_RT_DIR)/*.S) \
	    $(wildcard $(C_RT_DIR)/*.h) $(wildcard $(C_RT_DIR)/sys/*.h) \
	    $(C_RT_DIR)/c.ld $(wildcard tools/bcc/*.c)

user/csrc.ha: $(CSRC_SRCS) tools/embed.py
	@rm -rf $(CSRC_STAGE)
	@mkdir -p $(CSRC_STAGE)/tcc/include $(CSRC_STAGE)/tcc/examples
	@mkdir -p $(CSRC_STAGE)/libc/sys $(CSRC_STAGE)/bunix
	@cp $(TCC_DIR)/*.c $(TCC_DIR)/*.h $(TCC_DIR)/*.def $(CSRC_STAGE)/tcc/
	@cp $(TCC_DIR)/include/*.h $(CSRC_STAGE)/tcc/include/
	@cp $(TCC_DIR)/examples/*.c $(CSRC_STAGE)/tcc/examples/
	@cp $(C_RT_DIR)/*.c $(C_RT_DIR)/*.S $(C_RT_DIR)/*.h \
		$(C_RT_DIR)/c.ld $(CSRC_STAGE)/libc/
	@cp $(C_RT_DIR)/sys/*.h $(CSRC_STAGE)/libc/sys/
	@cp tools/bcc/*.c $(CSRC_STAGE)/bunix/
	python3 tools/embed.py $(CSRC_STAGE) $@ csrc

# bcc links at 0x400000; __image_end covers .bss too.
define C_PROG_RULE
build/elf_$(1): tools/bcc/$(1).c $(C_RT_DIR)/libc.a tools/bcc/bcc
	@mkdir -p build
	./tools/bcc/bcc -o $$@ $$<

build/prog_$(1).bin: build/elf_$(1)
	$(OBJCOPY) -O binary $$< $$@
endef
$(foreach p,$(C_PROGS),$(eval $(call C_PROG_RULE,$(p))))

# ONE_SOURCE makes one bcc call; watch all sources since tcc.c includes them.
TCC_SRCS = $(wildcard $(TCC_DIR)/*.c) $(wildcard $(TCC_DIR)/*.h)
# Runtime headers come first: the host compiler has its own va_list.
TCC_CFLAGS = -I$(C_RT_DIR) -I$(CURDIR)/$(TCC_DIR) -I$(CURDIR)/$(TCC_DIR)/include

build/elf_tcc: $(TCC_SRCS) $(C_RT_DIR)/libc.a tools/bcc/bcc
	@mkdir -p build
	./tools/bcc/bcc $(TCC_CFLAGS) -o $@ tools/tcc/tcc.c

build/prog_tcc.bin: build/elf_tcc
	$(OBJCOPY) -O binary $< $@

# doomgeneric with SDL/X11 layers out; our port uses /dev/fb, /dev/kbd, /proc/millis.
DOOM_DIR = tools/doom/doomgeneric
DOOM_OBJS = $(addsuffix .o,$(addprefix build/doom/, \
	dummy am_map doomdef doomstat dstrings d_event d_items d_iwad d_loop \
	d_main d_mode d_net f_finale f_wipe g_game hu_lib hu_stuff info \
	i_cdmus i_endoom i_joystick i_scale i_sound i_system i_timer memio \
	m_argv m_bbox m_cheat m_config m_controls m_fixed m_menu m_misc \
	m_random p_ceilng p_doors p_enemy p_floor p_inter p_lights p_map \
	p_maputl p_mobj p_plats p_pspr p_saveg p_setup p_sight p_spec \
	p_switch p_telept p_tick p_user r_bsp r_data r_draw r_main r_plane \
	r_segs r_sky r_things sha1 sounds statdump st_lib st_stuff s_sound \
	tables v_video wi_stuff w_checksum w_file w_main w_wad z_zone \
	w_file_stdc i_input i_video doomgeneric doomgeneric_bunix \
	doomgeneric_bunix_sound))
DOOM_HDRS = $(wildcard $(DOOM_DIR)/*.h)
# Draw at 320x200: upscaling here and in the window meant two 4x buffers.
DOOM_CFLAGS = -I$(C_RT_DIR) -I$(DOOM_DIR) \
	-DBUNIX -DFEATURE_SOUND -DDOOMGENERIC_RESX=320 -DDOOMGENERIC_RESY=200 \
	-ffreestanding -nostdlib -fno-pic -fno-pie -fno-builtin \
	-fno-stack-protector -mno-red-zone -mfpmath=sse -O2 \
	-fno-strict-aliasing \
	-Wno-unused-variable -Wno-unused-but-set-variable \
	-Wno-pointer-sign -Wno-parentheses -Wno-unknown-pragmas \
	-Wno-comment -Wno-format-security -Wno-implicit-fallthrough

build/doom/%.o: $(DOOM_DIR)/%.c $(DOOM_HDRS) $(C_RT_HDRS)
	@mkdir -p build/doom
	$(CC) $(DOOM_CFLAGS) -c $< -o $@

build/doom/%.o: tools/doom/%.c $(DOOM_HDRS) $(C_RT_HDRS)
	@mkdir -p build/doom
	$(CC) $(DOOM_CFLAGS) -c $< -o $@

build/elf_doom: $(DOOM_OBJS) $(C_RT_DIR)/libc.a
	$(CC) -nostdlib -static -no-pie -T $(C_RT_DIR)/c.ld -o $@ \
		$(DOOM_OBJS) $(C_RT_DIR)/libc.a

build/prog_doom.bin: build/elf_doom
	$(OBJCOPY) -O binary $< $@

# doom1.wad is too big for a Hare table; it rides an .incbin like progs do.
build/doom1.wad:
	@mkdir -p build
	curl -fsSL -o $@ \
		https://github.com/Akbar30Bill/DOOM_wads/raw/master/doom1.wad

user/wad.ha: build/doom1.wad
	@{ printf '// Generated from build/doom1.wad. Do not edit.\n\n'; \
	   printf 'type wadhdr = struct {\n\tdata: uintptr,\n\tlength: size,\n\tcapacity: size,\n};\n\n'; \
	   printf '@symbol("user.wadbytes") const wadbytes: u8;\n\n'; \
	   printf 'export fn wad() []u8 = {\n'; \
	   printf '\tconst h = wadhdr {\n\t\tdata = &wadbytes: uintptr,\n'; \
	   printf '\t\tlength = %s,\n\t\tcapacity = %s,\n\t};\n' \
	     "$$(wc -c < build/doom1.wad)" "$$(wc -c < build/doom1.wad)"; \
	   printf '\treturn *(&h: *[]u8);\n};\n'; } > $@

user/wad.s: build/doom1.wad
	@{ printf '.section .rodata\n.global user.wadbytes\nuser.wadbytes:\n.incbin "build/doom1.wad"\n'; } > $@

# One blob of program bytes end to end, with a table of offsets.
build/progs.bin: $(PROG_BINS)
	cat $(PROG_BINS) > $@

user/progs.s: build/progs.bin
	@{ printf '.section .rodata\n.global user.blobs\nuser.blobs:\n.incbin "build/progs.bin"\n'; } > $@

user/progs.ha: build/progs.bin $(PROG_ELFS)
	@{ printf 'export type program = struct {\n\tnam: str,\n\toff: size,\n\tbytes: size,\n\tend: u64,\n\tentry: u64,\n};\n\n'; \
	   printf 'export @symbol("user.blobs") const blobs: u8;\n\n'; \
	   printf 'export const programs: [%s]program = [\n' "$$(echo $(PROGS) | wc -w)"; \
	   off=0; \
	   for p in $(PROGS); do \
	     n=$$(wc -c < build/prog_$$p.bin); \
	     x=$$(nm build/elf_$$p | awk '$$3 == "__image_end" { print $$1 }'); \
	     e=$$(nm build/elf_$$p | awk '$$3 == "_start" { print $$1 }'); \
	     printf '\tprogram { nam = "%s", off = %s, bytes = %s, end = 0x%s, entry = 0x%s },\n' "$$p" "$$off" "$$n" "$$x" "$$e"; \
	     off=$$((off + n)); \
	   done; \
	   printf '];\n'; } > $@

# bunix.cfg (when present) is handed to the kernel as a multiboot module.
QEMU_CFG = $(if $(wildcard bunix.cfg),-initrd bunix.cfg)

# One audio backend feeds the PC speaker and sb16; QEMU needs gtk and pa.
run: bunix.bin
	GDK_BACKEND=x11 $(QEMU) -m 256 -kernel bunix.bin $(QEMU_CFG) -display gtk,grab-on-hover=on -serial stdio \
	       -netdev user,id=net0 -device e1000,netdev=net0 \
	       -audiodev pa,id=snd0 \
	       -device sb16,audiodev=snd0 -M pcspk-audiodev=snd0

run-nographic: bunix.bin
	$(QEMU) -m 256 -kernel bunix.bin $(QEMU_CFG) -display none -serial stdio \
	       -netdev user,id=net0 -device e1000,netdev=net0 \
	       -audiodev pa,id=snd0 \
	       -device sb16,audiodev=snd0 -M pcspk-audiodev=snd0

# WAV backend for checking sound without listening.
run-wav: bunix.bin
	GDK_BACKEND=x11 $(QEMU) -m 256 -kernel bunix.bin $(QEMU_CFG) -display gtk,grab-on-hover=on -serial stdio \
	       -netdev user,id=net0 -device e1000,netdev=net0 \
	       -audiodev wav,id=snd0,path=/tmp/bunix.wav \
	       -device sb16,audiodev=snd0 -M pcspk-audiodev=snd0

# Boots the built image with disks under tests/work; no test hooks in the kernel.
test: bunix.bin
	$(PYTHON) tests/run.py --kernel bunix.bin --qemu "$(QEMU)" \
		--qemu-img "$(QEMU_IMG)"

test-quick: bunix.bin
	$(PYTHON) tests/run.py --kernel bunix.bin --qemu "$(QEMU)" \
		--qemu-img "$(QEMU_IMG)" --quick

test-list:
	$(PYTHON) tests/run.py --list

clean:
	rm -rf bunix bunix.bin build user/blob.ha user/progs.ha user/progs.s \
	user/bootsec.ha user/wad.ha user/wad.s user/csrc.ha

.PHONY: all run run-nographic run-wav test test-quick test-list clean
