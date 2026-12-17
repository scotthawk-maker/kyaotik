//! Whisper ASR kernel - phase 2a (whisper base.en).
//!
//! Scope: mel front end (Hann window, 400-point FFT, mel filterbank, log10), the Whisper
//! encoder (two conv1d layers + pre-norm transformer stack), the decoder with cross-attention
//! over the encoder memory, and greedy token sampling.
//!
//! Reference: whisper.cpp v1.9.6 with ggml-base.en.bin. Every numeric detail is mirrored from
//! whisper.cpp so the greedy token ids match the reference run:
//!   - the 400-entry sin/cos table and the recursive Cooley-Tukey FFT with a 25-point DFT base case
//!   - f32 mel filter products accumulated in f64, then log10
//!   - the global max-8.0 clamp and the (x + 4.0) / 4.0 normalisation
//!   - ggml LayerNorm (biased variance), the tanh approximation of GELU, softmax attention
//!
//! No libc: every transcendental (sin, cos, exp, log10, tanh) is implemented in this file.

const std = @import("std");
const llm = @import("llm.zig");

// ---------------------------------------------------------------------------
// constants
// ---------------------------------------------------------------------------

/// STFT window length (whisper WHISPER_N_FFT).
pub const n_fft: usize = 400;
/// STFT hop length (whisper WHISPER_HOP_LENGTH).
pub const hop: usize = 160;
/// Sample rate of the input audio.
pub const sample_rate: usize = 16000;
/// Trailing silence whisper.cpp pads every clip with (30 s).
pub const stage_1_pad: usize = sample_rate * 30;
/// Reflective padding at the head of the clip (frame_size / 2).
pub const stage_2_pad: usize = n_fft / 2;
/// ggml_norm epsilon.
pub const norm_eps: f32 = 1e-5;

/// ggml's q8_0 block: 32 int8 values behind one f16 scale.
pub const qk8_0: usize = 32;
/// Bytes of one q8_0 block (2 byte f16 scale + 32 int8 values).
pub const q8_0_block_bytes: usize = 34;

/// Special token ids of the whisper vocabulary. whisper.cpp derives them from the
/// vocabulary size (whisper_vocab::is_multilingual / num_languages), so a multilingual
/// checkpoint (large-v3-turbo) shifts every id past <|startoftranscript|> by two.
pub const Specials = struct {
    eot: i32 = 50256,
    sot: i32 = 50257,
    /// First language token (always sot + 1).
    lang_first: i32 = 50258,
    /// Number of language tokens (99 for base.en, 100 for multilingual).
    lang_count: usize = 99,
    translate: i32 = 50357,
    transcribe: i32 = 50358,
    solm: i32 = 50359,
    prev: i32 = 50360,
    nosp: i32 = 50361,
    not_: i32 = 50362,
    /// First timestamp token ("begin timestamps").
    beg: i32 = 50363,
};

/// The bare space token, suppressed on the first greedy step.
pub const token_space: i32 = 220;

/// whisper.cpp's language table (index = language id, the token id is sot + 1 + index).
pub const lang_en: usize = 0;

/// whisper.cpp's g_lang keys in id order.
pub const lang_codes = [_][]const u8{
    "en", "zh", "de", "es",  "ru", "ko", "fr", "ja", "pt", "tr",
    "pl", "ca", "nl", "ar",  "sv", "it", "id", "hi", "fi", "vi",
    "he", "uk", "el", "ms",  "cs", "ro", "da", "hu", "ta", "no",
    "th", "ur", "hr", "bg",  "lt", "la", "mi", "ml", "cy", "sk",
    "te", "fa", "lv", "bn",  "sr", "az", "sl", "kn", "et", "mk",
    "br", "eu", "is", "hy",  "ne", "mn", "bs", "kk", "sq", "sw",
    "gl", "mr", "pa", "si",  "km", "sn", "yo", "so", "af", "oc",
    "ka", "be", "tg", "sd",  "gu", "am", "yi", "lo", "uz", "fo",
    "ht", "ps", "tk", "nn",  "mt", "sa", "lb", "my", "bo", "tl",
    "mg", "as", "tt", "haw", "ln", "ha", "ba", "jw", "su", "yue",
};

/// The language id of a language code (english when the code is unknown).
pub fn langId(code: []const u8) usize {
    for (lang_codes, 0..) |c, i| {
        if (std.mem.eql(u8, c, code)) return i;
    }
    return lang_en;
}

pub const LoadError = error{
    BadMagic,
    Truncated,
    UnsupportedType,
    MissingTensor,
    OutOfMemory,
};

// ---------------------------------------------------------------------------
// stage timing (host benchmark)
// ---------------------------------------------------------------------------

/// The per-stage timings of one forward pass. The host benchmark fills it through the
/// `profiler` global; the node leaves `profiler` null, so the kernel reads no clock.
pub const Profiler = struct {
    /// A monotonic nanosecond clock.
    now: *const fn () u64,
    parse_ms: f64 = 0,
    mel_ms: f64 = 0,
    /// The convolution front end of the encoder.
    conv_ms: f64 = 0,
    /// Per encoder layer: the attention part, the feed forward part and the total.
    enc_attn_ms: [64]f64 = @splat(0.0),
    /// Per encoder layer: the softmax of the self attention.
    enc_attn_soft_ms: [64]f64 = @splat(0.0),
    /// Per encoder layer: the self attention core (the scores, the softmax and the sum).
    enc_attn_core_ms: [64]f64 = @splat(0.0),
    enc_ffn_ms: [64]f64 = @splat(0.0),
    enc_layer_ms: [64]f64 = @splat(0.0),
    enc_total_ms: f64 = 0,
    /// The cross attention memory of the decoder.
    dec_kv_ms: f64 = 0,
    /// Per decoder step: the self attention, the cross attention, the feed forward, the
    /// vocabulary projection, the whole step and the sampler.
    dec_self_ms: [256]f64 = @splat(0.0),
    dec_cross_ms: [256]f64 = @splat(0.0),
    dec_ffn_ms: [256]f64 = @splat(0.0),
    dec_logits_ms: [256]f64 = @splat(0.0),
    dec_step_ms: [256]f64 = @splat(0.0),
    sampler_ms: [256]f64 = @splat(0.0),
    n_layers: usize = 0,
    n_steps: usize = 0,
};

/// The active profiler. Null on the node.
pub var profiler: ?*Profiler = null;

/// When true the encoder runs only over the mel frames that carry audio. whisper.cpp always
/// encodes 1500 positions (the tail of the window is silence), so this changes the numbers.
pub var truncate_encoder: bool = false;

/// The current time in nanoseconds (0 when nothing is profiling).
inline fn tick() u64 {
    return if (profiler) |p| p.now() else 0;
}

/// The milliseconds that passed since `t0`.
inline fn since(t0: u64) f64 {
    return @as(f64, @floatFromInt(tick() - t0)) / 1e6;
}

/// The profile slot of a decoder step (the position is the step index).
inline fn profSlot(pos: usize) usize {
    return if (pos < 256) pos else 255;
}

// ---------------------------------------------------------------------------
// math (no libc, no compiler-rt transcendentals)
// ---------------------------------------------------------------------------

const pi: f64 = 3.141592653589793;
const ln2: f64 = 0.6931471805599453;
const ln10: f64 = 2.302585092994046;
const log2e: f64 = 1.4426950408889634;

/// sin(x) with a Taylor series on the reduced argument (|r| <= pi/2).
pub fn sinF(x: f64) f64 {
    const k = @round(x / pi);
    const r = x - k * pi;
    const r2 = r * r;
    var term = r;
    var sum = r;
    var n: usize = 1;
    while (n < 10) : (n += 1) {
        term *= -r2 / @as(f64, @floatFromInt(2 * n * (2 * n + 1)));
        sum += term;
    }
    const ki = @as(i64, @intFromFloat(k));
    return if (@rem(ki, 2) == 0) sum else -sum;
}

/// cos(x) = sin(x + pi/2).
pub fn cosF(x: f64) f64 {
    return sinF(x + pi / 2.0);
}

/// log10(x) for x > 0 (frexp decomposition + atanh series).
pub fn log10F(x: f64) f64 {
    if (!(x > 0.0)) return -std.math.inf(f64);
    const bits: u64 = @bitCast(x);
    const raw_exp: i32 = @intCast((bits >> 52) & 0x7ff);
    var e: i32 = 0;
    var m: f64 = undefined;
    if (raw_exp == 0) {
        m = x;
        e = -1022;
        while (m < 1.0) : (e -= 1) {
            m *= 2.0;
        }
    } else {
        e = raw_exp - 1023;
        m = @bitCast(@as(u64, bits & 0x000f_ffff_ffff_ffff) | 0x3ff0_0000_0000_0000);
    }
    const s = (m - 1.0) / (m + 1.0);
    const s2 = s * s;
    var term = s;
    var sum = s;
    var n: usize = 1;
    while (n <= 16) : (n += 1) {
        term *= s2;
        sum += term / @as(f64, @floatFromInt(2 * n + 1));
    }
    const ln_m = 2.0 * sum;
    return (e * ln2 + ln_m) / ln10;
}

/// exp(x) (range reduction + Taylor series).
pub fn expF(x: f64) f64 {
    if (std.math.isNan(x)) return x;
    if (x < -745.0) return 0.0;
    if (x > 709.0) return std.math.inf(f64);
    const kf = @round(x * log2e);
    const k: i32 = @intFromFloat(kf);
    const r = x - @as(f64, @floatFromInt(k)) * ln2;
    var term: f64 = 1.0;
    var sum: f64 = 1.0;
    var n: usize = 1;
    while (n < 16) : (n += 1) {
        term *= r / @as(f64, @floatFromInt(n));
        sum += term;
    }
    return sum * std.math.ldexp(@as(f64, 1.0), k);
}

/// tanh(x) through exp.
pub fn tanhF(x: f64) f64 {
    // clamp before exp: the GELU argument can reach 1e4 on saturated activations and
    // exp would overflow to infinity, turning the ratio into NaN.
    if (x > 30.0) return 1.0;
    if (x < -30.0) return -1.0;
    const e = expF(2.0 * x);
    return (e - 1.0) / (e + 1.0);
}

/// exp(x) for four values at once. The operations are the ones of expF, so the four
/// results are the same as four calls of expF.
fn expF4(x: @Vector(4, f64)) @Vector(4, f64) {
    const kf = @round(x * @as(@Vector(4, f64), @splat(log2e)));
    const ki: @Vector(4, i32) = @intFromFloat(kf);
    const r = x - @as(@Vector(4, f64), @floatFromInt(ki)) * @as(@Vector(4, f64), @splat(ln2));
    var term: @Vector(4, f64) = @splat(1.0);
    var sum: @Vector(4, f64) = @splat(1.0);
    var n: usize = 1;
    while (n < 16) : (n += 1) {
        term *= r / @as(@Vector(4, f64), @splat(@as(f64, @floatFromInt(n))));
        sum += term;
    }
    // 2^k through the exponent field (exact for -1022 <= k <= 1023)
    const ku: @Vector(4, u32) = @bitCast(ki + @as(@Vector(4, i32), @splat(1023)));
    const kb: @Vector(4, u64) = @as(@Vector(4, u64), @intCast(ku)) << @as(@Vector(4, u6), @splat(52));
    const pow2: @Vector(4, f64) = @bitCast(kb);
    var out = sum * pow2;
    // the lanes outside the normal range take the scalar path
    inline for (0..4) |i| {
        const xi = x[i];
        if (std.math.isNan(xi) or xi < -745.0 or xi > 709.0 or ki[i] < -1022 or ki[i] > 1023) {
            out[i] = expF(xi);
        }
    }
    return out;
}

/// tanh(x) through exp for four values at once (the operations are the ones of tanhF).
fn tanhF4(x: @Vector(4, f64)) @Vector(4, f64) {
    const e = expF4(@as(@Vector(4, f64), @splat(2.0)) * x);
    const t = (e - @as(@Vector(4, f64), @splat(1.0))) / (e + @as(@Vector(4, f64), @splat(1.0)));
    return @select(f64, x > @as(@Vector(4, f64), @splat(30.0)), @as(@Vector(4, f64), @splat(1.0)), @select(f64, x < @as(@Vector(4, f64), @splat(-30.0)), @as(@Vector(4, f64), @splat(-1.0)), t));
}

/// ggml's GELU (tanh approximation) for four values at once.
fn gelu4(x: @Vector(4, f32)) @Vector(4, f32) {
    const xf: @Vector(4, f64) = @floatCast(x);
    const c = @as(@Vector(4, f64), @splat(0.7978845608028654)) * (xf + @as(@Vector(4, f64), @splat(0.044715)) * xf * xf * xf);
    const t = tanhF4(c);
    return @floatCast(@as(@Vector(4, f64), @splat(0.5)) * xf * (@as(@Vector(4, f64), @splat(1.0)) + t));
}

/// ggml's GELU (tanh approximation).
pub fn gelu(x: f32) f32 {
    const xf: f64 = x;
    const c = 0.7978845608028654 * (xf + 0.044715 * xf * xf * xf);
    const t = tanhF(c);
    return @floatCast(0.5 * xf * (1.0 + t));
}

// ---------------------------------------------------------------------------
// mel front end
// ---------------------------------------------------------------------------

/// Mel filterbank as stored in the whisper checkpoint (n_mel x n_fft).
pub const Filters = struct {
    n_mel: usize,
    n_fft: usize,
    data: []const f32,
};

/// Precomputed tables: Hann window and the 400-entry sin/cos table whisper.cpp uses
/// for its FFT twiddles.
pub const MelPlan = struct {
    hann: [n_fft]f32,
    sin_tbl: [n_fft]f32,
    cos_tbl: [n_fft]f32,

    pub fn init() MelPlan {
        var p: MelPlan = undefined;
        for (0..n_fft) |i| {
            const theta = 2.0 * pi * @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n_fft));
            p.sin_tbl[i] = @floatCast(sinF(theta));
            p.cos_tbl[i] = @floatCast(cosF(theta));
            p.hann[i] = @floatCast(0.5 * (1.0 - cosF(theta)));
        }
        return p;
    }
};

/// Number of mel frames whisper.cpp produces for `n_samples` input samples.
pub fn melFrameCount(n_samples: usize) usize {
    const padded = n_samples + stage_1_pad + 2 * stage_2_pad;
    return (padded - n_fft) / hop;
}

/// whisper.cpp's `n_len_org`: the length of the clip itself (without the 30 s tail padding),
/// in 10 ms units. whisper.cpp uses it as the seek window end.
pub fn melClipLen(n_samples: usize) usize {
    const usable = n_samples + stage_2_pad;
    if (usable <= n_fft) return 1;
    return 1 + (usable - n_fft) / hop;
}

const Scratch = struct {
    buf: []f32,
    used: usize = 0,

    fn take(self: *Scratch, n: usize) []f32 {
        const s = self.buf[self.used..][0..n];
        self.used += n;
        return s;
    }

    fn release(self: *Scratch, mark: usize) void {
        self.used = mark;
    }
};

/// whisper.cpp's naive DFT (the odd base case of its recursive FFT).
fn dft(in: []const f32, n: usize, out: []f32, plan: *const MelPlan) void {
    const step = n_fft / n;
    for (0..n) |k| {
        var re: f32 = 0.0;
        var im: f32 = 0.0;
        // the index walks the twiddle table in steps of k * step (the index of the
        // reference implementation, without the integer division per element)
        const kstep = (k * step) % n_fft;
        var idx: usize = 0;
        for (0..n) |j| {
            re += in[j] * plan.cos_tbl[idx];
            im -= in[j] * plan.sin_tbl[idx];
            idx += kstep;
            if (idx >= n_fft) idx -= n_fft;
        }
        out[2 * k] = re;
        out[2 * k + 1] = im;
    }
}

/// whisper.cpp's recursive Cooley-Tukey FFT for real input.
fn fftRec(in: []const f32, n: usize, out: []f32, sc: *Scratch, plan: *const MelPlan) void {
    if (n == 1) {
        out[0] = in[0];
        out[1] = 0.0;
        return;
    }
    const half = n / 2;
    if (n - half * 2 == 1) {
        dft(in, n, out, plan);
        return;
    }
    const mark = sc.used;
    const even = sc.take(half);
    const odd = sc.take(half);
    const even_fft = sc.take(2 * half);
    const odd_fft = sc.take(2 * half);
    for (0..half) |i| even[i] = in[2 * i];
    fftRec(even, half, even_fft, sc, plan);
    for (0..half) |i| odd[i] = in[2 * i + 1];
    fftRec(odd, half, odd_fft, sc, plan);
    sc.release(mark);

    const step = n_fft / n;
    for (0..half) |k| {
        const idx = k * step;
        const re = plan.cos_tbl[idx];
        const im = -plan.sin_tbl[idx];
        const re_odd = odd_fft[2 * k];
        const im_odd = odd_fft[2 * k + 1];
        out[2 * k] = even_fft[2 * k] + re * re_odd - im * im_odd;
        out[2 * k + 1] = even_fft[2 * k + 1] + re * im_odd + im * re_odd;
        out[2 * (k + half)] = even_fft[2 * k] - re * re_odd + im * im_odd;
        out[2 * (k + half) + 1] = even_fft[2 * k + 1] - re * im_odd - im * re_odd;
    }
}

/// Result of the mel front end.
pub const Mel = struct {
    /// Log-mel spectrogram, bin-major: data[j * n_frames + i].
    data: []f32,
    n_mel: usize,
    n_frames: usize,
    /// The frames that carry audio. The tail of the clip is the 30 s silence pad.
    n_real_frames: usize,
};

/// whisper.cpp's log_mel_spectrogram: Hann window, 400-point FFT, mel filterbank,
/// log10, global max-8 clamp and (x + 4) / 4 normalisation.
///
/// `out` must hold n_mel * melFrameCount(samples.len) floats. `scratch` must hold
/// padded_len + 4096 floats (the padded clip plus the FFT working set).
/// `frame_limit` caps the number of frames computed (0 = all); the normalisation
/// maximum is then taken over the computed frames only.
pub fn logMelSpectrogram(
    plan: *const MelPlan,
    samples: []const f32,
    filters: Filters,
    out: []f32,
    scratch: []f32,
    frame_limit: usize,
) Mel {
    const n_samples = samples.len;
    const padded_len = n_samples + stage_1_pad + 2 * stage_2_pad;
    const n_frames_total = (padded_len - n_fft) / hop;
    const n_frames = if (frame_limit == 0) n_frames_total else @min(frame_limit, n_frames_total);
    const n_mel = filters.n_mel;

    const padded = scratch[0..padded_len];
    @memset(padded, 0.0);
    // reflective pad at the head: reversed samples, whisper.cpp clamps the count to the clip
    const n_reflect = @min(stage_2_pad, if (n_samples > 0) n_samples - 1 else 0);
    for (0..n_reflect) |i| {
        padded[stage_2_pad - n_reflect + i] = samples[n_reflect - i];
    }
    @memcpy(padded[stage_2_pad..][0..n_samples], samples);

    var sc: Scratch = .{ .buf = scratch[padded_len..] };
    const window = sc.take(n_fft);
    const spectrum = sc.take(2 * n_fft);
    const power = sc.take(filters.n_fft);

    // whisper.cpp only windows the real clip; the tail is silence.
    const windowed_len = n_samples + stage_2_pad;
    // the frames that carry audio (the rest of the clip is the silence pad)
    const n_real_frames = @min(n_frames, (windowed_len + hop - 1) / hop);

    for (0..n_frames) |frame| {
        const offset = frame * hop;
        const avail = if (offset < windowed_len) @min(n_fft, windowed_len - offset) else 0;
        for (0..avail) |j| {
            window[j] = plan.hann[j] * padded[offset + j];
        }
        for (avail..n_fft) |j| {
            window[j] = 0.0;
        }

        fftRec(window, n_fft, spectrum, &sc, plan);

        for (0..filters.n_fft) |j| {
            const re = spectrum[2 * j];
            const im = spectrum[2 * j + 1];
            power[j] = re * re + im * im;
        }

        for (0..n_mel) |bin| {
            const fbase = bin * filters.n_fft;
            var sum: f64 = 0.0;
            for (0..filters.n_fft) |k| {
                const product: f32 = power[k] * filters.data[fbase + k];
                sum += @as(f64, product);
            }
            out[bin * n_frames + frame] = @floatCast(log10F(if (sum > 1e-10) sum else 1e-10));
        }
    }

    // clamping and normalisation (whisper.cpp uses a double for the running maximum)
    var mmax: f64 = -1e20;
    for (out[0 .. n_mel * n_frames]) |v| {
        const f: f64 = v;
        if (f > mmax) mmax = f;
    }
    mmax -= 8.0;
    for (out[0 .. n_mel * n_frames]) |*v| {
        const f: f64 = v.*;
        v.* = @floatCast(((if (f < mmax) mmax else f) + 4.0) / 4.0);
    }

    return .{ .data = out[0 .. n_mel * n_frames], .n_mel = n_mel, .n_frames = n_frames, .n_real_frames = n_real_frames };
}

// ---------------------------------------------------------------------------
// model file (whisper ggml checkpoint format)
// ---------------------------------------------------------------------------

pub const TensorType = enum(u32) {
    f32 = 0,
    f16 = 1,
    q8_0 = 8,
    _,
};

/// One tensor of the checkpoint: ggml stores ne[0] as the fastest moving dimension.
pub const Tensor = struct {
    typ: TensorType,
    ne: [4]usize,
    data: []const u8,

    pub fn count(self: Tensor) usize {
        return self.ne[0] * self.ne[1] * self.ne[2] * self.ne[3];
    }

    /// Element `idx` of the flattened tensor.
    pub fn get(self: Tensor, idx: usize) f32 {
        switch (self.typ) {
            .f32 => {
                if (idx * 4 + 4 > self.data.len) return 0.0;
                return @bitCast(std.mem.readInt(u32, self.data[idx * 4 ..][0..4], .little));
            },
            .f16 => {
                if (idx * 2 + 2 > self.data.len) return 0.0;
                const bits = std.mem.readInt(u16, self.data[idx * 2 ..][0..2], .little);
                return @floatCast(@as(f16, @bitCast(bits)));
            },
            .q8_0 => {
                // ggml's q8_0: one f16 scale per 32 values, the row length is a multiple of 32.
                const blk = idx / qk8_0;
                const off = blk * q8_0_block_bytes;
                if (off + q8_0_block_bytes > self.data.len) return 0.0;
                const bits = std.mem.readInt(u16, self.data[off..][0..2], .little);
                const d: f32 = @floatCast(@as(f16, @bitCast(bits)));
                const q: i8 = @bitCast(self.data[off + 2 + (idx % qk8_0)]);
                return d * @as(f32, @floatFromInt(q));
            },
            else => return 0.0,
        }
    }

    /// Byte size of one row of `n` elements of this tensor.
    pub fn rowBytes(self: Tensor, n: usize) usize {
        return switch (self.typ) {
            .f32 => n * 4,
            .f16 => n * 2,
            .q8_0 => (n / qk8_0) * q8_0_block_bytes,
            else => 0,
        };
    }
};

pub const HParams = struct {
    n_vocab: usize = 0,
    n_audio_ctx: usize = 0,
    n_audio_state: usize = 0,
    n_audio_head: usize = 0,
    n_audio_layer: usize = 0,
    n_text_ctx: usize = 0,
    n_text_state: usize = 0,
    n_text_head: usize = 0,
    n_text_layer: usize = 0,
    n_mels: usize = 0,
    ftype: u32 = 0,
};

/// A parsed whisper checkpoint (the ggml container whisper.cpp reads).
pub const Model = struct {
    hp: HParams,
    filters: Filters,
    filter_store: []f32,
    /// Vocabulary tokens, id indexed. Ids beyond the file are synthesized by whisper.cpp
    /// (specials, languages and the timestamp slots) and are not needed for decoding.
    vocab: [][]const u8,
    tensors: []Tensor,
    names: [][]const u8,
    /// Special token ids, derived from the vocabulary size the way whisper.cpp does.
    sp: Specials,
    /// True for a multilingual checkpoint (large-v3-turbo), false for base.en.
    multilingual: bool,

    /// whisper.cpp's whisper_vocab::is_multilingual / num_languages.
    fn deriveSpecials(n_vocab: usize) struct { sp: Specials, multilingual: bool } {
        const multilingual = n_vocab >= 51865;
        var sp = Specials{};
        if (multilingual) {
            const n_langs = n_vocab - 51765 - 1;
            const dt: i32 = @as(i32, @intCast(n_langs)) - 98;
            sp.eot = 50257;
            sp.sot = 50258;
            sp.lang_first = 50259;
            sp.lang_count = n_langs;
            sp.translate += dt;
            sp.transcribe += dt;
            sp.solm += dt;
            sp.prev += dt;
            sp.nosp += dt;
            sp.not_ += dt;
            sp.beg += dt;
        } else {
            sp.lang_count = n_vocab - 51765;
        }
        return .{ .sp = sp, .multilingual = multilingual };
    }

    fn readI32(bytes: []const u8, pos: *usize) !i32 {
        if (pos.* + 4 > bytes.len) return error.Truncated;
        const v = std.mem.readInt(i32, bytes[pos.*..][0..4], .little);
        pos.* += 4;
        return v;
    }

    fn readU32(bytes: []const u8, pos: *usize) !u32 {
        if (pos.* + 4 > bytes.len) return error.Truncated;
        const v = std.mem.readInt(u32, bytes[pos.*..][0..4], .little);
        pos.* += 4;
        return v;
    }

    /// Parse the whisper ggml container: header, hyper parameters, mel filters, vocabulary
    /// and the tensor table.
    pub fn parse(alloc: std.mem.Allocator, bytes: []const u8) !Model {
        var pos: usize = 0;
        const magic = try readU32(bytes, &pos);
        if (magic != 0x6767_6d6c) return error.BadMagic;

        var hp: HParams = .{};
        hp.n_vocab = @intCast(try readI32(bytes, &pos));
        hp.n_audio_ctx = @intCast(try readI32(bytes, &pos));
        hp.n_audio_state = @intCast(try readI32(bytes, &pos));
        hp.n_audio_head = @intCast(try readI32(bytes, &pos));
        hp.n_audio_layer = @intCast(try readI32(bytes, &pos));
        hp.n_text_ctx = @intCast(try readI32(bytes, &pos));
        hp.n_text_state = @intCast(try readI32(bytes, &pos));
        hp.n_text_head = @intCast(try readI32(bytes, &pos));
        hp.n_text_layer = @intCast(try readI32(bytes, &pos));
        hp.n_mels = @intCast(try readI32(bytes, &pos));
        hp.ftype = @intCast(try readI32(bytes, &pos));

        const n_mel: usize = @intCast(try readI32(bytes, &pos));
        const n_filter_fft: usize = @intCast(try readI32(bytes, &pos));
        if (n_mel == 0 or n_filter_fft == 0) return error.Truncated;
        if (pos + n_mel * n_filter_fft * 4 > bytes.len) return error.Truncated;
        const filter_store = try alloc.alloc(f32, n_mel * n_filter_fft);
        for (filter_store, 0..) |*f, i| {
            f.* = @bitCast(std.mem.readInt(u32, bytes[pos + i * 4 ..][0..4], .little));
        }
        pos += n_mel * n_filter_fft * 4;

        const n_vocab_file: usize = @intCast(try readI32(bytes, &pos));
        const vocab = try alloc.alloc([]const u8, hp.n_vocab);
        for (vocab) |*v| v.* = "";
        for (0..n_vocab_file) |i| {
            const len: usize = @intCast(try readU32(bytes, &pos));
            if (pos + len > bytes.len) return error.Truncated;
            if (i < vocab.len) vocab[i] = bytes[pos..][0..len];
            pos += len;
        }

        var names: std.ArrayList([]const u8) = .empty;
        var tensors: std.ArrayList(Tensor) = .empty;
        while (pos < bytes.len) {
            const n_dims: usize = @intCast(try readI32(bytes, &pos));
            const name_len: usize = @intCast(try readI32(bytes, &pos));
            const ttype: TensorType = @enumFromInt(try readI32(bytes, &pos));
            if (n_dims > 4) return error.Truncated;
            var ne = [_]usize{ 1, 1, 1, 1 };
            for (0..n_dims) |i| ne[i] = @intCast(try readI32(bytes, &pos));
            if (pos + name_len > bytes.len) return error.Truncated;
            const name = bytes[pos..][0..name_len];
            pos += name_len;
            const count = ne[0] * ne[1] * ne[2] * ne[3];
            const size: usize = switch (ttype) {
                .f32 => count * 4,
                .f16 => count * 2,
                .q8_0 => blk: {
                    if (count % qk8_0 != 0) return error.UnsupportedType;
                    break :blk (count / qk8_0) * q8_0_block_bytes;
                },
                else => return error.UnsupportedType,
            };
            if (pos + size > bytes.len) return error.Truncated;
            try tensors.append(alloc, .{ .typ = ttype, .ne = ne, .data = bytes[pos..][0..size] });
            try names.append(alloc, name);
            pos += size;
        }

        const derived = deriveSpecials(hp.n_vocab);

        return .{
            .hp = hp,
            .filters = .{ .n_mel = n_mel, .n_fft = n_filter_fft, .data = filter_store },
            .filter_store = filter_store,
            .vocab = vocab,
            .tensors = try tensors.toOwnedSlice(alloc),
            .names = try names.toOwnedSlice(alloc),
            .sp = derived.sp,
            .multilingual = derived.multilingual,
        };
    }

    /// The hyper parameters of a checkpoint (the fixed header of the ggml container).
    pub fn readHParams(bytes: []const u8) ?HParams {
        if (bytes.len < 48) return null;
        var pos: usize = 4;
        var hp: HParams = .{};
        hp.n_vocab = @intCast(Model.readI32(bytes, &pos) catch return null);
        hp.n_audio_ctx = @intCast(Model.readI32(bytes, &pos) catch return null);
        hp.n_audio_state = @intCast(Model.readI32(bytes, &pos) catch return null);
        hp.n_audio_head = @intCast(Model.readI32(bytes, &pos) catch return null);
        hp.n_audio_layer = @intCast(Model.readI32(bytes, &pos) catch return null);
        hp.n_text_ctx = @intCast(Model.readI32(bytes, &pos) catch return null);
        hp.n_text_state = @intCast(Model.readI32(bytes, &pos) catch return null);
        hp.n_text_head = @intCast(Model.readI32(bytes, &pos) catch return null);
        hp.n_text_layer = @intCast(Model.readI32(bytes, &pos) catch return null);
        hp.n_mels = @intCast(Model.readI32(bytes, &pos) catch return null);
        hp.ftype = @intCast(Model.readI32(bytes, &pos) catch return null);
        return hp;
    }

    /// Look up a tensor by name.
    pub fn tensor(self: *const Model, name: []const u8) !Tensor {
        for (self.tensors, 0..) |t, i| {
            if (std.mem.eql(u8, self.names[i], name)) return t;
        }
        return error.MissingTensor;
    }

    /// Look up a tensor by a formatted name (no allocation).
    pub fn tensorFmt(self: *const Model, comptime fmt: []const u8, args: anytype) !Tensor {
        var buf: [96]u8 = undefined;
        const name = try std.fmt.bufPrint(&buf, fmt, args);
        return self.tensor(name);
    }

    /// Text of a token id, empty for the ids whisper.cpp synthesizes.
    pub fn tokenText(self: *const Model, id: i32) []const u8 {
        if (id < 0 or @as(usize, @intCast(id)) >= self.vocab.len) return "";
        return self.vocab[@intCast(id)];
    }
};

// ---------------------------------------------------------------------------
// tensor primitives
// ---------------------------------------------------------------------------

/// Round to nearest with ties to even (the _MM_ROUND_NEAREST behaviour of ggml's
/// x86 quantize_row_q8_0).
fn roundEven(x: f32) f32 {
    const r = @round(x);
    if (@abs(x - @trunc(x)) != 0.5) return r;
    const t = @trunc(x);
    if (@mod(@abs(t), 2.0) == 0.0) return t;
    return t + std.math.sign(x);
}

/// ggml's quantize_row_q8_0 (the AVX2 path): one f16 scale per 32 values, the scale is
/// amax / 127 and the quotient uses 127 / amax. `scales` (nb entries) gets the f32 scale of
/// every block, so the dot products do not convert the f16 scale again.
fn quantizeRowQ8_0(src: []const f32, dst: []u8, scales: []f32) void {
    const nb = src.len / qk8_0;
    for (0..nb) |b| {
        const row = src[b * qk8_0 ..][0..qk8_0];
        var amax: f32 = 0.0;
        for (row) |v| {
            const a = @abs(v);
            if (a > amax) amax = a;
        }
        const d = amax / 127.0;
        const id = if (amax != 0.0) 127.0 / amax else 0.0;
        const off = b * q8_0_block_bytes;
        const d16: f16 = @floatCast(d);
        std.mem.writeInt(u16, dst[off..][0..2], @bitCast(d16), .little);
        scales[b] = @floatCast(d16);
        for (row, 0..) |v, j| {
            var q: i32 = @intFromFloat(roundEven(v * id));
            if (q > 127) q = 127;
            if (q < -127) q = -127;
            dst[off + 2 + j] = @bitCast(@as(i8, @intCast(q)));
        }
    }
}

/// The f16 scale of a q8_0 block.
fn q8_0Scale(block: []const u8) f32 {
    const bits = std.mem.readInt(u16, block[0..2], .little);
    return @floatCast(@as(f16, @bitCast(bits)));
}

/// Quantize the rows of one tile and keep them widened and transposed: the entry
/// [block * qk8_0 + value * q8_tile + row] holds the value of one block of one row, so the
/// lanes of one vector hold the same value of every row of the tile. The scale of every
/// block of every row is in `scales` at [block * q8_tile + row]. The values and the scales
/// are the same as the ones of `quantizeRowQ8_0`.
fn quantizeTileQ8_0(src: []const f32, values: []i16, scales: []f32, n_rows: usize, n_in: usize) void {
    const nb = n_in / qk8_0;
    for (0..n_rows) |r| {
        const xrow = src[r * n_in ..][0..n_in];
        for (0..nb) |b| {
            const row = xrow[b * qk8_0 ..][0..qk8_0];
            var amax: f32 = 0.0;
            for (row) |v| {
                const a = @abs(v);
                if (a > amax) amax = a;
            }
            const d = amax / 127.0;
            const id = if (amax != 0.0) 127.0 / amax else 0.0;
            const d16: f16 = @floatCast(d);
            scales[b * q8_tile + r] = @floatCast(d16);
            for (row, 0..) |v, j| {
                var q: i32 = @intFromFloat(roundEven(v * id));
                if (q > 127) q = 127;
                if (q < -127) q = -127;
                values[(b * qk8_0 + j) * q8_tile + r] = @intCast(q);
            }
        }
    }
}

/// The outputs of one column of the tile. The lanes of the vector are the rows of the
/// tile. The integer sums of a block are exact in any order and the f32 sums keep the
/// order of the blocks, so every output is the same as the one of the scalar path.
fn dotTileQ8_0(
    out: []f32,
    out_stride: usize,
    values: []const i16,
    scales: []const f32,
    wrow: []const u8,
    wscales: []const f32,
    n_rows: usize,
    nb: usize,
) void {
    const I = @Vector(q8_tile, i32);
    const H = @Vector(q8_tile, i16);
    const F = @Vector(q8_tile, f32);
    var acc: F = @splat(0.0);
    for (0..nb) |b| {
        var isum: I = @splat(0);
        const wblk = wrow[b * q8_0_block_bytes + 2 ..][0..qk8_0];
        var v: usize = 0;
        while (v < qk8_0) : (v += 2) {
            // two values in one i16 accumulator, then the sum in the i32 accumulator
            var pair: H = @splat(0);
            const w0: H = @splat(@as(i16, @intCast(@as(i8, @bitCast(wblk[v])))));
            const av0: H = values[(b * qk8_0 + v) * q8_tile ..][0..q8_tile].*;
            pair += av0 * w0;
            const w1: H = @splat(@as(i16, @intCast(@as(i8, @bitCast(wblk[v + 1])))));
            const av1: H = values[(b * qk8_0 + v + 1) * q8_tile ..][0..q8_tile].*;
            pair += av1 * w1;
            isum += @as(I, @intCast(pair));
        }
        const sums: F = @floatFromInt(isum);
        const ascale: F = scales[b * q8_tile ..][0..q8_tile].*;
        acc += sums * (ascale * @as(F, @splat(wscales[b])));
    }
    const res: [q8_tile]f32 = @bitCast(acc);
    for (0..n_rows) |r| out[r * out_stride] = res[r];
}

/// ggml's vec_dot_q8_0_q8_0 for one row pair: every block contributes the exact int32
/// dot of its 32 values scaled by d_x * d_w, the blocks accumulate in f32.
/// `xs` holds the f32 scale of every activation block and `ws` the f32 scale of every
/// weight block; both are the f16 scale of the block, so the result is the same as the
/// scalar path that converts the f16 scale inside the loop.
fn dotQ8_0Rows(wrow: []const u8, xrow: []const u8, xs: []const f32, ws: []const f32, nb: usize) f32 {
    var acc: f32 = 0.0;
    for (0..nb) |b| {
        const off = b * q8_0_block_bytes;
        const wv: @Vector(32, i8) = @bitCast(wrow[off + 2 ..][0..qk8_0].*);
        const xv: @Vector(32, i8) = @bitCast(xrow[off + 2 ..][0..qk8_0].*);
        const wp: @Vector(32, i16) = @intCast(wv);
        const xp: @Vector(32, i16) = @intCast(xv);
        const prod: @Vector(32, i16) = wp * xp;
        const sumi: i32 = @reduce(.Add, @as(@Vector(32, i32), @intCast(prod)));
        acc += @as(f32, @floatFromInt(sumi)) * (xs[b] * ws[b]);
    }
    return acc;
}

/// Activation rows a quantized matmul keeps quantized at once (cache blocking).
const q8_tile: usize = 32;

/// out[t * n_out + j] = sum_i w[i + j * n_in] * x[t * n_in + i] for a q8_0 weight.
/// `xscales` holds the f32 scale of every block of every activation row (q8_tile * nb
/// entries), `wscales` the f32 scale of every block of one weight row (nb entries).
fn matMulRowsQ8_0(
    out: []f32,
    w: Tensor,
    x: []const f32,
    sc: *MatScratch,
    n: usize,
    n_in: usize,
    n_out: usize,
) void {
    const nb = n_in / qk8_0;
    const row_bytes = nb * q8_0_block_bytes;
    var t0: usize = 0;
    while (t0 < n) {
        const rows = @min(q8_tile, n - t0);
        quantizeTileQ8_0(
            x[t0 * n_in ..][0 .. rows * n_in],
            sc.xt[0..tile_values_len(nb)],
            sc.xst[0 .. nb * q8_tile],
            rows,
            n_in,
        );
        for (0..n_out) |j| {
            const wrow = w.data[j * row_bytes ..][0..row_bytes];
            for (0..nb) |b| sc.wscales[b] = q8_0Scale(wrow[b * q8_0_block_bytes ..]);
            dotTileQ8_0(out[t0 * n_out + j ..], n_out, sc.xt[0..tile_values_len(nb)], sc.xst[0 .. nb * q8_tile], wrow, sc.wscales, rows, nb);
        }
        t0 += rows;
    }
}

/// out[j] = sum_i w[i + j * n_in] * x[i] for a q8_0 weight.
fn matVecQ8_0(
    out: []f32,
    w: Tensor,
    x: []const f32,
    sc: *MatScratch,
    n_in: usize,
    n_out: usize,
) void {
    const nb = n_in / qk8_0;
    const row_bytes = nb * q8_0_block_bytes;
    quantizeRowQ8_0(x[0..n_in], sc.qbuf[0..row_bytes], sc.xscales[0..nb]);
    for (0..n_out) |j| {
        const wrow = w.data[j * row_bytes ..][0..row_bytes];
        for (0..nb) |b| sc.wscales[b] = q8_0Scale(wrow[b * q8_0_block_bytes ..]);
        out[j] = dotQ8_0Rows(wrow, sc.qbuf[0..row_bytes], sc.xscales[0..nb], sc.wscales, nb);
    }
}

/// The f32 lane width of the vectorized dot products (the shape of ggml's vec_dot_f32).
const f32_lanes: usize = 8;

/// A dot product with eight f32 accumulators.
fn dotF32(w: []const f32, x: []const f32) f32 {
    const V = @Vector(f32_lanes, f32);
    const n = @min(w.len, x.len);
    var acc: V = @splat(0.0);
    var i: usize = 0;
    while (i + f32_lanes <= n) : (i += f32_lanes) {
        acc += @as(V, w[i..][0..f32_lanes].*) * @as(V, x[i..][0..f32_lanes].*);
    }
    var sum: f32 = @reduce(.Add, acc);
    while (i < n) : (i += 1) sum += w[i] * x[i];
    return sum;
}

/// out += p * v (a vectorized axpy).
fn axpy(out: []f32, p: f32, v: []const f32) void {
    const V = @Vector(f32_lanes, f32);
    const pv: V = @splat(p);
    const n = @min(out.len, v.len);
    var i: usize = 0;
    while (i + f32_lanes <= n) : (i += f32_lanes) {
        const o: V = out[i..][0..f32_lanes].*;
        out[i..][0..f32_lanes].* = o + pv * @as(V, v[i..][0..f32_lanes].*);
    }
    while (i < n) : (i += 1) out[i] += p * v[i];
}

/// The sum of the values of one position: out = sum_s p[s] * v[s]. The sum keeps the order
/// of the positions, so it is the same as the sum of the scalar path.
fn axpyRows(out: []f32, p: []const f32, v: []const f32, n: usize, stride: usize) void {
    const V = @Vector(f32_lanes, f32);
    var acc: V = @splat(0.0);
    for (0..n) |s| {
        const vrow: V = v[s * stride ..][0..f32_lanes].*;
        acc += @as(V, @splat(p[s])) * vrow;
    }
    out[0..f32_lanes].* = acc;
}

/// The scratch buffers of a quantized matmul: the q8_0 activation tile, the f32 scale of
/// every block of every tile row, and the f32 scale of the blocks of one weight row.
const MatScratch = struct {
    qbuf: []u8,
    xscales: []f32,
    wscales: []f32,
    /// The parallel path: the f32 scale of the weight blocks of one task.
    pwscales: []f32,
    /// The widened and transposed activations of one tile: block -> value -> row.
    xt: []i16,
    /// The scale of every block of every row of the tile: block -> row.
    xst: []f32,
};

/// The number of the widened values of one tile of `nb` blocks.
fn tile_values_len(nb: usize) usize {
    return nb * qk8_0 * q8_tile;
}

/// The scratch of a matmul with `n` rows whose widest input is `max_in` values.
fn allocMatScratch(alloc: std.mem.Allocator, n: usize, max_in: usize) !MatScratch {
    const nb = max_in / qk8_0;
    const n_tasks = (n + q8_tile - 1) / q8_tile;
    return .{
        .qbuf = try alloc.alloc(u8, q8_tile * nb * q8_0_block_bytes),
        .xscales = try alloc.alloc(f32, q8_tile * nb),
        .wscales = try alloc.alloc(f32, nb),
        .pwscales = try alloc.alloc(f32, n_tasks * nb),
        .xt = try alloc.alloc(i16, n_tasks * tile_values_len(nb)),
        .xst = try alloc.alloc(f32, n_tasks * nb * q8_tile),
    };
}

/// Wire the worker pool of the whisper lane. The kernel wires the AP pool; the host
/// benchmark wires a thread pool. A null `run` removes the pool.
pub fn setPool(ctx: ?*anyopaque, run: ?*const fn (?*anyopaque, *llm.MatvecJob) void) void {
    llm.pool = if (run) |r| .{ .ctx = ctx, .run = r } else null;
}

/// Run `work` for every task index 0..n on the worker pool. The kernel wires the pool to
/// the AP cores; without a pool the calling core runs every task.
fn runTasks(n: usize, ctx: ?*anyopaque, work: *const fn (?*anyopaque, usize) void) void {
    if (llm.pool) |p| {
        var pt = llm.PTokenCtx{ .ctx = ctx, .work = work, .n = n };
        var job = llm.MatvecJob{
            .out = &[_]f32{},
            .w = .{ .typ = .f32, .ne0 = 0, .ne1 = 0, .data = &[_]u8{} },
            .x = &[_]f32{},
            .ptoken = &pt,
        };
        p.run(p.ctx, &job);
    } else {
        for (0..n) |t| work(ctx, t);
    }
}

/// The work of one block of rows of a quantized matmul (one pool task).
const MatBlock = struct {
    out: []f32,
    w: Tensor,
    x: []const f32,
    sc: *MatScratch,
    n: usize,
    n_in: usize,
    n_out: usize,
    nb: usize,
    row_bytes: usize,
};

/// Quantize the rows of the block and compute the outputs of its columns. Every output
/// element keeps the order of the serial path, so the result is the same.
fn matBlockTask(ctx: ?*anyopaque, task: usize) void {
    const b: *MatBlock = @ptrCast(@alignCast(ctx.?));
    const t0 = task * q8_tile;
    if (t0 >= b.n) return;
    const rows = @min(q8_tile, b.n - t0);
    const values = b.sc.xt[task * tile_values_len(b.nb) ..][0..tile_values_len(b.nb)];
    const scales = b.sc.xst[task * b.nb * q8_tile ..][0 .. b.nb * q8_tile];
    quantizeTileQ8_0(
        b.x[t0 * b.n_in ..][0 .. rows * b.n_in],
        values,
        scales,
        rows,
        b.n_in,
    );
    const wscales = b.sc.pwscales[task * b.nb ..][0..b.nb];
    for (0..b.n_out) |j| {
        const wrow = b.w.data[j * b.row_bytes ..][0..b.row_bytes];
        for (0..b.nb) |k| wscales[k] = q8_0Scale(wrow[k * q8_0_block_bytes ..]);
        dotTileQ8_0(b.out[t0 * b.n_out + j ..], b.n_out, values, scales, wrow, wscales, rows, b.nb);
    }
}

/// out[t * n_out + j] = sum_i w[i + j * n_in] * x[t * n_in + i] for a q8_0 weight, with the
/// rows split over the worker pool.
fn matMulRowsQ8_0Par(
    out: []f32,
    w: Tensor,
    x: []const f32,
    sc: *MatScratch,
    n: usize,
    n_in: usize,
    n_out: usize,
) void {
    const nb = n_in / qk8_0;
    const n_tasks = (n + q8_tile - 1) / q8_tile;
    var b = MatBlock{
        .out = out,
        .w = w,
        .x = x,
        .sc = sc,
        .n = n,
        .n_in = n_in,
        .n_out = n_out,
        .nb = nb,
        .row_bytes = nb * q8_0_block_bytes,
    };
    runTasks(n_tasks, &b, matBlockTask);
}

/// out[j] = sum_i w[i + j * n_in] * x[i] (ggml mul_mat of a weight matrix with a vector).
fn matVec(out: []f32, w: Tensor, x: []const f32, tmp: []f32, sc: *MatScratch, n_in: usize, n_out: usize) void {
    if (w.typ == .q8_0) return matVecQ8_0(out, w, x, sc, n_in, n_out);
    for (0..n_out) |j| {
        const base = j * n_in;
        for (0..n_in) |i| tmp[i] = w.get(base + i);
        out[j] = dotF32(tmp[0..n_in], x[0..n_in]);
    }
}

/// out[t * n_out + j] = sum_i w[i + j * n_in] * x[t * n_in + i] (rows are tokens).
fn matMulRows(out: []f32, w: Tensor, x: []const f32, tmp: []f32, sc: *MatScratch, n: usize, n_in: usize, n_out: usize) void {
    if (w.typ == .q8_0) {
        if (llm.pool != null and n >= q8_tile) return matMulRowsQ8_0Par(out, w, x, sc, n, n_in, n_out);
        return matMulRowsQ8_0(out, w, x, sc, n, n_in, n_out);
    }
    for (0..n_out) |j| {
        const base = j * n_in;
        for (0..n_in) |i| tmp[i] = w.get(base + i);
        for (0..n) |t| {
            const xb = t * n_in;
            out[t * n_out + j] = dotF32(tmp[0..n_in], x[xb..][0..n_in]);
        }
    }
}

/// The scores of one position: the dot of the query row with the key rows, times the
/// scale. The dots of eight keys run at the same time, so the units of the core stay
/// busy. Every dot keeps the order of the serial path, so the scores are the same.
fn dotKeys(qrow: []const f32, krows: []const f32, n: usize, stride: usize, scale: f32, out: []f32) void {
    const V = @Vector(f32_lanes, f32);
    var s: usize = 0;
    while (s + 8 <= n) : (s += 8) {
        var acc: [8]V = [_]V{@splat(0.0)} ** 8;
        var j: usize = 0;
        while (j + f32_lanes <= qrow.len) : (j += f32_lanes) {
            const qv: V = qrow[j..][0..f32_lanes].*;
            inline for (0..8) |i| {
                const kv: V = krows[(s + i) * stride + j ..][0..f32_lanes].*;
                acc[i] += qv * kv;
            }
        }
        inline for (0..8) |i| {
            out[s + i] = @reduce(.Add, acc[i]) * scale;
        }
    }
    while (s < n) : (s += 1) {
        out[s] = dotF32(qrow, krows[s * stride ..][0..qrow.len]) * scale;
    }
}

/// The work of one block of positions of the encoder self attention (one task).
/// The keys and the values are in the layout [head][position][head_dim], so the rows of one
/// head lie next to each other and stay in the L2 cache.
const AttnBlock = struct {
    q: []const f32,
    k: []const f32,
    v: []const f32,
    out: []f32,
    /// The score buffer of every task, one slice of `n_ctx` values per task.
    scores: []f32,
    /// The softmax time of every task.
    t_soft: []f64,
    n_ctx: usize,
    n_state: usize,
    head_dim: usize,
    scale: f32,
    t_per_task: usize,
    n_tblocks: usize,
    il: usize,
};

/// The number of positions one self attention task handles. The blocks of one head run
/// together, so the workers that run at the same time share the keys and the values of
/// that head in the L2 cache.
const attn_t_per_task = 128;

/// The self attention of one head and one block of positions. Every score and every sum
/// keeps the order of the serial path, so the result is the same.
fn attnBlockTask(ctx: ?*anyopaque, task: usize) void {
    const a: *AttnBlock = @ptrCast(@alignCast(ctx.?));
    const head = task / a.n_tblocks;
    const tb = task % a.n_tblocks;
    const off = head * a.head_dim;
    const t0 = tb * a.t_per_task;
    const t1 = @min(a.n_ctx, t0 + a.t_per_task);
    const scores = a.scores[task * a.n_ctx ..][0..a.n_ctx];
    const kbase = head * a.n_ctx * a.head_dim;
    var soft_ms: f64 = 0;
    for (t0..t1) |t| {
        const qrow = a.q[t * a.n_state + off ..][0..a.head_dim];
        dotKeys(qrow, a.k[kbase..], a.n_ctx, a.head_dim, a.scale, scores);
        const t_soft = tick();
        softmaxInPlace(scores);
        soft_ms += since(t_soft);
        const orow = a.out[t * a.n_state + off ..][0..a.head_dim];
        if (a.head_dim == f32_lanes) {
            axpyRows(orow, scores, a.v[kbase..], a.n_ctx, a.head_dim);
        } else {
            @memset(orow, 0.0);
            for (0..a.n_ctx) |s| {
                axpy(orow, scores[s], a.v[kbase + s * a.head_dim ..][0..a.head_dim]);
            }
        }
    }
    if (task < a.t_soft.len) a.t_soft[task] = soft_ms;
}

/// The encoder self attention: one head at a time, the position blocks of that head run on
/// the worker pool.
fn selfAttention(
    out: []f32,
    q: []const f32,
    k: []const f32,
    v: []const f32,
    scores: []f32,
    scores_pool: []f32,
    n_ctx: usize,
    n_state: usize,
    n_head: usize,
    head_dim: usize,
    scale: f32,
    il: usize,
) void {
    const n_tblocks = (n_ctx + attn_t_per_task - 1) / attn_t_per_task;
    if (llm.pool == null or n_ctx <= attn_t_per_task) {
        var soft_ms: f64 = 0;
        for (0..n_head) |h| {
            const off = h * head_dim;
            const kbase = h * n_ctx * head_dim;
            for (0..n_ctx) |t| {
                const qrow = q[t * n_state + off ..][0..head_dim];
                dotKeys(qrow, k[kbase..], n_ctx, head_dim, scale, scores);
                const t_soft = tick();
                softmaxInPlace(scores);
                soft_ms += since(t_soft);
                const orow = out[t * n_state + off ..][0..head_dim];
                if (head_dim == f32_lanes) {
                    axpyRows(orow, scores, v[kbase..], n_ctx, head_dim);
                } else {
                    @memset(orow, 0.0);
                    for (0..n_ctx) |s| {
                        axpy(orow, scores[s], v[kbase + s * head_dim ..][0..head_dim]);
                    }
                }
            }
        }
        if (profiler) |p| p.enc_attn_soft_ms[il] += soft_ms;
        return;
    }
    var t_soft_buf: [512]f64 = undefined;
    const n_tasks = n_head * n_tblocks;
    var a = AttnBlock{
        .q = q,
        .k = k,
        .v = v,
        .out = out,
        .scores = scores_pool,
        .t_soft = t_soft_buf[0..@min(n_tasks, t_soft_buf.len)],
        .n_ctx = n_ctx,
        .n_state = n_state,
        .head_dim = head_dim,
        .scale = scale,
        .t_per_task = attn_t_per_task,
        .n_tblocks = n_tblocks,
        .il = il,
    };
    runTasks(n_tasks, &a, attnBlockTask);
    if (profiler) |p| {
        var soft_ms: f64 = 0;
        for (a.t_soft) |t| soft_ms += t;
        p.enc_attn_soft_ms[il] += soft_ms;
    }
}

/// ggml_norm over each row, then the affine transform (weight * x + bias).
fn normRows(dst: []f32, src: []const f32, n: usize, dim: usize) void {
    for (0..n) |t| {
        const row = src[t * dim ..][0..dim];
        var sum: f64 = 0.0;
        for (row) |v| sum += @as(f64, v);
        const mean: f32 = @floatCast(sum / @as(f64, @floatFromInt(dim)));
        var sum2: f64 = 0.0;
        for (row) |v| {
            const d = v - mean;
            sum2 += @as(f64, d * d);
        }
        const variance: f32 = @floatCast(sum2 / @as(f64, @floatFromInt(dim)));
        const scale: f32 = 1.0 / @sqrt(variance + norm_eps);
        const drow = dst[t * dim ..][0..dim];
        for (row, 0..) |v, i| drow[i] = (v - mean) * scale;
    }
}

/// ggml_norm over a single vector.
fn normVec(dst: []f32, src: []const f32) void {
    const dim = src.len;
    var sum: f64 = 0.0;
    for (src) |v| sum += @as(f64, v);
    const mean: f32 = @floatCast(sum / @as(f64, @floatFromInt(dim)));
    var sum2: f64 = 0.0;
    for (src) |v| {
        const d = v - mean;
        sum2 += @as(f64, d * d);
    }
    const variance: f32 = @floatCast(sum2 / @as(f64, @floatFromInt(dim)));
    const scale: f32 = 1.0 / @sqrt(variance + norm_eps);
    for (src, 0..) |v, i| dst[i] = (v - mean) * scale;
}

/// In-place GELU.
fn geluInPlace(x: []f32) void {
    var i: usize = 0;
    while (i + 4 <= x.len) : (i += 4) {
        const v: @Vector(4, f32) = x[i..][0..4].*;
        x[i..][0..4].* = gelu4(v);
    }
    while (i < x.len) : (i += 1) x[i] = gelu(x[i]);
}

/// Softmax over a score vector (ggml soft_max_ext with the maximum subtraction).
fn softmaxInPlace(x: []f32) void {
    var mx: f32 = -std.math.inf(f32);
    for (x) |v| {
        if (v > mx) mx = v;
    }
    var sum: f32 = 0.0;
    var i: usize = 0;
    while (i + 4 <= x.len) : (i += 4) {
        const v: @Vector(4, f32) = x[i..][0..4].*;
        const e: @Vector(4, f32) = @floatCast(expF4(@as(@Vector(4, f64), @floatCast(v)) - @as(@Vector(4, f64), @splat(@as(f64, mx)))));
        x[i..][0..4].* = e;
        sum += e[0];
        sum += e[1];
        sum += e[2];
        sum += e[3];
    }
    while (i < x.len) : (i += 1) {
        x[i] = @floatCast(expF(@as(f64, x[i]) - @as(f64, mx)));
        sum += x[i];
    }
    if (sum > 0.0) {
        const inv = 1.0 / sum;
        for (x) |*v| v.* *= inv;
    }
}

/// The work of one block of rows of the GELU (one pool task).
const GeluBlock = struct {
    x: []f32,
    cols: usize,
};

/// The GELU of one block of rows.
fn geluBlockTask(ctx: ?*anyopaque, task: usize) void {
    const g: *GeluBlock = @ptrCast(@alignCast(ctx.?));
    const rows_all = g.x.len / g.cols;
    const t0 = task * q8_tile;
    if (t0 >= rows_all) return;
    const rows = @min(q8_tile, rows_all - t0);
    for (0..rows) |r| geluInPlace(g.x[(t0 + r) * g.cols ..][0..g.cols]);
}

/// The GELU of a matrix over the worker pool.
fn geluRowsPar(x: []f32, rows: usize, cols: usize) void {
    if (llm.pool == null or rows < 2 * q8_tile) {
        geluInPlace(x);
        return;
    }
    var g = GeluBlock{ .x = x, .cols = cols };
    runTasks((rows + q8_tile - 1) / q8_tile, &g, geluBlockTask);
}

/// Conv1d with padding on both sides (ggml_conv_1d_ph).
/// `in` is [in_ch][in_len], `out` is [out_ch][out_len]. `wbuf` stages the weights of one
/// output channel (in_ch * kernel floats) so the kernel does not read the tensor per element.
fn conv1d(
    out: []f32,
    input: []const f32,
    w: Tensor,
    bias: Tensor,
    wbuf: []f32,
    in_ch: usize,
    out_ch: usize,
    in_len: usize,
    out_len: usize,
    stride: usize,
    pad: usize,
) void {
    const kernel: usize = 3;
    for (0..out_ch) |oc| {
        const wbase = oc * in_ch * kernel;
        for (0..in_ch * kernel) |i| wbuf[i] = w.get(wbase + i);
        for (0..out_len) |t| {
            var acc: f32 = bias.get(oc);
            const in_base = t * stride;
            for (0..in_ch) |ic| {
                for (0..kernel) |k| {
                    const pos = in_base + k;
                    if (pos < pad or pos - pad >= in_len) continue;
                    acc += wbuf[ic * kernel + k] * input[ic * in_len + (pos - pad)];
                }
            }
            out[oc * out_len + t] = acc;
        }
    }
}

/// The number of output channels one convolution task handles.
const conv_oc_per_task: usize = 8;

/// The work of one block of output channels of a convolution (one pool task).
const ConvBlock = struct {
    out: []f32,
    input: []const f32,
    w: Tensor,
    bias: Tensor,
    /// The weight buffer of every task (in_ch * kernel floats each).
    wbufs: []f32,
    in_ch: usize,
    out_ch: usize,
    in_len: usize,
    out_len: usize,
    stride: usize,
    pad: usize,
};

/// out[t] += p * input[t * stride + k - pad] for the output positions t0..t1. The order of
/// the sum of every output is the order of the scalar path, so the result is the same.
fn convAxpy(
    out: []f32,
    t0: usize,
    t1: usize,
    p: f32,
    input: []const f32,
    k: usize,
    pad: usize,
    stride: usize,
) void {
    const V = @Vector(f32_lanes, f32);
    const pv: V = @splat(p);
    var t = t0;
    if (stride == 1) {
        while (t + f32_lanes <= t1) : (t += f32_lanes) {
            const v: V = input[t + k - pad ..][0..f32_lanes].*;
            const o: V = out[t..][0..f32_lanes].*;
            out[t..][0..f32_lanes].* = o + pv * v;
        }
    } else {
        // the input of a step of two: the values of every other position of one load
        const mask = @Vector(f32_lanes, i32){ 0, 2, 4, 6, 8, 10, 12, 14 };
        while (t + f32_lanes <= t1) : (t += f32_lanes) {
            const v16 = @as(@Vector(2 * f32_lanes, f32), input[t * stride + k - pad ..][0 .. 2 * f32_lanes].*);
            const v: V = @shuffle(f32, v16, undefined, mask);
            const o: V = out[t..][0..f32_lanes].*;
            out[t..][0..f32_lanes].* = o + pv * v;
        }
    }
    while (t < t1) : (t += 1) {
        out[t] += p * input[t * stride + k - pad];
    }
}

/// One block of output channels of a convolution. Every output keeps the order of the
/// serial path, so the result is the same.
fn convBlockTask(ctx: ?*anyopaque, task: usize) void {
    const c: *ConvBlock = @ptrCast(@alignCast(ctx.?));
    const kernel: usize = 3;
    const wbuf = c.wbufs[task * (c.in_ch * kernel) ..][0 .. c.in_ch * kernel];
    const oc0 = task * conv_oc_per_task;
    const oc1 = @min(c.out_ch, oc0 + conv_oc_per_task);
    for (oc0..oc1) |oc| {
        const wbase = oc * c.in_ch * kernel;
        for (0..c.in_ch * kernel) |i| wbuf[i] = c.w.get(wbase + i);
        const orow = c.out[oc * c.out_len ..][0..c.out_len];
        const b = c.bias.get(oc);
        for (orow) |*v| v.* = b;
        for (0..c.in_ch) |ic| {
            const inrow = c.input[ic * c.in_len ..][0..c.in_len];
            for (0..kernel) |k| {
                // the output positions whose input lies in the row
                const st: i64 = @intCast(c.stride);
                const lo_s = @as(i64, @intCast(c.pad)) - @as(i64, @intCast(k));
                const hi_s = @as(i64, @intCast(c.in_len)) + @as(i64, @intCast(c.pad)) - @as(i64, @intCast(k));
                const lo: usize = if (lo_s <= 0) 0 else @intCast(@divTrunc(lo_s + st - 1, st));
                const hi: usize = @min(c.out_len, @as(usize, @intCast(@divTrunc(hi_s + st - 1, st))));
                if (lo >= hi) continue;
                convAxpy(orow, lo, hi, wbuf[ic * kernel + k], inrow, k, c.pad, c.stride);
            }
        }
    }
}

/// Conv1d with padding on both sides, with the output channels split over the worker
/// pool. `wbufs` holds the weight buffer of every task (in_ch * kernel floats each).
fn conv1dPar(
    out: []f32,
    input: []const f32,
    w: Tensor,
    bias: Tensor,
    wbufs: []f32,
    in_ch: usize,
    out_ch: usize,
    in_len: usize,
    out_len: usize,
    stride: usize,
    pad: usize,
) void {
    const n_tasks = (out_ch + conv_oc_per_task - 1) / conv_oc_per_task;
    var c = ConvBlock{
        .out = out,
        .input = input,
        .w = w,
        .bias = bias,
        .wbufs = wbufs,
        .in_ch = in_ch,
        .out_ch = out_ch,
        .in_len = in_len,
        .out_len = out_len,
        .stride = stride,
        .pad = pad,
    };
    runTasks(n_tasks, &c, convBlockTask);
}

// ---------------------------------------------------------------------------
// audio unpacker
// ---------------------------------------------------------------------------

pub const WavError = error{ NotWav, UnsupportedWav, Truncated };

/// Unpack raw 16-bit mono PCM into float samples (the scale whisper.cpp uses).
pub fn pcmMono16ToFloat(alloc: std.mem.Allocator, bytes: []const u8) ![]f32 {
    const n = bytes.len / 2;
    const out = try alloc.alloc(f32, n);
    for (0..n) |i| {
        const s = std.mem.readInt(i16, bytes[2 * i ..][0..2], .little);
        out[i] = @as(f32, @floatFromInt(s)) / 32768.0;
    }
    return out;
}

/// Unpack a 16 kHz mono 16-bit PCM RIFF/WAVE file into float samples.
pub fn parseWavMono16(alloc: std.mem.Allocator, bytes: []const u8) ![]f32 {
    if (bytes.len < 12) return error.Truncated;
    if (!std.mem.eql(u8, bytes[0..4], "RIFF") or !std.mem.eql(u8, bytes[8..12], "WAVE")) return error.NotWav;

    var pos: usize = 12;
    var format: u16 = 0;
    var channels: u16 = 0;
    var bits: u16 = 0;
    var data: []const u8 = &[_]u8{};
    while (pos + 8 <= bytes.len) {
        const id = bytes[pos..][0..4];
        const size = std.mem.readInt(u32, bytes[pos + 4 ..][0..4], .little);
        const body = pos + 8;
        if (body + size > bytes.len) break;
        if (std.mem.eql(u8, id, "fmt ")) {
            if (size < 16) return error.UnsupportedWav;
            format = std.mem.readInt(u16, bytes[body..][0..2], .little);
            channels = std.mem.readInt(u16, bytes[body + 2 ..][0..2], .little);
            bits = std.mem.readInt(u16, bytes[body + 14 ..][0..2], .little);
        } else if (std.mem.eql(u8, id, "data")) {
            data = bytes[body..][0..size];
        }
        pos = body + size + (size & 1);
    }
    if (format != 1) return error.UnsupportedWav;
    if (channels != 1 or bits != 16) return error.UnsupportedWav;
    return pcmMono16ToFloat(alloc, data);
}

// ---------------------------------------------------------------------------
// encoder
// ---------------------------------------------------------------------------

/// Encoder output: the cross-attention memory (n_audio_ctx tokens x n_audio_state).
/// `frame_offset` selects the 30 s window of the mel spectrogram (whisper.cpp encodes
/// the mel frames [offset, offset + 2 * n_audio_ctx)).
pub fn encode(
    alloc: std.mem.Allocator,
    model: *const Model,
    mel: Mel,
    frame_offset: usize,
) ![]f32 {
    const hp = model.hp;
    const n_state = hp.n_audio_state;
    const n_head = hp.n_audio_head;
    const head_dim = n_state / n_head;
    const mel_frames = 2 * hp.n_audio_ctx;
    const t_enc = tick();

    // the frames of this window: the audio first, then the silence pad
    const n_avail = if (frame_offset < mel.n_frames) mel.n_frames - frame_offset else 0;
    const n_use = @min(n_avail, mel_frames);
    const n_real_avail = if (frame_offset < mel.n_real_frames) mel.n_real_frames - frame_offset else 0;
    const n_real = @min(n_real_avail, n_use);
    // whisper.cpp pads the window with 30 s of silence and always encodes 1500 positions.
    // Only the positions that carry audio are encoded here: the padded positions hold the
    // silence of the mel front end and cost the same as real ones.
    const frames_used = if (truncate_encoder) @min(2 * @max(1, n_real / 2), n_use) else mel_frames;
    const n_ctx = @max(1, frames_used / 2);

    // conv input: bin-major, whisper.cpp pads the tail with silence
    const conv_in = try alloc.alloc(f32, hp.n_mels * frames_used);
    @memset(conv_in, 0.0);
    const n_copy = @min(n_use, frames_used);
    for (0..hp.n_mels) |j| {
        for (0..n_copy) |i| {
            conv_in[j * frames_used + i] = mel.data[j * mel.n_frames + frame_offset + i];
        }
    }

    const conv1_w = try model.tensor("encoder.conv1.weight");
    const conv1_b = try model.tensor("encoder.conv1.bias");
    const conv2_w = try model.tensor("encoder.conv2.weight");
    const conv2_b = try model.tensor("encoder.conv2.bias");

    const conv_w = try alloc.alloc(f32, n_state * 3);
    const c1 = try alloc.alloc(f32, n_state * frames_used);
    const t_conv = tick();
    if (llm.pool != null) {
        // the weight buffer of every output channel block
        const n_tasks = (n_state + conv_oc_per_task - 1) / conv_oc_per_task;
        const wbufs = try alloc.alloc(f32, n_tasks * hp.n_mels * 3);
        conv1dPar(c1, conv_in, conv1_w, conv1_b, wbufs, hp.n_mels, n_state, frames_used, frames_used, 1, 1);
    } else {
        conv1d(c1, conv_in, conv1_w, conv1_b, conv_w, hp.n_mels, n_state, frames_used, frames_used, 1, 1);
    }
    geluRowsPar(c1, n_state, frames_used);

    const c2 = try alloc.alloc(f32, n_state * n_ctx);
    if (llm.pool != null) {
        const n_tasks = (n_state + conv_oc_per_task - 1) / conv_oc_per_task;
        const wbufs = try alloc.alloc(f32, n_tasks * n_state * 3);
        conv1dPar(c2, c1, conv2_w, conv2_b, wbufs, n_state, n_state, frames_used, n_ctx, 2, 1);
    } else {
        conv1d(c2, c1, conv2_w, conv2_b, conv_w, n_state, n_state, frames_used, n_ctx, 2, 1);
    }
    geluRowsPar(c2, n_state, n_ctx);
    if (profiler) |p| p.conv_ms += since(t_conv);

    // token-major matrices from here on
    var x = try alloc.alloc(f32, n_ctx * n_state);
    for (0..n_ctx) |t| {
        for (0..n_state) |d| {
            x[t * n_state + d] = c2[d * n_ctx + t];
        }
    }

    const pe = try model.tensor("encoder.positional_embedding");
    for (0..n_ctx) |t| {
        for (0..n_state) |d| {
            x[t * n_state + d] += pe.get(d + t * n_state);
        }
    }

    const xn = try alloc.alloc(f32, n_ctx * n_state);
    const q = try alloc.alloc(f32, n_ctx * n_state);
    const k = try alloc.alloc(f32, n_ctx * n_state);
    const v = try alloc.alloc(f32, n_ctx * n_state);
    // the keys and the values in the layout of the attention: [head][position][head_dim]
    const kt = try alloc.alloc(f32, n_ctx * n_state);
    const vt = try alloc.alloc(f32, n_ctx * n_state);
    const attn = try alloc.alloc(f32, n_ctx * n_state);
    const proj = try alloc.alloc(f32, n_ctx * n_state);
    const hidden = try alloc.alloc(f32, n_ctx * 4 * n_state);
    const scores = try alloc.alloc(f32, n_ctx);
    // the score buffer of every self attention task
    const n_attn_tasks = n_head * ((n_ctx + attn_t_per_task - 1) / attn_t_per_task);
    const scores_pool = try alloc.alloc(f32, n_attn_tasks * n_ctx);
    const tmp = try alloc.alloc(f32, 4 * n_state);
    // staging buffers for the q8_0 activation quantization (one tile of rows)
    var qs = try allocMatScratch(alloc, n_ctx, 4 * n_state);

    const scale: f32 = 1.0 / @sqrt(@as(f32, @floatFromInt(head_dim)));

    for (0..hp.n_audio_layer) |il| {
        const t_layer = tick();
        const mlp_ln_w = try model.tensorFmt("encoder.blocks.{d}.mlp_ln.weight", .{il});
        const mlp_ln_b = try model.tensorFmt("encoder.blocks.{d}.mlp_ln.bias", .{il});
        const mlp_0_w = try model.tensorFmt("encoder.blocks.{d}.mlp.0.weight", .{il});
        const mlp_0_b = try model.tensorFmt("encoder.blocks.{d}.mlp.0.bias", .{il});
        const mlp_1_w = try model.tensorFmt("encoder.blocks.{d}.mlp.2.weight", .{il});
        const mlp_1_b = try model.tensorFmt("encoder.blocks.{d}.mlp.2.bias", .{il});
        const attn_ln_w = try model.tensorFmt("encoder.blocks.{d}.attn_ln.weight", .{il});
        const attn_ln_b = try model.tensorFmt("encoder.blocks.{d}.attn_ln.bias", .{il});
        const q_w = try model.tensorFmt("encoder.blocks.{d}.attn.query.weight", .{il});
        const q_b = try model.tensorFmt("encoder.blocks.{d}.attn.query.bias", .{il});
        const k_w = try model.tensorFmt("encoder.blocks.{d}.attn.key.weight", .{il});
        const v_w = try model.tensorFmt("encoder.blocks.{d}.attn.value.weight", .{il});
        const v_b = try model.tensorFmt("encoder.blocks.{d}.attn.value.bias", .{il});
        const o_w = try model.tensorFmt("encoder.blocks.{d}.attn.out.weight", .{il});
        const o_b = try model.tensorFmt("encoder.blocks.{d}.attn.out.bias", .{il});

        // pre-norm
        normRows(xn, x, n_ctx, n_state);
        for (0..n_ctx) |t| {
            for (0..n_state) |d| {
                xn[t * n_state + d] = xn[t * n_state + d] * attn_ln_w.get(d) + attn_ln_b.get(d);
            }
        }

        // q, k, v
        const t_attn = tick();
        matMulRows(q, q_w, xn, tmp, &qs, n_ctx, n_state, n_state);
        for (0..n_ctx) |t| {
            for (0..n_state) |d| q[t * n_state + d] += q_b.get(d);
        }
        matMulRows(k, k_w, xn, tmp, &qs, n_ctx, n_state, n_state);
        matMulRows(v, v_w, xn, tmp, &qs, n_ctx, n_state, n_state);
        for (0..n_ctx) |t| {
            for (0..n_state) |d| v[t * n_state + d] += v_b.get(d);
        }
        // the keys and the values by head: the rows of one head then lie next to each other
        for (0..n_head) |h| {
            for (0..n_ctx) |s| {
                const src = s * n_state + h * head_dim;
                const dst = (h * n_ctx + s) * head_dim;
                for (0..head_dim) |d| {
                    kt[dst + d] = k[src + d];
                    vt[dst + d] = v[src + d];
                }
            }
        }

        // self attention
        const t_core = tick();
        selfAttention(attn, q, kt, vt, scores, scores_pool, n_ctx, n_state, n_head, head_dim, scale, il);
        if (profiler) |p| p.enc_attn_core_ms[il] += since(t_core);

        // output projection + residual
        matMulRows(proj, o_w, attn, tmp, &qs, n_ctx, n_state, n_state);
        for (0..n_ctx) |t| {
            for (0..n_state) |d| {
                x[t * n_state + d] += proj[t * n_state + d] + o_b.get(d);
            }
        }

        // feed forward
        const t_ffn = tick();
        normRows(xn, x, n_ctx, n_state);
        for (0..n_ctx) |t| {
            for (0..n_state) |d| {
                xn[t * n_state + d] = xn[t * n_state + d] * mlp_ln_w.get(d) + mlp_ln_b.get(d);
            }
        }

        matMulRows(hidden, mlp_0_w, xn, tmp, &qs, n_ctx, n_state, 4 * n_state);
        for (0..n_ctx) |t| {
            for (0..4 * n_state) |d| hidden[t * 4 * n_state + d] += mlp_0_b.get(d);
        }
        geluRowsPar(hidden, n_ctx, 4 * n_state);
        matMulRows(proj, mlp_1_w, hidden, tmp, &qs, n_ctx, 4 * n_state, n_state);
        for (0..n_ctx) |t| {
            for (0..n_state) |d| {
                x[t * n_state + d] += proj[t * n_state + d] + mlp_1_b.get(d);
            }
        }
        const t_end = tick();
        if (profiler) |p| {
            p.enc_attn_ms[il] += @as(f64, @floatFromInt(t_ffn - t_attn)) / 1e6;
            p.enc_ffn_ms[il] += @as(f64, @floatFromInt(t_end - t_ffn)) / 1e6;
            p.enc_layer_ms[il] += @as(f64, @floatFromInt(t_end - t_layer)) / 1e6;
        }
    }

    // final norm
    const ln_w = try model.tensor("encoder.ln_post.weight");
    const ln_b = try model.tensor("encoder.ln_post.bias");
    normRows(xn, x, n_ctx, n_state);
    for (0..n_ctx) |t| {
        for (0..n_state) |d| {
            x[t * n_state + d] = xn[t * n_state + d] * ln_w.get(d) + ln_b.get(d);
        }
    }

    if (profiler) |p| {
        p.enc_total_ms += since(t_enc);
        p.n_layers = hp.n_audio_layer;
    }
    return x;
}

// ---------------------------------------------------------------------------
// decoder
// ---------------------------------------------------------------------------

/// Decoder state: the self-attention KV cache and the cross-attention memory.
pub const Decoder = struct {
    model: *const Model,
    n_state: usize,
    n_head: usize,
    n_layer: usize,
    n_ctx: usize,
    n_audio_ctx: usize,
    /// The encoder positions that carry audio (the cross attention memory).
    n_enc: usize,
    head_dim: usize,
    kv_scale: f32,
    k_cache: []f32,
    v_cache: []f32,
    cross_k: []f32,
    cross_v: []f32,
    x: []f32,
    xn: []f32,
    q: []f32,
    k: []f32,
    v: []f32,
    attn: []f32,
    proj: []f32,
    hidden: []f32,
    scores: []f32,
    tmp: []f32,
    qs: MatScratch,
    logits: []f32,

    pub fn init(alloc: std.mem.Allocator, model: *const Model, enc: []const f32) !Decoder {
        const hp = model.hp;
        const n_state = hp.n_text_state;
        const n_head = hp.n_text_head;
        const head_dim = n_state / n_head;
        const n_audio_ctx = hp.n_audio_ctx;
        const n_enc = enc.len / n_state;

        var self: Decoder = .{
            .model = model,
            .n_state = n_state,
            .n_head = n_head,
            .n_layer = hp.n_text_layer,
            .n_ctx = hp.n_text_ctx,
            .n_audio_ctx = n_audio_ctx,
            .n_enc = n_enc,
            .head_dim = head_dim,
            .kv_scale = std.math.pow(f32, @as(f32, @floatFromInt(head_dim)), -0.25),
            .k_cache = try alloc.alloc(f32, hp.n_text_layer * hp.n_text_ctx * n_state),
            .v_cache = try alloc.alloc(f32, hp.n_text_layer * hp.n_text_ctx * n_state),
            .cross_k = try alloc.alloc(f32, hp.n_text_layer * n_enc * n_state),
            .cross_v = try alloc.alloc(f32, hp.n_text_layer * n_enc * n_state),
            .x = try alloc.alloc(f32, n_state),
            .xn = try alloc.alloc(f32, n_state),
            .q = try alloc.alloc(f32, n_state),
            .k = try alloc.alloc(f32, n_state),
            .v = try alloc.alloc(f32, n_state),
            .attn = try alloc.alloc(f32, n_state),
            .proj = try alloc.alloc(f32, n_state),
            .hidden = try alloc.alloc(f32, 4 * n_state),
            .scores = try alloc.alloc(f32, n_audio_ctx),
            .tmp = try alloc.alloc(f32, 4 * n_state),
            .qs = try allocMatScratch(alloc, n_enc, 4 * n_state),
            .logits = try alloc.alloc(f32, hp.n_vocab),
        };
        @memset(self.k_cache, 0.0);
        @memset(self.v_cache, 0.0);

        // cross attention memory (whisper_build_graph_cross)
        const t_kv = tick();
        for (0..self.n_layer) |il| {
            const kw = try model.tensorFmt("decoder.blocks.{d}.cross_attn.key.weight", .{il});
            const vw = try model.tensorFmt("decoder.blocks.{d}.cross_attn.value.weight", .{il});
            const vb = try model.tensorFmt("decoder.blocks.{d}.cross_attn.value.bias", .{il});
            const kbase = il * n_enc * n_state;
            const vbase = kbase;
            matMulRows(self.cross_k[kbase..], kw, enc, self.tmp, &self.qs, n_enc, n_state, n_state);
            matMulRows(self.cross_v[vbase..], vw, enc, self.tmp, &self.qs, n_enc, n_state, n_state);
            for (0..n_enc) |t| {
                for (0..n_state) |j| {
                    self.cross_k[kbase + t * n_state + j] *= self.kv_scale;
                    self.cross_v[vbase + t * n_state + j] += vb.get(j);
                }
            }
        }
        if (profiler) |p| p.dec_kv_ms += since(t_kv);

        return self;
    }

    /// Run one decoder step for `token` at position `pos` and leave the logits in `logits`.
    pub fn step(self: *Decoder, token: i32, pos: usize) !void {
        const model = self.model;
        const n_state = self.n_state;
        const head_dim = self.head_dim;
        const t_step = tick();

        const te = try model.tensor("decoder.token_embedding.weight");
        const pe = try model.tensor("decoder.positional_embedding");
        for (0..n_state) |d| {
            self.x[d] = te.get(@as(usize, @intCast(token)) * n_state + d) + pe.get(pos * n_state + d);
        }

        var t_ffn_last: u64 = 0;
        for (0..self.n_layer) |il| {
            const t_self = tick();
            const ln_w = try model.tensorFmt("decoder.blocks.{d}.attn_ln.weight", .{il});
            const ln_b = try model.tensorFmt("decoder.blocks.{d}.attn_ln.bias", .{il});
            const q_w = try model.tensorFmt("decoder.blocks.{d}.attn.query.weight", .{il});
            const q_b = try model.tensorFmt("decoder.blocks.{d}.attn.query.bias", .{il});
            const k_w = try model.tensorFmt("decoder.blocks.{d}.attn.key.weight", .{il});
            const v_w = try model.tensorFmt("decoder.blocks.{d}.attn.value.weight", .{il});
            const v_b = try model.tensorFmt("decoder.blocks.{d}.attn.value.bias", .{il});
            const o_w = try model.tensorFmt("decoder.blocks.{d}.attn.out.weight", .{il});
            const o_b = try model.tensorFmt("decoder.blocks.{d}.attn.out.bias", .{il});

            normVec(self.xn, self.x);
            for (0..n_state) |d| self.xn[d] = self.xn[d] * ln_w.get(d) + ln_b.get(d);

            matVec(self.q, q_w, self.xn, self.tmp, &self.qs, n_state, n_state);
            for (0..n_state) |d| self.q[d] = (self.q[d] + q_b.get(d)) * self.kv_scale;
            matVec(self.k, k_w, self.xn, self.tmp, &self.qs, n_state, n_state);
            for (0..n_state) |d| self.k[d] *= self.kv_scale;
            matVec(self.v, v_w, self.xn, self.tmp, &self.qs, n_state, n_state);
            for (0..n_state) |d| self.v[d] += v_b.get(d);

            const cache_base = il * self.n_ctx * n_state;
            @memcpy(self.k_cache[cache_base + pos * n_state ..][0..n_state], self.k);
            @memcpy(self.v_cache[cache_base + pos * n_state ..][0..n_state], self.v);

            // causal self attention over the cache
            for (0..self.n_head) |h| {
                const off = h * head_dim;
                for (0..pos + 1) |j| {
                    const krow = self.k_cache[cache_base + j * n_state + off ..][0..head_dim];
                    self.scores[j] = dotF32(self.q[off..][0..head_dim], krow);
                }
                softmaxInPlace(self.scores[0 .. pos + 1]);
                const orow = self.attn[off..][0..head_dim];
                @memset(orow, 0.0);
                for (0..pos + 1) |j| {
                    axpy(orow, self.scores[j], self.v_cache[cache_base + j * n_state + off ..][0..head_dim]);
                }
            }

            matVec(self.proj, o_w, self.attn, self.tmp, &self.qs, n_state, n_state);
            for (0..n_state) |d| self.x[d] += self.proj[d] + o_b.get(d);
            const t_cross = tick();

            // cross attention
            const c_ln_w = try model.tensorFmt("decoder.blocks.{d}.cross_attn_ln.weight", .{il});
            const c_ln_b = try model.tensorFmt("decoder.blocks.{d}.cross_attn_ln.bias", .{il});
            const c_q_w = try model.tensorFmt("decoder.blocks.{d}.cross_attn.query.weight", .{il});
            const c_q_b = try model.tensorFmt("decoder.blocks.{d}.cross_attn.query.bias", .{il});
            const c_o_w = try model.tensorFmt("decoder.blocks.{d}.cross_attn.out.weight", .{il});
            const c_o_b = try model.tensorFmt("decoder.blocks.{d}.cross_attn.out.bias", .{il});

            normVec(self.xn, self.x);
            for (0..n_state) |d| self.xn[d] = self.xn[d] * c_ln_w.get(d) + c_ln_b.get(d);
            matVec(self.q, c_q_w, self.xn, self.tmp, &self.qs, n_state, n_state);
            for (0..n_state) |d| self.q[d] += c_q_b.get(d);

            const cross_base = il * self.n_enc * n_state;
            for (0..self.n_head) |h| {
                const off = h * head_dim;
                for (0..self.n_enc) |j| {
                    const krow = self.cross_k[cross_base + j * n_state + off ..][0..head_dim];
                    self.scores[j] = dotF32(self.q[off..][0..head_dim], krow) * self.kv_scale;
                }
                softmaxInPlace(self.scores[0..self.n_enc]);
                const orow = self.attn[off..][0..head_dim];
                @memset(orow, 0.0);
                for (0..self.n_enc) |j| {
                    axpy(orow, self.scores[j], self.cross_v[cross_base + j * n_state + off ..][0..head_dim]);
                }
            }

            matVec(self.proj, c_o_w, self.attn, self.tmp, &self.qs, n_state, n_state);
            for (0..n_state) |d| self.x[d] += self.proj[d] + c_o_b.get(d);
            const t_ffn = tick();

            // feed forward
            const mlp_ln_w = try model.tensorFmt("decoder.blocks.{d}.mlp_ln.weight", .{il});
            const mlp_ln_b = try model.tensorFmt("decoder.blocks.{d}.mlp_ln.bias", .{il});
            const mlp_0_w = try model.tensorFmt("decoder.blocks.{d}.mlp.0.weight", .{il});
            const mlp_0_b = try model.tensorFmt("decoder.blocks.{d}.mlp.0.bias", .{il});
            const mlp_1_w = try model.tensorFmt("decoder.blocks.{d}.mlp.2.weight", .{il});
            const mlp_1_b = try model.tensorFmt("decoder.blocks.{d}.mlp.2.bias", .{il});

            normVec(self.xn, self.x);
            for (0..n_state) |d| self.xn[d] = self.xn[d] * mlp_ln_w.get(d) + mlp_ln_b.get(d);
            matVec(self.hidden, mlp_0_w, self.xn, self.tmp, &self.qs, n_state, 4 * n_state);
            for (0..4 * n_state) |d| self.hidden[d] += mlp_0_b.get(d);
            geluInPlace(self.hidden);
            matVec(self.proj, mlp_1_w, self.hidden, self.tmp, &self.qs, 4 * n_state, n_state);
            for (0..n_state) |d| self.x[d] += self.proj[d] + mlp_1_b.get(d);
            t_ffn_last = tick();
            if (profiler) |p| {
                p.dec_self_ms[profSlot(pos)] += @as(f64, @floatFromInt(t_cross - t_self)) / 1e6;
                p.dec_cross_ms[profSlot(pos)] += @as(f64, @floatFromInt(t_ffn - t_cross)) / 1e6;
                p.dec_ffn_ms[profSlot(pos)] += @as(f64, @floatFromInt(t_ffn_last - t_ffn)) / 1e6;
            }
        }

        // final norm and the vocabulary projection (d_te doubles as the output head)
        const ln_w = try model.tensor("decoder.ln.weight");
        const ln_b = try model.tensor("decoder.ln.bias");
        normVec(self.xn, self.x);
        for (0..n_state) |d| self.xn[d] = self.xn[d] * ln_w.get(d) + ln_b.get(d);
        // whisper.cpp projects with ggml_mul_mat(d_te, cur), so a q8_0 embedding matrix
        // quantizes the activation exactly the way ggml does.
        matVec(self.logits, te, self.xn, self.tmp, &self.qs, n_state, model.hp.n_vocab);
        const t_end = tick();
        if (profiler) |p| {
            p.dec_logits_ms[profSlot(pos)] += @as(f64, @floatFromInt(t_end - t_ffn_last)) / 1e6;
            p.dec_step_ms[profSlot(pos)] += @as(f64, @floatFromInt(t_end - t_step)) / 1e6;
        }
    }

    /// The profile slot of a step (the position is the step index).
    const profIndex = profSlot;
};

// ---------------------------------------------------------------------------
// greedy sampling (whisper_process_logits + whisper_sample_token)
// ---------------------------------------------------------------------------

/// Sampling state that mirrors whisper.cpp's decoder bookkeeping.
pub const Sampler = struct {
    model: *const Model,
    generated: []const i32,
    logprobs: []f32,
    has_ts: bool = false,
    seek_delta: i32 = 0,
    /// The timestamp token with the highest probability in the last step (whisper's token.tid).
    tid: i32 = -1,
    /// The probability mass the timestamp tokens hold (whisper's token.pt).
    pt: f32 = 0,

    /// Apply the whisper.cpp logit filters and return the greedy token.
    pub fn sample(self: *Sampler, logits: []f32) i32 {
        const n_logits = logits.len;
        const is_initial = self.generated.len == 0;
        const sp = self.model.sp;

        if (is_initial) {
            logits[@intCast(sp.eot)] = -std.math.inf(f32);
            logits[@intCast(token_space)] = -std.math.inf(f32);
        }
        logits[@intCast(sp.not_)] = -std.math.inf(f32);
        logits[@intCast(sp.sot)] = -std.math.inf(f32);
        logits[@intCast(sp.nosp)] = -std.math.inf(f32);
        logits[@intCast(sp.solm)] = -std.math.inf(f32);
        logits[@intCast(sp.translate)] = -std.math.inf(f32);
        logits[@intCast(sp.transcribe)] = -std.math.inf(f32);
        logits[@intCast(sp.prev)] = -std.math.inf(f32);
        for (0..sp.lang_count) |i| {
            logits[@intCast(sp.lang_first + @as(i32, @intCast(i)))] = -std.math.inf(f32);
        }

        // timestamps have to appear in pairs
        const beg: usize = @intCast(sp.beg);
        if (self.generated.len > 0) {
            const last_was_ts = self.generated[self.generated.len - 1] >= sp.beg;
            const penultimate_was_ts = self.generated.len < 2 or
                self.generated[self.generated.len - 2] >= sp.beg;
            if (last_was_ts) {
                if (penultimate_was_ts) {
                    for (beg..n_logits) |i| logits[i] = -std.math.inf(f32);
                } else {
                    for (0..@intCast(sp.eot)) |i| logits[i] = -std.math.inf(f32);
                }
            }
        }

        // timestamp tokens must increase
        if (self.has_ts) {
            const tid0: usize = @intCast(@divTrunc(self.seek_delta, 2));
            for (beg..beg + tid0) |i| logits[i] = -std.math.inf(f32);
        }

        // log softmax
        const logprobs = self.logprobs;
        var mx: f32 = -std.math.inf(f32);
        for (logits) |v| {
            if (v > mx) mx = v;
        }
        var sum: f64 = 0.0;
        for (logits) |v| {
            if (v == -std.math.inf(f32)) continue;
            sum += expF(@as(f64, v) - @as(f64, mx));
        }
        const logsumexp = @as(f64, mx) + logF(sum);
        for (logits, 0..) |v, i| {
            logprobs[i] = if (v == -std.math.inf(f32))
                -std.math.inf(f32)
            else
                @floatCast(@as(f64, v) - logsumexp);
        }

        // if the timestamp mass beats the best text token, force a timestamp
        var ts_max: f32 = -std.math.inf(f32);
        var ts_tid: i32 = -1;
        for (logprobs[beg..], 0..) |lp, idx| {
            if (lp > ts_max) {
                ts_max = lp;
                ts_tid = @intCast(beg + idx);
            }
        }
        var ts_sum: f64 = 0.0;
        for (logprobs[beg..]) |lp| {
            if (lp != -std.math.inf(f32)) ts_sum += expF(@as(f64, lp) - @as(f64, ts_max));
        }
        const ts_logprob = if (ts_sum > 0.0)
            @as(f64, ts_max) + logF(ts_sum)
        else
            -std.math.inf(f64);
        // whisper.cpp keeps the timestamp token with the highest probability (token.tid)
        // and the probability mass the timestamp tokens hold (token.pt).
        self.tid = ts_tid;
        self.pt = if (ts_logprob > -std.math.inf(f64))
            @floatCast(expF(@as(f64, ts_max) - logsumexp) / (expF(ts_logprob) + 1e-10))
        else
            0.0;
        var text_max: f32 = -std.math.inf(f32);
        for (logprobs[0..beg]) |lp| {
            if (lp > text_max) text_max = lp;
        }
        if (ts_logprob > @as(f64, text_max)) {
            for (0..beg) |i| logits[i] = -std.math.inf(f32);
        }

        // greedy pick: the first maximum of the probabilities
        var best: i32 = 0;
        var best_p: f32 = -std.math.inf(f32);
        for (logits, 0..) |v, i| {
            const p: f32 = if (v == -std.math.inf(f32))
                -std.math.inf(f32)
            else
                @floatCast(expF(@as(f64, v) - logsumexp));
            if (p > best_p) {
                best_p = p;
                best = @intCast(i);
            }
        }
        return best;
    }
};

/// The probability of one token under the softmax of the logits.
pub fn softmaxProb(logits: []const f32, id: usize) f32 {
    if (id >= logits.len) return 0.0;
    var mx: f32 = -std.math.inf(f32);
    for (logits) |v| {
        if (v > mx) mx = v;
    }
    var sum: f64 = 0.0;
    for (logits) |v| sum += expF(@as(f64, v) - @as(f64, mx));
    const logsumexp = @as(f64, mx) + logF(sum);
    return @floatCast(expF(@as(f64, logits[id]) - logsumexp));
}

/// log(x) for x > 0 (natural logarithm).
pub fn logF(x: f64) f64 {
    if (!(x > 0.0)) return -std.math.inf(f64);
    const l10 = log10F(x);
    return l10 * ln10;
}

// ---------------------------------------------------------------------------
// top level
// ---------------------------------------------------------------------------

/// One 30 s window of the long-form driver (in 10 ms units).
pub const window_units: i32 = 3000;

pub const Options = struct {
    /// Maximum number of generated tokens per window (whisper.cpp uses n_text_ctx / 2 - 4).
    max_tokens: usize = 220,
    /// Language id of whisper's language table (only a multilingual model uses it).
    language: usize = lang_en,
    /// Translate instead of transcribe (multilingual models).
    translate: bool = false,
    /// Skip the silent windows with the energy VAD.
    vad: bool = true,
    /// RMS threshold of the energy VAD (per 20 ms frame).
    vad_threshold: f32 = 0.01,
};

/// One segment of a transcription.
pub const Segment = struct {
    /// Start of the segment in milliseconds.
    start_ms: i64,
    /// End of the segment in milliseconds.
    end_ms: i64,
    /// The decoded text of the segment.
    text: []u8,
};

pub const Result = struct {
    /// Generated token ids of the whole transcription.
    tokens: []i32,
    /// Decoded text of the whole transcription.
    text: []u8,
    /// The segments with their timestamps.
    segments: []Segment,
    /// Number of mel frames the front end produced.
    mel_frames: usize,
};

/// whisper.cpp's no_speech_thold: a window with a higher no-speech probability is dropped.
pub const no_speech_thold: f32 = 0.6;
/// whisper.cpp's logprob_thold: the average logprob a no-speech window has to fall below.
pub const logprob_thold: f32 = -1.0;
/// The token the whisper models emit when a window holds no speech.
pub const no_speech_marker: []const u8 = "[BLANK_AUDIO]";

/// The energy VAD: true when the 30 s window at `seek` holds no speech.
pub fn windowIsSilent(samples: []const f32, seek: i32, opts: Options) bool {
    const start = @as(usize, @intCast(@max(seek, 0))) * hop;
    if (start >= samples.len) return true;
    const end = @min(samples.len, start + @as(usize, @intCast(window_units)) * hop);
    const frame: usize = 2 * hop; // 20 ms
    var i = start;
    while (i < end) {
        const stop = @min(i + frame, end);
        var acc: f64 = 0.0;
        for (samples[i..stop]) |v| acc += @as(f64, v) * @as(f64, v);
        const rms = @sqrt(acc / @as(f64, @floatFromInt(stop - i)));
        if (rms > opts.vad_threshold) return false;
        i = stop;
    }
    return true;
}

/// The time of a timestamp token in milliseconds (whisper.cpp: seek + 2 * (tid - beg)).
fn tokenTimeMs(seek: i32, tid: i32, beg: i32) i64 {
    const clamped = if (tid < beg) beg else tid;
    return @as(i64, seek + 2 * (clamped - beg)) * 10;
}

// ---------------------------------------------------------------------------
// the working set
// ---------------------------------------------------------------------------

/// The bytes the region of the result holds: the tokens, the text and the segments of
/// every window of the longest accepted upload.
const result_bytes: usize = 4 * 1024 * 1024;

/// Transcribe 16 kHz mono float samples (greedy decoding, whisper.cpp semantics).
/// The working set is a fixed buffer: the scratch of a window is released when the
/// window ends, so the peak does not grow with the number of windows.
pub fn transcribe(
    alloc: std.mem.Allocator,
    model_bytes: []const u8,
    samples: []const f32,
    opts: Options,
) !Result {
    const hp = Model.readHParams(model_bytes) orelse return error.ModelInitFailed;
    const work_buf = try alloc.alloc(u8, workingSetBytes(hp, samples.len));
    defer alloc.free(work_buf);
    var fba = std.heap.FixedBufferAllocator.init(work_buf);
    return transcribeWith(&fba, alloc, model_bytes, samples, opts);
}

/// Transcribe with a caller supplied working set and allocator for the result. The
/// working set is a fixed buffer: the scratch of a window is released when the window
/// ends, so the peak does not grow with the number of windows. The result allocator
/// must not be the working set: the result outlives the windows.
pub fn transcribeWith(
    fba: *std.heap.FixedBufferAllocator,
    alloc: std.mem.Allocator,
    model_bytes: []const u8,
    samples: []const f32,
    opts: Options,
) !Result {
    const a = fba.allocator();
    const t_parse = tick();
    const model = try Model.parse(a, model_bytes);
    if (profiler) |p| p.parse_ms += since(t_parse);
    const plan = MelPlan.init();

    const n_frames = melFrameCount(samples.len);
    const mel_buf = try a.alloc(f32, model.hp.n_mels * n_frames);
    const scratch_len = samples.len + stage_1_pad + 2 * stage_2_pad + 4096;
    const scratch = try a.alloc(f32, scratch_len);
    const t_mel = tick();
    const mel = logMelSpectrogram(&plan, samples, model.filters, mel_buf, scratch, 0);
    if (profiler) |p| p.mel_ms += since(t_mel);

    return transcribeWindows(fba, alloc, &model, mel, samples, opts);
}

/// The long-form driver: 30 s windows with the timestamp-token stitching of whisper.cpp
/// and an energy VAD that skips the silent windows.
fn transcribeWindows(
    fba: *std.heap.FixedBufferAllocator,
    alloc: std.mem.Allocator,
    model: *const Model,
    mel: Mel,
    samples: []const f32,
    opts: Options,
) !Result {
    const a = fba.allocator();
    const sp = model.sp;
    const seek_end: i32 = @intCast(melClipLen(samples.len));
    const delta_min: i32 = 10;
    const audio_len_ms: i64 = @intCast(@divTrunc(samples.len * 1000, sample_rate));

    var all_tokens = std.ArrayList(i32).empty;
    var all_segments = std.ArrayList(Segment).empty;
    var all_text = std.ArrayList(u8).empty;

    var seek: i32 = 0;
    while (seek + delta_min < seek_end) {
        // the energy VAD skips the windows without speech
        if (opts.vad and windowIsSilent(samples, seek, opts)) {
            seek += window_units;
            continue;
        }

        // the working set is a bump allocator: the scratch of the window (the encoder,
        // the decoder and the token lists) is released when the window ends, otherwise
        // the scratch of every window adds up. The samples, the mel and the result live
        // outside the rewound region.
        const mark = fba.end_index;
        defer fba.end_index = mark;

        const enc = try encode(a, model, mel, @intCast(seek));
        var dec = try Decoder.init(a, model, enc);

        // the prompt: <|startoftranscript|> and, for a multilingual model, the language
        // and the task token
        var n_past: usize = 0;
        try dec.step(sp.sot, n_past);
        n_past += 1;
        if (model.multilingual) {
            try dec.step(sp.lang_first + @as(i32, @intCast(opts.language)), n_past);
            n_past += 1;
            try dec.step(if (opts.translate) sp.translate else sp.transcribe, n_past);
            n_past += 1;
        }

        var sampler = Sampler{
            .model = model,
            .generated = &.{},
            .logprobs = try a.alloc(f32, model.hp.n_vocab),
            .seek_delta = 100 * 100, // whisper.cpp: 100 * WHISPER_CHUNK_SIZE
        };
        // whisper.cpp reads the no-speech probability from the first decode, before the
        // logit filters run
        const no_speech_prob = softmaxProb(dec.logits, @intCast(sp.nosp));
        var sum_logprobs: f64 = 0.0;
        var tokens = std.ArrayList(i32).empty;
        var tids = std.ArrayList(i32).empty;
        var has_ts = false;
        var result_len: usize = 0;
        var failed = false;
        const n_max = model.hp.n_text_ctx / 2 - 4;
        var i: usize = 0;
        while (i < n_max) {
            const t_sample = tick();
            const token = sampler.sample(dec.logits);
            if (profiler) |p| {
                p.sampler_ms[if (i < 256) i else 255] += since(t_sample);
                p.n_steps = i + 1;
            }
            try tokens.append(a, token);
            try tids.append(a, sampler.tid);
            sampler.generated = tokens.items;
            sum_logprobs += @as(f64, sampler.logprobs[@intCast(token)]);

            // whisper.cpp slides the window on the timestamp tokens
            if (token > sp.beg) {
                const seek_delta_new: i32 = 2 * (token - sp.beg);
                if (has_ts and sampler.seek_delta > seek_delta_new and result_len < i) {
                    failed = true;
                    break;
                }
                sampler.seek_delta = seek_delta_new;
                sampler.has_ts = true;
                has_ts = true;
                result_len = i + 1;
            }

            if (token == sp.eot or
                (opts.max_tokens > 0 and i >= opts.max_tokens) or
                (has_ts and seek + sampler.seek_delta + delta_min >= seek_end))
            {
                if (result_len == 0) {
                    if (seek + sampler.seek_delta + delta_min >= seek_end) {
                        result_len = i + 1;
                    } else {
                        failed = true;
                        break;
                    }
                }
                break;
            }

            // whisper.cpp gives up when the decode repeats itself until the end of the window
            if (i == n_max - 1 and (result_len == 0 or sampler.seek_delta < 100 * 100 / 2)) {
                failed = true;
                break;
            }

            try dec.step(token, n_past + i);
            i += 1;
        }

        // whisper.cpp drops a window the model marked as no speech: either the no-speech
        // probability beats the threshold or the model emitted the no-speech marker
        const avg_logprobs = if (result_len > 0)
            sum_logprobs / @as(f64, @floatFromInt(result_len))
        else
            -std.math.inf(f64);
        var is_no_speech = no_speech_prob > no_speech_thold and avg_logprobs < logprob_thold;
        if (!is_no_speech) {
            // the whisper models spell the no-speech marker over several tokens
            var window_text = std.ArrayList(u8).empty;
            for (tokens.items) |tok| {
                if (tok < sp.eot) try window_text.appendSlice(a, model.tokenText(tok));
            }
            is_no_speech = std.mem.indexOf(u8, window_text.items, no_speech_marker) != null;
        }

        // the segments of this window (whisper.cpp's result_all loop)
        if (!failed and !is_no_speech and tokens.items.len > 0) {
            var seg_text = std.ArrayList(u8).empty;
            var t0 = tokenTimeMs(seek, tids.items[0], sp.beg);
            var ti: usize = 0;
            while (ti < tokens.items.len) : (ti += 1) {
                const tok = tokens.items[ti];
                if (tok < sp.eot) {
                    try seg_text.appendSlice(a, model.tokenText(tok));
                }
                if (tok > sp.beg) {
                    const t1 = @min(tokenTimeMs(seek, tids.items[ti], sp.beg), audio_len_ms);
                    if (seg_text.items.len > 0) {
                        try all_segments.append(alloc, .{
                            .start_ms = t0,
                            .end_ms = t1,
                            .text = try alloc.dupe(u8, seg_text.items),
                        });
                        try all_text.appendSlice(alloc, seg_text.items);
                        seg_text.clearRetainingCapacity();
                    }
                    t0 = t1;
                    // consecutive timestamp tokens move the start of the next segment
                    while (ti + 1 < tokens.items.len and tokens.items[ti + 1] > sp.beg) {
                        ti += 1;
                        t0 = tokenTimeMs(seek, tids.items[ti], sp.beg);
                    }
                }
            }
            if (seg_text.items.len > 0) {
                const t1 = @min(tokenTimeMs(seek, sampler.seek_delta, sp.beg), audio_len_ms);
                try all_segments.append(alloc, .{
                    .start_ms = t0,
                    .end_ms = t1,
                    .text = try alloc.dupe(u8, seg_text.items),
                });
                try all_text.appendSlice(alloc, seg_text.items);
            }
        }

        if (!is_no_speech) {
            for (tokens.items) |tok| {
                // the end-of-text marker terminates the sequence, it is not a generated token
                if (tok == sp.eot) continue;
                try all_tokens.append(alloc, tok);
            }
        }

        // a window that ends with a single timestamp advances by the whole window
        // (whisper.cpp's single_timestamp_ending). The end-of-text marker terminates the
        // sequence, so it does not count as content here.
        var seek_delta = sampler.seek_delta;
        var n_eff = tokens.items.len;
        if (n_eff > 0 and tokens.items[n_eff - 1] == sp.eot) n_eff -= 1;
        if (n_eff > 1 and
            tokens.items[n_eff - 2] < sp.beg and
            tokens.items[n_eff - 1] > sp.beg)
        {
            seek_delta = @min(seek_end - seek, window_units);
        }
        // a window that does not move the seek forward would decode the same audio again
        if (seek_delta <= 0) seek_delta = @min(seek_end - seek, window_units);
        seek += seek_delta;
    }

    const result: Result = .{
        .tokens = try alloc.dupe(i32, all_tokens.items),
        .text = try alloc.dupe(u8, all_text.items),
        .segments = try alloc.dupe(Segment, all_segments.items),
        .mel_frames = mel.n_frames,
    };
    // the accumulation lists are scratch of the result region
    all_tokens.deinit(alloc);
    all_text.deinit(alloc);
    all_segments.deinit(alloc);
    return result;
}

// ---------------------------------------------------------------------------
// lane state
// ---------------------------------------------------------------------------

/// The ASR lane: the whisper checkpoint the HTTP and the MCP surface transcribe with.
pub const Lane = struct {
    /// The raw ggml checkpoint (owned by the loader).
    model_buf: []u8 = &.{},
    /// The working set of the forward pass (owned by the loader).
    work_buf: []u8 = &.{},
    /// True when a checkpoint is loaded.
    ready: bool = false,
    /// The NVMe slot the checkpoint was loaded from.
    active_slot: ?u8 = null,
    /// Load time of the last checkpoint in milliseconds.
    last_load_ms: u64 = 0,
    /// Duration of the last transcription in milliseconds.
    last_ms: u64 = 0,
    /// The model name the surfaces report.
    name: []const u8 = "whisper",

    pub fn unload(self: *Lane) void {
        self.model_buf = &.{};
        self.work_buf = &.{};
        self.ready = false;
        self.active_slot = null;
    }

    /// Transcribe a 16 kHz mono PCM16 RIFF/WAVE body. The working set of the forward pass
    /// and the result come from `work_buf`, the checkpoint from `model_buf`.
    pub fn transcribeWav(self: *Lane, wav_bytes: []const u8, opts: Options) !Result {
        if (!self.ready) return error.LaneNotReady;
        if (self.work_buf.len <= result_bytes) return error.OutOfMemory;
        // the working set grows from the bottom of the buffer, the region of the result
        // grows from the top
        var fba = std.heap.FixedBufferAllocator.init(self.work_buf[0 .. self.work_buf.len - result_bytes]);
        var res = std.heap.FixedBufferAllocator.init(self.work_buf[self.work_buf.len - result_bytes ..]);
        const samples = try parseWavMono16(fba.allocator(), wav_bytes);
        return transcribeWith(&fba, res.allocator(), self.model_buf, samples, opts);
    }
};

/// The lane instance the HTTP and the MCP surface share.
pub var lane: Lane = .{};

/// The size of the buffer the lane needs for a clip of `max_samples` samples: the
/// working set of the forward pass and the region of the result.
pub fn workSetBytes(hp: HParams, max_samples: usize) usize {
    return workingSetBytes(hp, max_samples) + result_bytes;
}

/// The size of the working set the forward pass needs for a clip of `max_samples`
/// samples: the samples, the mel front end and the scratch of one window. The scratch
/// of a window is released when the window ends, so the working set does not grow with
/// the number of windows.
pub fn workingSetBytes(hp: HParams, max_samples: usize) usize {
    const n_frames = melFrameCount(max_samples);
    const mel = hp.n_mels * n_frames * 4;
    const samples = max_samples * 4;
    const scratch = (max_samples + stage_1_pad + 2 * stage_2_pad + 4096) * 4;
    // the scratch of one quantized matmul: the widened activations of every tile row
    const nb = (4 * hp.n_audio_state) / qk8_0;
    const mat_tasks = (hp.n_audio_ctx + q8_tile - 1) / q8_tile;
    const mat_scratch = 2 * (mat_tasks * nb * qk8_0 * q8_tile * 2 + // the widened values
        mat_tasks * nb * q8_tile * 4 + // the scale of every block of every row
        mat_tasks * nb * 4 + // the weight scales
        q8_tile * nb * q8_0_block_bytes); // the q8_0 staging
    const enc = hp.n_mels * 2 * hp.n_audio_ctx * 4 + // conv input
        hp.n_audio_state * 2 * hp.n_audio_ctx * 4 + // conv1 output
        hp.n_audio_state * hp.n_audio_ctx * 4 + // conv2 output
        7 * hp.n_audio_ctx * hp.n_audio_state * 4 + // x, xn, q, k, v, attn, proj
        2 * hp.n_audio_ctx * hp.n_audio_state * 4 + // the keys and values by head
        hp.n_audio_head * ((hp.n_audio_ctx + attn_t_per_task - 1) / attn_t_per_task) * hp.n_audio_ctx * 4 + // the scores
        hp.n_audio_ctx * 4 * hp.n_audio_state * 4 + // hidden
        mat_scratch; // the scratch of the quantized matmuls
    const dec = 2 * hp.n_text_layer * hp.n_text_ctx * hp.n_text_state * 4 + // self attention cache
        2 * hp.n_text_layer * hp.n_audio_ctx * hp.n_text_state * 4 + // cross attention memory
        hp.n_vocab * 4 + // logits
        16 * hp.n_text_state * 4; // the per step vectors
    // the working set is a bump allocator over one buffer, so the peak is what counts
    return mel + samples + scratch + enc + dec + 8 * 1024 * 1024;
}
