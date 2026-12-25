// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");
const Model = @import("model.zig").Model;
const geometry = @import("mesh.zig");
const Mesh = geometry.Mesh;
const Vertex = geometry.Vertex;
const alloc = std.heap.c_allocator;
const c = @cImport({
    @cDefine("GL_GLEXT_PROTOTYPES", "1");
    @cInclude("GL/glcorearb.h");
    @cInclude("EGL/egl.h");
    @cInclude("EGL/eglext.h");
    @cInclude("png.h");
});
pub const Surface = c.EGLSurface;
pub const Size = struct { w: i32, h: i32 };
pub const max_capture_axis = std.math.maxInt(u14);
const targets = [_]u32{ c.GL_ARRAY_BUFFER, c.GL_ELEMENT_ARRAY_BUFFER };
const GlowTargets = struct {
    msaa_fbo: u32 = 0,
    msaa_color: u32 = 0,
    depth: u32 = 0,
    fbos: [4]u32 = @splat(0),
    textures: [4]u32 = @splat(0),
    dims: [4]Size = @splat(.{ .w = 0, .h = 0 }),

    fn delete(t: *const GlowTargets) void {
        c.glDeleteFramebuffers(4, &t.fbos);
        c.glDeleteTextures(4, &t.textures);
        c.glDeleteFramebuffers(1, &t.msaa_fbo);
        c.glDeleteRenderbuffers(1, &t.msaa_color);
        c.glDeleteRenderbuffers(1, &t.depth);
    }
};
pub const Renderer = struct {
    display: c.EGLDisplay,
    config: c.EGLConfig,
    context: c.EGLContext,
    samples: i32 = 0,
    program: u32 = 0,
    vao: u32 = 0,
    bounds: i32 = -1,
    aspect: i32 = -1,
    resolution: i32 = -1,
    removal: i32 = -1,
    orbit: i32 = -1,
    elevation: i32 = -1,
    finish: i32 = -1,
    wireframe: i32 = -1,
    glow: i32 = -1,
    pulse: i32 = -1,
    pulse_phase: i32 = -1,
    energy: i32 = -1,
    kick: i32 = -1,
    buffers: [2]u32 = undefined,
    geometry_revision: ?u64 = null,
    glow_program: u32 = 0,
    glow_vao: u32 = 0,
    glow_stage: i32 = -1,
    glow_texel: i32 = -1,
    glow_near_texel: i32 = -1,
    glow_mid_texel: i32 = -1,
    glow_far_texel: i32 = -1,
    glow_wireframe: i32 = -1,
    // Outputs may have different sizes. Keep one set per surface so each
    // output switch doesn't reallocate every texture and renderbuffer.
    glow_targets: std.AutoHashMapUnmanaged(Surface, GlowTargets) = .empty,

    pub fn init(native: ?*anyopaque, msaa: bool) !Renderer {
        const platform: u32 = if (native == null) c.EGL_PLATFORM_SURFACELESS_MESA else c.EGL_PLATFORM_WAYLAND_KHR;
        const d = c.eglGetPlatformDisplay(platform, native, null) orelse return error.NoEglDisplay;
        if (c.eglInitialize(d, null, null) == 0) return error.EglInit;
        errdefer _ = c.eglTerminate(d);
        if (c.eglBindAPI(c.EGL_OPENGL_API) == 0) return error.NoGL;
        const surface: i32 = if (native == null) c.EGL_PBUFFER_BIT else c.EGL_WINDOW_BIT;
        const cfg = try chooseConfig(d, surface, if (msaa) 4 else 0);
        const ctx = c.eglCreateContext(d, cfg, null, &[_]i32{ c.EGL_CONTEXT_MAJOR_VERSION, 3, c.EGL_CONTEXT_MINOR_VERSION, 3, c.EGL_CONTEXT_OPENGL_PROFILE_MASK, c.EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT, c.EGL_NONE }) orelse return error.NoCoreContext;
        return .{ .display = d, .config = cfg, .context = ctx };
    }
    fn chooseConfig(d: c.EGLDisplay, surface: i32, samples: i32) !c.EGLConfig {
        const attrs = [_]i32{ c.EGL_SURFACE_TYPE, surface, c.EGL_RENDERABLE_TYPE, c.EGL_OPENGL_BIT, c.EGL_RED_SIZE, 8, c.EGL_GREEN_SIZE, 8, c.EGL_BLUE_SIZE, 8, c.EGL_DEPTH_SIZE, 24, c.EGL_SAMPLES, samples, c.EGL_NONE };
        var count: i32 = 0;
        if (c.eglChooseConfig(d, &attrs, null, 0, &count) == 0 or count <= 0) return error.NoEglConfig;
        const configs = try std.heap.c_allocator.alloc(c.EGLConfig, @intCast(count));
        defer std.heap.c_allocator.free(configs);
        if (c.eglChooseConfig(d, &attrs, configs.ptr, count, &count) == 0) return error.NoEglConfig;
        // EGL_SAMPLES is a lower bound, including when zero was requested.
        for (configs[0..@intCast(count)]) |cfg| {
            var actual: i32 = -1;
            if (c.eglGetConfigAttrib(d, cfg, c.EGL_SAMPLES, &actual) != 0 and actual == samples) return cfg;
        }
        return error.NoEglConfig;
    }
    pub fn deinit(r: *Renderer) void {
        r.glow_targets.deinit(alloc);
        _ = c.eglMakeCurrent(r.display, null, null, null);
        // All GL names belong exclusively to this context.
        _ = c.eglDestroyContext(r.display, r.context);
        _ = c.eglTerminate(r.display);
    }
    pub fn window(r: *Renderer, native: *anyopaque) !Surface {
        return c.eglCreatePlatformWindowSurface(r.display, r.config, native, null) orelse error.WindowSurface;
    }
    pub fn release(r: *Renderer, s: Surface) void {
        if (r.glow_targets.fetchRemove(s)) |entry| {
            if (c.eglGetCurrentContext() == r.context or c.eglMakeCurrent(r.display, s, s, r.context) != 0) {
                entry.value.delete();
            }
        }
        if (c.eglGetCurrentSurface(c.EGL_DRAW) == s) _ = c.eglMakeCurrent(r.display, null, null, null);
        _ = c.eglDestroySurface(r.display, s);
    }
    fn attach(program: u32, kind: u32, src: [*:0]const u8) !void {
        const shader = c.glCreateShader(kind);
        defer c.glDeleteShader(shader);
        c.glShaderSource(shader, 1, @ptrCast(&src), null);
        c.glCompileShader(shader);
        var ok: i32 = 0;
        c.glGetShaderiv(shader, c.GL_COMPILE_STATUS, &ok);
        if (ok == 0) {
            var log: [2048]u8 = undefined;
            var n: i32 = 0;
            c.glGetShaderInfoLog(shader, log.len, &n, &log);
            std.log.err("{s}", .{log[0..@intCast(n)]});
            return error.ShaderCompile;
        }
        c.glAttachShader(program, shader);
    }
    fn setup(r: *Renderer) !void {
        c.glGetIntegerv(c.GL_SAMPLES, &r.samples);
        std.log.info("OpenGL {s}, {s}, samples={d}", .{ c.glGetString(c.GL_VERSION), c.glGetString(c.GL_RENDERER), r.samples });
        r.program = c.glCreateProgram();
        try attach(r.program, c.GL_VERTEX_SHADER, @embedFile("vertex.glsl"));
        try attach(r.program, c.GL_FRAGMENT_SHADER, @embedFile("fragment.glsl"));
        c.glLinkProgram(r.program);
        var ok: i32 = 0;
        c.glGetProgramiv(r.program, c.GL_LINK_STATUS, &ok);
        if (ok == 0) return error.ShaderLink;
        c.glUseProgram(r.program);
        const bounds = @import("model.zig").bounds;
        r.bounds = c.glGetUniformLocation(r.program, "bounds");
        c.glUniform3f(r.bounds, bounds[0], bounds[1], bounds[2]);
        r.aspect = c.glGetUniformLocation(r.program, "aspect");
        r.resolution = c.glGetUniformLocation(r.program, "resolution");
        r.removal = c.glGetUniformLocation(r.program, "removal");
        r.orbit = c.glGetUniformLocation(r.program, "orbit");
        r.elevation = c.glGetUniformLocation(r.program, "elevation");
        r.finish = c.glGetUniformLocation(r.program, "finishMode");
        r.wireframe = c.glGetUniformLocation(r.program, "wireframeMode");
        r.glow = c.glGetUniformLocation(r.program, "glowMode");
        r.pulse = c.glGetUniformLocation(r.program, "uPulse");
        r.pulse_phase = c.glGetUniformLocation(r.program, "uPulsePhase");
        r.energy = c.glGetUniformLocation(r.program, "uAudioEnergy");
        r.kick = c.glGetUniformLocation(r.program, "uAudioKick");
        c.glGenVertexArrays(1, &r.vao);
        c.glBindVertexArray(r.vao);
        c.glGenBuffers(2, &r.buffers);
        for (targets, r.buffers) |target, id| c.glBindBuffer(target, id);
        inline for (.{ "position", "normal", "color", "finish", "along" }, 0..) |field, i| {
            c.glEnableVertexAttribArray(i);
            c.glVertexAttribPointer(i, @sizeOf(@FieldType(Vertex, field)) / @sizeOf(f32), c.GL_FLOAT, c.GL_FALSE, @sizeOf(Vertex), @ptrFromInt(@offsetOf(Vertex, field)));
        }
        c.glEnable(c.GL_DEPTH_TEST);
        c.glEnable(c.GL_CULL_FACE);
        c.glClearColor(0, 0, 0, 1);
    }
    fn ensureGlow(r: *Renderer, surface: Surface, size: Size) !*const GlowTargets {
        if (r.glow_program == 0) {
            const prog = c.glCreateProgram();
            errdefer c.glDeleteProgram(prog);
            try attach(prog, c.GL_VERTEX_SHADER, @embedFile("glow_vertex.glsl"));
            try attach(prog, c.GL_FRAGMENT_SHADER, @embedFile("glow_fragment.glsl"));
            c.glLinkProgram(prog);
            var ok: i32 = 0;
            c.glGetProgramiv(prog, c.GL_LINK_STATUS, &ok);
            if (ok == 0) return error.ShaderLink;
            r.glow_program = prog;
            c.glUseProgram(prog);
            c.glUniform1i(c.glGetUniformLocation(prog, "source"), 0);
            c.glUniform1i(c.glGetUniformLocation(prog, "bloomNear"), 1);
            c.glUniform1i(c.glGetUniformLocation(prog, "bloomMid"), 2);
            c.glUniform1i(c.glGetUniformLocation(prog, "bloomFar"), 3);
            r.glow_stage = c.glGetUniformLocation(prog, "stage");
            r.glow_texel = c.glGetUniformLocation(prog, "texel");
            r.glow_near_texel = c.glGetUniformLocation(prog, "nearTexel");
            r.glow_mid_texel = c.glGetUniformLocation(prog, "midTexel");
            r.glow_far_texel = c.glGetUniformLocation(prog, "farTexel");
            r.glow_wireframe = c.glGetUniformLocation(prog, "wireframeMode");
            c.glGenVertexArrays(1, &r.glow_vao);
        }
        const entry = try r.glow_targets.getOrPut(alloc, surface);
        const t = entry.value_ptr;
        if (!entry.found_existing) {
            t.* = .{};
            c.glGenFramebuffers(4, &t.fbos);
            c.glGenTextures(4, &t.textures);
            c.glGenRenderbuffers(1, &t.depth);
            if (r.samples > 0) {
                c.glGenFramebuffers(1, &t.msaa_fbo);
                c.glGenRenderbuffers(1, &t.msaa_color);
            }
            for (t.textures) |tex| {
                c.glBindTexture(c.GL_TEXTURE_2D, tex);
                c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MIN_FILTER, c.GL_LINEAR);
                c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_MAG_FILTER, c.GL_LINEAR);
                c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_S, c.GL_CLAMP_TO_EDGE);
                c.glTexParameteri(c.GL_TEXTURE_2D, c.GL_TEXTURE_WRAP_T, c.GL_CLAMP_TO_EDGE);
            }
        }
        if (t.dims[0].w == size.w and t.dims[0].h == size.h) return t;
        var dims: [4]Size = undefined;
        dims[0] = size;
        for (1..4) |i| dims[i] = .{ .w = @max(1, (dims[i - 1].w + 1) >> 1), .h = @max(1, (dims[i - 1].h + 1) >> 1) };
        for (0..4) |i| {
            c.glBindTexture(c.GL_TEXTURE_2D, t.textures[i]);
            c.glTexImage2D(c.GL_TEXTURE_2D, 0, c.GL_RGBA8, dims[i].w, dims[i].h, 0, c.GL_RGBA, c.GL_UNSIGNED_BYTE, null);
            c.glBindFramebuffer(c.GL_FRAMEBUFFER, t.fbos[i]);
            c.glFramebufferTexture2D(c.GL_FRAMEBUFFER, c.GL_COLOR_ATTACHMENT0, c.GL_TEXTURE_2D, t.textures[i], 0);
            if (i != 0 or r.samples > 0) {
                if (c.glCheckFramebufferStatus(c.GL_FRAMEBUFFER) != c.GL_FRAMEBUFFER_COMPLETE) return error.GlowFramebuffer;
            }
        }
        if (r.samples > 0) {
            c.glBindFramebuffer(c.GL_FRAMEBUFFER, t.msaa_fbo);
            c.glBindRenderbuffer(c.GL_RENDERBUFFER, t.msaa_color);
            c.glRenderbufferStorageMultisample(c.GL_RENDERBUFFER, r.samples, c.GL_RGBA8, size.w, size.h);
            c.glFramebufferRenderbuffer(c.GL_FRAMEBUFFER, c.GL_COLOR_ATTACHMENT0, c.GL_RENDERBUFFER, t.msaa_color);
            c.glBindRenderbuffer(c.GL_RENDERBUFFER, t.depth);
            c.glRenderbufferStorageMultisample(c.GL_RENDERBUFFER, r.samples, c.GL_DEPTH_COMPONENT24, size.w, size.h);
            c.glFramebufferRenderbuffer(c.GL_FRAMEBUFFER, c.GL_DEPTH_ATTACHMENT, c.GL_RENDERBUFFER, t.depth);
            if (c.glCheckFramebufferStatus(c.GL_FRAMEBUFFER) != c.GL_FRAMEBUFFER_COMPLETE) return error.GlowFramebuffer;
        } else {
            c.glBindFramebuffer(c.GL_FRAMEBUFFER, t.fbos[0]);
            c.glBindRenderbuffer(c.GL_RENDERBUFFER, t.depth);
            c.glRenderbufferStorage(c.GL_RENDERBUFFER, c.GL_DEPTH_COMPONENT24, size.w, size.h);
            c.glFramebufferRenderbuffer(c.GL_FRAMEBUFFER, c.GL_DEPTH_ATTACHMENT, c.GL_RENDERBUFFER, t.depth);
            if (c.glCheckFramebufferStatus(c.GL_FRAMEBUFFER) != c.GL_FRAMEBUFFER_COMPLETE) return error.GlowFramebuffer;
        }
        t.dims = dims;
        c.glBindRenderbuffer(c.GL_RENDERBUFFER, 0);
        c.glBindTexture(c.GL_TEXTURE_2D, 0);
        return t;
    }
    pub fn draw(r: *Renderer, s: Surface, size: Size, m: *Mesh, sim: *const Model, present: bool) !void {
        if (c.eglMakeCurrent(r.display, s, s, r.context) == 0) return error.MakeCurrent;
        // Frame callbacks and the shared poll deadline already pace presentation.
        if (present) _ = c.eglSwapInterval(r.display, 0);
        try r.drawCurrent(s, size, m, sim);
        if (present and c.eglSwapBuffers(r.display, s) == 0) return error.Swap;
    }
    fn drawCurrent(r: *Renderer, surface: Surface, size: Size, m: *Mesh, sim: *const Model) !void {
        if (r.program == 0) try r.setup();
        const glow = if (sim.glow) try r.ensureGlow(surface, size) else null;
        c.glBindFramebuffer(c.GL_FRAMEBUFFER, if (glow) |t| if (r.samples > 0) t.msaa_fbo else t.fbos[0] else 0);
        c.glUseProgram(r.program);
        c.glBindVertexArray(r.vao);
        const dirty = try m.update(std.heap.c_allocator, sim);
        if (r.geometry_revision != sim.geometry_revision) {
            for (targets, Mesh.capacity(sim), m.bytes()) |target, cap, b| {
                c.glBufferData(target, @intCast(cap), null, c.GL_DYNAMIC_DRAW);
                c.glBufferSubData(target, 0, @intCast(b.len), b.ptr);
            }
            r.geometry_revision = sim.geometry_revision;
        } else {
            for (targets, dirty) |target, d| {
                if (d.data.len != 0) c.glBufferSubData(target, @intCast(d.offset), @intCast(d.data.len), d.data.ptr);
            }
        }
        const w: f32 = @floatFromInt(size.w);
        const h: f32 = @floatFromInt(size.h);
        c.glViewport(0, 0, size.w, size.h);
        c.glClear(c.GL_COLOR_BUFFER_BIT | c.GL_DEPTH_BUFFER_BIT);
        const proj_bounds = sim.projectionBounds();
        c.glUniform3f(r.bounds, proj_bounds[0], proj_bounds[1], proj_bounds[2]);
        c.glUniform1f(r.aspect, w / h);
        c.glUniform2f(r.resolution, w, h);
        c.glUniform1f(r.removal, @as(f32, @floatFromInt(sim.clear)) / 81);
        const yaw, const pitch = sim.cameraAngles();
        c.glUniform2f(r.orbit, @floatCast(@cos(yaw)), @floatCast(@sin(yaw)));
        c.glUniform2f(r.elevation, @floatCast(@cos(pitch)), @floatCast(@sin(pitch)));
        c.glUniform1i(r.finish, @intFromEnum(sim.finish));
        c.glUniform1i(r.wireframe, @intFromBool(sim.wireframe));
        c.glUniform1i(r.glow, @intFromBool(sim.glow));
        c.glUniform1f(r.pulse, sim.pulse);
        c.glUniform1f(r.pulse_phase, @floatCast(sim.pulse_phase));
        c.glUniform1f(r.energy, sim.reaction.energy);
        c.glUniform1f(r.kick, sim.reaction.kick);
        c.glPolygonMode(c.GL_FRONT_AND_BACK, if (sim.wireframe) c.GL_LINE else c.GL_FILL);
        c.glDrawElements(c.GL_TRIANGLES, @intCast(m.indices.items.len), c.GL_UNSIGNED_INT, null);
        if (glow) |t| {
            c.glPolygonMode(c.GL_FRONT_AND_BACK, c.GL_FILL);
            if (r.samples > 0) {
                c.glBindFramebuffer(c.GL_READ_FRAMEBUFFER, t.msaa_fbo);
                c.glBindFramebuffer(c.GL_DRAW_FRAMEBUFFER, t.fbos[0]);
                c.glBlitFramebuffer(0, 0, size.w, size.h, 0, 0, size.w, size.h, c.GL_COLOR_BUFFER_BIT, c.GL_NEAREST);
            }
            c.glDisable(c.GL_DEPTH_TEST);
            c.glUseProgram(r.glow_program);
            c.glBindVertexArray(r.glow_vao);
            c.glUniform1i(r.glow_wireframe, @intFromBool(sim.wireframe));
            c.glActiveTexture(c.GL_TEXTURE0);
            for (1..4) |level| {
                const src = t.dims[level - 1];
                const dst = t.dims[level];
                c.glBindFramebuffer(c.GL_FRAMEBUFFER, t.fbos[level]);
                c.glViewport(0, 0, dst.w, dst.h);
                c.glBindTexture(c.GL_TEXTURE_2D, t.textures[level - 1]);
                c.glUniform1i(r.glow_stage, if (level == 1) 0 else 1);
                c.glUniform2f(r.glow_texel, 1.0 / @as(f32, @floatFromInt(src.w)), 1.0 / @as(f32, @floatFromInt(src.h)));
                c.glDrawArrays(c.GL_TRIANGLES, 0, 3);
            }
            c.glBindFramebuffer(c.GL_FRAMEBUFFER, 0);
            c.glViewport(0, 0, size.w, size.h);
            inline for (.{ c.GL_TEXTURE0, c.GL_TEXTURE1, c.GL_TEXTURE2, c.GL_TEXTURE3 }, 0..) |unit_id, idx| {
                c.glActiveTexture(unit_id);
                c.glBindTexture(c.GL_TEXTURE_2D, t.textures[idx]);
            }
            c.glUniform1i(r.glow_stage, 2);
            c.glUniform2f(r.glow_near_texel, 1.0 / @as(f32, @floatFromInt(t.dims[1].w)), 1.0 / @as(f32, @floatFromInt(t.dims[1].h)));
            c.glUniform2f(r.glow_mid_texel, 1.0 / @as(f32, @floatFromInt(t.dims[2].w)), 1.0 / @as(f32, @floatFromInt(t.dims[2].h)));
            c.glUniform2f(r.glow_far_texel, 1.0 / @as(f32, @floatFromInt(t.dims[3].w)), 1.0 / @as(f32, @floatFromInt(t.dims[3].h)));
            c.glDrawArrays(c.GL_TRIANGLES, 0, 3);
            inline for (.{ c.GL_TEXTURE3, c.GL_TEXTURE2, c.GL_TEXTURE1, c.GL_TEXTURE0 }) |unit_id| {
                c.glActiveTexture(unit_id);
                c.glBindTexture(c.GL_TEXTURE_2D, 0);
            }
            c.glEnable(c.GL_DEPTH_TEST);
            c.glBindVertexArray(r.vao);
            c.glUseProgram(r.program);
        }
        if (c.glGetError() != c.GL_NO_ERROR) return error.GLDraw;
    }
};

pub const Capture = struct {
    renderer: *Renderer,
    surface: Surface,
    size: Size,
    pixels: []u8,

    pub fn init(r: *Renderer, size: Size) !Capture {
        const s = c.eglCreatePbufferSurface(r.display, r.config, &[_]i32{ c.EGL_WIDTH, size.w, c.EGL_HEIGHT, size.h, c.EGL_NONE }) orelse return error.Pbuffer;
        errdefer r.release(s);
        var w: i32 = 0;
        var h: i32 = 0;
        if (c.eglQuerySurface(r.display, s, c.EGL_WIDTH, &w) == 0 or c.eglQuerySurface(r.display, s, c.EGL_HEIGHT, &h) == 0 or w != size.w or h != size.h) return error.Pbuffer;
        if (c.eglMakeCurrent(r.display, s, s, r.context) == 0) return error.MakeCurrent;
        return .{ .renderer = r, .surface = s, .size = size, .pixels = try alloc.alloc(u8, @intCast(size.w * size.h * 4)) };
    }

    pub fn deinit(capture: *Capture) void {
        alloc.free(capture.pixels);
        capture.renderer.release(capture.surface);
    }

    // OpenGL reads from the lower left; both consumers use top-to-bottom RGBA8.
    pub fn read(capture: *Capture, m: *Mesh, sim: *const Model) ![]const u8 {
        const size = capture.size;
        try capture.renderer.drawCurrent(capture.surface, size, m, sim);
        c.glReadPixels(0, 0, size.w, size.h, c.GL_RGBA, c.GL_UNSIGNED_BYTE, capture.pixels.ptr);
        if (c.glGetError() != 0) return error.ReadPixels;
        var scratch: [max_capture_axis * 4]u8 = undefined;
        const stride: usize = @intCast(size.w * 4);
        const height: usize = @intCast(size.h);
        for (0..height / 2) |y| {
            const a = capture.pixels[y * stride ..][0..stride];
            const b = capture.pixels[(height - 1 - y) * stride ..][0..stride];
            @memcpy(scratch[0..stride], a);
            @memcpy(a, b);
            @memcpy(b, scratch[0..stride]);
        }
        return capture.pixels;
    }

    pub fn exportPng(capture: *Capture, m: *Mesh, sim: *const Model) !void {
        const pixels = try capture.read(m, sim);
        var image = std.mem.zeroes(c.png_image);
        image.version = c.PNG_IMAGE_VERSION;
        image.width = @intCast(capture.size.w);
        image.height = @intCast(capture.size.h);
        image.format = c.PNG_FORMAT_RGBA;
        defer c.png_image_free(&image);
        if (c.png_image_write_to_stdio(&image, c.stdout, 0, pixels.ptr, capture.size.w * 4, null) == 0 or c.fflush(c.stdout) != 0) return error.WritePng;
    }
};
