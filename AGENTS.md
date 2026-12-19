<!-- I make this file for contributors who gone work with ai -->


# Bunix

## Standing rule: everything is a file

Settings and services are exposed as files, never only as compile-time
constants or hidden state: configuration is `/dev/cfg` (and `/bunix.cfg`
on disk, same `key=value` format), network config is `/dev/netcfg`,
status is `/dev/netinfo` and `/proc/*`. New settings belong in
`sys/config.ha`'s parser and automatically appear in `/dev/cfg`.

## Build and test

- `make -j4` — full build (`bunix.bin`).
- `python3 tests/run.py --case net --case shell` — network/shell cases.
- `BUNIX_DISPLAY=none BUNIX_AUDIO=none make test-quick` — full quick suite.

## Conventions

- x86-64 only; Hare kernel + assembly boot; C runtime in `userland/rt`.
- Socket ABI is host-order (`sin_port`/`s_addr`); `htons` etc. are identity.
- The built ELF `userland/main` is a stray untracked artifact: never commit
  it (exclude with `':!userland/main'`).
- Minimal commit messages. Do not push without explicit user approval.
- Devices/services live under `/dev/` and `/proc/` (see `fs/fs.ha`).
