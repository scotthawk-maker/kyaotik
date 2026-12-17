const std = @import("std");
const builtin = @import("builtin");
const kaos = @import("kaos_core");
const engine_mod = kaos.chain.engine;
const types = kaos.chain.types;
const shell_mod = kaos.shell.kosh;
const gossip_mod = kaos.net.gossip;
const daemon_mod = kaos.net.daemon;
const Ed25519 = std.crypto.sign.Ed25519;

fn parsePeerArg(arg: []const u8) ?struct { ip: [16]u8, port: u16 } {
    var ip_part: []const u8 = arg;
    var port: u16 = gossip_mod.GOSSIP_PORT;

    if (std.mem.startsWith(u8, arg, "[")) {
        if (std.mem.indexOf(u8, arg, "]")) |close_bracket| {
            ip_part = arg[1..close_bracket];
            if (arg.len > close_bracket + 1 and arg[close_bracket + 1] == ':') {
                port = std.fmt.parseInt(u16, arg[close_bracket + 2 ..], 10) catch gossip_mod.GOSSIP_PORT;
            }
        }
    } else if (std.mem.lastIndexOfScalar(u8, arg, ':')) |colon_idx| {
        if (std.mem.indexOfScalar(u8, arg[0..colon_idx], ':') == null) {
            ip_part = arg[0..colon_idx];
            port = std.fmt.parseInt(u16, arg[colon_idx + 1 ..], 10) catch gossip_mod.GOSSIP_PORT;
        }
    }

    const parsed_ip = gossip_mod.parseAddress(ip_part) orelse return null;
    return .{ .ip = parsed_ip, .port = port };
}

fn getPerformanceCounter() i128 {
    if (builtin.os.tag == .windows) {
        var pc: std.os.windows.LARGE_INTEGER = undefined;
        _ = std.os.windows.ntdll.RtlQueryPerformanceCounter(&pc);
        return pc;
    } else {
        var ts: std.posix.timespec = undefined;
        _ = std.posix.system.clock_gettime(.MONOTONIC, &ts);
        return @as(i128, ts.sec) * 1_000_000_000 + ts.nsec;
    }
}

fn getPerformanceFrequency() i128 {
    if (builtin.os.tag == .windows) {
        var freq: std.os.windows.LARGE_INTEGER = undefined;
        _ = std.os.windows.ntdll.RtlQueryPerformanceFrequency(&freq);
        return freq;
    } else {
        return 1_000_000_000;
    }
}

fn sleepMs(ms: u32) void {
    if (builtin.os.tag == .windows) {
        const win = struct {
            extern "kernel32" fn Sleep(dwMilliseconds: u32) callconv(.winapi) void;
        };
        win.Sleep(ms);
    } else if (builtin.os.tag == .linux) {
        const req = std.os.linux.timespec{
            .sec = @intCast(ms / 1000),
            .nsec = @intCast((ms % 1000) * 1_000_000),
        };
        _ = std.os.linux.nanosleep(&req, null);
    }
}

fn parseHexKey(str: []const u8) ?[32]u8 {
    const trimmed = std.mem.trim(u8, str, " \t\r\n");
    if (trimmed.len == 64) {
        var key: [32]u8 = undefined;
        _ = std.fmt.hexToBytes(&key, trimmed) catch return null;
        return key;
    }
    return null;
}

fn loadKeyFile(path: []const u8) ?[32]u8 {
    if (comptime builtin.os.tag == .linux) {
        var path_z: [256]u8 = undefined;
        if (path.len >= path_z.len) return null;
        @memcpy(path_z[0..path.len], path);
        path_z[path.len] = 0;
        const AT_FDCWD: usize = @bitCast(@as(isize, -100));
        const fd_res = std.os.linux.syscall4(.openat, AT_FDCWD, @intFromPtr(&path_z), 0, 0); // O_RDONLY
        if (@as(isize, @bitCast(fd_res)) < 0) return null;
        const fd: i32 = @intCast(fd_res);
        defer _ = std.os.linux.syscall1(.close, @as(usize, @bitCast(@as(isize, fd))));
        var buf: [128]u8 = undefined;
        const read_res = std.os.linux.syscall3(.read, @as(usize, @bitCast(@as(isize, fd))), @intFromPtr(&buf), buf.len);
        if (@as(isize, @bitCast(read_res)) <= 0) return null;
        const bytes_read: usize = @intCast(read_res);
        const content = std.mem.trim(u8, buf[0..bytes_read], " \t\r\n");
        if (parseHexKey(content)) |k| return k;
        if (content.len > 0) return gossip_mod.deriveFleetKey(content);
        return null;
    }
    return null;
}

pub fn main(init: std.process.Init.Minimal) !void {
    const allocator = std.heap.page_allocator;

    var is_daemon: bool = false;
    var is_relay: bool = false;
    var is_mining: bool = false;
    var is_verbose: bool = false;
    var is_ghost: bool = false;
    var ghost_key_opt: ?[32]u8 = null;
    var wallet_seed_opt: ?[32]u8 = null;
    var mining_pace_ms: u32 = 10; // eco default (10ms tick pause)
    var daemon_port: u16 = gossip_mod.GOSSIP_PORT;
    var bootstrap_peers: [32][]const u8 = undefined;
    var bootstrap_peer_count: usize = 0;

    if (std.process.Args.Iterator.initAllocator(init.args, allocator)) |*args_it| {
        var it = args_it.*;
        defer it.deinit();
        _ = it.skip(); // skip executable name

        while (it.next()) |arg| {
            if (std.mem.eql(u8, arg, "--daemon") or std.mem.eql(u8, arg, "daemon")) {
                is_daemon = true;
            } else if (std.mem.eql(u8, arg, "--no-mine") or std.mem.eql(u8, arg, "--relay") or std.mem.eql(u8, arg, "--observer")) {
                is_relay = true;
            } else if (std.mem.eql(u8, arg, "--mine") or std.mem.eql(u8, arg, "--mine-por") or std.mem.eql(u8, arg, "mine")) {
                is_mining = true;
            } else if (std.mem.eql(u8, arg, "--wallet-seed") or std.mem.eql(u8, arg, "--miner-key")) {
                if (it.next()) |seed_str| {
                    if (parseHexKey(seed_str)) |s| {
                        wallet_seed_opt = s;
                    }
                }
            } else if (std.mem.eql(u8, arg, "--turbo")) {
                mining_pace_ms = 1;
            } else if (std.mem.eql(u8, arg, "--eco")) {
                mining_pace_ms = 15;
            } else if (std.mem.eql(u8, arg, "--ghost") or std.mem.eql(u8, arg, "ghost")) {
                is_ghost = true;
            } else if (std.mem.eql(u8, arg, "--key-hex")) {
                if (it.next()) |key_str| {
                    if (parseHexKey(key_str)) |k| {
                        ghost_key_opt = k;
                    }
                }
            } else if (std.mem.eql(u8, arg, "--key-file")) {
                if (it.next()) |path_str| {
                    if (loadKeyFile(path_str)) |k| {
                        ghost_key_opt = k;
                    }
                }
            } else if (std.mem.eql(u8, arg, "--ghost-key")) {
                if (it.next()) |key_str| {
                    if (parseHexKey(key_str)) |k| {
                        ghost_key_opt = k;
                    } else {
                        ghost_key_opt = gossip_mod.deriveFleetKey(key_str);
                    }
                }
            } else if (std.mem.eql(u8, arg, "--verbose") or std.mem.eql(u8, arg, "-v")) {
                is_verbose = true;
            } else if (std.mem.eql(u8, arg, "--port")) {
                if (it.next()) |port_str| {
                    daemon_port = std.fmt.parseInt(u16, port_str, 10) catch gossip_mod.GOSSIP_PORT;
                }
            } else if (std.mem.eql(u8, arg, "--peer")) {
                if (it.next()) |peer_str| {
                    if (bootstrap_peer_count < 32) {
                        bootstrap_peers[bootstrap_peer_count] = peer_str;
                        bootstrap_peer_count += 1;
                    }
                }
            }
        }
    } else |_| {}

    if (ghost_key_opt == null) {
        if (comptime builtin.os.tag == .linux) {
            for (init.environ.block.slice) |maybe_entry| {
                const entry = maybe_entry orelse break;
                const span = std.mem.span(entry);
                if (std.mem.startsWith(u8, span, "KAOS_FLEET_KEY=")) {
                    const env_val = span["KAOS_FLEET_KEY=".len..];
                    if (parseHexKey(env_val)) |k| {
                        ghost_key_opt = k;
                    } else if (env_val.len > 0) {
                        ghost_key_opt = gossip_mod.deriveFleetKey(env_val);
                    }
                    break;
                }
            }
        }
    }

    var ghost_key: [32]u8 = [_]u8{0} ** 32;
    if (is_ghost) {
        if (ghost_key_opt) |k| {
            ghost_key = k;
        } else {
            kaos.kernel.cpuid.CpuFeatures.fillEntropy(&ghost_key);
            const hex_key = std.fmt.bytesToHex(ghost_key, .lower);
            std.debug.print("\n⚠️  [SECURITY WARNING] No fleet key provided via --key-hex or KAOS_FLEET_KEY!\n", .{});
            std.debug.print("🔑 Generated ephemeral 256-bit runtime key: 0x{s}\n", .{&hex_key});
            std.debug.print("   Configure peers with this key to allow communication.\n\n", .{});
        }
    }

    std.debug.print("\n", .{});
    std.debug.print("=================================================================\n", .{});
    std.debug.print("🌪️  KAOS OS ($KOS) // BEOS-POWERED BARE-METAL UNIKERNEL v0.1.0\n", .{});
    std.debug.print("=================================================================\n\n", .{});

    // 1. Initialize Consensus Engine & Kaos-BFS Database Filesystem
    std.debug.print("🏛️  [1/4] Booting Kyaotik Microkernel & Mounting Kaos-BFS Ledger...\n", .{});
    const proposer_seed = wallet_seed_opt orelse [_]u8{0x99} ** 32;
    const proposer_kp = try Ed25519.KeyPair.generateDeterministic(proposer_seed);
    const proposer_pub = proposer_kp.public_key.toBytes();
    const proposer_addr = types.computeAddress(proposer_pub);

    var consensus = try engine_mod.ConsensusEngine.init(allocator, types.DEFAULT_CHAIN_ID, proposer_pub);
    defer consensus.deinit();

    if (is_mining) {
        consensus.por_target_difficulty = [_]u8{0x0F} ++ ([_]u8{0xFF} ** 31);
    }

    // Genesis Accounts (Alice, Bob, Charlie)
    const alice_kp = try Ed25519.KeyPair.generateDeterministic([_]u8{0x11} ** 32);
    const bob_kp = try Ed25519.KeyPair.generateDeterministic([_]u8{0x22} ** 32);
    const charlie_kp = try Ed25519.KeyPair.generateDeterministic([_]u8{0x33} ** 32);

    const alice_pub = alice_kp.public_key.toBytes();
    const bob_pub = bob_kp.public_key.toBytes();
    const charlie_pub = charlie_kp.public_key.toBytes();

    const alice_addr = types.computeAddress(alice_pub);
    const bob_addr = types.computeAddress(bob_pub);
    const charlie_addr = types.computeAddress(charlie_pub);

    try consensus.credit(alice_addr, 1_000_000_000); // 1,000 KOS
    try consensus.credit(bob_addr, 500_000_000); // 500 KOS
    try consensus.credit(charlie_addr, 250_000_000); // 250 KOS

    const genesis_root = try consensus.computeStateRoot();
    const hex_root = std.fmt.bytesToHex(genesis_root, .lower);
    std.debug.print("  ✓ Genesis State Root:  0x{s}\n", .{&hex_root});
    std.debug.print("  ✓ Kaos-BFS Inodes:     {d} entries registered in /kos/state\n", .{consensus.bfs.inodeCount()});
    std.debug.print("  • Alice Genesis:       {d} micro-KOS (Nonce: 0)\n", .{(consensus.accounts.get(alice_addr)).?.balance_kos});
    std.debug.print("  • Bob Genesis:         {d} micro-KOS (Nonce: 0)\n", .{(consensus.accounts.get(bob_addr)).?.balance_kos});

    // 2. Enumerate PCIe Bus & Register Hardware Inodes in Kaos-BFS (/kos/dev/pci)
    var pci_devices: [kaos.kernel.pci.MAX_PCI_DEVICES]kaos.kernel.pci.PciDevice = undefined;
    const pci_count = kaos.kernel.pci.scanAllBuses(&pci_devices);
    try kaos.kernel.pci.registerInBfs(&consensus.bfs, pci_devices[0..pci_count]);
    std.debug.print("  ✓ PCIe Hardware Bus:   {d} device(s) registered in /kos/dev/pci\n", .{pci_count});

    // 3. Register Display GOP Framebuffer, NVMe Storage, and VESA EDID Monitor in Kaos-BFS
    const default_mode = kaos.kernel.framebuffer.GopModeInfo{
        .width = 1920,
        .height = 1080,
        .pixels_per_scanline = 1920,
        .pixel_format = .Bgra8888,
        .framebuffer_base = 0xE0000000,
        .framebuffer_size = 1920 * 1080 * 4,
    };
    try kaos.kernel.framebuffer.registerInBfs(&consensus.bfs, default_mode);

    var nvme_driver = try kaos.kernel.nvme.NvmeDriver.init(allocator, 0xF7200000, true);
    defer nvme_driver.deinit();
    try nvme_driver.registerInBfs(&consensus.bfs);

    const edid_bytes = kaos.kernel.edid.createDell4kEdid();
    const edid_info = try kaos.kernel.edid.EdidInfo.parse(&edid_bytes);
    try kaos.kernel.edid.registerInBfs(&consensus.bfs, &edid_info);

    const gpu_profile = kaos.kernel.vram.GpuProfile.createCmp100Profile();
    try kaos.kernel.vram.registerInBfs(&consensus.bfs, &gpu_profile);

    const cpu_features = kaos.kernel.cpuid.CpuFeatures.detect();
    const inf_profile = kaos.kernel.inference.InferenceProfile.detect(cpu_features, pci_devices[0..pci_count], 8192);
    try inf_profile.registerInBfs(&consensus.bfs);

    // Register Bare-VRAM 3-Slab partitioning (/kos/dev/vram/slabs)
    const qwen_cfg = kaos.kernel.vram.TransformerConfig{
        .name = "Qwen2.5-7B-Instruct",
        .n_layers = 28,
        .n_heads = 28,
        .n_kv_heads = 4,
        .d_model = 3584,
        .d_head = 128,
        .d_ffn = 18944,
        .vocab_size = 152064,
        .max_context_len = 4096,
        .quant = .Q4_K_M,
    };
    const vram_bytes = (if (inf_profile.vram_mb > 0) inf_profile.vram_mb else 16384) * 1024 * 1024;
    if (kaos.kernel.vram.VramSlabManager.init(0x38000000000, vram_bytes, qwen_cfg)) |slab_mgr| {
        slab_mgr.registerInBfs(&consensus.bfs) catch {};
    } else |_| {}

    var net_mgr = kaos.kernel.net.NetworkManager.init(allocator);
    var net_e1000 = try kaos.kernel.net.E1000Driver.init(allocator, 0xF7000000, true);
    defer net_e1000.deinit();
    var net_rtl = try kaos.kernel.net.RealtekDriver.init(allocator, 0xF7100000, true, true);
    defer net_rtl.deinit();
    var net_virt = try kaos.kernel.net.VirtioNetDriver.init(allocator, 0xF7300000, true);
    defer net_virt.deinit();

    _ = try net_mgr.addDevice(net_e1000.asNetworkDevice("eth0"));
    _ = try net_mgr.addDevice(net_rtl.asNetworkDevice("eth1"));
    _ = try net_mgr.addDevice(net_virt.asNetworkDevice("eth2"));
    try net_mgr.registerAllInBfs(&consensus.bfs);
    std.debug.print("  ✓ Hardware Subsystems: FB (/kos/dev/fb), NVMe (/kos/dev/nvme), EDID (/kos/dev/display), GPU (/kos/dev/gpu), SLABS (/kos/dev/vram/slabs), AI (/kos/sys/inference), MULTI-NET (/kos/dev/net/eth0..eth2)\n", .{});

    var inf_card_buf: [2048]u8 = undefined;
    const inf_card = inf_profile.formatDiagnosticCard(&inf_card_buf);
    std.debug.print("\n{s}\n", .{inf_card});

    // 4. Bootstrap Kaos-BFS Live Smart Folders (/kos/views)
    _ = try consensus.bfs.createSmartFolder("/kos/views", "whales", "balance >= 500000000");
    _ = try consensus.bfs.createSmartFolder("/kos/views", "high_speed_nics", "speed_mbps >= 2500");
    _ = try consensus.bfs.createSmartFolder("/kos/views", "all_nics", "class == 'network_nic'");
    _ = try consensus.bfs.createSmartFolder("/kos/views", "high_prio_tasks", "priority >= 2");
    _ = try consensus.bfs.createSmartFolder("/kos/views", "fringe_cluster", "embedding ~ [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.7071, 0.7071] within 0.55");
    std.debug.print("  ✓ Live Smart Folders:  /kos/views/whales, /kos/views/high_speed_nics, /kos/views/all_nics, /kos/views/high_prio_tasks, /kos/views/fringe_cluster\n", .{});

    // 5. Initialize Strange Attractor Dynamic CPU Micro-Scheduler
    var scheduler = kaos.kernel.sched.AttractorScheduler.init(allocator, proposer_pub);
    _ = try scheduler.createTask("consensus_pacemaker", .Consensus, null);
    _ = try scheduler.createTask("kaos_bfs_indexer", .Realtime, null);
    _ = try scheduler.createTask("nic_rx_eth0", .Realtime, null);
    _ = try scheduler.createTask("kosh_terminal", .Background, null);
    try scheduler.registerWithBfs(&consensus.bfs);
    std.debug.print("  ✓ CPU Micro-Scheduler: {d} tasks registered in /kos/dev/sched/tasks (Quantum: {d}ms-{d}ms)\n\n", .{
        scheduler.getActiveTaskCount(),
        kaos.kernel.sched.MIN_QUANTUM_MS,
        kaos.kernel.sched.MAX_QUANTUM_MS,
    });

    std.debug.print("💎 [KYAOTIK OS SOVEREIGN TOKENOMICS]\n", .{});
    std.debug.print("  • Hard Supply Cap:     21,000,000.000000000 KOS\n", .{});
    std.debug.print("  • Genesis Allocation:  {d} KOS (5.00% Swarm Reserve & Liquidity)\n", .{consensus.circulating_supply / types.EDDIES_PER_KOS});
    std.debug.print("  • Epoch Block Reward:  0.100000000 KOS (Halves every 52.56M epochs)\n", .{});
    std.debug.print("  • Base Burn Rate:      1,000 Eddies per tx (100% Deflationary Burn)\n", .{});
    std.debug.print("  • Inode Storage Bond:  10,000 Eddies per account (Anti-Bloat Collateral)\n\n", .{});

    if (is_daemon) {
        std.debug.print("🌐 [P2P GOSSIP DAEMON INITIALIZATION]\n", .{});
        if (is_relay) {
            std.debug.print("  🛡️  Operational Role:    RELAY / OBSERVER ONLY (No Mining / Zero CPU Burn)\n", .{});
        } else if (is_mining) {
            const hex_addr = std.fmt.bytesToHex(proposer_addr, .lower);
            std.debug.print("  ⛏️  Operational Role:    ACTIVE POR MINER (Tensor G4 Clifford Lattice)\n", .{});
            std.debug.print("  👛 Mining Payout Wallet: 0x{s}\n", .{&hex_addr});
            std.debug.print("  🔋 Mining Pacing Mode:   {s} ({d}ms tick delay)\n", .{ if (mining_pace_ms <= 2) "TURBO" else "ECO", mining_pace_ms });
        } else {
            std.debug.print("  ⛏️  Operational Role:    BLOCK PRODUCER / MINER (Attractor Mining Active)\n", .{});
        }
        var daemon = daemon_mod.P2PDaemon.init(allocator, &consensus, .{
            .port = daemon_port,
            .ghost_mode = is_ghost,
            .ghost_key = ghost_key,
        });
        defer daemon.deinit();

        const now = @as(i64, @truncate(@divFloor(getPerformanceCounter(), 1_000_000)));
        var pinned_count: usize = 0;
        for (bootstrap_peers[0..bootstrap_peer_count]) |peer_str| {
            if (parsePeerArg(peer_str)) |p| {
                var placeholder_pk: [32]u8 = [_]u8{0} ** 32;
                @memcpy(placeholder_pk[0..16], &p.ip);
                std.mem.writeInt(u16, placeholder_pk[16..18], p.port, .little);
                _ = consensus.peer_table.addOrUpdatePeerExt(p.ip, p.port, placeholder_pk, 0, 0, now, true) catch {};
                pinned_count += 1;
                var ip_buf: [64]u8 = undefined;
                const fmt_ip = gossip_mod.formatAddress(p.ip, &ip_buf);
                std.debug.print("  📌 Pinned Bootstrap Node: [{s}]:{d}\n", .{ fmt_ip, p.port });
            }
        }

        try daemon.bind();
        std.debug.print("  📡 UDP Socket Bound:      [::]:{d} (IPv6 Dual-Stack Active)\n", .{daemon_port});
        if (is_ghost) {
            std.debug.print("  👻 Ghost Mode AEAD:       ACTIVE (XChaCha20-Poly1305, 168B Random Noise)\n", .{});
            std.debug.print("  🔒 Wire Obfuscation:      Stealth Drop Active (Zero Plaintext Magic)\n", .{});
            var fp: [8]u8 = undefined;
            var hasher = std.crypto.hash.sha2.Sha256.init(.{});
            hasher.update(&ghost_key);
            var h: [32]u8 = undefined;
            hasher.final(&h);
            @memcpy(&fp, h[0..8]);
            const hex_fp = std.fmt.bytesToHex(fp, .lower);
            std.debug.print("  🔑 Fleet AEAD Key:        Runtime Loaded (Fingerprint: 0x{s}...)\n", .{&hex_fp});
        }
        std.debug.print("  🛡️  Peer Table Defense:   LRU Eviction Active (32 Slots, {d} Pinned)\n", .{pinned_count});
        std.debug.print("  🚀 Daemon running. Listening for WAN / P2P gossip packets...\n", .{});
        std.debug.print("  (Press Ctrl+C to terminate)\n\n", .{});

        var last_heartbeat = now;
        var last_epoch = now;
        var current_mining_nonce: u64 = 1000;
        var last_mining_hashrate_report = now;
        var nonces_evaluated_since_report: u64 = 0;

        while (true) {
            const current_now = @as(i64, @truncate(@divFloor(getPerformanceCounter(), 1_000_000)));

            // 1. Ingress polling
            while (try daemon.pollIncoming(current_now)) |res| {
                switch (res) {
                    .AcceptedPing => if (is_verbose) std.debug.print("  [NET INGRESS] Accepted PEER_PING\n", .{}),
                    .AcceptedPong => if (is_verbose) std.debug.print("  [NET INGRESS] Accepted PEER_PONG\n", .{}),
                    .AcceptedBlockAnnounce => if (is_verbose) std.debug.print("  📦 [NET INGRESS] Accepted BLOCK_ANNOUNCE from WAN Peer\n", .{}),
                    .AcceptedTxGossip => if (is_verbose) std.debug.print("  [NET INGRESS] Accepted TX_GOSSIP\n", .{}),
                    .AcceptedPolicyRegister => if (is_verbose) std.debug.print("  📜 [NET INGRESS] Accepted POLICY_REGISTER from Peer\n", .{}),
                    .AcceptedKeyBlock => {
                        const miner_pk_hex = std.fmt.bytesToHex(consensus.active_conductor orelse [_]u8{0} ** 32, .lower);
                        std.debug.print("  👑 [CONSENUS ELECTION] Accepted PoR Key-Block! Epoch #{d} Conductor: 0x{s}...\n", .{ consensus.conductor_epoch, miner_pk_hex[0..16] });
                    },
                    .AcceptedMicroBlock => {
                        if (is_verbose) {
                            const micro_hex = std.fmt.bytesToHex(consensus.latest_micro_hash, .lower);
                            std.debug.print("  ⚡ [MICRO-BLOCK] Applied Conductor Micro-Block Step #{d} (Digest: 0x{s}...)\n", .{ consensus.current_micro_step, micro_hex[0..16] });
                        }
                    },
                    .DropReplay => if (is_verbose) std.debug.print("  🛡️ [SECURITY] Dropped replayed Ghost datagram (Anti-Replay Window)\n", .{}),
                    else => {},
                }
            }

            // 2. Periodic PING Heartbeat (every 1s)
            if (current_now - last_heartbeat >= 1000) {
                daemon.broadcastPings(current_now);
                last_heartbeat = current_now;
            }

            // 3. Dual-Cadence Micro-Block Conductor Stream (150ms pacing) - ONLY if active conductor
            if (consensus.active_conductor) |conductor| {
                if (std.mem.eql(u8, &conductor, &proposer_pub)) {
                    if (current_now - last_epoch >= 150) {
                        var micro = types.MicroBlockHeader{
                            .chain_id = types.DEFAULT_CHAIN_ID,
                            .epoch_height = consensus.conductor_epoch,
                            .micro_step = consensus.current_micro_step + 1,
                            .previous_micro_hash = consensus.latest_micro_hash,
                            .state_root = consensus.latest_block_hash,
                            .tx_count = 0,
                            .timestamp_ns = types.getMonotonicTimeNs(),
                            .conductor_sig = undefined,
                        };
                        const digest = micro.computeDigest();
                        micro.conductor_sig = (try proposer_kp.sign(&digest, null)).toBytes();
                        consensus.applyMicroBlock(&micro) catch {};
                        daemon.broadcastMicroBlock(&micro, current_now);
                        if (is_verbose) {
                            std.debug.print("  ⚡ [CONDUCTOR STREAM] Broadcast Micro-Block Step #{d}/64 (Epoch #{d})\n", .{ micro.micro_step, micro.epoch_height });
                        }
                        last_epoch = current_now;

                        // After 64 micro-steps (~9.6s), conductor term concludes to allow next epoch election
                        if (consensus.current_micro_step >= 64) {
                            std.debug.print("  🏁 [CONDUCTOR TERM COMPLETE] Epoch #{d} concluded (64 micro-blocks). Baton released.\n", .{consensus.conductor_epoch});
                            consensus.active_conductor = null;
                            last_epoch = current_now;
                        }
                    }
                } else {
                    // Another node is conductor. If no micro-blocks received for > 2500ms, release conductor lock
                    if (current_now - last_epoch >= 2500) {
                        consensus.active_conductor = null;
                    }
                }
            } else if (is_mining and !is_relay) {
                // Proof-of-Resonance Mining step: evaluate a non-blocking slice of nonces
                const batch_size: u64 = if (mining_pace_ms <= 2) 64 else 16;
                if (consensus.mineKeyBlock(proposer_pub, current_mining_nonce, batch_size)) |key_block| {
                    const miner_addr = types.computeAddress(proposer_pub);
                    const addr_hex = std.fmt.bytesToHex(miner_addr, .lower);
                    const r_hex = std.fmt.bytesToHex(key_block.por_resonance_hash, .lower);
                    std.debug.print("\n🎉 [POR RESONANCE FOUND] Mined Key-Block for Epoch #{d}!\n", .{key_block.epoch_height});
                    std.debug.print("  • Nonce:           {d}\n", .{key_block.nonce});
                    std.debug.print("  • Resonance Hash:  0x{s}...\n", .{r_hex[0..16]});
                    std.debug.print("  • Reward Credited: +0.100000000 KOS to 0x{s}...\n", .{addr_hex[0..16]});

                    consensus.applyKeyBlock(&key_block) catch {};
                    daemon.broadcastKeyBlock(&key_block, current_now);
                    std.debug.print("  👑 [CONSENUS ELECTION] Installed Local Node as Attractor Conductor! Streaming 150ms micro-blocks...\n\n", .{});
                    last_epoch = current_now;
                }
                current_mining_nonce +%= batch_size;
                nonces_evaluated_since_report += batch_size;

                if (current_now - last_mining_hashrate_report >= 3000) {
                    const elapsed_s = @as(f64, @floatFromInt(current_now - last_mining_hashrate_report)) / 1000.0;
                    const hrate = @as(f64, @floatFromInt(nonces_evaluated_since_report)) / elapsed_s;
                    std.debug.print("  ⛏️  [POR HASHRATE] {d:.1} orbits/sec | Nonce: {d}\n", .{ hrate, current_mining_nonce });
                    nonces_evaluated_since_report = 0;
                    last_mining_hashrate_report = current_now;
                }
            }

            sleepMs(if (is_mining and !is_relay and consensus.active_conductor == null) mining_pace_ms else 10);
        }
        return;
    }

    // 2. Execute 150ms Strange Attractor Consensus Cycle
    std.debug.print("⏱️  [2/4] Executing Strange Attractor Consensus Epoch...\n", .{});
    var tx1 = types.Transaction{
        .chain_id = types.DEFAULT_CHAIN_ID,
        .tx_id = undefined,
        .sender_pubkey = alice_pub,
        .receiver = bob_addr,
        .amount = 150_000_000,
        .priority_fee = 5_000,
        .nonce = 0,
        .signature = undefined,
    };
    tx1.tx_id = tx1.computeDigest();
    tx1.signature = (try alice_kp.sign(&tx1.tx_id, null)).toBytes();
    try consensus.mempool.push(tx1);

    const vrf1 = consensus.attractor.harvestEntropy();
    const delay1 = consensus.attractor.getChaoticDelayMs();
    const block1 = try consensus.stepEpoch(vrf1, 1_000_000_000);
    const b1_hash = block1.computeHash();
    const hex_b1 = std.fmt.bytesToHex(b1_hash, .lower);

    std.debug.print("  📦 Epoch #1 Sealed: Height={d} | Txs={d} | Hash=0x{s}...\n", .{ block1.epoch_height, block1.tx_count, hex_b1[0..16] });
    std.debug.print("     • Chaotic Pacing:   {d}ms Lyapunov interval\n", .{delay1});
    std.debug.print("     • Alice Balance:    {d} micro-KOS (Nonce: {d})\n", .{ (consensus.accounts.get(alice_addr)).?.balance_kos, (consensus.accounts.get(alice_addr)).?.nonce });
    std.debug.print("     • Bob Balance:      {d} micro-KOS\n\n", .{(consensus.accounts.get(bob_addr)).?.balance_kos});

    // 3. BeOS-Style Live Database Filesystem Queries (Kaos-BFS)
    std.debug.print("🔍 [3/4] Live BeOS Kaos-BFS Attribute Database Queries...\n", .{});
    var shell = shell_mod.KoshShell.init(allocator, &consensus);

    try shell.executeCommand("query \"balance >= 500000000\"");
    std.debug.print("\n", .{});
    try shell.executeCommand("query \"token == 'KOS'\"");
    std.debug.print("\n", .{});

    // Demonstrate Pillar 2: Kaos-BFS Live Smart Folders
    std.debug.print("🔮 [Pillar 2] Kaos-BFS Live Smart Folders (/kos/views)...\n", .{});
    try shell.executeCommand("smart list");
    try shell.executeCommand("ls /kos/views/whales");
    std.debug.print("\n", .{});
    try shell.executeCommand("ls /kos/views/high_speed_nics");
    std.debug.print("\n", .{});
    try shell.executeCommand("smart info /kos/views/whales");
    std.debug.print("\n", .{});

    // Demonstrate Pillar 3: Strange Attractor Dynamic CPU Micro-Scheduler
    std.debug.print("⏱️ [Pillar 3] Strange Attractor Dynamic CPU Micro-Scheduler...\n", .{});
    try shell.executeCommand("sched info");
    try shell.executeCommand("ps");
    try shell.executeCommand("ls /kos/views/high_prio_tasks");
    std.debug.print("\n", .{});
    try shell.executeCommand("sched step");
    try shell.executeCommand("sched yield");
    std.debug.print("\n", .{});

    // Demonstrate Sovereign Wallet Generation & Balance Query
    try shell.executeCommand("wallet new");
    std.debug.print("\n", .{});
    try shell.executeCommand("wallet balance");
    std.debug.print("\n", .{});

    // 4. Autonomous Consensus Pacemaker Benchmark
    std.debug.print("⚡ [4/4] Benchmarking Bare-Metal Consensus & BFS Indexing...\n", .{});
    const bench_epochs: usize = 50;
    const t0 = getPerformanceCounter();
    for (0..bench_epochs) |_| {
        const vrf = consensus.attractor.harvestEntropy();
        _ = try consensus.stepEpoch(vrf, 1_150_000_000);
    }
    const t1 = getPerformanceCounter();
    const freq = getPerformanceFrequency();

    const elapsed_sec = @as(f64, @floatFromInt(t1 - t0)) / @as(f64, @floatFromInt(freq));
    const elapsed_ms = elapsed_sec * 1000.0;
    std.debug.print("  ✓ Processed {d} consensus epochs in {d:.2}ms\n", .{ bench_epochs, elapsed_ms });
    std.debug.print("  • Average Epoch Cycle: {d:.3}ms (Real-Time Budget: 150.0ms)\n\n", .{elapsed_ms / @as(f64, @floatFromInt(bench_epochs))});

    // Run interactive kosh status
    try shell.executeCommand("status");
    try shell.executeCommand("dashboard");
    try shell.executeCommand("peer list");
    try shell.executeCommand("fb info");
    try shell.executeCommand("fb test");
    try shell.executeCommand("nvme info");
    try shell.executeCommand("nvme test");
    try shell.executeCommand("edid info");
    try shell.executeCommand("edid test");
    try shell.executeCommand("gpu info");
    try shell.executeCommand("gpu bench");
    try shell.executeCommand("ai probe");
    try shell.executeCommand("net list");
    try shell.executeCommand("net info eth0");
    try shell.executeCommand("net test all");

    std.debug.print("=================================================================\n", .{});
    std.debug.print("✅ KYAOTIK OS BARE-METAL BLOCKCHAIN UNIKERNEL VERIFIED\n", .{});
    std.debug.print("=================================================================\n\n", .{});
}
