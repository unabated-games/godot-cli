//! Heuristic reader for the parts of a C# script a scene depends on: the
//! type of an `[Export]` member and the class it derives from. Not a parser.
//! Anything it cannot make out it reports as unknown.

const std = @import("std");

const modifiers = [_][]const u8{ "public", "private", "protected", "internal", "static", "readonly", "required", "virtual", "override", "new", "abstract", "sealed", "partial" };

/// The declared type of the exported field or property `name`, as written
/// (`Button`, `Godot.Collections.Array<Node>`, `Label?`). Null when the
/// source exports no member by that name.
pub fn exportType(source: []const u8, name: []const u8) ?[]const u8 {
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, source, at, "[Export")) |open| {
        at = open + "[Export".len;
        // `[ExportGroup("…")]` and friends attach to nothing.
        if (at < source.len and (std.ascii.isAlphanumeric(source[at]) or source[at] == '_')) continue;
        const close = attributeEnd(source, open) orelse return null;
        var rest = source[close..];
        // Further attributes and comments between `[Export]` and the member.
        while (true) {
            rest = std.mem.trimStart(u8, rest, " \t\r\n");
            if (std.mem.startsWith(u8, rest, "//")) {
                rest = rest[(std.mem.indexOfScalar(u8, rest, '\n') orelse return null)..];
            } else if (std.mem.startsWith(u8, rest, "[")) {
                const offset = @intFromPtr(rest.ptr) - @intFromPtr(source.ptr);
                rest = source[(attributeEnd(source, offset) orelse return null)..];
            } else break;
        }
        const end = std.mem.indexOfAny(u8, rest, "{=;") orelse continue;
        var decl = std.mem.trim(u8, rest[0..end], " \t\r\n");
        while (true) {
            const before = decl.len;
            for (modifiers) |modifier| {
                if (decl.len > modifier.len and std.mem.startsWith(u8, decl, modifier) and std.ascii.isWhitespace(decl[modifier.len])) {
                    decl = std.mem.trimStart(u8, decl[modifier.len..], " \t\r\n");
                }
            }
            if (decl.len == before) break;
        }
        var split = decl.len;
        while (split > 0 and (std.ascii.isAlphanumeric(decl[split - 1]) or decl[split - 1] == '_')) split -= 1;
        if (!std.mem.eql(u8, decl[split..], name)) continue;
        const type_text = std.mem.trim(u8, decl[0..split], " \t\r\n");
        return if (type_text.len == 0) null else type_text;
    }
    return null;
}

/// One past the `]` that closes the attribute opening at `open`.
fn attributeEnd(source: []const u8, open: usize) ?usize {
    var depth: usize = 0;
    var in_string = false;
    var i = open;
    while (i < source.len) : (i += 1) {
        const c = source[i];
        if (in_string) {
            if (c == '\\') i += 1 else if (c == '"') in_string = false;
        } else if (c == '"') {
            in_string = true;
        } else if (c == '[') {
            depth += 1;
        } else if (c == ']') {
            depth -= 1;
            if (depth == 0) return i + 1;
        }
    }
    return null;
}

/// What the first class in the source derives from: `Node2D` for
/// `public partial class Player : Node2D, IThing`. Null when it names none.
pub fn baseClass(source: []const u8) ?[]const u8 {
    const header = classHeader(source, null) orelse return null;
    const colon = std.mem.indexOfScalar(u8, header, ':') orelse return null;
    var base = std.mem.trimStart(u8, header[colon + 1 ..], " \t\r\n");
    var end: usize = 0;
    while (end < base.len and (std.ascii.isAlphanumeric(base[end]) or base[end] == '_' or base[end] == '.')) end += 1;
    base = base[0..end];
    if (std.mem.lastIndexOfScalar(u8, base, '.')) |dot| base = base[dot + 1 ..];
    return if (base.len == 0) null else base;
}

/// The text from a class's name to its opening brace; the first class, or
/// the one called `wanted`.
fn classHeader(source: []const u8, wanted: ?[]const u8) ?[]const u8 {
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, source, at, "class")) |found| {
        at = found + "class".len;
        if (found > 0 and (std.ascii.isAlphanumeric(source[found - 1]) or source[found - 1] == '_')) continue;
        if (at >= source.len or !std.ascii.isWhitespace(source[at])) continue;
        const brace = std.mem.indexOfScalarPos(u8, source, at, '{') orelse return null;
        const header = std.mem.trim(u8, source[at..brace], " \t\r\n");
        var end: usize = 0;
        while (end < header.len and (std.ascii.isAlphanumeric(header[end]) or header[end] == '_')) end += 1;
        if (end == 0) continue;
        if (wanted) |name| if (!std.mem.eql(u8, header[0..end], name)) continue;
        return header;
    }
    return null;
}

/// The one .cs file under the project that declares `class <name>` with a
/// base, as a `res://` path. Null when none does or several do (a partial
/// class split over files has one part that names the base).
pub fn findClassFile(allocator: std.mem.Allocator, io: std.Io, root: []const u8, name: []const u8) ?[]const u8 {
    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return null;
    defer dir.close(io);
    var walker = dir.walk(allocator) catch return null;
    defer walker.deinit();
    var match: ?[]const u8 = null;
    while (walker.next(io) catch return null) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.basename, ".cs")) continue;
        if (std.mem.startsWith(u8, entry.path, ".godot")) continue;
        const source = dir.readFileAlloc(io, entry.path, allocator, .limited(4 * 1024 * 1024)) catch continue;
        if (classHeader(source, name) == null) continue;
        if (match != null) return null;
        var res: std.ArrayList(u8) = .empty;
        res.appendSlice(allocator, "res://") catch return null;
        for (entry.path) |c| res.append(allocator, if (c == '\\') '/' else c) catch return null;
        match = res.items;
    }
    return match;
}

test "exported member types" {
    const source =
        \\using Godot;
        \\
        \\public partial class Hud : Control, IThing
        \\{
        \\    [ExportGroup("Parts")]
        \\    [Export] public Button Start { get; set; }
        \\    [Export]
        \\    private Label _score;
        \\    [Export(PropertyHint.Range, "0,10")] public int Lives = 3;
        \\    [Export] public Godot.Collections.Array<Node2D> Spawns { get; set; } = new();
        \\    [Export] public NodePath Plain;
        \\    public Button NotExported;
        \\}
    ;
    try std.testing.expectEqualStrings("Button", exportType(source, "Start").?);
    try std.testing.expectEqualStrings("Label", exportType(source, "_score").?);
    try std.testing.expectEqualStrings("int", exportType(source, "Lives").?);
    try std.testing.expectEqualStrings("Godot.Collections.Array<Node2D>", exportType(source, "Spawns").?);
    try std.testing.expectEqualStrings("NodePath", exportType(source, "Plain").?);
    try std.testing.expect(exportType(source, "NotExported") == null);
    try std.testing.expect(exportType(source, "Missing") == null);
    try std.testing.expectEqualStrings("Control", baseClass(source).?);
    try std.testing.expect(baseClass("public class Plain { }") == null);
}
