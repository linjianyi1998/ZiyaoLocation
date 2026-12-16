#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
知遥定位 · 零依赖 .deb 打包脚本（rootless / iphoneos-arm64）

不依赖 dpkg-deb：直接按 Debian 2.0 (ar) 格式写出 deb：
    !<arch>
    debian-binary      "2.0\\n"
    control.tar.gz     ./control
    data.tar.gz        ./var/jb/Library/TweakInject/{ZiyaoLocation.dylib,ZiyaoLocation.plist}

用法: python3 scripts/make_deb.py <pkg_dir> <out.deb>
  <pkg_dir> 内需有 DEBIAN/control，以及待打包的 var/... 文件
"""

import io
import os
import sys
import tarfile
import time


def _norm(base_dir, skip_top=()):
    """收集 base_dir 下所有条目（跳过 skip_top 顶级目录），返回 [(full, rel)] 并排序。"""
    entries = []
    for root, dirs, files in os.walk(base_dir):
        rel_root = os.path.relpath(root, base_dir).replace(os.sep, "/")
        if rel_root == ".":
            dirs[:] = [d for d in dirs if d not in skip_top]
        dirs.sort()
        for name in dirs + sorted(files):
            full = os.path.join(root, name)
            rel = os.path.relpath(full, base_dir).replace(os.sep, "/")
            if rel.split("/")[0] in skip_top:
                continue
            entries.append((full, rel))
    entries.sort(key=lambda item: item[1])
    return entries


def _add_entries(tar, entries, now):
    for full, rel in entries:
        info = tar.gettarinfo(full, arcname="./" + rel)
        info.uid = 0
        info.gid = 0
        info.uname = "root"
        info.gname = "wheel"
        info.mtime = now
        if info.isdir():
            info.mode = 0o755
            tar.addfile(info)
        else:
            info.mode = 0o755 if rel.endswith(".dylib") else 0o644
            with open(full, "rb") as handle:
                tar.addfile(info, handle)


def _tar_gz(entries, now):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:gz", format=tarfile.GNU_FORMAT) as tar:
        _add_entries(tar, entries, now)
    return buf.getvalue()


def _ar_member(name, data, mtime):
    header = "%-16s%-12d%-6d%-6d%-8s%-10d`\n" % (name, mtime, 0, 0, "100644", len(data))
    body = data if len(data) % 2 == 0 else data + b"\n"
    return header.encode("ascii") + body


def main():
    if len(sys.argv) != 3:
        print("usage: make_deb.py <pkg_dir> <out.deb>", file=sys.stderr)
        return 2
    pkg_dir = os.path.abspath(sys.argv[1])
    out_path = os.path.abspath(sys.argv[2])
    now = int(time.time())

    control_src = os.path.join(pkg_dir, "DEBIAN", "control")
    if not os.path.isfile(control_src):
        print("missing control file: " + control_src, file=sys.stderr)
        return 1

    control_tgz = _tar_gz([(control_src, "control")], now)

    data_buf = io.BytesIO()
    with tarfile.open(fileobj=data_buf, mode="w:gz", format=tarfile.GNU_FORMAT) as tar:
        _add_entries(tar, _norm(pkg_dir, skip_top=("DEBIAN",)), now)
    data_tgz = data_buf.getvalue()

    with open(out_path, "wb") as out:
        out.write(b"!<arch>\n")
        out.write(_ar_member("debian-binary", b"2.0\n", now))
        out.write(_ar_member("control.tar.gz", control_tgz, now))
        out.write(_ar_member("data.tar.gz", data_tgz, now))

    print("deb written: %s (%d bytes)" % (out_path, os.path.getsize(out_path)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
