// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");
pub const Vec = @Vector(3, f32);
pub const Theme = enum {
    classic,
    jade,
    everforest,
    cyber,
    copper,
    mono,
    nord,
    sunset,
    tokyo,
    amber,
    vapor,
    aurora,
    catppuccin,
    gruvbox,
    dracula,
    rosepine,

    fn palette(theme: Theme) []const Material {
        return switch (theme) {
            .classic => &classic,
            .jade => &jade,
            .everforest => &everforest,
            .cyber => &cyber,
            .copper => &copper,
            .mono => &mono,
            .nord => &nord,
            .sunset => &sunset,
            .tokyo => &tokyo,
            .amber => &amber,
            .vapor => &vapor,
            .aurora => &aurora,
            .catppuccin => &catppuccin,
            .gruvbox => &gruvbox,
            .dracula => &dracula,
            .rosepine => &rosepine,
        };
    }
    fn fitting(theme: Theme) ?Material {
        return switch (theme) {
            .classic, .jade => null,
            .everforest => material(0xE8D9AF, 0.10, 0.43), // warm cream
            .cyber => material(0xD8EDFF, 0.94, 0.18), // chrome
            .copper => material(0xB4B4A9, 0.77, 0.43), // pewter
            .mono => material(0xBAC7D7, 0.92, 0.21), // polished steel
            .nord => material(0xD8DEE9, 0.75, 0.32), // snow silver
            .sunset => material(0xE8B862, 0.84, 0.38), // brushed gold
            .tokyo => material(0xC0CAF5, 0.82, 0.26), // moonlit periwinkle silver
            .amber => material(0xFFE4A3, 0.78, 0.24), // bright phosphor champagne
            .vapor => material(0xFFF3B0, 0.80, 0.24), // pastel sunset chrome
            .aurora => material(0xDDF6F0, 0.84, 0.24), // glacial silver
            .catppuccin => material(0xF5E0DC, 0.72, 0.28), // rosewater satin pearl
            .gruvbox => material(0xEBDBB2, 0.68, 0.36), // warm cream brass
            .dracula => material(0xF8F8F2, 0.84, 0.22), // moonlight chrome
            .rosepine => material(0xF6C177, 0.80, 0.28), // brushed rose gold
        };
    }
};
pub const Joints = enum { classic, mixed, teapot, crystal, gear };
pub const Camera = enum { static, orbit, drift };
pub const Finish = enum(i32) { glossy = 0, matte = 1, metallic = 2 };
pub const Reaction = struct { energy: f32 = 0, kick: f32 = 0 };
pub const Material = struct {
    color: Vec,
    metallic: f32 = -1, // Keep the original lighting on classic and jade.
    roughness: f32 = 0,
};
fn material(hex: u24, metallic: f32, roughness: f32) Material {
    const rgb: @Vector(3, u8) = .{ @truncate(hex >> 16), @truncate(hex >> 8), @truncate(hex) };
    return .{ .color = @as(Vec, @floatFromInt(rgb)) / @as(Vec, @splat(255)), .metallic = metallic, .roughness = roughness };
}
const classic = [_]Material{ .{ .color = .{ 0.86, 0.86, 0.9 } }, .{ .color = .{ 0.2, 0.55, 0.95 } }, .{ .color = .{ 0.95, 0.35, 0.3 } }, .{ .color = .{ 0.3, 0.8, 0.4 } }, .{ .color = .{ 0.98, 0.8, 0.1 } }, .{ .color = .{ 0.75, 0.35, 0.9 } } };
const jade = [_]Material{ .{ .color = .{ 0.1, 0.84, 0.56 } }, .{ .color = .{ 0.58, 0.96, 0.75 } }, .{ .color = .{ 0.13, 0.62, 0.61 } }, .{ .color = .{ 0.85, 0.79, 0.46 } }, .{ .color = .{ 0.34, 0.77, 0.88 } }, .{ .color = .{ 0.92, 1, 0.87 } } };
const everforest = [_]Material{
    material(0xA7C080, 0.06, 0.64), material(0x83C092, 0.08, 0.58), material(0x7FBBB3, 0.13, 0.55),
    material(0xDBBC7F, 0.29, 0.46), material(0xD699B6, 0.05, 0.67),
};
const cyber = [_]Material{
    material(0x00CEF5, 0.52, 0.27), material(0xFA299D, 0.34, 0.31),
    material(0xA558FC, 0.38, 0.28), material(0x3D66FA, 0.48, 0.34),
};
const copper = [_]Material{
    material(0xCD835E, 0.86, 0.43), material(0x4CA99A, 0.18, 0.72),
    material(0xB89A50, 0.83, 0.36), material(0x9F694A, 0.81, 0.53),
};
const mono = [_]Material{
    material(0xA9B4BF, 0.78, 0.39), material(0x555A60, 0.60, 0.52),
    material(0xEBEBE7, 0.19, 0.38), material(0x32343B, 0.28, 0.32),
};
const nord = [_]Material{
    material(0x81A1C1, 0.26, 0.38), material(0x5EAAA8, 0.28, 0.46),
    material(0xC7E7F2, 0.14, 0.36), material(0x515D88, 0.36, 0.54),
};
const sunset = [_]Material{
    material(0xC46650, 0.15, 0.54), material(0xFF917C, 0.20, 0.41),
    material(0xB84C8C, 0.34, 0.43), material(0x572C59, 0.39, 0.52),
};
const tokyo = [_]Material{
    material(0x7AA2F7, 0.32, 0.34), material(0x7DCFFF, 0.42, 0.26),
    material(0xBB9AF7, 0.36, 0.30), material(0xF7768E, 0.28, 0.35),
    material(0x4158A6, 0.44, 0.40),
};
const amber = [_]Material{
    material(0xFFB000, 0.48, 0.26), material(0xFFCC4D, 0.54, 0.22),
    material(0xE07A18, 0.42, 0.36), material(0x9E4B10, 0.58, 0.44),
};
const vapor = [_]Material{
    material(0x01CDFE, 0.38, 0.25), material(0xFF71CE, 0.26, 0.30),
    material(0xB967FF, 0.34, 0.28), material(0x05FFA1, 0.30, 0.29),
};
const aurora = [_]Material{
    material(0x2EE59D, 0.30, 0.30), material(0x38D9F5, 0.36, 0.28),
    material(0x8B5CF6, 0.38, 0.34), material(0x1FA68A, 0.26, 0.42),
    material(0xC084FC, 0.32, 0.31),
};
const catppuccin = [_]Material{
    material(0x94E2D5, 0.24, 0.36), material(0xB4BEFE, 0.28, 0.34),
    material(0xFAB387, 0.22, 0.38), material(0xF5C2E7, 0.20, 0.35),
    material(0xCBA6F7, 0.30, 0.33),
};
const gruvbox = [_]Material{
    material(0xFE8019, 0.28, 0.44), material(0xB8BB26, 0.18, 0.52),
    material(0xFB4934, 0.22, 0.46), material(0xFABD2F, 0.38, 0.36),
    material(0x8EC07C, 0.20, 0.48),
};
const dracula = [_]Material{
    material(0xBD93F9, 0.36, 0.30), material(0xFF79C6, 0.30, 0.28),
    material(0x8BE9FD, 0.40, 0.25), material(0x50FA7B, 0.32, 0.29),
    material(0x6272A4, 0.44, 0.40),
};
const rosepine = [_]Material{
    material(0xEBBCBA, 0.26, 0.36), material(0x31748F, 0.38, 0.40),
    material(0x9CCFD8, 0.28, 0.32), material(0xC4A7E7, 0.32, 0.34),
    material(0xEB6F92, 0.24, 0.38),
};
pub const default_pipe_count = 1;
pub const max_pipe_count = 8;
pub const default_pipe_radius: f32 = 1.0;
pub const min_pipe_radius = 0.5;
pub const max_pipe_radius = 2.0;
pub const default_camera_speed: f64 = 1.0;
pub const min_camera_speed = 0.25;
pub const max_camera_speed = 4.0;
pub const default_pulse: f32 = 0.0;
pub const min_pulse = 0.0;
pub const max_pulse = 2.0;
fn validFloatChars(value: []const u8) bool {
    if (value.len == 0) return false;
    for (value) |ch| if (std.mem.indexOfScalar(u8, "0123456789.eE+-", ch) == null) return false;
    return true;
}
pub fn parseSpeed(value: []const u8) !f64 {
    const speed = std.fmt.parseFloat(f64, value) catch return error.InvalidSpeed;
    if (!std.math.isFinite(speed) or speed < 0.25 or speed > 4.0) return error.InvalidSpeed;
    return speed;
}
pub fn parsePipeRadius(value: []const u8) !f32 {
    if (!validFloatChars(value)) return error.InvalidPipeRadius;
    const radius = std.fmt.parseFloat(f64, value) catch return error.InvalidPipeRadius;
    if (!std.math.isFinite(radius) or radius < min_pipe_radius or radius > max_pipe_radius) return error.InvalidPipeRadius;
    return @floatCast(radius);
}
pub fn parseCameraSpeed(value: []const u8) !f64 {
    if (!validFloatChars(value)) return error.InvalidCameraSpeed;
    const speed = std.fmt.parseFloat(f64, value) catch return error.InvalidCameraSpeed;
    if (!std.math.isFinite(speed) or speed < min_camera_speed or speed > max_camera_speed) return error.InvalidCameraSpeed;
    return speed;
}
pub fn parsePulse(value: []const u8) !f32 {
    if (!validFloatChars(value)) return error.InvalidPulse;
    const pulse = std.fmt.parseFloat(f64, value) catch return error.InvalidPulse;
    if (!std.math.isFinite(pulse) or pulse < min_pulse or pulse > max_pulse) return error.InvalidPulse;
    return if (pulse == 0) 0 else @floatCast(pulse);
}
const max_segments = 200;
const Cell = @Vector(3, i16);
const directions = [_]Cell{ .{ 1, 0, 0 }, .{ -1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, -1, 0 }, .{ 0, 0, 1 }, .{ 0, 0, -1 } };
const count = 15 * 11 * 15;
// Half-extents at seven world units per cell, plus clearance for the spout.
pub const bounds = Vec{ 49 + 3, 35 + 3, 49 + 3 };
pub const gear_tip_scale: f32 = 2.10;
fn index(p: Cell) ?usize {
    if (@reduce(.Or, @abs(p) > @as(@Vector(3, u16), .{ 7, 5, 7 }))) return null;
    return @intCast(p[0] + 7 + 15 * (p[1] + 5) + 165 * (p[2] + 7));
}
fn cell(i: usize) Cell {
    const p: Cell = .{ @intCast(i % 15), @intCast(i / 15 % 11), @intCast(i / 165) };
    return p - Cell{ 7, 5, 7 };
}
// Independent streams keep the route invariant under style changes.
const Stream = struct {
    state: u32 = 2166136261,
    fn init(seed: u64, scene: u64, name: []const u8) Stream {
        var buf: [64]u8 = undefined;
        var r: Stream = .{};
        for (std.fmt.bufPrint(&buf, "{d}/{d}/{s}", .{ seed, scene, name }) catch unreachable) |c| r.state = (r.state ^ c) *% 16777619;
        return r;
    }
    fn pick(r: *Stream, n: usize) usize {
        r.state +%= 0x9e3779b9;
        var v = r.state;
        v = (v ^ (v >> 16)) *% 0x21f0aaad;
        v = (v ^ (v >> 15)) *% 0x735a2d97;
        return @intCast((@as(u64, v ^ (v >> 15)) * n) >> 32);
    }
};
pub const Event = struct {
    kind: enum { start, tube, elbow, ball, pot, end, teapot, crystal, gear },
    corner: Vec,
    material: Material,
    dir: Vec = @splat(0),
    next: Vec = @splat(0),
    along: f32 = 0,
    trimmed: bool = false,
    round_start: bool = true,
};
pub const Model = struct {
    seed: u64,
    theme: Theme,
    joints: Joints,
    pipe_count: u4,
    events: [count]Event = undefined,
    len: usize = 0,
    cursor: usize = 1,
    clear: u8 = 0,
    scene: u64 = 0,
    geometry_revision: u64 = 0,
    progress: f64 = 0,
    pipe_radius: f32 = default_pipe_radius,
    camera_speed: f64 = default_camera_speed,
    camera: Camera = .static,
    finish: Finish = .glossy,
    wireframe: bool = false,
    glow: bool = false,
    pulse: f32 = default_pulse,
    pulse_phase: f64 = 0,
    reaction: Reaction = .{},
    phase: f64 = 0,

    pub fn init(seed: u64, theme: Theme, joints: Joints, pipe_count: u4) Model {
        std.debug.assert(pipe_count >= 1 and pipe_count <= max_pipe_count);
        var m: Model = .{ .seed = seed, .theme = theme, .joints = joints, .pipe_count = pipe_count };
        m.plan();
        return m;
    }

    pub fn fitting(m: *const Model) ?Material {
        return m.theme.fitting();
    }

    pub fn projectionBounds(m: *const Model) Vec {
        if (m.joints != .gear) return bounds;
        const clearance = @max(@as(f32, 3), gear_tip_scale * m.pipe_radius);
        return .{ 49 + clearance, 35 + clearance, 49 + clearance };
    }

    pub fn setPipeRadius(m: *Model, radius: f32) void {
        std.debug.assert(std.math.isFinite(radius) and radius >= min_pipe_radius and radius <= max_pipe_radius);
        if (m.pipe_radius == radius) return;
        m.pipe_radius = radius;
        m.geometry_revision +%= 1;
    }

    pub fn restyle(m: *Model, theme: Theme, joints: Joints, pipes: u4) void {
        if (m.theme == theme and m.joints == joints and m.pipe_count == pipes) return;
        const visible = m.cursor;
        var grown = std.StaticBitSet(count).initEmpty();
        for (m.events[0..visible]) |e| grown.set(eventIndex(e));
        const clear = m.clear;
        m.theme = theme;
        m.joints = joints;
        m.pipe_count = pipes;
        m.plan();
        {
            // Keep every grown cell on screen. Apply the new batch order to
            // the remaining cells, preserving their rounds and dependencies.
            var remaining: [count]Event = undefined;
            var shown: usize = 0;
            var waiting: usize = 0;
            var round_start = true;
            for (m.events[0..m.len]) |e| {
                round_start = round_start or e.round_start;
                if (grown.isSet(eventIndex(e))) {
                    m.events[shown] = e;
                    shown += 1;
                } else {
                    remaining[waiting] = e;
                    remaining[waiting].round_start = round_start;
                    round_start = false;
                    waiting += 1;
                }
            }
            std.debug.assert(shown == visible);
            @memcpy(m.events[shown..m.len], remaining[0..waiting]);
        }
        m.cursor = visible;
        m.clear = clear;
    }

    fn eventIndex(e: Event) usize {
        return index(@intFromFloat(e.corner / @as(Vec, @splat(7)))).?;
    }

    pub fn reset(m: *Model, seed: u64) void {
        m.seed = seed;
        m.scene = 0;
        m.progress = 0;
        m.pulse_phase = 0;
        m.plan();
    }

    // Routes are planned in the original order, then grown a round at a time.
    // Each round contains the next event of every pipe still in this batch.
    fn interleave(m: *Model, ends: []const usize) void {
        if (ends.len <= 2) return;
        var scratch: [max_pipe_count * (max_segments + 1)]Event = undefined;
        const base = ends[0];
        const group = m.events[base..ends[ends.len - 1]];
        @memcpy(scratch[0..group.len], group);
        var written: usize = 0;
        for (0..max_segments + 1) |round| {
            const first = written;
            for (ends[0 .. ends.len - 1], ends[1..]) |start, end| {
                if (start + round >= end) continue;
                group[written] = scratch[start - base + round];
                group[written].round_start = written == first;
                written += 1;
            }
            if (written == group.len) break;
        }
    }
    fn plan(m: *Model) void {
        m.geometry_revision +%= 1;
        var walk = Stream.init(m.seed, m.scene, "walk");
        var ink = Stream.init(m.seed, m.scene, "ink");
        var joint = Stream.init(m.seed, m.scene, "joint");
        var teapots = Stream.init(m.seed, m.scene, "teapot");
        var budget = Stream.init(m.seed, m.scene, "budget");
        const palette = m.theme.palette();
        var colors: [6]Material = undefined;
        var previous: Vec = undefined;
        var used = [_]bool{false} ** count;
        m.len = 0;
        m.cursor = 1;
        m.clear = 0;
        // Keep the scene dense despite shorter runs. Stop before the last
        // isolated cells turn into a long sequence of single balls.
        var pipe: usize = 0;
        var ends: [max_pipe_count + 1]usize = undefined;
        ends[0] = 0;
        var batch: usize = 0;
        while (m.len < count * 4 / 5) : (pipe += 1) {
            var remaining = 110 + budget.pick(max_segments - 110 + 1);
            var skip = walk.pick(count - m.len);
            var pos: Cell = undefined;
            for (used, 0..) |taken, i| {
                if (taken) continue;
                if (skip == 0) {
                    pos = cell(i);
                    break;
                }
                skip -= 1;
            }
            const available = palette.len - pipe % palette.len;
            if (available == palette.len) @memcpy(colors[0..palette.len], palette);
            var k = ink.pick(available);
            if (available == palette.len and pipe != 0 and @reduce(.And, colors[k].color == previous))
                k = (k + 1) % palette.len;
            const finish = colors[k];
            previous = finish.color;
            std.mem.copyForwards(Material, colors[k .. palette.len - 1], colors[k + 1 .. palette.len]);
            var prior: ?usize = null;
            var step_index: usize = 0;
            while (true) : (step_index += 1) {
                used[index(pos).?] = true;
                var options: [9]usize = undefined;
                var n: usize = 0;
                var straight = false;
                for (directions, 0..) |d, i| {
                    const dest = index(pos + d) orelse continue;
                    if (used[dest]) continue;
                    options[n] = i;
                    n += 1;
                    if (prior == i) straight = true;
                }
                if (straight) {
                    @memset(options[n..][0..3], prior.?);
                    n += 3;
                }
                const next = if (n == 0 or remaining == 0) null else options[walk.pick(n)];
                var e: Event = .{
                    .kind = .start,
                    .corner = @floatFromInt(pos * @as(Cell, @splat(7))),
                    .material = finish,
                    .along = @as(f32, @floatFromInt(step_index)) * 7,
                };
                if (prior) |d| {
                    e.dir = @floatFromInt(directions[d]);
                    e.trimmed = m.events[m.len - 1].kind == .elbow;
                    e.kind = if (next == null) .end else if (next == prior) .tube else turn: {
                        e.next = @floatFromInt(directions[next.?]);
                        if (m.joints == .crystal) break :turn .crystal;
                        if (m.joints == .gear) break :turn .gear;
                        const r = if (m.joints != .classic) joint.pick(100) else 100;
                        break :turn if (r == 0 and m.joints == .mixed) .pot else if (r < 25) .ball else if (m.joints == .teapot and teapots.pick(100) < 14) .teapot else .elbow;
                    };
                }
                m.events[m.len] = e;
                m.len += 1;
                prior = next;
                pos += directions[next orelse break];
                remaining -= 1;
            }
            batch += 1;
            ends[batch] = m.len;
            if (batch == m.pipe_count or m.len >= count * 4 / 5) {
                m.interleave(ends[0 .. batch + 1]);
                batch = 0;
                ends[0] = m.len;
            }
        }
        m.skipToNextRound();
    }
    pub fn freezeAt(m: *Model, segments: usize) void {
        var left = segments;
        while (m.cursor < m.len and left != 0) : (m.cursor += 1) {
            if (m.events[m.cursor].kind != .start) left -= 1;
        }
    }
    fn skipToNextRound(m: *Model) void {
        while (m.cursor < m.len and !m.events[m.cursor].round_start) m.cursor += 1;
    }
    pub fn step(m: *Model) void {
        if (m.cursor < m.len) {
            m.cursor += 1;
            m.skipToNextRound();
            return;
        }
        m.clear += 1;
        if (m.clear > 83) {
            m.scene +%= 1;
            m.plan();
        }
    }
    pub fn cameraAngles(m: *const Model) [2]f64 {
        return switch (m.camera) {
            .static => .{ 0, 0 },
            .orbit => .{ m.phase, 0 },
            .drift => .{ -0.24 + 0.20 * @sin(m.phase), 0.14 + 0.09 * @cos(m.phase) },
        };
    }
    pub fn advanceCamera(m: *Model, seconds: f64, speed: f64) void {
        const period: f64 = switch (m.camera) {
            .static => return,
            .orbit => 80,
            .drift => 24,
        };
        const momentum = 1 + 0.23 * @as(f64, m.reaction.energy);
        m.phase = @mod(m.phase + seconds * speed * m.camera_speed * momentum * (2 * std.math.pi / period), 2 * std.math.pi);
    }
    pub fn advancePulse(m: *Model, seconds: f64, speed: f64) void {
        if (m.pulse <= 0) return;
        const boost = 1 + 0.45 * @as(f64, m.reaction.energy) + 0.35 * @as(f64, m.reaction.kick);
        m.pulse_phase = @mod(m.pulse_phase + seconds * speed * boost * (2 * std.math.pi * 1.25), 2 * std.math.pi);
    }
    pub fn advance(m: *Model, ticks: f64, seconds: f64, speed: f64) void {
        m.advanceCamera(seconds, speed);
        m.advancePulse(seconds, speed);
        m.progress += ticks * speed;
        while (m.progress >= 1) {
            m.progress -= 1;
            m.step();
        }
    }
};
test "run budgets produce distinct colors early and preserve the initial corner" {
    var sim = Model.init(42, .classic, .classic, default_pipe_count);
    try std.testing.expectEqual(Vec{ 49, 35, 49 }, sim.events[0].corner);
    sim.freezeAt(450);
    var starts: usize = 0;
    var run: usize = 0;
    for (sim.events[0..sim.len], 0..) |e, i| {
        if (e.kind == .start) {
            if (i != 0) try std.testing.expect(@reduce(.Or, e.material.color != sim.events[i - 1].material.color));
            if (i < sim.cursor) starts += 1;
            run = 0;
        } else {
            run += 1;
            try std.testing.expect(run <= 200);
        }
    }
    try std.testing.expect(starts >= 3);
}
test "seeded replay, lattice bounds, continuity and exclusive occupancy" {
    for ([_]u64{ 0, 2, 33, std.math.maxInt(u64) }) |seed| {
        const a = Model.init(seed, .classic, .mixed, default_pipe_count);
        const b = Model.init(seed, .classic, .mixed, default_pipe_count);
        try std.testing.expectEqual(a.len, b.len);
        var seen = [_]bool{false} ** count;
        for (a.events[0..a.len], 0..) |e, i| {
            try std.testing.expectEqualDeep(e, b.events[i]);
            const j = index(@intFromFloat(e.corner / @as(Vec, @splat(7)))) orelse return error.Bounds;
            try std.testing.expect(!seen[j]);
            seen[j] = true;
            if (e.kind != .start) try std.testing.expectEqual(a.events[i - 1].corner + e.dir * @as(Vec, @splat(7)), e.corner);
        }
    }
}
test "jade and mixed preserve route; classic turns are elbows" {
    const a = Model.init(2, .classic, .classic, default_pipe_count);
    const b = Model.init(2, .jade, .mixed, default_pipe_count);
    var pot = false;
    var ball = false;
    for (a.events[0..a.len], b.events[0..b.len]) |x, y| {
        try std.testing.expectEqual(x.corner, y.corner);
        try std.testing.expect(@reduce(.Or, x.material.color != y.material.color));
        if (y.kind == .pot or y.kind == .ball) try std.testing.expect(x.kind == .elbow);
        pot = pot or y.kind == .pot;
        ball = ball or y.kind == .ball;
    }
    try std.testing.expect(pot and ball);
}
test "freeze counts segments, exhausted scene clears and restarts" {
    var a = Model.init(2, .classic, .classic, default_pipe_count);
    a.freezeAt(1000);
    var n: usize = 0;
    for (a.events[0..a.cursor]) |e| {
        if (e.kind != .start) n += 1;
    }
    try std.testing.expectEqual(1000, n);
    a.freezeAt(9999);
    for (0..84) |_| a.step();
    try std.testing.expect(a.scene == 1 and a.cursor == 1 and a.clear == 0);
}

test "all palettes keep the seeded walk and use each color before repeating" {
    try std.testing.expectEqual(16, std.enums.values(Theme).len);
    const baseline = Model.init(7, .classic, .mixed, 1);
    for (std.enums.values(Theme)) |theme| {
        const sim = Model.init(7, theme, .mixed, 1);
        const palette = theme.palette();
        var seen: u8 = 0;
        var pipe: usize = 0;
        for (baseline.events[0..baseline.len], sim.events[0..sim.len]) |a, b| {
            try std.testing.expectEqual(a.corner, b.corner);
            try std.testing.expectEqual(a.kind, b.kind);
            if (b.kind != .start) continue;
            if (pipe % palette.len == 0) seen = 0;
            const k = for (palette, 0..) |p, i| {
                if (@reduce(.And, p.color == b.material.color)) break i;
            } else return error.NotInPalette;
            const bit = @as(u8, 1) << @as(u3, @intCast(k));
            try std.testing.expect(seen & bit == 0);
            seen |= bit;
            pipe += 1;
        }
        try std.testing.expect(pipe >= palette.len);
        if (sim.fitting()) |f| {
            try std.testing.expect(f.metallic >= 0 and f.metallic <= 1 and f.roughness > 0 and f.roughness <= 1);
            for (palette) |p| try std.testing.expect(@reduce(.Or, p.color != f.color));
        } else try std.testing.expect(theme == .classic or theme == .jade);
    }
}

test "one through eight growing pipes replay deterministically without changing planned routes" {
    const base = Model.init(7, .copper, .mixed, 1);
    var planned: [count]Event = undefined;
    for (base.events[0..base.len]) |e| planned[index(@intFromFloat(e.corner / @as(Vec, @splat(7)))).?] = e;
    for (1..max_pipe_count + 1) |n| {
        var sim = Model.init(7, .copper, .mixed, @intCast(n));
        const replay = Model.init(7, .copper, .mixed, @intCast(n));
        try std.testing.expectEqual(base.len, sim.len);
        try std.testing.expectEqual(n, sim.cursor);
        var seen = [_]bool{false} ** count;
        for (sim.events[0..sim.len], replay.events[0..replay.len], 0..) |e, other, i| {
            try std.testing.expectEqualDeep(e, other);
            const p: Cell = @intFromFloat(e.corner / @as(Vec, @splat(7)));
            const k = index(p).?;
            try std.testing.expect(!seen[k]);
            if (e.kind != .start) try std.testing.expect(seen[index(p - @as(Cell, @intFromFloat(e.dir))).?]);
            seen[k] = true;
            var normalized = e;
            normalized.round_start = true;
            try std.testing.expectEqualDeep(planned[k], normalized);
            if (i < n) try std.testing.expectEqual(.start, e.kind);
        }
        while (sim.cursor < sim.len) {
            const before = sim.cursor;
            sim.step();
            try std.testing.expect(sim.cursor - before <= n);
        }
        for (0..84) |_| sim.step();
        try std.testing.expectEqual(@as(u64, 1), sim.scene);
        try std.testing.expectEqual(n, sim.cursor);
    }
}

test "fractional playback rate scales growth and smooth camera motion independently of route" {
    var slow = Model.init(42, .classic, .classic, 1);
    slow.camera = .orbit;
    var default = slow;
    var fast = slow;
    const seconds = 1.0 / 30.0;
    for (0..4) |_| {
        slow.advance(1, seconds, 0.25);
        default.advance(1, seconds, 1);
        fast.advance(1, seconds, 1.5);
    }
    try std.testing.expectEqual(@as(usize, 2), slow.cursor);
    try std.testing.expectEqual(@as(usize, 5), default.cursor);
    try std.testing.expectEqual(@as(usize, 7), fast.cursor);
    try std.testing.expectApproxEqAbs(default.phase, slow.phase * 4, 1e-12);
    try std.testing.expectApproxEqAbs(default.phase * 1.5, fast.phase, 1e-12);
    const before = slow.cursor;
    const angle = slow.phase;
    slow.advance(1, seconds, 0.25);
    try std.testing.expect(slow.cursor == before and slow.phase > angle);
}

test "static keeps its pose, orbit wraps, and drift breathes without moving the route" {
    var sim = Model.init(1, .classic, .classic, 1);
    sim.reaction.energy = 1;
    sim.advanceCamera(20, 1);
    try std.testing.expectEqual([2]f64{ 0, 0 }, sim.cameraAngles());
    sim.camera = .orbit;
    sim.reaction = .{};
    sim.advanceCamera(100, 1);
    try std.testing.expectApproxEqAbs(std.math.pi / 2.0, sim.cameraAngles()[0], 1e-12);
    try std.testing.expectEqual(0, sim.cameraAngles()[1]);
    sim.camera = .drift;
    var reactive = sim;
    reactive.reaction.energy = 1;
    const pose = sim.cameraAngles();
    sim.advanceCamera(1, 1);
    reactive.advanceCamera(1, 1);
    try std.testing.expect(pose[0] != sim.cameraAngles()[0] and pose[1] != sim.cameraAngles()[1]);
    try std.testing.expect(reactive.phase > sim.phase and reactive.cursor == sim.cursor);
    for (0..120) |_| {
        sim.advanceCamera(0.2, 1);
        const yaw, const pitch = sim.cameraAngles();
        try std.testing.expect(@abs(yaw) <= 0.44 and pitch >= 0.05 and pitch <= 0.23);
    }
}

test "seeded Utah teapots replace only a small fraction of mixed elbows" {
    var elbows: usize = 0;
    var teapots: usize = 0;
    for ([_]u64{ 2, 7, 42, 203 }) |seed| {
        const mixed = Model.init(seed, .classic, .mixed, 1);
        const styled = Model.init(seed, .classic, .teapot, 1);
        const replay = Model.init(seed, .classic, .teapot, 1);
        for (mixed.events[0..mixed.len], styled.events[0..styled.len], replay.events[0..replay.len]) |a, b, c| {
            try std.testing.expectEqualDeep(b, c);
            try std.testing.expectEqual(a.corner, b.corner);
            if (a.kind == .elbow) elbows += 1;
            if (b.kind == .teapot) {
                try std.testing.expectEqual(.elbow, a.kind);
                teapots += 1;
            } else if (a.kind != .pot) try std.testing.expectEqual(a.kind, b.kind);
        }
    }
    try std.testing.expect(teapots * 100 >= elbows * 12 and teapots * 100 <= elbows * 16);
}

test "restyling keeps grown cells through consecutive updates and reset keeps audio" {
    var sim = Model.init(7, .classic, .mixed, 3);
    for (0..37) |_| sim.step();
    sim.reaction = .{ .energy = 0.42, .kick = 0.79 };
    const before = sim;
    var grown = std.StaticBitSet(count).initEmpty();
    for (before.events[0..before.cursor]) |e| grown.set(Model.eventIndex(e));
    sim.restyle(.sunset, .teapot, 4);
    sim.restyle(.jade, .classic, 4);
    try std.testing.expect(sim.cursor == before.cursor and sim.scene == before.scene and sim.geometry_revision > before.geometry_revision);
    for (sim.events[0..sim.cursor]) |e| try std.testing.expect(grown.isSet(Model.eventIndex(e)));
    while (sim.cursor < sim.len) {
        const start = sim.cursor;
        sim.step();
        try std.testing.expect(sim.cursor - start <= 4);
        for (sim.events[start..sim.cursor]) |e| {
            if (e.kind != .start) try std.testing.expect(grown.isSet(index(@intFromFloat((e.corner - scaleDir(e.dir)) / @as(Vec, @splat(7)))).?));
            grown.set(Model.eventIndex(e));
        }
    }
    sim.reset(42);
    try std.testing.expect(sim.seed == 42 and sim.cursor == 4 and sim.clear == 0 and sim.theme == .jade);
    try std.testing.expectEqual(before.reaction, sim.reaction);
}

fn scaleDir(d: Vec) Vec {
    return d * @as(Vec, @splat(7));
}

test "crystal joints preserve seeded route and place crystals at every pipe corner" {
    for ([_]u64{ 2, 7, 42, 203 }) |seed| {
        const classic_sim = Model.init(seed, .aurora, .classic, 2);
        const crystal_sim = Model.init(seed, .aurora, .crystal, 2);
        try std.testing.expectEqual(classic_sim.len, crystal_sim.len);
        var crystals: usize = 0;
        for (classic_sim.events[0..classic_sim.len], crystal_sim.events[0..crystal_sim.len]) |a, b| {
            try std.testing.expectEqual(a.corner, b.corner);
            try std.testing.expectEqual(a.material, b.material);
            try std.testing.expect(!b.trimmed);
            if (a.kind == .elbow) {
                try std.testing.expectEqual(.crystal, b.kind);
                crystals += 1;
            } else {
                try std.testing.expectEqual(a.kind, b.kind);
            }
        }
        try std.testing.expect(crystals > 100);
    }
}

test "camera speed scales orbit and drift independently of pipe growth" {
    for ([_]Camera{ .orbit, .drift }) |cam| {
        var slow = Model.init(19, .tokyo, .crystal, 2);
        slow.camera = cam;
        slow.camera_speed = 0.25;
        var base = slow;
        base.camera_speed = 1.0;
        var fast = slow;
        fast.camera_speed = 4.0;
        const dt = 1.0 / 30.0;
        for (0..12) |_| {
            slow.advance(1, dt, 1.5);
            base.advance(1, dt, 1.5);
            fast.advance(1, dt, 1.5);
        }
        try std.testing.expectEqual(base.cursor, slow.cursor);
        try std.testing.expectEqual(base.cursor, fast.cursor);
        try std.testing.expectApproxEqAbs(base.phase, slow.phase * 4.0, 1e-12);
        try std.testing.expectApproxEqAbs(base.phase * 4.0, fast.phase, 1e-12);
    }
}

test "parsePipeRadius and parseCameraSpeed enforce strict bounds and reject NaN and Inf" {
    try std.testing.expectEqual(@as(f32, 0.5), try parsePipeRadius("0.5"));
    try std.testing.expectEqual(@as(f32, 1.0), try parsePipeRadius("1.0"));
    try std.testing.expectEqual(@as(f32, 2.0), try parsePipeRadius("2.0"));
    for ([_][]const u8{ "", "0.499999", "2.000001", "0", "-1", "nan", "NaN", "inf", "-inf", "+inf", "1e999", "1_0", "0x1p0", "abc" }) |bad| {
        try std.testing.expectError(error.InvalidPipeRadius, parsePipeRadius(bad));
    }
    try std.testing.expectEqual(@as(f64, 0.25), try parseCameraSpeed("0.25"));
    try std.testing.expectEqual(@as(f64, 1.0), try parseCameraSpeed("1.0"));
    try std.testing.expectEqual(@as(f64, 4.0), try parseCameraSpeed("4.0"));
    for ([_][]const u8{ "", "0.249999", "4.000001", "0", "-0.5", "nan", "NaN", "inf", "-inf", "+inf", "1e999", "1_0", "0x1p0", "abc" }) |bad| {
        try std.testing.expectError(error.InvalidCameraSpeed, parseCameraSpeed(bad));
    }
    try std.testing.expectEqual(@as(f32, 0.0), try parsePulse("0"));
    try std.testing.expectEqual(@as(f32, 0.0), try parsePulse("0.0"));
    try std.testing.expect(!std.math.signbit(try parsePulse("-0.0")));
    try std.testing.expectEqual(@as(f32, 1.2), try parsePulse("1.2"));
    try std.testing.expectEqual(@as(f32, 2.0), try parsePulse("2.0"));
    for ([_][]const u8{ "", "-0.000001", "2.000001", "-1", "nan", "NaN", "inf", "-inf", "+inf", "1e999", "1_0", "0x1p0", "abc" }) |bad| {
        try std.testing.expectError(error.InvalidPulse, parsePulse(bad));
    }
}

test "gear joints preserve seeded route and place gears at every pipe corner" {
    for ([_]u64{ 2, 7, 42, 203 }) |seed| {
        const classic_sim = Model.init(seed, .catppuccin, .classic, 2);
        const gear_sim = Model.init(seed, .catppuccin, .gear, 2);
        try std.testing.expectEqual(classic_sim.len, gear_sim.len);
        var gears: usize = 0;
        for (classic_sim.events[0..classic_sim.len], gear_sim.events[0..gear_sim.len]) |a, b| {
            try std.testing.expectEqual(a.corner, b.corner);
            try std.testing.expectEqual(a.material, b.material);
            try std.testing.expectEqual(a.along, b.along);
            try std.testing.expect(!b.trimmed);
            if (a.kind == .elbow) {
                try std.testing.expectEqual(.gear, b.kind);
                gears += 1;
            } else {
                try std.testing.expectEqual(a.kind, b.kind);
            }
        }
        try std.testing.expect(gears > 100);
    }
}

test "pipe arc-length along advances by cell step and pulse phase responds to beat boost" {
    const seq = Model.init(11, .gruvbox, .gear, 1);
    var expected_along: f32 = 0;
    for (seq.events[0..seq.len]) |e| {
        if (e.kind == .start) expected_along = 0 else expected_along += 7;
        try std.testing.expectEqual(expected_along, e.along);
    }
    var off = Model.init(11, .dracula, .gear, 2);
    off.advance(1, 0.05, 1.0);
    try std.testing.expectEqual(@as(f64, 0), off.pulse_phase);

    var calm = Model.init(11, .dracula, .gear, 2);
    calm.pulse = 1.2;
    var boosted = calm;
    boosted.reaction = .{ .energy = 0.8, .kick = 1.0 };
    calm.advance(1, 0.05, 1.0);
    boosted.advance(1, 0.05, 1.0);
    try std.testing.expect(calm.pulse_phase > 0);
    try std.testing.expect(boosted.pulse_phase > calm.pulse_phase);
    boosted.reset(19);
    try std.testing.expectEqual(@as(f32, 1.2), boosted.pulse);
    try std.testing.expectEqual(@as(f64, 0), boosted.pulse_phase);

    for (std.enums.values(Joints)) |style| {
        for ([_]f32{ 0.5, 1.0, 1.4, 1.5, 2.0 }) |r| {
            var sim = Model.init(0, .classic, style, 1);
            sim.setPipeRadius(r);
            if (style != .gear or gear_tip_scale * r <= 3.0) {
                try std.testing.expectEqual(bounds, sim.projectionBounds());
            } else {
                const b = sim.projectionBounds();
                try std.testing.expect(b[0] > bounds[0] and b[1] > bounds[1] and b[2] > bounds[2]);
            }
        }
    }
}
