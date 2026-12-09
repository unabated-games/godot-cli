//! Folds `position`, `rotation`, `rotation_degrees` and `scale` on a 3D node
//! into the `transform` line Godot stores.
//!
//! A Node3D keeps one stored placement property, `transform`. Godot accepts
//! the others when it loads a scene, applying each in file order, and writes
//! them back as `transform` on the next save in the editor. Folding them here
//! gives the file the editor would have saved.

const std = @import("std");
const document = @import("text_format/document.zig");

/// Rows, as Transform3D(...) lists them. 32-bit, as Godot holds a transform,
/// so a quarter turn gives the same near-zero it gives there.
const Real = f32;
const Mat = [9]Real;

const identity: Mat = .{ 1, 0, 0, 0, 1, 0, 0, 0, 1 };

/// Properties that change how the others are read; a node carrying one is
/// left as written.
const blockers = [_][]const u8{
    "quaternion",       "basis",           "rotation_order",  "rotation_edit_mode",
    "global_transform", "global_position", "global_rotation", "global_rotation_degrees",
    "global_basis",
};

fn nameOf(raw: []const u8) ?[]const u8 {
    const equals = std.mem.indexOfScalar(u8, raw, '=') orelse return null;
    return std.mem.trim(u8, raw[0..equals], " \t");
}

fn valueOf(raw: []const u8) []const u8 {
    const equals = std.mem.indexOfScalar(u8, raw, '=') orelse return "";
    return std.mem.trim(u8, raw[equals + 1 ..], " \t\r\n");
}

/// The numbers inside `Name(a, b, ...)`; null unless there are exactly
/// `out.len` of them and each is a finite number.
fn numbers(value: []const u8, name: []const u8, out: []Real) ?void {
    if (!std.mem.startsWith(u8, value, name) or value.len < name.len + 2) return null;
    if (value[name.len] != '(' or value[value.len - 1] != ')') return null;
    var parts = std.mem.splitScalar(u8, value[name.len + 1 .. value.len - 1], ',');
    var count: usize = 0;
    while (parts.next()) |part| : (count += 1) {
        if (count >= out.len) return null;
        const number = std.fmt.parseFloat(Real, std.mem.trim(u8, part, " \t")) catch return null;
        if (!std.math.isFinite(number)) return null;
        out[count] = number;
    }
    if (count != out.len) return null;
}

fn mul(a: Mat, b: Mat) Mat {
    var out: Mat = undefined;
    for (0..3) |row| {
        for (0..3) |col| {
            out[row * 3 + col] = a[row * 3] * b[col] + a[row * 3 + 1] * b[3 + col] + a[row * 3 + 2] * b[6 + col];
        }
    }
    return out;
}

/// Godot's default order for a node's rotation: Y, then X, then Z.
fn fromEuler(euler: [3]Real) Mat {
    const cx = @cos(euler[0]);
    const sx = @sin(euler[0]);
    const cy = @cos(euler[1]);
    const sy = @sin(euler[1]);
    const cz = @cos(euler[2]);
    const sz = @sin(euler[2]);
    const x: Mat = .{ 1, 0, 0, 0, cx, -sx, 0, sx, cx };
    const y: Mat = .{ cy, 0, sy, 0, 1, 0, -sy, 0, cy };
    const z: Mat = .{ cz, -sz, 0, sz, cz, 0, 0, 0, 1 };
    return mul(mul(y, x), z);
}

fn scaled(rotation: Mat, scale: [3]Real) Mat {
    var out = rotation;
    for (0..3) |row| {
        for (0..3) |col| out[row * 3 + col] *= scale[col];
    }
    return out;
}

fn determinant(m: Mat) Real {
    return m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6]);
}

const Split = struct { rotation: Mat, scale: [3]Real };

/// A basis as a rotation and a scale along its axes. Null for one that
/// mirrors or flattens, and for one whose axes are not at right angles,
/// since Godot's own split of those is not this simple one.
fn split(basis: Mat) ?Split {
    if (determinant(basis) <= 0) return null;
    var out: Split = .{ .rotation = basis, .scale = undefined };
    for (0..3) |col| {
        const length = @sqrt(basis[col] * basis[col] + basis[3 + col] * basis[3 + col] + basis[6 + col] * basis[6 + col]);
        if (length < 1e-6) return null;
        out.scale[col] = length;
        for (0..3) |row| out.rotation[row * 3 + col] /= length;
    }
    for ([_][2]usize{ .{ 0, 1 }, .{ 0, 2 }, .{ 1, 2 } }) |pair| {
        var dot: Real = 0;
        for (0..3) |row| dot += out.rotation[row * 3 + pair[0]] * out.rotation[row * 3 + pair[1]];
        if (@abs(dot) > 1e-4) return null;
    }
    // Godot keeps the rotation as angles between two of these being set
    // (`Node3D::_update_rotation_and_scale`) and builds the basis from them
    // again, so the numbers are those of that round trip.
    out.rotation = fromEuler(eulerOf(out.rotation));
    return out;
}

/// The angles of a rotation in Godot's order for a node, as
/// `Basis::get_euler` reads them for `EulerOrder::YXZ`.
fn eulerOf(m: Mat) [3]Real {
    const epsilon: Real = 0.00000025;
    const m12 = m[5];
    if (m12 < 1 - epsilon) {
        if (m12 > -(1 - epsilon)) {
            // A turn about X alone is given in its simplest form.
            if (m[3] == 0 and m[1] == 0 and m[2] == 0 and m[6] == 0 and m[0] == 1) {
                return .{ std.math.atan2(-m12, m[4]), 0, 0 };
            }
            return .{ std.math.asin(-m12), std.math.atan2(m[2], m[8]), std.math.atan2(m[3], m[4]) };
        }
        return .{ std.math.pi * 0.5, std.math.atan2(m[1], m[0]), 0 };
    }
    return .{ -std.math.pi * 0.5, -std.math.atan2(m[1], m[0]), 0 };
}

/// Fold the section's placement lines into one `transform` line, in the
/// place of the first of them. False, with the section untouched, when it
/// has none of them or when one cannot be read.
pub fn fold(allocator: std.mem.Allocator, section: *document.Section) !bool {
    var any = false;
    for (section.properties.items) |line| {
        const name = nameOf(line.raw) orelse continue;
        for (blockers) |blocker| {
            if (std.mem.eql(u8, name, blocker)) return false;
        }
        if (std.mem.eql(u8, name, "position") or std.mem.eql(u8, name, "rotation") or std.mem.eql(u8, name, "rotation_degrees") or std.mem.eql(u8, name, "scale")) any = true;
    }
    if (!any) return false;

    var basis: Mat = identity;
    var origin: [3]Real = .{ 0, 0, 0 };
    // What Godot remembers between two of these being set, so that a scale
    // set after a rotation keeps that rotation exactly.
    var kept: ?Split = .{ .rotation = identity, .scale = .{ 1, 1, 1 } };
    var first: ?usize = null;
    for (section.properties.items, 0..) |line, index| {
        const name = nameOf(line.raw) orelse continue;
        const value = valueOf(line.raw);
        if (std.mem.eql(u8, name, "transform")) {
            var all: [12]Real = undefined;
            numbers(value, "Transform3D", &all) orelse return false;
            basis = all[0..9].*;
            origin = all[9..12].*;
            kept = null;
        } else if (std.mem.eql(u8, name, "position")) {
            numbers(value, "Vector3", &origin) orelse return false;
        } else if (std.mem.eql(u8, name, "rotation") or std.mem.eql(u8, name, "rotation_degrees")) {
            var euler: [3]Real = undefined;
            numbers(value, "Vector3", &euler) orelse return false;
            if (name.len != "rotation".len) {
                for (&euler) |*angle| angle.* = std.math.degreesToRadians(angle.*);
            }
            const now = kept orelse split(basis) orelse return false;
            kept = .{ .rotation = fromEuler(euler), .scale = now.scale };
            basis = scaled(kept.?.rotation, kept.?.scale);
        } else if (std.mem.eql(u8, name, "scale")) {
            var scale: [3]Real = undefined;
            numbers(value, "Vector3", &scale) orelse return false;
            const now = kept orelse split(basis) orelse return false;
            kept = .{ .rotation = now.rotation, .scale = scale };
            basis = scaled(now.rotation, scale);
        } else continue;
        if (first == null) first = index;
    }

    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(allocator);
    try text.appendSlice(allocator, "transform = Transform3D(");
    for (basis ++ origin, 0..) |number, index| {
        if (index != 0) try text.appendSlice(allocator, ", ");
        // Godot writes the shortest text that reads back as the same
        // 32-bit float, and a very small or large one with an exponent.
        if (number == 0) {
            try text.append(allocator, '0');
            continue;
        }
        const size = @abs(number);
        if (size >= 1e-4 and size < 1e15) {
            const piece = try std.fmt.allocPrint(allocator, "{d}", .{number});
            defer allocator.free(piece);
            try text.appendSlice(allocator, piece);
        } else {
            const piece = try std.fmt.allocPrint(allocator, "{e}", .{number});
            defer allocator.free(piece);
            // 4.371139e-8 here is 4.371139e-08 in a file Godot saved.
            const mark = std.mem.indexOfScalar(u8, piece, 'e').?;
            const digits = piece[mark + 1 + @intFromBool(piece[mark + 1] == '-') ..];
            try text.appendSlice(allocator, piece[0 .. piece.len - digits.len]);
            if (digits.len < 2) try text.append(allocator, '0');
            try text.appendSlice(allocator, digits);
        }
    }
    try text.append(allocator, ')');

    const keep_at = first.?;
    var index: usize = section.properties.items.len;
    while (index > 0) {
        index -= 1;
        const name = nameOf(section.properties.items[index].raw) orelse continue;
        const placement = std.mem.eql(u8, name, "transform") or std.mem.eql(u8, name, "position") or std.mem.eql(u8, name, "rotation") or std.mem.eql(u8, name, "rotation_degrees") or std.mem.eql(u8, name, "scale");
        if (!placement or index == keep_at) continue;
        const removed = section.properties.orderedRemove(index);
        allocator.free(removed.raw);
    }
    allocator.free(section.properties.items[keep_at].raw);
    section.properties.items[keep_at].raw = try text.toOwnedSlice(allocator);
    return true;
}

/// Whether a property changes how the placement ones are read, so that a
/// node carrying it is not folded.
/// The placement lines a section holds other than `transform`, in file
/// order, as a phrase: "position", "position and scale".
pub fn placementPhrase(allocator: std.mem.Allocator, section: *const document.Section) ![]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (section.properties.items) |line| {
        const equals = std.mem.indexOfScalar(u8, line.raw, '=') orelse continue;
        const name = std.mem.trim(u8, line.raw[0..equals], " \t");
        if (std.mem.eql(u8, name, "transform") or !isPlacement(name)) continue;
        const known = for (names.items) |have| {
            if (std.mem.eql(u8, have, name)) break true;
        } else false;
        if (!known) try names.append(allocator, name);
    }
    var text: std.ArrayList(u8) = .empty;
    for (names.items, 0..) |name, at| {
        if (at != 0) try text.appendSlice(allocator, if (at + 1 == names.items.len) " and " else ", ");
        try text.appendSlice(allocator, name);
    }
    return text.items;
}

pub fn isBlocker(name: []const u8) bool {
    for (blockers) |blocker| {
        if (std.mem.eql(u8, name, blocker)) return true;
    }
    return false;
}

pub fn isPlacement(name: []const u8) bool {
    for ([_][]const u8{ "transform", "position", "rotation", "rotation_degrees", "scale" }) |known| {
        if (std.mem.eql(u8, name, known)) return true;
    }
    return false;
}

/// Fold the placement lines of `section`, an override of a node another
/// scene makes, starting from the placement `base`, the section that makes
/// the node, gave it: Godot builds the node from `base` first and applies the
/// override's lines to what that left. False, with `section` untouched, when
/// it has no `position`, `rotation` or `scale` of its own, or when either
/// cannot be read with certainty.
pub fn foldOnto(allocator: std.mem.Allocator, section: *document.Section, base: *const document.Section) !bool {
    var own = false;
    for (section.properties.items) |line| {
        const name = nameOf(line.raw) orelse continue;
        if (isPlacement(name) and !std.mem.eql(u8, name, "transform")) own = true;
    }
    if (!own) return false;
    for (base.properties.items) |line| {
        const name = nameOf(line.raw) orelse continue;
        for (blockers) |blocker| {
            if (std.mem.eql(u8, name, blocker)) return false;
        }
    }
    var inserted: usize = 0;
    errdefer for (0..inserted) |_| allocator.free(section.properties.orderedRemove(0).raw);
    for (base.properties.items) |line| {
        const name = nameOf(line.raw) orelse continue;
        if (!isPlacement(name)) continue;
        const copy = try allocator.dupe(u8, line.raw);
        section.properties.insert(allocator, inserted, .{ .line = line.line, .raw = copy }) catch |err| {
            allocator.free(copy);
            return err;
        };
        inserted += 1;
    }
    if (try fold(allocator, section)) return true;
    for (0..inserted) |_| allocator.free(section.properties.orderedRemove(0).raw);
    inserted = 0;
    return false;
}

test "an override's placement is folded onto what the making scene gave the node" {
    const allocator = std.testing.allocator;
    var base = try testSection(allocator, &.{ "transform = Transform3D(1, 0, 0, 0, 1, 0, 0, 0, 1, 5, 6, 7)", "visible = false" });
    defer freeTestSection(allocator, &base);
    var scaled_only = try testSection(allocator, &.{ "text = \"x\"", "scale = Vector3(2, 2, 2)" });
    defer freeTestSection(allocator, &scaled_only);
    try std.testing.expect(try foldOnto(allocator, &scaled_only, &base));
    try std.testing.expectEqual(@as(usize, 2), scaled_only.properties.items.len);
    // The scale is applied and the place the making scene gave is kept.
    try std.testing.expectEqualStrings("transform = Transform3D(2, 0, 0, 0, 2, 0, 0, 0, 2, 5, 6, 7)", scaled_only.properties.items[0].raw);
    try std.testing.expectEqualStrings("text = \"x\"", scaled_only.properties.items[1].raw);

    var untouched = try testSection(allocator, &.{"text = \"x\""});
    defer freeTestSection(allocator, &untouched);
    try std.testing.expect(!try foldOnto(allocator, &untouched, &base));
    try std.testing.expectEqual(@as(usize, 1), untouched.properties.items.len);

    var mirrored = try testSection(allocator, &.{"transform = Transform3D(-1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0)"});
    defer freeTestSection(allocator, &mirrored);
    var turned = try testSection(allocator, &.{"rotation = Vector3(0, 1, 0)"});
    defer freeTestSection(allocator, &turned);
    try std.testing.expect(!try foldOnto(allocator, &turned, &mirrored));
    try std.testing.expectEqual(@as(usize, 1), turned.properties.items.len);
    try std.testing.expectEqualStrings("rotation = Vector3(0, 1, 0)", turned.properties.items[0].raw);
}

fn testSection(allocator: std.mem.Allocator, lines: []const []const u8) !document.Section {
    var section: document.Section = .{ .line = 1, .header = undefined, .properties = .empty };
    for (lines, 0..) |line, index| {
        try section.properties.append(allocator, .{ .line = index + 2, .raw = try allocator.dupe(u8, line) });
    }
    return section;
}

fn freeTestSection(allocator: std.mem.Allocator, section: *document.Section) void {
    for (section.properties.items) |line| allocator.free(line.raw);
    section.properties.deinit(allocator);
}

test "position, rotation and scale fold into one transform line" {
    const allocator = std.testing.allocator;
    var section = try testSection(allocator, &.{
        "position = Vector3(1, 2, 3)",
        "visible = false",
        "rotation_degrees = Vector3(0, 90, 0)",
        "scale = Vector3(2, 2, 2)",
    });
    defer freeTestSection(allocator, &section);
    try std.testing.expect(try fold(allocator, &section));
    try std.testing.expectEqual(@as(usize, 2), section.properties.items.len);
    try std.testing.expectEqualStrings("visible = false", section.properties.items[1].raw);
    var got: [12]Real = undefined;
    numbers(valueOf(section.properties.items[0].raw), "Transform3D", &got).?;
    const want = [12]Real{ 0, 0, 2, 0, 2, 0, -2, 0, 0, 1, 2, 3 };
    for (got, want) |a, b| try std.testing.expectApproxEqAbs(b, a, 1e-6);
    // The near-zero a quarter turn leaves is written as Godot writes it.
    try std.testing.expect(std.mem.startsWith(u8, section.properties.items[0].raw, "transform = Transform3D(-8.742278e-08, 0, 2, "));
}

test "a position alone keeps the basis the transform line gave" {
    const allocator = std.testing.allocator;
    var section = try testSection(allocator, &.{
        "transform = Transform3D(0, 0, 1, 0, 1, 0, -1, 0, 0, 5, 5, 5)",
        "position = Vector3(1, 0, 0)",
    });
    defer freeTestSection(allocator, &section);
    try std.testing.expect(try fold(allocator, &section));
    try std.testing.expectEqualStrings("transform = Transform3D(0, 0, 1, 0, 1, 0, -1, 0, 0, 1, 0, 0)", section.properties.items[0].raw);
}

test "what cannot be folded with certainty is left as written" {
    const allocator = std.testing.allocator;
    // A mirrored basis has no single rotation and scale to keep.
    var mirrored = try testSection(allocator, &.{
        "transform = Transform3D(-1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0)",
        "scale = Vector3(2, 2, 2)",
    });
    defer freeTestSection(allocator, &mirrored);
    try std.testing.expect(!try fold(allocator, &mirrored));
    try std.testing.expectEqual(@as(usize, 2), mirrored.properties.items.len);
    var ordered = try testSection(allocator, &.{ "rotation_order = 0", "rotation = Vector3(1, 0, 0)" });
    defer freeTestSection(allocator, &ordered);
    try std.testing.expect(!try fold(allocator, &ordered));
    var none = try testSection(allocator, &.{"visible = false"});
    defer freeTestSection(allocator, &none);
    try std.testing.expect(!try fold(allocator, &none));
}
