// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");
const posix = std.posix;
const helper = @import("helper.zig");
const pipewire_app = @import("pipewire_app.zig");
const Reaction = @import("model.zig").Reaction;
pub const Source = enum { desktop, mic };
pub const Capture = union(enum) { default: Source, app: []const u8 };

fn smooth(value: *f32, target: f32, seconds: f32, attack: f32, release: f32) void {
    const time = if (target > value.*) attack else release;
    value.* += (target - value.*) * (1 - @exp(-seconds / time));
    if (value.* < 0.0005) value.* = 0;
}

// Keep only the levels needed for animation. A fixed 10 ms window gives
// identical envelopes regardless of how a stereo frame is split across reads.
const Analyzer = struct {
    const window = 480; // 48 kHz
    carry: [4]u8 = undefined,
    len: usize = 0,
    frames: usize = 0,
    square: f32 = 0,
    bass_square: f32 = 0,
    low: [2]f32 = @splat(0),
    average: f32 = 0,
    reaction: Reaction = .{},

    fn feed(a: *Analyzer, bytes: []const u8) void {
        for (bytes) |byte| {
            a.carry[a.len] = byte;
            a.len += 1;
            if (a.len != 4) continue;
            a.len = 0;
            for (&a.low, 0..) |*low, ch| {
                const sample = @as(f32, @floatFromInt(std.mem.readInt(i16, a.carry[ch * 2 ..][0..2], .little))) / 32768;
                low.* += 0.013 * (sample - low.*); // One-pole low-pass, about 100 Hz.
                a.square += sample * sample;
                a.bass_square += low.* * low.*;
            }
            a.frames += 1;
            if (a.frames == window) {
                a.update(@sqrt(a.square / (2 * window)), @sqrt(a.bass_square / (2 * window)), 0.01);
                a.frames = 0;
                a.square = 0;
                a.bass_square = 0;
            }
        }
    }

    fn update(a: *Analyzer, rms: f32, bass: f32, seconds: f32) void {
        const onset = @max(0, bass - 1.5 * a.average - 0.014);
        smooth(&a.average, bass, seconds, 0.20, 0.38);
        smooth(&a.reaction.energy, @min(1, 3.2 * rms), seconds, 0.035, 0.16);
        smooth(&a.reaction.kick, @min(1, 6 * onset), seconds, 0.018, 0.11);
    }
};

/// Analytic 124 BPM test signal, independent of audio devices and render pacing.
/// Start 22 ms into the first hit so an offline still samples near the peak.
pub fn testBeat(seconds: f64) Reaction {
    const t: f32 = @floatCast(@mod(seconds + 0.022, 60.0 / 124.0));
    const kick = @min(1, 1.48 * (1 - @exp(-t / 0.009)) * @exp(-t / 0.082));
    return .{ .energy = 0.16 + 0.52 * kick, .kick = kick };
}

/// Sample-clock envelope for export. Reuse the live meter's time constants
/// and gains, but update at each sample so render FPS never shifts its clock
/// or drops a hit between two video frames.
pub const Offline = struct {
    const Wav = @import("wav.zig").Wav;
    const Coeff = [2]f32;
    start: u64 = 0,
    low: [2]f32 = @splat(0),
    avg: f32 = 0,
    level: Reaction = .{},
    lowpass: f32,
    average: Coeff,
    energy: Coeff,
    kick: Coeff,

    fn coeff(seconds: f64, attack: f64, release: f64) Coeff {
        return .{ @floatCast(1 - @exp(-seconds / attack)), @floatCast(1 - @exp(-seconds / release)) };
    }
    fn follow(value: *f32, target: f32, c: Coeff) void {
        value.* += (target - value.*) * c[@intFromBool(target < value.*)];
        // Do not quantize attack steps at high sample rates.
        if (target == 0 and value.* < 0.0005) value.* = 0;
    }
    pub fn init(rate: u32) Offline {
        const seconds = 1 / @as(f64, @floatFromInt(rate));
        return .{
            .lowpass = @floatCast(1 - @exp(-seconds * 2 * std.math.pi * 100)),
            .average = coeff(seconds, 0.20, 0.38),
            .energy = coeff(seconds, 0.035, 0.16),
            .kick = coeff(seconds, 0.018, 0.11),
        };
    }
    fn sample(a: *Offline, pcm: [2]f32) Reaction {
        for (&a.low, pcm) |*low, x| {
            low.* += a.lowpass * (x - low.*);
            if (x == 0 and @abs(low.*) < 0.00001) low.* = 0;
        }
        const bass = @max(@abs(a.low[0]), @abs(a.low[1]));
        const onset = @max(0, bass - 1.5 * a.avg - 0.014);
        follow(&a.avg, bass, a.average);
        follow(&a.level.energy, @min(1, 3.2 * @max(@abs(pcm[0]), @abs(pcm[1]))), a.energy);
        follow(&a.level.kick, @min(1, 6 * onset), a.kick);
        return a.level;
    }
    pub fn frame(a: *Offline, wav: Wav, frame_index: u64, fps: u32) !Reaction {
        // A sample belongs to the interval containing its timestamp. Ceiling
        // division assigns each exactly once even at non-divisible rates.
        const end = ((frame_index + 1) * wav.sampleRate() + fps - 1) / fps;
        var peak = a.level;
        var pcm: [1024][2]f32 = undefined;
        while (a.start < end) {
            if (a.start >= wav.samples and a.avg == 0 and a.low[0] == 0 and a.low[1] == 0 and a.level.energy == 0 and a.level.kick == 0) break;
            const slice = pcm[0..@min(pcm.len, end - a.start)];
            try wav.read(a.start, slice);
            for (slice) |p| {
                const level = a.sample(p);
                peak.energy = @max(peak.energy, level.energy);
                peak.kick = @max(peak.kick, level.kick);
            }
            a.start += slice.len;
        }
        a.start = end;
        return peak;
    }
};

test "offline sample meter captures short opposite-channel hits and releases" {
    var meter = Offline.init(48000);
    for (0..240) |_| _ = meter.sample(.{ 1, -1 });
    const peak = meter.level;
    try std.testing.expect(peak.kick > 0.15 and peak.energy > 0.10);
    for (0..48000) |_| _ = meter.sample(.{ 0, 0 });
    try std.testing.expect(meter.level.kick < 0.001 and meter.level.energy < 0.001);
}

const AppInput = struct {
    name: []const u8,
    ready: posix.fd_t,
    done: std.Thread.ResetEvent = .{},
    thread: std.Thread = undefined,
    analyzer: Analyzer = .{},
    mutex: std.Thread.Mutex = .{},
    latest: Reaction = .{},

    fn run(input: *AppInput) void {
        if (pipewire_app.Capture.run(input.name, input, stop, target, pcm)) |blocked| {
            if (blocked) |key| std.log.warn(pipewire_app.Capture.routing_warning, .{key});
        } else |err| {
            std.log.warn("per-app capture unavailable ({s}); continuing silently", .{@errorName(err)});
        }
    }

    fn stop(user: *anyopaque) bool {
        const input: *AppInput = @ptrCast(@alignCast(user));
        return input.done.isSet();
    }

    fn target(user: *anyopaque, _: ?u64) void {
        pcm(user, &.{});
    }

    fn pcm(user: *anyopaque, bytes: []const u8) void {
        const input: *AppInput = @ptrCast(@alignCast(user));
        if (bytes.len == 0) input.analyzer = .{} else input.analyzer.feed(bytes);
        const latest = input.analyzer.reaction;
        input.mutex.lock();
        const changed = !std.meta.eql(input.latest, latest);
        input.latest = latest;
        input.mutex.unlock();
        if (changed) _ = posix.write(input.ready, std.mem.asBytes(&@as(u64, 1))) catch 0;
    }
};

pub const Input = struct {
    pub const PollFds = [2]posix.pollfd;
    const jitter = 60 * std.time.ns_per_ms;
    const decay_step = 20 * std.time.ns_per_ms;
    child: ?helper.Child = null,
    analyzer: Analyzer = .{},
    timer: ?std.time.Timer = null,
    decay_at: ?u64 = null,
    app: ?AppInput = null,

    pub fn start(input: *Input, capture: Capture, signal: posix.fd_t) !void {
        const source = switch (capture) {
            .app => |name| {
                if (!pipewire_app.validName(name)) return error.InvalidAudioAppName;
                if (pipewire_app.Capture.routingOverride()) |key| {
                    std.log.warn(pipewire_app.Capture.routing_warning, .{key});
                    return;
                }
                const flags = std.os.linux.EFD;
                const ready = try posix.eventfd(0, flags.CLOEXEC | flags.NONBLOCK);
                errdefer posix.close(ready);
                input.app = .{ .name = name, .ready = ready };
                errdefer input.app = null;
                input.app.?.thread = try std.Thread.spawn(.{}, AppInput.run, .{&input.app.?});
                return;
            },
            .default => |source| source,
        };
        const timer = try std.time.Timer.start();
        input.child = startCapture(source, signal) catch |err| {
            if (err == error.Shutdown) return err;
            std.log.warn("{s} capture unavailable ({s}); continuing without audio", .{ @tagName(source), @errorName(err) });
            return;
        };
        input.timer = timer;
    }

    pub fn deinit(input: *Input) void {
        if (input.app) |*app| {
            app.done.set();
            app.thread.join();
            posix.close(app.ready);
        }
        if (input.child) |*child| child.deinit();
        input.* = .{};
    }

    pub fn pollfds(input: *const Input) PollFds {
        if (input.app) |*app| return .{ helper.watched(app.ready, posix.POLL.IN), helper.watched(-1, 0) };
        if (input.child) |child| {
            return .{ helper.watched(child.stdout, posix.POLL.IN), helper.watched(child.pidfd, posix.POLL.IN) };
        }
        return @splat(helper.watched(-1, 0));
    }

    pub fn limitWait(input: *Input, timeout: i32) i32 {
        var limit = if (timeout < 0) std.math.maxInt(i32) else timeout;
        if (input.child) |child| {
            if (child.pidfd < 0) limit = @min(limit, 100);
        }
        if (input.decay_at) |at| {
            limit = @min(limit, input.msUntil(at));
        }
        return if (limit == std.math.maxInt(i32)) timeout else limit;
    }

    fn msUntil(input: *Input, at: u64) i32 {
        const left = at -| input.timer.?.read();
        return @intCast((left + std.time.ns_per_ms - 1) / std.time.ns_per_ms);
    }

    pub fn reaction(input: *Input) Reaction {
        if (input.app) |*app| {
            app.mutex.lock();
            defer app.mutex.unlock();
            return app.latest;
        }
        return input.analyzer.reaction;
    }

    pub fn service(input: *Input, fds: *const PollFds) void {
        if (input.app) |*app| {
            if (fds[0].revents != 0) {
                var counter: [8]u8 = undefined;
                _ = posix.read(app.ready, &counter) catch 0;
            }
            return;
        }
        input.serviceRecorder(fds[0].revents, fds[1].revents);
    }

    fn serviceRecorder(input: *Input, stdout_events: i16, pid_events: i16) void {
        const child = if (input.child) |*c| c else return;
        const closed = stdout_events & (posix.POLL.HUP | posix.POLL.ERR | posix.POLL.NVAL) != 0;
        if (pid_events != 0 or closed or child.pidfd < 0) child.reap();
        if (child.status != null or closed) {
            input.ended();
            return;
        }
        if (stdout_events & posix.POLL.IN != 0 and input.drain()) {
            // Allow normal PipeWire packet jitter before decaying a stalled stream.
            input.decay_at = if (input.activeEnvelope()) input.timer.?.read() + jitter else null;
        } else if (input.timer) |*timer| {
            input.decayIdle(timer.read());
        }
    }

    fn activeEnvelope(input: *const Input) bool {
        return input.analyzer.average != 0 or input.analyzer.reaction.energy != 0 or input.analyzer.reaction.kick != 0;
    }

    fn decayIdle(input: *Input, now: u64) void {
        const at = input.decay_at orelse return;
        if (now < at) return;
        const seconds = @as(f32, @floatFromInt(now - at + decay_step)) / std.time.ns_per_s;
        input.analyzer.update(0, 0, seconds);
        input.decay_at = if (input.activeEnvelope()) now + decay_step else null;
    }

    fn ended(input: *Input) void {
        const status = input.child.?.status;
        if (status != null and posix.W.IFEXITED(status.?) and posix.W.EXITSTATUS(status.?) == 127) {
            std.log.warn("pw-record not found; continuing without audio", .{});
        } else std.log.warn("PipeWire capture stopped; continuing without audio", .{});
        input.deinit();
    }

    fn drain(input: *Input) bool {
        const child = &input.child.?;
        var bytes: [4096]u8 = undefined;
        var got_pcm = false;
        // Bound each poll wake so Wayland events and shutdown can't starve.
        for (0..16) |_| {
            const n = posix.read(child.stdout, &bytes) catch |err| switch (err) {
                error.WouldBlock => break,
                else => 0,
            };
            if (n == 0) {
                child.reap();
                input.ended();
                return false;
            }
            got_pcm = true;
            input.analyzer.feed(bytes[0..n]);
        }
        return got_pcm;
    }
};

fn inspectSerial(output: []const u8, source: Source) ![]const u8 {
    var lines = std.mem.tokenizeAny(u8, output, "\n\r");
    var serial: ?[]const u8 = null;
    var valid_class = false;
    while (lines.next()) |line| {
        const s = std.mem.trim(u8, line, " \t*");
        const eq = std.mem.eql;
        if (source == .desktop and eq(u8, s, "media.class = \"Audio/Sink\"")) valid_class = true;
        if (source == .mic and (eq(u8, s, "media.class = \"Audio/Source\"") or
            eq(u8, s, "media.class = \"Audio/Source/Virtual\""))) valid_class = true;
        const prefix = "object.serial = \"";
        if (std.mem.startsWith(u8, s, prefix) and std.mem.endsWith(u8, s, "\"") and s.len > prefix.len + 1) {
            serial = s[prefix.len .. s.len - 1];
        }
    }
    if (!valid_class) return error.WrongAudioNodeClass;
    const selected = serial orelse return error.NoTargetSerial;
    for (selected) |ch| if (!std.ascii.isDigit(ch)) return error.InvalidTargetSerial;
    const number = std.fmt.parseInt(u64, selected, 10) catch return error.InvalidTargetSerial;
    if (number == 0) return error.InvalidTargetSerial;
    return selected;
}

fn startCapture(source: Source, signal: posix.fd_t) !helper.Child {
    const object: [:0]const u8 = if (source == .desktop) "@DEFAULT_AUDIO_SINK@" else "@DEFAULT_AUDIO_SOURCE@";
    var output: [64 * 1024 + 1]u8 = undefined;
    const serial = try inspectSerial(try helper.inspect(object, signal, &output), source);
    var stop = [_]posix.pollfd{helper.watched(signal, posix.POLL.IN)};
    if (try posix.poll(&stop, 0) != 0) return error.Shutdown;
    const target = try std.heap.c_allocator.dupeZ(u8, serial);
    defer std.heap.c_allocator.free(target);
    // The pinned sink must not be replaced with a default source if it disappears.
    const pin = "node.dont-fallback = true node.dont-move = true node.dont-reconnect = true";
    const properties = if (source == .desktop) "{ stream.capture.sink = true " ++ pin ++ " }" else "{ " ++ pin ++ " }";
    return record(target, properties);
}

fn record(target: [:0]const u8, properties: [:0]const u8) !helper.Child {
    return helper.Child.spawn(&.{ "pw-record", "--target", target, "-P", properties, "--raw", "--rate", "48000", "--channels", "2", "--format", "s16", "-" }, false);
}

test "odd read chunks preserve complete stereo frames and identical envelopes" {
    var data: [4 * Analyzer.window * 2]u8 = undefined;
    for (0..2 * Analyzer.window) |i| {
        std.mem.writeInt(i16, data[4 * i ..][0..2], -32768, .little);
        std.mem.writeInt(i16, data[4 * i + 2 ..][0..2], 16384, .little);
    }
    var whole: Analyzer = .{};
    whole.feed(&data);
    var split: Analyzer = .{};
    split.feed(data[0..3]);
    try std.testing.expectEqual(0, split.frames);
    try std.testing.expectEqual(3, split.len);
    var i: usize = 3;
    while (i < data.len) : (i += 7) split.feed(data[i..@min(i + 7, data.len)]);
    try std.testing.expectEqual(0, split.len);
    try std.testing.expectEqual(0, split.frames);
    try std.testing.expectEqualDeep(whole.reaction, split.reaction);
    try std.testing.expect(split.reaction.energy > 0.3 and split.reaction.kick > 0.3);
}

test "energy and kick attack, distinguish sustained bass, then release to exact silence" {
    var a: Analyzer = .{};
    a.update(0.4, 0.3, 0.01);
    const onset = a.reaction;
    try std.testing.expect(onset.kick > 0.3 and onset.energy > 0.1);
    for (0..100) |_| a.update(0.4, 0.3, 0.01);
    try std.testing.expect(a.reaction.energy > 0.9 and a.reaction.kick < 0.01);
    a.update(0, 0, 2);
    try std.testing.expectEqual(Reaction{}, a.reaction);
    var silent: Input = .{};
    try std.testing.expectEqual(Reaction{}, silent.reaction());
}

test "a stalled PCM stream preserves jitter tolerance then decays independently of rendering" {
    var input: Input = .{};
    input.analyzer.update(0.4, 0.3, 0.01);
    const onset = input.reaction();
    input.decay_at = Input.jitter;
    input.decayIdle(Input.jitter - 1);
    try std.testing.expectEqual(onset, input.reaction());
    input.decayIdle(Input.jitter);
    try std.testing.expect(input.reaction().energy < onset.energy and input.reaction().kick < onset.kick);
    input.decayIdle(3 * std.time.ns_per_s);
    try std.testing.expectEqual(Reaction{}, input.reaction());
    try std.testing.expectEqual(null, input.decay_at);
}

test "test beat peaks repeatedly at 124 BPM and decays between hits" {
    const peak = testBeat(0);
    const trough = testBeat(0.33);
    try std.testing.expect(peak.kick > 0.9 and peak.kick <= 1);
    try std.testing.expect(trough.kick < 0.05 and trough.energy < peak.energy);
    const repeat = testBeat(60.0 / 124.0);
    try std.testing.expectApproxEqAbs(peak.kick, repeat.kick, 0.00001);
    try std.testing.expectApproxEqAbs(peak.energy, repeat.energy, 0.00001);
}

test "desktop accepts only sink serials, and mic only source serials" {
    const sink = "  * media.class = \"Audio/Sink\"\n  * object.serial = \"782\"\n";
    const mic = "  * media.class = \"Audio/Source/Virtual\"\n  * object.serial = \"23\"\n";
    try std.testing.expectEqualStrings("782", try inspectSerial(sink, .desktop));
    try std.testing.expectEqualStrings("23", try inspectSerial(mic, .mic));
    try std.testing.expectError(error.WrongAudioNodeClass, inspectSerial(mic, .desktop));
    try std.testing.expectError(error.WrongAudioNodeClass, inspectSerial(sink, .mic));
    try std.testing.expectError(error.NoTargetSerial, inspectSerial("media.class = \"Audio/Sink\"", .desktop));
    try std.testing.expectError(error.InvalidTargetSerial, inspectSerial("media.class = \"Audio/Sink\"\nobject.serial = \"0\"", .desktop));
}
