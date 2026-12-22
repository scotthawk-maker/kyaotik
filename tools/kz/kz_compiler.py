import re
import sys
import argparse

def extract_block(text, start_idx):
    """Find matching closing brace for block starting at start_idx (which points to '{')"""
    brace_count = 0
    i = start_idx
    while i < len(text):
        if text[i] == '{':
            brace_count += 1
        elif text[i] == '}':
            brace_count -= 1
            if brace_count == 0:
                return text[start_idx+1:i], i + 1
        i += 1
    return text[start_idx+1:], len(text)

class KaosZCompiler:
    def __init__(self, source_text, target="freestanding"):
        self.source = source_text
        self.target = target
        self.devices = []
        self.buffers = []
        self.entry_point = None

    def parse(self):
        clean_lines = []
        for line in self.source.splitlines():
            line = re.sub(r"//.*$", "", line).strip()
            if line:
                clean_lines.append(line)
        text = "\n".join(clean_lines)

        pos = 0
        while pos < len(text):
            m_dev = re.search(r"\bhardware\s+(device|msr)\s+(\w+)(?:\s*@\s*(0x[0-9a-fA-F]+|\d+|msr))?\s*\{", text[pos:])
            m_buf = re.search(r"\bbuffer\s+(\w+)\s+(\w+)\s*@\s*(0x[0-9a-fA-F]+|\d+)\s*\{", text[pos:])
            m_entry = re.search(r"\bentry\s+(\w+)\s*\(\s*\)\s*->\s*(\w+)\s*\{", text[pos:])

            next_matches = []
            if m_dev:
                next_matches.append((m_dev.start(), "dev", m_dev))
            if m_buf:
                next_matches.append((m_buf.start(), "buf", m_buf))
            if m_entry:
                next_matches.append((m_entry.start(), "entry", m_entry))

            if not next_matches:
                break

            next_matches.sort(key=lambda x: x[0])
            rel_start, m_type, m_obj = next_matches[0]
            brace_start = pos + m_obj.end() - 1
            body, new_pos = extract_block(text, brace_start)
            pos = new_pos

            if m_type == "dev":
                dev_kind = m_obj.group(1)
                name = m_obj.group(2)
                addr_str = m_obj.group(3)
                is_msr = (dev_kind == "msr") or (addr_str is not None and addr_str.lower() == "msr") or name.lower().endswith("msr")
                base_addr = 0 if is_msr else (int(addr_str, 0) if addr_str else 0)
                regs = []
                actions = []
                queries = []

                for rm in re.finditer(r"reg\s+(\w+)\s*:\s*(\w+)\s*@\s*(0x[0-9a-fA-F]+|\d+)\s*;", body):
                    regs.append({
                        "name": rm.group(1),
                        "type": rm.group(2),
                        "offset": int(rm.group(3), 0)
                    })

                a_pos = 0
                while a_pos < len(body):
                    am = re.search(r"\baction\s+(\w+)\s*\((.*?)\)\s*\{", body[a_pos:])
                    if not am:
                        break
                    a_start = a_pos + am.end() - 1
                    a_body, a_new_pos = extract_block(body, a_start)
                    actions.append({
                        "name": am.group(1),
                        "args": am.group(2).strip(),
                        "body": a_body.strip()
                    })
                    a_pos = a_new_pos

                q_pos = 0
                while q_pos < len(body):
                    qm = re.search(r"\bquery\s+(\w+)\s*\((.*?)\)\s*->\s*(\w+)\s*\{", body[q_pos:])
                    if not qm:
                        break
                    q_start = q_pos + qm.end() - 1
                    q_body, q_new_pos = extract_block(body, q_start)
                    queries.append({
                        "name": qm.group(1),
                        "args": qm.group(2).strip(),
                        "ret": qm.group(3),
                        "body": q_body.strip()
                    })
                    q_pos = q_new_pos

                self.devices.append({
                    "name": name,
                    "base": base_addr,
                    "is_msr": is_msr,
                    "regs": regs,
                    "actions": actions,
                    "queries": queries
                })

            elif m_type == "buf":
                btype = m_obj.group(1)
                bname = m_obj.group(2)
                baddr = int(m_obj.group(3), 0)
                align = 4096
                size = 4096
                wal_rep = False

                m_align = re.search(r"align\s*:\s*(\d+)", body)
                if m_align:
                    align = int(m_align.group(1))
                m_size = re.search(r"size\s*:\s*(\d+)", body)
                if m_size:
                    size = int(m_size.group(1))
                if "wal_replicate" in body and "true" in body:
                    wal_rep = True

                self.buffers.append({
                    "type": btype,
                    "name": bname,
                    "addr": baddr,
                    "align": align,
                    "size": size,
                    "wal_replicate": wal_rep
                })

            elif m_type == "entry":
                self.entry_point = {
                    "name": m_obj.group(1),
                    "ret": m_obj.group(2),
                    "body": body.strip()
                }

    def generate_zig(self):
        lines = [
            "// Auto-generated by KaOS-Z Compiler v0.1",
            f"// Target: {self.target}",
            "",
        ]

        if self.target == "uefi":
            lines.append('const std = @import("std");')
            lines.append("")

        lines.extend([
            "inline fn mfence() void {",
            '    asm volatile ("mfence");',
            "}",
            "",
        ])

        has_msr = any(dev.get("is_msr", False) for dev in self.devices)
        if has_msr:
            lines.extend([
                'const builtin = @import("builtin");',
                "",
                "inline fn rdmsr(msr: u32) u64 {",
                "    if (comptime builtin.is_test or builtin.os.tag != .freestanding) {",
                "        return 0;",
                "    }",
                "    var lo: u32 = undefined;",
                "    var hi: u32 = undefined;",
                '    asm volatile ("rdmsr"',
                '        : [lo] "={eax}" (lo),',
                '          [hi] "={edx}" (hi),',
                '        : [msr] "{ecx}" (msr),',
                "    );",
                "    return (@as(u64, hi) << 32) | @as(u64, lo);",
                "}",
                "",
                "inline fn wrmsr(msr: u32, val: u64) void {",
                "    if (comptime builtin.is_test or builtin.os.tag != .freestanding) {",
                "        return;",
                "    }",
                "    const lo: u32 = @truncate(val);",
                "    const hi: u32 = @truncate(val >> 32);",
                '    asm volatile ("wrmsr"',
                "        :",
                '        : [msr] "{ecx}" (msr),',
                '          [lo] "{eax}" (lo),',
                '          [hi] "{edx}" (hi),',
                "    );",
                "}",
                "",
            ])

        for dev in self.devices:
            dev_name = dev["name"]
            dev_base = dev["base"]
            is_msr = dev.get("is_msr", False)
            lines.append(f"pub const {dev_name} = struct {{")
            if is_msr:
                lines.append("    // Hardware MSR Device")
                lines.append("    pub const IS_MSR: bool = true;")
            else:
                lines.append(f"    pub const BASE_ADDR: usize = 0x{dev_base:x};")
            lines.append("")

            for reg in dev["regs"]:
                r_name = reg["name"]
                r_type = reg["type"]
                r_off = reg["offset"]
                if is_msr:
                    lines.append(f"    pub const MSR_{r_name}: u32 = 0x{r_off:x};")
                    lines.append(f"    // Register {r_name} at MSR 0x{r_off:x}")
                    lines.append(f"    pub inline fn read_{r_name}() {r_type} {{")
                    if r_type == "u64":
                        lines.append(f"        return rdmsr(0x{r_off:x});")
                    else:
                        lines.append(f"        return @truncate(rdmsr(0x{r_off:x}));")
                    lines.append("    }")
                    lines.append(f"    pub inline fn write_{r_name}(val: {r_type}) void {{")
                    lines.append(f"        wrmsr(0x{r_off:x}, @as(u64, val));")
                    lines.append("        mfence();")
                    lines.append("    }")
                else:
                    lines.append(f"    // Register {r_name} at offset 0x{r_off:x}")
                    lines.append(f"    pub inline fn read_{r_name}() {r_type} {{")
                    lines.append("        const base: usize = BASE_ADDR;")
                    lines.append(f"        const ptr: *volatile {r_type} = @ptrFromInt(base + 0x{r_off:x});")
                    lines.append("        return ptr.*;")
                    lines.append("    }")
                    lines.append(f"    pub inline fn write_{r_name}(val: {r_type}) void {{")
                    lines.append("        const base: usize = BASE_ADDR;")
                    lines.append(f"        const ptr: *volatile {r_type} = @ptrFromInt(base + 0x{r_off:x});")
                    lines.append("        ptr.* = val;")
                    lines.append("        mfence();")
                    lines.append("    }")
                lines.append("")

            for act in dev["actions"]:
                a_name = act["name"]
                a_args = act["args"]
                a_body = act["body"]
                transpiled_body = a_body
                for reg in dev["regs"]:
                    rn = reg["name"]
                    transpiled_body = re.sub(rf"\b{rn}\s*=\s*([^;]+);", rf"write_{rn}(\1);", transpiled_body)
                    transpiled_body = re.sub(rf"(?<!write_)(?<!read_)\b{rn}\b", rf"read_{rn}()", transpiled_body)
                lines.append(f"    pub fn {a_name}({a_args}) void {{")
                for bline in transpiled_body.splitlines():
                    lines.append(f"        {bline.strip()}")
                lines.append("    }")
                lines.append("")

            for q in dev["queries"]:
                q_name = q["name"]
                q_args = q["args"]
                q_ret = q["ret"]
                q_body = q["body"]
                transpiled_body = q_body
                for reg in dev["regs"]:
                    rn = reg["name"]
                    transpiled_body = re.sub(rf"\b{rn}\b", rf"read_{rn}()", transpiled_body)
                lines.append(f"    pub fn {q_name}({q_args}) {q_ret} {{")
                for bline in transpiled_body.splitlines():
                    lines.append(f"        {bline.strip()}")
                lines.append("    }")
                lines.append("")

            # zig fmt drops a blank line before a closing brace; match it so the drift guard passes.
            if lines and lines[-1] == "":
                lines.pop()
            lines.append("};")
            lines.append("")

        for buf in self.buffers:
            b_name = buf["name"]
            b_addr = buf["addr"]
            b_size = buf["size"]
            lines.append(f"pub const {b_name} = struct {{")
            lines.append(f"    pub const PHYS_ADDR: usize = 0x{b_addr:x};")
            lines.append(f"    pub const SIZE: usize = {b_size};")
            lines.append(f"    pub const WAL_REPLICATED: bool = {str(buf['wal_replicate']).lower()};")
            lines.append(f"    pub inline fn getPtr() [*]volatile u8 {{")
            lines.append(f"        return @ptrFromInt(PHYS_ADDR);")
            lines.append("    }")
            lines.append("};")
            lines.append("")

        if self.entry_point and self.target != "module":
            ep = self.entry_point
            ep_name = ep["name"]
            ep_ret = ep["ret"]
            ep_body = ep["body"]
            
            # Allow !Dev.query() -> !Dev.query() (boolean not in Zig is !val)
            if self.target == "uefi":
                lines.append("pub export fn EfiMain(_: std.os.uefi.Handle, _: *std.os.uefi.tables.SystemTable) callconv(.c) std.os.uefi.Status {")
                lines.append(f"    _ = {ep_name}();")
                lines.append("    return .success;")
                lines.append("}")
            else:
                lines.append('export fn _start() callconv(.c) noreturn {')
                lines.append(f'    _ = {ep_name}();')
                lines.append('    while (true) {')
                lines.append('        asm volatile ("hlt");')
                lines.append('    }')
                lines.append('}')
            lines.append('')
            lines.append(f'fn {ep_name}() {ep_ret} {{')
            for bline in ep_body.splitlines():
                lines.append(f'    {bline.strip()}')
            lines.append('}')

        return "\n".join(lines)

def compile_kz(input_path, output_zig_path, target="freestanding"):
    paths = [p.strip() for p in input_path.split(",") if p.strip()]
    combined_src = []
    for p in paths:
        with open(p, "r", encoding="utf-8") as f:
            combined_src.append(f.read())
    compiler = KaosZCompiler("\n\n".join(combined_src), target=target)
    compiler.parse()
    zig_code = compiler.generate_zig()
    with open(output_zig_path, "w", encoding="utf-8") as f:
        f.write(zig_code)
    print(f"[KaOS-Z] Successfully transpiled ({target}) {input_path} -> {output_zig_path}")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="KaOS-Z Bare-Metal Compiler")
    parser.add_argument("input", help="Input .kz file (or comma-separated .kz files)")
    parser.add_argument("output", help="Output .zig file")
    parser.add_argument("--target", choices=["freestanding", "uefi", "module"], default="freestanding", help="Compilation target")
    args = parser.parse_args()
    compile_kz(args.input, args.output, target=args.target)
