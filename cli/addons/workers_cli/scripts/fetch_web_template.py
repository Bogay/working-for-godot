#!/usr/bin/env python3
"""Fetch only Godot Web (nothreads release) export templates via HTTP Range requests."""

import argparse
import io
import os
import sys
import urllib.request
import zipfile

NEEDED_ENTRIES = {
    "templates/version.txt": "version.txt",
    "templates/web_nothreads_release.zip": "web_nothreads_release.zip",
}


class HttpRangeFile(io.RawIOBase):
    def __init__(self, url: str, total_size: int) -> None:
        self.url = url
        self.total_size = total_size
        self.pos = 0

    def seekable(self) -> bool:
        return True

    def readable(self) -> bool:
        return True

    def seek(self, offset: int, whence: int = io.SEEK_SET) -> int:
        if whence == io.SEEK_SET:
            self.pos = offset
        elif whence == io.SEEK_CUR:
            self.pos += offset
        elif whence == io.SEEK_END:
            self.pos = self.total_size + offset
        else:
            raise ValueError(f"Unsupported whence: {whence}")
        if self.pos < 0:
            self.pos = 0
        return self.pos

    def tell(self) -> int:
        return self.pos

    def readinto(self, buf: bytearray) -> int:
        if self.pos >= self.total_size:
            return 0
        end = min(self.total_size - 1, self.pos + len(buf) - 1)
        req = urllib.request.Request(
            self.url, headers={"Range": f"bytes={self.pos}-{end}"}
        )
        with urllib.request.urlopen(req) as resp:
            if resp.status not in (200, 206):
                raise RuntimeError(f"Unexpected HTTP status {resp.status} for Range read")
            data = resp.read()
        n = len(data)
        buf[:n] = data
        self.pos += n
        return n


def main() -> int:
    parser = argparse.ArgumentParser(description="Fetch Godot Web export template via HTTP Range")
    parser.add_argument("--version", default="4.7.2-stable", help="Godot release tag (e.g. 4.7.2-stable)")
    parser.add_argument("--target-dir", required=True, help="Directory to write web_nothreads_release.zip")
    args = parser.parse_args()

    target_dir = os.path.abspath(args.target_dir)
    os.makedirs(target_dir, exist_ok=True)
    web_tpl = os.path.join(target_dir, "web_nothreads_release.zip")
    ver_txt = os.path.join(target_dir, "version.txt")

    if (
        os.path.isfile(web_tpl)
        and os.path.getsize(web_tpl) > 0
        and os.path.isfile(ver_txt)
        and os.path.getsize(ver_txt) > 0
    ):
        print(f"[wfg fetch-template] Already cached at {target_dir}")
        return 0

    template_url = (
        f"https://github.com/godotengine/godot-builds/releases/download/"
        f"{args.version}/Godot_v{args.version}_export_templates.tpz"
    )
    print(f"[wfg fetch-template] Resolving {template_url} ...")
    head_req = urllib.request.Request(template_url, method="HEAD")
    with urllib.request.urlopen(head_req) as resp:
        final_url = resp.geturl()
        content_len = resp.headers.get("Content-Length")
        if not content_len:
            raise RuntimeError("Server did not return Content-Length for template archive")
        total_size = int(content_len)

    print(f"[wfg fetch-template] Remote archive size: {total_size / (1024 * 1024):.1f} MiB (using HTTP Range)")
    range_reader = io.BufferedReader(HttpRangeFile(final_url, total_size), buffer_size=262144)

    with zipfile.ZipFile(range_reader) as zf:
        names = set(zf.namelist())
        for src_name, dst_name in NEEDED_ENTRIES.items():
            if src_name not in names:
                raise RuntimeError(f"Missing expected entry {src_name} in template archive")
            info = zf.getinfo(src_name)
            dst_path = os.path.join(target_dir, dst_name)
            tmp_path = dst_path + ".tmp"
            print(
                f"[wfg fetch-template] Downloading {dst_name} "
                f"({info.compress_size / (1024 * 1024):.2f} MiB compressed)..."
            )
            with zf.open(src_name, "r") as src_fp, open(tmp_path, "wb") as out_fp:
                while True:
                    chunk = src_fp.read(262144)
                    if not chunk:
                        break
                    out_fp.write(chunk)
            os.replace(tmp_path, dst_path)

    print(f"[wfg fetch-template] Done -> {target_dir}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
