#!/usr/bin/env python3
"""
GGUF to Kyaotik Synaptic Fabric (KSF / .ksf) Converter
Replaces legacy GGUF with pure 4096-byte LBA-aligned NVMe direct DMA,
zero-parser struct casting in Ring 0, zero-copy vocabulary tables,
and persistent in-situ plastic membranes.
"""

import sys
import os
import struct
import argparse
import zlib
from typing import Dict, Any, List, Tuple

if sys.stdout.encoding != 'utf-8':
    try:
        sys.stdout.reconfigure(encoding='utf-8')
    except Exception:
        pass

KSF_MAGIC = 0x46534F4B  # "KOSF"
KSF_VERSION = 2  # 2: long merges in the token pool (MergeDesc.rank = pool offset when len > 24)
SECTOR_SIZE = 4096
COPY_CHUNK = 16 * 1024 * 1024  # tensor stream chunk
TOKEN_MAX, MERGE_MAX = 48, 24  # TokenDesc / MergeDesc inline byte capacity (ksf.zig)


INTEGRITY_OFFSET, INTEGRITY_MAGIC, INTEGRITY_CRC32 = 4080, 0x4946534B, 1  # ksf.zig Integrity
TOKEN_POOL_OFFSET = 4064  # ksf.zig TokenPool
GGML_Q4_0, GGML_Q8_0 = 2, 8
Q8_0_BLOCK, Q4_0_BLOCK = 34, 18  # bytes per 32-element block


def copy_requant_q8_0_to_q4_0(src, dst, d) -> None:
    """Stream one Q8_0 tensor from `src` (positioned at its data) to `dst` as Q4_0, block by block.
    Uses gguf-py's reference quantizer (llama.cpp quantize_row_q4_0_ref), so blocks match a llama-quantize Q4_0."""
    import numpy as np
    from gguf import quants, GGMLQuantizationType as Q
    n_blocks = d["byte_size"] // Q4_0_BLOCK
    per_chunk = COPY_CHUNK // Q8_0_BLOCK
    done = 0
    while done < n_blocks:
        nb = min(per_chunk, n_blocks - done)
        raw = src.read(nb * Q8_0_BLOCK)
        if len(raw) != nb * Q8_0_BLOCK:
            raise SystemExit(f"GGUF truncated: tensor {d['name']}")
        x = quants.dequantize(np.frombuffer(raw, dtype=np.uint8).reshape(nb, Q8_0_BLOCK), Q.Q8_0)
        dst.write(quants.quantize(x.reshape(nb, 32), Q.Q4_0).tobytes())
        done += nb


def truncation_report(kind: str, items: List[bytes], cap: int) -> int:
    """Print how many entries exceed the descriptor's inline capacity; the KSF keeps only the first `cap` bytes."""
    long = [(i, len(b)) for i, b in enumerate(items) if len(b) > cap]
    if long:
        worst = sorted(long, key=lambda x: -x[1])[:5]
        print(f"   ⚠ {len(long)} {kind}(s) longer than {cap} bytes are truncated in the KSF; "
              f"longest (id, bytes): {worst}")
    return len(long)
TENSOR_DESC_SIZE = 128
TOKEN_DESC_SIZE = 64
MERGE_DESC_SIZE = 32

GGUF_MAGIC = 0x46554747

# GGUF Value Types
GGUF_TYPE_UINT8   = 0
GGUF_TYPE_INT8    = 1
GGUF_TYPE_UINT16  = 2
GGUF_TYPE_INT16   = 3
GGUF_TYPE_UINT32  = 4
GGUF_TYPE_INT32   = 5
GGUF_TYPE_FLOAT32 = 6
GGUF_TYPE_BOOL    = 7
GGUF_TYPE_STRING  = 8
GGUF_TYPE_ARRAY   = 9
GGUF_TYPE_UINT64  = 10
GGUF_TYPE_INT64   = 11
GGUF_TYPE_FLOAT64 = 12

def read_str_bytes(f) -> bytes:
    n = struct.unpack('<Q', f.read(8))[0]
    return f.read(n)

def read_str(f) -> str:
    b = read_str_bytes(f)
    return b.decode('utf-8', errors='replace')

def compute_tensor_byte_size(ttype: int, dims: List[int]) -> int:
    num_elements = 1
    for d in dims:
        num_elements *= d
    
    # Exact GGML block quantization byte calculations
    if ttype == 0:  # FP32 (4 bytes / elem)
        return num_elements * 4
    elif ttype in (1, 16, 30):  # FP16, BF16 (ggml type 30)
        return num_elements * 2
    elif ttype == 2:  # Q4_0 (18 bytes / 32 elems)
        return (num_elements // 32) * 18
    elif ttype == 3:  # Q4_1 (20 bytes / 32 elems)
        return (num_elements // 32) * 20
    elif ttype == 6:  # Q5_0 (22 bytes / 32 elems)
        return (num_elements // 32) * 22
    elif ttype == 8:  # Q8_0 (34 bytes / 32 elems)
        return (num_elements // 32) * 34
    elif ttype == 10:  # Q2_K (84 bytes / 256 elems)
        return (num_elements // 256) * 84
    elif ttype == 12:  # Q4_K (144 bytes / 256 elems)
        return (num_elements // 256) * 144
    elif ttype == 13:  # Q5_K (176 bytes / 256 elems)
        return (num_elements // 256) * 176
    elif ttype == 14:  # Q6_K (210 bytes / 256 elems)
        return (num_elements // 256) * 210
    elif ttype == 40:  # NVFP4 (36 bytes / 64 elems: 4x UE4M3 scales + 32x E2M1 nibbles)
        return (num_elements // 64) * 36
    else:
        # The kernel (ksf.zig DataType, llm.zig GgmlType) cannot run other types, e.g. Q3_K (11) or IQ*.
        raise ValueError(f"Unsupported GGML tensor type {ttype}: KaOS supports F32, F16, BF16, Q4_0, Q4_1, "
                         "Q5_0, Q8_0, Q2_K, Q4_K, Q5_K, Q6_K and NVFP4. Use a Q4_K_M, Q6_K or Q8_0 GGUF.")

def convert_gguf_to_ksf(gguf_path: str, ksf_path: str, quant: str = None):
    print(f"📦 [1/5] Reading GGUF header and metadata: {gguf_path}")
    with open(gguf_path, 'rb') as f:
        magic, version, tensor_count, kv_count = struct.unpack('<IIQQ', f.read(24))
        if magic != GGUF_MAGIC:
            raise ValueError(f"Invalid GGUF magic: 0x{magic:08X} (expected 0x{GGUF_MAGIC:08X})")

        print(f"   ├─ GGUF Version: {version}")
        print(f"   ├─ Tensor Count: {tensor_count}")
        print(f"   └─ Metadata KV Count: {kv_count}")

        metadata: Dict[str, Any] = {}
        raw_tokens: List[bytes] = []
        token_types: List[int] = []
        merge_strings: List[bytes] = []

        for kv_idx in range(kv_count):
            k = read_str(f)
            vtype = struct.unpack('<I', f.read(4))[0]

            if k == "tokenizer.ggml.tokens":
                st, cnt = struct.unpack('<IQ', f.read(12))
                print(f"   ├─ Reading full vocabulary: {cnt} tokens...")
                for _ in range(cnt):
                    raw_tokens.append(read_str_bytes(f))
                metadata[k] = raw_tokens
            elif k == "tokenizer.ggml.token_type":
                st, cnt = struct.unpack('<IQ', f.read(12))
                print(f"   ├─ Reading token types: {cnt} items...")
                for _ in range(cnt):
                    token_types.append(struct.unpack('<i', f.read(4))[0])
                metadata[k] = token_types
            elif k == "tokenizer.ggml.merges":
                st, cnt = struct.unpack('<IQ', f.read(12))
                print(f"   ├─ Reading BPE merges: {cnt} items (st={st})...")
                if st == 8:
                    for _ in range(cnt):
                        merge_strings.append(read_str_bytes(f))
                elif st == 9:
                    for _ in range(cnt):
                        sub_st, sub_cnt = struct.unpack('<IQ', f.read(12))
                        parts = [read_str_bytes(f) for _ in range(sub_cnt)]
                        merge_strings.append(b" ".join(parts))
                metadata[k] = merge_strings
            else:
                # Standard scalar / small array reader
                if vtype == GGUF_TYPE_UINT8: val = struct.unpack('<B', f.read(1))[0]
                elif vtype == GGUF_TYPE_INT8: val = struct.unpack('<b', f.read(1))[0]
                elif vtype == GGUF_TYPE_UINT16: val = struct.unpack('<H', f.read(2))[0]
                elif vtype == GGUF_TYPE_INT16: val = struct.unpack('<h', f.read(2))[0]
                elif vtype == GGUF_TYPE_UINT32: val = struct.unpack('<I', f.read(4))[0]
                elif vtype == GGUF_TYPE_INT32: val = struct.unpack('<i', f.read(4))[0]
                elif vtype == GGUF_TYPE_FLOAT32: val = struct.unpack('<f', f.read(4))[0]
                elif vtype == GGUF_TYPE_BOOL: val = struct.unpack('<?', f.read(1))[0]
                elif vtype == GGUF_TYPE_STRING:
                    if k.endswith("config_bin"):
                        val = read_str_bytes(f)  # raw time series config blob
                    else:
                        val = read_str(f)
                elif vtype == GGUF_TYPE_UINT64: val = struct.unpack('<Q', f.read(8))[0]
                elif vtype == GGUF_TYPE_INT64: val = struct.unpack('<q', f.read(8))[0]
                elif vtype == GGUF_TYPE_FLOAT64: val = struct.unpack('<d', f.read(8))[0]
                elif vtype == GGUF_TYPE_ARRAY:
                    st, cnt = struct.unpack('<IQ', f.read(12))
                    # Skip unused large arrays
                    elem_sz = 1 if st in (0, 1, 7) else (2 if st in (2, 3) else (4 if st in (4, 5, 6) else 8))
                    val = []
                    if st == 8:
                        for _ in range(cnt): read_str_bytes(f)
                    elif st in (4, 5) and cnt <= 4096:  # per-layer ints, e.g. lfm2/inkling2 head_count_kv
                        val = list(struct.unpack('<%d%s' % (cnt, 'I' if st == 4 else 'i'), f.read(cnt * 4)))
                    elif st == 7 and cnt <= 4096:  # per-layer bools, e.g. inkling2 sliding_window_pattern
                        val = list(struct.unpack('<%d?' % cnt, f.read(cnt)))
                    else:
                        f.seek(cnt * elem_sz, 1)
                else:
                    raise ValueError(f"Unknown GGUF type: {vtype}")
                metadata[k] = val

        arch = metadata.get("general.architecture", "lfm2")
        name = metadata.get("general.name", "Reese")
        n_layer = metadata.get(f"{arch}.block_count", 16)
        n_embd = metadata.get(f"{arch}.embedding_length", 2048)
        n_ffn = metadata.get(f"{arch}.feed_forward_length", 8192)
        nh = metadata.get(f"{arch}.attention.head_count", 32)
        n_head = max(nh) if isinstance(nh, list) and nh else (nh or 32)
        n_vocab = len(raw_tokens) if raw_tokens else metadata.get(f"{arch}.vocab_size", 65536)
        if arch in ("inkling2", "inkling2_loop"):
            n_vocab = metadata.get(f"{arch}.vocab_size", n_vocab)
        if arch == "timesfm25":
            n_vocab = 0  # a time series model carries no vocabulary
        l_cache = metadata.get(f"{arch}.shortconv.l_cache", 3)
        bos_id = metadata.get("tokenizer.ggml.bos_token_id", 1)
        # Attention hyperparameters for the KSF header (hp_version 1); mirrors llm.Model.init.
        is_lfm = "lfm" in arch
        is_inkling2 = arch in ("inkling2", "inkling2_loop")
        kv = metadata.get(f"{arch}.attention.head_count_kv", n_head)
        n_kv = max(kv) if isinstance(kv, list) and kv else (kv or n_head)
        head_dim = metadata.get(f"{arch}.attention.key_length", 0) or 0
        rope_base = metadata.get(f"{arch}.rope.freq_base", 1000000.0 if is_lfm else 10000.0)
        rms_eps = metadata.get(f"{arch}.attention.layer_norm_rms_epsilon", 1e-5 if is_lfm else 1e-6)
        rope_neox = is_lfm or arch in ("qwen2", "qwen2.5", "qwen3", "qwen35", "qwen3.8", "spark2_5", "timesfm25")
        hp_flags = (1 if rope_neox else 0) | (2 if arch in ("llada", "lfm2enc") else 0)
        n_experts_used = metadata.get(f"{arch}.expert_used_count", 0) or 0
        eos_id = metadata.get("tokenizer.ggml.eos_token_id", 2)
        # LFM3 sliding-window settings (hp_version 3); Inkling 2 / Loop config (hp_version 4).
        hp_version = 4 if is_inkling2 else (3 if arch == "lfm3" else 1)
        if hp_version >= 3:
            sliding_window = metadata.get(f"{arch}.attention.sliding_window", 1024 if is_inkling2 else 256)
            swa_pattern_raw = metadata.get(f"{arch}.attention.sliding_window_pattern", 4)
            swa_pattern = 4 if isinstance(swa_pattern_raw, list) else swa_pattern_raw
            rope_base_swa = metadata.get(f"{arch}.rope.freq_base_swa", 10000.0)
        if is_inkling2:
            swa_mask = 0
            if isinstance(swa_pattern_raw, list):
                for idx, flag in enumerate(swa_pattern_raw[:64]):
                    if flag:
                        swa_mask |= (1 << idx)
            ink_vocab_unpadded = metadata.get(f"{arch}.vocab_size_unpadded", len(raw_tokens) or n_vocab)
            ink_n_expert = metadata.get(f"{arch}.expert_count", 0)
            ink_ff_exp_raw = metadata.get(f"{arch}.expert_feed_forward_length", n_ffn)
            ink_ff_exp = ink_ff_exp_raw[0] if isinstance(ink_ff_exp_raw, list) and ink_ff_exp_raw else (ink_ff_exp_raw or n_ffn)
            ink_n_rel = metadata.get(f"{arch}.attention.relative_length", 16)
            ink_rel_ext = metadata.get(f"{arch}.attention.relative_extent", 1024)
            ink_attn_res_blk = metadata.get(f"{arch}.attn_res.block_size", 6)
            ink_log_floor = metadata.get(f"{arch}.attention.log_scale_floor", 8192)
            ink_loop_start = metadata.get(f"{arch}.loop.start", metadata.get(f"{arch}.loop.core_start", 0))
            ink_loop_end = metadata.get(f"{arch}.loop.end", metadata.get(f"{arch}.loop.core_end", 0))
            ink_loop_count = metadata.get(f"{arch}.loop.count", metadata.get(f"{arch}.num_loops", 1))
            ink_loop_rank = metadata.get(f"{arch}.loop.gate_rank", 0)
            ink_flags = 1 if metadata.get(f"{arch}.loop.varying", False) else 0
            ink_qk_clip = float(metadata.get(f"{arch}.attention.qk_clip", 22.627417))
            ink_rel_clip = float(metadata.get(f"{arch}.attention.relative_clip", 8.0))
            ink_log_alpha = float(metadata.get(f"{arch}.attention.log_scale_alpha", 0.1))
            ink_situ_beta = float(metadata.get(f"{arch}.activation.situ_beta", 4.0))
            ink_situ_lb = float(metadata.get(f"{arch}.activation.situ_linear_beta", 25.0))
            ink_exp_scale = float(metadata.get(f"{arch}.expert_weights_scale", 1.0))
            ink_softcap = float(metadata.get(f"{arch}.final_logit_softcapping", 0.0))

        print(f"🧠 [2/5] Model Topology: {arch} ({name})")
        print(f"   ├─ Layers: {n_layer} | Hidden: {n_embd} | FFN: {n_ffn} | Heads: {n_head}")
        print(f"   ├─ Vocab Count: {len(raw_tokens)} (BOS={bos_id}, EOS={eos_id}) | Merges: {len(merge_strings)}")
        print(f"   └─ ShortConv Cache: {l_cache} steps (In-L2 circular buffer)")

        # Read Tensor Info
        tensors = []
        for _ in range(tensor_count):
            t_name = read_str(f)
            n_dims = struct.unpack('<I', f.read(4))[0]
            dims = [struct.unpack('<Q', f.read(8))[0] for _ in range(n_dims)]
            t_type = struct.unpack('<I', f.read(4))[0]
            t_offset = struct.unpack('<Q', f.read(8))[0]
            tensors.append({
                "name": t_name,
                "n_dims": n_dims,
                "dims": dims,
                "type": t_type,
                "offset": t_offset
            })

        alignment = metadata.get("general.alignment", 32)
        curr = f.tell()
        data_base = (curr + alignment - 1) & ~(alignment - 1)

        print(f"📐 [3/5] Layout Calculation: Aligning structures to 4096-byte LBA sectors...")

        # 1. Tensor Descriptor Table
        tensor_table_lba = 1
        tensor_table_bytes = tensor_count * TENSOR_DESC_SIZE
        tensor_table_sectors = (tensor_table_bytes + SECTOR_SIZE - 1) // SECTOR_SIZE

        # 2. Token Descriptor Table
        vocab_count = len(raw_tokens)
        vocab_table_lba = tensor_table_lba + tensor_table_sectors
        vocab_table_bytes = vocab_count * TOKEN_DESC_SIZE
        vocab_table_sectors = (vocab_table_bytes + SECTOR_SIZE - 1) // SECTOR_SIZE

        # 3. Merge Descriptor Table
        merge_count = len(merge_strings)
        merge_table_lba = vocab_table_lba + vocab_table_sectors
        merge_table_bytes = merge_count * MERGE_DESC_SIZE
        merge_table_sectors = (merge_table_bytes + SECTOR_SIZE - 1) // SECTOR_SIZE

        # 4. Tensors Payload
        # 3b. Token overflow pool (ksf.zig TokenPool): full bytes of tokens longer than TokenDesc.text.
        token_pool = bytearray()
        pool_off = {}
        for tid, token_b in enumerate(raw_tokens):
            if len(token_b) > TOKEN_MAX:
                pool_off[tid] = len(token_pool)
                token_pool += token_b
        merge_pool_off = {}  # long merges share the pool: MergeDesc.rank holds the offset, len the full length
        for mid, m_b in enumerate(merge_strings):
            if len(m_b) > MERGE_MAX:
                merge_pool_off[mid] = len(token_pool)
                token_pool += m_b
        pool_lba = merge_table_lba + merge_table_sectors
        pool_sectors = (len(token_pool) + SECTOR_SIZE - 1) // SECTOR_SIZE

        first_tensor_lba = pool_lba + pool_sectors
        current_lba = first_tensor_lba
        ksf_descs = []

        n_requant = 0
        for t in tensors:
            src_type = t["type"]
            if quant == "q4_0" and src_type == GGML_Q8_0 and t["name"].endswith("_exps.weight"):
                t["type"] = GGML_Q4_0  # MoE experts only; attention, shared FFN and embeddings keep Q8_0
                n_requant += 1
            byte_size = compute_tensor_byte_size(t["type"], t["dims"])
            sectors_needed = (byte_size + SECTOR_SIZE - 1) // SECTOR_SIZE
            ksf_descs.append({
                "name": t["name"],
                "n_dims": t["n_dims"],
                "dims": t["dims"],
                "data_type": t["type"],
                "lba_offset": current_lba,
                "lba_count": sectors_needed,
                "byte_size": byte_size,
                "gguf_offset": data_base + t["offset"],
                "src_type": src_type,
            })
            current_lba += sectors_needed
        if quant:
            print(f"   ├─ Requantizing {n_requant} MoE expert tensors Q8_0 -> {quant.upper()}")

        # 5. In-Situ Plastic Membrane (32 sectors = 128 KB)
        plastic_lba = current_lba
        plastic_sectors = 32
        total_sectors = current_lba + plastic_sectors
        total_file_bytes = total_sectors * SECTOR_SIZE

        print(f"   ├─ Header: Sector 0 (4096 bytes)")
        print(f"   ├─ Tensor Table: Sectors {tensor_table_lba}..{vocab_table_lba - 1} ({tensor_table_sectors} sectors, {tensor_count} tensors)")
        print(f"   ├─ Vocab Table: Sectors {vocab_table_lba}..{merge_table_lba - 1} ({vocab_table_sectors} sectors, {vocab_count} tokens)")
        print(f"   ├─ Merge Table: Sectors {merge_table_lba}..{first_tensor_lba - 1} ({merge_table_sectors} sectors, {merge_count} merges)")
        print(f"   ├─ Tensor Payload: Sectors {first_tensor_lba}..{plastic_lba - 1} ({plastic_lba - first_tensor_lba} sectors)")
        print(f"   ├─ Plastic Membrane: Sectors {plastic_lba}..{total_sectors - 1} ({plastic_sectors} sectors = 128 KB)")
        print(f"   └─ Total Footprint: {total_sectors} Sectors (~{total_file_bytes / (1024*1024):.2f} MB)")

        print(f"⚡ [4/5] Serializing KaOS Synaptic Fabric to: {ksf_path}")
        with open(ksf_path, 'wb') as out_f:
            # --- 1. Write Header (4096 bytes) ---
            hdr_bytes = bytearray(SECTOR_SIZE)
            struct.pack_into('<IIQQQ', hdr_bytes, 0, KSF_MAGIC, KSF_VERSION, total_file_bytes, total_sectors, plastic_lba)

            arch_b = arch.encode('utf-8')[:32]
            hdr_bytes[32:32+len(arch_b)] = arch_b

            name_b = name.encode('utf-8')[:64]
            hdr_bytes[64:64+len(name_b)] = name_b

            # 18 fields of u32 (72 bytes total, offset 128..200)
            struct.pack_into('<IIIIIIIIIIIIIIIIII', hdr_bytes, 128,
                             tensor_count, n_layer, n_embd, n_ffn, n_head, n_vocab,
                             l_cache, plastic_sectors * SECTOR_SIZE,
                             tensor_table_lba, tensor_table_sectors,
                             vocab_table_lba, vocab_table_sectors, vocab_count,
                             merge_table_lba, merge_table_sectors, merge_count,
                             bos_id, eos_id)

            seed = b"Reese-Liquid-Dynamical-Seed-0001"
            hdr_bytes[200:200+len(seed)] = seed

            # hp_version, n_kv_head, head_dim, rope_base, rms_eps, hp_flags, n_experts_used (offset 232)
            struct.pack_into('<IIIffII', hdr_bytes, 232, hp_version, n_kv, head_dim, rope_base, rms_eps, hp_flags, n_experts_used)
            print(f"   └─ Attention: kv_heads={n_kv} head_dim={head_dim or n_embd // n_head} rope_base={rope_base} eps={rms_eps} neox={rope_neox} causal={not hp_flags & 2}")
            if hp_version >= 3:
                # sliding_window, swa_pattern, rope_base_swa (offset 296, hp_version 3)
                struct.pack_into('<IIf', hdr_bytes, 296, sliding_window, swa_pattern, rope_base_swa)
                print(f"   └─ SWA: sliding_window={sliding_window} pattern={swa_pattern} rope_base_swa={rope_base_swa}")
            if is_inkling2:
                # Inkling2Config at offset 312 (88 bytes, hp_version 4)
                struct.pack_into('<QIIIIIIIIIIIIfffffffI', hdr_bytes, 312,
                                 swa_mask, ink_vocab_unpadded, ink_n_expert, ink_ff_exp,
                                 ink_n_rel, ink_rel_ext, ink_attn_res_blk, ink_log_floor,
                                 ink_loop_start, ink_loop_end, ink_loop_count, ink_loop_rank, ink_flags,
                                 ink_qk_clip, ink_rel_clip, ink_log_alpha,
                                 ink_situ_beta, ink_situ_lb, ink_exp_scale, ink_softcap, 0)
                print(f"   └─ Inkling2: experts={ink_n_expert} topk={n_experts_used} loop=[{ink_loop_start},{ink_loop_end})x{ink_loop_count} rank={ink_loop_rank} swa_mask=0x{swa_mask:x}")

            # A time series model keeps its configuration blob in the reserved header area.
            if arch == "timesfm25":
                cfg_blob = metadata.get("timesfm25.config_bin", b"")
                if 296 + len(cfg_blob) > TOKEN_POOL_OFFSET:  # must stay clear of the token pool and integrity records
                    raise ValueError(f"Time series config blob too large: {len(cfg_blob)} bytes")
                hdr_bytes[296:296 + len(cfg_blob)] = cfg_blob
                print(f"   └─ Time series config blob: {len(cfg_blob)} bytes at header offset 296")

            if pool_sectors:
                struct.pack_into('<IIII', hdr_bytes, TOKEN_POOL_OFFSET, pool_lba, pool_sectors, len(token_pool), 0)
            out_f.write(hdr_bytes)

            # --- 2. Write Tensor Descriptor Table ---
            table_buf = bytearray(tensor_table_sectors * SECTOR_SIZE)
            for idx, d in enumerate(ksf_descs):
                desc_offset = idx * TENSOR_DESC_SIZE
                t_name_b = d["name"].encode('utf-8')[:64]
                table_buf[desc_offset:desc_offset+len(t_name_b)] = t_name_b

                d0 = d["dims"][0] if len(d["dims"]) > 0 else 0
                d1 = d["dims"][1] if len(d["dims"]) > 1 else 0
                d2 = d["dims"][2] if len(d["dims"]) > 2 else 0
                d3 = d["dims"][3] if len(d["dims"]) > 3 else 0

                struct.pack_into('<IIIIIIQQQ', table_buf, desc_offset + 64,
                                 d["n_dims"], d0, d1, d2, d3, d["data_type"],
                                 d["lba_offset"], d["lba_count"], d["byte_size"])
            out_f.write(table_buf)

            # --- 3. Write Vocabulary Token Descriptor Table (64 bytes each) ---
            print(f"   ├─ Writing {vocab_count} token descriptors...")
            if pool_off:
                print(f"   ├─ {len(pool_off)} tokens longer than {TOKEN_MAX} B kept whole in the overflow pool "
                      f"(sectors {pool_lba}..{pool_lba + pool_sectors - 1}, {len(token_pool)} bytes)")
            vocab_buf = bytearray(vocab_table_sectors * SECTOR_SIZE)
            for tid, token_b in enumerate(raw_tokens):
                desc_offset = tid * TOKEN_DESC_SIZE
                ttype = token_types[tid] if tid < len(token_types) else 1
                tlen = min(len(token_b), TOKEN_MAX)
                ovf = struct.pack('<IH', pool_off[tid], len(token_b)) if tid in pool_off else b'\x00' * 6
                struct.pack_into('<IIH6s', vocab_buf, desc_offset, tid, ttype, tlen, ovf)
                vocab_buf[desc_offset + 16 : desc_offset + 16 + tlen] = token_b[:tlen]
            out_f.write(vocab_buf)

            # --- 4. Write BPE Merge Descriptor Table (32 bytes each) ---
            print(f"   ├─ Writing {merge_count} merge descriptors...")
            if merge_pool_off:
                print(f"   ├─ {len(merge_pool_off)} merges longer than {MERGE_MAX} B kept whole in the overflow pool")
            merge_buf = bytearray(merge_table_sectors * SECTOR_SIZE)
            for mid, m_b in enumerate(merge_strings):
                desc_offset = mid * MERGE_DESC_SIZE
                mlen = min(len(m_b), MERGE_MAX)
                rank, full = (merge_pool_off[mid], len(m_b)) if mid in merge_pool_off else (mid, mlen)
                struct.pack_into('<IH2s', merge_buf, desc_offset, rank, full, b'\x00'*2)
                merge_buf[desc_offset + 8 : desc_offset + 8 + mlen] = m_b[:mlen]
            out_f.write(merge_buf)
            pool_buf = bytes(token_pool) + b'\x00' * (pool_sectors * SECTOR_SIZE - len(token_pool))
            out_f.write(pool_buf)

            # Integrity record in the last 16 bytes of Sector 0 (ksf.zig Integrity); old kernels ignore it.
            tables_crc = zlib.crc32(pool_buf, zlib.crc32(merge_buf, zlib.crc32(vocab_buf, zlib.crc32(table_buf))))
            integrity = struct.pack('<IIII', INTEGRITY_MAGIC, INTEGRITY_CRC32, zlib.crc32(hdr_bytes[:INTEGRITY_OFFSET]), tables_crc)
            pos = out_f.tell()
            out_f.seek(INTEGRITY_OFFSET)
            out_f.write(integrity)
            out_f.seek(pos)

            # --- 5. Stream Tensor Data with strict 4096-byte LBA padding ---
            print(f"⚡ [5/5] Streaming {len(ksf_descs)} tensors to disk with 4096-byte DMA alignment...")
            bytes_written = 0
            for i, d in enumerate(ksf_descs):
                f.seek(d["gguf_offset"])
                if d["src_type"] != d["data_type"]:
                    copy_requant_q8_0_to_q4_0(f, out_f, d)
                    remaining = 0
                else:
                    remaining = d["byte_size"]
                while remaining:  # bounded copy: one MoE tensor no longer lands in RAM whole (722 MB on Inkling 2)
                    chunk = f.read(min(remaining, COPY_CHUNK))
                    if not chunk:
                        raise SystemExit(f"GGUF truncated: tensor {d['name']} short by {remaining} bytes")
                    out_f.write(chunk)
                    remaining -= len(chunk)
                bytes_written += d["byte_size"]

                padding_needed = (d["lba_count"] * SECTOR_SIZE) - d["byte_size"]
                if padding_needed > 0:
                    out_f.write(b'\x00' * padding_needed)
                    bytes_written += padding_needed

                if (i + 1) % 25 == 0 or i == len(ksf_descs) - 1:
                    print(f"      • Streamed {i + 1}/{len(ksf_descs)} tensors ({bytes_written / (1024*1024):.1f} MB)...")

            # --- 6. Zero-fill the Plastic Membrane extent (64 KB) ---
            out_f.write(b'\x00' * (plastic_sectors * SECTOR_SIZE))

    print(f"✅ Conversion complete! Output: {ksf_path} ({total_sectors} sectors, {total_file_bytes} bytes)")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Convert GGUF to KaOS Synaptic Fabric (.ksf)")
    parser.add_argument("input", help="Path to input .gguf file")
    parser.add_argument("-o", "--output", help="Path to output .ksf file", default=None)
    parser.add_argument("--quant", choices=["q4_0"], default=None,
                        help="requantize Q8_0 MoE expert tensors (*_exps.weight); needs numpy + gguf (run without -I)")
    args = parser.parse_args()

    input_file = args.input
    output_file = args.output or os.path.splitext(input_file)[0] + ".ksf"

    convert_gguf_to_ksf(input_file, output_file, args.quant)
