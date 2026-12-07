#!/usr/bin/env python3
"""Fetch only Godot 4.7.2 Web (nothreads release) export templates via HTTP Range requests."""

import io
import os
import sys
import urllib.request
import zipfile

TEMPLATE_URL = (
    "https://github.com/godotengine/godot-builds/releases/download/"
    "4.7.2-stable/Godot_v4.7.2-stable_export_templates.tpz"
)

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
WORKER_DEMO_DIR = os.path.dirname(SCRIPT_DIR)
REPO_DIR = os.path.dirname(WORKER_DEMO_DIR)
TARGET_DIR = os.path.join(
    REPO_DIR, "bin", "editor_data", "export_templates", "4.7.2.stable"
)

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
    os.makedirs(TARGET_DIR, exist_ok=True)
    web_tpl = os.path.join(TARGET_DIR, "web_nothreads_release.zip")
    ver_txt = os.path.join(TARGET_DIR, "version.txt")

    if (
        os.path.isfile(web_tpl)
        and os.path.getsize(web_tpl) > 0
        and os.path.isfile(ver_txt)
        and os.path.getsize(ver_txt) > 0
    ):
        print(f"[fetch-web-template] Already cached at {TARGET_DIR}")
        return 0

    print(f"[fetch-web-template] Resolving {TEMPLATE_URL} ...")
    head_req = urllib.request.Request(TEMPLATE_URL, method="HEAD")
    with urllib.request.urlopen(head_req) as resp:
        final_url = resp.geturl()
        content_len = resp.headers.get("Content-Length")
        if not content_len:
            raise RuntimeError("Server did not return Content-Length for template archive")
        total_size = int(content_len)

    print(f"[fetch-web-template] Remote archive size: {total_size / (1024 * 1024):.1f} MiB (using HTTP Range)")
    range_reader = io.BufferedReader(HttpRangeFile(final_url, total_size), buffer_size=262144)

    with zipfile.ZipFile(range_reader) as zf:
        names = set(zf.namelist())
        for src_name, dst_name in NEEDED_ENTRIES.items():
            if src_name not in names:
                raise RuntimeError(f"Missing expected entry {src_name} in template archive")
            info = zf.getinfo(src_name)
            dst_path = os.path.join(TARGET_DIR, dst_name)
            tmp_path = dst_path + ".tmp"
            print(
                f"[fetch-web-template] Downloading {dst_name} "
                f"({info.compress_size / (1024 * 1024):.2f} MiB compressed)..."
            )
            with zf.open(src_name, "r") as src_fp, open(tmp_path, "wb") as out_fp:
                while True:
                    chunk = src_fp.read(262144)
                    if not chunk:
                        break
                    out_fp.write(chunk)
            os.replace(tmp_path, dst_path)

    print(f"[fetch-web-template] Done -> {TARGET_DIR}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
