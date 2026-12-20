#!/usr/bin/env python3
"""
Build a turnkey bootable USB image for Kyaotik Core: a raw disk image with a protective MBR and a
single EFI System Partition (FAT32) containing EFI/BOOT/BOOTX64.EFI. Flash it to any USB stick
with Rufus, balenaEtcher, or `dd`, and the machine boots Kyaotik bare metal — no PXE, no installer.

  python tools/kyaotik_mkimg.py                       # uses zig-out/bin/BOOTX64.efi -> kyaotik.img
  python tools/kyaotik_mkimg.py --efi path --out x.img [--size-mb N]

The image contains only EFI/BOOT/BOOTX64.EFI. Kyaotik Core is a pure substrate: it makes no
assumption about what the box is for. Any application payload (an AI model, a vault, a node)
is staged later by the user's agent over WebMCP (e.g. kyaotik_write_file), not baked into the boot
image or anticipated by the kernel.

Pure standard library: it lays down the MBR, the FAT32 boot sector / FSInfo / two FATs, and the
EFI/BOOT/BOOTX64.EFI directory chain by hand (all three names are valid 8.3 short names, so no
long-filename records are needed). A `--verify` pass re-parses the image and byte-compares the
extracted BOOTX64.EFI against the source.
"""

import argparse
import os
import struct
import sys

SECTOR = 512
SPC = 1                 # sectors per cluster (512 B clusters keep a valid FAT32 small)
RESERVED = 32           # reserved sectors (FAT32 convention)
NUM_FATS = 2
PART_START = 2048       # 1 MiB-aligned partition start
FAT32_EOC = 0x0FFFFFFF
ATTR_DIR = 0x10
ATTR_ARCHIVE = 0x20


def ceil_div(a, b):
    return (a + b - 1) // b


def short_name(name: str, ext: str) -> bytes:
    return (name.ljust(8)[:8] + ext.ljust(3)[:3]).encode("ascii").upper()


def dir_entry(name8: str, ext3: str, attr: int, first_cluster: int, size: int) -> bytes:
    return struct.pack(
        "<11sBBBHHHHHHHI",
        short_name(name8, ext3), attr, 0, 0,
        0, 0, 0,                       # create time/date, access date
        (first_cluster >> 16) & 0xFFFF,  # high cluster
        0, 0,                          # write time/date
        first_cluster & 0xFFFF,        # low cluster
        size,
    )


def dot_entries(self_cluster: int, parent_cluster: int) -> bytes:
    # "." and ".." are the FAT convention; parent of root is stored as cluster 0.
    return (dir_entry(".", "", ATTR_DIR, self_cluster, 0)
            + dir_entry("..", "", ATTR_DIR, parent_cluster if parent_cluster != 2 else 0, 0))


def build(efi_path: str, out_path: str, size_mb=None) -> dict:
    efi = open(efi_path, "rb").read()

    # Cluster layout: 2=root dir, 3=/EFI, 4=/EFI/BOOT, 5..=BOOTX64.EFI.
    efi_clusters = max(1, ceil_div(len(efi), SPC * SECTOR))
    used = 3 + efi_clusters                                  # clusters 2..(1+used)
    # FAT32 requires >= 65525 data clusters; pad up (plus headroom).
    data_clusters = max(used + 16, 65600)
    if size_mb:
        want = (size_mb * 1024 * 1024 // SECTOR - PART_START - RESERVED) // SPC
        data_clusters = max(data_clusters, want - 2 * ceil_div((want + 2) * 4, SECTOR))

    fat_sectors = ceil_div((data_clusters + 2) * 4, SECTOR)
    part_sectors = RESERVED + NUM_FATS * fat_sectors + data_clusters * SPC
    total_sectors = PART_START + part_sectors
    total_sectors = ceil_div(total_sectors, 2048) * 2048     # round image to 1 MiB

    img = bytearray(total_sectors * SECTOR)

    # ---- Protective MBR: one EFI System partition (type 0xEF) ----
    def chs(lba):
        return b"\xfe\xff\xff"  # legacy "use LBA" placeholder
    part = struct.pack("<B3sB3sII", 0x80, chs(PART_START), 0xEF, chs(total_sectors - 1),
                       PART_START, part_sectors)
    img[446:446 + 16] = part
    img[510] = 0x55
    img[511] = 0xAA

    # ---- FAT32 boot sector (BPB) at the partition start ----
    p = PART_START * SECTOR
    root_cluster = 2
    fsinfo_sector = 1
    bs = bytearray(SECTOR)
    bs[0:3] = b"\xeb\x58\x90"                     # jmp + nop
    bs[3:11] = b"KAOS.FAT"                        # OEM name
    struct.pack_into("<HBHBHHBHHHII", bs, 11,
                     SECTOR, SPC, RESERVED, NUM_FATS, 0, 0, 0xF8, 0, 0, 0,
                     0, part_sectors)             # hidden, total32
    struct.pack_into("<IHHIHH", bs, 36,
                     fat_sectors, 0, 0, root_cluster, fsinfo_sector, 0)
    bs[66] = 0x29                                 # extended boot signature
    struct.pack_into("<I11s8s", bs, 67, 0x4B414F53, b"KAOS ESP   ", b"FAT32   ")
    bs[510] = 0x55
    bs[511] = 0xAA
    img[p:p + SECTOR] = bs

    # ---- FSInfo ----
    fsi = bytearray(SECTOR)
    struct.pack_into("<I", fsi, 0, 0x41615252)
    struct.pack_into("<I", fsi, 484, 0x61417272)
    struct.pack_into("<II", fsi, 488, 0xFFFFFFFF, 0xFFFFFFFF)  # free/next unknown
    fsi[510] = 0x55
    fsi[511] = 0xAA
    img[p + fsinfo_sector * SECTOR:p + fsinfo_sector * SECTOR + SECTOR] = fsi

    # ---- allocate clusters and build the FAT chain ----
    fat = [0] * (data_clusters + 2)
    fat[0] = 0x0FFFFFF8
    fat[1] = FAT32_EOC

    efi_first = 5

    def chain(first, count):
        for i in range(count):
            fat[first + i] = FAT32_EOC if i == count - 1 else first + i + 1

    fat[root_cluster] = FAT32_EOC     # 2: root
    fat[3] = FAT32_EOC                # 3: /EFI
    fat[4] = FAT32_EOC                # 4: /EFI/BOOT
    chain(efi_first, efi_clusters)

    data_start = p + (RESERVED + NUM_FATS * fat_sectors) * SECTOR

    def cluster_off(cl):
        return data_start + (cl - 2) * SPC * SECTOR

    # Root dir: EFI
    root = bytearray()
    root += dir_entry("EFI", "", ATTR_DIR, 3, 0)
    img[cluster_off(2):cluster_off(2) + len(root)] = root

    # /EFI: . .. BOOT
    efidir = dot_entries(3, 2) + dir_entry("BOOT", "", ATTR_DIR, 4, 0)
    img[cluster_off(3):cluster_off(3) + len(efidir)] = efidir

    # /EFI/BOOT: . .. BOOTX64.EFI
    bootdir = dot_entries(4, 3) + dir_entry("BOOTX64", "EFI", ATTR_ARCHIVE, efi_first, len(efi))
    img[cluster_off(4):cluster_off(4) + len(bootdir)] = bootdir

    # file payload
    img[cluster_off(efi_first):cluster_off(efi_first) + len(efi)] = efi

    # write both FATs
    packed = b"".join(struct.pack("<I", e & 0x0FFFFFFF) for e in fat)
    packed = packed.ljust(fat_sectors * SECTOR, b"\x00")
    for i in range(NUM_FATS):
        off = p + (RESERVED + i * fat_sectors) * SECTOR
        img[off:off + len(packed)] = packed

    open(out_path, "wb").write(img)
    return {"total_sectors": total_sectors, "part_sectors": part_sectors, "fat_sectors": fat_sectors,
            "data_clusters": data_clusters, "efi_len": len(efi), "efi_first": efi_first,
            "size_mb": total_sectors * SECTOR / 1024 / 1024}


def verify(out_path: str, efi_path: str) -> bool:
    """Re-parse the image via the BPB and directory chain; byte-compare BOOTX64.EFI."""
    img = open(out_path, "rb").read()
    ptype = img[446 + 4]
    assert ptype == 0xEF, f"partition type 0x{ptype:02x} != 0xEF (EFI System)"
    pstart = struct.unpack_from("<I", img, 446 + 8)[0]
    p = pstart * SECTOR
    assert img[p + 510] == 0x55 and img[p + 511] == 0xAA, "bad FAT boot signature"
    bps, spc, reserved, nfats = img[p + 11] | img[p + 12] << 8, img[p + 13], struct.unpack_from("<H", img, p + 14)[0], img[p + 16]
    fatsz = struct.unpack_from("<I", img, p + 36)[0]
    root = struct.unpack_from("<I", img, p + 44)[0]
    data_start = p + (reserved + nfats * fatsz) * bps
    fat_off = p + reserved * bps

    def fat_next(cl):
        return struct.unpack_from("<I", img, fat_off + cl * 4)[0] & 0x0FFFFFFF

    def clusters(first):
        cl, out = first, []
        while cl < 0x0FFFFFF8:
            out.append(cl)
            cl = fat_next(cl)
        return out

    def read_dir(cl):
        entries = {}
        for c in clusters(cl):
            base = data_start + (c - 2) * spc * bps
            for i in range(0, spc * bps, 32):
                e = img[base + i:base + i + 32]
                if e[0] in (0x00, 0xE5) or e[11] & 0x0F == 0x0F:
                    continue
                nm = e[0:8].decode("ascii").rstrip()
                ex = e[8:11].decode("ascii").rstrip()
                key = nm + ("." + ex if ex else "")
                first = (struct.unpack_from("<H", e, 20)[0] << 16) | struct.unpack_from("<H", e, 26)[0]
                size = struct.unpack_from("<I", e, 28)[0]
                entries[key] = (first, size, e[11])
        return entries

    r = read_dir(root)
    assert "EFI" in r, f"no /EFI ({list(r)})"
    efi_d = read_dir(r["EFI"][0])
    assert "BOOT" in efi_d, f"no /EFI/BOOT ({list(efi_d)})"
    boot_d = read_dir(efi_d["BOOT"][0])
    assert "BOOTX64.EFI" in boot_d, f"no BOOTX64.EFI ({list(boot_d)})"
    first, size, _ = boot_d["BOOTX64.EFI"]
    data = bytearray()
    for c in clusters(first):
        base = data_start + (c - 2) * spc * bps
        data += img[base:base + spc * bps]
    data = data[:size]
    src = open(efi_path, "rb").read()
    assert data == src, f"extracted BOOTX64.EFI ({len(data)} B) != source ({len(src)} B)"
    return True


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(errors="replace")  # Windows cp1252 consoles cannot print the status marks
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--efi", default=os.path.join("zig-out", "bin", "BOOTX64.efi"))
    ap.add_argument("--out", default="kyaotik.img")
    ap.add_argument("--size-mb", type=int, help="force image size (default: smallest valid FAT32)")
    ap.add_argument("--no-verify", action="store_true")
    a = ap.parse_args()
    if not os.path.exists(a.efi):
        print(f"❌ {a.efi} not found — run `zig build uefi` first.")
        return 1
    info = build(a.efi, a.out, a.size_mb)
    if not a.no_verify:
        verify(a.out, a.efi)
        print("   ✅ verify: MBR type 0xEF, FAT32 BPB, /EFI/BOOT/BOOTX64.EFI byte-identical to source")
    print(f"✅ {a.out}  {info['size_mb']:.1f} MB  (EFI/BOOT/BOOTX64.EFI = {info['efi_len']} B)")
    print(f"   Flash: Rufus / balenaEtcher, or  dd if={a.out} of=/dev/sdX bs=4M conv=fsync")
    return 0


if __name__ == "__main__":
    sys.exit(main())
