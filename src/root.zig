const builtin = @import("builtin");
const build_options = @import("build_options");

pub const kernel = struct {
    pub const vga = @import("kernel/vga.zig");
    pub const serial = @import("kernel/serial.zig");
    pub const allocator = @import("kernel/allocator.zig");
    pub const cpuid = @import("kernel/cpuid.zig");
    pub const pci = @import("kernel/pci.zig");
    pub const framebuffer = @import("kernel/framebuffer.zig");
    pub const nvme = @import("kernel/nvme.zig");
    pub const edid = @import("kernel/edid.zig");
    pub const vram = @import("kernel/vram.zig");
    pub const inference = @import("kernel/inference.zig");
    pub const transformer = @import("kernel/transformer.zig");
    pub const gguf = @import("kernel/gguf.zig");
    pub const net = @import("kernel/net.zig");
    pub const http = @import("kernel/http.zig");
    pub const sched = @import("kernel/sched.zig");
    pub const timer = @import("kernel/timer.zig");
    pub const dhcp = @import("kernel/dhcp.zig");
    pub const mp = @import("kernel/mp.zig");
    pub const miner = @import("kernel/miner.zig");
    pub const storage = @import("kernel/storage.zig");
    pub const fat32_esp = @import("kernel/fat32_esp.zig");
    pub const installer = @import("kernel/installer.zig");
    pub const uefi_boot_vars = @import("kernel/uefi_boot_vars.zig");
    pub const exfat = @import("kernel/exfat.zig");
    pub const ghost_vault = @import("kernel/ghost_vault.zig");
    pub const puf = @import("kernel/puf.zig");
    pub const gdt = @import("kernel/gdt.zig");
    pub const cpu_state = @import("kernel/cpu_state.zig");
    pub const simd_lab = @import("kernel/simd_lab.zig");
    pub const simd_mc = @import("kernel/simd_mc.zig");
    pub const synergy = @import("kernel/synergy.zig");
    pub const sentinel = @import("kernel/sentinel.zig");
    pub const agent = @import("kernel/agent.zig");
    pub const websocket = @import("kernel/websocket.zig");
    pub const live_evolution = @import("kernel/live_evolution.zig");
    pub const idt = @import("kernel/idt.zig");
    pub const stack_guard = @import("kernel/stack_guard.zig");
    pub const ap_ipc = @import("kernel/ap_ipc.zig");
    pub const wasm_daemon = if (build_options.wasm) @import("kernel/wasm_daemon.zig") else struct {};
    pub const ext = if (build_options.wasm) @import("kernel/ext.zig") else struct {};
    pub const hotrelp = if (build_options.wasm) @import("kernel/hotrelp.zig") else struct {};
    pub const dns = @import("kernel/dns.zig");
    pub const http_client = @import("kernel/http_client.zig");
    pub const upstream = if (build_options.upstream) @import("kernel/upstream.zig") else struct {};
    pub const security = @import("kernel/security.zig");
    pub const firewall = @import("kernel/firewall.zig");
    pub const ipv6 = @import("kernel/ipv6.zig");
    pub const time = @import("kernel/time.zig");
    pub const block_log = @import("kernel/block_log.zig");
    pub const keyboard = @import("kernel/keyboard.zig");
    pub const acpi = @import("kernel/acpi.zig");
    pub const dialogue = @import("kernel/dialogue.zig");
    pub const speaker = @import("kernel/speaker.zig");
    pub const physical_auth = @import("kernel/physical_auth.zig");
    pub const auth = @import("kernel/auth.zig");
    pub const qrcode = @import("kernel/qrcode.zig");
    pub const thermal = @import("kernel/thermal.zig");
    pub const watchdog = @import("kernel/watchdog.zig");
    pub const sector_cache = @import("kernel/sector_cache.zig");
    pub const task_queue = @import("kernel/task_queue.zig");
    pub const llm = @import("kernel/llm.zig");
    pub const diffusion = @import("kernel/diffusion.zig");
    pub const bpe = @import("kernel/bpe.zig");
    pub const gemma_tok = @import("kernel/gemma_tok.zig");
    pub const dgemma = @import("kernel/dgemma.zig");
    pub const radix_lexer = @import("kernel/radix_lexer.zig");
    pub const laya_infer = @import("kernel/laya_infer.zig");
    pub const laya = @import("kernel/laya.zig");
    pub const tier2 = @import("kernel/tier2.zig");
    pub const embed = @import("kernel/embed.zig");
    pub const lora = @import("kernel/lora.zig");
    pub const reese_lfm = @import("kernel/reese_lfm.zig");
    pub const layer_pager = @import("kernel/layer_pager.zig");
    pub const strange_attractor = @import("kernel/strange_attractor.zig");
    pub const openai_chat = @import("kernel/openai_chat.zig");
    pub const tool_grammar = @import("kernel/tool_grammar.zig");
    pub const ksf = @import("kernel/ksf.zig");
    pub const inkling2 = @import("kernel/inkling2.zig");
    pub const instella = @import("kernel/instella.zig");
    pub const sovereign = @import("kernel/sovereign.zig");
    pub const llm_service = @import("kernel/llm_service.zig");
    pub const kaos_z = @import("kernel/kaos_z.zig");
    pub const genomics = if (build_options.genomics) @import("kernel/genomics.zig") else struct {};
    pub const gfx = if (build_options.gfx) @import("kernel/gfx.zig") else struct {};
    pub const gcmd = if (build_options.gfx) @import("kernel/gcmd.zig") else struct {};
    pub const attractor = if (build_options.gfx) @import("kernel/attractor.zig") else struct {};
    pub const organic = @import("kernel/organic.zig");
    pub const organic_invariants = @import("kernel/organic_invariants.zig");
    pub const kexec_sign = @import("kernel/kexec_sign.zig");
    pub const neural_bfs = @import("kernel/neural_bfs.zig");
    pub const circadian = @import("kernel/circadian.zig");
    pub const volta = @import("kernel/volta.zig");
    pub const gpfifo = @import("kernel/gpfifo.zig");
    pub const acr = @import("kernel/acr.zig");
    pub const pipeline_e2e = @import("kernel/pipeline_e2e.zig");
    pub const nvme_wal = @import("kernel/nvme_wal.zig");
    pub const chaos_cascade = @import("kernel/chaos_cascade.zig");
    pub const timeseries = if (build_options.timesfm) @import("kernel/timeseries.zig") else struct {};
    /// Speech-to-text lane: Whisper mel front end, encoder and cross-attention decoder.
    pub const whisper = if (build_options.asr) @import("kernel/whisper.zig") else struct {};
};

pub const kaos_z = kernel.kaos_z;

pub const simd_kernels = @import("simd/lab_kernels.zig");
pub const reson_kernels = @import("simd/reson_kernels.zig");
pub const reson_mlp = @import("simd/reson_mlp.zig");
pub const wasm_gate = @import("wasm/gate/gate.zig");

pub const crypto = struct {
    pub const simd_batch = @import("crypto/simd_batch.zig");
    pub const tensor_engine = @import("crypto/tensor_engine.zig");
};

pub const bfs = struct {
    pub const types = @import("bfs/types.zig");
    pub const btree = @import("bfs/btree.zig");
    pub const fs = @import("bfs/fs.zig");
    pub const query = @import("bfs/query.zig");
    pub const journal = @import("bfs/journal.zig");
    pub const diskstream = @import("bfs/diskstream.zig");
};

pub const chain = struct {
    pub const types = @import("chain/types.zig");
    pub const attractor = @import("kernel/strange_attractor.zig");
    pub const engine = @import("chain/engine.zig");
    pub const smt = @import("chain/smt.zig");
};

pub const shell = struct {
    pub const kosh = @import("shell/kosh.zig");
    pub const tui = @import("shell/tui.zig");
};

pub const wallet = struct {
    pub const keystore = @import("wallet/keystore.zig");
    pub const session = @import("wallet/session.zig");
    pub const webauthn = @import("wallet/webauthn.zig");
};

pub const net = struct {
    pub const wire = @import("net/wire.zig");
    pub const gossip = @import("net/gossip.zig");
    pub const daemon = @import("net/daemon.zig");
    pub const ingress_ring = @import("net/ingress_ring.zig");
    pub const ghost_pipeline = @import("net/ghost_pipeline.zig");
};

pub const wasm = if (build_options.wasm) struct {
    /// The one Wasm engine: validation gate + vendored wick + Kyaotik host imports
    pub const sandbox = @import("kernel/wasm_wick.zig");
} else struct {};

pub const genomics = if (build_options.genomics) struct {
    pub const engine = @import("genomics/engine.zig");
    pub const fastq = @import("genomics/fastq.zig");
    pub const oncology = @import("genomics/oncology.zig");
} else struct {};

pub const gfx = if (build_options.gfx) struct {
    pub const rasterizer = @import("kernel/gfx.zig");
    pub const gcmd = @import("kernel/gcmd.zig");
    pub const attractor = @import("kernel/attractor.zig");
} else struct {};

pub const sat_zen4 = @import("simd/sat_zen4.zig");

pub const flow = struct {
    pub const types = @import("flow/types.zig");
    pub const cron = @import("flow/cron.zig");
    pub const dag = @import("flow/dag.zig");
    pub const parser = @import("flow/parser.zig");
    pub const engine = @import("flow/engine.zig");
    pub const tools = @import("flow/tools.zig");
    pub const intel_policy = if (build_options.finance) @import("flow/guests/intel_policy.zig") else struct {};
};

// Inline test wiring: `zig build test` compiles only src/tests.zig, so the `test` blocks that live
// inside the kernel source files never ran. These imports pull every file that holds an inline
// test into this test root, so Zig collects and runs those blocks.
test {
    _ = @import("kernel/fat32_esp.zig");
    _ = @import("kernel/installer.zig");
    _ = @import("kernel/uefi_boot_vars.zig");
    _ = @import("bfs/btree.zig");
    _ = @import("crypto/simd_batch.zig");
    _ = @import("genomics/engine.zig");
    _ = @import("genomics/fastq.zig");
    _ = @import("genomics/oncology.zig");
    _ = @import("kernel/acpi.zig");
    _ = @import("kernel/allocator.zig");
    _ = @import("kernel/ap_pool.zig");
    _ = @import("kernel/chaos_cascade.zig");
    _ = @import("kernel/dns.zig");
    _ = @import("kernel/gemma_tok.zig");
    _ = @import("kernel/genomics.zig");
    _ = @import("kernel/ghost_vault.zig");
    _ = @import("kernel/html_cleaner.zig");
    _ = @import("kernel/http.zig");
    _ = @import("kernel/http_client.zig");
    _ = @import("kernel/idt.zig");
    _ = @import("kernel/kaos_z.zig");
    _ = @import("kernel/kosta.zig");
    _ = @import("kernel/ksf.zig");
    _ = @import("kernel/inkling2.zig");
    _ = @import("kernel/mdns.zig");
    _ = @import("kernel/meteo.zig");
    _ = @import("kernel/nvme_wal.zig");
    _ = @import("kernel/openai_chat.zig");
    _ = @import("kernel/pipeline_e2e.zig");
    _ = @import("kernel/reese_lfm.zig");
    _ = @import("kernel/sass.zig");
    _ = @import("kernel/speaker.zig");
    _ = @import("kernel/stack_guard.zig");
    _ = @import("kernel/thermal.zig");
    _ = @import("kernel/tier2.zig");
    _ = @import("kernel/embed.zig");
    _ = @import("kernel/timeseries.zig");
    _ = @import("kernel/timer.zig");
    if (build_options.asr) _ = @import("kernel/whisper.zig");
    _ = @import("kernel/zinc/dequant.zig");
    _ = @import("kernel/zinc/flash_attn.zig");
    _ = @import("kernel/zinc/gguf.zig");
    _ = @import("kernel/zinc/matvec.zig");
    _ = @import("kernel/zinc/moe_gate_topk.zig");
    _ = @import("kernel/zinc/pm4.zig");
    _ = @import("kernel/zinc/rms_norm.zig");
    _ = @import("kernel/zinc/rope.zig");
    _ = @import("kernel/zinc/swiglu.zig");
    _ = @import("kernel/zinc/unicode_classes.zig");
    _ = @import("net/ghost_pipeline.zig");
    _ = @import("simd/lab_kernels.zig");
    _ = @import("simd/sat_zen4.zig");
    _ = @import("simd/test_reson.zig");
    _ = @import("wallet/webauthn.zig");
}
