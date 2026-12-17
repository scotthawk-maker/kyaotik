"""QEMU + OVMF end-to-end gates for the Kyaotik installer (Windows or Linux host, stdlib only).

    python -I tools/qemu_install_test.py [--gates 0,1,2,3] [--no-build] [--accel tcg|whpx|kvm]

Gate 0  boot the USB image, wait for /health, check /storage picked the 2 GiB target disk.
Gate 1  format + install to the blank target, write a file, power off, boot WITHOUT the USB, read it back.
Gate 2  gate 1's disk with a fresh vars template (empty BootOrder) boots via \\EFI\\BOOT\\BOOTX64.EFI.
Gate 3  a target with a host GPT partition: install without consent is refused, target bytes unchanged.
A gate whose API is missing (HTTP 404 / "Tool not found") reports SKIP. Networking is QEMU user mode only;
the node's port 8080 is forwarded to 127.0.0.1:<port>. Work files and serial logs go to zig-out/qemu-install-test/.
"""
import argparse, atexit, hashlib, json, os, shutil, struct, subprocess, sys, time, urllib.error, urllib.request, uuid, zlib

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WORK = os.path.join(ROOT, "zig-out", "qemu-install-test")
SECTOR = 512
TARGET_BYTES = 2 << 30
PROCS = []


class Skip(Exception):
    pass


def find_qemu():
    exe = "qemu-system-x86_64" + (".exe" if os.name == "nt" else "")
    found = shutil.which(exe) or next((p for p in (os.path.join(os.environ.get("ProgramFiles", r"C:\Program Files"), "qemu", exe),) if os.path.isfile(p)), None)
    if not found:
        sys.exit("qemu-system-x86_64 not found (winget install --id SoftwareFreedomConservancy.QEMU -e)")
    share = os.path.join(os.path.dirname(found), "share")
    for code, vars_ in ((os.path.join(share, "edk2-x86_64-code.fd"), os.path.join(share, "edk2-i386-vars.fd")),
                        ("/usr/share/OVMF/OVMF_CODE_4M.fd", "/usr/share/OVMF/OVMF_VARS_4M.fd"),
                        ("/usr/share/OVMF/OVMF_CODE.fd", "/usr/share/OVMF/OVMF_VARS.fd")):
        if os.path.isfile(code) and os.path.isfile(vars_):
            return found, code, vars_
    sys.exit("OVMF code/vars not found next to QEMU")


# ---------- disk images ----------

def make_fat32(path, files, size_mb=64):
    """Partitionless FAT32 (superfloppy), 1 sector/cluster. files: {"EFI/BOOT/BOOTX64.EFI": bytes}."""
    total = size_mb * 2048
    reserved, nfats = 32, 2
    fat_sz = (total - reserved + 2 * 129) // 130 + 1  # fat_sz*128 entries >= clusters + 2
    data_start = reserved + nfats * fat_sz
    clusters = total - data_start
    assert clusters >= 65525, "too small for FAT32"
    fat = [0x0FFFFFF8, 0x0FFFFFFF]
    data = {}  # cluster -> bytes

    def alloc(blob):
        n = max(1, -(-len(blob) // SECTOR))
        first = len(fat)
        for i in range(n):
            fat.append(first + i + 1 if i < n - 1 else 0x0FFFFFFF)
            data[first + i] = blob[i * SECTOR:(i + 1) * SECTOR]
        return first

    def entry(name83, attr, clus, size):
        return name83.encode() + bytes([attr, 0, 0]) + bytes(6) + struct.pack("<H", clus >> 16) + bytes(4) + struct.pack("<HI", clus & 0xFFFF, size)

    def name83(n):
        base, _, ext = n.upper().partition(".")
        return base.ljust(8)[:8] + ext.ljust(3)[:3]

    tree = {}
    for p, blob in files.items():
        d = tree
        *dirs, leaf = p.split("/")
        for x in dirs:
            d = d.setdefault(x, {})
        d[leaf] = blob

    fat.append(0x0FFFFFFF)  # cluster 2 = root dir (one cluster, enough for a few entries)

    def write_dir(node, own, parent):
        ents = b""
        if own != 2:
            ents += entry(".          ", 0x10, own, 0) + entry("..         ", 0x10, 0 if parent == 2 else parent, 0)
        for name, v in node.items():
            if isinstance(v, dict):
                c = len(fat)
                fat.append(0x0FFFFFFF)
                write_dir(v, c, own)
                ents += entry(name83(name), 0x10, c, 0)
            else:
                ents += entry(name83(name), 0x20, alloc(v), len(v))
        assert len(ents) <= SECTOR
        data[own] = ents

    write_dir(tree, 2, 2)
    bs = bytearray(SECTOR)
    bs[0:3] = b"\xEB\x58\x90"
    bs[3:11] = b"MSWIN4.1"
    struct.pack_into("<HBHBHHBHHHII", bs, 11, SECTOR, 1, reserved, nfats, 0, 0, 0xF8, 0, 63, 255, 0, total)
    struct.pack_into("<IHHIHH", bs, 36, fat_sz, 0, 0, 2, 1, 6)
    struct.pack_into("<BBBI", bs, 64, 0x80, 0, 0x29, 0x4B414F53)
    bs[71:90] = b"KYAOTIK    FAT32   "
    bs[510:512] = b"\x55\xAA"
    fsinfo = bytearray(SECTOR)
    struct.pack_into("<I", fsinfo, 0, 0x41615252)
    struct.pack_into("<III", fsinfo, 484, 0x61417272, clusters - (len(fat) - 2), len(fat))
    fsinfo[510:512] = b"\x55\xAA"
    fat_bytes = struct.pack("<%dI" % len(fat), *fat).ljust(fat_sz * SECTOR, b"\0")
    with open(path, "wb") as f:
        f.truncate(total * SECTOR)
        for lba, blob in ((0, bs), (1, fsinfo), (6, bs), (7, fsinfo), (reserved, fat_bytes), (reserved + fat_sz, fat_bytes)):
            f.seek(lba * SECTOR)
            f.write(blob)
        for c, blob in data.items():
            f.seek((data_start + c - 2) * SECTOR)
            f.write(blob)


def make_blank(path, size=TARGET_BYTES):
    with open(path, "wb") as f:
        f.truncate(size)


def make_host_gpt(path, size=TARGET_BYTES):
    """Blank disk with a protective MBR and a GPT (primary + backup) holding one Linux filesystem partition."""
    make_blank(path, size)
    last = size // SECTOR - 1
    linux = uuid.UUID("0FC63DAF-8483-4772-8E79-3D69D8477DE4").bytes_le
    part = linux + uuid.uuid4().bytes_le + struct.pack("<QQQ", 2048, last - 34, 0) + "host-linux".encode("utf-16-le").ljust(72, b"\0")
    entries = part.ljust(128 * 128, b"\0")
    ecrc = zlib.crc32(entries)
    disk_guid = uuid.uuid4().bytes_le

    def header(my, alt, entries_lba):
        h = bytearray(struct.pack("<8sIIIIQQQQ16sQIII", b"EFI PART", 0x10000, 92, 0, 0, my, alt, 34, last - 33, disk_guid, entries_lba, 128, 128, ecrc))
        struct.pack_into("<I", h, 16, zlib.crc32(h))
        return bytes(h).ljust(SECTOR, b"\0")

    mbr = bytearray(SECTOR)
    mbr[446:462] = struct.pack("<B3sB3sII", 0, b"\0\x02\0", 0xEE, b"\xff\xff\xff", 1, min(last, 0xFFFFFFFF))
    mbr[510:512] = b"\x55\xAA"
    with open(path, "r+b") as f:
        for lba, blob in ((0, mbr), (1, header(1, last, 2)), (2, entries), (last - 32, entries), (last, header(last, 1, last - 32))):
            f.seek(lba * SECTOR)
            f.write(blob)


def head_hash(path, nbytes=1 << 20):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read(nbytes)).hexdigest()


# ---------- VM + HTTP ----------

class VM:
    def __init__(self, a, name, target, usb=None, vars_fresh=True):
        self.a, self.name = a, name
        self.vars = os.path.join(WORK, "vars-%s.fd" % name)
        if vars_fresh or not os.path.isfile(self.vars):
            shutil.copyfile(a.vars, self.vars)
        self.serial = os.path.join(WORK, "serial-%s.log" % name)
        args = [a.qemu, "-machine", "q35", "-accel", a.accel, "-cpu", "max" if a.accel == "tcg" else "host", "-m", a.ram, "-smp", "4",
                "-drive", "if=pflash,format=raw,readonly=on,file=" + a.code,
                "-drive", "if=pflash,format=raw,file=" + self.vars,
                "-drive", "if=none,id=tgt,format=raw,file=" + target, "-device", "nvme,drive=tgt,serial=kaostgt",
                "-netdev", "user,id=n0,hostfwd=tcp:127.0.0.1:%d-:8080" % a.port, "-device", "e1000,netdev=n0",
                "-display", "none", "-serial", "file:" + self.serial, "-monitor", "none", "-no-reboot"]
        if usb:
            args += ["-device", "qemu-xhci,id=xhci", "-drive", "if=none,id=usb,format=raw,file=" + usb,
                     "-device", "usb-storage,bus=xhci.0,drive=usb,removable=on,bootindex=0"]
        self.t0 = time.monotonic()
        self.p = subprocess.Popen(args, stdout=subprocess.DEVNULL, stderr=open(os.path.join(WORK, "qemu-%s.err" % name), "w"))
        PROCS.append(self.p)

    def wait_health(self, timeout):
        while time.monotonic() - self.t0 < timeout:
            if self.p.poll() is not None:
                raise RuntimeError("QEMU exited (code %s), see %s" % (self.p.returncode, self.serial))
            try:
                if http(self.a, "GET", "/health", timeout=3)[0] == 200:
                    return time.monotonic() - self.t0
            except OSError:
                pass
            time.sleep(1)
        raise RuntimeError("/health not up after %ds, see %s" % (timeout, self.serial))

    def stop(self):
        # ponytail: hard power-off (kill). The node gets no shutdown, so callers sync storage first.
        if self.p.poll() is None:
            self.p.kill()
        self.p.wait()


@atexit.register
def _kill_all():
    for p in PROCS:
        if p.poll() is None:
            p.kill()


def http(a, method, path, body=None, timeout=60):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request("http://127.0.0.1:%d%s" % (a.port, path), data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return r.status, r.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", "replace")


def tool(a, name, args=None, timeout=600):
    """MCP tools/call. Returns (ok, text). Raises Skip when the tool does not exist."""
    st, body = http(a, "POST", "/mcp", {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                         "params": {"name": name, "arguments": args or {}}}, timeout)
    if st == 404 or "Tool not found" in body:
        raise Skip("tool %s not found" % name)
    try:
        j = json.loads(body)
    except ValueError:
        return False, body[:300]
    res = j.get("result") or {}
    text = "".join(c.get("text", "") for c in res.get("content", [])) if isinstance(res, dict) else str(res)
    ok = "error" not in j and not res.get("isError") and '"success":false' not in text.replace(" ", "")
    return ok, (text or json.dumps(j))[:300]


def install(a, args):
    """kaos_install tool, else POST /api/storage/install. Skip when neither exists."""
    try:
        return tool(a, "kaos_install", args)
    except Skip:
        st, body = http(a, "POST", "/api/storage/install", args, timeout=600)
        if st == 404:
            raise Skip("no kaos_install tool and no /api/storage/install")
        return st == 200 and '"success":false' not in body.replace(" ", ""), body[:300]


def storage(a):
    st, body = http(a, "GET", "/storage")
    if st != 200:
        raise RuntimeError("/storage -> %d %s" % (st, body[:200]))
    return json.loads(body)


# ---------- gates ----------

def gate0(a):
    tgt = os.path.join(WORK, "target0.raw")
    make_blank(tgt)
    vm = VM(a, "g0", tgt, usb=a.usb)
    try:
        dt = vm.wait_health(a.timeout)
        s = storage(a)
    finally:
        vm.stop()
    picked = s.get("present") and s.get("total_sectors") == TARGET_BYTES // SECTOR
    info = "boot %.1fs, /storage: %s %s %s sectors (%s GB) removable=%s" % (
        dt, s.get("controller_type"), s.get("model", "").strip(), s.get("total_sectors"), s.get("capacity_gb"), s.get("removable"))
    if not picked:
        raise AssertionError("target not picked: " + info)
    return info


def gate1(a):
    tgt = os.path.join(WORK, "target1.raw")
    make_blank(tgt)
    vm = VM(a, "g1-usb", tgt, usb=a.usb)
    try:
        vm.wait_health(a.timeout)
        ok, msg = tool(a, "kaos_storage_format")
        if not ok:
            raise AssertionError("kaos_storage_format: " + msg)
        ok, msg = install(a, {})
        if not ok:
            raise AssertionError("install: " + msg)
        ok, msg = tool(a, "kaos_write_file", {"path": "/gate1.txt", "content": "gate1-persist"})
        if not ok:
            raise AssertionError("kaos_write_file: " + msg)
        http(a, "POST", "/api/storage/sync", {})
    finally:
        vm.stop()
    vm = VM(a, "g1-disk", tgt, usb=None, vars_fresh=False)  # keep NVRAM: Boot#### from the installer
    try:
        dt = vm.wait_health(a.timeout)
        ok, msg = tool(a, "kaos_read_file", {"path": "/gate1.txt"})
    finally:
        vm.stop()
    if not ok or "gate1-persist" not in msg:
        raise AssertionError("file did not read back: " + msg)
    a.gate1_disk = tgt
    return "booted from target without USB in %.1fs, file read back" % dt


def gate2(a):
    if not getattr(a, "gate1_disk", None):
        raise Skip("needs a passing gate 1 disk")
    vm = VM(a, "g2", a.gate1_disk, usb=None, vars_fresh=True)
    try:
        dt = vm.wait_health(a.timeout)
    finally:
        vm.stop()
    return "fresh NVRAM, fallback boot in %.1fs" % dt


def gate3(a):
    tgt = os.path.join(WORK, "target3.raw")
    make_host_gpt(tgt)
    before = head_hash(tgt)
    vm = VM(a, "g3", tgt, usb=a.usb)
    try:
        vm.wait_health(a.timeout)
        ok, msg = install(a, {})
    finally:
        vm.stop()
    if ok:
        raise AssertionError("install on a host GPT disk was accepted: " + msg)
    if head_hash(tgt) != before:
        raise AssertionError("install refused but the target's first MiB changed")
    return "refused (%s), target unchanged" % msg[:120]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--gates", default="0,1,2,3")
    ap.add_argument("--no-build", action="store_true", help="use the existing zig-out/bin/BOOTX64.efi")
    ap.add_argument("--efi", default=os.path.join(ROOT, "zig-out", "bin", "BOOTX64.efi"))
    ap.add_argument("--accel", default="tcg")
    ap.add_argument("--ram", default="8G")
    ap.add_argument("--port", type=int, default=18080)
    ap.add_argument("--timeout", type=int, default=300, help="seconds to wait for /health per boot")
    a = ap.parse_args()
    a.qemu, a.code, a.vars = find_qemu()
    os.makedirs(WORK, exist_ok=True)
    if not a.no_build:
        subprocess.run(["zig", "build", "uefi", "-Doptimize=ReleaseSmall"], cwd=ROOT, check=True)
    a.usb = os.path.join(WORK, "usb.img")
    with open(a.efi, "rb") as f:
        make_fat32(a.usb, {"EFI/BOOT/BOOTX64.EFI": f.read()})
    gates = {"0": gate0, "1": gate1, "2": gate2, "3": gate3}
    failed = False
    for g in a.gates.split(","):
        try:
            print("Gate %s: PASS  %s" % (g, gates[g](a)), flush=True)
        except Skip as e:
            print("Gate %s: SKIP  %s" % (g, e), flush=True)
        except Exception as e:
            failed = True
            print("Gate %s: FAIL  %s: %s" % (g, type(e).__name__, e), flush=True)
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
