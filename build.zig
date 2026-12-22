const std = @import("std");

/// Builds a `build_options` module exposing the consumer feature flags to Zig source
/// (`@import("build_options")`). Gated modules (genomics/Chimera, the Wasm engine, the
/// upstream cloud gateway) are dropped from a binary whose flags are false.
fn featureOptions(b: *std.Build, genomics: bool, wasm: bool, upstream: bool, gfx: bool, auth_reset: bool, open_core: bool, finance: bool, homelab: bool, core_profile: bool, laya: bool, tier2: bool, instella: bool, sovereign: bool, embed: bool, timesfm: bool, asr: bool, net_native_first: bool, build_id: []const u8) *std.Build.Module {
    const opts = b.addOptions();
    opts.addOption([]const u8, "build", build_id);
    opts.addOption(bool, "net_native_first", net_native_first);
    // Optional Brave Search key for web research; read from the environment so it never lives in source.
    opts.addOption([]const u8, "brave_api_key", b.graph.environ_map.get("BRAVE_API_KEY") orelse "");
    opts.addOption(bool, "genomics", genomics);
    opts.addOption(bool, "wasm", wasm);
    opts.addOption(bool, "upstream", upstream);
    opts.addOption(bool, "gfx", gfx);
    opts.addOption(bool, "auth_reset", auth_reset);
    opts.addOption(bool, "open_core", open_core);
    opts.addOption(bool, "finance", finance);
    opts.addOption(bool, "homelab", homelab);
    opts.addOption(bool, "core_profile", core_profile);
    opts.addOption(bool, "laya", laya);
    opts.addOption(bool, "tier2", tier2);
    opts.addOption(bool, "instella", instella);
    opts.addOption(bool, "sovereign", sovereign);
    opts.addOption(bool, "embed", embed);
    opts.addOption(bool, "timesfm", timesfm);
    opts.addOption(bool, "asr", asr);
    // Test fixtures that .gitignore keeps out of the repo. Tests that @embedFile one of them
    // skip themselves when it is missing (e.g. in CI); has_sars_cov_2_fasta also gates the
    // genomics engine's embedded reference genome.
    const fixtures = [_]struct { name: []const u8, path: []const u8 }{
        .{ .name = "has_tiny_qwen2_gguf", .path = "src/tiny-qwen2.gguf" },
        .{ .name = "has_tiny_qwen3_emb_gguf", .path = "src/fixtures/tiny-qwen3-emb.gguf" },
        .{ .name = "has_tiny_qwen3_emb_wide_gguf", .path = "src/fixtures/tiny-qwen3-emb-wide.gguf" },
        .{ .name = "has_tiny_llada_gguf", .path = "src/fixtures/tiny-llada.gguf" },
        .{ .name = "has_sars_cov_2_fasta", .path = "src/genomics/sars_cov_2.fasta" },
    };
    for (fixtures) |f| {
        const present = if (b.build_root.handle.access(b.graph.io, f.path, .{})) |_| true else |_| false;
        opts.addOption(bool, f.name, present);
    }
    return opts.createModule();
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Consumer appliance feature flags. All default OFF: the everyday-user BOOTX64.EFI ships
    // without the oncology engine, the Wasm trading engine, or the upstream cloud gateway.
    // Re-enable per build, e.g. `zig build uefi -Dgenomics=true`.
    // Profile (docs/KAOS_CORE_PROFILE.md): `core` publishes a small tool set, serves status through
    // /kos/sys, compiles no other tool handlers, forces genomics/upstream/gfx off and wasm on.
    const Profile = enum { full, core };
    const profile = b.option(Profile, "profile", "Tool surface: full (default) or core (thin, pi-style)") orelse .full;
    const core_profile = profile == .core;
    const genomics = !core_profile and (b.option(bool, "genomics", "Include the Chimera oncology/genomics engine") orelse false);
    // Core always carries the Wasm VM: it is the software isolation ring for agent code (only
    // kaos_wasm_run is listed; the algo tools are not compiled in core).
    const wasm = core_profile or (b.option(bool, "wasm", "Include the sandboxed Wasm engine and trading algos") orelse false);
    const upstream = !core_profile and (b.option(bool, "upstream", "Include the upstream cloud reasoning gateway") orelse false);
    const laya = b.option(bool, "laya", "Include the Laya ModernBERT Ring-0 decision subsystem") orelse true;
    const tier2 = b.option(bool, "tier2", "Include the Tier-2 generative decoder subsystem") orelse true;
    const instella = b.option(bool, "instella", "Include the Instella-MoE (MLA+sigmoid-MoE) generative subsystem") orelse true;
    const sovereign = b.option(bool, "sovereign", "Include the Sovereign 27B strategic decoder subsystem") orelse true;
    const embed = b.option(bool, "embed", "Include the Qwen3-Embedding embedding lane (/v1/embeddings, kaos_embed)") orelse true;
    // Speech-to-text lane: the Whisper mel front end, encoder and cross-attention decoder.
    // Off by default so the everyday BOOTX64.EFI image stays lean.
    const asr = b.option(bool, "asr", "Include the Whisper ASR kernel (mel front end, encoder, decoder)") orelse false;
    const gfx = !core_profile and (b.option(bool, "gfx", "Include Vectorcast zero-driver SIMD rasterizer and GCMD display") orelse false);
    // Time series forecast lane (TimesFM 2.5). Off by default: the everyday-user image ships
    // without the forecaster. Re-enable per build, e.g. `zig build uefi -Dtimesfm=true`.
    const timesfm = b.option(bool, "timesfm", "Include the time series forecast lane (TimesFM 2.5)") orelse false;
    // Recovery image only (Epoch 76g): removes a persisted agent-token enrollment at boot, reopening
    // the node. Never ship it by default; serving it via PXE requires admin access to the netboot host.
    const auth_reset = b.option(bool, "auth-reset", "RECOVERY ONLY: clear the persisted agent-token enrollment at boot") orelse false;

    // Homelab release default: nodes boot open on the trusted LAN (no token needed) until an agent token
    // is enrolled (kaos_auth_enroll), after which the node runs in token mode. `-Dopen-core=false` builds
    // a locked image instead (pairing PIN + QR on screen, no token-free access).
    const open_core = b.option(bool, "open-core", "Boot unpaired nodes open on the LAN until a token is enrolled (default true; false = locked, PIN/QR pairing)") orelse true;

    // Finance pieces (wallet CLI, trading flow guests, chain mining tools) stay out of images by default.
    // The public export deletes their sources and flips test-finance to false.
    const finance = b.option(bool, "finance", "Include the wallet CLI, trading flow guests and chain mining tools") orelse false;
    const test_finance = b.option(bool, "test-finance", "Build and test the finance pieces (private repo only)") orelse false;

    // Dev fleet only: homelab network defaults (LAN weight fallback from 192.168.1.90/.201, fleet NTP
    // server 192.168.1.201, DHCP hint and static fallback 192.168.1.115). Public images never contact a
    // hard-coded LAN address; they use the public NTP server and a link-local fallback.
    const homelab = b.option(bool, "homelab", "DEV ONLY: homelab fleet network defaults (LAN weights, fleet NTP, 192.168.1.115 fallback)") orelse false;

    // Native Realtek driver before UEFI SNP (default on since 2026-12-04): the dedicated network core (AP 1) owns
    // the NIC and a background core (AP 2) runs LAN downloads (~216 MB/s vs 3-4 MB/s on SNP). Falls back to SNP
    // when the NIC is not Realtek or the native driver gets no link or DHCP lease. -Dnet-native-first=false = SNP only.
    const net_native_first = b.option(bool, "net-native-first", "Native Realtek driver before UEFI SNP (SNP fallback; default true)") orelse true;
    const build_id = b.option([]const u8, "build-id", "Short git commit reported by /health") orelse blk: {
        var code: u8 = 0;
        const out = b.runAllowFail(&.{ "git", "rev-parse", "--short", "HEAD" }, &code, .ignore) catch break :blk "unknown";
        const trimmed = std.mem.trim(u8, out, " \t\r\n");
        break :blk if (trimmed.len > 0) trimmed else "unknown";
    };
    const consumer_opts = featureOptions(b, genomics, wasm, upstream, gfx, auth_reset, open_core, finance, homelab, core_profile, laya, tier2, instella, sovereign, embed, timesfm, asr, net_native_first, build_id);
    // Tests and the host emulator exercise every subsystem, so they always build full.
    const full_opts = featureOptions(b, true, true, true, true, false, true, test_finance, false, false, true, true, true, true, true, true, true, false, build_id);

    // 1. Core Kaos Module (consumer feature set: drives the host emulator, wallet, and UEFI image)
    const kaos_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    kaos_mod.addImport("build_options", consumer_opts);
    // Vendored WebAssembly engine (vendor/wick), one shared module imported as "wick" everywhere.
    const wick_mod = b.createModule(.{ .root_source_file = b.path("vendor/wick/src/wick.zig") });
    kaos_mod.addImport("wick", wick_mod);

    // 2. Native Host Emulator / Node Executable
    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe_mod.addImport("kaos_core", kaos_mod);
    exe_mod.addImport("build_options", consumer_opts);
    exe_mod.addImport("wick", wick_mod);

    const exe = b.addExecutable(.{
        .name = "kaos",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| {
        run_cmd.addArgs(args);
    }
    const run_step = b.step("run", "Run Kaos OS host emulator and consensus node");
    run_step.dependOn(&run_cmd.step);

    // 2b. Sovereign Wallet Utility (finance builds only)
    if (finance) {
        const wallet_mod = b.createModule(.{
            .root_source_file = b.path("tools/wallet.zig"),
            .target = target,
            .optimize = optimize,
        });
        wallet_mod.addImport("kaos_core", kaos_mod);
        wallet_mod.addImport("build_options", consumer_opts);
        wallet_mod.addImport("wick", wick_mod);
        const wallet_exe = b.addExecutable(.{
            .name = "kaos-wallet",
            .root_module = wallet_mod,
        });
        b.installArtifact(wallet_exe);
    }

    // 3. Unit Tests — build the full feature set so every subsystem is exercised.
    const kaos_full_mod = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    kaos_full_mod.addImport("build_options", full_opts);
    kaos_full_mod.addImport("wick", wick_mod);

    // 3b. Freestanding WASM Flow Guests (zig build flow-wasm -> zig-out/flow-wasm/*.wasm)
    const flow_wasm_target = b.resolveTargetQuery(.{
        .cpu_arch = .wasm32,
        .os_tag = .freestanding,
    });
    const flow_wasm_step = b.step("flow-wasm", "Build freestanding KaOS-Flow WASM guests into zig-out/flow-wasm/");

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
    });
    test_mod.addImport("kaos_core", kaos_full_mod);
    test_mod.addImport("wick", wick_mod);
    test_mod.addImport("build_options", full_opts);

    const flow_guests = [_]struct { name: []const u8, import_name: []const u8, finance: bool = false }{
        .{ .name = "flow_probe_guest", .import_name = "flow_probe_guest_wasm" },
        .{ .name = "desk_watchdog", .import_name = "desk_watchdog_wasm", .finance = true },
        .{ .name = "fleet_journal", .import_name = "fleet_journal_wasm", .finance = true },
        .{ .name = "kalshi_agent", .import_name = "kalshi_agent_wasm", .finance = true },
        .{ .name = "alpha_harvester", .import_name = "alpha_harvester_wasm", .finance = true },
        .{ .name = "hbot_intel", .import_name = "hbot_intel_wasm", .finance = true },
        .{ .name = "youtube_harvester", .import_name = "youtube_harvester_wasm" },
    };
    for (flow_guests) |fg| {
        if (fg.finance and !test_finance) continue;
        const wasm_exe = b.addExecutable(.{
            .name = fg.name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("src/flow/guests/{s}.zig", .{fg.name})),
                .target = flow_wasm_target,
                .optimize = .ReleaseSmall,
            }),
        });
        wasm_exe.entry = .disabled;
        wasm_exe.rdynamic = true;
        wasm_exe.stack_size = 16 * 1024;
        wasm_exe.initial_memory = 3 * 65536;
        wasm_exe.max_memory = 8 * 65536;
        const install_fg = b.addInstallArtifact(wasm_exe, .{
            .dest_dir = .{ .override = .{ .custom = "flow-wasm" } },
        });
        flow_wasm_step.dependOn(&install_fg.step);
        test_mod.addAnonymousImport(fg.import_name, .{
            .root_source_file = wasm_exe.getEmittedBin(),
        });
    }

    const test_filter = b.option([]const u8, "test-filter", "Skip tests that do not match any filter");

    const tests = b.addTest(.{
        .root_module = test_mod,
        .filters = if (test_filter) |f| &.{f} else &.{},
        // Zig's own x86 backend (the Linux Debug default) rejects some of the kernel's inline asm.
        .use_llvm = true,
    });
    // Tests build HttpServer on the stack (16 TCP slots x 256 KiB rx_buf, copied by init); the kernel keeps it static.
    tests.stack_size = 64 * 1024 * 1024;
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "Run all Kaos OS unit and property tests");
    test_step.dependOn(&run_tests.step);

    // 3c. Inline tests: the `test` blocks that live inside the kernel source files. `zig build test`
    // compiles only src/tests.zig, so every inline block was dead code. This step uses the same
    // full-feature module as a test root, so Zig collects the inline blocks it reaches.
    const inline_tests = b.addTest(.{
        .root_module = kaos_full_mod,
        .filters = if (test_filter) |f| &.{f} else &.{},
        // Zig's own x86 backend (the Linux Debug default) rejects some of the kernel's inline asm.
        .use_llvm = true,
    });
    const run_inline_tests = b.addRunArtifact(inline_tests);
    const inline_step = b.step("test-inline", "Run the inline test blocks inside the kernel source files");
    inline_step.dependOn(&run_inline_tests.step);
    // The main test step runs the inline blocks too.
    test_step.dependOn(&run_inline_tests.step);

    // 5. Bare-Metal Direct UEFI Target (x86_64-uefi)
    // x86_64_v3 (AVX2/FMA/BMI2): Minisforum Zen 4 and OptiPlex Kaby Lake both have it. AVX state is
    // enabled by the EfiMain / kaos_ap_loop_entry asm stubs before any compiled code runs.
    const uefi_target = b.resolveTargetQuery(.{
        .cpu_arch = .x86_64,
        .os_tag = .uefi,
        .cpu_model = .{ .explicit = &std.Target.x86.cpu.x86_64_v3 },
    });

    const uefi_mod = b.createModule(.{
        .root_source_file = b.path("src/uefi_entry.zig"),
        .target = uefi_target,
        .optimize = .ReleaseSmall,
    });
    uefi_mod.addImport("kaos_core", kaos_mod);
    uefi_mod.addImport("build_options", consumer_opts);
    uefi_mod.addImport("wick", wick_mod);

    const uefi_exe = b.addExecutable(.{
        .name = "BOOTX64",
        .root_module = uefi_mod,
    });

    // SIMD lab kernels: one source compiled for three CPU tiers and linked into the same image;
    // src/kernel/simd_lab.zig picks a tier at run time (CPUID + XCR0), so the image still runs on
    // CPUs without AVX2/AVX-512.
    const SimdTier = struct { name: []const u8, model: *const std.Target.Cpu.Model };
    const simd_tiers = [_]SimdTier{
        .{ .name = "baseline", .model = &std.Target.x86.cpu.x86_64 },
        .{ .name = "avx2", .model = &std.Target.x86.cpu.x86_64_v3 },
        .{ .name = "zen4", .model = &std.Target.x86.cpu.znver4 },
    };
    for (simd_tiers) |t| {
        const obj = b.addObject(.{
            .name = b.fmt("simd_{s}", .{t.name}),
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("src/simd/obj_{s}.zig", .{t.name})),
                .target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .uefi, .cpu_model = .{ .explicit = t.model } }),
                .optimize = .ReleaseFast,
            }),
        });
        uefi_exe.root_module.addObject(obj);
    }

    const install_uefi = b.addInstallArtifact(uefi_exe, .{});
    const uefi_step = b.step("uefi", "Build bare-metal x86_64 Direct UEFI BOOTX64.EFI");
    uefi_step.dependOn(&install_uefi.step);

    // 6. KaOS-Z Hardware Driver Generation & Drift Guard Steps
    const gen_drivers_cmd = b.addSystemCommand(&.{
        "python",
        "tools/kz/kz_compiler.py",
        "tools/kz/kaos_micro_kernel.kz",
        "src/kernel/kz_drivers.zig",
        "--target",
        "module",
    });
    const gen_drivers_step = b.step("gen-drivers", "Regenerate src/kernel/kz_drivers.zig from tools/kz/kaos_micro_kernel.kz");
    gen_drivers_step.dependOn(&gen_drivers_cmd.step);

    const check_drivers_cmd = b.addSystemCommand(&.{
        "python",
        "tools/kz/check_drivers.py",
    });
    const check_drivers_step = b.step("check-drivers", "Verify committed src/kernel/kz_drivers.zig matches tools/kz/kaos_micro_kernel.kz");
    check_drivers_step.dependOn(&check_drivers_cmd.step);

    // 7. Standalone appliance: one gate over the native stack.
    // .ksf host verifier: zig build ksf-verify -- path/to/reese.ksf
    const ksf_verify_exe = b.addExecutable(.{
        .name = "ksf-verify",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/ksf_verify.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
            .imports = &.{.{ .name = "ksf", .module = b.createModule(.{ .root_source_file = b.path("src/kernel/ksf.zig") }) }},
        }),
    });
    const run_ksf_verify = b.addRunArtifact(ksf_verify_exe);
    if (b.args) |args| run_ksf_verify.addArgs(args);
    b.step("ksf-verify", "Verify a .ksf image layout (zig build ksf-verify -- file.ksf)").dependOn(&run_ksf_verify.step);

    const ksf_tokcheck_exe = b.addExecutable(.{
        .name = "ksf-tokcheck",
        .root_module = b.createModule(.{
            .root_source_file = b.path("tools/ksf_tokcheck.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
            .imports = &.{
                .{ .name = "ksf", .module = b.createModule(.{ .root_source_file = b.path("src/kernel/ksf.zig") }) },
                .{ .name = "bpe", .module = b.createModule(.{ .root_source_file = b.path("src/kernel/bpe.zig") }) },
            },
        }),
    });
    const run_ksf_tokcheck = b.addRunArtifact(ksf_tokcheck_exe);
    if (b.args) |args| run_ksf_tokcheck.addArgs(args);
    b.step("ksf-tokcheck", "Tokenize lines with a .ksf tokenizer, cut vs full merges (zig build ksf-tokcheck -- file.ksf lines.txt)").dependOn(&run_ksf_tokcheck.step);

    // Appliance media: zig build image -- --ksf reese.ksf [--efi ...] [--out kyaotik.img]
    const image_mod = b.createModule(.{
        .root_source_file = b.path("tools/kyaotik_image.zig"),
        .target = b.graph.host,
        .optimize = .ReleaseSafe,
    });
    image_mod.addImport("kaos", kaos_full_mod);
    const image_exe = b.addExecutable(.{ .name = "kyaotik-image", .root_module = image_mod });
    const run_image = b.addRunArtifact(image_exe);
    run_image.step.dependOn(&install_uefi.step); // package the BOOTX64.EFI from this build
    if (b.args) |args| run_image.addArgs(args);
    b.step("image", "Build kyaotik.img (MBR + FAT32 ESP + Kyaotik metadata + Reese in slot 1)").dependOn(&run_image.step);
    const image_test_mod = b.createModule(.{ .root_source_file = b.path("tools/kyaotik_image.zig"), .target = target, .optimize = optimize });
    image_test_mod.addImport("kaos", kaos_full_mod);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = image_test_mod, .use_llvm = true })).step);
    // Forge curriculum judge: zig build astra-eval -- --tasks tasks.jsonl [--out results.jsonl] [--vm astra-zig]
    const astra_eval_mod = b.createModule(.{ .root_source_file = b.path("tools/astra_eval.zig"), .target = b.graph.host, .optimize = .ReleaseSafe });
    astra_eval_mod.addImport("kaos", kaos_full_mod);
    const run_astra_eval = b.addRunArtifact(b.addExecutable(.{ .name = "astra-eval", .root_module = astra_eval_mod }));
    if (b.args) |args| run_astra_eval.addArgs(args);
    b.step("astra-eval", "Judge Astra curriculum candidates against hidden inputs (Wick + Astra VM)").dependOn(&run_astra_eval.step);
    // Host Reese decoder (kernel tier2 path): zig build reese-host -Doptimize=ReleaseFast -- gen file.ksf probes.jsonl out.jsonl
    // -Dtarget picks the OS (e.g. x86_64-freebsd); `zig build reese-host-bin` installs it without running.
    const reese_host_mod = b.createModule(.{ .root_source_file = b.path("tools/reese_host.zig"), .target = target, .optimize = .ReleaseFast });
    reese_host_mod.addImport("kaos", kaos_full_mod);
    const reese_host_exe = b.addExecutable(.{ .name = "reese-host", .root_module = reese_host_mod });
    b.step("reese-host-bin", "Build the host Reese decoder for -Dtarget without running it").dependOn(&b.addInstallArtifact(reese_host_exe, .{}).step);
    const run_reese_host = b.addRunArtifact(reese_host_exe);
    if (b.args) |args| run_reese_host.addArgs(args);
    b.step("reese-host", "Run the kernel Reese decoder on the host (tok | logits | gen)").dependOn(&run_reese_host.step);
    const astra_eval_test_mod = b.createModule(.{ .root_source_file = b.path("tools/astra_eval.zig"), .target = target, .optimize = optimize });
    astra_eval_test_mod.addImport("kaos", kaos_full_mod);
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = astra_eval_test_mod, .use_llvm = true })).step);
    const mdns_test_mod = b.createModule(.{ .root_source_file = b.path("src/kernel/mdns.zig"), .target = target, .optimize = optimize });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = mdns_test_mod, .use_llvm = true })).step);
    const kosta_test_mod = b.createModule(.{ .root_source_file = b.path("src/kernel/kosta.zig"), .target = target, .optimize = optimize });
    test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = kosta_test_mod, .use_llvm = true })).step);

    // zig build appliance: .kz drift guard + full test suite + UEFI image.
    const appliance_step = b.step("appliance", "Build the standalone AI appliance BOOTX64.EFI (kz drift guard, tests)");
    appliance_step.dependOn(&check_drivers_cmd.step);
    // Tests run as plain `zig build test` (Debug), independent of the image's -Doptimize.
    // Module 37's cycle budget is set for that config and fails under ReleaseSmall.
    appliance_step.dependOn(&b.addSystemCommand(&.{ b.graph.zig_exe, "build", "test", "--summary", "none" }).step);
    appliance_step.dependOn(&install_uefi.step);
}
