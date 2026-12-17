#!/usr/bin/env python3
"""Stage a KSF into a Kyaotik NVMe model slot over UDP :9999, then hot-load it. No reboot.
  python tools/stage_ksf_udp.py <file.ksf> --node <node-ip> --slot 3 --name LFM2.5-8B-A1B --quant Q4_K_M --arch lfm2moe [--no-load]
Works on both NIC paths (native Realtek: the network core steers UDP :9999 to the stager while it runs).
HTTP staging (POST /api/models/stage) is an alternative that needs no extra tool.
Set KAOS_TOKEN if you enrolled an agent token (sent as "Authorization: Bearer <token>").
POST /api/models/udp_stage (it blocks while the node receives) runs in a thread while udp_blast_model
streams the file; POST /api/v1/models/load {slot} then hot-loads it. Slot 1 is tier-2 Reese and holds 1 GiB.
Refuses to load unless the node answered STAGED and the blaster got its final ALL_DONE."""
import argparse
import json
import os
import sys
import tempfile
import threading
import time
import urllib.request
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from udp_blast_model import blast_model  # noqa: E402

SLOT_BYTES = {0: 1 << 30, 1: 1 << 30}  # storage.zig: slots 0-1 are 1 GiB, 2-7 are 32 GiB
COPY_PIECE = 64 << 20
HEADERS = {"Content-Type": "application/json"}
if os.environ.get("KAOS_TOKEN"):
    HEADERS["Authorization"] = "Bearer " + os.environ["KAOS_TOKEN"]


def post(url: str, body: dict, timeout: float) -> tuple[int, str]:
    req = urllib.request.Request(url, data=json.dumps(body).encode(), method="POST",
                                 headers=HEADERS)
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.status, r.read().decode()


def iter_segments(total: int, seg_bytes: int) -> list[tuple[int, int, bool]]:
    if total <= 0 or seg_bytes <= 0 or seg_bytes % 4096 != 0:
        raise ValueError(f"invalid total={total} or seg_bytes={seg_bytes}")
    return [(off, min(seg_bytes, total - off), off + min(seg_bytes, total - off) == total)
            for off in range(0, total, seg_bytes)]


def copy_segment_to_temp(src_path: str, offset: int, length: int) -> tuple[str, int]:
    fd, temp_path = tempfile.mkstemp(prefix="kaos_seg_", suffix=".bin")
    crc = 0
    try:
        with os.fdopen(fd, "wb") as dst, open(src_path, "rb") as src:
            src.seek(offset)
            rem = length
            while rem > 0:
                chunk = src.read(min(COPY_PIECE, rem))
                if not chunk:
                    raise IOError(f"short read at offset {offset + length - rem}")
                crc = zlib.crc32(chunk, crc)
                dst.write(chunk)
                rem -= len(chunk)
    except Exception:
        if os.path.exists(temp_path):
            os.remove(temp_path)
        raise
    return temp_path, crc & 0xFFFFFFFF


def selftest() -> int:
    segs_26g = iter_segments(26_878_831_200, 4096 << 20)
    assert len(segs_26g) == 7 and sum(s[1] for s in segs_26g) == 26_878_831_200
    assert all(s[0] % 4096 == 0 for s in segs_26g) and [s[2] for s in segs_26g] == [False] * 6 + [True]
    raw = bytes((i * 131 + 17) & 0xFF for i in range(10000))
    fd, src_path = tempfile.mkstemp(prefix="kaos_selftest_", suffix=".bin")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(raw)
        segs = iter_segments(len(raw), 4096)
        assert segs == [(0, 4096, False), (4096, 4096, False), (8192, 1808, True)]
        for off, length, _ in segs:
            tp = ""
            try:
                tp, crc = copy_segment_to_temp(src_path, off, length)
                assert os.path.getsize(tp) == length
                assert crc == (zlib.crc32(raw[off:off + length]) & 0xFFFFFFFF)
                with open(tp, "rb") as tf:
                    assert tf.read() == raw[off:off + length]
            finally:
                if tp and os.path.exists(tp):
                    os.remove(tp)
            assert not os.path.exists(tp)
    finally:
        if os.path.exists(src_path):
            os.remove(src_path)
    print("[selftest] ok")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="Stage a KSF into an NVMe slot over UDP :9999 (or use HTTP staging: "
                                 "POST /api/models/stage).")
    ap.add_argument("ksf", nargs="?")
    ap.add_argument("--slot", type=int)
    ap.add_argument("--name")
    ap.add_argument("--quant")
    ap.add_argument("--role", default="tactical")
    ap.add_argument("--node", help="node IP (required)")
    ap.add_argument("--bind", default="0.0.0.0", help="local address to send from")
    ap.add_argument("--rate", type=float, default=35.0, help="MB/s (35 is what Antigravity's last stage used)")
    ap.add_argument("--arch", default="lfm2")
    ap.add_argument("--crc-block-kb", type=int, default=16384)
    ap.add_argument("--crc-from-mb", type=int, default=0)
    ap.add_argument("--segment-mb", type=int, default=0, help="segment size in MiB (0 = single-shot)")
    ap.add_argument("--start-mb", type=int, default=0, help="skip segments before this MiB offset (resume)")
    ap.add_argument("--out", help="write the STAGED JSON here")
    ap.add_argument("--no-load", action="store_true")
    ap.add_argument("--selftest", action="store_true")
    a = ap.parse_args()
    if a.selftest:
        return selftest()
    if not a.ksf or not a.node or a.slot is None or not a.name or not a.quant:
        ap.error("the following arguments are required: ksf, --node, --slot, --name, --quant")
    print("[stage] note: if the handshake times out, try HTTP staging: POST /api/models/stage.")

    size = os.path.getsize(a.ksf)
    cap = SLOT_BYTES.get(a.slot, 32 << 30) - 512  # one header sector precedes the data
    if size > cap:
        sys.exit(f"{size} bytes does not fit slot {a.slot} ({cap} usable bytes)")
    base = f"http://{a.node}:8080"
    if a.segment_mb > 0:
        for offset, seg_len, is_last in iter_segments(size, a.segment_mb << 20):
            if offset < (a.start_mb << 20):
                continue
            t0 = time.time()
            temp_path = ""
            local_crc = 0
            streamed = False
            result: dict = {}
            try:
                temp_path, local_crc = copy_segment_to_temp(a.ksf, offset, seg_len)

                def stage_seg(off: int = offset, slen: int = seg_len) -> None:
                    try:
                        result["r"] = post(f"{base}/api/models/udp_stage", {
                            "slot": a.slot, "name": a.name, "role": a.role,
                            "arch": a.arch, "quant": a.quant, "size": slen,
                            "offset": off, "total": size,
                            "crc_block_kb": a.crc_block_kb, "crc_from_mb": a.crc_from_mb,
                        }, 1200)
                    except Exception as e:  # noqa: BLE001
                        result["r"] = (0, f"{type(e).__name__}: {e}")

                t = threading.Thread(target=stage_seg)
                t.start()
                time.sleep(1.0)
                streamed = blast_model(temp_path, a.node, 9999, a.bind, a.rate, 10000)
                t.join(timeout=1200)
            except Exception as e:  # noqa: BLE001
                result["r"] = (0, f"{type(e).__name__}: {e}")
            finally:
                if temp_path and os.path.exists(temp_path):
                    os.remove(temp_path)
            status, body = result.get("r", (0, "no response"))
            if is_last and a.out:
                open(a.out, "w").write(body)
            try:
                rep = json.loads(body) if status == 200 else {}
            except Exception:  # noqa: BLE001
                rep = {}
            want_status = "STAGED" if is_last else "SEGMENT"
            crc_val = rep.get("crc")
            nv_crc_val = rep.get("nv_crc")
            if (not streamed or status != 200 or rep.get("status") != want_status
                    or crc_val != (local_crc & 0xFFFFFFFF) or nv_crc_val != crc_val):
                print(f"[stage] FAILED at offset {offset}: streamed={streamed} HTTP {status} {body[:400]}")
                return 1
            dt = max(time.time() - t0, 1e-6)
            mbs = (seg_len / (1024 * 1024)) / dt
            print(f"[stage] offset={offset} length={seg_len} {mbs:.2f} MB/s crc ok")
        if a.no_load:
            return 0
        status, body = post(f"{base}/api/v1/models/load", {"slot": str(a.slot)}, 300)
        print(f"[load] HTTP {status}: {body}")
        return 0 if status == 200 else 1

    result = {}

    def stage() -> None:
        try:
            result["r"] = post(f"{base}/api/models/udp_stage", {"slot": a.slot, "name": a.name, "role": a.role,
                                                                "arch": a.arch, "quant": a.quant, "size": size,
                                                                "crc_block_kb": a.crc_block_kb, "crc_from_mb": a.crc_from_mb}, 1200)
        except Exception as e:  # noqa: BLE001
            result["r"] = (0, f"{type(e).__name__}: {e}")

    t = threading.Thread(target=stage)
    t.start()
    time.sleep(1.0)  # let the node allocate its DRAM sink before the handshake
    streamed = blast_model(a.ksf, a.node, 9999, a.bind, a.rate, 10000)
    t.join(timeout=1200)
    status, body = result.get("r", (0, "no response"))
    print(f"[stage] HTTP {status}: {body[:400]}")
    if a.out:
        open(a.out, "w").write(body)
    if not streamed or status != 200 or '"STAGED"' not in body:
        print("[stage] FAILED: slot contents are unknown. Do not load; re-stage.")
        return 1
    if a.no_load:
        return 0
    status, body = post(f"{base}/api/v1/models/load", {"slot": str(a.slot)}, 300)
    print(f"[load] HTTP {status}: {body}")
    return 0 if status == 200 else 1


if __name__ == "__main__":
    sys.exit(main())
