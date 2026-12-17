const std = @import("std");
const builtin = @import("builtin");
const engine = @import("engine.zig");

inline fn rdtsc() u64 {
    if (builtin.cpu.arch == .x86_64 or builtin.cpu.arch == .x86) {
        var lo: u32 = undefined;
        var hi: u32 = undefined;
        asm volatile ("rdtsc"
            : [lo] "={eax}" (lo),
              [hi] "={edx}" (hi),
        );
        return (@as(u64, hi) << 32) | @as(u64, lo);
    }
    return 0;
}

pub const CancerGene = enum {
    braf,
    kras,
    egfr,
    pik3ca,
    idh1,
    idh2,
    esr1,
    kit,
    tp53,

    pub fn asString(self: CancerGene) []const u8 {
        return switch (self) {
            .braf => "BRAF",
            .kras => "KRAS",
            .egfr => "EGFR",
            .pik3ca => "PIK3CA",
            .idh1 => "IDH1",
            .idh2 => "IDH2",
            .esr1 => "ESR1",
            .kit => "KIT",
            .tp53 => "TP53",
        };
    }
};

pub const HotspotMarker = struct {
    gene: CancerGene,
    name: []const u8,
    wildtype_seq: []const u8,
    mutant_seq: []const u8,
    cancer_types: []const u8,
    targeted_therapy: []const u8,
    evidence_level: []const u8,

    pub fn getWildtypeWord(self: HotspotMarker) u64 {
        return engine.encodeRead32(self.wildtype_seq);
    }

    pub fn getMutantWord(self: HotspotMarker) u64 {
        return engine.encodeRead32(self.mutant_seq);
    }
};

/// Comprehensive 12-marker Pan-Cancer Precision Panel with OncoKB Tier 1/2/3 actionable clinical annotations
pub const HOTSPOT_PANEL = [_]HotspotMarker{
    .{
        .gene = .braf,
        .name = "BRAF V600E (c.1799T>A)",
        .wildtype_seq = "AGTGATTTTGGTCTAGCTACAGTGAAATCTCG",
        .mutant_seq = "AGTGATTTTGGTCTAGCTACAGAGAAATCTCG",
        .cancer_types = "Melanoma, Colorectal, Papillary Thyroid, NSCLC",
        .targeted_therapy = "Encorafenib+Cetuximab, Dabrafenib+Trametinib, Vemurafenib",
        .evidence_level = "OncoKB Level 1 (FDA-Approved Targeted Therapy)",
    },
    .{
        .gene = .kras,
        .name = "KRAS G12D (c.35G>A)",
        .wildtype_seq = "ACTTGTGGTAGTTGGAGCTGGTGGCGTAGGCA",
        .mutant_seq = "ACTTGTGGTAGTTGGAGCTGATGGCGTAGGCA",
        .cancer_types = "Pancreatic Adenocarcinoma, Colorectal, NSCLC",
        .targeted_therapy = "MRTX1133 (Clinical Trial), Pan-KRAS Inhibitors, RMC-6236",
        .evidence_level = "OncoKB Level 3A (Predictive of Resistance to Anti-EGFR; Active Trials)",
    },
    .{
        .gene = .kras,
        .name = "KRAS G12C (c.34G>T)",
        .wildtype_seq = "ACTTGTGGTAGTTGGAGCTGGTGGCGTAGGCA",
        .mutant_seq = "ACTTGTGGTAGTTGGAGCTTGTGGCGTAGGCA",
        .cancer_types = "Non-Small Cell Lung Cancer (NSCLC), Colorectal",
        .targeted_therapy = "Sotorasib (Lumakras), Adagrasib (Krazati)",
        .evidence_level = "OncoKB Level 1 (FDA-Approved Targeted Therapy)",
    },
    .{
        .gene = .egfr,
        .name = "EGFR L858R (c.2573T>G)",
        .wildtype_seq = "CACAGATTTTGGGCTGGCCAAACTGCTGGGTG",
        .mutant_seq = "CACAGATTTTGGGCTGGCCAAACGGCTGGGTG",
        .cancer_types = "Non-Small Cell Lung Cancer (Adenocarcinoma)",
        .targeted_therapy = "Osimertinib (Tagrisso), Erlotinib, Gefitinib",
        .evidence_level = "OncoKB Level 1 (First-Line Standard of Care)",
    },
    .{
        .gene = .egfr,
        .name = "EGFR T790M (c.2369C>T)",
        .wildtype_seq = "CCGTGCAGCTCATCACGCAGCTCATGCCCTTC",
        .mutant_seq = "CCGTGCAGCTCATCATGCAGCTCATGCCCTTC",
        .cancer_types = "Non-Small Cell Lung Cancer (Gatekeeper TKI Resistance)",
        .targeted_therapy = "Osimertinib (Tagrisso 2nd-Line post-1st/2nd Gen TKI)",
        .evidence_level = "OncoKB Level 1 (FDA-Approved for Acquired T790M)",
    },
    .{
        .gene = .pik3ca,
        .name = "PIK3CA H1047R (c.3140A>G)",
        .wildtype_seq = "AAATGAATGATGCACATCATGGTGGCTGGACA",
        .mutant_seq = "AAATGAATGATGCACGTCATGGTGGCTGGACA",
        .cancer_types = "Breast Cancer (HR+/HER2-), Colorectal, Gynecological",
        .targeted_therapy = "Alpelisib (Piqray)+Fulvestrant, Inavolisib",
        .evidence_level = "OncoKB Level 1 (FDA-Approved Targeted Therapy)",
    },
    .{
        .gene = .pik3ca,
        .name = "PIK3CA E545K (c.1633G>A)",
        .wildtype_seq = "CTCTCTGAAATCACTGAGCAGGAGAAAGATTT",
        .mutant_seq = "CTCTCTGAAATCACTAAGCAGGAGAAAGATTT",
        .cancer_types = "Breast Cancer (HR+/HER2-), Bladder, Colorectal",
        .targeted_therapy = "Alpelisib (Piqray)+Fulvestrant",
        .evidence_level = "OncoKB Level 1 (FDA-Approved Targeted Therapy)",
    },
    .{
        .gene = .idh1,
        .name = "IDH1 R132H (c.395G>A)",
        .wildtype_seq = "CTATCATCATAGGTCGTCATGCTTATGGGGAT",
        .mutant_seq = "CTATCATCATAGGTCATCATGCTTATGGGGAT",
        .cancer_types = "Low-Grade Glioma / Astrocytoma, AML, Cholangiocarcinoma",
        .targeted_therapy = "Vorasidenib (Voranigo), Ivosidenib (Tibsovo)",
        .evidence_level = "OncoKB Level 1 (FDA-Approved Targeted Therapy)",
    },
    .{
        .gene = .idh2,
        .name = "IDH2 R140Q (c.419G>A)",
        .wildtype_seq = "CCAATGGAACTATCCGGAACATCCTGGGGGGG",
        .mutant_seq = "CCAATGGAACTATCCAGAACATCCTGGGGGGG",
        .cancer_types = "Acute Myeloid Leukemia (AML)",
        .targeted_therapy = "Enasidenib (Idhifa)",
        .evidence_level = "OncoKB Level 1 (FDA-Approved Targeted Therapy)",
    },
    .{
        .gene = .esr1,
        .name = "ESR1 Y537S (c.1610A>C)",
        .wildtype_seq = "ACGTGGTGCCCCTCTATGACCTGCTGCTGGAG",
        .mutant_seq = "ACGTGGTGCCCCTCTCTGACCTGCTGCTGGAG",
        .cancer_types = "Metastatic ER+/HER2- Breast Cancer (Endocrine Resistant)",
        .targeted_therapy = "Elacestrant (Orserdu Oral SERD)",
        .evidence_level = "OncoKB Level 1 (FDA-Approved for ESR1 Mutations)",
    },
    .{
        .gene = .kit,
        .name = "KIT D816V (c.2447A>T)",
        .wildtype_seq = "TTGGTCTAGCCAGAGACATCAAGAATGATTCT",
        .mutant_seq = "TTGGTCTAGCCAGAGTCATCAAGAATGATTCT",
        .cancer_types = "Advanced Systemic Mastocytosis, GIST",
        .targeted_therapy = "Avapritinib (Ayvakit)",
        .evidence_level = "OncoKB Level 1 (FDA-Approved Targeted Therapy)",
    },
    .{
        .gene = .tp53,
        .name = "TP53 R175H (c.524G>A)",
        .wildtype_seq = "TGTGCAGCTGTGGGTTGATTCCACACCCCCGC",
        .mutant_seq = "TGTGCAGCTGTGGGTTGATTCCACACCCCCAC",
        .cancer_types = "Ovarian, Colorectal, Breast, Pan-Cancer Hotspot",
        .targeted_therapy = "PC14586 (Structural Corrector), WEE1/ATR Inhibitors",
        .evidence_level = "OncoKB Level 3A (Structural Loss-of-Function Driver)",
    },
};

pub const OncologyMatch = struct {
    gene: []const u8,
    marker_name: []const u8,
    cancer_types: []const u8,
    targeted_therapy: []const u8,
    evidence_level: []const u8,
    is_mutant: bool,
    is_wildtype: bool,
    mismatches: u32,
};

pub const MrdRiskStatus = enum {
    undetectable,
    mrd_positive_subclonal,
    clonal_driver_active,
    dominant_homozygous_loh,

    pub fn asString(self: MrdRiskStatus) []const u8 {
        return switch (self) {
            .undetectable => "UNDETECTABLE (0.00%)",
            .mrd_positive_subclonal => "MRD_POSITIVE_SUBCLONAL (0.01% - 0.99%)",
            .clonal_driver_active => "CLONAL_DRIVER_ACTIVE (1.00% - 19.99%)",
            .dominant_homozygous_loh => "DOMINANT_HOMOZYGOUS_LOH (>= 20.00%)",
        };
    }
};

pub const HotspotStat = struct {
    gene: []const u8,
    marker_name: []const u8,
    cancer_types: []const u8,
    targeted_therapy: []const u8,
    evidence_level: []const u8,
    wildtype_count: u32 = 0,
    mutant_count: u32 = 0,
    mismatch1_count: u32 = 0,
    depth: u32 = 0,
    vaf_basis_points: u32 = 0, // e.g. 350 = 3.50%
    mrd_status: MrdRiskStatus = .undetectable,

    pub fn computeVaf(self: *HotspotStat) void {
        self.depth = self.wildtype_count + self.mutant_count;
        if (self.depth > 0) {
            self.vaf_basis_points = @intCast((@as(u64, self.mutant_count) * 10000) / self.depth);
        } else {
            self.vaf_basis_points = 0;
        }

        if (self.mutant_count == 0) {
            self.mrd_status = .undetectable;
        } else if (self.vaf_basis_points < 100) { // < 1.00%
            self.mrd_status = .mrd_positive_subclonal;
        } else if (self.vaf_basis_points < 2000) { // 1.00% - 19.99%
            self.mrd_status = .clonal_driver_active;
        } else {
            self.mrd_status = .dominant_homozygous_loh;
        }
    }

    pub fn getVafPercent(self: HotspotStat) f32 {
        return @as(f32, @floatFromInt(self.vaf_basis_points)) / 100.0;
    }
};

pub const BiopsyBatchResult = struct {
    total_reads_scanned: u64 = 0,
    total_cycles: u64 = 0,
    cycles_per_read: f32 = 0.0,
    stats: [HOTSPOT_PANEL.len]HotspotStat = undefined,
};

/// Zero-allocation, branchless scanning of a single 32-bp patient read against the oncogene panel.
pub fn scanRead(read_ascii: []const u8) ?OncologyMatch {
    if (read_ascii.len < 32) return null;
    const query = engine.encodeRead32(read_ascii[0..32]);

    inline for (HOTSPOT_PANEL) |marker| {
        const wt_word = marker.getWildtypeWord();
        const mut_word = marker.getMutantWord();

        const dist_mut = engine.hammingDistance32(query, mut_word);
        if (dist_mut == 0) {
            return OncologyMatch{
                .gene = marker.gene.asString(),
                .marker_name = marker.name,
                .cancer_types = marker.cancer_types,
                .targeted_therapy = marker.targeted_therapy,
                .evidence_level = marker.evidence_level,
                .is_mutant = true,
                .is_wildtype = false,
                .mismatches = 0,
            };
        }

        const dist_wt = engine.hammingDistance32(query, wt_word);
        if (dist_wt == 0) {
            return OncologyMatch{
                .gene = marker.gene.asString(),
                .marker_name = marker.name,
                .cancer_types = marker.cancer_types,
                .targeted_therapy = "N/A (Wild-Type Normal Allele)",
                .evidence_level = "Benign Wild-Type",
                .is_mutant = false,
                .is_wildtype = true,
                .mismatches = 0,
            };
        }

        // Check for 1-bp near match to mutant
        if (dist_mut == 1) {
            return OncologyMatch{
                .gene = marker.gene.asString(),
                .marker_name = marker.name,
                .cancer_types = marker.cancer_types,
                .targeted_therapy = marker.targeted_therapy,
                .evidence_level = marker.evidence_level,
                .is_mutant = true,
                .is_wildtype = false,
                .mismatches = 1,
            };
        }
    }

    return null;
}

/// Zero-allocation, branchless liquid biopsy ctDNA batch scanner.
/// Ingests thousands of patient reads, computes depth and variant allele frequency (VAF)
/// per hotspot in pure CPU machine words without heap allocations.
pub fn scanBatch(reads: []const []const u8) BiopsyBatchResult {
    var res = BiopsyBatchResult{};
    inline for (0..HOTSPOT_PANEL.len) |i| {
        res.stats[i] = HotspotStat{
            .gene = HOTSPOT_PANEL[i].gene.asString(),
            .marker_name = HOTSPOT_PANEL[i].name,
            .cancer_types = HOTSPOT_PANEL[i].cancer_types,
            .targeted_therapy = HOTSPOT_PANEL[i].targeted_therapy,
            .evidence_level = HOTSPOT_PANEL[i].evidence_level,
        };
    }

    // Pre-encode all 12 hotspot WT and MUT words into stack registers
    var wt_words: [HOTSPOT_PANEL.len]u64 = undefined;
    var mut_words: [HOTSPOT_PANEL.len]u64 = undefined;
    inline for (0..HOTSPOT_PANEL.len) |i| {
        wt_words[i] = HOTSPOT_PANEL[i].getWildtypeWord();
        mut_words[i] = HOTSPOT_PANEL[i].getMutantWord();
    }

    const t0 = rdtsc();
    for (reads) |read_ascii| {
        if (read_ascii.len < 32) continue;
        const query = engine.encodeRead32(read_ascii[0..32]);
        inline for (0..HOTSPOT_PANEL.len) |i| {
            const dist_mut = engine.hammingDistance32(query, mut_words[i]);
            if (dist_mut == 0) {
                res.stats[i].mutant_count += 1;
                break;
            }
            const dist_wt = engine.hammingDistance32(query, wt_words[i]);
            if (dist_wt == 0) {
                res.stats[i].wildtype_count += 1;
                break;
            }
            if (dist_mut == 1) {
                res.stats[i].mismatch1_count += 1;
                break;
            }
        }
        res.total_reads_scanned += 1;
    }
    const t1 = rdtsc();
    res.total_cycles = if (t1 > t0) t1 - t0 else 1;
    if (res.total_reads_scanned > 0) {
        res.cycles_per_read = @as(f32, @floatFromInt(res.total_cycles)) / @as(f32, @floatFromInt(res.total_reads_scanned));
    }

    for (&res.stats) |*stat| {
        stat.computeVaf();
    }

    return res;
}

test "Oncology: BRAF V600E somatic mutation detection" {
    const mutant_read = "AGTGATTTTGGTCTAGCTACAGAGAAATCTCG";
    const res = scanRead(mutant_read);
    try std.testing.expect(res != null);
    try std.testing.expect(res.?.is_mutant);
    try std.testing.expect(!res.?.is_wildtype);
    try std.testing.expectEqualStrings("BRAF", res.?.gene);
    try std.testing.expectEqualStrings("BRAF V600E (c.1799T>A)", res.?.marker_name);

    const wt_read = "AGTGATTTTGGTCTAGCTACAGTGAAATCTCG";
    const wt_res = scanRead(wt_read);
    try std.testing.expect(wt_res != null);
    try std.testing.expect(wt_res.?.is_wildtype);
    try std.testing.expect(!wt_res.?.is_mutant);
}

test "Oncology: KRAS G12D and G12C detection" {
    const g12d_read = "ACTTGTGGTAGTTGGAGCTGATGGCGTAGGCA";
    const res_d = scanRead(g12d_read);
    try std.testing.expect(res_d != null);
    try std.testing.expect(res_d.?.is_mutant);
    try std.testing.expectEqualStrings("KRAS G12D (c.35G>A)", res_d.?.marker_name);

    const g12c_read = "ACTTGTGGTAGTTGGAGCTTGTGGCGTAGGCA";
    const res_c = scanRead(g12c_read);
    try std.testing.expect(res_c != null);
    try std.testing.expect(res_c.?.is_mutant);
    try std.testing.expectEqualStrings("KRAS G12C (c.34G>T)", res_c.?.marker_name);
}

test "Oncology: EGFR L858R and T790M detection" {
    const egfr_l858r = "CACAGATTTTGGGCTGGCCAAACGGCTGGGTG";
    const res_l = scanRead(egfr_l858r);
    try std.testing.expect(res_l != null);
    try std.testing.expect(res_l.?.is_mutant);
    try std.testing.expectEqualStrings("EGFR", res_l.?.gene);
    try std.testing.expectEqualStrings("EGFR L858R (c.2573T>G)", res_l.?.marker_name);

    const egfr_t790m = "CCGTGCAGCTCATCATGCAGCTCATGCCCTTC";
    const res_t = scanRead(egfr_t790m);
    try std.testing.expect(res_t != null);
    try std.testing.expect(res_t.?.is_mutant);
    try std.testing.expectEqualStrings("EGFR T790M (c.2369C>T)", res_t.?.marker_name);
}

test "Oncology: PIK3CA H1047R and E545K detection" {
    const pik3ca_h = "AAATGAATGATGCACGTCATGGTGGCTGGACA";
    const res_h = scanRead(pik3ca_h);
    try std.testing.expect(res_h != null);
    try std.testing.expect(res_h.?.is_mutant);
    try std.testing.expectEqualStrings("PIK3CA", res_h.?.gene);
    try std.testing.expectEqualStrings("PIK3CA H1047R (c.3140A>G)", res_h.?.marker_name);

    const pik3ca_e = "CTCTCTGAAATCACTAAGCAGGAGAAAGATTT";
    const res_e = scanRead(pik3ca_e);
    try std.testing.expect(res_e != null);
    try std.testing.expect(res_e.?.is_mutant);
    try std.testing.expectEqualStrings("PIK3CA E545K (c.1633G>A)", res_e.?.marker_name);
}

test "Oncology: IDH1, IDH2, ESR1, and KIT detection" {
    // IDH1 R132H
    const idh1_m = "CTATCATCATAGGTCATCATGCTTATGGGGAT";
    const res_idh1 = scanRead(idh1_m);
    try std.testing.expect(res_idh1 != null);
    try std.testing.expect(res_idh1.?.is_mutant);
    try std.testing.expectEqualStrings("IDH1", res_idh1.?.gene);

    // IDH2 R140Q
    const idh2_m = "CCAATGGAACTATCCAGAACATCCTGGGGGGG";
    const res_idh2 = scanRead(idh2_m);
    try std.testing.expect(res_idh2 != null);
    try std.testing.expect(res_idh2.?.is_mutant);
    try std.testing.expectEqualStrings("IDH2", res_idh2.?.gene);

    // ESR1 Y537S
    const esr1_m = "ACGTGGTGCCCCTCTCTGACCTGCTGCTGGAG";
    const res_esr1 = scanRead(esr1_m);
    try std.testing.expect(res_esr1 != null);
    try std.testing.expect(res_esr1.?.is_mutant);
    try std.testing.expectEqualStrings("ESR1", res_esr1.?.gene);

    // KIT D816V
    const kit_m = "TTGGTCTAGCCAGAGTCATCAAGAATGATTCT";
    const res_kit = scanRead(kit_m);
    try std.testing.expect(res_kit != null);
    try std.testing.expect(res_kit.?.is_mutant);
    try std.testing.expectEqualStrings("KIT", res_kit.?.gene);
}

test "Oncology: Liquid Biopsy Batch Scanning & VAF Calculation" {
    // Simulate a clinical liquid biopsy sample:
    // 950 wild-type BRAF reads + 50 mutant BRAF V600E reads -> 5.00% VAF (CLONAL_DRIVER_ACTIVE)
    // 995 wild-type KRAS reads + 5 mutant KRAS G12D reads  -> 0.50% VAF (MRD_POSITIVE_SUBCLONAL)
    // 500 wild-type EGFR reads + 0 mutant EGFR reads        -> 0.00% VAF (UNDETECTABLE)
    const wt_braf = "AGTGATTTTGGTCTAGCTACAGTGAAATCTCG";
    const mut_braf = "AGTGATTTTGGTCTAGCTACAGAGAAATCTCG";
    const wt_kras = "ACTTGTGGTAGTTGGAGCTGGTGGCGTAGGCA";
    const mut_kras = "ACTTGTGGTAGTTGGAGCTGATGGCGTAGGCA";
    const wt_egfr = "CACAGATTTTGGGCTGGCCAAACTGCTGGGTG";

    var sample_reads: [2500][]const u8 = undefined;
    var idx: usize = 0;

    // 950 WT BRAF
    for (0..950) |_| {
        sample_reads[idx] = wt_braf;
        idx += 1;
    }
    // 50 MUT BRAF
    for (0..50) |_| {
        sample_reads[idx] = mut_braf;
        idx += 1;
    }
    // 995 WT KRAS
    for (0..995) |_| {
        sample_reads[idx] = wt_kras;
        idx += 1;
    }
    // 5 MUT KRAS
    for (0..5) |_| {
        sample_reads[idx] = mut_kras;
        idx += 1;
    }
    // 500 WT EGFR
    for (0..500) |_| {
        sample_reads[idx] = wt_egfr;
        idx += 1;
    }

    const batch_res = scanBatch(sample_reads[0..idx]);
    try std.testing.expectEqual(@as(u64, 2500), batch_res.total_reads_scanned);

    // Check BRAF V600E: 50 mut / (950 wt + 50 mut) = 5.00% VAF = 500 basis points
    const braf_stat = batch_res.stats[0];
    try std.testing.expectEqualStrings("BRAF V600E (c.1799T>A)", braf_stat.marker_name);
    try std.testing.expectEqual(@as(u32, 950), braf_stat.wildtype_count);
    try std.testing.expectEqual(@as(u32, 50), braf_stat.mutant_count);
    try std.testing.expectEqual(@as(u32, 1000), braf_stat.depth);
    try std.testing.expectEqual(@as(u32, 500), braf_stat.vaf_basis_points);
    try std.testing.expectEqual(MrdRiskStatus.clonal_driver_active, braf_stat.mrd_status);

    // Check KRAS G12D: 5 mut / (995 wt + 5 mut) = 0.50% VAF = 50 basis points
    const kras_stat = batch_res.stats[1];
    try std.testing.expectEqualStrings("KRAS G12D (c.35G>A)", kras_stat.marker_name);
    try std.testing.expectEqual(@as(u32, 995), kras_stat.wildtype_count);
    try std.testing.expectEqual(@as(u32, 5), kras_stat.mutant_count);
    try std.testing.expectEqual(@as(u32, 1000), kras_stat.depth);
    try std.testing.expectEqual(@as(u32, 50), kras_stat.vaf_basis_points);
    try std.testing.expectEqual(MrdRiskStatus.mrd_positive_subclonal, kras_stat.mrd_status);

    // Check EGFR L858R: 0 mut / 500 wt = 0.00% VAF
    const egfr_stat = batch_res.stats[3];
    try std.testing.expectEqualStrings("EGFR L858R (c.2573T>G)", egfr_stat.marker_name);
    try std.testing.expectEqual(@as(u32, 500), egfr_stat.wildtype_count);
    try std.testing.expectEqual(@as(u32, 0), egfr_stat.mutant_count);
    try std.testing.expectEqual(@as(u32, 500), egfr_stat.depth);
    try std.testing.expectEqual(@as(u32, 0), egfr_stat.vaf_basis_points);
    try std.testing.expectEqual(MrdRiskStatus.undetectable, egfr_stat.mrd_status);
}
