// SPDX-License-Identifier: GPL-3.0-only
// Bounded command framing and sequence echo adapted from Paperdrop.
const std = @import("std");
const posix = std.posix;
const model = @import("model.zig");
const eq = std.mem.eql;
const max_line = 4096;
const separators = " \t\r";

const Line = struct {
    text: []const u8,
    overflow: bool = false,

    fn sequence(self: Line) ?[]const u8 {
        var words = std.mem.tokenizeAny(u8, self.text, separators);
        _ = words.next() orelse return null;
        const seq = words.next() orelse return null;
        if (self.overflow and words.index == self.text.len) return null;
        const digits = if (seq[0] == '+' or seq[0] == '-') seq[1..] else seq;
        return if (decimal(digits)) seq else null;
    }
};

const Reader = struct {
    // One extra byte distinguishes a complete token at the limit from a
    // clipped one. Discard the rest of a long line until its newline.
    bytes: [max_line + 1]u8 = undefined,
    len: usize = 0,

    fn push(r: *Reader, byte: u8) ?Line {
        if (byte == '\n') {
            defer r.len = 0;
            return .{ .text = r.bytes[0..r.len], .overflow = r.len > max_line };
        }
        if (r.len < r.bytes.len) {
            r.bytes[r.len] = byte;
            r.len += 1;
        }
        return null;
    }
};

const Style = struct {
    theme: model.Theme,
    joints: model.Joints,
    camera: model.Camera,
    finish: model.Finish,
    speed: f64,
    camera_speed: f64 = model.default_camera_speed,
    pipes: u4,
    radius: f32 = model.default_pipe_radius,
    wireframe: bool,
    glow: bool = false,
    pulse: f32 = model.default_pulse,
};
const Command = union(enum) { style: Style, reset: ?u64 };
const Key = enum { theme, joints, camera, finish, speed, @"camera-speed", pipes, radius, wireframe, glow, pulse };

fn parseBool(value: []const u8) ?bool {
    if (eq(u8, value, "on") or eq(u8, value, "true") or eq(u8, value, "1")) return true;
    if (eq(u8, value, "off") or eq(u8, value, "false") or eq(u8, value, "0")) return false;
    return null;
}

fn decimal(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |byte| if (!std.ascii.isDigit(byte)) return false;
    return true;
}

fn parse(line: Line, current: Style) !Command {
    if (line.overflow or line.text.len > max_line) return error.LineTooLong;
    const text = if (std.mem.endsWith(u8, line.text, "\r")) line.text[0 .. line.text.len - 1] else line.text;
    if (!std.unicode.utf8ValidateSlice(text)) return error.InvalidUtf8;
    for (text) |byte| if ((byte < 0x20 and byte != '\t') or byte == 0x7f) return error.InvalidCharacter;
    if (line.sequence() == null) return error.InvalidSequence;
    var words = std.mem.tokenizeAny(u8, text, separators);
    const verb = words.next().?;
    _ = words.next().?;
    if (eq(u8, verb, "RESET")) {
        const arg = words.next() orelse return .{ .reset = null };
        if (words.next() != null) return error.ExtraArguments;
        if (!std.mem.startsWith(u8, arg, "seed=") or !decimal(arg[5..])) return error.InvalidSeed;
        return .{ .reset = std.fmt.parseUnsigned(u64, arg[5..], 10) catch return error.InvalidSeed };
    }
    if (!eq(u8, verb, "STYLE")) return error.UnknownCommand;
    var style = current;
    var seen: std.EnumSet(Key) = .initEmpty();
    while (words.next()) |word| {
        const split = std.mem.indexOfScalar(u8, word, '=') orelse return error.InvalidAssignment;
        const key = std.meta.stringToEnum(Key, word[0..split]) orelse return error.UnknownKey;
        const value = word[split + 1 ..];
        if (value.len == 0 or std.mem.indexOfScalar(u8, value, '=') != null) return error.InvalidAssignment;
        if (seen.contains(key)) return error.DuplicateKey;
        seen.insert(key);
        switch (key) {
            .theme => style.theme = std.meta.stringToEnum(model.Theme, value) orelse return error.InvalidTheme,
            .joints => style.joints = std.meta.stringToEnum(model.Joints, value) orelse return error.InvalidJoints,
            .camera => style.camera = std.meta.stringToEnum(model.Camera, value) orelse return error.InvalidCamera,
            .finish => style.finish = std.meta.stringToEnum(model.Finish, value) orelse return error.InvalidFinish,
            .speed => {
                for (value) |ch| if (std.mem.indexOfScalar(u8, "0123456789.eE+-", ch) == null) return error.InvalidSpeed;
                style.speed = try model.parseSpeed(value);
            },
            .@"camera-speed" => style.camera_speed = try model.parseCameraSpeed(value),
            .pipes => {
                if (!decimal(value)) return error.InvalidPipeCount;
                style.pipes = std.fmt.parseUnsigned(u4, value, 10) catch return error.InvalidPipeCount;
                if (style.pipes == 0 or style.pipes > model.max_pipe_count) return error.InvalidPipeCount;
            },
            .radius => style.radius = try model.parsePipeRadius(value),
            .wireframe => style.wireframe = parseBool(value) orelse return error.InvalidWireframe,
            .glow => style.glow = parseBool(value) orelse return error.InvalidGlow,
            .pulse => style.pulse = try model.parsePulse(value),
        }
    }
    return .{ .style = style };
}

pub const Session = struct {
    pub const drain_grace = 2 * std.time.ns_per_s;
    reader: Reader = .{},
    chunk: [512]u8 = undefined,
    start: usize = 0,
    end: usize = 0,
    reply: [max_line + 64]u8 = undefined,
    reply_start: usize = 0,
    reply_end: usize = 0,
    eof: bool = false,
    drain_until: ?u64 = null,
    speed: f64,

    pub fn pending(s: *const Session) bool {
        return s.reply_start != s.reply_end;
    }
    pub fn buffered(s: *const Session) bool {
        return s.start != s.end;
    }
    pub fn hangup(s: *Session, now: u64) void {
        if (s.drain_until == null) s.drain_until = now +| drain_grace;
    }
    pub fn queue(s: *Session, line: []const u8) void {
        std.debug.assert(!s.pending());
        @memcpy(s.reply[0..line.len], line);
        s.reply_start = 0;
        s.reply_end = line.len;
    }
    pub fn flush(s: *Session, fd: *?i32) !void {
        if (!s.pending()) return;
        const n = posix.write(fd.*.?, s.reply[s.reply_start..s.reply_end]) catch |err| switch (err) {
            error.WouldBlock => return,
            error.BrokenPipe => {
                fd.* = null;
                s.reply_start = s.reply_end;
                return;
            },
            else => return err,
        };
        if (n == 0) return error.WriteZero;
        s.reply_start += n;
    }
    fn command(s: *Session, line: Line, sim: *model.Model, frozen: ?usize) !void {
        const cmd = try parse(line, .{
            .theme = sim.theme,
            .joints = sim.joints,
            .camera = sim.camera,
            .finish = sim.finish,
            .speed = s.speed,
            .camera_speed = sim.camera_speed,
            .pipes = sim.pipe_count,
            .radius = sim.pipe_radius,
            .wireframe = sim.wireframe,
            .glow = sim.glow,
            .pulse = sim.pulse,
        });
        switch (cmd) {
            .style => |style| {
                sim.setPipeRadius(style.radius);
                sim.restyle(style.theme, style.joints, style.pipes);
                if (sim.camera == .static and style.camera == .orbit) sim.phase = 0.52;
                sim.camera = style.camera;
                sim.camera_speed = style.camera_speed;
                sim.finish = style.finish;
                sim.wireframe = style.wireframe;
                sim.glow = style.glow;
                sim.pulse = style.pulse;
                s.speed = style.speed;
            },
            .reset => |seed| {
                sim.reset(seed orelse sim.seed);
                if (frozen) |segments| sim.freezeAt(segments);
            },
        }
    }
    // One nonblocking chunk and at most one command per loop. A burst or a
    // blocked reply cannot starve frame commits, audio, or shutdown signals.
    pub fn receive(s: *Session, fd: ?i32, sim: *model.Model, frozen: ?usize, now: u64) !bool {
        if (s.eof) return false;
        if (!s.buffered()) {
            const n = posix.read(posix.STDIN_FILENO, &s.chunk) catch |err| switch (err) {
                error.WouldBlock => return false,
                else => return err,
            };
            s.start = 0;
            s.end = n;
            if (n == 0) {
                s.hangup(now);
                s.eof = true;
                return false;
            }
        }
        if (s.pending()) return false;
        while (s.buffered()) {
            const byte = s.chunk[s.start];
            s.start += 1;
            const line = s.reader.push(byte) orelse continue;
            const seq = line.sequence() orelse return false;
            const result = s.command(line, sim, frozen);
            if (fd != null) {
                s.reply_start = 0;
                const reply = if (result) |_| try std.fmt.bufPrint(&s.reply, "OK {s}\n", .{seq}) else |err| try std.fmt.bufPrint(&s.reply, "ERR {s} {s}\n", .{ seq, @errorName(err) });
                s.reply_end = reply.len;
            }
            return if (result) |_| true else |_| false;
        }
        return false;
    }
};

const initial: Style = .{ .theme = .classic, .joints = .classic, .camera = .static, .finish = .glossy, .speed = 1, .pipes = 1, .wireframe = false };

test "STYLE is atomic, accepts all fields and preserves omitted values" {
    const line: Line = .{ .text = "STYLE -004 theme=sunset camera=orbit finish=metallic speed=2.0 pipes=4 joints=teapot wireframe=on\r" };
    try std.testing.expectEqualStrings("-004", line.sequence().?);
    const style = (try parse(line, initial)).style;
    try std.testing.expectEqual(Style{ .theme = .sunset, .joints = .teapot, .camera = .orbit, .finish = .metallic, .speed = 2, .pipes = 4, .wireframe = true }, style);
    try std.testing.expectEqual(style, (try parse(.{ .text = "STYLE 2" }, style)).style);
    try std.testing.expectError(error.InvalidSpeed, parse(.{ .text = "STYLE 3 theme=jade speed=99" }, style));
    try std.testing.expectError(error.InvalidSpeed, parse(.{ .text = "STYLE 3 speed=nan" }, style));
    try std.testing.expectError(error.DuplicateKey, parse(.{ .text = "STYLE 3 pipes=1 pipes=2" }, style));
    try std.testing.expectError(error.InvalidPipeCount, parse(.{ .text = "STYLE 3 pipes=9" }, style));
    try std.testing.expectError(error.UnknownKey, parse(.{ .text = "STYLE 3 count=3" }, style));
}

test "STYLE accepts all sixteen themes and wireframe toggles" {
    for (std.enums.values(model.Theme)) |expected| {
        var buf: [64]u8 = undefined;
        const cmd = try std.fmt.bufPrint(&buf, "STYLE 1 theme={s}", .{@tagName(expected)});
        try std.testing.expectEqual(expected, (try parse(.{ .text = cmd }, initial)).style.theme);
    }
    for ([_][]const u8{ "on", "true", "1" }) |yes| {
        var buf: [64]u8 = undefined;
        const cmd = try std.fmt.bufPrint(&buf, "STYLE 2 wireframe={s}", .{yes});
        try std.testing.expect((try parse(.{ .text = cmd }, initial)).style.wireframe);
    }
    var enabled = initial;
    enabled.wireframe = true;
    for ([_][]const u8{ "off", "false", "0" }) |no| {
        var buf: [64]u8 = undefined;
        const cmd = try std.fmt.bufPrint(&buf, "STYLE 3 wireframe={s}", .{no});
        try std.testing.expect(!(try parse(.{ .text = cmd }, enabled)).style.wireframe);
    }
    for ([_][]const u8{ "yes", "no", "ON", "2", "-1" }) |bad| {
        var buf: [64]u8 = undefined;
        const cmd = try std.fmt.bufPrint(&buf, "STYLE 4 wireframe={s}", .{bad});
        try std.testing.expectError(error.InvalidWireframe, parse(.{ .text = cmd }, initial));
    }
    try std.testing.expectError(error.DuplicateKey, parse(.{ .text = "STYLE 5 wireframe=on wireframe=off" }, initial));
    var sim = model.Model.init(7, .classic, .classic, 1);
    var session: Session = .{ .speed = 1 };
    try session.command(.{ .text = "STYLE 6 theme=aurora wireframe=on" }, &sim, null);
    try std.testing.expect(sim.theme == .aurora and sim.wireframe);
    try session.command(.{ .text = "STYLE 7 wireframe=off" }, &sim, null);
    try std.testing.expect(sim.theme == .aurora and !sim.wireframe);
}

test "RESET checks seed, arity, encoding and command framing" {
    try std.testing.expectEqual(@as(?u64, null), (try parse(.{ .text = "RESET 1" }, initial)).reset);
    try std.testing.expectEqual(std.math.maxInt(u64), (try parse(.{ .text = "RESET +1 seed=18446744073709551615" }, initial)).reset.?);
    try std.testing.expectError(error.InvalidSeed, parse(.{ .text = "RESET 2 seed=-1" }, initial));
    try std.testing.expectError(error.ExtraArguments, parse(.{ .text = "RESET 2 seed=1 seed=2" }, initial));
    try std.testing.expectError(error.InvalidSequence, parse(.{ .text = "RESET 1_1" }, initial));
    try std.testing.expectError(error.InvalidUtf8, parse(.{ .text = "RESET 2 \xff" }, initial));
    try std.testing.expectError(error.InvalidCharacter, parse(.{ .text = "RESET 2\r seed=5" }, initial));
    try std.testing.expectError(error.UnknownCommand, parse(.{ .text = "OTHER 2" }, initial));
    var reader: Reader = .{};
    for ("STYLE 11" ++ " " ** (max_line - 8)) |byte| try std.testing.expect(reader.push(byte) == null);
    try std.testing.expect((try parse(reader.push('\n').?, initial)) == .style);
    for ("STYLE 12 " ++ "x" ** (max_line * 2)) |byte| try std.testing.expect(reader.push(byte) == null);
    const overflow = reader.push('\n').?;
    try std.testing.expectEqualStrings("12", overflow.sequence().?);
    try std.testing.expectError(error.LineTooLong, parse(overflow, initial));
    for ("RESET 13") |byte| try std.testing.expect(reader.push(byte) == null);
    try std.testing.expect((try parse(reader.push('\n').?, initial)) == .reset);
}

test "STYLE parses joints=crystal, radius, camera-speed, and glow atomically and updates live state" {
    const cmd = "STYLE 42 theme=cyber joints=crystal camera=orbit camera-speed=3.5 radius=1.75 finish=metallic speed=1.25 pipes=6 wireframe=on glow=on";
    const parsed = (try parse(.{ .text = cmd }, initial)).style;
    try std.testing.expectEqual(Style{
        .theme = .cyber,
        .joints = .crystal,
        .camera = .orbit,
        .finish = .metallic,
        .speed = 1.25,
        .camera_speed = 3.5,
        .pipes = 6,
        .radius = 1.75,
        .wireframe = true,
        .glow = true,
    }, parsed);
    try std.testing.expectEqual(parsed, (try parse(.{ .text = "STYLE 43" }, parsed)).style);

    for ([_][]const u8{ "on", "true", "1" }) |yes| {
        var buf: [64]u8 = undefined;
        const line = try std.fmt.bufPrint(&buf, "STYLE 1 glow={s}", .{yes});
        try std.testing.expect((try parse(.{ .text = line }, initial)).style.glow);
    }
    for ([_][]const u8{ "off", "false", "0" }) |no| {
        var buf: [64]u8 = undefined;
        const line = try std.fmt.bufPrint(&buf, "STYLE 2 glow={s}", .{no});
        try std.testing.expect(!(try parse(.{ .text = line }, parsed)).style.glow);
    }
    for ([_][]const u8{ "yes", "no", "ON", "2", "-1" }) |bad| {
        var buf: [64]u8 = undefined;
        const line = try std.fmt.bufPrint(&buf, "STYLE 3 glow={s}", .{bad});
        try std.testing.expectError(error.InvalidGlow, parse(.{ .text = line }, initial));
    }
    for ([_][]const u8{ "0.49", "2.01", "nan", "inf", "-1", "1_0" }) |bad| {
        var buf: [64]u8 = undefined;
        const line = try std.fmt.bufPrint(&buf, "STYLE 4 theme=vapor radius={s}", .{bad});
        try std.testing.expectError(error.InvalidPipeRadius, parse(.{ .text = line }, initial));
    }
    for ([_][]const u8{ "0.24", "4.01", "nan", "inf", "0", "1_0" }) |bad| {
        var buf: [64]u8 = undefined;
        const line = try std.fmt.bufPrint(&buf, "STYLE 5 theme=tokyo camera-speed={s}", .{bad});
        try std.testing.expectError(error.InvalidCameraSpeed, parse(.{ .text = line }, initial));
    }
    try std.testing.expectError(error.DuplicateKey, parse(.{ .text = "STYLE 6 glow=on glow=off" }, initial));
    try std.testing.expectError(error.DuplicateKey, parse(.{ .text = "STYLE 7 radius=0.5 radius=1.5" }, initial));
    try std.testing.expectError(error.DuplicateKey, parse(.{ .text = "STYLE 8 camera-speed=1.0 camera-speed=2.0" }, initial));

    var sim = model.Model.init(9, .classic, .classic, 1);
    for (0..15) |_| sim.step();
    const cursor_before = sim.cursor;
    var session: Session = .{ .speed = 1 };
    try session.command(.{ .text = "STYLE 9 theme=vapor joints=crystal radius=1.5 camera=drift camera-speed=2.5 glow=on" }, &sim, null);
    try std.testing.expect(sim.theme == .vapor and sim.joints == .crystal and sim.pipe_radius == 1.5 and sim.camera == .drift and sim.camera_speed == 2.5 and sim.glow and sim.cursor == cursor_before);
    const rev_after = sim.geometry_revision;
    try session.command(.{ .text = "STYLE 10 radius=0.75 glow=off" }, &sim, null);
    try std.testing.expect(sim.pipe_radius == 0.75 and !sim.glow and sim.geometry_revision > rev_after and sim.cursor == cursor_before);
}

test "STYLE parses joints=gear, pulse, and new curated themes atomically" {
    const cmd = "STYLE 77 theme=catppuccin joints=gear pulse=1.25 glow=on";
    const parsed = (try parse(.{ .text = cmd }, initial)).style;
    try std.testing.expectEqual(model.Theme.catppuccin, parsed.theme);
    try std.testing.expectEqual(model.Joints.gear, parsed.joints);
    try std.testing.expectEqual(@as(f32, 1.25), parsed.pulse);
    try std.testing.expect(parsed.glow);
    try std.testing.expectEqual(parsed, (try parse(.{ .text = "STYLE 78" }, parsed)).style);

    for ([_][]const u8{ "-0.1", "2.01", "nan", "inf", "on", "1_0" }) |bad| {
        var buf: [64]u8 = undefined;
        const line = try std.fmt.bufPrint(&buf, "STYLE 79 theme=dracula joints=gear pulse={s}", .{bad});
        try std.testing.expectError(error.InvalidPulse, parse(.{ .text = line }, initial));
    }
    try std.testing.expectError(error.DuplicateKey, parse(.{ .text = "STYLE 80 pulse=0.5 pulse=1.0" }, initial));

    var sim = model.Model.init(13, .classic, .classic, 1);
    for (0..12) |_| sim.step();
    const cursor_before = sim.cursor;
    var session: Session = .{ .speed = 1 };
    try session.command(.{ .text = "STYLE 81 theme=gruvbox joints=gear pulse=1.6" }, &sim, null);
    try std.testing.expect(sim.theme == .gruvbox and sim.joints == .gear and sim.pulse == 1.6 and sim.cursor == cursor_before);
    try std.testing.expectError(error.InvalidPulse, session.command(.{ .text = "STYLE 82 theme=dracula pulse=2.5" }, &sim, null));
    try std.testing.expect(sim.theme == .gruvbox and sim.joints == .gear and sim.pulse == 1.6);
    try session.command(.{ .text = "STYLE 83 theme=rosepine pulse=0" }, &sim, null);
    try std.testing.expect(sim.theme == .rosepine and sim.joints == .gear and sim.pulse == 0);
}
