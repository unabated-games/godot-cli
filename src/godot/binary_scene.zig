//! The node table of a binary `PackedScene` (`.scn`): each node's name, class,
//! parent and unique id.
//!
//! An imported model (`.glb`, `.gltf`, `.fbx`, `.blend`, `.dae`, `.obj` as a
//! scene) has no `.tscn`. Godot's import writes the scene it loads to
//! `.godot/imported/<name>-<hash>.scn`, and the `.import` file beside the
//! model names that file. Reading it is the only way to know which nodes an
//! instance of the model brings without running Godot.
//!
//! Only what the table needs is read: the header's string and resource
//! tables, then the scene resource itself, which is the last thing in the
//! file. The meshes and animations in between, which are most of the bytes,
//! are never read or decompressed.
//!
//! Layout from `core/io/resource_format_binary.cpp` (`ResourceLoaderBinary::open`,
//! `load`, `parse_variant`), `core/io/file_access_compressed.cpp` and
//! `SceneState::get_bundled_scene` in `scene/resources/packed_scene.cpp`.

const std = @import("std");

pub const Node = struct {
    name: []const u8,
    /// Empty for a node that is itself an instance of another scene.
    class: []const u8,
    /// Index of the parent in the list. Null for the root.
    parent: ?usize,
    unique_id: ?i64,
    /// Whether the scene sets a `script` on the node.
    has_script: bool = false,
    /// The `transform` the scene gives the node: basis rows, then origin, as
    /// `Transform3D(...)` lists them. Null when it sets none, which leaves
    /// the node where its parent is, unturned.
    transform: ?[12]f32 = null,
};

pub const Error = error{
    OutOfMemory,
    FileNotFound,
    Io,
    NotBinaryResource,
    CorruptBinaryResource,
    UnsupportedCompression,
    UnsupportedVersion,
    /// A binary resource of some other class.
    NotAScene,
};

const max_format_version = 6;
const format_flag_named_scene_ids = 1;
const format_flag_uids = 2;
const format_flag_real_is_double = 4;
const format_flag_has_script_class = 8;
const reserved_fields = 11;
const compression_mode_zstd = 2;
const max_block_len = 16 * 1024 * 1024;
/// A node table is a few kilobytes; a scene resource past this is not one
/// worth reading for its names.
const max_tail_len = 64 * 1024 * 1024;

// `SceneState`
const name_index_bits = 18;
const name_mask = (1 << name_index_bits) - 1;
const flag_id_is_path = 1 << 30;
const flag_mask = (1 << 24) - 1;
const type_instantiated = 0x7FFFFFFF;

/// The nodes of the scene at `path`, root first, in the order Godot adds
/// them. Everything is allocated in `arena`.
pub fn readNodes(arena: std.mem.Allocator, io: std.Io, path: []const u8) Error![]const Node {
    var source = try Source.open(arena, io, path);
    defer source.close();

    // The tables sit at the start, and how long they are is not known until
    // they are read: take more until they fit.
    var head_len: usize = 256 * 1024;
    const tables = while (true) {
        const head = try source.range(0, head_len);
        if (parseTables(arena, head, source.body_start)) |found| break found else |err| switch (err) {
            error.CorruptBinaryResource => {
                if (head.len >= source.total) return err;
                head_len *= 4;
            },
            else => return err,
        }
    };
    if (!std.mem.eql(u8, tables.class, "PackedScene")) return error.NotAScene;
    if (tables.main_offset >= source.total) return error.CorruptBinaryResource;
    if (source.total - tables.main_offset > max_tail_len) return error.CorruptBinaryResource;

    const tail = try source.range(tables.main_offset, source.total);
    var cursor: Cursor = .{ .bytes = tail, .big_endian = tables.big_endian, .real_len = tables.real_len, .format = tables.format, .strings = tables.strings };
    _ = try cursor.unicodeString(); // the class again
    const property_count = try cursor.u32le();
    var i: u32 = 0;
    while (i < property_count) : (i += 1) {
        const name = try cursor.tableString();
        if (std.mem.eql(u8, name, "_bundled")) return bundled(arena, &cursor);
        try cursor.skipVariant(0);
    }
    return error.CorruptBinaryResource;
}

/// Whether `path` ends as a model Godot imports as a scene.
pub fn isModelPath(path: []const u8) bool {
    const extensions = [_][]const u8{ ".glb", ".gltf", ".fbx", ".blend", ".dae", ".obj" };
    for (extensions) |extension| {
        if (path.len > extension.len and std.ascii.eqlIgnoreCase(path[path.len - extension.len ..], extension)) return true;
    }
    return false;
}

/// The `res://` path of the file the import made from `asset_path`, read
/// from the `.import` file beside it. Null when there is none, or it names
/// nothing: the asset has not been imported.
pub fn importedPath(arena: std.mem.Allocator, io: std.Io, asset_path: []const u8) !?[]const u8 {
    const sidecar = try std.mem.concat(arena, u8, &.{ asset_path, ".import" });
    const text = std.Io.Dir.cwd().readFileAlloc(io, sidecar, arena, .limited(1024 * 1024)) catch return null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        const key = "path=\"";
        if (!std.mem.startsWith(u8, line, key)) continue;
        const end = std.mem.indexOfScalarPos(u8, line, key.len, '"') orelse return null;
        return line[key.len..end];
    }
    return null;
}

const Tables = struct {
    class: []const u8,
    big_endian: bool,
    real_len: usize,
    format: u32,
    strings: []const []const u8,
    main_offset: usize,
};

fn parseTables(arena: std.mem.Allocator, stream: []const u8, body_start: usize) Error!Tables {
    if (stream.len < body_start) return error.CorruptBinaryResource;
    var cursor: Cursor = .{ .bytes = stream, .pos = body_start };
    // These two are written before the saver switches endianness.
    const big_endian = (try cursor.u32le()) != 0;
    _ = try cursor.u32le();
    cursor.big_endian = big_endian;
    _ = try cursor.u32le(); // engine major
    _ = try cursor.u32le(); // engine minor
    const format = try cursor.u32le();
    if (format > max_format_version) return error.UnsupportedVersion;
    const class = std.mem.trimEnd(u8, try cursor.unicodeString(), "\x00");
    _ = try cursor.u64le(); // import metadata offset
    const flags = try cursor.u32le();
    _ = try cursor.u64le(); // uid
    if (flags & format_flag_has_script_class != 0) _ = try cursor.unicodeString();
    var skipped: usize = 0;
    while (skipped < reserved_fields) : (skipped += 1) _ = try cursor.u32le();

    const string_count = try cursor.u32le();
    if (string_count > stream.len) return error.CorruptBinaryResource;
    const strings = try arena.alloc([]const u8, string_count);
    for (strings) |*slot| slot.* = try arena.dupe(u8, std.mem.trimEnd(u8, try cursor.unicodeString(), "\x00"));

    const ext_count = try cursor.u32le();
    var index: u32 = 0;
    while (index < ext_count) : (index += 1) {
        _ = try cursor.unicodeString();
        _ = try cursor.unicodeString();
        if (flags & format_flag_uids != 0) _ = try cursor.u64le();
    }

    const int_count = try cursor.u32le();
    if (int_count == 0) return error.CorruptBinaryResource;
    var main_offset: u64 = 0;
    index = 0;
    while (index < int_count) : (index += 1) {
        _ = try cursor.unicodeString();
        // The resource the file is for is always the last.
        main_offset = try cursor.u64le();
    }
    return .{
        .class = try arena.dupe(u8, class),
        .big_endian = big_endian,
        .real_len = if (flags & format_flag_real_is_double != 0) 8 else 4,
        .format = format,
        .strings = strings,
        .main_offset = std.math.cast(usize, main_offset) orelse return error.CorruptBinaryResource,
    };
}

/// The cursor is on the `_bundled` dictionary.
fn bundled(arena: std.mem.Allocator, cursor: *Cursor) Error![]const Node {
    if (try cursor.u32le() != variant_dictionary) return error.CorruptBinaryResource;
    const entries = (try cursor.u32le()) & 0x7FFFFFFF;

    var names: []const []const u8 = &.{};
    var table: []const i32 = &.{};
    var ids: []const i32 = &.{};
    var paths: []const []const u8 = &.{};
    var node_count: usize = 0;
    // The scene's values, of which only the transforms are kept, each at its
    // place in the list so a node's property can name it.
    var transforms: []const ?[12]f32 = &.{};

    var entry: u32 = 0;
    while (entry < entries) : (entry += 1) {
        const key = try cursor.stringVariant() orelse {
            try cursor.skipVariant(0);
            continue;
        };
        if (std.mem.eql(u8, key, "names")) {
            names = try cursor.stringArray(arena);
        } else if (std.mem.eql(u8, key, "nodes")) {
            table = try cursor.intArray(arena);
        } else if (std.mem.eql(u8, key, "node_ids")) {
            ids = try cursor.intArray(arena);
        } else if (std.mem.eql(u8, key, "node_count")) {
            node_count = std.math.cast(usize, try cursor.intVariant()) orelse return error.CorruptBinaryResource;
        } else if (std.mem.eql(u8, key, "node_paths")) {
            paths = try cursor.pathArray(arena);
        } else if (std.mem.eql(u8, key, "variants")) {
            transforms = try cursor.transformsOfArray(arena);
        } else {
            try cursor.skipVariant(0);
        }
    }

    if (node_count > table.len) return error.CorruptBinaryResource;
    const nodes = try arena.alloc(Node, node_count);
    // A parent given as a path is resolved once every node has its name.
    const path_parents = try arena.alloc(?usize, node_count);
    var at: usize = 0;
    for (nodes, 0..) |*slot, index| {
        if (table.len - at < 6) return error.CorruptBinaryResource;
        const parent: u32 = @bitCast(table[at]);
        const class: u32 = @bitCast(table[at + 2]);
        const name: u32 = @bitCast(table[at + 3]);
        const property_count = std.math.cast(usize, table[at + 5]) orelse return error.CorruptBinaryResource;
        at += 6;
        if (property_count > (table.len - at) / 2) return error.CorruptBinaryResource;
        // Name and value, each an index; the name's top bits are flags
        // (`SceneState::FLAG_PROP_NAME_MASK`).
        var has_script = false;
        var transform: ?[12]f32 = null;
        for (0..property_count) |pair| {
            const property: u32 = @bitCast(table[at + pair * 2]);
            const property_at = property & (flag_id_is_path - 1);
            if (property_at >= names.len) continue;
            if (std.mem.eql(u8, names[property_at], "script")) has_script = true;
            if (std.mem.eql(u8, names[property_at], "transform")) {
                const value: u32 = @bitCast(table[at + pair * 2 + 1]);
                if (value < transforms.len) transform = transforms[value];
            }
        }
        at += property_count * 2;
        if (at >= table.len) return error.CorruptBinaryResource;
        const group_count = std.math.cast(usize, table[at]) orelse return error.CorruptBinaryResource;
        at += 1;
        if (group_count > table.len - at) return error.CorruptBinaryResource;
        at += group_count;

        const name_at = name & name_mask;
        if (name_at >= names.len) return error.CorruptBinaryResource;
        path_parents[index] = null;
        var parent_at: ?usize = null;
        // Every node but the root has a parent: another node by its place
        // in the table, or by path when it is not one of this scene's own.
        if (index != 0) {
            if (parent & flag_id_is_path != 0) {
                path_parents[index] = parent & flag_mask;
            } else {
                parent_at = parent & flag_mask;
                if (parent_at.? >= node_count) return error.CorruptBinaryResource;
            }
        }
        slot.* = .{
            .name = names[name_at],
            .class = if (class == type_instantiated or class >= names.len) "" else names[class],
            .parent = parent_at,
            .unique_id = if (index < ids.len and ids[index] != 0) ids[index] else null,
            .has_script = has_script,
            .transform = transform,
        };
    }
    for (nodes, 0..) |*slot, index| {
        const path_at = path_parents[index] orelse continue;
        slot.parent = if (path_at < paths.len) byPath(nodes[0..index], paths[path_at]) else null;
        // A node whose parent cannot be placed hangs off the root, which
        // keeps it findable by name and wrong only in depth.
        if (slot.parent == null) slot.parent = 0;
    }
    return nodes;
}

/// The node `path` names from the root, among those already placed.
fn byPath(nodes: []const Node, path: []const u8) ?usize {
    var at: usize = 0;
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".")) continue;
        at = for (nodes, 0..) |item, index| {
            if (item.parent != null and item.parent.? == at and std.mem.eql(u8, item.name, part)) break index;
        } else return null;
    }
    return at;
}

const variant_string = 5;
const variant_int = 3;
const variant_int64 = 40;
const variant_node_path = 22;
const variant_transform3d = 17;
const variant_dictionary = 26;
const variant_array = 30;
const variant_int32_array = 32;
const variant_string_array = 34;
const variant_string_name = 44;
const variant_int64_array = 48;

const max_nesting = 64;

const Cursor = struct {
    bytes: []const u8,
    pos: usize = 0,
    big_endian: bool = false,
    real_len: usize = 4,
    format: u32 = max_format_version,
    strings: []const []const u8 = &.{},

    fn take(self: *Cursor, n: usize) Error![]const u8 {
        if (n > self.bytes.len - self.pos) return error.CorruptBinaryResource;
        const slice = self.bytes[self.pos .. self.pos + n];
        self.pos += n;
        return slice;
    }

    fn skip(self: *Cursor, count: usize, each: usize) Error!void {
        const n = std.math.mul(usize, count, each) catch return error.CorruptBinaryResource;
        _ = try self.take(n);
    }

    fn endian(self: *const Cursor) std.builtin.Endian {
        return if (self.big_endian) .big else .little;
    }

    fn u16le(self: *Cursor) Error!u16 {
        return std.mem.readInt(u16, (try self.take(2))[0..2], self.endian());
    }

    fn u32le(self: *Cursor) Error!u32 {
        return std.mem.readInt(u32, (try self.take(4))[0..4], self.endian());
    }

    fn u64le(self: *Cursor) Error!u64 {
        return std.mem.readInt(u64, (try self.take(8))[0..8], self.endian());
    }

    /// An array of values, keeping each Transform3D and skipping the rest.
    fn transformsOfArray(self: *Cursor, arena: std.mem.Allocator) Error![]const ?[12]f32 {
        if (try self.u32le() != variant_array) return error.CorruptBinaryResource;
        const len = (try self.u32le()) & 0x7FFFFFFF;
        if (len > self.bytes.len - self.pos) return error.CorruptBinaryResource;
        const out = try arena.alloc(?[12]f32, len);
        for (out) |*slot| {
            slot.* = null;
            const start = self.pos;
            if (try self.u32le() != variant_transform3d) {
                self.pos = start;
                try self.skipVariant(1);
                continue;
            }
            var values: [12]f32 = undefined;
            for (&values) |*value| {
                value.* = if (self.real_len == 8)
                    @floatCast(@as(f64, @bitCast(try self.u64le())))
                else
                    @bitCast(try self.u32le());
            }
            slot.* = values;
        }
        return out;
    }

    /// `get_unicode_string`: a byte length, then that many bytes.
    fn unicodeString(self: *Cursor) Error![]const u8 {
        const len = try self.u32le();
        return self.take(len);
    }

    /// `_get_string`: an index into the string table, or the text inline
    /// when the top bit is set.
    fn tableString(self: *Cursor) Error![]const u8 {
        const id = try self.u32le();
        if (id & 0x80000000 != 0) return std.mem.trimEnd(u8, try self.take(id & 0x7FFFFFFF), "\x00");
        if (id >= self.strings.len) return error.CorruptBinaryResource;
        return self.strings[id];
    }

    /// The text of a String or StringName, or null with the cursor left on
    /// the value when it is something else.
    fn stringVariant(self: *Cursor) Error!?[]const u8 {
        const start = self.pos;
        const kind = try self.u32le();
        if (kind != variant_string and kind != variant_string_name) {
            self.pos = start;
            return null;
        }
        return std.mem.trimEnd(u8, try self.unicodeString(), "\x00");
    }

    fn intVariant(self: *Cursor) Error!i64 {
        return switch (try self.u32le()) {
            variant_int => @as(i32, @bitCast(try self.u32le())),
            variant_int64 => @bitCast(try self.u64le()),
            else => error.CorruptBinaryResource,
        };
    }

    fn stringArray(self: *Cursor, arena: std.mem.Allocator) Error![]const []const u8 {
        if (try self.u32le() != variant_string_array) return error.CorruptBinaryResource;
        const len = try self.u32le();
        if (len > self.bytes.len - self.pos) return error.CorruptBinaryResource;
        const out = try arena.alloc([]const u8, len);
        for (out) |*slot| slot.* = try arena.dupe(u8, std.mem.trimEnd(u8, try self.unicodeString(), "\x00"));
        return out;
    }

    fn intArray(self: *Cursor, arena: std.mem.Allocator) Error![]const i32 {
        const kind = try self.u32le();
        if (kind != variant_int32_array and kind != variant_int64_array) return error.CorruptBinaryResource;
        const len = try self.u32le();
        const width: usize = if (kind == variant_int32_array) 4 else 8;
        if (len > (self.bytes.len - self.pos) / width) return error.CorruptBinaryResource;
        const out = try arena.alloc(i32, len);
        for (out) |*slot| {
            slot.* = if (width == 4) @bitCast(try self.u32le()) else @truncate(@as(i64, @bitCast(try self.u64le())));
        }
        return out;
    }

    /// An Array of NodePath, each as its names joined by `/`.
    fn pathArray(self: *Cursor, arena: std.mem.Allocator) Error![]const []const u8 {
        if (try self.u32le() != variant_array) return error.CorruptBinaryResource;
        const len = (try self.u32le()) & 0x7FFFFFFF;
        if (len > self.bytes.len - self.pos) return error.CorruptBinaryResource;
        const out = try arena.alloc([]const u8, len);
        for (out) |*slot| {
            slot.* = "";
            const start = self.pos;
            if (try self.u32le() != variant_node_path) {
                self.pos = start;
                try self.skipVariant(0);
                continue;
            }
            const name_count = try self.u16le();
            var subname_count: usize = (try self.u16le()) & 0x7FFF;
            if (self.format < 3) subname_count += 1;
            var joined: std.ArrayList(u8) = .empty;
            var n: usize = 0;
            while (n < name_count) : (n += 1) {
                if (n != 0) try joined.append(arena, '/');
                try joined.appendSlice(arena, try self.tableString());
            }
            n = 0;
            while (n < subname_count) : (n += 1) _ = try self.tableString();
            slot.* = joined.items;
        }
        return out;
    }

    /// Step over one value of any type `parse_variant` reads.
    fn skipVariant(self: *Cursor, depth: usize) Error!void {
        if (depth > max_nesting) return error.CorruptBinaryResource;
        const real = self.real_len;
        switch (try self.u32le()) {
            1 => {}, // nil
            2, 3 => try self.skip(1, 4), // bool, int
            4 => try self.skip(1, real), // float
            5, 44 => _ = try self.unicodeString(), // String, StringName
            10 => try self.skip(2, real), // Vector2
            11 => try self.skip(4, real), // Rect2
            12 => try self.skip(3, real), // Vector3
            13, 14 => try self.skip(4, real), // Plane, Quaternion
            15 => try self.skip(6, real), // AABB
            16 => try self.skip(9, real), // Basis
            17 => try self.skip(12, real), // Transform3D
            18 => try self.skip(6, real), // Transform2D
            20 => try self.skip(4, 4), // Color
            22 => { // NodePath
                const name_count: usize = try self.u16le();
                var total: usize = name_count + ((try self.u16le()) & 0x7FFF);
                if (self.format < 3) total += 1;
                var n: usize = 0;
                while (n < total) : (n += 1) _ = try self.tableString();
            },
            23 => try self.skip(1, 4), // RID
            24 => switch (try self.u32le()) { // Object
                0 => {},
                1 => {
                    _ = try self.unicodeString();
                    _ = try self.unicodeString();
                },
                2, 3 => try self.skip(1, 4),
                else => return error.CorruptBinaryResource,
            },
            26 => { // Dictionary
                const len = (try self.u32le()) & 0x7FFFFFFF;
                var n: u32 = 0;
                while (n < len) : (n += 1) {
                    try self.skipVariant(depth + 1);
                    try self.skipVariant(depth + 1);
                }
            },
            30 => { // Array
                const len = (try self.u32le()) & 0x7FFFFFFF;
                var n: u32 = 0;
                while (n < len) : (n += 1) try self.skipVariant(depth + 1);
            },
            31 => { // PackedByteArray, padded to four bytes
                const len: usize = try self.u32le();
                try self.skip(len, 1);
                const extra = 4 - (len % 4);
                if (extra < 4) try self.skip(extra, 1);
            },
            32, 33 => try self.skip(try self.u32le(), 4), // int32, float32 arrays
            34 => { // PackedStringArray
                const len = try self.u32le();
                var n: u32 = 0;
                while (n < len) : (n += 1) _ = try self.unicodeString();
            },
            35 => try self.skip(try self.u32le(), 3 * real), // PackedVector3Array
            36 => try self.skip(try self.u32le(), 16), // PackedColorArray
            37 => try self.skip(try self.u32le(), 2 * real), // PackedVector2Array
            40, 41 => try self.skip(1, 8), // int64, double
            42, 43 => {}, // Callable, Signal
            45 => try self.skip(2, 4), // Vector2i
            46 => try self.skip(4, 4), // Rect2i
            47 => try self.skip(3, 4), // Vector3i
            48, 49 => try self.skip(try self.u32le(), 8), // int64, float64 arrays
            50 => try self.skip(4, real), // Vector4
            51 => try self.skip(4, 4), // Vector4i
            52 => try self.skip(16, real), // Projection
            53 => try self.skip(try self.u32le(), 4 * real), // PackedVector4Array
            else => return error.CorruptBinaryResource,
        }
    }
};

/// A binary resource's bytes by position, whether or not the file is
/// compressed. Positions are the ones the file's own offsets use: from the
/// start of the file when it is plain, and from the start of the
/// decompressed stream, which has no magic, when it is not.
const Source = struct {
    arena: std.mem.Allocator,
    io: std.Io,
    file: std.Io.File,
    total: usize,
    /// Where the header starts: after the magic in a plain file.
    body_start: usize,
    block_len: usize = 0,
    /// Compressed size of each block, and where each starts in the file.
    sizes: []const u32 = &.{},
    starts: []const u64 = &.{},

    fn open(arena: std.mem.Allocator, io: std.Io, path: []const u8) Error!Source {
        const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |err| switch (err) {
            error.FileNotFound => return error.FileNotFound,
            else => return error.Io,
        };
        errdefer file.close(io);

        var fixed: [16]u8 = undefined;
        const got = file.readPositionalAll(io, &fixed, 0) catch return error.Io;
        if (got < 4) return error.NotBinaryResource;
        if (std.mem.eql(u8, fixed[0..4], "RSRC")) {
            const stat = file.stat(io) catch return error.Io;
            return .{ .arena = arena, .io = io, .file = file, .total = std.math.cast(usize, stat.size) orelse return error.CorruptBinaryResource, .body_start = 4 };
        }
        if (!std.mem.eql(u8, fixed[0..4], "RSCC")) return error.NotBinaryResource;
        if (got < fixed.len) return error.CorruptBinaryResource;
        if (std.mem.readInt(u32, fixed[4..8], .little) != compression_mode_zstd) return error.UnsupportedCompression;
        const block_len = std.mem.readInt(u32, fixed[8..12], .little);
        if (block_len == 0 or block_len > max_block_len) return error.CorruptBinaryResource;
        const total = std.mem.readInt(u32, fixed[12..16], .little);
        const block_count: usize = @as(usize, total / block_len) + 1;

        const raw = try arena.alloc(u8, block_count * 4);
        if ((file.readPositionalAll(io, raw, fixed.len) catch return error.Io) != raw.len) return error.CorruptBinaryResource;
        const sizes = try arena.alloc(u32, block_count);
        const starts = try arena.alloc(u64, block_count);
        var at: u64 = fixed.len + raw.len;
        for (sizes, starts, 0..) |*size, *start, index| {
            size.* = std.mem.readInt(u32, raw[index * 4 ..][0..4], .little);
            if (size.* > max_block_len) return error.CorruptBinaryResource;
            start.* = at;
            at += size.*;
        }
        return .{ .arena = arena, .io = io, .file = file, .total = total, .body_start = 0, .block_len = block_len, .sizes = sizes, .starts = starts };
    }

    fn close(self: *Source) void {
        self.file.close(self.io);
    }

    /// The bytes from `start` up to `end`, or to the end of the stream.
    fn range(self: *Source, start: usize, end: usize) Error![]const u8 {
        const stop = @min(end, self.total);
        if (start >= stop) return &.{};
        if (self.block_len == 0) {
            const out = try self.arena.alloc(u8, stop - start);
            if ((self.file.readPositionalAll(self.io, out, start) catch return error.Io) != out.len) return error.CorruptBinaryResource;
            return out;
        }
        const first = start / self.block_len;
        const last = (stop - 1) / self.block_len;
        var out: std.ArrayList(u8) = .empty;
        var block = first;
        while (block <= last) : (block += 1) {
            if (block >= self.sizes.len) return error.CorruptBinaryResource;
            const packed_bytes = try self.arena.alloc(u8, self.sizes[block]);
            if ((self.file.readPositionalAll(self.io, packed_bytes, self.starts[block]) catch return error.Io) != packed_bytes.len) return error.CorruptBinaryResource;
            // Every block is full but the last, which holds what is left.
            const expected = if (block == self.sizes.len - 1) self.total % self.block_len else self.block_len;
            try out.appendSlice(self.arena, try decompressZstd(self.arena, packed_bytes, expected));
        }
        const offset = start - first * self.block_len;
        if (offset + (stop - start) > out.items.len) return error.CorruptBinaryResource;
        return out.items[offset .. offset + (stop - start)];
    }
};

fn decompressZstd(allocator: std.mem.Allocator, compressed: []const u8, expected_len: usize) Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    var in: std.Io.Reader = .fixed(compressed);
    var stream: std.compress.zstd.Decompress = .init(&in, &.{}, .{});
    _ = stream.reader.streamRemaining(&out.writer) catch |err| switch (err) {
        error.WriteFailed => return error.OutOfMemory,
        else => return error.CorruptBinaryResource,
    };
    if (out.written().len != expected_len) return error.CorruptBinaryResource;
    return out.toOwnedSlice() catch return error.OutOfMemory;
}

// The fixtures are what Godot 4.8 made: `rig.gltf` and `chain.gltf` are
// hand-written models, the `.scn` files under `.godot/imported/` are its
// import of them, and `plain_rig.scn` is the same scene saved uncompressed.
// The names, classes, parents and ids are the ones Godot gives the nodes when
// it instantiates them.

const fixture_root = "test_fixtures/imported_model";

fn fixtureNodes(arena: std.mem.Allocator, model: []const u8) ![]const Node {
    const io = std.testing.io;
    const asset = try std.fs.path.join(arena, &.{ fixture_root, model });
    const imported = (try importedPath(arena, io, asset)).?;
    return readNodes(arena, io, try std.fs.path.join(arena, &.{ fixture_root, imported["res://".len..] }));
}

fn expectRig(nodes: []const Node) !void {
    try std.testing.expectEqual(@as(usize, 5), nodes.len);
    const expected = [_]struct { name: []const u8, parent: ?usize, id: i64 }{
        .{ .name = "Rig", .parent = null, .id = 1752427036 },
        .{ .name = "Body", .parent = 0, .id = 2081498697 },
        .{ .name = "Arm", .parent = 1, .id = 982710050 },
        .{ .name = "Hand", .parent = 2, .id = 1073449686 },
        .{ .name = "Tail", .parent = 0, .id = 1557304543 },
    };
    for (expected, nodes) |want, got| {
        try std.testing.expectEqualStrings(want.name, got.name);
        try std.testing.expectEqualStrings("Node3D", got.class);
        try std.testing.expectEqual(want.parent, got.parent);
        try std.testing.expectEqual(@as(?i64, want.id), got.unique_id);
    }
}

test "an imported model's nodes are read from the scene its import made" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    try expectRig(try fixtureNodes(arena_state.allocator(), "models/rig.gltf"));
}

test "a scene saved uncompressed reads the same" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    try expectRig(try readNodes(arena_state.allocator(), std.testing.io, fixture_root ++ "/plain_rig.scn"));
}

test "a scene spread over several compressed blocks is read from its last ones" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const nodes = try fixtureNodes(arena_state.allocator(), "models/chain.gltf");
    try std.testing.expectEqual(@as(usize, 161), nodes.len);
    try std.testing.expectEqualStrings("Chain", nodes[0].name);
    try std.testing.expectEqualStrings("Link_159", nodes[160].name);
    try std.testing.expectEqual(@as(?usize, 159), nodes[160].parent);
    try std.testing.expectEqual(@as(?i64, 856607388), nodes[160].unique_id);
}

test "a binary resource that is not a scene, and a file that is not one at all, are refused" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectError(error.NotAScene, readNodes(arena, std.testing.io, "test_fixtures/project/resources/mesh_multiblock_godot_saved.res"));
    try std.testing.expectError(error.NotBinaryResource, readNodes(arena, std.testing.io, fixture_root ++ "/main.tscn"));
    try std.testing.expectError(error.FileNotFound, readNodes(arena, std.testing.io, fixture_root ++ "/nowhere.scn"));
    try std.testing.expect((try importedPath(arena, std.testing.io, fixture_root ++ "/models/nowhere.glb")) == null);
}

test "a truncated scene is corrupt, not a crash" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;
    const whole = try std.Io.Dir.cwd().readFileAlloc(io, fixture_root ++ "/plain_rig.scn", arena, .unlimited);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir = path_buf[0..try tmp.dir.realPath(io, &path_buf)];
    var cut: usize = 8;
    while (cut < whole.len) : (cut += 37) {
        try tmp.dir.writeFile(io, .{ .sub_path = "cut.scn", .data = whole[0..cut] });
        const path = try std.fs.path.join(arena, &.{ dir, "cut.scn" });
        // A cut past the node table, in the bytes that follow it, still reads.
        if (readNodes(arena, io, path)) |nodes| try expectRig(nodes) else |err| try std.testing.expectEqual(error.CorruptBinaryResource, err);
    }
}
