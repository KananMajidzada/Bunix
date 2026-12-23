#!/usr/bin/env python3
import hashlib
import os
import re
import shutil
import sys


def fields(path):
    with open(path) as f:
        return dict(line.rstrip("\n").split(" ", 1) for line in f if line.strip())


def abi():
    with open("userland/rt/sys.ha") as f:
        return re.search(r"def ABI: u64 = (\d+);", f.read()).group(1)


def package(repo, spec, files):
    info = fields(spec)
    out = os.path.join(repo, "packages", info["name"], info["version"])
    os.makedirs(out, exist_ok=True)
    lines = ["name " + info["name"], "version " + info["version"],
             "arch x86_64", "abi " + abi(), "exec executable.elf"]
    lines += [k + " " + info[k] for k in ("needs", "about") if k in info]
    for name, src in files:
        with open(src, "rb") as f:
            data = f.read()
        shutil.copyfile(src, os.path.join(out, name))
        lines.append("file %s %d %s" % (name, len(data),
                                        hashlib.sha256(data).hexdigest()))
    with open(os.path.join(out, "manifest"), "w") as f:
        f.write("\n".join(lines) + "\n")


def index(repo):
    rows = []
    for root, dirs, files in os.walk(os.path.join(repo, "packages")):
        dirs.sort()
        if "manifest" in files:
            info = {}
            with open(os.path.join(root, "manifest")) as f:
                for line in f:
                    key, _, value = line.rstrip("\n").partition(" ")
                    info.setdefault(key, value)
            rows.append("%s %s %s" % (info["name"], info["version"],
                                      info.get("about", "")))
    with open(os.path.join(repo, "index"), "w") as f:
        f.write("\n".join(sorted(rows)) + "\n")


def main():
    if len(sys.argv) < 4:
        sys.exit("usage: mkpkg.py <repo> <spec> <name=file>...")
    package(sys.argv[1], sys.argv[2],
            [a.split("=", 1) for a in sys.argv[3:]])
    index(sys.argv[1])


if __name__ == "__main__":
    main()
