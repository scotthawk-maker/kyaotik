#!/usr/bin/env python3
"""
Drift guard for KaOS-Z driver generation.
Transpiles tools/kz/kaos_micro_kernel.kz to an in-memory buffer and verifies
that it matches src/kernel/kz_drivers.zig bit-for-bit.
"""

import os
import sys

# Ensure tools/kz is in sys.path
kz_dir = os.path.dirname(os.path.abspath(__file__))
if kz_dir not in sys.path:
    sys.path.insert(0, kz_dir)

from kz_compiler import KaosZCompiler

kz_source_path = os.path.join(kz_dir, "kaos_micro_kernel.kz")
committed_path = os.path.abspath(os.path.join(kz_dir, "..", "..", "src", "kernel", "kz_drivers.zig"))

if not os.path.exists(kz_source_path):
    print(f"ERROR: Missing KaOS-Z source file at {kz_source_path}")
    sys.exit(1)

if not os.path.exists(committed_path):
    print(f"ERROR: Missing committed driver at {committed_path}")
    print("Run 'zig build gen-drivers' to generate it.")
    sys.exit(1)

with open(kz_source_path, "r", encoding="utf-8") as f:
    src = f.read()

compiler = KaosZCompiler(src, target="module")
compiler.parse()
generated = compiler.generate_zig()

with open(committed_path, "r", encoding="utf-8") as f:
    committed = f.read()

# Normalize line endings for cross-platform comparison
gen_norm = generated.replace("\r\n", "\n")
com_norm = committed.replace("\r\n", "\n")

if gen_norm != com_norm:
    print("ERROR: src/kernel/kz_drivers.zig is OUT OF SYNC with tools/kz/kaos_micro_kernel.kz!")
    print(f"Generated length: {len(gen_norm)} chars, Committed length: {len(com_norm)} chars")
    print("Run 'zig build gen-drivers' to regenerate the driver.")
    sys.exit(1)

print("OK: src/kernel/kz_drivers.zig matches tools/kz/kaos_micro_kernel.kz bit-for-bit.")
sys.exit(0)
