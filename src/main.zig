// Wayland setup adapted from PaperToy, Copyright (c) 2025 sin-ack <sin-ack@protonmail.com>
// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");
const posix = std.posix;
// Zig 0.15.2 exposes the shared Linux RDHUP flag for epoll, but not poll.
const poll_rdhup: i16 = if (@hasDecl(posix.POLL, "RDHUP")) posix.POLL.RDHUP else std.os.linux.EPOLL.RDHUP;
const wayland = @import("wayland").client;
const wl = wayland.wl;
const zwlr = wayland.zwlr;
const wp = wayland.wp;
const gl = @import("renderer.zig");
const model = @import("model.zig");
const audio = @import("audio.zig");
const beat_clock = @import("beat_clock.zig");
const Wav = @import("wav.zig").Wav;
const control = @import("control.zig");
const Mesh = @import("mesh.zig").Mesh;
const alloc = std.heap.c_allocator;
const eq = std.mem.eql;
const usage =
    \\paperpipes [--screensaver] [--output NAME] [--frame-rate FPS] [--status-fd FD [--live-control]]
    \\paperpipes --list-themes
    \\paperpipes --export-still-png WIDTH HEIGHT > still.png
    \\paperpipes --preview-live [--width PX] [--height PX] [--fps 1..60] [--frames N]
    \\paperpipes --render-frames WxH [--fps 1..240] [--audio-wav PATH] [--duration SECONDS] [--raw-rgba]
    \\  [--seed U64] [--joints classic|mixed|teapot|crystal|gear]
    \\  [--theme classic|jade|everforest|cyber|copper|mono|nord|sunset|tokyo|amber|vapor|aurora|catppuccin|gruvbox|dracula|rosepine]
    \\  [--camera static|orbit|drift] [--finish glossy|matte|metallic] [--wireframe] [--glow] [--pulse 0.0..2.0]
    \\  [--speed 0.25..4.0] [--camera-speed 0.25..4.0] [--pipe-radius 0.5..2.0] [--pipe-count 1..8] [--no-msaa]
    \\  [--freeze-at N] (wallpaper or still only)
    \\  [--audio [--audio-source desktop|mic] [--audio-app <name>] | --test-beat] (Wayland capture only)
    \\    --audio-app captures only the named playback app, waits silently, and excludes mic
    \\  [--beat-clock [PORT]] (loopback UDP PAPERBEAT/1, default 41920; merges with --audio)
    \\
;
const theme_list = blk: {
    var out: []const u8 = "";
    for (std.enums.values(model.Theme)) |t| out = out ++ @tagName(t) ++ "\n";
    break :blk out;
};
fn writeAll(fd: posix.fd_t, bytes: []const u8) !void {
    var rest = bytes;
    while (rest.len != 0) {
        const n = try posix.write(fd, rest);
        if (n == 0) return error.WriteZero;
        rest = rest[n..];
    }
}
const default_fps = 30;
const PreviewOptions = struct {
    size: gl.Size = .{ .w = 384, .h = 216 },
    fps: u32 = 24,
    frames: ?u32 = null,
};
const RenderOptions = struct {
    size: gl.Size,
    fps: u32,
    wav: ?[]const u8,
    duration: ?f64,
    raw: bool,

    fn units(duration: f64, rate: u32) f64 {
        const product = duration * @as(f64, @floatFromInt(rate));
        // Do not emit an extra frame or sample because a decimal value
        // such as 0.14 * 50 rounded a single representable step above 7.
        if (!std.math.isFinite(product) or duration <= 0) return product;
        return @max(1, @ceil(std.math.nextAfter(f64, product, 0)));
    }

    fn frameCount(duration: f64, fps: u32) !u32 {
        const frames = units(duration, fps);
        if (!std.math.isFinite(frames) or frames < 1 or frames > std.math.maxInt(u32)) return error.InvalidDuration;
        return @intFromFloat(frames);
    }
};
const AudioMode = union(enum) { silent, capture: audio.Capture, test_beat };
fn positive(comptime T: type, value: []const u8, max: T, comptime err: anyerror) !T {
    const n = std.fmt.parseInt(T, value, 10) catch return err;
    if (n <= 0 or n > max) return err;
    return n;
}
const Options = struct {
    list_themes: bool = false,
    overlay: bool = false,
    output: ?[]const u8 = null,
    status_fd: ?i32 = null,
    live_control: bool = false,
    fps: u32 = default_fps,
    seed: ?u64 = null,
    freeze: ?usize = null,
    theme: model.Theme = .classic,
    joints: model.Joints = .classic,
    camera: model.Camera = .static,
    finish: model.Finish = .glossy,
    wireframe: bool = false,
    glow: bool = false,
    pulse: f32 = model.default_pulse,
    audio_mode: AudioMode = .silent,
    beat_clock: ?u16 = null,
    size: ?gl.Size = null,
    preview: ?PreviewOptions = null,
    render: ?RenderOptions = null,
    speed: f64 = 1.0,
    camera_speed: f64 = model.default_camera_speed,
    pipe_radius: f32 = model.default_pipe_radius,
    pipe_count: u4 = model.default_pipe_count,
    msaa: bool = true,

    fn parse(args: []const []const u8) !Options {
        for (args) |arg| {
            if (eq(u8, arg, "--list-themes")) {
                if (args.len != 1) return error.ConflictingListThemesOptions;
                return .{ .list_themes = true };
            }
        }
        var o: Options = .{};
        var preview: PreviewOptions = .{};
        var preview_live = false;
        var preview_fields = false;
        var render_size: ?gl.Size = null;
        var stream_fps: ?u32 = null;
        var fps_requires_render = false;
        var wav: ?[]const u8 = null;
        var duration: ?f64 = null;
        var raw = false;
        var frame_rate_set = false;
        var capture = false;
        var test_beat = false;
        var audio_source: ?audio.Source = null;
        var audio_app: ?[]const u8 = null;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const key = args[i];
            if (eq(u8, key, "--screensaver")) {
                o.overlay = true;
                continue;
            }
            if (eq(u8, key, "--no-msaa")) {
                o.msaa = false;
                continue;
            }
            if (eq(u8, key, "--wireframe")) {
                o.wireframe = true;
                continue;
            }
            if (eq(u8, key, "--glow")) {
                o.glow = true;
                continue;
            }
            if (eq(u8, key, "--beat-clock")) {
                if (i + 1 < args.len and !std.mem.startsWith(u8, args[i + 1], "--")) {
                    i += 1;
                    o.beat_clock = try beat_clock.parsePort(args[i]);
                } else {
                    o.beat_clock = beat_clock.default_port;
                }
                continue;
            }
            if (std.mem.startsWith(u8, key, "--beat-clock=")) {
                o.beat_clock = try beat_clock.parsePort(key["--beat-clock=".len..]);
                continue;
            }
            if (eq(u8, key, "--preview-live")) {
                preview_live = true;
                continue;
            }
            if (eq(u8, key, "--live-control")) {
                o.live_control = true;
                continue;
            }
            if (eq(u8, key, "--raw-rgba")) {
                raw = true;
                continue;
            }
            if (eq(u8, key, "--audio")) {
                capture = true;
                continue;
            }
            if (eq(u8, key, "--test-beat")) {
                test_beat = true;
                continue;
            }
            if (eq(u8, key, "--help")) return error.Help;
            i += 1;
            if (i == args.len) return error.MissingValue;
            const value = args[i];
            if (eq(u8, key, "--output")) {
                if (value.len == 0 or std.mem.startsWith(u8, value, "--")) return error.InvalidOutput;
                o.output = value;
            } else if (eq(u8, key, "--status-fd")) {
                for (value) |ch| if (!std.ascii.isDigit(ch)) return error.InvalidStatusFd;
                const fd = std.fmt.parseInt(u31, value, 10) catch return error.InvalidStatusFd;
                if (fd < 3 or o.status_fd != null) return error.InvalidStatusFd;
                o.status_fd = fd;
            } else if (eq(u8, key, "--seed")) {
                o.seed = try std.fmt.parseInt(u64, value, 10);
            } else if (eq(u8, key, "--frame-rate")) {
                frame_rate_set = true;
                o.fps = try std.fmt.parseInt(u32, value, 10);
                if (o.fps == 0 or o.fps > 1000) return error.InvalidFps;
            } else if (eq(u8, key, "--freeze-at")) {
                o.freeze = try std.fmt.parseInt(usize, value, 10);
            } else if (eq(u8, key, "--theme")) {
                o.theme = std.meta.stringToEnum(model.Theme, value) orelse return error.InvalidTheme;
            } else if (eq(u8, key, "--joints")) {
                o.joints = std.meta.stringToEnum(model.Joints, value) orelse return error.InvalidJoints;
            } else if (eq(u8, key, "--camera")) {
                o.camera = std.meta.stringToEnum(model.Camera, value) orelse return error.InvalidCamera;
            } else if (eq(u8, key, "--finish")) {
                o.finish = std.meta.stringToEnum(model.Finish, value) orelse return error.InvalidFinish;
            } else if (eq(u8, key, "--audio-source")) {
                audio_source = std.meta.stringToEnum(audio.Source, value) orelse return error.InvalidAudioSource;
            } else if (eq(u8, key, "--audio-app")) {
                if (!@import("pipewire_app.zig").validName(value)) return error.InvalidAudioAppName;
                audio_app = value;
            } else if (eq(u8, key, "--speed")) {
                o.speed = try model.parseSpeed(value);
            } else if (eq(u8, key, "--camera-speed")) {
                o.camera_speed = try model.parseCameraSpeed(value);
            } else if (eq(u8, key, "--pipe-radius")) {
                o.pipe_radius = try model.parsePipeRadius(value);
            } else if (eq(u8, key, "--pulse")) {
                o.pulse = try model.parsePulse(value);
            } else if (eq(u8, key, "--pipe-count")) {
                o.pipe_count = try positive(u4, value, model.max_pipe_count, error.InvalidPipeCount);
            } else if (eq(u8, key, "--width")) {
                preview.size.w = try positive(i32, value, gl.max_capture_axis, error.InvalidSize);
                preview_fields = true;
            } else if (eq(u8, key, "--height")) {
                preview.size.h = try positive(i32, value, gl.max_capture_axis, error.InvalidSize);
                preview_fields = true;
            } else if (eq(u8, key, "--fps")) {
                stream_fps = try positive(u32, value, 240, error.InvalidFps);
                fps_requires_render = fps_requires_render or stream_fps.? > 60;
            } else if (eq(u8, key, "--render-frames")) {
                const split = std.mem.indexOfScalar(u8, value, 'x') orelse return error.InvalidSize;
                render_size = .{
                    .w = try positive(i32, value[0..split], gl.max_capture_axis, error.InvalidSize),
                    .h = try positive(i32, value[split + 1 ..], gl.max_capture_axis, error.InvalidSize),
                };
            } else if (eq(u8, key, "--audio-wav")) {
                if (value.len == 0 or std.mem.startsWith(u8, value, "--")) return error.InvalidWavPath;
                wav = value;
            } else if (eq(u8, key, "--duration")) {
                duration = std.fmt.parseFloat(f64, value) catch return error.InvalidDuration;
                if (!std.math.isFinite(duration.?) or duration.? <= 0) return error.InvalidDuration;
            } else if (eq(u8, key, "--frames")) {
                preview.frames = try positive(u32, value, std.math.maxInt(u32), error.InvalidFrames);
                preview_fields = true;
            } else if (eq(u8, key, "--export-still-png")) {
                i += 1;
                if (i == args.len) return error.MissingValue;
                const w = try positive(i32, value, gl.max_capture_axis, error.InvalidSize);
                const h = try positive(i32, args[i], gl.max_capture_axis, error.InvalidSize);
                o.size = .{ .w = w, .h = h };
            } else return error.UnknownOption;
        }
        if (audio_app != null) {
            if (!capture) return error.AudioAppRequiresAudio;
            if (audio_source == .mic or test_beat or o.size != null or render_size != null or preview_live) return error.ConflictingAudioAppOptions;
        }
        if (o.live_control and (o.status_fd == null or o.size != null or preview_live or render_size != null)) return error.ConflictingLiveControlOptions;
        if (render_size) |size| {
            if (capture or o.status_fd != null or o.output != null or o.overlay or o.size != null or preview_live or o.freeze != null or frame_rate_set or preview_fields or (wav != null and test_beat) or o.beat_clock != null) return error.ConflictingRenderOptions;
            const fps = stream_fps orelse default_fps;
            if (duration) |d| _ = try RenderOptions.frameCount(d, fps);
            o.render = .{ .size = size, .fps = fps, .wav = wav, .duration = duration, .raw = raw };
        } else {
            if (fps_requires_render) return error.InvalidFps;
            if (wav != null or duration != null or raw) return error.RenderOptionsRequireRenderFrames;
        }
        if (preview_live) {
            if (stream_fps) |fps| preview.fps = fps;
            if (frame_rate_set or o.status_fd != null or o.output != null or o.overlay or o.size != null or o.freeze != null) return error.ConflictingPreviewOptions;
            o.preview = preview;
        } else if (preview_fields or (stream_fps != null and o.render == null)) return error.PreviewOptionsRequirePreviewLive;
        if (o.status_fd != null and o.size != null) return error.InvalidStatusFd;
        if (o.beat_clock != null and o.size != null) return error.ConflictingBeatClockOptions;
        if ((capture or o.beat_clock != null) and test_beat) return error.ConflictingAudioOptions;
        if (audio_source != null and !capture) return error.AudioSourceRequiresAudio;
        if (capture and (o.preview != null or o.size != null)) return error.CaptureRequiresWayland;
        if (capture) {
            o.audio_mode = .{ .capture = if (audio_app) |name| .{ .app = name } else .{ .default = audio_source orelse .desktop } };
        } else if (test_beat) o.audio_mode = .test_beat;
        return o;
    }
};

const Status = struct {
    const audio_offset = 2;
    const audio_count = @typeInfo(audio.Input.PollFds).array.len;
    const control_in = audio_offset + audio_count;
    const control_out = control_in + 1;
    const Event = enum { waiting, ready };
    fd: ?i32,
    signal: i32,
    input: ?*audio.Input = null,
    clock: ?*beat_clock.Receiver = null,
    controls: ?*control.Session = null,
    last: ?Event = null,

    fn update(s: *Status, selected: bool, all_committed: bool) !void {
        const fd = s.fd orelse return;
        if (selected and !all_committed) return;
        const next: Event = if (selected) .ready else .waiting;
        if (s.last == next) return;
        var line: []const u8 = if (selected) "READY\n" else "WAITING_FOR_OUTPUT\n";
        if (s.controls) |session| {
            if (!session.pending()) {
                session.queue(line);
                s.last = next;
            }
            return;
        }
        // Keep shutdown responsive even when the supervisor's pipe is full.
        while (line.len != 0) {
            var fds = [_]posix.pollfd{
                .{ .fd = fd, .events = posix.POLL.OUT, .revents = 0 },
                .{ .fd = s.signal, .events = posix.POLL.IN, .revents = 0 },
            } ++ s.audioFds();
            try s.poll(&fds, -1);
            if (fds[1].revents != 0) return;
            if (fds[0].revents == 0) continue;
            // posix.write retries EINTR.
            const n = posix.write(fd, line) catch |err| switch (err) {
                error.WouldBlock => continue,
                error.BrokenPipe => {
                    s.fd = null;
                    return;
                },
                else => return err,
            };
            if (n == 0) return error.WriteZero;
            line = line[n..];
        }
        s.last = next;
    }

    fn audioFds(s: *Status) audio.Input.PollFds {
        return if (s.input) |input| input.pollfds() else @splat(.{ .fd = -1, .events = 0, .revents = 0 });
    }

    fn poll(s: *Status, fds: []posix.pollfd, timeout: i32) !void {
        _ = try posix.poll(fds, if (s.input) |input| input.limitWait(timeout) else timeout);
        if (fds[1].revents != 0) return;
        if (s.input) |input| input.service(fds[audio_offset..][0..audio_count]);
    }
};
fn logicalAxis(mode: u32, factor: u64, fallback: u32) u32 {
    if (mode == 0) return fallback;
    return @intCast(@max(1, (@as(u64, mode) * 120 + factor / 2) / factor));
}
const Output = struct {
    id: u32,
    proxy: *wl.Output,
    name: ?[]u8 = null,
    ready: bool = false,
    committed: bool = false,
    removed: bool = false,
    closed: bool = false,
    dirty: bool = true,
    scale: u32 = 1,
    preferred: u32 = 0,
    surface: ?*wl.Surface = null,
    layer: ?*zwlr.LayerSurfaceV1 = null,
    viewport: ?*wp.Viewport = null,
    fractional: ?*wp.FractionalScaleV1 = null,
    window: ?*wl.EglWindow = null,
    pending: ?*wl.Callback = null,
    rendered_reaction_gen: u64 = 0,
    egl: gl.Surface = null,
    width: u32 = 0,
    height: u32 = 0,
    auto_width: bool = false,
    auto_height: bool = false,
    mode_width: u32 = 0,
    mode_height: u32 = 0,
    rotated: bool = false,

    fn metadata(_: *wl.Output, event: wl.Output.Event, o: *Output) void {
        switch (event) {
            .name => |n| {
                if (o.name) |old| alloc.free(old);
                o.name = alloc.dupe(u8, std.mem.sliceTo(n.name, 0)) catch null;
            },
            .scale => |s| {
                o.scale = @intCast(@max(1, s.factor));
                if (o.preferred == 0) o.refreshDerived();
            },
            .mode => |mode| {
                if (mode.flags.current and mode.width > 0 and mode.height > 0) {
                    o.mode_width = @intCast(mode.width);
                    o.mode_height = @intCast(mode.height);
                    o.refreshDerived();
                }
            },
            .geometry => |g| {
                o.rotated = switch (g.transform) {
                    .@"90", .@"270", .flipped_90, .flipped_270 => true,
                    else => false,
                };
                o.refreshDerived();
            },
            .done => o.ready = true,
            else => {},
        }
    }
    fn scale120(o: *const Output) u64 {
        return if (o.preferred != 0) o.preferred else @as(u64, o.scale) * 120;
    }
    fn refreshDerived(o: *Output) void {
        // Both flags stay false until the first layer configure.
        if (o.auto_width) o.width = logicalAxis(if (o.rotated) o.mode_height else o.mode_width, o.scale120(), if (o.width != 0) o.width else 1280);
        if (o.auto_height) o.height = logicalAxis(if (o.rotated) o.mode_width else o.mode_height, o.scale120(), if (o.height != 0) o.height else 720);
        o.dirty = true;
    }
    fn resize(o: *Output, w: u32, h: u32) void {
        o.auto_width = w == 0;
        o.auto_height = h == 0;
        // A zero axis may reuse the previous logical size until scale or mode changes.
        if (!o.auto_width) o.width = w;
        if (!o.auto_height) o.height = h;
        if (o.width == 0 or o.height == 0) o.refreshDerived();
        o.dirty = true;
    }
    fn configure(layer: *zwlr.LayerSurfaceV1, event: zwlr.LayerSurfaceV1.Event, o: *Output) void {
        switch (event) {
            .closed => o.closed = true,
            .configure => |cfg| {
                layer.ackConfigure(cfg.serial);
                o.resize(cfg.width, cfg.height);
            },
        }
    }
    fn setPreferred(o: *Output, scale: u32) void {
        o.preferred = scale;
        o.refreshDerived();
    }
    fn preferredScale(_: *wp.FractionalScaleV1, event: wp.FractionalScaleV1.Event, o: *Output) void {
        switch (event) {
            .preferred_scale => |s| o.setPreferred(s.scale),
        }
    }
    fn open(o: *Output, env: *Registry, overlay: bool) !void {
        const surface = try env.compositor.?.createSurface();
        o.surface = surface;
        const region = try env.compositor.?.createRegion();
        defer region.destroy();
        surface.setInputRegion(region);
        const layer = try env.shell.?.getLayerSurface(surface, o.proxy, if (overlay) .overlay else .background, "paperpipes");
        o.layer = layer;
        layer.setListener(*Output, configure, o);
        layer.setExclusiveZone(-1);
        layer.setSize(0, 0);
        layer.setAnchor(.{ .top = true, .bottom = true, .left = true, .right = true });
        if (env.viewporter) |vp| {
            o.viewport = try vp.getViewport(surface);
            if (env.fractional) |manager| {
                o.fractional = try manager.getFractionalScale(surface);
                o.fractional.?.setListener(*Output, preferredScale, o);
            }
        }
        surface.commit();
    }
    fn frameDone(cb: *wl.Callback, _: wl.Callback.Event, o: *Output) void {
        cb.destroy();
        o.pending = null;
    }
    fn needsFrame(o: *const Output, animate: bool, reaction_gen: u64) bool {
        return o.dirty or (o.pending == null and (animate or o.rendered_reaction_gen != reaction_gen));
    }
    fn bufferSize(o: *const Output) gl.Size {
        const factor = o.scale120();
        return .{ .w = @intCast((o.width * factor + 60) / 120), .h = @intCast((o.height * factor + 60) / 120) };
    }
    fn render(o: *Output, r: *gl.Renderer, m: *Mesh, sim: *const model.Model, reaction_gen: u64) !void {
        const size = o.bufferSize();
        if (o.dirty) {
            if (o.viewport) |vp| vp.setDestination(@intCast(o.width), @intCast(o.height)) else o.surface.?.setBufferScale(@intCast(o.scale));
            if (o.window) |win| {
                win.resize(size.w, size.h, 0, 0);
            } else {
                o.window = try wl.EglWindow.create(o.surface.?, size.w, size.h);
                o.egl = try r.window(@ptrCast(o.window.?));
            }
            o.dirty = false;
        }
        if (o.pending == null) {
            o.pending = try o.surface.?.frame();
            o.pending.?.setListener(*Output, frameDone, o);
        }
        try r.draw(o.egl, size, m, sim, true);
        o.rendered_reaction_gen = reaction_gen;
    }
    fn destroy(o: *Output, r: *gl.Renderer) void {
        if (o.pending) |cb| cb.destroy();
        if (o.egl != null) r.release(o.egl);
        if (o.window) |w| w.destroy();
        if (o.fractional) |f| f.destroy();
        if (o.viewport) |v| v.destroy();
        if (o.layer) |l| l.destroy();
        if (o.surface) |s| s.destroy();
        if (o.name) |n| alloc.free(n);
        o.proxy.release();
        alloc.destroy(o);
    }
};
const Registry = struct {
    compositor: ?*wl.Compositor = null,
    shell: ?*zwlr.LayerShellV1 = null,
    viewporter: ?*wp.Viewporter = null,
    fractional: ?*wp.FractionalScaleManagerV1 = null,
    outputs: std.ArrayList(*Output) = .empty,
    failed: bool = false,
    // Dispatch first, then retire closed layers before rendering or polling.
    // A subsequent global_remove for a retired proxy is harmless.
    fn retire(env: *Registry, context: anytype, comptime dispose: fn (*Output, @TypeOf(context)) void) bool {
        var closed = false;
        var i: usize = 0;
        while (i < env.outputs.items.len) {
            const o = env.outputs.items[i];
            if (o.closed or o.removed) {
                closed = closed or o.closed;
                dispose(env.outputs.swapRemove(i), context);
            } else i += 1;
        }
        return closed;
    }
    fn listener(reg: *wl.Registry, event: wl.Registry.Event, env: *Registry) void {
        switch (event) {
            .global_remove => |g| for (env.outputs.items) |o| {
                if (o.id == g.name) o.removed = true;
            },
            .global => |g| {
                inline for (.{ wl.Compositor, zwlr.LayerShellV1, wp.Viewporter, wp.FractionalScaleManagerV1 }, .{ "compositor", "shell", "viewporter", "fractional" }, .{ 4, 1, 1, 1 }) |T, field, version| {
                    if (std.mem.orderZ(u8, g.interface, T.interface.name) == .eq and g.version >= version) {
                        @field(env, field) = reg.bind(g.name, T, version) catch null;
                        return;
                    }
                }
                if (std.mem.orderZ(u8, g.interface, wl.Output.interface.name) == .eq and g.version >= 4) {
                    env.add(reg, g.name) catch {
                        env.failed = true;
                    };
                }
            },
        }
    }
    fn add(env: *Registry, reg: *wl.Registry, id: u32) !void {
        const o = try alloc.create(Output);
        errdefer alloc.destroy(o);
        o.* = .{ .id = id, .proxy = try reg.bind(id, wl.Output, 4) };
        errdefer o.proxy.release();
        try env.outputs.append(alloc, o);
        o.proxy.setListener(*Output, Output.metadata, o);
    }
    fn deinit(env: *Registry, r: *gl.Renderer) void {
        for (env.outputs.items) |o| o.destroy(r);
        env.outputs.deinit(alloc);
        if (env.shell) |s| s.destroy();
        if (env.viewporter) |v| v.destroy();
        if (env.fractional) |f| f.destroy();
        if (env.compositor) |comp| comp.destroy();
    }
};
const Wake = struct { stop: bool = false, control_events: i16 = 0 };
fn wait(display: *wl.Display, status: *Status, timeout: i32) !Wake {
    if (!display.prepareRead()) return .{};
    var prepared = true;
    defer if (prepared) display.cancelRead();
    var fds = [_]posix.pollfd{
        .{ .fd = display.getFd(), .events = posix.POLL.IN, .revents = 0 },
        .{ .fd = status.signal, .events = posix.POLL.IN, .revents = 0 },
    } ++ status.audioFds() ++ [_]posix.pollfd{
        .{ .fd = -1, .events = 0, .revents = 0 },
        .{ .fd = -1, .events = posix.POLL.OUT, .revents = 0 },
        .{ .fd = if (status.clock) |clock| clock.fd else -1, .events = posix.POLL.IN, .revents = 0 },
    };
    if (status.controls) |session| {
        const pending = session.pending();
        if (!session.eof and (!pending or session.drain_until == null)) {
            // Poll for a peer's write-half shutdown even when backpressure
            // stops us reading. A socket can report RDHUP without HUP.
            fds[Status.control_in].fd = posix.STDIN_FILENO;
            fds[Status.control_in].events = poll_rdhup;
            if (!pending or !session.buffered()) fds[Status.control_in].events |= posix.POLL.IN;
        }
        if (pending) fds[Status.control_out].fd = status.fd.?;
    }
    switch (display.flush()) {
        .SUCCESS => {},
        .AGAIN => fds[0].events |= posix.POLL.OUT,
        else => return error.Flush,
    }
    try status.poll(&fds, timeout);
    if (fds[1].revents != 0) return .{ .stop = true };
    if (fds[0].revents & (posix.POLL.ERR | posix.POLL.HUP | posix.POLL.NVAL) != 0) return error.Disconnected;
    if (fds[0].revents & posix.POLL.IN != 0) {
        prepared = false;
        if (display.readEvents() != .SUCCESS) return error.Dispatch;
    }
    if (fds[Status.control_out].revents & posix.POLL.NVAL != 0) return error.InvalidStatusFd;
    if (fds[Status.control_out].revents != 0) try status.controls.?.flush(&status.fd);
    if (fds[Status.control_in].revents & (posix.POLL.NVAL | posix.POLL.ERR) != 0) return error.InvalidControlInput;
    return .{ .control_events = fds[Status.control_in].revents };
}
fn updateReaction(current: *model.Reaction, generation: *u64, next: model.Reaction) void {
    if (current.energy == next.energy and current.kick == next.kick) return;
    current.* = next;
    generation.* +%= 1;
}

fn live(opts: Options, sim: *model.Model, m: *Mesh, status: *Status) !void {
    const display = try wl.Display.connect(null);
    defer display.disconnect();
    var r = try gl.Renderer.init(@ptrCast(display), opts.msaa);
    defer r.deinit();
    const registry = try display.getRegistry();
    defer registry.destroy();
    var env: Registry = .{};
    defer env.deinit(&r);
    registry.setListener(*Registry, Registry.listener, &env);
    if (display.roundtrip() != .SUCCESS or display.roundtrip() != .SUCCESS) return error.Roundtrip;
    if (env.shell == null or env.compositor == null) return error.NoLayerShell;
    var timer = try std.time.Timer.start();
    const period = std.time.ns_per_s / opts.fps;
    const seconds = 1.0 / @as(f64, @floatFromInt(opts.fps));
    const growing = opts.freeze == null;
    const beat = opts.audio_mode == .test_beat;
    var reaction_gen: u64 = 0;
    var deadline: u64 = 0;
    var beat_seconds: f64 = 0;
    while (true) {
        if (display.dispatchPending() != .SUCCESS or env.failed) return error.Dispatch;
        var clock_active = false;
        var clock_growth_boost: f64 = 1.0;
        if (status.clock) |clock| {
            const frame = try clock.sample();
            const live_reaction = if (status.input) |input| input.reaction() else model.Reaction{};
            updateReaction(&sim.reaction, &reaction_gen, frame.merge(live_reaction));
            clock_active = frame.active;
            clock_growth_boost = frame.growthBoost();
        } else if (status.input) |input| {
            updateReaction(&sim.reaction, &reaction_gen, input.reaction());
        }
        const pulsing = sim.pulse > 0;
        const animated = growing or beat or clock_active or pulsing;
        const now = timer.read();
        const tick = now >= deadline;
        var active = false;
        var drew = false;
        var wants_frame = false;
        const closed = env.retire(&r, Output.destroy);
        var selected = false;
        var all_committed = true;
        for (env.outputs.items) |o| {
            if (!o.ready) continue;
            if (opts.output) |name| if (!eq(u8, name, o.name orelse "")) continue;
            selected = true;
            if (o.surface == null) try o.open(&env, opts.overlay);
            if (o.width == 0 or o.height == 0) {
                all_committed = false;
                continue;
            }
            // Don't let a covered output hold up the others. If none can
            // accept a frame, block until the compositor wakes us.
            if (o.pending != null and !o.dirty) continue;
            if (!active and tick and deadline != 0) {
                const active_speed = if (status.controls) |session| session.speed else opts.speed;
                if (beat) {
                    beat_seconds += seconds;
                    updateReaction(&sim.reaction, &reaction_gen, audio.testBeat(beat_seconds));
                }
                if (growing) {
                    sim.advance(clock_growth_boost, seconds, active_speed);
                } else if (pulsing) {
                    sim.advancePulse(seconds, active_speed);
                    reaction_gen +%= 1;
                }
            }
            active = true;
            if ((o.dirty or tick) and o.needsFrame(growing or pulsing, reaction_gen)) {
                try o.render(&r, m, sim, reaction_gen);
                drew = true;
                if (opts.status_fd != null and !o.committed) {
                    // EGL has swapped the buffer, unlike the empty commit in open().
                    o.surface.?.commit();
                    o.committed = true;
                }
            }
            wants_frame = wants_frame or o.needsFrame(animated, reaction_gen);
            all_committed = all_committed and o.committed;
        }
        if (opts.status_fd == null and opts.overlay and closed and !selected) return;
        try status.update(selected, all_committed);
        // Audio polls update the envelope, not this deadline. Keep it even
        // while idle so new PCM or a late frame callback cannot bypass the cap.
        if (drew or (active and tick and animated)) deadline = timer.read() + period;
        var timeout: i32 = if (wants_frame) @intCast(@max(1, (deadline -| timer.read() + 999999) / 1000000)) else -1;
        if (status.controls) |session| {
            if (session.eof and !session.pending()) break;
            if (session.drain_until) |until| {
                const left = until -| timer.read();
                if (left == 0) break;
                const ms: i32 = @intCast((left + std.time.ns_per_ms - 1) / std.time.ns_per_ms);
                timeout = if (timeout < 0) ms else @min(timeout, ms);
            }
            if (!session.pending() and !session.eof and (session.buffered() or session.drain_until != null)) timeout = 0;
        }
        const wake = try wait(display, status, timeout);
        if (wake.stop) break;
        if (status.controls) |session| {
            const time = timer.read();
            if (wake.control_events & (poll_rdhup | posix.POLL.HUP) != 0) session.hangup(time);
            if ((!session.pending() and (session.buffered() or session.drain_until != null)) or wake.control_events & posix.POLL.IN != 0) {
                if (try session.receive(status.fd, sim, opts.freeze, time)) reaction_gen +%= 1;
            }
        }
    }
}

test "a frozen peer with a pending callback still owes the final silent generation" {
    var current: model.Reaction = .{};
    var gen: u64 = 0;
    updateReaction(&current, &gen, .{ .energy = 0.6, .kick = 0.7 });
    var available: Output = .{ .id = 1, .proxy = undefined, .dirty = false, .rendered_reaction_gen = gen };
    var covered: Output = .{ .id = 2, .proxy = undefined, .dirty = false, .rendered_reaction_gen = gen, .pending = @ptrFromInt(0x1000) };
    updateReaction(&current, &gen, .{});
    try std.testing.expectEqual(2, gen);
    try std.testing.expect(available.needsFrame(false, gen) and !covered.needsFrame(false, gen));
    available.rendered_reaction_gen = gen;
    updateReaction(&current, &gen, .{});
    covered.pending = null; // Callback after the other output already went silent.
    try std.testing.expect(!available.needsFrame(false, gen) and covered.needsFrame(false, gen));
    covered.rendered_reaction_gen = gen;
    try std.testing.expect(!covered.needsFrame(false, gen));
}

const PreviewOutput = struct {
    const fd = posix.STDOUT_FILENO;
    signal: i32,
    timer: std.time.Timer,
    flags: usize,

    fn init(signal: i32) !PreviewOutput {
        const flags = std.os.linux.fcntl(fd, posix.F.GETFL, 0);
        if (std.os.linux.E.init(flags) != .SUCCESS or flags & 3 == 0) return error.InvalidStdout;
        const timer = try std.time.Timer.start();
        try setNonblocking(fd, flags);
        return .{ .signal = signal, .timer = timer, .flags = flags };
    }
    fn deinit(out: PreviewOutput) void {
        _ = posix.fcntl(fd, posix.F.SETFL, out.flags) catch {};
    }

    fn waitFor(out: *PreviewOutput, events: i16, deadline: ?u64) !bool {
        var fds = [_]posix.pollfd{
            .{ .fd = fd, .events = events, .revents = 0 },
            .{ .fd = out.signal, .events = posix.POLL.IN, .revents = 0 },
        };
        while (true) {
            const left = if (deadline) |ns| ns -| out.timer.read() else 0;
            const timeout: posix.timespec = .{
                .sec = @intCast(left / std.time.ns_per_s),
                .nsec = @intCast(left % std.time.ns_per_s),
            };
            _ = posix.ppoll(&fds, if (deadline != null) &timeout else null, null) catch |err| switch (err) {
                error.SignalInterrupt => continue,
                else => return err,
            };
            if (fds[1].revents != 0 or fds[0].revents & (posix.POLL.ERR | posix.POLL.HUP) != 0) return false;
            if (fds[0].revents & posix.POLL.NVAL != 0) return error.InvalidStdout;
            return true;
        }
    }

    fn write(out: *PreviewOutput, bytes: []const u8) !bool {
        var rest = bytes;
        while (rest.len != 0) {
            if (!try out.waitFor(posix.POLL.OUT, null)) return false;
            const n = posix.write(fd, rest) catch |err| switch (err) {
                error.WouldBlock => continue,
                error.BrokenPipe => return false,
                else => return err,
            };
            if (n == 0) return error.WriteZero;
            rest = rest[n..];
        }
        return true;
    }
};

const CaptureTimeline = struct {
    steps: u64 = 0,

    fn advance(t: *CaptureTimeline, sim: *model.Model, frame: u64, fps: f64, speed: f64) void {
        sim.advanceCamera(1 / fps, speed);
        sim.advancePulse(1 / fps, speed);
        // Both capture modes use the absolute frame timestamp. Accumulating
        // fractional ticks can miss a step when the total is just below an integer.
        const next: u64 = @intFromFloat(@as(f64, @floatFromInt(frame * default_fps)) * speed / fps);
        while (t.steps < next) : (t.steps += 1) sim.step();
    }
};

fn previewLive(preview: PreviewOptions, msaa: bool, speed: f64, test_beat: bool, clock: ?*beat_clock.Receiver, sim: *model.Model, m: *Mesh, signal: i32) !void {
    var out = try PreviewOutput.init(signal);
    defer out.deinit();
    if (!try out.waitFor(0, 0)) return;

    var r = try gl.Renderer.init(null, msaa);
    defer r.deinit();
    var capture = try gl.Capture.init(&r, preview.size);
    defer capture.deinit();
    if (clock) |receiver| sim.reaction = (try receiver.sample()).merge(.{});
    // Render before writing the header, so a failed EGL attempt won't corrupt stdout.
    var pixels = try capture.read(m, sim);
    const period = std.time.ns_per_s / preview.fps;
    const fps: f64 = @floatFromInt(preview.fps);
    const seconds = 1.0 / fps;
    var deadline = out.timer.read();
    var header: [64]u8 = undefined;
    if (!try out.write(try std.fmt.bufPrint(&header, "paperpipes-live/1 {d} {d} rgba8\n", .{ preview.size.w, preview.size.h }))) return;
    var remaining = preview.frames;
    var frame: u64 = 0;
    var timeline: CaptureTimeline = .{};
    while (try out.write(pixels)) {
        if (remaining) |left| {
            if (left == 1) return;
            remaining = left - 1;
        }
        deadline = @max(deadline + period, out.timer.read());
        if (!try out.waitFor(0, deadline)) return;
        frame += 1;
        if (clock) |receiver| {
            const clock_frame = try receiver.sample();
            sim.reaction = clock_frame.merge(.{});
            sim.advance(default_fps * seconds * clock_frame.growthBoost(), seconds, speed);
        } else {
            if (test_beat) sim.reaction = audio.testBeat(@as(f64, @floatFromInt(frame)) / fps);
            timeline.advance(sim, frame, fps, speed);
        }
        pixels = try capture.read(m, sim);
    }
}

fn setNonblocking(fd: i32, flags: usize) !void {
    _ = try posix.fcntl(fd, posix.F.SETFL, flags | @as(u32, @bitCast(posix.O{ .NONBLOCK = true })));
}

fn renderFrames(render: RenderOptions, opts: Options, sim: *model.Model, m: *Mesh, signal: i32) !void {
    var out = try PreviewOutput.init(signal);
    defer out.deinit();
    if (!try out.waitFor(0, 0)) return;
    const wav = if (render.wav) |path| blk: {
        var file = try Wav.open(path);
        if (render.duration) |duration| {
            const limit: u64 = @intFromFloat(RenderOptions.units(duration, file.sampleRate()));
            file.samples = @min(file.samples, limit);
        }
        break :blk file;
    } else null;
    defer if (wav) |file| file.close();
    const total = if (render.duration) |d| try RenderOptions.frameCount(d, render.fps) else if (wav) |file| file.videoFrameCount(render.fps) else 5 * render.fps;
    var meter: audio.Offline = if (wav) |file| .init(file.sampleRate()) else undefined;
    var r = try gl.Renderer.init(null, opts.msaa);
    defer r.deinit();
    var capture = try gl.Capture.init(&r, render.size);
    defer capture.deinit();
    const fps: f64 = @floatFromInt(render.fps);
    var timeline: CaptureTimeline = .{};
    for (0..total) |frame| {
        if (!try out.waitFor(0, 0)) return;
        const seconds = @as(f64, @floatFromInt(frame)) / fps;
        if (wav) |file| {
            sim.reaction = try meter.frame(file, frame, render.fps);
        } else if (opts.audio_mode == .test_beat) {
            sim.reaction = audio.testBeat(seconds);
        }
        if (frame != 0) timeline.advance(sim, frame, fps, opts.speed);
        const pixels = try capture.read(m, sim);
        if (frame == 0 and !render.raw) {
            var buf: [96]u8 = undefined;
            const header = try std.fmt.bufPrint(&buf, "paperpipes-render/1 {d} {d} {d} {d} rgba8\n", .{ render.size.w, render.size.h, render.fps, total });
            if (!try out.write(header)) return;
        }
        if (!try out.write(pixels)) return;
    }
}

fn attempt(opts: Options, sim: *model.Model, m: *Mesh, status: *Status) !void {
    if (opts.render) |render| {
        try renderFrames(render, opts, sim, m, status.signal);
    } else if (opts.preview) |preview| {
        try previewLive(preview, opts.msaa, opts.speed, opts.audio_mode == .test_beat, status.clock, sim, m, status.signal);
    } else if (opts.size) |size| {
        var r = try gl.Renderer.init(null, opts.msaa);
        defer r.deinit();
        var capture = try gl.Capture.init(&r, size);
        defer capture.deinit();
        try capture.exportPng(m, sim);
    } else try live(opts, sim, m, status);
}
fn run(opts: Options, sim: *model.Model, m: *Mesh, signal: i32, input: ?*audio.Input, clock: ?*beat_clock.Receiver, comptime start: anytype) !void {
    // Unwind all surfaces before replacing the shared EGL config/context.
    // The model and retained mesh live outside both attempts.
    var status: Status = .{ .fd = opts.status_fd, .signal = signal, .input = input, .clock = clock };
    var session: control.Session = .{ .speed = opts.speed };
    if (opts.live_control) status.controls = &session;
    start(opts, sim, m, &status) catch |err| {
        if (!opts.msaa) return err;
        switch (err) {
            error.NoEglConfig, error.NoCoreContext, error.Pbuffer, error.WindowSurface, error.MakeCurrent => {},
            else => return err,
        }
        std.log.warn("4x MSAA failed ({s}); retrying without samples", .{@errorName(err)});
        var fallback = opts;
        fallback.msaa = false;
        try start(fallback, sim, m, &status);
    };
}
pub fn main() !u8 {
    const argv = try std.process.argsAlloc(alloc);
    defer std.process.argsFree(alloc, argv);
    const opts = Options.parse(argv[1..]) catch |err| {
        if (err != error.Help) std.log.err("{s}", .{@errorName(err)});
        std.debug.print("{s}", .{usage});
        return if (err == error.Help) 0 else 2;
    };
    if (opts.list_themes) {
        try writeAll(posix.STDOUT_FILENO, theme_list);
        return 0;
    }
    if (opts.status_fd) |fd| {
        // Check before signalfd or Wayland can reuse an unopened descriptor.
        const flags = std.os.linux.fcntl(fd, posix.F.GETFL, 0);
        const access = flags & 3;
        if (std.os.linux.E.init(flags) != .SUCCESS or (access != 1 and access != 2)) {
            std.log.err("invalid or non-writable status fd: {d}", .{fd});
            return 2;
        }
        // Do not hand the supervisor's reporting pipe to either audio helper.
        _ = try posix.fcntl(fd, posix.F.SETFD, posix.FD_CLOEXEC);
        posix.sigaction(posix.SIG.PIPE, &.{ .handler = .{ .handler = posix.SIG.IGN }, .mask = posix.sigemptyset(), .flags = 0 }, null);
    }
    defer if (opts.status_fd) |fd| posix.close(fd);
    const control_flags = if (opts.live_control) blk: {
        const input_flags = std.os.linux.fcntl(posix.STDIN_FILENO, posix.F.GETFL, 0);
        if (std.os.linux.E.init(input_flags) != .SUCCESS or input_flags & 3 == 1) return error.InvalidControlInput;
        const status_flags = try posix.fcntl(opts.status_fd.?, posix.F.GETFL, 0);
        try setNonblocking(posix.STDIN_FILENO, input_flags);
        errdefer _ = posix.fcntl(posix.STDIN_FILENO, posix.F.SETFL, input_flags) catch {};
        try setNonblocking(opts.status_fd.?, status_flags);
        break :blk [2]usize{ input_flags, status_flags };
    } else null;
    defer if (control_flags) |flags| {
        _ = posix.fcntl(posix.STDIN_FILENO, posix.F.SETFL, flags[0]) catch {};
        _ = posix.fcntl(opts.status_fd.?, posix.F.SETFL, flags[1]) catch {};
    };
    var signal: i32 = -1;
    if (opts.size == null) {
        var mask = posix.sigemptyset();
        posix.sigaddset(&mask, posix.SIG.TERM);
        posix.sigaddset(&mask, posix.SIG.INT);
        if (opts.preview != null or opts.render != null) posix.sigaddset(&mask, posix.SIG.PIPE);
        posix.sigprocmask(posix.SIG.BLOCK, &mask, null);
        if (opts.preview != null or opts.render != null) posix.sigaction(posix.SIG.PIPE, &.{ .handler = .{ .handler = posix.SIG.DFL }, .mask = posix.sigemptyset(), .flags = 0 }, null);
        signal = try posix.signalfd(-1, &mask, std.os.linux.SFD.CLOEXEC);
    }
    defer if (signal >= 0) posix.close(signal);
    var sim = model.Model.init(opts.seed orelse if (opts.render != null) 0 else std.crypto.random.int(u64), opts.theme, opts.joints, opts.pipe_count);
    sim.setPipeRadius(opts.pipe_radius);
    sim.camera = opts.camera;
    sim.camera_speed = opts.camera_speed;
    sim.finish = opts.finish;
    sim.wireframe = opts.wireframe;
    sim.glow = opts.glow;
    sim.pulse = opts.pulse;
    if (sim.camera == .orbit) sim.phase = 0.52;
    if (opts.audio_mode == .test_beat) sim.reaction = audio.testBeat(0);
    var m: Mesh = .{};
    defer m.deinit(alloc);
    if (opts.freeze) |n| sim.freezeAt(n) else if (opts.size != null) sim.freezeAt(1000);
    var clock_receiver = if (opts.beat_clock) |port| beat_clock.Receiver.init(port) catch |err| {
        std.log.err("cannot bind beat clock to 127.0.0.1:{d}: {s}", .{ port, @errorName(err) });
        return 1;
    } else null;
    defer if (clock_receiver) |receiver| receiver.deinit();
    var input: audio.Input = .{};
    defer input.deinit();
    // Start only after an explicit opt-in. App lookup is serviced by the live poll loop.
    if (opts.audio_mode == .capture) input.start(opts.audio_mode.capture, signal) catch |err| switch (err) {
        error.Shutdown => return 0,
        else => return err,
    };
    try run(opts, &sim, &m, signal, if (opts.audio_mode == .capture) &input else null, if (clock_receiver) |*receiver| receiver else null, attempt);
    return 0;
}
test "status fd accepts only nonstandard decimal descriptors in live mode" {
    for ([_][]const u8{ "0", "1", "2", "-1", "abc", "", "3_0", "2147483648" }) |value|
        try std.testing.expectError(error.InvalidStatusFd, Options.parse(&.{ "--status-fd", value }));
    try std.testing.expectError(error.MissingValue, Options.parse(&.{"--status-fd"}));
    try std.testing.expectError(error.InvalidStatusFd, Options.parse(&.{ "--status-fd", "3", "--export-still-png", "1", "1" }));
    try std.testing.expectError(error.InvalidStatusFd, Options.parse(&.{ "--export-still-png", "1", "1", "--status-fd", "3" }));
    try std.testing.expectEqual(3, (try Options.parse(&.{ "--status-fd", "3" })).status_fd.?);
    try std.testing.expectEqual(2147483647, (try Options.parse(&.{ "--status-fd", "2147483647" })).status_fd.?);
}
test "status waits for every first commit and repeats only after losing all targets" {
    const pipe = try posix.pipe();
    defer posix.close(pipe[0]);
    defer posix.close(pipe[1]);
    var status: Status = .{ .fd = pipe[1], .signal = -1 };
    for (0..2) |_| {
        try status.update(false, true);
        try status.update(false, true);
        try status.update(true, false);
        try std.testing.expect(status.last == .waiting);
        try status.update(true, true);
        try status.update(true, false);
        try status.update(true, true);
    }
    var buf: [256]u8 = undefined;
    const n = try posix.read(pipe[0], &buf);
    try std.testing.expectEqualStrings("WAITING_FOR_OUTPUT\nREADY\n" ** 2, buf[0..n]);
}
test "CLI defaults and complete invocation" {
    const defaults = try Options.parse(&.{});
    try std.testing.expect(!defaults.overlay and defaults.fps == 30 and defaults.freeze == null);
    const o = try Options.parse(&.{ "--seed", "2", "--freeze-at", "1000", "--screensaver", "--theme", "jade", "--joints", "mixed", "--output", "DP-1", "--frame-rate", "24", "--export-still-png", "1280", "720", "--no-msaa" });
    try std.testing.expect(o.overlay and !o.msaa and o.seed == 2 and o.freeze == 1000 and o.fps == 24 and o.theme == .jade and o.joints == .mixed and o.size.?.h == 720 and o.size.?.w == 1280 and eq(u8, o.output.?, "DP-1"));
}
test "CLI rejects invalid and incomplete values" {
    try std.testing.expectError(error.InvalidFps, Options.parse(&.{ "--frame-rate", "0" }));
    try std.testing.expectError(error.InvalidTheme, Options.parse(&.{ "--theme", "red" }));
    try std.testing.expectError(error.InvalidJoints, Options.parse(&.{ "--joints", "red" }));
    try std.testing.expectError(error.MissingValue, Options.parse(&.{ "--export-still-png", "20" }));
    try std.testing.expectError(error.InvalidSize, Options.parse(&.{ "--export-still-png", "0", "20" }));
}
test "zero freeze builds only the starting ball even at maximum seed" {
    const opts = try Options.parse(&.{ "--seed", "18446744073709551615", "--freeze-at", "0" });
    var sim = model.Model.init(opts.seed.?, opts.theme, opts.joints, opts.pipe_count);
    sim.freezeAt(opts.freeze.?);
    var mesh: Mesh = .{};
    defer mesh.deinit(std.testing.allocator);
    _ = try mesh.update(std.testing.allocator, &sim);
    try std.testing.expectEqual(1, mesh.built);
    try std.testing.expectEqual(768, mesh.indices.items.len);
}
test "initial and subsequent zero configure dimensions are independent" {
    for ([_][2]u32{ .{ 0, 0 }, .{ 0, 400 }, .{ 600, 0 } }) |cfg| {
        var o: Output = .{ .proxy = undefined, .id = 1, .scale = 2, .mode_width = 1920, .mode_height = 1080 };
        o.resize(cfg[0], cfg[1]);
        try std.testing.expectEqual(if (cfg[0] == 0) @as(u32, 960) else cfg[0], o.width);
        try std.testing.expectEqual(if (cfg[1] == 0) @as(u32, 540) else cfg[1], o.height);
        o.resize(800, 500);
        o.resize(cfg[0], cfg[1]);
        try std.testing.expectEqual(if (cfg[0] == 0) @as(u32, 800) else cfg[0], o.width);
        try std.testing.expectEqual(if (cfg[1] == 0) @as(u32, 500) else cfg[1], o.height);
    }
    var o: Output = .{ .proxy = undefined, .id = 1 };
    o.resize(0, 0);
    try std.testing.expect(o.width == 1280 and o.height == 720);
}
test "preferred scale before zero configure waits for configure and fits native pixels" {
    var o: Output = .{ .proxy = undefined, .id = 1, .scale = 2, .mode_width = 3840, .mode_height = 2160 };
    o.setPreferred(180);
    try std.testing.expect(o.width == 0 and o.height == 0);
    o.resize(0, 0);
    try std.testing.expect(o.width == 2560 and o.height == 1440);
    try std.testing.expectEqual(gl.Size{ .w = 3840, .h = 2160 }, o.bufferSize());
}
test "late preferred scale corrects both automatic axes and preserves explicit axes" {
    var o: Output = .{ .proxy = undefined, .id = 1, .scale = 2, .mode_width = 3840, .mode_height = 2160 };
    o.resize(0, 0);
    try std.testing.expect(o.width == 1920 and o.height == 1080);
    o.dirty = false;
    o.setPreferred(180);
    try std.testing.expect(o.dirty and o.width == 2560 and o.height == 1440);
    try std.testing.expectEqual(gl.Size{ .w = 3840, .h = 2160 }, o.bufferSize());
    o.resize(800, 0);
    o.setPreferred(150);
    try std.testing.expect(o.width == 800 and o.height == 1728);
    o.resize(0, 700);
    o.setPreferred(180);
    try std.testing.expect(o.width == 2560 and o.height == 700);
    o.resize(900, 600);
    o.dirty = false;
    o.setPreferred(0);
    try std.testing.expect(o.dirty and o.width == 900 and o.height == 600);
    try std.testing.expectEqual(gl.Size{ .w = 1800, .h = 1200 }, o.bufferSize());
}
test "fractional fallback rounds rotated mode axes to nearest logical pixel" {
    var o: Output = .{ .proxy = undefined, .id = 1, .scale = 2, .mode_width = 1366, .mode_height = 768, .rotated = true };
    o.setPreferred(180);
    o.resize(0, 0);
    try std.testing.expect(o.width == 512 and o.height == 911);
    o.setPreferred(0);
    try std.testing.expect(o.width == 384 and o.height == 683);
}
test "layer closure alone disposes the output exactly once and keeps peers" {
    const Probe = struct {
        fn dispose(o: *Output, id: *u32) void {
            id.* = o.id;
        }
    };
    var a: Output = .{ .proxy = undefined, .id = 1 };
    var b: Output = .{ .proxy = undefined, .id = 2 };
    var env: Registry = .{};
    defer env.outputs.deinit(std.testing.allocator);
    try env.outputs.appendSlice(std.testing.allocator, &.{ &a, &b });
    a.closed = true;
    var disposed: u32 = 0;
    try std.testing.expect(env.retire(&disposed, Probe.dispose));
    try std.testing.expect(disposed == 1 and !a.removed and env.outputs.items.len == 1 and env.outputs.items[0] == &b);
    try std.testing.expect(!env.retire(&disposed, Probe.dispose));
}
test "MSAA context and surface failures retry once without losing the scene" {
    const Fake = struct {
        fn start(opts: Options, sim: *model.Model, m: *Mesh, status: *Status) anyerror!void {
            if (opts.msaa) {
                sim.step();
                _ = try m.update(std.testing.allocator, sim);
                return switch (status.signal) {
                    0 => error.NoCoreContext,
                    1 => error.WindowSurface,
                    else => error.Pbuffer,
                };
            }
            try std.testing.expect(sim.cursor == 2 and m.built == 2);
            sim.step();
        }
    };
    for (0..3) |i| {
        var sim = model.Model.init(42, .classic, .classic, model.default_pipe_count);
        var m: Mesh = .{};
        defer m.deinit(std.testing.allocator);
        try run(.{}, &sim, &m, @intCast(i), null, null, Fake.start);
        try std.testing.expectEqual(3, sim.cursor);
    }
}

test "CLI accepts all sixteen themes" {
    for ([_][]const u8{ "classic", "jade", "everforest", "cyber", "copper", "mono", "nord", "sunset", "tokyo", "amber", "vapor", "aurora", "catppuccin", "gruvbox", "dracula", "rosepine" }, std.enums.values(model.Theme)) |name, theme| {
        try std.testing.expectEqual(theme, (try Options.parse(&.{ "--theme", name })).theme);
    }
}

test "CLI accepts --wireframe across live, preview, render, and still modes" {
    try std.testing.expect(!(try Options.parse(&.{})).wireframe);
    for ([_][]const []const u8{
        &.{"--wireframe"},
        &.{ "--wireframe", "--theme", "tokyo", "--joints", "teapot" },
        &.{ "--preview-live", "--wireframe" },
        &.{ "--render-frames", "320x180", "--wireframe" },
        &.{ "--export-still-png", "64", "64", "--wireframe" },
    }) |args| try std.testing.expect((try Options.parse(args)).wireframe);
}

test "CLI validates --beat-clock default, explicit ports, bounds, hybrid --audio, and conflicts" {
    try std.testing.expectEqual(@as(?u16, null), (try Options.parse(&.{})).beat_clock);
    try std.testing.expectEqual(@as(?u16, beat_clock.default_port), (try Options.parse(&.{"--beat-clock"})).beat_clock);
    try std.testing.expectEqual(@as(?u16, beat_clock.default_port), (try Options.parse(&.{ "--beat-clock", "--theme", "aurora" })).beat_clock);
    try std.testing.expectEqual(@as(?u16, 1024), (try Options.parse(&.{ "--beat-clock", "1024" })).beat_clock);
    try std.testing.expectEqual(@as(?u16, 65535), (try Options.parse(&.{ "--beat-clock", "65535" })).beat_clock);
    try std.testing.expectEqual(@as(?u16, 41925), (try Options.parse(&.{"--beat-clock=41925"})).beat_clock);
    const hybrid = try Options.parse(&.{ "--beat-clock", "41930", "--audio", "--audio-source", "desktop" });
    try std.testing.expect(hybrid.beat_clock == 41930 and hybrid.audio_mode == .capture);
    const preview_clock = try Options.parse(&.{ "--preview-live", "--beat-clock" });
    try std.testing.expect(preview_clock.beat_clock == beat_clock.default_port and preview_clock.preview != null and preview_clock.audio_mode == .silent);
    for ([_][]const u8{ "0", "80", "1023", "65536", "-1", "abc", "", "41920a", "41_920" }) |bad| {
        try std.testing.expectError(error.InvalidBeatClockPort, Options.parse(&.{ "--beat-clock", bad }));
    }
    try std.testing.expectError(error.InvalidBeatClockPort, Options.parse(&.{"--beat-clock="}));
    try std.testing.expectError(error.InvalidBeatClockPort, Options.parse(&.{"--beat-clock=1023"}));
    try std.testing.expectError(error.InvalidBeatClockPort, Options.parse(&.{"--beat-clock=65536"}));
    try std.testing.expectError(error.ConflictingAudioOptions, Options.parse(&.{ "--beat-clock", "--test-beat" }));
    try std.testing.expectError(error.ConflictingAudioOptions, Options.parse(&.{ "--test-beat", "--beat-clock", "41925" }));
    try std.testing.expectError(error.ConflictingBeatClockOptions, Options.parse(&.{ "--beat-clock", "--export-still-png", "64", "64" }));
}

test "CLI defaults to static glossy and accepts every camera and finish in each renderer mode" {
    const defaults = try Options.parse(&.{});
    try std.testing.expect(defaults.camera == .static and defaults.finish == .glossy);
    for (std.enums.values(model.Camera)) |camera| {
        for (std.enums.values(model.Finish)) |finish| {
            for ([_][]const []const u8{ &.{}, &.{"--preview-live"}, &.{ "--export-still-png", "1", "1" } }) |mode| {
                var args: [8][]const u8 = undefined;
                args[0..4].* = .{ "--camera", @tagName(camera), "--finish", @tagName(finish) };
                @memcpy(args[4..][0..mode.len], mode);
                const opts = try Options.parse(args[0 .. 4 + mode.len]);
                try std.testing.expect(opts.camera == camera and opts.finish == finish);
            }
        }
    }
    try std.testing.expectError(error.InvalidCamera, Options.parse(&.{ "--camera", "roll" }));
    try std.testing.expectError(error.InvalidFinish, Options.parse(&.{ "--finish", "glazed" }));
}

test "CLI capture requires explicit opt-in and Wayland; test beat never selects a source" {
    try std.testing.expect((try Options.parse(&.{})).audio_mode == .silent);
    try std.testing.expectEqual(.desktop, (try Options.parse(&.{"--audio"})).audio_mode.capture.default);
    try std.testing.expectEqual(.mic, (try Options.parse(&.{ "--audio-source", "mic", "--audio" })).audio_mode.capture.default);
    try std.testing.expectError(error.InvalidAudioSource, Options.parse(&.{ "--audio", "--audio-source", "loopback" }));
    try std.testing.expectError(error.AudioSourceRequiresAudio, Options.parse(&.{ "--audio-source", "desktop" }));
    try std.testing.expectError(error.AudioSourceRequiresAudio, Options.parse(&.{ "--test-beat", "--audio-source", "mic" }));
    try std.testing.expectError(error.ConflictingAudioOptions, Options.parse(&.{ "--test-beat", "--audio" }));
    try std.testing.expectError(error.ConflictingAudioOptions, Options.parse(&.{ "--audio", "--test-beat" }));
    try std.testing.expectError(error.CaptureRequiresWayland, Options.parse(&.{ "--audio", "--preview-live" }));
    try std.testing.expectError(error.CaptureRequiresWayland, Options.parse(&.{ "--export-still-png", "1", "1", "--audio" }));
    for ([_][]const []const u8{ &.{"--test-beat"}, &.{ "--preview-live", "--test-beat" }, &.{ "--export-still-png", "1", "1", "--test-beat" } }) |args|
        try std.testing.expect((try Options.parse(args)).audio_mode == .test_beat);
}

test "app playback requires explicit live audio and cannot target a mic" {
    const args = .{ "--audio-app", "App A" };
    try std.testing.expectError(error.AudioAppRequiresAudio, Options.parse(&args));
    try std.testing.expectEqualStrings("App A", (try Options.parse(&(args ++ .{"--audio"}))).audio_mode.capture.app);
    try std.testing.expectEqualStrings("App A", (try Options.parse(&(.{ "--audio", "--audio-source", "desktop", "--status-fd", "3", "--live-control" } ++ args))).audio_mode.capture.app);
    try std.testing.expectError(error.MissingValue, Options.parse(&.{ "--audio", "--audio-app" }));
    for ([_][]const u8{ "", "\x00", "\n", "\r", "\x7f", "é" ** 65 }) |bad| {
        try std.testing.expectError(error.InvalidAudioAppName, Options.parse(&.{ "--audio", "--audio-app", bad }));
    }
    const base = .{"--audio"} ++ args;
    try std.testing.expectError(error.ConflictingAudioAppOptions, Options.parse(&(base ++ .{ "--audio-source", "mic" })));
    try std.testing.expectError(error.ConflictingAudioAppOptions, Options.parse(&(.{"--test-beat"} ++ base)));
    try std.testing.expectError(error.ConflictingAudioAppOptions, Options.parse(&(base ++ .{ "--export-still-png", "32", "32" })));
    try std.testing.expectError(error.ConflictingAudioAppOptions, Options.parse(&(.{ "--render-frames", "32x32" } ++ base)));
    try std.testing.expectError(error.ConflictingAudioAppOptions, Options.parse(&(base ++ .{"--preview-live"})));
}

test "CLI validates speed and pipe count, including default and bounds" {
    const defaults = try Options.parse(&.{});
    try std.testing.expectEqual(@as(f64, 1), defaults.speed);
    try std.testing.expectEqual(@as(u4, 1), defaults.pipe_count);
    const min = try Options.parse(&.{ "--speed", "0.25", "--pipe-count", "1" });
    try std.testing.expect(min.speed == 0.25 and min.pipe_count == 1);
    const max = try Options.parse(&.{ "--speed", "4.0", "--pipe-count", "8" });
    try std.testing.expect(max.speed == 4.0 and max.pipe_count == 8);
    for ([_][]const u8{ "nan", "inf", "-inf", "1e999", "-1", "0.249", "4.01", "hi", "" }) |value|
        try std.testing.expectError(error.InvalidSpeed, Options.parse(&.{ "--speed", value }));
    for ([_][]const u8{ "0", "9", "256", "1.5", "-2", "hi", "" }) |value|
        try std.testing.expectError(error.InvalidPipeCount, Options.parse(&.{ "--pipe-count", value }));
}

test "preview live validates its defaults, dimensions, frame rate, and frame count" {
    const defaults = (try Options.parse(&.{"--preview-live"})).preview.?;
    try std.testing.expect(defaults.size.w == 384 and defaults.size.h == 216 and defaults.fps == 24 and defaults.frames == null);
    const opts = try Options.parse(&.{ "--height", "1", "--preview-live", "--width", "16383", "--fps", "60", "--frames", "6", "--theme", "everforest", "--joints", "mixed", "--seed", "7", "--speed", "1.5", "--pipe-count", "4" });
    const p = opts.preview.?;
    try std.testing.expect(p.size.w == 16383 and p.size.h == 1 and p.fps == 60 and p.frames == 6);
    try std.testing.expect(opts.theme == .everforest and opts.joints == .mixed and opts.seed == 7 and opts.speed == 1.5 and opts.pipe_count == 4);
    for ([_][]const u8{ "--width", "--height", "--fps", "--frames" }) |flag| {
        try std.testing.expectError(error.PreviewOptionsRequirePreviewLive, Options.parse(&.{ flag, "1" }));
        try std.testing.expectError(error.MissingValue, Options.parse(&.{ "--preview-live", flag }));
    }
    try std.testing.expectError(error.InvalidSize, Options.parse(&.{ "--preview-live", "--width", "0" }));
    try std.testing.expectError(error.InvalidSize, Options.parse(&.{ "--preview-live", "--height", "16384" }));
    try std.testing.expectError(error.InvalidFps, Options.parse(&.{ "--preview-live", "--fps", "0" }));
    try std.testing.expectError(error.InvalidFps, Options.parse(&.{ "--preview-live", "--fps", "61" }));
    try std.testing.expectError(error.InvalidFrames, Options.parse(&.{ "--preview-live", "--frames", "0" }));
    try std.testing.expectError(error.InvalidFrames, Options.parse(&.{ "--preview-live", "--frames", "4294967296" }));
}

test "preview live conflicts with Wayland, still export, and freeze options regardless of argument order" {
    for ([_][]const []const u8{
        &.{ "--status-fd", "3", "--preview-live" },
        &.{ "--preview-live", "--output", "DP-1" },
        &.{ "--screensaver", "--preview-live" },
        &.{ "--export-still-png", "1", "1", "--preview-live" },
        &.{ "--preview-live", "--freeze-at", "0" },
    }) |args| try std.testing.expectError(error.ConflictingPreviewOptions, Options.parse(args));
}

test "preview live rejects explicit Wayland frame rate even when it equals the default" {
    for ([_][]const u8{ "1", "30" }) |rate| {
        try std.testing.expectError(error.ConflictingPreviewOptions, Options.parse(&.{ "--preview-live", "--frame-rate", rate, "--fps", "60" }));
        try std.testing.expectError(error.ConflictingPreviewOptions, Options.parse(&.{ "--frame-rate", rate, "--preview-live" }));
    }
    try std.testing.expectEqual(@as(u32, 30), (try Options.parse(&.{ "--frame-rate", "30" })).fps);
    try std.testing.expectEqual(@as(u32, 60), (try Options.parse(&.{ "--preview-live", "--fps", "60" })).preview.?.fps);
}

test "live control requires a status descriptor and live Wayland" {
    const opts = try Options.parse(&.{ "--status-fd", "3", "--live-control", "--audio", "--output", "DP-2", "--joints", "teapot" });
    try std.testing.expect(opts.live_control and opts.status_fd == 3 and opts.audio_mode == .capture and opts.joints == .teapot);
    for ([_][]const []const u8{
        &.{"--live-control"},
        &.{ "--live-control", "--status-fd", "3", "--export-still-png", "300", "200" },
        &.{ "--preview-live", "--status-fd", "3", "--live-control" },
        &.{ "--render-frames", "300x200", "--status-fd", "3", "--live-control" },
    }) |args| try std.testing.expectError(error.ConflictingLiveControlOptions, Options.parse(args));
}

test "offline render validates dimensions, duration, frame rate and audio flags" {
    const opts = try Options.parse(&.{ "--fps", "240", "--audio-wav", "test.wav", "--duration", "0.01", "--raw-rgba", "--render-frames", "320x180" });
    const render = opts.render.?;
    try std.testing.expect(render.size.w == 320 and render.size.h == 180 and render.fps == 240 and render.duration == 0.01 and render.raw);
    try std.testing.expectEqual(3, try RenderOptions.frameCount(render.duration.?, render.fps));
    try std.testing.expectEqual(7, try RenderOptions.frameCount(0.14, 50));
    try std.testing.expectEqual(8, try RenderOptions.frameCount(0.14001, 50));
    try std.testing.expectEqualStrings("test.wav", render.wav.?);
    const defaults = (try Options.parse(&.{ "--render-frames", "1x16383" })).render.?;
    try std.testing.expect(defaults.fps == 30 and defaults.duration == null and defaults.wav == null and !defaults.raw);
    for ([_][]const u8{ "0x180", "320x0", "16384x1", "5X9", "5x9x2", "480", "x22", "8x" }) |size|
        try std.testing.expectError(error.InvalidSize, Options.parse(&.{ "--render-frames", size }));
    for ([_][]const u8{ "0", "241", "30.5" }) |fps|
        try std.testing.expectError(error.InvalidFps, Options.parse(&.{ "--render-frames", "1x1", "--fps", fps }));
    for ([_][]const u8{ "0", "-1", "nan", "inf", "1e25" }) |seconds|
        try std.testing.expectError(error.InvalidDuration, Options.parse(&.{ "--render-frames", "1x1", "--duration", seconds }));
    for ([_][]const []const u8{ &.{"--raw-rgba"}, &.{ "--duration", "1" }, &.{ "--audio-wav", "test.wav" } }) |args|
        try std.testing.expectError(error.RenderOptionsRequireRenderFrames, Options.parse(args));
    try std.testing.expectError(error.InvalidWavPath, Options.parse(&.{ "--render-frames", "1x1", "--audio-wav", "" }));
}

test "offline render rejects live, PNG and preview options in either argument order" {
    const mode = [_][]const u8{ "--render-frames", "1x1" };
    for ([_][]const []const u8{
        &.{"--audio"},                        &.{ "--status-fd", "3" },                       &.{ "--output", "DP-1" }, &.{"--screensaver"},
        &.{ "--export-still-png", "1", "1" }, &.{"--preview-live"},                           &.{ "--freeze-at", "1" }, &.{ "--frame-rate", "30" },
        &.{ "--frames", "1" },                &.{ "--test-beat", "--audio-wav", "test.wav" }, &.{"--beat-clock"},       &.{ "--beat-clock", "41925" },
    }) |other| {
        var args: [5][]const u8 = undefined;
        for ([_]bool{ false, true }) |other_first| {
            const first: []const []const u8 = if (other_first) other else &mode;
            const second: []const []const u8 = if (other_first) &mode else other;
            @memcpy(args[0..first.len], first);
            @memcpy(args[first.len..][0..second.len], second);
            try std.testing.expectError(error.ConflictingRenderOptions, Options.parse(args[0 .. first.len + second.len]));
        }
    }
}

test "CLI validates --joints crystal, --pipe-radius, --camera-speed, and --glow across all modes" {
    const defaults = try Options.parse(&.{});
    try std.testing.expect(defaults.joints == .classic and defaults.pipe_radius == 1.0 and defaults.camera_speed == 1.0 and !defaults.glow);

    for ([_][]const []const u8{
        &.{ "--joints", "crystal", "--pipe-radius", "0.5", "--camera-speed", "0.25", "--glow" },
        &.{ "--status-fd", "3", "--live-control", "--joints", "crystal", "--pipe-radius", "2.0", "--camera-speed", "4.0", "--glow" },
        &.{ "--preview-live", "--joints", "crystal", "--pipe-radius", "1.5", "--camera-speed", "2.5", "--glow", "--wireframe" },
        &.{ "--render-frames", "320x180", "--joints", "crystal", "--pipe-radius", "0.75", "--camera-speed", "3.0", "--glow" },
        &.{ "--export-still-png", "64", "64", "--joints", "crystal", "--pipe-radius", "1.25", "--camera-speed", "0.5", "--glow" },
    }) |args| {
        const o = try Options.parse(args);
        try std.testing.expect(o.joints == .crystal and o.glow);
        try std.testing.expect(o.pipe_radius >= 0.5 and o.pipe_radius <= 2.0);
        try std.testing.expect(o.camera_speed >= 0.25 and o.camera_speed <= 4.0);
    }

    try std.testing.expectError(error.MissingValue, Options.parse(&.{"--pipe-radius"}));
    try std.testing.expectError(error.MissingValue, Options.parse(&.{"--camera-speed"}));
    for ([_][]const u8{ "0.49", "2.01", "0", "-1", "nan", "inf", "-inf", "1e999", "1_0", "hi", "" }) |bad|
        try std.testing.expectError(error.InvalidPipeRadius, Options.parse(&.{ "--pipe-radius", bad }));
    for ([_][]const u8{ "0.24", "4.01", "0", "-0.5", "nan", "inf", "-inf", "1e999", "1_0", "hi", "" }) |bad|
        try std.testing.expectError(error.InvalidCameraSpeed, Options.parse(&.{ "--camera-speed", bad }));
}

test "CLI validates --joints gear, --pulse, and --list-themes across all modes" {
    const defaults = try Options.parse(&.{});
    try std.testing.expect(!defaults.list_themes and defaults.pulse == 0.0);

    const listed = try Options.parse(&.{"--list-themes"});
    try std.testing.expect(listed.list_themes);
    var lines = std.mem.tokenizeScalar(u8, theme_list, '\n');
    var count: usize = 0;
    for (std.enums.values(model.Theme)) |expected| {
        const name = lines.next() orelse return error.MissingThemeLine;
        try std.testing.expectEqualStrings(@tagName(expected), name);
        count += 1;
    }
    try std.testing.expectEqual(@as(usize, 16), count);
    try std.testing.expect(lines.next() == null);
    try std.testing.expectError(error.ConflictingListThemesOptions, Options.parse(&.{ "--list-themes", "--list-themes" }));
    for ([_][]const []const u8{
        &.{ "--theme", "tokyo" },
        &.{ "--joints", "gear" },
        &.{ "--seed", "7" },
        &.{"--no-msaa"},
        &.{"--wireframe"},
        &.{"--glow"},
        &.{ "--pulse", "1.0" },
        &.{ "--speed", "1.5" },
        &.{ "--camera", "orbit" },
        &.{ "--camera-speed", "2.0" },
        &.{ "--pipe-radius", "1.5" },
        &.{ "--pipe-count", "4" },
        &.{ "--finish", "matte" },
        &.{"--screensaver"},
        &.{ "--output", "DP-1" },
        &.{ "--frame-rate", "30" },
        &.{ "--freeze-at", "10" },
        &.{ "--export-still-png", "64", "64" },
        &.{"--preview-live"},
        &.{ "--render-frames", "64x64" },
        &.{ "--status-fd", "3" },
        &.{"--audio"},
        &.{"--test-beat"},
        &.{"--beat-clock"},
        &.{"--help"},
    }) |other| {
        var forward: [5][]const u8 = undefined;
        forward[0] = "--list-themes";
        @memcpy(forward[1..][0..other.len], other);
        try std.testing.expectError(error.ConflictingListThemesOptions, Options.parse(forward[0 .. 1 + other.len]));

        var reverse: [5][]const u8 = undefined;
        @memcpy(reverse[0..other.len], other);
        reverse[other.len] = "--list-themes";
        try std.testing.expectError(error.ConflictingListThemesOptions, Options.parse(reverse[0 .. other.len + 1]));
    }

    for ([_][]const []const u8{
        &.{ "--joints", "gear", "--theme", "catppuccin", "--pulse", "0" },
        &.{ "--status-fd", "3", "--live-control", "--joints", "gear", "--theme", "gruvbox", "--pulse", "1.2" },
        &.{ "--preview-live", "--joints", "gear", "--theme", "dracula", "--pulse", "2.0", "--glow" },
        &.{ "--render-frames", "320x180", "--joints", "gear", "--theme", "tokyo", "--pulse", "1.2", "--test-beat" },
        &.{ "--export-still-png", "64", "64", "--joints", "gear", "--theme", "rosepine", "--pulse", "0.75" },
    }) |args| {
        const o = try Options.parse(args);
        try std.testing.expectEqual(model.Joints.gear, o.joints);
        try std.testing.expect(o.pulse >= 0.0 and o.pulse <= 2.0);
    }

    try std.testing.expectError(error.MissingValue, Options.parse(&.{"--pulse"}));
    for ([_][]const u8{ "-0.01", "2.01", "-1", "nan", "inf", "-inf", "1e999", "1_0", "on", "" }) |bad|
        try std.testing.expectError(error.InvalidPulse, Options.parse(&.{ "--pulse", bad }));
}
