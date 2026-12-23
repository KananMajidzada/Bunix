.POSIX:
.SUFFIXES:
.SECONDARY:

include config.mk

.PHONY: FORCE

SRCS = $(shell find . -name '*.ha' -o -name '*.s' -o -name '*.sc')

# Programs the shell runs by name: ELF for nm, flat blob for the loader.
PROGS = hello wc grep cp cc test_c fbtest tone wm tcc mei \
	ls sort uniq head tail tr rev seq expr basename dirname \
	stat du df test find tree \
	mv nl cut paste comm diff od strings cksum file uname id split \
	ps kill top theme install fsck reg \
	sed dd cmp tee printf time pgrep killall watch less cal calc \
	play view snap pack unpack snake chmod chown ln bao \
	yes tac expand fold base64 sleep true false pwd echo hostname whoami mktemp truncate xargs \
	ifconfig ping route netstat nc httpget nslookup dhcp www bnuy abaco

HARE_PROGS = $(filter-out $(C_PROGS),$(PROGS))
C_PROGS = test_c fbtest tone

PROG_ELFS = $(addprefix build/elf_,$(PROGS))
PROG_BINS = $(addprefix build/prog_,$(addsuffix .bin,$(PROGS)))

all: bunix.bin

# HAREPATH=. keeps the build on this tree's runtime and modules.
bunix: user/blob.ha user/progs.ha user/progs.s user/hdrs.ha \
	       user/src.ha user/csrc.ha user/crt.ha user/libc.ha user/bootsec.ha \
	       user/bootwm.ha \
	       user/cacert.ha user/cacert.s $(SRCS)
	HAREPATH=. $(HARE) build -F -a$(ARCH) -o $@

# QEMU wants 32-bit ELF; pass a flat image and let rt/start.s go long.
bunix.bin: bunix
	$(OBJCOPY) -O binary bunix $@

# userland/ links at a fixed address and is embedded as a flat blob for the shell.
USER_SRCS = $(shell find userland -name '*.ha' -o -name '*.s' -o -name '*.sc') \
	    userland/tls/bearssl.o userland/image/stb.o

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
C_RT_SRCS = crt0.S syscall.S cstart.c setjmp.S heap.c string.c stdio.c posix.c initfini.c \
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

TLS_DIR = tools/bearssl
TLS_OBJS = $(patsubst $(TLS_DIR)/src/%.c,build/tls/%.o,$(wildcard $(TLS_DIR)/src/*.c)) \
	   build/tls/glue.o
TLS_CFLAGS = $(C_RT_CFLAGS) -DBR_USE_UNIX_TIME=0 -DBR_USE_URANDOM=0 \
	     -DBR_RDRAND=0 -I$(C_RT_DIR) -I$(TLS_DIR)/inc -I$(TLS_DIR)/src

build/tls/%.o: $(TLS_DIR)/src/%.c
	@mkdir -p build/tls
	$(CC) $(TLS_CFLAGS) -c $< -o $@

build/tls/glue.o: userland/tls/tls.c
	@mkdir -p build/tls
	$(CC) $(TLS_CFLAGS) -c $< -o $@

userland/tls/bearssl.o: $(TLS_OBJS)
	$(LD) -r -o $@ $(TLS_OBJS)
	$(OBJCOPY) --wildcard --keep-global-symbol='tls_*' $@

STB_DIR = tools/stb

build/stb.o: userland/image/image.c $(STB_DIR)/stb_image.h
	@mkdir -p build
	$(CC) $(C_RT_CFLAGS) -I$(C_RT_DIR) -I$(STB_DIR) -c $< -o $@

userland/image/stb.o: build/stb.o build/rt/string.o
	$(LD) -r -o $@ $^
	$(OBJCOPY) --keep-global-symbol=image_load $@

user/cacert.ha: tools/ca/cacert.pem
	@{ printf 'type cahdr = struct {\n\tdata: uintptr,\n\tlength: size,\n\tcapacity: size,\n};\n\n'; \
	   printf '@symbol("user.cabytes") const cabytes: u8;\n\n'; \
	   printf 'export fn cacert() []u8 = {\n'; \
	   printf '\tconst h = cahdr {\n\t\tdata = &cabytes: uintptr,\n'; \
	   printf '\t\tlength = %s,\n\t\tcapacity = %s,\n\t};\n' \
	     "$$(wc -c < $<)" "$$(wc -c < $<)"; \
	   printf '\treturn *(&h: *[]u8);\n};\n'; } > $@

user/cacert.s: tools/ca/cacert.pem
	@{ printf '.section .rodata\n.global user.cabytes\nuser.cabytes:\n.incbin "$<"\n'; } > $@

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
	i_oplmusic midifile mus2mid bunix_opl opl3 \
	m_argv m_bbox m_cheat m_config m_controls m_fixed m_menu m_misc \
	m_random p_ceilng p_doors p_enemy p_floor p_inter p_lights p_map \
	p_maputl p_mobj p_plats p_pspr p_saveg p_setup p_sight p_spec \
	p_switch p_telept p_tick p_user r_bsp r_data r_draw r_main r_plane \
	r_segs r_sky r_things sha1 sounds statdump st_lib st_stuff s_sound \
	tables v_video wi_stuff w_checksum w_file w_main w_wad z_zone \
	w_file_stdc i_input i_video doomgeneric doomgeneric_bunix \
	doomgeneric_bunix_sound))
DOOM_HDRS = $(wildcard $(DOOM_DIR)/*.h) $(wildcard tools/doom/*.h)
# Draw at 320x200: upscaling here and in the window meant two 4x buffers.
DOOM_CFLAGS = -I$(C_RT_DIR) -I$(DOOM_DIR) -Itools/doom \
	-DBUNIX -DFEATURE_SOUND -DDOOMGENERIC_RESX=320 -DDOOMGENERIC_RESY=200 \
	-ffreestanding -nostdlib -fno-pic -fno-pie -fno-builtin \
	-fno-stack-protector -mno-red-zone -mfpmath=sse -O2 \
	-fno-strict-aliasing \
	-Wno-unused-variable -Wno-unused-but-set-variable \
	-Wno-pointer-sign -Wno-parentheses -Wno-unknown-pragmas \
	-Wno-comment -Wno-format-security -Wno-implicit-fallthrough

# Nuked OPL3 1.8, upstream nukeykt/Nuked-OPL3 at 267ec689.
build/doom/opl3.o: tools/doom/nuked-opl3/opl3.c tools/doom/nuked-opl3/opl3.h
	@mkdir -p build/doom
	$(CC) $(DOOM_CFLAGS) -c $< -o $@

build/doom/bunix_opl.o: tools/doom/nuked-opl3/opl3.h

build/doom/%.o: $(DOOM_DIR)/%.c $(DOOM_HDRS) $(C_RT_HDRS)
	@mkdir -p build/doom
	$(CC) $(DOOM_CFLAGS) -c $< -o $@

build/doom/%.o: tools/doom/%.c $(DOOM_HDRS) $(C_RT_HDRS)
	@mkdir -p build/doom
	$(CC) $(DOOM_CFLAGS) -c $< -o $@

build/elf_doom: $(DOOM_OBJS) $(C_RT_DIR)/libc.a
	$(CC) -nostdlib -static -no-pie -T $(C_RT_DIR)/c.ld -o $@ \
		$(DOOM_OBJS) $(C_RT_DIR)/libc.a

build/doom.elf: build/elf_doom
	$(OBJCOPY) -S $< $@

PORT_CFLAGS = -I$(C_RT_DIR) -ffreestanding -nostdlib -fno-pic -fno-pie \
	-fno-builtin -fno-stack-protector -mno-red-zone -mfpmath=sse -O2 \
	-fno-strict-aliasing -ffunction-sections -fdata-sections
PORT_LINK = $(CC) -nostdlib -static -no-pie -s -Wl,--gc-sections \
	-T $(C_RT_DIR)/c.ld

LUA_OBJS = $(patsubst tools/lua/src/%.c,build/lua/%.o,$(wildcard tools/lua/src/*.c))

build/lua/%.o: tools/lua/src/%.c $(wildcard tools/lua/src/*.h tools/lua/*.h) $(C_RT_HDRS)
	@mkdir -p build/lua
	$(CC) $(PORT_CFLAGS) -Itools/lua -include tools/lua/bunix.h -c $< -o $@

build/lua.elf: $(LUA_OBJS) $(C_RT_DIR)/libc.a
	$(PORT_LINK) -o $@ $^

PUZZLES = mines sudoku fifteen net samegame flood lightup untangle bridges \
	loopy pattern towers tents dominosa flip slant keen galaxies map pegs \
	guess inertia cube
PUZZLE_DIR = tools/puzzles/src
PUZZLE_OBJS = $(patsubst %,build/puzzles/%.o,bunix midend drawing misc random \
	malloc tree234 dsf combi divvy latin matching sort findloop draw-poly \
	version tdq grid penrose penrose-legacy hat spectre \
	loopgen laydomino)

build/puzzles/%.o: $(PUZZLE_DIR)/%.c $(wildcard $(PUZZLE_DIR)/*.h) $(C_RT_HDRS)
	@mkdir -p build/puzzles
	$(CC) $(PORT_CFLAGS) -DNO_TGMATH_H -c $< -o $@

build/puzzles/bunix.o: tools/puzzles/bunix.c tools/puzzles/font.h $(PUZZLE_DIR)/puzzles.h $(C_RT_HDRS)
	@mkdir -p build/puzzles
	$(CC) $(PORT_CFLAGS) -I$(PUZZLE_DIR) -c $< -o $@

build/puzzles/sudoku.o: build/puzzles/solo.o
	cp $< $@

build/puzzles/%.elf: build/puzzles/%.o $(PUZZLE_OBJS) $(C_RT_DIR)/libc.a
	$(PORT_LINK) -o $@ $^

.PRECIOUS: build/puzzles/%.o

build/sqlite.elf: tools/sqlite/bunix.c tools/sqlite/sqlite3.c tools/sqlite/sqlite3.h $(C_RT_DIR)/libc.a
	$(PORT_LINK) $(PORT_CFLAGS) -DSQLITE_OS_OTHER=1 -DSQLITE_THREADSAFE=0 \
		-DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_OMIT_WAL -DSQLITE_TEMP_STORE=3 \
		-DSQLITE_OMIT_LOCALTIME \
		-o $@ $(filter %.c %.a,$^)

build/gameboy.elf: tools/gameboy/bunix.c tools/gameboy/sound.c tools/gameboy/sound.h tools/gameboy/peanut_gb.h $(C_RT_DIR)/libc.a
	$(PORT_LINK) $(PORT_CFLAGS) -DDMG_CLOCK_FREQ_INT=4194304 -o $@ $(filter %.c %.a,$^)

build/figlet.elf: $(wildcard tools/figlet/*.c tools/figlet/*.h) $(C_RT_DIR)/libc.a
	$(PORT_LINK) $(PORT_CFLAGS) -w -Itools/figlet -include tools/figlet/bunix.h -DDEFAULTFONTDIR='"/mnt/apps/figlet"' \
		-DDEFAULTFONTFILE='"standard"' \
		-o $@ $(filter %.c %.a,$^)

build/sl.elf: tools/sl/sl.c tools/sl/sl.h tools/sl/curses.h $(C_RT_DIR)/libc.a
	$(PORT_LINK) $(PORT_CFLAGS) -Itools/sl -o $@ $(filter %.c %.a,$^)

build/zork.elf: STORY = /mnt/apps/zork/zork1.z3
build/zork2.elf: STORY = /mnt/apps/zork2/zork2.z3
build/zork3.elf: STORY = /mnt/apps/zork3/zork3.z3

build/zork.elf build/zork2.elf build/zork3.elf: tools/zork/bunix.c $(wildcard tools/zork/common/*.[ch] tools/zork/dumb/*.[ch]) $(C_RT_DIR)/libc.a
	$(PORT_LINK) $(PORT_CFLAGS) -w -include string.h -Dmain=frotz_main \
		-DSTORY='"$(STORY)"' \
		-o $@ $(filter %.c %.a,$^)

build/quake/%.o: tools/quake/src/%.c $(wildcard tools/quake/src/*.h) $(C_RT_DIR)/libc.a
	@mkdir -p build/quake
	$(CC) $(PORT_CFLAGS) -std=gnu99 -fcommon -w -c $< -o $@

build/quake.elf: $(wildcard tools/quake/*.c) $(patsubst tools/quake/src/%.c,build/quake/%.o,$(wildcard tools/quake/src/*.c)) $(C_RT_DIR)/libc.a
	$(PORT_LINK) $(PORT_CFLAGS) -std=gnu99 -fcommon -w -Itools/quake/src \
		-o $@ $(filter %.c %.o %.a,$^)

build/js.elf: tools/js/bunix.c tools/js/duktape.c $(wildcard tools/js/*.h) $(C_RT_DIR)/libc.a
	$(PORT_LINK) $(PORT_CFLAGS) -U__unix -U__unix__ -Uunix -U__linux \
		-U__linux__ -Ulinux -o $@ $(filter %.c %.a,$^)

build/nes.elf: tools/nes/bunix.c tools/nes/sound.c tools/nes/sound.h tools/nes/agnes.c tools/nes/agnes.h $(C_RT_DIR)/libc.a
	$(PORT_LINK) $(PORT_CFLAGS) -o $@ $(filter %.c %.a,$^)

build/bzip2.elf: $(wildcard tools/bzip2/*.c tools/bzip2/*.h) $(C_RT_DIR)/libc.a
	$(PORT_LINK) $(PORT_CFLAGS) -w -Itools/bzip2 -include tools/bzip2/bunix.h \
		-o $@ $(filter %.c %.a,$^)

PKG_REPO = build/repo
PACKAGES = doom quake lua js sqlite bzip2 gameboy nes figlet sl zork zork2 \
	zork3 $(PUZZLES)

packages: $(addprefix package-,$(PACKAGES))

package-doom: build/doom.elf tools/doom/doom1.wad packages/doom tools/mkpkg.py
	$(PYTHON) tools/mkpkg.py $(PKG_REPO) packages/doom \
		executable.elf=build/doom.elf \
		LICENSE=$(DOOM_DIR)/LICENSE \
		LICENSE.opl3=tools/doom/nuked-opl3/LICENSE \
		doom1.wad=tools/doom/doom1.wad

package-lua: build/lua.elf packages/lua tools/mkpkg.py
	$(PYTHON) tools/mkpkg.py $(PKG_REPO) packages/lua \
		executable.elf=build/lua.elf LICENSE=tools/lua/LICENSE

package-sqlite: build/sqlite.elf packages/sqlite tools/mkpkg.py
	$(PYTHON) tools/mkpkg.py $(PKG_REPO) packages/sqlite \
		executable.elf=build/sqlite.elf

package-gameboy: build/gameboy.elf packages/gameboy tools/mkpkg.py
	$(PYTHON) tools/mkpkg.py $(PKG_REPO) packages/gameboy \
		executable.elf=build/gameboy.elf tobu.gb=tools/gameboy/tobu.gb \
		LICENSE=tools/gameboy/LICENSE LICENSE.tobu=tools/gameboy/LICENSE.tobu

package-figlet: build/figlet.elf packages/figlet tools/mkpkg.py
	$(PYTHON) tools/mkpkg.py $(PKG_REPO) packages/figlet \
		executable.elf=build/figlet.elf LICENSE=tools/figlet/LICENSE \
		$(foreach f,$(wildcard tools/figlet/fonts/*.flf),$(notdir $f)=$f)

package-sl: build/sl.elf packages/sl tools/mkpkg.py
	$(PYTHON) tools/mkpkg.py $(PKG_REPO) packages/sl \
		executable.elf=build/sl.elf LICENSE=tools/sl/LICENSE

package-zork: build/zork.elf packages/zork tools/mkpkg.py
	$(PYTHON) tools/mkpkg.py $(PKG_REPO) packages/zork \
		executable.elf=build/zork.elf zork1.z3=tools/zork/zork1.z3 \
		LICENSE=tools/zork/LICENSE LICENSE.zork1=tools/zork/LICENSE.zork1

package-zork2 package-zork3: package-%: build/%.elf packages/% tools/mkpkg.py
	$(PYTHON) tools/mkpkg.py $(PKG_REPO) packages/$* \
		executable.elf=$< $*.z3=tools/zork/$*.z3 \
		LICENSE=tools/zork/LICENSE LICENSE.$*=tools/zork/LICENSE.zork1

package-quake: build/quake.elf packages/quake tools/mkpkg.py
	$(PYTHON) tools/mkpkg.py $(PKG_REPO) packages/quake \
		executable.elf=build/quake.elf \
		$(foreach f,pak0.pak pak1.pak demo1.dem demo2.dem demo3.dem autoexec.cfg \
		LICENSE LICENSE.librequake CREDITS,$f=tools/quake/$f)

package-nes: build/nes.elf packages/nes tools/mkpkg.py
	$(PYTHON) tools/mkpkg.py $(PKG_REPO) packages/nes \
		executable.elf=build/nes.elf falling.nes=tools/nes/falling.nes \
		LICENSE=tools/nes/LICENSE LICENSE.falling=tools/nes/LICENSE.falling

package-js package-bzip2: package-%: build/%.elf packages/% tools/mkpkg.py
	$(PYTHON) tools/mkpkg.py $(PKG_REPO) packages/$* \
		executable.elf=$< LICENSE=tools/$*/LICENSE

$(addprefix package-,$(PUZZLES)): package-%: build/puzzles/%.elf packages/% tools/mkpkg.py
	$(PYTHON) tools/mkpkg.py $(PKG_REPO) packages/$* \
		executable.elf=$< LICENSE=tools/puzzles/LICENSE

# One blob of program bytes end to end, with a table of offsets.
build/progs.bin: $(PROG_BINS) Makefile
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

# One audio backend feeds the PC speaker and sb16; QEMU needs gtk and pa.
run: bunix.bin
	GDK_BACKEND=x11 $(QEMU) -m 256 -cpu max -kernel bunix.bin -display gtk,grab-on-hover=on -serial stdio \
	       -netdev user,id=net0 -device e1000,netdev=net0 \
	       -audiodev pa,id=snd0 \
	       -device sb16,audiodev=snd0 -M accel=$(QEMU_ACCEL),pcspk-audiodev=snd0

run-nographic: bunix.bin
	$(QEMU) -m 256 -cpu max -kernel bunix.bin -display none -serial stdio \
	       -netdev user,id=net0 -device e1000,netdev=net0 \
	       -audiodev pa,id=snd0 \
	       -device sb16,audiodev=snd0 -M accel=$(QEMU_ACCEL),pcspk-audiodev=snd0

# WAV backend for checking sound without listening.
run-wav: bunix.bin
	GDK_BACKEND=x11 $(QEMU) -m 256 -cpu max -kernel bunix.bin -display gtk,grab-on-hover=on -serial stdio \
	       -netdev user,id=net0 -device e1000,netdev=net0 \
	       -audiodev wav,id=snd0,path=/tmp/bunix.wav \
	       -device sb16,audiodev=snd0 -M accel=$(QEMU_ACCEL),pcspk-audiodev=snd0

# Boots the built image with disks under tests/work; no test hooks in the kernel.
test: bunix.bin packages
	$(PYTHON) tests/run.py --kernel bunix.bin --qemu "$(QEMU)" \
		--qemu-img "$(QEMU_IMG)" --display none

test-quick: bunix.bin packages
	$(PYTHON) tests/run.py --kernel bunix.bin --qemu "$(QEMU)" \
		--qemu-img "$(QEMU_IMG)" --display none --quick

test-list:
	$(PYTHON) tests/run.py --list

clean:
	rm -rf bunix bunix.bin build user/blob.ha user/progs.ha user/progs.s \
	user/bootsec.ha user/csrc.ha \
	user/cacert.ha user/cacert.s userland/tls/bearssl.o userland/image/stb.o

.PHONY: all packages $(addprefix package-,$(PACKAGES)) run run-nographic run-wav test test-quick test-list clean
