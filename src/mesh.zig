// SPDX-License-Identifier: GPL-3.0-only
const std = @import("std");
const model = @import("model.zig");
const Vec = model.Vec;
const pi = std.math.pi;
pub const Vertex = extern struct { position: [3]f32, normal: [3]f32, color: [3]f32, finish: [2]f32, along: f32 };
fn scale(v: Vec, k: f32) Vec {
    return v * @as(Vec, @splat(k));
}
fn cross(a: Vec, b: Vec) Vec {
    return .{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
}
fn fraction(i: usize, n: usize) f32 {
    return @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(n));
}
fn unit(v: Vec) Vec {
    return scale(v, 1 / @sqrt(@reduce(.Add, v * v)));
}

// Utah silhouette: foot, rounded belly, flared lid and its finial, in one lathe.
// Three windows in the lathe meet the two handle ends and the spout. Joining
// their edges rather than overlapping solids gives one closed, orientable shell.
const profile = [_][2]f32{ // radius, height (bottom to top)
    .{ 0.78, -1.21 }, .{ 0.98, -1.18 }, .{ 1.19, -1.00 },
    .{ 1.51, -0.56 }, .{ 1.61, -0.12 }, .{ 1.62, 0.12 },
    .{ 1.55, 0.34 },  .{ 1.44, 0.58 },  .{ 1.16, 0.80 },
    .{ 1.09, 0.86 },  .{ 1.19, 0.89 },  .{ 1.18, 0.99 },
    .{ 0.98, 1.09 },  .{ 0.68, 1.24 },  .{ 0.34, 1.30 },
    .{ 0.17, 1.34 },  .{ 0.25, 1.43 },  .{ 0.27, 1.53 },
    .{ 0.19, 1.62 },  .{ 0.09, 1.65 },
};
const lathe_sides = 24;
const sweep_sides = 12;
const handle_rows = 13;
const spout_rows = 15;
const windows = [_]struct { row: usize, col: usize }{
    .{ .row = 2, .col = 0 }, .{ .row = 2, .col = 12 }, .{ .row = 6, .col = 12 },
};
const teapot_vertices = profile.len * lathe_sides + 2 - windows.len * 3 + (handle_rows + spout_rows) * sweep_sides + 1;
const teapot_indices = profile.len * lathe_sides * 6 - windows.len * 8 * 6 + (handle_rows + 1 + spout_rows) * sweep_sides * 6 + sweep_sides * 3;
const crystal_sides = 8;
const crystal_vertices = crystal_sides * (3 + 4 + 3);
const crystal_indices = crystal_sides * (3 + 6 + 3);
const gear_teeth = 12;
const gear_perimeter = gear_teeth * 4;
const gear_vertices = gear_teeth * (18 + 4 * 4 + 18);
const gear_indices = gear_teeth * (24 + 4 * 6 + 24);

fn colOffset(col: usize, delta: i32) usize {
    return @intCast(@mod(@as(i32, @intCast(col)) + delta, lathe_sides));
}

pub const Range = struct { offset: usize, data: []const u8 };
pub const Mesh = struct {
    vertices: std.ArrayList(Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,
    revision: u64 = 0,
    built: usize = 0,
    material: model.Material = undefined,
    along: f32 = 0,
    flow: Vec = @splat(0),
    anchor: Vec = @splat(0),

    fn vertexAlong(m: *const Mesh, pos: Vec) f32 {
        return m.along + @reduce(.Add, (pos - m.anchor) * m.flow);
    }

    pub fn deinit(m: *Mesh, alloc: std.mem.Allocator) void {
        m.vertices.deinit(alloc);
        m.indices.deinit(alloc);
    }
    pub fn bytes(m: *const Mesh) [2][]const u8 {
        return .{ std.mem.sliceAsBytes(m.vertices.items), std.mem.sliceAsBytes(m.indices.items) };
    }
    // Size GPU storage once for the plan. No vertex generation or uploads here.
    pub fn capacity(sim: *const model.Model) [2]usize {
        var v: usize = 0;
        var i: usize = 0;
        for (sim.events[0..sim.len]) |e| {
            if (e.kind != .start) {
                v += 16;
                i += 48;
            }
            switch (e.kind) {
                .tube => {},
                .elbow => {
                    v += 40;
                    i += 192;
                },
                .start, .ball, .end => {
                    v += 144;
                    i += 768;
                },
                .pot => {
                    v += 3 * 144 + 2 * 104;
                    i += 3 * 768 + 2 * 576;
                },
                .teapot => {
                    v += teapot_vertices;
                    i += teapot_indices;
                },
                .crystal => {
                    v += crystal_vertices;
                    i += crystal_indices;
                },
                .gear => {
                    v += gear_vertices;
                    i += gear_indices;
                },
            }
        }
        return .{ v * @sizeOf(Vertex), i * @sizeOf(u32) };
    }
    pub fn update(m: *Mesh, alloc: std.mem.Allocator, sim: *const model.Model) ![2]Range {
        if (m.revision != sim.geometry_revision) {
            m.vertices.clearRetainingCapacity();
            m.indices.clearRetainingCapacity();
            m.revision = sim.geometry_revision;
            m.built = 0;
        }
        const offsets = [2]usize{ m.bytes()[0].len, m.bytes()[1].len };
        while (m.built < sim.cursor) : (m.built += 1) {
            // Reserve the largest possible event (tube plus a teapot) atomically.
            try m.vertices.ensureUnusedCapacity(alloc, 16 + @max(gear_vertices, @max(teapot_vertices, 3 * 144 + 2 * 104)));
            try m.indices.ensureUnusedCapacity(alloc, 48 + @max(gear_indices, @max(teapot_indices, 3 * 768 + 2 * 576)));
            m.append(sim.events[m.built], sim.fitting(), sim.pipe_radius);
        }
        var ranges: [2]Range = undefined;
        for (&ranges, offsets, m.bytes()) |*r, o, b| r.* = .{ .offset = o, .data = b[o..] };
        return ranges;
    }
    // Join this ring to the previous ring with two triangles per side.
    fn ring(m: *Mesh, row: usize, sides: u32, center: Vec, u: Vec, v: Vec, radius: f32, latitude: f32, vertical: f32) void {
        const base: u32 = @intCast(m.vertices.items.len);
        for (0..sides) |j| {
            const angle = fraction(j, sides) * 2 * pi;
            var normal = scale(scale(u, @cos(angle)) + scale(v, @sin(angle)), @cos(latitude));
            normal[1] += @sin(latitude) / vertical;
            var p = center + scale(normal, radius);
            p[1] = center[1] + radius * normal[1] * vertical * vertical;
            m.vertices.appendAssumeCapacity(.{ .position = p, .normal = normal, .color = m.material.color, .finish = .{ m.material.metallic, m.material.roughness }, .along = m.vertexAlong(p) });
            if (row != 0) {
                const x = base + @as(u32, @intCast(j));
                const y = base + @as(u32, @intCast((j + 1) % sides));
                m.indices.appendSliceAssumeCapacity(&.{ x - sides, y - sides, x, x, y - sides, y });
            }
        }
    }
    fn sphere(m: *Mesh, p: Vec, r: f32, h: f32) void {
        for (0..9) |i| {
            m.ring(i, 16, p, .{ 1, 0, 0 }, .{ 0, 0, -1 }, r, (fraction(i, 8) - 0.5) * pi, h);
        }
    }
    fn pot(m: *Mesh, p: Vec, r: f32) void {
        m.sphere(p, 1.55 * r, 0.8);
        m.sphere(p + Vec{ 0, 1.08 * r, 0 }, 1 * r, 0.28);
        m.sphere(p + Vec{ 0, 1.43 * r, 0 }, 0.28 * r, 1);
        for ([_]bool{ true, false }) |handle| {
            for (0..13) |i| {
                const t = fraction(i, 12);
                const a = (t - 0.5) * pi;
                const q: Vec = if (handle) .{ -1 - 1.3 * @cos(a), 0.85 * @sin(a), 0 } else .{ 1 + 1.6 * t, 1.6 * t * t - 0.35, 0 };
                const dx = if (handle) 1.3 * @sin(a) else 1.6;
                const dy = if (handle) 0.85 * @cos(a) else 3.2 * t;
                m.ring(i, 8, p + scale(q, r), scale(.{ -dy, dx, 0 }, 1 / @sqrt(dx * dx + dy * dy)), .{ 0, 0, 1 }, (if (handle) 0.22 else 0.58 - 0.32 * t) * r, 0, 1);
            }
        }
    }
    fn point(m: *Mesh, p: Vec) u32 {
        const index: u32 = @intCast(m.vertices.items.len);
        m.vertices.appendAssumeCapacity(.{ .position = p, .normal = @splat(0), .color = m.material.color, .finish = .{ m.material.metallic, m.material.roughness }, .along = m.along });
        return index;
    }
    fn stitch(m: *Mesh, a: []const u32, b: []const u32) void {
        for (a, b, 0..) |x, y, j| {
            const k = (j + 1) % a.len;
            m.indices.appendSliceAssumeCapacity(&.{ x, a[k], y, y, a[k], b[k] });
        }
    }
    fn seal(m: *Mesh, ring_ids: []const u32, pole: u32, top: bool) void {
        for (ring_ids, 0..) |x, j| {
            const y = ring_ids[(j + 1) % ring_ids.len];
            m.indices.appendSliceAssumeCapacity(if (top) &.{ x, y, pole } else &.{ pole, y, x });
        }
    }
    fn sweepRing(m: *Mesh, center: Vec, u: Vec, v: Vec, radius: f32) [sweep_sides]u32 {
        var ids: [sweep_sides]u32 = undefined;
        for (&ids, 0..) |*id, j| {
            const angle = fraction(j, sweep_sides) * 2 * pi;
            id.* = m.point(center + scale(scale(u, @cos(angle)) + scale(v, @sin(angle)), radius));
        }
        return ids;
    }
    fn teapot(m: *Mesh, p: Vec, d: Vec, next: Vec, r: f32) void {
        const first_vertex = m.vertices.items.len;
        const first_index = m.indices.items.len;
        var rings: [profile.len][lathe_sides]u32 = undefined;
        for (&rings, profile, 0..) |*row, rh, i| {
            for (row, 0..) |*id, j| {
                for (windows) |hole| {
                    const col = (j + lathe_sides + 2 - hole.col) % lathe_sides;
                    if (i == hole.row + 1 and col >= 1 and col <= 3) break;
                } else {
                    const angle = fraction(j, lathe_sides) * 2 * pi;
                    id.* = m.point(.{ rh[0] * @cos(angle), rh[1], -rh[0] * @sin(angle) });
                }
            }
        }
        m.seal(&rings[0], m.point(.{ 0, -1.21, 0 }), false);
        for (1..profile.len) |i| {
            for (0..lathe_sides) |j| {
                for (windows) |hole| {
                    if ((i == hole.row + 1 or i == hole.row + 2) and (j + lathe_sides + 2 - hole.col) % lathe_sides < 4) break;
                } else {
                    const k = (j + 1) % lathe_sides;
                    m.indices.appendSliceAssumeCapacity(&.{ rings[i - 1][j], rings[i - 1][k], rings[i][j], rings[i][j], rings[i - 1][k], rings[i][k] });
                }
            }
        }
        m.seal(&rings[profile.len - 1], m.point(.{ 0, 1.66, 0 }), true);

        var seams: [windows.len][sweep_sides]u32 = undefined;
        const cols = [sweep_sides]i32{ 0, -1, -2, -2, -2, -1, 0, 1, 2, 2, 2, 1 };
        const rows = [sweep_sides]usize{ 2, 2, 2, 1, 0, 0, 0, 0, 0, 1, 2, 2 };
        for (&seams, windows, 0..) |*seam, hole, i| {
            for (seam, rows, cols) |*id, row, col| {
                id.* = rings[hole.row + if (i == 1) 2 - row else row][colOffset(hole.col, col)];
            }
        }
        var prev = seams[2];
        for (0..handle_rows) |i| {
            // Let the upper join taper toward the handle rather than folding
            // its inside edge back below the bottom of the body's window.
            const t = 0.14 + 0.765 * fraction(i, handle_rows - 1);
            const a = t * pi;
            const q: Vec = .{ -1.33 - 1.12 * @sin(a), 0.68 * @cos(a), 0 };
            const u = unit(.{ -0.68 * @sin(a), 1.12 * @cos(a), 0 });
            const row = m.sweepRing(q, u, .{ 0, 0, -1 }, 0.22 + 0.025 * @cos(a));
            m.stitch(&prev, &row);
            prev = row;
        }
        m.stitch(&prev, &seams[1]);

        prev = seams[0];
        var q: Vec = undefined;
        var u: Vec = undefined;
        for (0..spout_rows - 2) |i| {
            // Start clear of the belly and ease into the bend. A tight bend
            // at the widest ring would fold the inner surface of the spout.
            const t = fraction(i, spout_rows - 3);
            q = .{ 1.80 + 0.84 * t + 0.16 * t * t, -0.52 + 0.17 * t + 0.72 * t * t * (1 + t), 0 };
            u = unit(.{ -0.17 - 1.44 * t - 2.16 * t * t, 0.84 + 0.32 * t, 0 });
            const row = m.sweepRing(q, u, .{ 0, 0, 1 }, 0.44 - 0.26 * t + 0.07 * t * t * t * t);
            m.stitch(&prev, &row);
            prev = row;
        }
        const forward: Vec = .{ u[1], -u[0], 0 };
        for ([_]f32{ 0.155, 0.128 }, [_]f32{ 0.02, -0.16 }) |radius, offset| {
            const row = m.sweepRing(q + scale(forward, offset), u, .{ 0, 0, 1 }, radius);
            m.stitch(&prev, &row);
            prev = row;
        }
        m.seal(&prev, m.point(q - scale(forward, 0.17)), true);

        // Angle-weighted vertex normals keep the lid, joins and recessed lip
        // smooth without biasing normals toward larger neighboring triangles.
        var faces = std.mem.window(u32, m.indices.items[first_index..], 3, 3);
        while (faces.next()) |tri| {
            const verts = m.vertices.items;
            const a: Vec = verts[tri[0]].position;
            const b: Vec = verts[tri[1]].position;
            const c: Vec = verts[tri[2]].position;
            const n = unit(cross(b - a, c - a));
            const es = [3]Vec{ unit(b - a), unit(c - b), unit(a - c) };
            for (tri, 0..) |id, j| {
                const angle = std.math.acos(std.math.clamp(-@reduce(.Add, es[j] * es[(j + 2) % 3]), -1, 1));
                verts[id].normal = @as(Vec, verts[id].normal) + scale(n, angle);
            }
        }
        // Keep the ornament clear of vertically routed pipes by putting its
        // up axis perpendicular to both connections on vertical turns.
        var up: Vec = .{ 0, 1, 0 };
        if (d[1] != 0 or next[1] != 0) {
            up = @abs(cross(d, next));
        }
        // Point the spout away from both stubs. The handle sits on their
        // inside diagonal without being hidden along either pipe's axis.
        const x = unit(d - next);
        const z = cross(x, up);
        for (m.vertices.items[first_vertex..]) |*v| {
            const pos = scale(v.position, r);
            const n = v.normal;
            const world = p + scale(x, pos[0]) + scale(up, pos[1]) + scale(z, pos[2]);
            v.position = world;
            v.normal = unit(scale(x, n[0]) + scale(up, n[1]) + scale(z, n[2]));
            v.along = m.vertexAlong(world);
        }
    }
    fn facetVertex(m: *Mesh, p: Vec, n: Vec) u32 {
        const id: u32 = @intCast(m.vertices.items.len);
        m.vertices.appendAssumeCapacity(.{ .position = p, .normal = n, .color = m.material.color, .finish = .{ m.material.metallic, m.material.roughness }, .along = m.vertexAlong(p) });
        return id;
    }
    fn facetTri(m: *Mesh, a: Vec, b: Vec, c: Vec) void {
        const n = unit(cross(b - a, c - a));
        const base = m.facetVertex(a, n);
        _ = m.facetVertex(b, n);
        _ = m.facetVertex(c, n);
        m.indices.appendSliceAssumeCapacity(&.{ base, base + 1, base + 2 });
    }
    fn facetQuad(m: *Mesh, a: Vec, b: Vec, c: Vec, d: Vec) void {
        const n = unit(cross(b - a, d - a));
        const base = m.facetVertex(a, n);
        _ = m.facetVertex(b, n);
        _ = m.facetVertex(c, n);
        _ = m.facetVertex(d, n);
        m.indices.appendSliceAssumeCapacity(&.{ base, base + 1, base + 2, base, base + 2, base + 3 });
    }
    // Faceted octahedral jewel oriented to the corner frame: four major points
    // flare along the unobstructed bisectors while four beveled collar facets
    // frame the pipe axes and twin spires rise normal to the bend plane.
    fn crystal(m: *Mesh, p: Vec, d: Vec, next: Vec, r: f32) void {
        const e1 = unit(d - next);
        const e2 = unit(d + next);
        const e3 = cross(e1, e2);
        const top = p + scale(e3, 1.96 * r);
        const bottom = p - scale(e3, 1.96 * r);
        const girdle = 0.34 * r;
        var upper: [crystal_sides]Vec = undefined;
        var lower: [crystal_sides]Vec = undefined;
        for (0..crystal_sides) |k| {
            const angle = fraction(k, crystal_sides) * 2 * pi;
            const rad = (if (k % 2 == 0) @as(f32, 1.96) else @as(f32, 1.64)) * r;
            const rim = scale(e1, rad * @cos(angle)) + scale(e2, rad * @sin(angle));
            upper[k] = p + rim + scale(e3, girdle);
            lower[k] = p + rim - scale(e3, girdle);
        }
        for (0..crystal_sides) |k| {
            const next_k = (k + 1) % crystal_sides;
            m.facetTri(upper[k], upper[next_k], top);
            m.facetQuad(lower[k], lower[next_k], upper[next_k], upper[k]);
            m.facetTri(lower[next_k], lower[k], bottom);
        }
    }
    // Extruded 12-tooth cogwheel lying in the bend plane with a beveled central
    // hub boss on both faces so incoming and outgoing pipes seat cleanly inside.
    fn gear(m: *Mesh, p: Vec, d: Vec, next: Vec, r: f32) void {
        const e1 = unit(d - next);
        const e2 = unit(d + next);
        const e3 = cross(e1, e2);
        const rim_z = scale(e3, 0.52 * r);
        const hub_z = scale(e3, 1.14 * r);
        const center_top = p + hub_z;
        const center_bot = p - hub_z;
        const pitch = 2 * pi / @as(f32, gear_teeth);
        const tooth_angles = [4]f32{ 0.20, 0.34, 0.66, 0.80 };
        const tooth_radii = [4]f32{ 1.60 * r, 2.10 * r, 2.10 * r, 1.60 * r };

        var hub_top: [gear_teeth]Vec = undefined;
        var hub_bot: [gear_teeth]Vec = undefined;
        var web_top: [gear_teeth]Vec = undefined;
        var web_bot: [gear_teeth]Vec = undefined;
        var rim_top: [gear_perimeter]Vec = undefined;
        var rim_bot: [gear_perimeter]Vec = undefined;

        for (0..gear_teeth) |k| {
            const base_angle = @as(f32, @floatFromInt(k)) * pitch;
            const radial = scale(e1, @cos(base_angle)) + scale(e2, @sin(base_angle));
            hub_top[k] = p + scale(radial, 1.18 * r) + hub_z;
            hub_bot[k] = p + scale(radial, 1.18 * r) - hub_z;
            web_top[k] = p + scale(radial, 1.38 * r) + rim_z;
            web_bot[k] = p + scale(radial, 1.38 * r) - rim_z;
            for (0..4) |sub| {
                const a = (@as(f32, @floatFromInt(k)) + tooth_angles[sub]) * pitch;
                const pt = scale(e1, tooth_radii[sub] * @cos(a)) + scale(e2, tooth_radii[sub] * @sin(a));
                rim_top[4 * k + sub] = p + pt + rim_z;
                rim_bot[4 * k + sub] = p + pt - rim_z;
            }
        }

        for (0..gear_teeth) |k| {
            const kn = (k + 1) % gear_teeth;
            m.facetTri(hub_top[k], hub_top[kn], center_top);
            m.facetQuad(web_top[k], web_top[kn], hub_top[kn], hub_top[k]);
            m.facetQuad(web_top[kn], web_top[k], rim_top[4 * k], rim_top[4 * k + 3]);
            m.facetQuad(rim_top[4 * k + 3], rim_top[4 * k], rim_top[4 * k + 1], rim_top[4 * k + 2]);
            m.facetTri(web_top[kn], rim_top[4 * k + 3], rim_top[4 * kn]);
        }
        for (0..gear_perimeter) |idx| {
            const next_idx = (idx + 1) % gear_perimeter;
            m.facetQuad(rim_bot[idx], rim_bot[next_idx], rim_top[next_idx], rim_top[idx]);
        }
        for (0..gear_teeth) |k| {
            const kn = (k + 1) % gear_teeth;
            m.facetQuad(web_bot[k], web_bot[kn], rim_bot[4 * k + 3], rim_bot[4 * k]);
            m.facetQuad(rim_bot[4 * k], rim_bot[4 * k + 3], rim_bot[4 * k + 2], rim_bot[4 * k + 1]);
            m.facetTri(web_bot[kn], rim_bot[4 * kn], rim_bot[4 * k + 3]);
            m.facetQuad(web_bot[kn], web_bot[k], hub_bot[k], hub_bot[kn]);
            m.facetTri(hub_bot[kn], hub_bot[k], center_bot);
        }
    }
    fn append(m: *Mesh, e: model.Event, fitting: ?model.Material, pipe_radius: f32) void {
        m.material = e.material;
        const p = e.corner;
        m.anchor = p;
        m.along = e.along;
        if (e.kind == .start) {
            m.flow = @splat(0);
            m.material = fitting orelse e.material;
            return m.sphere(p, 1.530734 * pipe_radius, 1);
        }
        const radius = 1.00001 * pipe_radius;
        const d = e.dir;
        m.flow = d;
        const u: Vec = if (d[0] == 0) .{ 1, 0, 0 } else .{ 0, 1, 0 };
        const v = cross(d, u);
        m.ring(0, 8, p - scale(d, if (e.trimmed) 7 - radius else 7), u, v, pipe_radius, 0, 1);
        m.ring(1, 8, p - scale(d, if (e.kind == .elbow) radius else 0), u, v, pipe_radius, 0, 1);
        m.material = fitting orelse e.material;
        switch (e.kind) {
            .start => unreachable,
            .tube => {},
            .end => m.sphere(p, 1.530734 * pipe_radius, 1),
            .ball => {
                m.flow = scale(d + e.next, 0.5);
                m.sphere(p, 1.530734 * pipe_radius, 1);
            },
            .pot => {
                m.flow = scale(d + e.next, 0.5);
                m.pot(p, pipe_radius);
            },
            .teapot => {
                m.flow = scale(d + e.next, 0.5);
                m.teapot(p, d, e.next, pipe_radius);
            },
            .crystal => {
                m.flow = scale(d + e.next, 0.5);
                m.crystal(p, d, e.next, pipe_radius);
            },
            .gear => {
                m.flow = scale(d + e.next, 0.5);
                m.gear(p, d, e.next, pipe_radius);
            },
            .elbow => {
                m.flow = @splat(0);
                for (0..5) |i| {
                    m.along = e.along + (2 * fraction(i, 4) - 1) * radius;
                    const a = fraction(i, 4) * pi / 2;
                    const radial = scale(e.next, @cos(a)) - scale(d, @sin(a));
                    m.ring(i, 8, p + scale(e.next - radial - d, radius), radial, cross(d, e.next), pipe_radius, 0, 1);
                }
            },
        }
    }
};
test "append-only dirty bytes, packed stride, valid indices and idle update" {
    const alloc = std.testing.allocator;
    var m: Mesh = .{};
    defer m.deinit(alloc);
    var sim = model.Model.init(2, .classic, .mixed, model.default_pipe_count);
    const first = try m.update(alloc, &sim);
    try std.testing.expectEqual(144 * @sizeOf(Vertex), first[0].data.len);
    try std.testing.expectEqual(768 * 4, first[1].data.len);
    sim.freezeAt(1000);
    const delta = try m.update(alloc, &sim);
    for (delta, first, m.bytes()) |d, f, b| {
        try std.testing.expectEqual(f.data.len, d.offset);
        try std.testing.expectEqual(b.len, d.offset + d.data.len);
    }
    for (m.indices.items) |i| try std.testing.expect(i < m.vertices.items.len);
    for (try m.update(alloc, &sim)) |d| try std.testing.expectEqual(0, d.data.len);
}
test "classic mesh counts for capped runs and scene rollover" {
    const alloc = std.testing.allocator;
    var m: Mesh = .{};
    defer m.deinit(alloc);
    var sim = model.Model.init(2, .classic, .classic, model.default_pipe_count);
    sim.freezeAt(1000);
    _ = try m.update(alloc, &sim);
    var balls: usize = 0;
    var elbows: usize = 0;
    for (sim.events[0..sim.cursor]) |e| {
        if (e.kind == .end or e.kind == .start) balls += 1;
        if (e.kind == .elbow) elbows += 1;
    }
    try std.testing.expectEqual(16000 + 40 * elbows + 144 * balls, m.vertices.items.len);
    try std.testing.expectEqual(48000 + 192 * elbows + 768 * balls, m.indices.items.len);
    sim.freezeAt(9999);
    for (0..84) |_| sim.step();
    const reset = try m.update(alloc, &sim);
    try std.testing.expectEqual(0, reset[0].offset);
    try std.testing.expectEqual(144, m.vertices.items.len);
}

test "full plans fit exact GPU storage and grow identically in batches" {
    const alloc = std.testing.allocator;
    for (std.enums.values(model.Joints)) |style| {
        var sim = model.Model.init(2, .jade, style, model.default_pipe_count);
        var incremental: Mesh = .{};
        defer incremental.deinit(alloc);
        var full: Mesh = .{};
        defer full.deinit(alloc);
        while (sim.cursor < sim.len) {
            sim.step();
            _ = try incremental.update(alloc, &sim);
        }
        _ = try full.update(alloc, &sim);
        for (incremental.bytes(), full.bytes(), Mesh.capacity(&sim)) |a, b, cap| {
            try std.testing.expectEqual(cap, a.len);
            try std.testing.expectEqualSlices(u8, a, b);
        }
    }
}

test "Utah teapot is one closed shell with outward unit normals and elbow clearance" {
    const alloc = std.testing.allocator;
    var mesh: Mesh = .{ .material = .{ .color = .{ 1, 1, 1 } } };
    defer mesh.deinit(alloc);
    try mesh.vertices.ensureUnusedCapacity(alloc, teapot_vertices);
    try mesh.indices.ensureUnusedCapacity(alloc, teapot_indices);
    mesh.teapot(@splat(0), .{ 1, 0, 0 }, .{ 0, 0, 1 }, 1);
    try std.testing.expectEqual(teapot_vertices, mesh.vertices.items.len);
    try std.testing.expectEqual(teapot_indices, mesh.indices.items.len);
    for (mesh.vertices.items) |v| {
        const n: Vec = v.normal;
        try std.testing.expectApproxEqAbs(@as(f32, 1), @reduce(.Add, n * n), 1e-5);
        try std.testing.expect(@reduce(.And, @abs(@as(Vec, v.position)) < @as(Vec, @splat(3.1))));
    }
    var edges: std.AutoHashMap([2]u32, u2) = .init(alloc);
    defer edges.deinit();
    var seen = std.StaticBitSet(teapot_vertices).initEmpty();
    var volume: f32 = 0;
    var faces = std.mem.window(u32, mesh.indices.items, 3, 3);
    while (faces.next()) |tri| {
        const a: Vec = mesh.vertices.items[tri[0]].position;
        const b: Vec = mesh.vertices.items[tri[1]].position;
        const c: Vec = mesh.vertices.items[tri[2]].position;
        const face = cross(b - a, c - a);
        try std.testing.expect(@reduce(.Add, face * face) > 1e-10);
        const face_normal = unit(face);
        volume += @reduce(.Add, a * cross(b, c)) / 6;
        for (tri, 0..) |x, j| {
            const corner_normal: Vec = mesh.vertices.items[x].normal;
            try std.testing.expect(@reduce(.Add, face_normal * corner_normal) > 0);
            seen.set(x);
            const y = tri[(j + 1) % 3];
            const edge = try edges.getOrPut(.{ @min(x, y), @max(x, y) });
            if (!edge.found_existing) edge.value_ptr.* = 0;
            const direction: u2 = if (x < y) 1 else 2;
            try std.testing.expect(edge.value_ptr.* & direction == 0);
            edge.value_ptr.* |= direction;
        }
    }
    try std.testing.expect(volume > 8);
    try std.testing.expectEqual(teapot_vertices, seen.count());
    var values = edges.valueIterator();
    while (values.next()) |value| try std.testing.expectEqual(3, value.*);
    // A connected closed shell with a single handle has Euler characteristic 0.
    try std.testing.expectEqual(teapot_vertices + teapot_indices / 3, edges.count());
}

test "crystal joint is one closed convex jewel with crisp flat outward normals and pipe clearance" {
    const alloc = std.testing.allocator;
    const axes = [_]Vec{ .{ 1, 0, 0 }, .{ -1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, -1, 0 }, .{ 0, 0, 1 }, .{ 0, 0, -1 } };
    const center: Vec = .{ 7, -14, 21 };
    for ([_]f32{ 0.5, 1.0, 2.0 }) |r| {
        for (axes) |d| {
            for (axes) |next| {
                if (@reduce(.Add, @abs(d * next)) != 0) continue;
                var mesh: Mesh = .{ .material = .{ .color = .{ 0.2, 0.9, 1.0 }, .metallic = 0.85, .roughness = 0.2 } };
                defer mesh.deinit(alloc);
                try mesh.vertices.ensureUnusedCapacity(alloc, crystal_vertices);
                try mesh.indices.ensureUnusedCapacity(alloc, crystal_indices);
                mesh.crystal(center, d, next, r);
                try std.testing.expectEqual(crystal_vertices, mesh.vertices.items.len);
                try std.testing.expectEqual(crystal_indices, mesh.indices.items.len);
                for (mesh.vertices.items) |v| {
                    const n: Vec = v.normal;
                    try std.testing.expectApproxEqAbs(@as(f32, 1), @reduce(.Add, n * n), 1e-5);
                    const rel = @as(Vec, v.position) - center;
                    const dist = @sqrt(@reduce(.Add, rel * rel));
                    try std.testing.expect(dist > 1.6 * r and dist < 2.0 * r);
                }
                var welded: std.ArrayList(Vec) = .empty;
                defer welded.deinit(alloc);
                var edges: std.AutoHashMap([2]u32, u2) = .init(alloc);
                defer edges.deinit();
                var volume: f32 = 0;
                var faces = std.mem.window(u32, mesh.indices.items, 3, 3);
                while (faces.next()) |tri| {
                    const a: Vec = @as(Vec, mesh.vertices.items[tri[0]].position) - center;
                    const b: Vec = @as(Vec, mesh.vertices.items[tri[1]].position) - center;
                    const c_pos: Vec = @as(Vec, mesh.vertices.items[tri[2]].position) - center;
                    const face = cross(b - a, c_pos - a);
                    try std.testing.expect(@reduce(.Add, face * face) > 1e-6);
                    const face_normal = unit(face);
                    // Inscribed face distance exceeds pipe radius r so neither tube pokes through.
                    const plane_dist = @reduce(.Add, a * face_normal);
                    try std.testing.expect(plane_dist > 1.35 * r);
                    volume += @reduce(.Add, a * cross(b, c_pos)) / 6;
                    var welded_tri: [3]u32 = undefined;
                    for (tri, 0..) |idx, j| {
                        const vn: Vec = mesh.vertices.items[idx].normal;
                        // Every vertex on the facet carries the exact flat facet normal.
                        for (0..3) |axis| try std.testing.expectApproxEqAbs(face_normal[axis], vn[axis], 1e-5);
                        const pos: Vec = mesh.vertices.items[idx].position;
                        const wid: u32 = found: {
                            for (welded.items, 0..) |existing, wi| {
                                const diff = existing - pos;
                                if (@reduce(.Add, diff * diff) < 1e-8) break :found @intCast(wi);
                            }
                            try welded.append(alloc, pos);
                            break :found @intCast(welded.items.len - 1);
                        };
                        welded_tri[j] = wid;
                    }
                    for (0..3) |j| {
                        const x = welded_tri[j];
                        const y = welded_tri[(j + 1) % 3];
                        try std.testing.expect(x != y);
                        const edge = try edges.getOrPut(.{ @min(x, y), @max(x, y) });
                        if (!edge.found_existing) edge.value_ptr.* = 0;
                        const direction: u2 = if (x < y) 1 else 2;
                        try std.testing.expect(edge.value_ptr.* & direction == 0);
                        edge.value_ptr.* |= direction;
                    }
                }
                try std.testing.expectEqual(@as(usize, 18), welded.items.len);
                var values = edges.valueIterator();
                while (values.next()) |value| try std.testing.expectEqual(3, value.*);
                // Genus-0 convex polyhedron: V - E + F = 18 - 48 + 32 = 2.
                try std.testing.expectEqual(@as(usize, 48), edges.count());
                try std.testing.expect(volume > 10.0 * r * r * r);
            }
        }
    }
}

test "pipe radius scales mesh geometry and rebuilds cleanly on live radius updates" {
    const alloc = std.testing.allocator;
    for (std.enums.values(model.Joints)) |style| {
        var thin_sim = model.Model.init(7, .cyber, style, 2);
        thin_sim.setPipeRadius(0.5);
        thin_sim.freezeAt(120);
        var thick_sim = model.Model.init(7, .cyber, style, 2);
        thick_sim.setPipeRadius(2.0);
        thick_sim.freezeAt(120);
        var thin_mesh: Mesh = .{};
        defer thin_mesh.deinit(alloc);
        var thick_mesh: Mesh = .{};
        defer thick_mesh.deinit(alloc);
        _ = try thin_mesh.update(alloc, &thin_sim);
        _ = try thick_mesh.update(alloc, &thick_sim);
        try std.testing.expectEqual(thin_mesh.vertices.items.len, thick_mesh.vertices.items.len);
        try std.testing.expectEqualSlices(u32, thin_mesh.indices.items, thick_mesh.indices.items);
        const start_corner = thin_sim.events[0].corner;
        const d_thin = @sqrt(@reduce(.Add, (@as(Vec, thin_mesh.vertices.items[0].position) - start_corner) * (@as(Vec, thin_mesh.vertices.items[0].position) - start_corner)));
        const d_thick = @sqrt(@reduce(.Add, (@as(Vec, thick_mesh.vertices.items[0].position) - start_corner) * (@as(Vec, thick_mesh.vertices.items[0].position) - start_corner)));
        try std.testing.expectApproxEqAbs(d_thin * 4.0, d_thick, 1e-4);

        const rev_before = thin_sim.geometry_revision;
        thin_sim.setPipeRadius(0.5);
        try std.testing.expectEqual(rev_before, thin_sim.geometry_revision);
        thin_sim.setPipeRadius(2.0);
        try std.testing.expect(thin_sim.geometry_revision != rev_before);
        const rebuilt = try thin_mesh.update(alloc, &thin_sim);
        try std.testing.expectEqual(@as(usize, 0), rebuilt[0].offset);
        try std.testing.expectEqualSlices(u8, thick_mesh.bytes()[0], thin_mesh.bytes()[0]);
    }
}

test "gear joint is one closed manifold cogwheel with exact outward facet normals and finite bounds" {
    const alloc = std.testing.allocator;
    const axes = [_]Vec{ .{ 1, 0, 0 }, .{ -1, 0, 0 }, .{ 0, 1, 0 }, .{ 0, -1, 0 }, .{ 0, 0, 1 }, .{ 0, 0, -1 } };
    const center: Vec = .{ -14, 21, -7 };
    for ([_]f32{ 0.5, 1.0, 2.0 }) |r| {
        for (axes) |d| {
            for (axes) |next| {
                if (@reduce(.Add, @abs(d * next)) != 0) continue;
                var mesh: Mesh = .{
                    .material = .{ .color = .{ 0.9, 0.7, 0.3 }, .metallic = 0.82, .roughness = 0.26 },
                    .anchor = center,
                    .along = 42,
                    .flow = scale(d + next, 0.5),
                };
                defer mesh.deinit(alloc);
                try mesh.vertices.ensureUnusedCapacity(alloc, gear_vertices);
                try mesh.indices.ensureUnusedCapacity(alloc, gear_indices);
                mesh.gear(center, d, next, r);
                try std.testing.expectEqual(gear_vertices, mesh.vertices.items.len);
                try std.testing.expectEqual(gear_indices, mesh.indices.items.len);
                for (mesh.vertices.items) |v| {
                    for (v.position) |coord| try std.testing.expect(std.math.isFinite(coord));
                    for (v.normal) |coord| try std.testing.expect(std.math.isFinite(coord));
                    try std.testing.expect(std.math.isFinite(v.along));
                    const n: Vec = v.normal;
                    try std.testing.expectApproxEqAbs(@as(f32, 1), @reduce(.Add, n * n), 1e-5);
                    const rel = @as(Vec, v.position) - center;
                    const dist = @sqrt(@reduce(.Add, rel * rel));
                    try std.testing.expect(dist > 1.10 * r and dist < 2.20 * r);
                }
                var welded: std.ArrayList(Vec) = .empty;
                defer welded.deinit(alloc);
                var edges: std.AutoHashMap([2]u32, u2) = .init(alloc);
                defer edges.deinit();
                var volume: f32 = 0;
                var faces = std.mem.window(u32, mesh.indices.items, 3, 3);
                while (faces.next()) |tri| {
                    const a: Vec = @as(Vec, mesh.vertices.items[tri[0]].position) - center;
                    const b: Vec = @as(Vec, mesh.vertices.items[tri[1]].position) - center;
                    const c_pos: Vec = @as(Vec, mesh.vertices.items[tri[2]].position) - center;
                    const face = cross(b - a, c_pos - a);
                    try std.testing.expect(@reduce(.Add, face * face) > 1e-6);
                    const face_normal = unit(face);
                    // Star-convex cogwheel: every facet normal faces strictly outward from center.
                    try std.testing.expect(@reduce(.Add, a * face_normal) > 0.20 * r);
                    volume += @reduce(.Add, a * cross(b, c_pos)) / 6;
                    var welded_tri: [3]u32 = undefined;
                    for (tri, 0..) |idx, j| {
                        const vn: Vec = mesh.vertices.items[idx].normal;
                        for (0..3) |axis| try std.testing.expectApproxEqAbs(face_normal[axis], vn[axis], 1e-5);
                        const pos: Vec = mesh.vertices.items[idx].position;
                        const wid: u32 = found: {
                            for (welded.items, 0..) |existing, wi| {
                                const diff = existing - pos;
                                if (@reduce(.Add, diff * diff) < 1e-8) break :found @intCast(wi);
                            }
                            try welded.append(alloc, pos);
                            break :found @intCast(welded.items.len - 1);
                        };
                        welded_tri[j] = wid;
                    }
                    for (0..3) |j| {
                        const x = welded_tri[j];
                        const y = welded_tri[(j + 1) % 3];
                        try std.testing.expect(x != y);
                        const edge = try edges.getOrPut(.{ @min(x, y), @max(x, y) });
                        if (!edge.found_existing) edge.value_ptr.* = 0;
                        const direction: u2 = if (x < y) 1 else 2;
                        try std.testing.expect(edge.value_ptr.* & direction == 0);
                        edge.value_ptr.* |= direction;
                    }
                }
                try std.testing.expectEqual(@as(usize, 146), welded.items.len);
                var values = edges.valueIterator();
                while (values.next()) |value| try std.testing.expectEqual(3, value.*);
                // Genus-0 closed 2-manifold: V - E + F = 146 - 432 + 288 = 2.
                try std.testing.expectEqual(@as(usize, 432), edges.count());
                try std.testing.expect(volume > 12.0 * r * r * r);
            }
        }
    }

    var thick_gear_sim = model.Model.init(0, .tokyo, .gear, 1);
    thick_gear_sim.setPipeRadius(2.0);
    thick_gear_sim.freezeAt(9999);
    var full_gear_mesh: Mesh = .{};
    defer full_gear_mesh.deinit(alloc);
    _ = try full_gear_mesh.update(alloc, &thick_gear_sim);
    const limit = thick_gear_sim.projectionBounds();
    for (full_gear_mesh.vertices.items) |v| {
        try std.testing.expect(@reduce(.And, @abs(@as(Vec, v.position)) <= limit));
    }
}

test "mesh vertex along coordinates join tubes and elbows without seams" {
    const alloc = std.testing.allocator;
    var sim = model.Model.init(2, .classic, .classic, 1);
    sim.freezeAt(25);
    var m: Mesh = .{};
    defer m.deinit(alloc);
    _ = try m.update(alloc, &sim);
    var idx: usize = 144; // After initial start sphere.
    for (sim.events[1..sim.cursor], 1..) |e, k| {
        const ring0 = m.vertices.items[idx .. idx + 8];
        const ring1 = m.vertices.items[idx + 8 .. idx + 16];
        for (ring0) |v| try std.testing.expectApproxEqAbs(ring0[0].along, v.along, 1e-4);
        for (ring1) |v| try std.testing.expectApproxEqAbs(ring1[0].along, v.along, 1e-4);
        try std.testing.expect(ring1[0].along > ring0[0].along);
        idx += 16;
        if (e.kind == .elbow) {
            const elbow_start = m.vertices.items[idx].along;
            const elbow_end = m.vertices.items[idx + 32].along;
            try std.testing.expectApproxEqAbs(ring1[0].along, elbow_start, 1e-4);
            try std.testing.expectApproxEqAbs(e.along + 1.00001, elbow_end, 1e-4);
            idx += 40;
            if (k + 1 < sim.cursor and sim.events[k + 1].kind != .start) {
                try std.testing.expectApproxEqAbs(elbow_end, m.vertices.items[idx].along, 1e-4);
            }
        } else if (e.kind == .end) {
            idx += 144;
        }
    }
}
