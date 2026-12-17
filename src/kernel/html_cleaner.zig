// src/kernel/html_cleaner.zig - Zero-Allocation Streaming HTML Sanitizer for Kyaotik Edge Pipe
// Freestanding x86_64, zero libc, flat iterative state machine.

const std = @import("std");

pub const HtmlSanitizer = struct {
    const State = enum {
        text,
        in_tag,
        in_script,
        in_style,
        in_svg,
        in_nav,
        in_footer,
        in_noscript,
        in_comment,
    };

    /// Sanitizes raw HTML into clean, human-readable plain text.
    /// Discards scripts, styles, nav, footer, svg, noscript, comments, and tags.
    /// Decodes common HTML entities. Collapses redundant whitespace. Bounded by out_buf.len (zero memory allocation).
    pub fn sanitize(raw: []const u8, out_buf: []u8) usize {
        if (raw.len == 0 or out_buf.len == 0) return 0;

        var state: State = .text;
        var out_pos: usize = 0;
        var i: usize = 0;
        var last_was_ws = true; // Avoid leading whitespace
        var tag_start: usize = 0;
        var in_quote: ?u8 = null;

        while (i < raw.len and out_pos < out_buf.len) {
            const b = raw[i];

            switch (state) {
                .text => {
                    if (b == '<') {
                        // Check for comment <!--
                        if (i + 3 < raw.len and raw[i + 1] == '!' and raw[i + 2] == '-' and raw[i + 3] == '-') {
                            state = .in_comment;
                            i += 4;
                            continue;
                        }

                        // Check for <script
                        if (startsWithTag(raw[i..], "<script")) {
                            state = .in_script;
                            i += 7;
                            continue;
                        }

                        // Check for <style
                        if (startsWithTag(raw[i..], "<style")) {
                            state = .in_style;
                            i += 6;
                            continue;
                        }

                        // Check for <svg
                        if (startsWithTag(raw[i..], "<svg")) {
                            state = .in_svg;
                            i += 4;
                            continue;
                        }

                        // Check for <nav
                        if (startsWithTag(raw[i..], "<nav")) {
                            state = .in_nav;
                            i += 4;
                            continue;
                        }

                        // Check for <footer
                        if (startsWithTag(raw[i..], "<footer")) {
                            state = .in_footer;
                            i += 7;
                            continue;
                        }

                        // Check for <noscript
                        if (startsWithTag(raw[i..], "<noscript")) {
                            state = .in_noscript;
                            i += 9;
                            continue;
                        }

                        tag_start = i;
                        state = .in_tag;
                        in_quote = null;
                        i += 1;
                        continue;
                    }

                    if (b == '&') {
                        // Decode entity
                        const entity_end = findEntityEnd(raw[i..]);
                        if (entity_end) |end_idx| {
                            const entity = raw[i .. i + end_idx + 1];
                            const decoded_char = decodeEntity(entity);
                            if (decoded_char) |ch| {
                                if (ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r') {
                                    if (!last_was_ws and out_pos < out_buf.len) {
                                        out_buf[out_pos] = ' ';
                                        out_pos += 1;
                                        last_was_ws = true;
                                    }
                                } else {
                                    if (out_pos < out_buf.len) {
                                        out_buf[out_pos] = ch;
                                        out_pos += 1;
                                        last_was_ws = false;
                                    }
                                }
                                i += entity.len;
                                continue;
                            }
                        }
                    }

                    // Whitespace handling
                    if (b == ' ' or b == '\t' or b == '\r' or b == '\n') {
                        if (!last_was_ws and out_pos < out_buf.len) {
                            out_buf[out_pos] = ' ';
                            out_pos += 1;
                            last_was_ws = true;
                        }
                    } else {
                        // Normal visible character (preserve ascii / utf-8 bytes)
                        if (b >= 32 and b != 127) {
                            out_buf[out_pos] = b;
                            out_pos += 1;
                            last_was_ws = false;
                        }
                    }
                    i += 1;
                },

                .in_tag => {
                    if (in_quote) |q| {
                        if (b == q) in_quote = null;
                    } else {
                        if (b == '"' or b == '\'') {
                            in_quote = b;
                        } else if (b == '>') {
                            const tag_content = raw[tag_start .. i + 1];
                            if (isBlockTag(tag_content)) {
                                // Ensure clean sentence or newline separation
                                if (!last_was_ws and out_pos < out_buf.len) {
                                    out_buf[out_pos] = '\n';
                                    out_pos += 1;
                                    last_was_ws = true;
                                }
                            }
                            state = .text;
                        }
                    }
                    i += 1;
                },

                .in_script => {
                    if (b == '<' and startsWithIgnoreCase(raw[i..], "</script")) {
                        var k = i + 8;
                        while (k < raw.len and (raw[k] == ' ' or raw[k] == '\t' or raw[k] == '\r' or raw[k] == '\n')) : (k += 1) {}
                        if (k < raw.len and raw[k] == '>') {
                            state = .text;
                            i = k + 1;
                            continue;
                        }
                    }
                    i += 1;
                },

                .in_style => {
                    if (b == '<' and startsWithIgnoreCase(raw[i..], "</style")) {
                        var k = i + 7;
                        while (k < raw.len and (raw[k] == ' ' or raw[k] == '\t' or raw[k] == '\r' or raw[k] == '\n')) : (k += 1) {}
                        if (k < raw.len and raw[k] == '>') {
                            state = .text;
                            i = k + 1;
                            continue;
                        }
                    }
                    i += 1;
                },

                .in_svg => {
                    if (b == '<' and startsWithIgnoreCase(raw[i..], "</svg")) {
                        var k = i + 5;
                        while (k < raw.len and (raw[k] == ' ' or raw[k] == '\t' or raw[k] == '\r' or raw[k] == '\n')) : (k += 1) {}
                        if (k < raw.len and raw[k] == '>') {
                            state = .text;
                            i = k + 1;
                            continue;
                        }
                    }
                    i += 1;
                },

                .in_nav => {
                    if (b == '<' and startsWithIgnoreCase(raw[i..], "</nav")) {
                        var k = i + 5;
                        while (k < raw.len and (raw[k] == ' ' or raw[k] == '\t' or raw[k] == '\r' or raw[k] == '\n')) : (k += 1) {}
                        if (k < raw.len and raw[k] == '>') {
                            state = .text;
                            i = k + 1;
                            continue;
                        }
                    }
                    i += 1;
                },

                .in_footer => {
                    if (b == '<' and startsWithIgnoreCase(raw[i..], "</footer")) {
                        var k = i + 8;
                        while (k < raw.len and (raw[k] == ' ' or raw[k] == '\t' or raw[k] == '\r' or raw[k] == '\n')) : (k += 1) {}
                        if (k < raw.len and raw[k] == '>') {
                            state = .text;
                            i = k + 1;
                            continue;
                        }
                    }
                    i += 1;
                },

                .in_noscript => {
                    if (b == '<' and startsWithIgnoreCase(raw[i..], "</noscript")) {
                        var k = i + 10;
                        while (k < raw.len and (raw[k] == ' ' or raw[k] == '\t' or raw[k] == '\r' or raw[k] == '\n')) : (k += 1) {}
                        if (k < raw.len and raw[k] == '>') {
                            state = .text;
                            i = k + 1;
                            continue;
                        }
                    }
                    i += 1;
                },

                .in_comment => {
                    if (b == '-' and i + 2 < raw.len and raw[i + 1] == '-' and raw[i + 2] == '>') {
                        state = .text;
                        i += 3;
                        continue;
                    }
                    i += 1;
                },
            }
        }

        // Trim trailing whitespace or newline
        while (out_pos > 0 and (out_buf[out_pos - 1] == ' ' or out_buf[out_pos - 1] == '\n' or out_buf[out_pos - 1] == '\r')) {
            out_pos -= 1;
        }

        return out_pos;
    }

    fn startsWithTag(haystack: []const u8, tag_prefix: []const u8) bool {
        if (!startsWithIgnoreCase(haystack, tag_prefix)) return false;
        if (haystack.len == tag_prefix.len) return true;
        const next_ch = haystack[tag_prefix.len];
        return next_ch == '>' or next_ch == ' ' or next_ch == '/' or next_ch == '\t' or next_ch == '\r' or next_ch == '\n';
    }

    fn startsWithIgnoreCase(haystack: []const u8, prefix: []const u8) bool {
        if (haystack.len < prefix.len) return false;
        for (prefix, 0..) |p, idx| {
            const h = haystack[idx];
            const p_lower = if (p >= 'A' and p <= 'Z') p + 32 else p;
            const h_lower = if (h >= 'A' and h <= 'Z') h + 32 else h;
            if (p_lower != h_lower) return false;
        }
        return true;
    }

    fn isBlockTag(tag: []const u8) bool {
        // tag looks like "<p>", "</p>", "<div class='x'>", "<br/>", "<h1>"
        if (tag.len < 3) return false;
        var inner = tag[1 .. tag.len - 1];
        if (inner.len > 0 and inner[0] == '/') {
            inner = inner[1..];
        }
        // Extract tag name up to space or slash
        var name_len: usize = 0;
        while (name_len < inner.len and inner[name_len] != ' ' and inner[name_len] != '/' and inner[name_len] != '>') {
            name_len += 1;
        }
        const name = inner[0..name_len];

        const block_names = [_][]const u8{
            "p",          "P",
            "div",        "DIV",
            "br",         "BR",
            "h1",         "H1",
            "h2",         "H2",
            "h3",         "H3",
            "h4",         "H4",
            "h5",         "H5",
            "h6",         "H6",
            "li",         "LI",
            "tr",         "TR",
            "blockquote", "BLOCKQUOTE",
            "article",    "ARTICLE",
            "section",    "SECTION",
        };

        for (block_names) |bn| {
            if (std.mem.eql(u8, name, bn)) return true;
        }
        return false;
    }

    fn findEntityEnd(slice: []const u8) ?usize {
        var len: usize = 1;
        while (len < slice.len and len <= 10) : (len += 1) {
            if (slice[len] == ';') return len;
            if (slice[len] == '<' or slice[len] == ' ' or slice[len] == '&') return null;
        }
        return null;
    }

    fn decodeEntity(entity: []const u8) ?u8 {
        if (std.mem.eql(u8, entity, "&quot;")) return '"';
        if (std.mem.eql(u8, entity, "&apos;")) return '\'';
        if (std.mem.eql(u8, entity, "&#39;")) return '\'';
        if (std.mem.eql(u8, entity, "&#x27;")) return '\'';
        if (std.mem.eql(u8, entity, "&amp;")) return '&';
        if (std.mem.eql(u8, entity, "&lt;")) return '<';
        if (std.mem.eql(u8, entity, "&gt;")) return '>';
        if (std.mem.eql(u8, entity, "&nbsp;")) return ' ';
        return null;
    }
};

test "HtmlSanitizer: basic tag stripping" {
    const raw = "<html><body><h1>Hello World</h1><p>This is a <b>test</b>.</p></body></html>";
    var buf: [256]u8 = undefined;
    const n = HtmlSanitizer.sanitize(raw, &buf);
    const cleaned = buf[0..n];
    try std.testing.expect(std.mem.indexOf(u8, cleaned, "Hello World") != null);
    try std.testing.expect(std.mem.indexOf(u8, cleaned, "This is a test.") != null);
    try std.testing.expect(std.mem.indexOf(u8, cleaned, "<h1>") == null);
}

test "HtmlSanitizer: discard script and style" {
    const raw = "<p>Real Text</p><script>console.log('malicious'); var x = 10;</script><style>body { color: red; }</style><p>End Text</p>";
    var buf: [256]u8 = undefined;
    const n = HtmlSanitizer.sanitize(raw, &buf);
    const cleaned = buf[0..n];
    try std.testing.expect(std.mem.indexOf(u8, cleaned, "Real Text") != null);
    try std.testing.expect(std.mem.indexOf(u8, cleaned, "End Text") != null);
    try std.testing.expect(std.mem.indexOf(u8, cleaned, "console.log") == null);
    try std.testing.expect(std.mem.indexOf(u8, cleaned, "color: red") == null);
}

test "HtmlSanitizer: entity decoding" {
    const raw = "AT&amp;T &quot;quoted&quot; &#39;single&#39; 5 &lt; 10 &gt; 3&nbsp;end";
    var buf: [256]u8 = undefined;
    const n = HtmlSanitizer.sanitize(raw, &buf);
    const cleaned = buf[0..n];
    try std.testing.expectEqualStrings("AT&T \"quoted\" 'single' 5 < 10 > 3 end", cleaned);
}

test "HtmlSanitizer: discard comment" {
    const raw = "Before <!-- this is a comment <tag> --> After";
    var buf: [256]u8 = undefined;
    const n = HtmlSanitizer.sanitize(raw, &buf);
    const cleaned = buf[0..n];
    try std.testing.expectEqualStrings("Before After", cleaned);
}

test "HtmlSanitizer: quoted attributes containing >" {
    const raw = "<a title=\"price > 100 and val < 50\" href='/item'>Click Here</a>";
    var buf: [256]u8 = undefined;
    const n = HtmlSanitizer.sanitize(raw, &buf);
    const cleaned = buf[0..n];
    try std.testing.expectEqualStrings("Click Here", cleaned);
}

test "HtmlSanitizer: closing script and style with whitespace" {
    const raw = "<p>Start</p><script >evil()</script ><style \r\n>body{}</style > <p>End</p>";
    var buf: [256]u8 = undefined;
    const n = HtmlSanitizer.sanitize(raw, &buf);
    const cleaned = buf[0..n];
    try std.testing.expectEqualStrings("Start\nEnd", cleaned);
}

test "HtmlSanitizer: Edge Pipe discard nav, footer, svg, and noscript" {
    const raw = "<nav class='top'>Home | Pricing | Login</nav><article><h1>New AI Release</h1><svg><path d='M0 0'/></svg><p>Clean body content.</p></article><noscript>Enable JS</noscript><footer>Copyright 2026</footer>";
    var buf: [256]u8 = undefined;
    const n = HtmlSanitizer.sanitize(raw, &buf);
    const cleaned = buf[0..n];
    try std.testing.expect(std.mem.indexOf(u8, cleaned, "New AI Release") != null);
    try std.testing.expect(std.mem.indexOf(u8, cleaned, "Clean body content.") != null);
    try std.testing.expect(std.mem.indexOf(u8, cleaned, "Pricing") == null);
    try std.testing.expect(std.mem.indexOf(u8, cleaned, "Copyright") == null);
    try std.testing.expect(std.mem.indexOf(u8, cleaned, "Enable JS") == null);
}
