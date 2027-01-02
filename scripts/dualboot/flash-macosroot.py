#!/usr/bin/env python3
# SPDX-License-Identifier: BSD-2-Clause-Patent
"""Safely flash a SHNGROOT macosroot.img to an SM-X800 block device from TWRP.

Uses chunked `adb push` -> `/tmp/mr_chunk.bin` with per-chunk SHA-256 verification
and `dd bs=1048576 conv=fsync`, avoiding `adb exec-in` stream corruption on
4K-sector UFS block devices under TWRP toybox.
"""
import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import time

DEVICE_TMP = "/tmp/mr_chunk.bin"
MIB = 1024 * 1024


def run(cmd, check=True, timeout=600):
    res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=timeout)
    if check and res.returncode != 0:
        raise RuntimeError(
            f"Command failed ({res.returncode}): {cmd}\nstdout: {res.stdout}\nstderr: {res.stderr}"
        )
    return res


def choose_host_tmp(img_path, chunk_mib):
    min_free = (chunk_mib + 512) * MIB
    try:
        if shutil.disk_usage("/tmp").free >= min_free:
            return "/tmp/mr_host_chunk.bin"
    except OSError:
        pass
    return os.path.join(os.path.dirname(os.path.abspath(img_path)), ".mr_host_chunk.bin")


def file_slice_sha256(path, offset, length):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        f.seek(offset)
        rem = length
        while rem > 0:
            buf = f.read(min(MIB, rem))
            if not buf:
                raise RuntimeError(f"Unexpected EOF reading {path} at {offset}")
            h.update(buf)
            rem -= len(buf)
    return h.hexdigest()


def parse_args():
    p = argparse.ArgumentParser(
        description="Flash macosroot.img to the tablet via chunked, SHA-256-verified adb push from TWRP."
    )
    p.add_argument("image", help="Path to macosroot.img (must be MiB-aligned)")
    p.add_argument(
        "--target",
        default="/dev/block/by-name/macosroot",
        help="Target block device path on device (default: /dev/block/by-name/macosroot)",
    )
    p.add_argument(
        "--chunk-mib",
        type=int,
        default=512,
        help="Chunk size in MiB (default: 512)",
    )
    p.add_argument(
        "--retries",
        type=int,
        default=2,
        help="Retries per chunk on transfer/SHA mismatch (default: 2)",
    )
    return p.parse_args()


def main():
    args = parse_args()
    img_path = args.image
    target = args.target
    if args.chunk_mib <= 0:
        print("ERROR: --chunk-mib must be > 0", file=sys.stderr)
        sys.exit(1)
    if args.retries < 0:
        print("ERROR: --retries must be >= 0", file=sys.stderr)
        sys.exit(1)
    chunk_size = args.chunk_mib * MIB

    if not os.path.isfile(img_path):
        print(f"ERROR: image not found: {img_path}", file=sys.stderr)
        sys.exit(1)

    img_size = os.path.getsize(img_path)
    if img_size <= 0 or img_size % MIB != 0:
        print(f"ERROR: image size ({img_size} bytes) must be non-zero and MiB-aligned", file=sys.stderr)
        sys.exit(1)
    total_mib = img_size // MIB

    state = run(["adb", "get-state"]).stdout.strip()
    if state != "recovery":
        print(f"ERROR: expected adb state 'recovery', got '{state}'", file=sys.stderr)
        sys.exit(1)

    part_bytes_str = run(["adb", "shell", f"blockdev --getsize64 {target}"]).stdout.strip()
    try:
        part_bytes = int(part_bytes_str)
    except ValueError:
        print(f"ERROR: could not read size of {target}: '{part_bytes_str}'", file=sys.stderr)
        sys.exit(1)
    if part_bytes < img_size:
        print(f"ERROR: target {target} ({part_bytes} B) is smaller than image ({img_size} B)", file=sys.stderr)
        sys.exit(1)

    run(["adb", "shell", f"rm -f {DEVICE_TMP}"])
    total_chunks = (img_size + chunk_size - 1) // chunk_size
    host_tmp = choose_host_tmp(img_path, args.chunk_mib)

    print(f"Image:  {img_path} ({img_size} bytes, {total_mib} MiB)")
    print(f"Target: {target} ({part_bytes} bytes)")
    print(f"Chunks: {total_chunks} (max {args.chunk_mib} MiB each), host temp: {host_tmp}", flush=True)

    t0 = time.monotonic()
    bytes_written = 0

    try:
        with open(img_path, "rb") as src:
            for idx in range(total_chunks):
                off_bytes = idx * chunk_size
                off_mib = off_bytes // MIB
                expected_len = min(chunk_size, img_size - off_bytes)
                if expected_len % MIB != 0:
                    raise RuntimeError(f"Chunk {idx} length {expected_len} is not MiB-aligned")

                h = hashlib.sha256()
                rem = expected_len
                with open(host_tmp, "wb") as dst:
                    while rem > 0:
                        buf = src.read(min(8 * MIB, rem))
                        if not buf:
                            raise RuntimeError(f"Unexpected EOF at chunk {idx}")
                        dst.write(buf)
                        h.update(buf)
                        rem -= len(buf)

                host_sha = h.hexdigest()
                chunk_mib = expected_len // MIB
                tc = time.monotonic()

                ok = False
                for attempt in range(args.retries + 1):
                    try:
                        run(["adb", "push", host_tmp, DEVICE_TMP], timeout=300)
                        sha_res = run(["adb", "shell", f"sha256sum {DEVICE_TMP}"], timeout=120)
                        dev_sha = sha_res.stdout.strip().split()[0] if sha_res.stdout.strip() else ""
                        if dev_sha != host_sha:
                            print(
                                f"  [chunk {idx + 1}/{total_chunks}] attempt {attempt + 1} SHA mismatch: "
                                f"dev={dev_sha} host={host_sha}",
                                flush=True,
                            )
                            run(["adb", "shell", f"rm -f {DEVICE_TMP}"], check=False)
                            continue
                        ok = True
                        break
                    except Exception as exc:
                        print(f"  [chunk {idx + 1}/{total_chunks}] attempt {attempt + 1} error: {exc}", flush=True)
                        run(["adb", "shell", f"rm -f {DEVICE_TMP}"], check=False)

                if not ok:
                    raise RuntimeError(
                        f"Failed to push/verify chunk {idx + 1}/{total_chunks} after {args.retries + 1} attempts"
                    )

                dd_cmd = (
                    f"dd if={DEVICE_TMP} of={target} bs=1048576 seek={off_mib} conv=fsync "
                    f"&& rm -f {DEVICE_TMP}"
                )
                run(["adb", "shell", dd_cmd], timeout=300)

                bytes_written += expected_len
                elapsed = time.monotonic() - t0
                rate = (bytes_written / MIB) / elapsed if elapsed > 0 else 0.0
                eta = ((img_size - bytes_written) / MIB) / rate if rate > 0 else 0.0
                print(
                    f"[{idx + 1:2d}/{total_chunks}] off={off_mib:5d} MiB len={chunk_mib:3d} MiB "
                    f"sha256={host_sha[:12]}... OK ({time.monotonic() - tc:.1f}s, avg {rate:.1f} MiB/s, ETA {eta:.0f}s)",
                    flush=True,
                )
    finally:
        if os.path.exists(host_tmp):
            os.remove(host_tmp)

    print("Syncing device...", flush=True)
    run(["adb", "shell", "sync"], timeout=120)

    print("Running readback SHA-256 verification on device...", flush=True)
    checks = [
        ("block0 (4 KiB)", 0, 4096, "bs=4096 count=1"),
        ("tail (1 MiB)", (total_mib - 1) * MIB, MIB, f"bs=1048576 skip={total_mib - 1} count=1"),
    ]
    all_ok = True
    for name, off, length, dd_args in checks:
        exp_sha = file_slice_sha256(img_path, off, length)
        res = run(["adb", "shell", f"dd if={target} {dd_args} 2>/dev/null | sha256sum"], timeout=120)
        act_sha = res.stdout.strip().split()[0] if res.stdout.strip() else ""
        status = "OK" if act_sha == exp_sha else "MISMATCH"
        print(f"  {name:16s}: {act_sha} ({status})", flush=True)
        if act_sha != exp_sha:
            all_ok = False

    if not all_ok:
        print("ERROR: readback SHA-256 verification FAILED! Do NOT reboot.", file=sys.stderr, flush=True)
        sys.exit(2)

    print(f"ALL DONE in {time.monotonic() - t0:.1f}s — chunk and readback checks PASSED.", flush=True)


if __name__ == "__main__":
    main()
